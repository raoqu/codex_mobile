package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestAutoArchiveRules(t *testing.T) {
	ctx := context.Background()
	state := filepath.Join(t.TempDir(), "state")
	s, err := load(ctx, state, nil)
	if err != nil {
		t.Fatal(err)
	}
	s.Projects = []*Project{{ID: "p"}, {ID: "q"}, {ID: "hidden", Hidden: true}, {ID: looseProject, ReadOnly: true}}
	for n := range 21 {
		id := fmt.Sprint(n)
		s.Chats = append(s.Chats, &Chat{ID: id, Project: "p", Thread: id, Updated: int64(n + 1)})
	}
	s.Chats = append(s.Chats, &Chat{ID: "separate", Project: "q", Thread: "other"})
	client := &streamState{known: map[string]string{}, delta: true}
	snapshot := func() Snapshot {
		t.Helper()
		raw, _ := s.view(ctx, "", 20, client)
		var v Snapshot
		if err := json.Unmarshal(raw, &v); err != nil {
			t.Fatal(err)
		}
		return v
	}
	first := snapshot()
	if status := first.AutoArchive; status == nil || status.Enabled || status.Keep != 20 ||
		len(status.Counts) != 2 || status.Counts["p"] != 21 || status.Counts["q"] != 1 || s.nextArchive() != nil || !snapshot().Reuse {
		t.Fatal("unexpected initial settings or unsolicited archive", status)
	}
	set := func(project string, rule *archiveRule) error {
		_, err := s.act(ctx, Action{Op: "autoArchive", Project: project, AutoArchive: rule})
		return err
	}
	rule := &archiveRule{Enabled: true, Keep: 20}
	for _, project := range []string{"p", "unknown", "hidden", looseProject} {
		if set(project, rule) == nil {
			t.Fatal("accepted invalid project", project)
		}
	}
	for _, invalid := range []*archiveRule{nil, {Enabled: true}, {Enabled: true, Keep: -1}, {Keep: 10000}} {
		if set("", invalid) == nil {
			t.Fatal("accepted invalid rule", invalid)
		}
	}
	if err := set("", rule); err != nil {
		t.Fatal(err)
	}
	if v := snapshot(); v.Reuse || v.AutoArchive == nil || v.AutoArchive.archiveRule != *rule || v.AutoArchive.Counts["p"] != 21 {
		t.Fatal("global rule not propagated on index change")
	}
	s, err = load(ctx, state, nil)
	if err != nil || s.nextArchive() != s.chat("0") || s.AutoArchive != *rule {
		t.Fatal("restart lost the saved rule or chose the wrong thread", err)
	}
	// A newer reply outweighs the original order. Multiple devices may be
	// reading the oldest remaining conversation.
	s.Jobs = []*Job{{Chat: "0", Status: "completed", Finished: 1}}
	closeFirst, closeSecond := s.trackViewer("1"), s.trackViewer("1")
	closeFirst()
	if s.nextArchive() != nil {
		t.Fatal("viewing an old chat displaced a newer chat")
	}
	closeSecond()
	if s.nextArchive() != s.chat("1") {
		t.Fatal("did not use recent mobile activity")
	}
	s.syncIssue = "unavailable"
	if s.nextArchive() != nil || set("", rule) == nil {
		t.Fatal("archived from a stale catalog")
	}
	rule.Enabled = false
	if err := set("", rule); err != nil {
		t.Fatal("could not disable rule while sync paused", err)
	}
	s.syncIssue = ""
	if s.nextArchive() != nil {
		t.Fatal("disabled rule still active")
	}
}

func TestAutoArchiveAllProjects(t *testing.T) {
	ctx := context.Background()
	state := filepath.Join(t.TempDir(), "state")
	legacy := `{"archiveRules":{"p":{"enabled":true,"keep":1}},"projects":[{"id":"p"},{"id":"q"}]}`
	if err := os.WriteFile(state, []byte(legacy), 0600); err != nil {
		t.Fatal(err)
	}
	s, err := load(ctx, state, nil)
	if err != nil || s.AutoArchive != (archiveRule{Keep: 20}) {
		t.Fatal("old project choice changed the global default", err)
	}
	if _, err := s.act(ctx, Action{Op: "autoArchive", AutoArchive: &archiveRule{Enabled: true, Keep: 2}}); err != nil {
		t.Fatal(err)
	}
	// Both existing and future projects have separate allowances. An
	// under-limit project must never lose a thread to another project's cap.
	s.Projects = append(s.Projects, &Project{ID: "new"}, &Project{ID: "readonly", ReadOnly: true}, &Project{ID: "hidden", Hidden: true})
	for _, p := range s.Projects {
		for n := range 3 {
			if p.ID == "q" && n > 0 {
				break
			}
			id := fmt.Sprint(p.ID, n)
			s.Chats = append(s.Chats, &Chat{ID: id, Thread: id, Project: p.ID, Updated: int64(n + 1)})
		}
	}
	for i := range 2 {
		c := s.nextArchive()
		if c == nil || (c.ID != "p0" && c.ID != "new0") {
			t.Fatalf("unexpected candidate %d: %+v", i, c)
		}
		c.Hidden = true
	}
	if s.nextArchive() != nil || !s.chat("new0").Hidden || !s.chat("p0").Hidden {
		t.Fatal("did not retain the two newest threads per writable project")
	}
}

