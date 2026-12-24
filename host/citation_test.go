package main

import (
	"context"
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
