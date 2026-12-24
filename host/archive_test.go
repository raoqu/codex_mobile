package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestArchiveDraftAndMissingThread(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	file := filepath.Join(dir, "state")
	s, err := load(ctx, file, nil)
	if err != nil {
		t.Fatal(err)
	}
	project := &Project{ID: "p", Desktop: true}
	s.Projects = []*Project{project}
	s.Chats = []*Chat{
		{ID: "draft", Project: "p", Title: "legacy"},
		{ID: "orphan", Project: "p", Thread: "gone"},
		{ID: "other", Project: "p", Title: "legacy"},
	}
	s.Jobs = []*Job{{ID: "job", Chat: "orphan", Status: "failed"}}
	meta := testDB(t, dir, "meta")
	sqlExec(t, meta, "CREATE TABLE threads(id TEXT, archived INT)")
	s.desktop = &desktop{meta: meta, bin: "must-not-run"}
	for _, id := range []string{"draft", "orphan", "draft"} {
		if _, err := s.act(ctx, Action{Op: "archive", Chat: id}); err != nil {
			t.Fatal(err)
		}
	}
	again, err := load(ctx, file, nil)
	if err != nil {
		t.Fatal(err)
	}
	again.merge(catalog{})
	again.merge(catalog{projects: []*Project{project}})
	b, _ := again.view(ctx, "orphan", 20, &streamState{known: map[string]string{}})
	var v Snapshot
	if err := json.Unmarshal(b, &v); err != nil || len(v.Chats) != 1 || v.Chats[0].ID != "other" || len(v.Jobs) != 0 || len(again.Jobs) != 1 {
		t.Fatal("wrong chat hidden, orphan visible after refresh, or task history lost", string(b))
	}
	if _, err := again.act(ctx, Action{Op: "enqueue", Chat: "draft", Text: "test"}); err == nil {
		t.Fatal("archived draft accepted new work")
	}
}

func TestArchiveGuards(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	s, err := load(ctx, filepath.Join(dir, "state"), nil)
	if err != nil {
		t.Fatal(err)
	}
	c := &Chat{ID: "c", Thread: "thread", Project: "p", Desktop: true}
	s.Chats = []*Chat{c}
	s.Projects = []*Project{{ID: "p", Desktop: true}}
	meta, history := testDB(t, dir, "meta"), testDB(t, dir, "history")
	sqlExec(t, meta, "CREATE TABLE threads(id TEXT, archived INT); INSERT INTO threads VALUES('thread',0)")
	sqlExec(t, history, "CREATE TABLE thread_turns(thread_id TEXT,rollout_ordinal INT,status TEXT); INSERT INTO thread_turns VALUES('thread',1,'inProgress')")
	s.desktop = &desktop{home: dir, meta: meta, history: history, bin: filepath.Join(dir, "fake")}
	program := `#!/usr/bin/env python3
import json,sys,pathlib
pathlib.Path("started").touch()
for line in sys.stdin:
    m=json.loads(line)
    if m["method"]=="initialize":
        print(json.dumps({"id":1,"result":{}}),flush=True)
    elif m["method"]=="thread/archive":
        print(json.dumps({"id":2,"error":{"code":-32600,"message":"no rollout found for thread id thread"}}),flush=True)
`
	if err := os.WriteFile(s.desktop.bin, []byte(program), 0700); err != nil {
		t.Fatal(err)
	}
	refuse := func() {
		t.Helper()
		if _, err := s.act(ctx, Action{Op: "archive", Chat: c.ID}); err == nil || c.Hidden || c.archiving {
			t.Fatal("unsafe archive or state left locked")
		}
	}
	refuse() // Desktop became busy after the last snapshot.
	sqlExec(t, history, "UPDATE thread_turns SET status='completed'")
	for _, status := range []string{"queued", "running", "steering"} {
		s.Jobs = []*Job{{Chat: c.ID, Status: status}}
		refuse()
	}
	s.Jobs = nil
	s.syncIssue = "unavailable"
	refuse()
	s.syncIssue = ""
	if _, err := os.Stat(filepath.Join(dir, "started")); !os.IsNotExist(err) {
		t.Fatal("started archive while busy or disconnected")
	}
	refuse() // Missing rollout with a live catalog entry is not success.
	if _, err := os.Stat(filepath.Join(dir, "started")); err != nil {
		t.Fatal(err)
	}
	s.desktop.bin = filepath.Join(dir, "not-installed")
	refuse()
	sqlExec(t, meta, "UPDATE threads SET archived=1")
	if _, err := s.act(ctx, Action{Op: "archive", Chat: c.ID}); err != nil || !c.Hidden {
		t.Fatal("already archived thread not removed", err)
	}
}