func TestAutoArchiveGuardsAndRetry(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	s, err := load(ctx, filepath.Join(dir, "state"), nil)
	if err != nil {
		t.Fatal(err)
	}
	s.Projects = []*Project{{ID: "p"}, {ID: "q"}}
	s.AutoArchive = archiveRule{Enabled: true, Keep: 1}
	s.Chats = []*Chat{
		{ID: "old", Project: "p", Thread: "old", Updated: 10},
		{ID: "pinned", Project: "p", Thread: "pinned", Pinned: true},
		{ID: "hidden", Project: "p", Thread: "hidden", Hidden: true},
		{ID: "readonly", Project: "p", Thread: "readonly", ReadOnly: true},
		{ID: "draft", Project: "p"},
		{ID: "busy", Project: "p", Thread: "busy", Busy: true},
		{ID: "new", Project: "p", Thread: "new", Updated: 30},
		{ID: "other", Project: "q", Thread: "other"},
		{ID: "middle", Project: "p", Thread: "middle", Updated: 20},
	}
	for _, status := range []string{"running", "queued", "steering"} {
		s.Jobs = append(s.Jobs, &Job{Status: status, Chat: status})
		s.Chats = append(s.Chats, &Chat{ID: status, Project: "p", Thread: status})
	}
	bin := filepath.Join(dir, "fixture")
	t.Setenv("CODEX_BIN", bin)
	s.autoArchiveOne() // No CLI available. Keep the entry and back off just this thread.
	if s.chat("old").Hidden || s.nextArchive() != s.chat("middle") {
		t.Fatal("failed archive was hidden, blocked another candidate or retried immediately")
	}
	if err := os.WriteFile(bin, []byte(`#!/usr/bin/env python3
import json,sys
for line in sys.stdin:
    request=json.loads(line)
    if request["method"]=="initialized": continue
    if request["method"]=="thread/archive":
        with open("calls","a") as f: print(request["params"]["threadId"],file=f)
    else: assert request["method"]=="initialize"
    print(json.dumps({"id":request["id"],"result":{}}),flush=True)
`), 0700); err != nil {
		t.Fatal(err)
	}
	s.autoArchiveOne()
	s.archiveRetries["old"] = time.Now().Add(-time.Second)
	s.autoArchiveOne()
	s.autoArchiveOne()
	got, err := os.ReadFile(filepath.Join(dir, "calls"))
	if err != nil || string(got) != "middle\nold\n" || len(s.archiveRetries) != 0 ||
		!s.chat("middle").Archived || !s.chat("old").Hidden || s.nextArchive() != nil {
		t.Fatalf("unexpected retries, order or unsafe archive: %q %v", got, err)
	}
}

func TestAutoArchiveDesktopChanges(t *testing.T) {
	dir, home := t.TempDir(), t.TempDir()
	meta, settings, history := testDesktopDBs(t, home)
	sqlExec(t, meta, "INSERT INTO project_roots VALUES('p',?,0)", dir)
	for i, id := range []string{"old", "latest"} {
		sqlExec(t, meta, `INSERT INTO threads VALUES(?,?,'p',NULL,?,'',?,0,0,0,'vscode','Codex Desktop','user',0,NULL)`, id, dir, id, (i+1)*1000)
		sqlExec(t, history, `INSERT INTO thread_history_projection_state VALUES(?,'r1',1,50)`, id)
		sqlExec(t, history, `INSERT INTO thread_turns VALUES(?,'t',1,1,'completed','u','a',1)`, id)
	}
	bin := filepath.Join(dir, "never-run")
	if err := os.WriteFile(bin, []byte("#!/bin/sh\ntouch started\nexit 1\n"), 0700); err != nil {
		t.Fatal(err)
	}
	d, err := openDesktop(home, dir, bin)
	if err != nil {
		t.Fatal(err)
	}
	defer d.close()
	s, err := load(context.Background(), filepath.Join(dir, "state"), nil)
	if err != nil {
		t.Fatal(err)
	}
	s.desktop = d
	s.AutoArchive = archiveRule{Enabled: true, Keep: 1}
	s.refreshDesktop()
	if next := s.nextArchive(); next == nil || next.Thread != "old" {
		t.Fatal("missing initial desktop candidate")
	}
	// Changes between selection and the RPC must not archive a newly pinned chat.
	sqlExec(t, meta, "UPDATE threads SET is_pinned=1 WHERE id='old'")
	s.autoArchiveOne()
	if _, err := os.Stat(filepath.Join(home, "started")); !os.IsNotExist(err) || s.chat("mac-old").Hidden {
		t.Fatal("archived a newly pinned conversation")
	}
	s.refreshDesktop()
	clear(s.archiveRetries)
	if s.nextArchive() != nil {
		t.Fatal("pinned chat counted toward the limit")
	}
	sqlExec(t, meta, "UPDATE threads SET is_pinned=0,recency_at_ms=3000 WHERE id='old'")
	s.refreshDesktop()
	if next := s.nextArchive(); next == nil || next.Thread != "latest" {
		t.Fatal("desktop activity did not update retention order")
	}
	sqlExec(t, settings, "INSERT INTO settings VALUES('global','local-projects','{}')")
	s.refreshDesktop()
	if s.nextArchive() != nil {
		t.Fatal("rule applied to a removed project")
	}
}
