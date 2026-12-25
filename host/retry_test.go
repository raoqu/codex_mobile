package main

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"sync"
	"testing"
)

func TestRetryDuplicateWriterFailures(t *testing.T) {
	ctx := context.Background()
	// Keep the queue stationary so every concurrent request sees the same jobs.
	s, err := load(ctx, filepath.Join(t.TempDir(), "state"), nil)
	if err != nil {
		t.Fatal(err)
	}
	s.Projects = []*Project{{ID: "project"}}
	s.Chats = []*Chat{{ID: "chat", Project: "project", Busy: true, Thread: "thread"}}
	file := Attachment{Name: "data.txt", Size: 5, Batch: "first", Digest: "same"}
	failure := func(id string) *Job {
		f := file
		f.Batch = id
		return &Job{ID: id, Chat: "chat", Status: "failed", WriterRetries: 7, Prompt: "same", Attachments: []Attachment{f},
			Error: "其他窗口仍占用这个会话，本条消息尚未发送。请关闭 Mac 上的该会话后重发。"}
	}
	first, second := failure("a"), failure("b")
	last := failure(second.retryID())
	canceled := failure(first.retryID())
	canceled.Status = "canceled"
	s.Jobs = []*Job{first, second, last, canceled}
	view := func() []*Job {
		data, _ := s.view(ctx, "chat", 20, &streamState{known: map[string]string{}})
		var v Snapshot
		if err := json.Unmarshal(data, &v); err != nil {
			t.Fatal(err)
		}
		return v.Jobs
	}
	if jobs := view(); len(jobs) != 2 || jobs[0].ID != last.ID || jobs[0].Retry != "original" || jobs[1].Status != "canceled" {
		t.Fatal("expected one actionable failure and the canceled record")
	}
	a := Action{Op: "retry", Chat: "chat", Job: last.ID}
	var wg sync.WaitGroup
	for range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if id, err := s.act(ctx, a); err != nil || id != "chat" {
				t.Errorf("retry receipt %s: %v", id, err)
			}
		}()
	}
	wg.Wait()
	if len(s.Jobs) != 5 {
		t.Fatal("duplicate jobs")
	}
	queued := s.Jobs[4]
	if queued.ID != last.retryID() || !queued.waiting() || queued.Prompt != last.Prompt || queued.Attachments[0] != last.Attachments[0] {
		t.Fatal("lost retry input")
	}
	if _, err := s.act(ctx, Action{Op: "forkRetry", Chat: "chat", Job: last.ID}); !errors.Is(err, errDuplicate) {
		t.Fatal("switched destinations after lost response", err)
	}
	send := Action{Op: "enqueue", Chat: "chat", ID: "manual", Text: "same", upload: &upload{files: []Attachment{file}}}
	if _, err := s.act(ctx, send); !errors.Is(err, errDuplicate) {
		t.Fatal("retyped duplicate queued", err)
	}
	send.upload.files[0].Digest = "different"
	if _, err := s.act(ctx, send); err != nil {
		t.Fatal("different attachment blocked", err)
	}
	if jobs := view(); len(jobs) != 3 || jobs[0].ID != canceled.ID || !jobs[1].waiting() || !jobs[2].waiting() {
		t.Fatal("existing queues must remain cancelable")
	}
}

func TestRetryLegacyAndStale(t *testing.T) {
	ctx := context.Background()
	s, err := load(ctx, filepath.Join(t.TempDir(), "state"), nil)
	if err != nil {
		t.Fatal(err)
	}
	s.Projects = []*Project{{ID: "p"}}
	s.Chats = []*Chat{{ID: "a", Project: "p", Busy: true}, {ID: "b", Project: "p", Busy: true}}
	first := &Job{Chat: "a", ID: "first", Prompt: "repeat", Status: "failed", Retry: "original"}
	second := *first
	second.ID = "second"
	s.Jobs = []*Job{first, &second}
	old := Action{Op: "enqueue", Chat: "a", Text: "repeat", ID: first.retryID()}
	if _, err := s.act(ctx, old); !errors.Is(err, errDuplicate) {
		t.Fatal("legacy duplicate", err)
	}
	if _, err := s.act(ctx, Action{Op: "retry", Chat: "a", Job: first.ID}); !errors.Is(err, errDuplicate) {
		t.Fatal("stale retry", err)
	}
	if _, err := s.act(ctx, Action{Op: "retry", Chat: "b", Job: second.ID}); err == nil {
		t.Fatal("cross-chat retry")
	}
	old.ID = second.retryID()
	for range 2 {
		if id, err := s.act(ctx, old); err != nil || id != old.ID {
			t.Fatal("legacy retry", id, err)
		}
	}
	if len(s.Jobs) != 3 {
		t.Fatal("legacy duplicate")
	}
	for _, j := range []*Job{
		{Status: "failed", Error: errWriterBusy.Error()},
		{Status: "interrupted", Retry: "original"},
		{Status: "failed", WriterRetries: 7, Error: "turn/start timeout"},
		{Status: "failed", Retry: "original", Turn: "known"},
		{Status: "failed", Retry: "original", Compact: true},
	} {
		if j.unsent() {
			t.Fatalf("ambiguous failure %+v", j)
		}
	}
}
