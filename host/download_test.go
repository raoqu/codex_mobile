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

func TestPaddedFileDestinations(t *testing.T) {
	// Foundation strips literal padding inside <...> before decoding the URL.
	for _, tc := range []struct{ message, key, want string }{
		{"[查看截图](< /tmp/share-hosts-1.43.png >)", "/tmp/share-hosts-1.43.png", "/tmp/share-hosts-1.43.png"},
		{"![图](<\t.local/share/成品 图.png  >)", ".local/share/成品 图.png", ".local/share/成品 图.png"},
		{"[图](< file:///tmp/成品%20图.png >)", "/tmp/成品%20图.png", "/tmp/成品 图.png"},
		{"[图](< %20name.png%20 >)", " name.png ", " name.png "},
		{"[图](<&#32;name.png&#32;>)", " name.png ", " name.png "},
		{"[图](< %20name.png%20 >)", "name.png", ""},
		{"[图](< https://example.org/tmp/photo.png >)", "/tmp/photo.png", ""},
		{"`[图](< /tmp/photo.png >)`", "/tmp/photo.png", ""},
	} {
		if got := linkedPath(tc.message, fileHash(tc.key)); got != tc.want {
			t.Errorf("%q with key %q: got %q, want %q", tc.message, tc.key, got, tc.want)
		}
	}
}

func TestSymlinkProjectFiles(t *testing.T) {
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	// The target is not implicitly authorized by the per-user temp root.
	t.Setenv("TMPDIR", t.TempDir())
	root := filepath.Join(base, "external drive", "repo")
	alias := filepath.Join(base, "project")
	private := filepath.Join(base, "host")
	for _, dir := range []string{root, private} {
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(root, alias); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{filepath.Join(root, "report.md"), filepath.Join(root, ".secret"), filepath.Join(private, "report.md")} {
		if err := os.WriteFile(path, []byte("output"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink("report.md", filepath.Join(root, "nested")); err != nil {
		t.Fatal(err)
	}
	s, _ := load(context.Background(), filepath.Join(private, "state"), nil)
	s.Projects = []*Project{{ID: "p", Path: alias}}
	s.Chats = []*Chat{{ID: "c", Project: "p"}}
	j := &Job{ID: "one", Chat: "c", Status: "completed"}
	s.Jobs = []*Job{j}
	check := func(path string, code int) {
		t.Helper()
		j.Summary = "[output](<" + path + ">)"
		w := getFile(s, j.Chat, j.ID, fileHash(path), false)
		if w.Code != code || code == 200 && w.Body.String() != "output" {
			t.Errorf("%s: %d %q", path, w.Code, w.Body)
		}
	}
	for _, prefix := range []string{"", alias, root} {
		check(filepath.Join(prefix, "report.md"), 200)
		check(filepath.Join(prefix, "nested"), 404)
		check(filepath.Join(prefix, ".secret"), 404)
	}
	for _, dst := range []string{private, "/"} {
		if err := os.Remove(alias); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(dst, alias); err != nil {
			t.Fatal(err)
		}
		check("report.md", 404)
		check(filepath.Join(alias, root, "report.md"), 404)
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

func TestProjectDeliverables(t *testing.T) {
	s, _ := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	root := t.TempDir()
	s.Projects = []*Project{{ID: "p", Path: root}}
	s.Chats = []*Chat{{ID: "c", Project: "p"}}
	j := &Job{ID: "one", Chat: "c", Status: "completed"}
	s.Jobs = []*Job{j}
	write := func(rel string, data []byte) {
		t.Helper()
		path := filepath.Join(root, rel)
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, data, 0600); err != nil {
			t.Fatal(err)
		}
	}
	request := func(path string, preview bool) *httptest.ResponseRecorder {
		t.Helper()
		j.Summary = "[打开](" + path + ")"
		return getFile(s, j.Chat, j.ID, fileHash(path), preview)
	}
	picture := fixturePhoto(t)
	for _, rel := range []string{".local/share/settings.png", ".local/files-test/verified/photo.png"} {
		write(rel, picture)
		for _, path := range []string{rel, filepath.Join(root, rel)} {
			for _, preview := range []bool{true, false} {
				w := request(path, preview)
				if w.Code != 200 || !bytes.Equal(w.Body.Bytes(), picture) {
					t.Fatalf("%s: %d", path, w.Code)
				}
			}
		}
	}
	for _, rel := range []string{".local/dev/pair.png", ".local/share/pair.json", ".local/share/.private.png", ".local/.private/verified/test.png", ".local/share/nested/file.png", ".git/share/file.png", "other/.local/share/file.png"} {
		write(rel, picture)
		if request(rel, false).Code != 404 {
			t.Error("hidden data", rel)
		}
	}
	write(".local/share/fake.png", []byte("not a picture"))
	if request(".local/share/fake.png", false).Code != 404 {
		t.Error("unchecked image data")
	}
	if err := os.Symlink("settings.png", filepath.Join(root, ".local/share/alias.png")); err != nil {
		t.Fatal(err)
	}
	if request(".local/share/alias.png", false).Code != 404 {
		t.Error("screenshot alias")
	}

	const bundle = "dist/iphoneos/Example.app"
	const ipa = "dist/iphoneos/Example.ipa"
	write(bundle+"/private", []byte("not an archive"))
	if request(bundle, false).Code != 404 {
		t.Error("bundle without package")
	}
	payload := bytes.Repeat([]byte("package"), 100000)
	write(ipa, payload)
	for _, path := range []string{bundle, filepath.Join(root, bundle), ipa} {
		w := request(path, false)
		_, params, err := mime.ParseMediaType(w.Header().Get("Content-Disposition"))
		if w.Code != 200 || !bytes.Equal(w.Body.Bytes(), payload) || err != nil || params["filename"] != "Example.ipa" {
			t.Fatalf("bad package: %d %v %v", w.Code, params, err)
		}
	}
	if getFile(s, j.Chat, j.ID, fileHash(bundle), false).Code != 404 {
		t.Error("unlisted bundle")
	}
	write("elsewhere/Example.app/private", nil)
	write("elsewhere/Example.ipa", payload)
	if request("elsewhere/Example.app", false).Code != 404 {
		t.Error("arbitrary directory")
	}
	if err := os.Remove(filepath.Join(root, ipa)); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("Example.app/private", filepath.Join(root, ipa)); err != nil {
		t.Fatal(err)
	}
	if request(bundle, false).Code != 404 {
		t.Error("package alias")
	}
}
