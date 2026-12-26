package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"path/filepath"
	"slices"
	"testing"
	"time"
)

func TestQueueStreamAndEdit(t *testing.T) {
	ctx := context.Background()
	s, err := load(ctx, filepath.Join(t.TempDir(), "state"), nil)
	if err != nil {
		t.Fatal(err)
	}
	s.Projects = []*Project{{ID: "p", Mode: "parallel"}}
	s.Chats = []*Chat{{ID: "a", Project: "p", Title: "original", Busy: true}, {ID: "b", Project: "p", Busy: true}}
	j := &Job{ID: "first", Chat: "a", StartsChat: true, Status: "queued", Prompt: "original",
		Attachments: []Attachment{{Name: "one.txt", Batch: "batch", Size: 12}}, Created: 42, WriterRetries: 1}
	s.Jobs = []*Job{{ID: "history", Chat: "a", Status: "completed"}, j}
	for i := range 24 {
		s.Jobs = append(s.Jobs, &Job{ID: fmt.Sprint(i), Chat: "b", Status: "queued", Prompt: "other"})
	}
	s.Jobs[2].Compact = true
	s.Jobs[3].Status = "steering"
	frame := func(chat string, stream *streamState) Snapshot {
		t.Helper()
		raw, _ := s.view(ctx, chat, 20, stream)
		var v Snapshot
		if err := json.Unmarshal(raw, &v); err != nil {
			t.Fatal(err)
		}
		return v
	}
	open := func(query string) *streamState {
		return newStream(httptest.NewRequest("GET", "/v1/stream?delta=1&resume=1"+query, nil))
	}
	if index := frame("", open("")); index.QueueVersion != "" || len(index.Jobs) != 0 {
		t.Fatal("catalog exposed queued text")
	}
	chat := open("&chat=a&queue=1")
	if one := frame("a", chat); one.QueueVersion != "" || len(one.Jobs) != 2 {
		t.Fatal("queue leaked into chat subscription")
	}
	stream := open("&queue=1")
	first := frame("", stream)
	if first.QueueVersion == "" || first.Older || len(first.Order) != 25 || len(first.Jobs) != 25 ||
		first.Order[0] != j.ID || first.Jobs[2].Status != "steering" || first.Chats[1].Waiting != 24 {
		t.Fatal("missing ordered queue")
	}
	full := frame("", newStream(httptest.NewRequest("GET", "/v1/stream?queue=1&delta=1", nil)))
	if full.Versions[j.ID] != jobVersion(j) || full.QueueVersion != first.QueueVersion {
		t.Fatal("full fallback stream lost edit tokens")
	}
	if same := frame("", stream); len(same.Jobs) != 0 || same.QueueVersion != first.QueueVersion {
		t.Fatal("repeated unchanged payload")
	}
	edit := Action{Op: "editQueued", Chat: j.Chat, Job: j.ID, Version: first.Versions[j.ID], Text: "  new\nmessage  "}
	if _, err = s.act(ctx, edit); err != nil {
		t.Fatal(err)
	}
	updated := frame("", stream)
	if len(updated.Jobs) != 1 || updated.Jobs[0].Prompt != "new\nmessage" || updated.QueueVersion == first.QueueVersion ||
		!slices.Equal(updated.Order, first.Order) || updated.Versions[j.ID] == edit.Version || updated.Chats[0].Title != "new message" {
		t.Fatal("edit not reflected in queue delta")
	}
	if one := frame("a", chat); len(one.Jobs) != 1 || one.Jobs[0].Prompt != j.Prompt {
		t.Fatal("existing chat subscriber missed edit")
	}
	reloaded, err := load(ctx, s.file, nil)
	if err != nil {
		t.Fatal(err)
	}
	saved := reloaded.Jobs[1]
	if saved.ID != j.ID || saved.Prompt != "new\nmessage" || saved.Created != 42 || saved.WriterRetries != 1 ||
		!slices.Equal(saved.Attachments, j.Attachments) || saved.Status != "queued" {
		t.Fatal("replaced or lost queue item")
	}
	at, pastEnd := 3, len(updated.Order)
	for _, a := range []Action{
		edit, {Op: "cancel", Chat: "a", Job: j.ID, Version: edit.Version},
		{Op: "editQueued", Chat: "a", Job: j.ID, Version: jobVersion(j), Text: " \n "},
		{Op: "editQueued", Chat: "b", Job: j.ID, Version: jobVersion(j), Text: "wrong chat"},
		{Op: "editQueued", Chat: "b", Job: "0", Version: first.Versions["0"], Text: "compact"},
		{Op: "editQueued", Chat: "b", Job: "1", Version: first.Versions["1"], Text: "steering"},
		{Op: "moveQueued", Chat: "a", Job: j.ID, Version: updated.QueueVersion, Position: &at}, // crosses steer
		{Op: "moveQueued", Chat: "b", Job: "4", Version: first.QueueVersion, Position: &at},
		{Op: "moveQueued", Chat: "b", Job: "4", Version: updated.QueueVersion, Position: &pastEnd},
		{Op: "moveQueued", Chat: "b", Job: "4", Version: updated.QueueVersion},
	} {
		if _, err := s.act(ctx, a); err == nil {
			t.Fatalf("accepted stale or invalid action %+v", a)
		}
	}
	if _, err := s.act(ctx, Action{Op: "mode", Chat: "b", Text: "serial"}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.act(ctx, Action{Op: "moveQueued", Chat: "b", Job: "4", Version: updated.QueueVersion, Position: &at}); err == nil {
		t.Fatal("accepted drag after policy change")
	}
	if _, err := s.act(ctx, Action{Op: "cancel", Chat: "a", Job: j.ID, Version: updated.Versions[j.ID]}); err != nil {
		t.Fatal(err)
	}
	if after := frame("", stream); len(after.Order) != 24 || after.Chats[0].Waiting != 0 {
		t.Fatal("cancel did not remove only the selected task")
	}
}

func TestQueueSchedulingAfterMove(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	gates := make(map[string]chan struct{})
	for _, id := range []string{"parallel", "other", "a1", "a2", "b", "exclusive", "later"} {
		gates[id] = make(chan struct{})
	}
	s, err := load(ctx, filepath.Join(t.TempDir(), "state"), func(ctx context.Context, s *Store, r *run) error {
		select {
		case <-gates[r.job.ID]:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { cancel(); s.workers.Wait() }()
	s.Projects = []*Project{{ID: "p", Mode: "serial"}, {ID: "q", Mode: "parallel"}}
	s.Chats = []*Chat{
		{ID: "desktop", Project: "p", Busy: true}, {ID: "a", Project: "p", Mode: "inherit"},
		{ID: "b", Project: "p", Mode: "inherit"}, {ID: "c", Project: "p", Mode: "parallel"},
		{ID: "d", Project: "p", Mode: "serial"}, {ID: "e", Project: "q"},
	}
	act := func(a Action) {
		t.Helper()
		if _, err := s.act(ctx, a); err != nil {
			t.Fatal(err)
		}
	}
	wait := func(ids ...string) {
		t.Helper()
		slices.Sort(ids)
		deadline := time.After(3 * time.Second)
		for {
			s.Lock()
			var active []string
			for _, r := range s.active {
				active = append(active, r.job.ID)
			}
			changed := s.changed
			s.Unlock()
			slices.Sort(active)
			if slices.Equal(ids, active) {
				return
			}
			select {
			case <-changed:
			case <-deadline:
				t.Fatalf("want active %v, got %v", ids, active)
			}
		}
	}
	move := func(chat, id string, to int) Action {
		s.Lock()
		defer s.Unlock()
		_, version := s.queue()
		return Action{Op: "moveQueued", Chat: chat, Job: id, Version: version, Position: &to}
	}
	for _, pair := range [][2]string{{"a", "a1"}, {"c", "parallel"}, {"b", "b"}, {"a", "a2"}, {"d", "exclusive"}, {"c", "later"}, {"e", "other"}} {
		act(Action{Op: "enqueue", Chat: pair[0], ID: pair[1], Text: pair[1]})
	}
	wait("parallel", "other")
	stale := move("a", "a2", 0)
	act(move("b", "b", 0))
	if _, err := s.act(ctx, stale); err == nil {
		t.Fatal("accepted a drag against an obsolete order")
	}
	act(move("a", "a1", 2))
	act(move("c", "later", 0))
	wait("parallel", "other")
	saved, err := load(ctx, s.file, nil)
	if err != nil || saved.Jobs[0].ID != "parallel" || saved.Jobs[2].ID != "later" || saved.Jobs[3].ID != "b" {
		t.Fatal("lost running history or global order")
	}
	// A second task in c still waits for its own run. Moving it behind
	// the exclusive barrier keeps it blocked even after that run finishes.
	act(move("c", "later", 4))
	close(gates["parallel"])
	wait("other")
	s.Lock()
	s.chat("desktop").Busy = false
	s.schedule()
	s.Unlock()
	for _, run := range [][2]string{{"b", "b"}, {"a", "a2"}, {"a", "a1"}, {"d", "exclusive"}, {"c", "later"}} {
		chat, id := run[0], run[1]
		wait(id, "other")
		if _, err := s.act(ctx, move(chat, id, 0)); err == nil {
			t.Fatal("moved an active task")
		}
		close(gates[id])
	}
	wait("other")
	close(gates["other"])
	wait()
}

func TestQueueCancelKeepsLiveTurnLast(t *testing.T) {
	for _, status := range []string{"desktop", "running"} {
		s, err := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
		if err != nil {
			t.Fatal(err)
		}
		s.Chats = []*Chat{{ID: "c", Project: "p"}}
		s.Projects = []*Project{{ID: "p"}}
		live := &Job{ID: "live", Chat: "c", Status: status, Created: 1}
		var prior []*Job
		if status == "desktop" {
			prior = []*Job{live}
		} else {
			s.active["c"] = &run{job: live}
			s.Jobs = append(s.Jobs, live)
		}
		s.Jobs = append(s.Jobs, &Job{ID: "deleted", Chat: "c", Created: 2, Status: "canceled"},
			&Job{ID: "next", Chat: "c", Created: 3, Status: "queued"})
		var v Snapshot
		raw := s.snapshot("c", 20, &streamState{}, prior, false, nil)
		if err := json.Unmarshal(raw, &v); err != nil || !slices.Equal(v.Order, []string{"deleted", "live", "next"}) {
			t.Fatalf("%s: unexpected order %v: %v", status, v.Order, err)
		}
	}
}
