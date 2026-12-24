package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/png"
	"mime"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func getFile(s *Store, chat, job, ref string, preview bool) *httptest.ResponseRecorder {
	q := url.Values{"chat": {chat}, "job": {job}, "ref": {ref}}
	if preview {
		q.Set("preview", "1")
	}
	r := httptest.NewRequest("GET", "/v1/file?"+q.Encode(), nil)
	r.RemoteAddr = "127.0.0.1:6000"
	r.Header.Set("Authorization", "Bearer test")
	w := httptest.NewRecorder()
	s.api("test").ServeHTTP(w, r)
	return w
}

func TestLinkedFiles(t *testing.T) {
	if linkedPath("![示例](成品 图.png)", fileHash("成品 图.png")) != "成品 图.png" {
		t.Fatal("space in path")
	}
	ctx := context.Background()
	s, _ := load(ctx, filepath.Join(t.TempDir(), "state"), nil)
	root := t.TempDir()
	s.Projects = []*Project{{ID: "p", Path: root}}
	s.Chats = []*Chat{{ID: "c", Project: "p"}, {ID: "d", Project: "p"}}
	j := &Job{ID: "one", Chat: "c", Status: "completed"}
	s.Jobs = []*Job{j}
	body := []byte("中文文件\n")
	name := "提示 词(1).md"
	path := filepath.Join(root, name)
	if err := os.WriteFile(path, body, 0600); err != nil {
		t.Fatal(err)
	}
	for dest, key := range map[string]string{
		(&url.URL{Scheme: "file", Path: path}).String(): path,
		"<" + path + ">": path,
		"sandbox:" + (&url.URL{Path: path}).String() + "#L22": path,
		"./提示%20词(1).md":                                      "./提示%20词(1).md",
		"./提示%20词(1).md:123:3":                                "./" + name + ":123:3",
	} {
		j.Summary = "正文 **加粗** [提示词](" + dest + ") · [外部](https://example.org/x)"
		w := getFile(s, "c", "one", fileHash(key), false)
		_, params, err := mime.ParseMediaType(w.Header().Get("Content-Disposition"))
		if w.Code != 200 || !bytes.Equal(w.Body.Bytes(), body) || err != nil || params["filename"] != name || w.Header().Get("Cache-Control") != "no-store" {
			t.Errorf("%s: %d %q %v %v", dest, w.Code, w.Body, params, err)
		}
	}
	j.Summary = "[提示词](提示%20词(1).md)"
	if w := getFile(s, "c", "one", fileHash(name), true); w.Code != 415 {
		t.Error("served text for image request", w.Code)
	}

	r := httptest.NewRequest("GET", "/v1/file?chat=c&job=one&ref="+fileHash(name), nil)
	r.RemoteAddr = "127.0.0.1:6000"
	w := httptest.NewRecorder()
	s.api("test").ServeHTTP(w, r)
	if w.Code != 401 {
		t.Fatal("unauthorized access")
	}
	j.Summary = "[提示词](提示%20词(1).md)"
	for _, args := range [][3]string{{"d", "one", name}, {"c", "other", name}, {"c", "one", path}, {"c", "one", "unlisted"}} {
		if w := getFile(s, args[0], args[1], fileHash(args[2]), false); w.Code != 404 {
			t.Error("unbound file", args)
		}
	}
	s.Chats[0].Hidden = true
	if getFile(s, "c", "one", fileHash(name), false).Code != 404 {
		t.Fatal("hidden chat")
	}
	s.Chats[0].Hidden = false
	if err := os.Symlink(path, filepath.Join(root, "alias")); err != nil {
		t.Fatal(err)
	}
	for _, target := range []string{"unlisted", ".secret"} {
		if err := os.WriteFile(filepath.Join(root, filepath.Base(target)), body, 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(s.file, body, 0600); err != nil {
		t.Fatal(err)
	}
	j.Items = []Item{{Kind: "tool", Text: "[x](unlisted)"}, {Kind: "steer", Text: "[x](unlisted)"}}
	for msg, key := range map[string]string{
		"[x](alias)": "alias", "[x](.secret)": ".secret", "[x](nested/../unlisted)": "nested/../unlisted",
		"[x](" + s.file + ")": s.file, "[x](https://example.org/unlisted)": "unlisted",
		"`[x](unlisted)`": "unlisted", "unlisted": "unlisted", "[x](.)": ".",
	} {
		j.Summary = msg
		if getFile(s, "c", "one", fileHash(key), false).Code != 404 {
			t.Error("unexpected file", msg)
		}
	}
	if err := os.Truncate(path, downloadLimit+1); err != nil {
		t.Fatal(err)
	}
	j.Summary = "[x](提示%20词(1).md)"
	if getFile(s, "c", "one", fileHash(name), false).Code != 413 {
		t.Error("oversize file")
	}
}

func TestDownloadImage(t *testing.T) {
	s, _ := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	root := t.TempDir()
	s.Projects = []*Project{{ID: "p", Path: root}}
	s.Chats = []*Chat{{ID: "c", Project: "p"}}
	path := filepath.Join(root, "art.png")
	var pic bytes.Buffer
	if err := png.Encode(&pic, image.NewRGBA(image.Rect(0, 0, 1050, 1400))); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, pic.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	j := &Job{ID: "one", Chat: "c", Status: "running"}
	s.Jobs = []*Job{j}
	var e event
	e.Item.Type, e.Item.ID, e.Item.SavedPath = "imageGeneration", "img", path
	s.observe(j, "item/completed", e)
	check := func() {
		w := getFile(s, "c", "one", fileHash(path), true)
		cfg, _, err := image.DecodeConfig(w.Body)
		if err != nil || cfg.Width != 720 || cfg.Height != 960 {
			t.Fatal(w.Code, cfg, err)
		}
		original := getFile(s, "c", "one", fileHash(path), false)
		if !bytes.Equal(original.Body.Bytes(), pic.Bytes()) {
			t.Fatal("modified original")
		}
	}
	check()
	j.Items = nil
	j.Summary = "![art](" + path + ")"
	check()
}

func TestDesktopImageDownload(t *testing.T) {
	ctx := context.Background()
	s, _ := load(ctx, filepath.Join(t.TempDir(), "state"), nil)
	root := t.TempDir()
	s.Projects = []*Project{{ID: "p", Path: root}}
	s.Chats = []*Chat{{ID: "c", Project: "p", Thread: "thread", Desktop: true}}
	h := testDB(t, t.TempDir(), "history")
	s.desktop = &desktop{history: h}
	sqlExec(t, h, "CREATE TABLE thread_items(thread_id,turn_id,item_id,rollout_ordinal,item_type,item_json)")
	pic := fixturePhoto(t)
	encoded := base64.StdEncoding.EncodeToString(pic)
	sqlExec(t, h, `INSERT INTO thread_items VALUES('thread','t','u',0,'userMessage',?),
	('thread','t','g',1,'imageGeneration',?),('thread','t','a',2,'agentMessage',?)`,
		`{"content":[{"type":"image","url":"data:image/png;base64,`+encoded+`"}]}`,
		`{"result":"`+encoded+`","revisedPrompt":"private"}`, `{"text":"[doc](note.txt)"}`)
	tx, err := h.Begin()
	if err != nil {
		t.Fatal(err)
	}
	j := &Job{Turn: "t"}
	if err = fillTurn(ctx, tx, "thread", j, nil); err != nil {
		t.Fatal(err)
	}
	tx.Rollback()
	raw, _ := json.Marshal(j)
	if strings.Contains(string(raw), encoded) || strings.Contains(string(raw), "private") || len(j.Attachments) != 1 || len(j.Items[0].Attachments) != 1 {
		t.Fatal("bad image metadata")
	}
	for _, a := range []Attachment{j.Attachments[0], j.Items[0].Attachments[0]} {
		w := getFile(s, "c", "desktop-t", a.Ref, false)
		if !bytes.Equal(w.Body.Bytes(), pic) {
			t.Fatal("image unavailable", w.Code)
		}
	}
	if err = os.WriteFile(filepath.Join(root, "note.txt"), []byte("ok"), 0600); err != nil {
		t.Fatal(err)
	}
	if w := getFile(s, "c", "desktop-t", fileHash("note.txt"), false); w.Body.String() != "ok" {
		t.Fatal(w.Code)
	}
	// A mobile result from an older host replaces the native history slot.
	// Keep the generated image visible and downloadable under its mobile job ID.
	s.Jobs = []*Job{{Chat: "c", ID: "mobile", Turn: "t", Status: "completed", Summary: "done"}}
	page := s.snapshot("c", 20, &streamState{known: map[string]string{}}, []*Job{j}, false, nil)
	var snap Snapshot
	if err = json.Unmarshal(page, &snap); err != nil || len(snap.Jobs) != 1 || len(snap.Jobs[0].Items) != 1 || len(s.Jobs[0].Items) != 0 {
		t.Fatal("failed to supplement mobile job", err)
	}
	if w := getFile(s, "c", "mobile", snap.Jobs[0].Items[0].Attachments[0].Ref, false); !bytes.Equal(w.Body.Bytes(), pic) {
		t.Fatal("missing mobile generation")
	}
	sqlExec(t, h, `DELETE FROM thread_items`)
	if getFile(s, "c", "desktop-t", fileHash("note.txt"), false).Code != 404 {
		t.Fatal("stale grant")
	}
}

func TestOutputLocations(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("CODEX_HOME", filepath.Join(home, ".codex"))
	t.Setenv("TMPDIR", t.TempDir())
	s, _ := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	j := &Job{ID: "one", Chat: "c", Status: "completed"}
	s.Jobs = []*Job{j}
	s.Chats = []*Chat{{ID: "c", Project: "p"}}
	s.Projects = []*Project{{ID: "p", Path: filepath.Join(home, "Downloads")}}
	for _, rel := range []string{"Downloads/output.png", "Desktop/archive.zip", "Documents/note.txt", ".codex/generated_images/thread/result.png", "unrelated/note.txt", ".codex/private.json"} {
		path := filepath.Join(home, rel)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(rel), 0600); err != nil {
			t.Fatal(err)
		}
		for _, dest := range []string{path, "~/" + rel} {
			j.Summary = "[open](" + dest + ")"
			w := getFile(s, j.Chat, j.ID, fileHash(dest), false)
			if strings.HasPrefix(rel, "unrelated") || rel == ".codex/private.json" {
				if w.Code != 404 {
					t.Fatal("outside supported directories", dest)
				}
			} else if w.Body.String() != rel {
				t.Fatal("missing output", dest, w.Code)
			}
		}
	}
}
