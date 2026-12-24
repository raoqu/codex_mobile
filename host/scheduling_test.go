package main

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

func TestParallelDefaultAndMigration(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	dir := t.TempDir()
	file := filepath.Join(dir, "state")
	legacy := `{"projects":[{"id":"p","mode":"serial"}],"chats":[{"id":"a","mode":"inherit","project":"p"},{"id":"b","mode":"inherit","project":"p"},{"id":"c","mode":"serial","project":"p"}]}`
	if err := os.WriteFile(file, []byte(legacy), 0600); err != nil {
		t.Fatal(err)
	}
	release := make(chan struct{})
	s, err := load(ctx, file, func(ctx context.Context, s *Store, r *run) error {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-release:
			return nil
		}
	})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { cancel(); s.workers.Wait() }()
	if s.project("p").Mode != "parallel" || s.chat("c").Mode != "serial" {
		t.Fatal("legacy default or override")
	}
	if err = s.add("group", "new", dir); err != nil || s.Projects[1].Mode != "parallel" {
		t.Fatal("new default", err)
	}
	for _, chat := range []string{"a", "a", "b"} {
		if _, e := s.act(ctx, Action{Op: "enqueue", Chat: chat, Text: "task"}); e != nil {
			t.Fatal(e)
		}
	}
	s.Lock()
	ok := len(s.active) == 2 && s.Jobs[0].Status == "running" && s.Jobs[1].Status == "queued" && s.Jobs[2].Status == "running"
	s.Unlock()
	if !ok {
		t.Fatal("expected parallel chats and one queued input in a")
	}
	close(release)
	s.workers.Wait()
	for _, j := range s.Jobs {
		if j.Status != "completed" {
			t.Fatal("job not completed")
		}
	}
	if _, err = s.act(ctx, Action{Op: "projectMode", Project: "p", Text: "serial"}); err != nil {
		t.Fatal(err)
	}
	again, err := load(ctx, file, nil)
	if err != nil || again.project("p").Mode != "serial" {
		t.Fatal("explicit serial setting lost after restart")
	}
}

// A local App Server fixture rejects the first input, then drops the
// connection with an unacknowledged input after the stop command.
func TestSteerQueueFailure(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	dir := t.TempDir()
	engine := func(ctx context.Context, s *Store, r *run) error {
		return session(ctx, s, r, exec.CommandContext(ctx, "python3", "-u", "-c", `
import json,sys
for line in sys.stdin:
    m=json.loads(line)
    if "id" not in m: continue
    if m["method"]=="turn/interrupt": break
    if m["method"]=="turn/steer":
        if m["params"]["input"][0]["text"]=="hold": continue
        print(json.dumps({"id":m["id"],"error":{"message":"rejected"}}))
    else:
        print(json.dumps({"id":m["id"],"result":{"thread":{"id":"thread"},"turn":{"id":"turn"},"sandbox":{"type":"workspaceWrite"},"approvalPolicy":"never"}}))
`))
	}
	s, err := load(ctx, filepath.Join(dir, "state"), engine)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { cancel(); s.workers.Wait() }()
	s.Projects = []*Project{{ID: "p", Mode: "parallel", Path: dir}}
	s.Chats = []*Chat{{ID: "a", Project: "p"}, {ID: "b", Project: "p"}}
	wait := func(ok func() bool) {
		t.Helper()
		for {
			s.Lock()
			ready, changed := ok(), s.changed
			s.Unlock()
			if ready {
				return
			}
			select {
			case <-ctx.Done():
				t.Fatal(ctx.Err())
			case <-changed:
			}
		}
	}
	for _, id := range []string{"run", "reject", "hold"} {
		if _, err := s.act(ctx, Action{Op: "enqueue", ID: id, Chat: "a", Text: id}); err != nil {
			t.Fatal(err)
		}
	}
	wait(func() bool { return s.Jobs[0].Turn == "turn" })
	steer := func(id string) error {
		_, err := s.act(ctx, Action{Op: "steerQueued", Chat: "a", Queued: id, Job: "run"})
		return err
	}
	s.Lock()
	s.Jobs = append(s.Jobs, &Job{ID: "foreign", Chat: "b", Status: "queued", Prompt: "other"}, &Job{ID: "compact", Chat: "a", Status: "queued", Compact: true, Prompt: "compact"})
	s.Unlock()
	for _, id := range []string{"run", "foreign", "compact", "missing"} {
		if !errors.Is(steer(id), invalid) {
			t.Fatal("unsafe steer", id)
		}
	}
	if _, e := s.act(ctx, Action{Op: "steerQueued", Chat: "a", Queued: "reject", Job: "stale"}); !errors.Is(e, invalid) {
		t.Fatal("target changed")
	}
	if e := steer("reject"); e == nil || e.Error() != "rejected" {
		t.Fatal("missing explicit failure", e)
	}
	s.Lock()
	restored := s.Jobs[1].Status == "queued" && s.Jobs[1].ID == "reject" && len(s.Jobs[0].Items) == 0
	s.Jobs = s.Jobs[:3]
	s.Unlock()
	if !restored {
		t.Fatal("rejected steer did not keep queue order")
	}
	if _, err := s.act(ctx, Action{Op: "cancel", Chat: "a", Job: "reject"}); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- steer("hold") }()
	wait(func() bool { return s.Jobs[2].Status == "steering" })
	if !errors.Is(steer("hold"), invalid) {
		t.Fatal("accepted duplicate steer")
	}
	if _, err := s.act(ctx, Action{Op: "cancel", Chat: "a", Job: "hold"}); err == nil {
		t.Fatal("canceled an in-flight steer")
	}
	recovered, err := load(ctx, s.file, nil)
	if err != nil || recovered.Jobs[2].Status != "interrupted" {
		t.Fatal("automatic replay on restart")
	}
	_, _ = s.act(ctx, Action{Op: "stop", Chat: "a", Job: "run"})
	if <-done == nil {
		t.Fatal("reported success after lost acknowledgement")
	}
	s.workers.Wait()
	if s.Jobs[2].Status != "interrupted" || s.Jobs[2].Error == "" || s.Jobs[2].Prompt != "hold" {
		t.Fatal("lost or replayed uncertain input")
	}
}

