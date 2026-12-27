package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestFolderAccess(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	for rel, want := range map[string]string{
		"Downloads": "下载", "Documents/project": "文稿", "Desktop/repo": "桌面",
		"Downloads-backup": "", "src/Downloads": "", "../Desktop": "",
	} {
		if got := protectedFolder(filepath.Join(home, rel)); got != want {
			t.Fatalf("%s: got %q, want %q", rel, got, want)
		}
	}
	if protectedFolder("/Volumes/SSD/project") != "外置或网络磁盘" || protectedFolder("/Volumes-old/project") != "" {
		t.Fatal("wrong volume access check")
	}
	s, _ := load(context.Background(), filepath.Join(home, "state"), nil)
	r := &run{path: filepath.Join(home, "Downloads"), job: &Job{}}
	if err := os.Mkdir(r.path, 0700); err != nil {
		t.Fatal(err)
	}
	if err := s.awaitFolder(s.ctx, r, "下载", time.Second, time.Minute); err != nil {
		t.Fatal("empty folder", err)
	}
	if err := os.Remove(r.path); err != nil {
		t.Fatal(err)
	}
	if err := s.awaitFolder(s.ctx, r, "下载", time.Second, time.Minute); err == nil {
		t.Fatal("cached a stale grant")
	}
	stalled := &folderCheck{done: make(chan struct{})}
	s.folderChecks.Store(r.path, stalled)
	err := s.awaitFolder(s.ctx, r, "下载", 0, 50*time.Millisecond)
	if err == nil || !strings.Contains(err.Error(), "未发送") || r.job.FolderWait != "" || r.stopWaiting != nil {
		t.Fatal("did not release a stalled check", err)
	}
}

// Simulate macOS holding a directory read. Two tasks share the same prompt.
// Only the uncanceled one may reach the offline App Server after consent.
func TestFolderConsentBeforeStartup(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", home)
	bin := filepath.Join(home, "fixture")
	t.Setenv("CODEX_BIN", bin)
	if err := os.WriteFile(bin, []byte(`#!/usr/bin/env python3
import sys,json,os
with open("calls","a") as f: f.write("start\n")
for line in sys.stdin:
    m=json.loads(line)
    if "id" not in m: continue
    result={}
    if m["method"]=="thread/resume":
        assert m["params"]["cwd"] == os.getcwd() == os.environ["PWD"]
        thread=m["params"]["threadId"]
        result=dict(thread=dict(id=thread),approvalPolicy="never",sandbox=dict(type="workspaceWrite"))
    if m["method"]=="turn/start":
        with open("calls","a") as f: f.write(thread+" "+m["params"]["input"][0]["text"]+"\n")
        result=dict(turn=dict(id="turn"))
    print(json.dumps(dict(id=m["id"],result=result)),flush=True)
    if m["method"]=="turn/start":
        print(json.dumps(dict(method="turn/completed",params=dict(threadId=thread,turn=dict(id="turn",status="completed")))),flush=True)
`), 0700); err != nil {
		t.Fatal(err)
	}
	s, _ := load(ctx, filepath.Join(home, "state"), codex)
	defer func() { cancel(); s.workers.Wait() }()
	path := filepath.Join(home, "Downloads")
	if err := os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	alias := filepath.Join(home, "work")
	if err := os.Symlink("Downloads", alias); err != nil {
		t.Fatal(err)
	}
	s.Projects = []*Project{{ID: "p", Path: alias}}
	s.Chats = []*Chat{{ID: "a", Thread: "a", Project: "p"}, {ID: "b", Thread: "b", Project: "p"}}
	check := &folderCheck{done: make(chan struct{})}
	s.folderChecks.Store(path, check)
	enqueue := func(chat string) {
		t.Helper()
		if _, err := s.act(ctx, Action{Op: "enqueue", ID: chat, Chat: chat, Text: "hello"}); err != nil {
			t.Fatal(err)
		}
	}
	enqueue("a")
	enqueue("b")
	for {
		s.Lock()
		waiting := s.Jobs[0].FolderWait == "下载" && s.Jobs[1].FolderWait == "下载"
		changed := s.changed
		s.Unlock()
		if waiting {
			break
		}
		select {
		case <-changed:
		case <-ctx.Done():
			t.Fatal("no folder notice")
		}
	}
	if _, err := os.Stat(filepath.Join(path, "calls")); !os.IsNotExist(err) {
		t.Fatal("launched before consent")
	}
	enqueue("a")
	for _, a := range []Action{{Op: "stop", Chat: "a", Job: "b"}, {Op: "steer", Chat: "a", Job: "a", Text: "early"}} {
		if _, err := s.act(ctx, a); err == nil {
			t.Fatal("accepted stale or premature control")
		}
	}
	if _, err := s.act(ctx, Action{Op: "stop", Chat: "a", Job: "a"}); err != nil {
		t.Fatal(err)
	}
	close(check.done)
	s.workers.Wait()
	if len(s.Jobs) != 2 || s.Jobs[0].Status != "interrupted" || s.Jobs[1].Status != "completed" ||
		s.Jobs[1].Turn != "turn" || s.Jobs[0].FolderWait != "" || s.Jobs[1].FolderWait != "" {
		t.Fatalf("unexpected jobs: %+v %+v", s.Jobs[0], s.Jobs[1])
	}
	denied := &folderCheck{done: make(chan struct{}), err: os.ErrPermission}
	close(denied.done)
	s.folderChecks.Store(path, denied)
	if _, err := s.act(ctx, Action{Op: "enqueue", ID: "denied", Chat: "b", Text: "blocked"}); err != nil {
		t.Fatal(err)
	}
	s.workers.Wait()
	if j := s.Jobs[2]; j.Status != "failed" || !strings.Contains(j.Error, "下载") || j.Turn != "" {
		t.Fatalf("permission failure: %+v", j)
	}
	if calls, err := os.ReadFile(filepath.Join(path, "calls")); err != nil || string(calls) != "start\nb hello\n" {
		t.Fatalf("unexpected submissions: %q %v", calls, err)
	}
}

func TestWorkspaceTargetChanged(t *testing.T) {
	dir := t.TempDir()
	link := filepath.Join(dir, "project")
	target := t.TempDir()
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(link)
	if err != nil {
		t.Fatal(err)
	}
	s := &Store{}
	ctx := context.Background()
	r := &run{path: link, rootInfo: info}
	if err := s.prepareWorkspace(ctx, r); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(link); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(t.TempDir(), link); err != nil {
		t.Fatal(err)
	}
	if r.checkWorkspace() != errProjectChanged || s.prepareWorkspace(ctx, &run{path: link, rootInfo: info}) != errProjectChanged {
		t.Fatal("accepted a changed target before submission or after a stale desktop scan")
	}
	for _, dst := range []string{"/", "missing", "project"} {
		if err := os.Remove(link); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(dst, link); err != nil {
			t.Fatal(err)
		}
		if err := s.prepareWorkspace(ctx, &run{path: link}); err == nil || !strings.Contains(err.Error(), "未发送") {
			t.Fatal("unexpected workspace", dst, err)
		}
	}
}
