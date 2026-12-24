package main

import (
	"context"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestFileCitations(t *testing.T) {
	root := t.TempDir()
	s, _ := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	s.Projects = []*Project{{ID: "p", Path: root}}
	s.Chats = []*Chat{{ID: "c", Project: "p"}}
	name := "译本 [1] #20% (新)_a_b_.pdf"
	path := filepath.Join(root, name)
	if err := os.WriteFile(path, []byte("output"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, ".secret"), []byte("private"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(path, filepath.Join(root, "alias")); err != nil {
		t.Fatal(err)
	}
	marker := `:codex-file-citation{path="` + path + `" purpose="output"}`
	job := &Job{ID: "one", Chat: "c", Status: "running", Prompt: marker}
	s.Jobs = []*Job{job}
	check := func(key string, code int) {
		t.Helper()
		w := getFile(s, "c", job.ID, fileHash(key), false)
		if w.Code != code || code == 200 && w.Body.String() != "output" {
			t.Errorf("message %q returned %d %q, want %d", job.Summary, w.Code, w.Body.String(), code)
		}
	}
	job.Items = []Item{{Kind: "message", Text: "已完成。" + marker + "。"}}
	check(path, 200)
	job.Items = []Item{{Kind: "tool", Text: marker}, {Kind: "steer", Text: marker}}
	check(path, 404)
	job.Status = "completed"
	job.Summary = ":codex-file-citation{path=\"missing\"} · **" + marker + "**"
	check(path, 200)
	check(name, 404)
	job.Summary = `- :codex-file-citation{purpose="output" path="` + name + `" start=1 end=3}`
	check(name, 200)
	job.Summary = "| 文件 |\n|---|\n| " + marker + " |"
	check(path, 200)
	job.Summary = `:codex-file-citation{path="` + name + `:12:4"}`
	check(name+":12:4", 200)
	for _, sample := range []string{
		"`" + marker + "`", "```txt\n" + marker + "\n```", "    " + marker,
		"<!-- " + marker + " -->", "\\" + marker, "[ref " + marker + "](https://example.org)",
		marker[:len(marker)-1], `:codex-file-citation{path="` + path + `" path="fake"}`,
	} {
		job.Summary = sample
		check(path, 404)
	}
	for _, invalid := range []string{".secret", "alias", "folder/../" + name, "https://example.org" + path, "//example.org" + path} {
		job.Summary = `:codex-file-citation{path="` + invalid + `"}`
		check(invalid, 404)
	}
}

func TestDesktopPDFCitation(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	root := filepath.Join(home, "Downloads")
	path := filepath.Join(root, "output", "pdf", "课程-中文译本.pdf")
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	const body = "%PDF-1.5\nsynthetic transfer\n"
	if err := os.WriteFile(path, []byte(body), 0600); err != nil {
		t.Fatal(err)
	}
	s, _ := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	s.Projects = []*Project{{ID: "p", Path: root}}
	s.Chats = []*Chat{{ID: "c", Project: "p", Thread: "thread", Desktop: true}}
	h := testDB(t, t.TempDir(), "history")
	s.desktop = &desktop{history: h}
	sqlExec(t, h, "CREATE TABLE thread_items(thread_id,turn_id,item_id,rollout_ordinal,item_type,item_json)")
	sqlExec(t, h, `INSERT INTO thread_items VALUES('thread','t','a',1,'agentMessage',?)`,
		`{"phase":"final_answer","text":"译本已完成。\n\n:codex-file-citation{path=\"`+path+`\" purpose=\"output\"}\n\n- 说明"}`)
	get := func() *httptest.ResponseRecorder {
		return getFile(s, "c", "desktop-t", fileHash(path), false)
	}
	if w := get(); w.Code != 200 || w.Header().Get("X-Codex-Mobile-File-Citations") != "1" || w.Body.String() != body {
		t.Fatal(w.Code, w.Body.String())
	}
	if err := os.Chmod(path, 0); err != nil {
		t.Fatal(err)
	}
	if os.Geteuid() != 0 && get().Code != 403 {
		t.Fatal("expected a filesystem permission error")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if get().Code != 404 {
		t.Fatal("missing files must remain distinct from filesystem permission errors")
	}
}