// Simulate a desktop process that keeps a writer after its last turn ended.
// A refusal on resume is unambiguous, a refusal on turn/start must not replay.
func TestWriterConflict(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	dir := t.TempDir()
	engine := func(ctx context.Context, s *Store, r *run) error {
		return session(ctx, s, r, exec.CommandContext(ctx, "python3", "-u", "-c", `
import json, pathlib, sys
for line in sys.stdin:
    m = json.loads(line)
    if "id" not in m: continue
    method, params = m["method"], m["params"]
    result = {}
    if method == "thread/resume":
        thread = params["threadId"]
        lock = pathlib.Path(thread)
        if thread in ("locked", "cancel", "limit") and not lock.exists():
            lock.touch()
            print(json.dumps(dict(id=m["id"], error=dict(message=f"thread {thread} already has an active writer"))))
            continue
        result = dict(thread=dict(id=thread), sandbox=dict(type="workspaceWrite"), approvalPolicy="never")
    if method == "turn/start":
        if thread == "locked" and params["input"][0]["text"] == "first":
            assert params["input"][1]["type"] == "localImage"
            assert pathlib.Path(params["input"][1]["path"]).is_file()
        with open("calls", "a") as f: f.write(params["input"][0]["text"] + "\n")
        if thread == "late":
            print(json.dumps(dict(id=m["id"], error=dict(message=f"thread {thread} already has an active writer"))))
            continue
        result = dict(turn=dict(id="turn"))
    print(json.dumps(dict(id=m["id"], result=result)))
    if method == "turn/start":
        print(json.dumps(dict(method="turn/completed",params=dict(threadId=thread,turn=dict(id="turn",status="completed")))))
`))
	}
	s, err := load(ctx, filepath.Join(dir, "state"), engine)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { cancel(); s.workers.Wait() }()
	s.Projects = []*Project{{ID: "p", Path: dir, Mode: "parallel"}}
	for _, thread := range []string{"locked", "other", "cancel", "late", "limit"} {
		s.Chats = append(s.Chats, &Chat{ID: thread, Thread: thread, Project: "p"})
	}
	enqueue := func(chat, id string) {
		t.Helper()
		if _, err := s.act(ctx, Action{Op: "enqueue", Chat: chat, ID: id, Text: id}); err != nil {
			t.Fatal(err)
		}
	}
	wait := func(id, status string) {
		t.Helper()
		for {
			s.Lock()
			var got string
			for _, j := range s.Jobs {
				if j.ID == id {
					got = j.Status
				}
			}
			changed := s.changed
			s.Unlock()
			if got == status {
				return
			}
			select {
			case <-ctx.Done():
				t.Fatalf("%s: got %s, want %s", id, got, status)
			case <-changed:
			}
		}
	}
	first := func() {
		t.Helper()
		action := object{"op": "enqueue", "chat": "locked", "id": "first", "text": "first", "files": []object{{"name": "photo.png", "image": true}}}
		if w := sendFiles(t, s, action, fixturePhoto(t)); w.Code != 200 {
			t.Fatalf("first input: %d %s", w.Code, w.Body)
		}
	}
	first()
	wait("first", "queued")
	first() // idempotent retry
	enqueue("locked", "second")
	enqueue("cancel", "cancel")
	wait("cancel", "queued")
	if _, err := s.act(ctx, Action{Op: "cancel", Chat: "cancel", Job: "cancel"}); err != nil {
		t.Fatal(err)
	}
	enqueue("other", "independent")
	wait("independent", "completed")
	s.Lock()
	queued := s.Jobs[0].WriterRetries == 1 && s.Jobs[0].waiting() && s.Jobs[1].waiting() && s.Jobs[2].Status == "canceled"
	s.Unlock()
	if !queued {
		t.Fatal("writer wait lost queue order or blocked unrelated chat")
	}
	wait("second", "completed")
	enqueue("late", "ambiguous")
	wait("ambiguous", "failed")
	s.Lock()
	s.Jobs = append(s.Jobs, &Job{ID: "last", Chat: "limit", Status: "queued", WriterRetries: len(writerDelays)})
	s.schedule()
	s.Unlock()
	wait("last", "failed")
	s.Lock()
	last := s.Jobs[len(s.Jobs)-1]
	if last.Error != errWriterBusy.Error() || last.Turn != "" {
		t.Error("writer retry limit")
	}
	s.Unlock()
	calls, err := os.ReadFile(filepath.Join(dir, "calls"))
	if err != nil || string(calls) != "independent\nfirst\nsecond\nambiguous\n" {
		t.Fatalf("unexpected inputs %q: %v", calls, err)
	}
}
