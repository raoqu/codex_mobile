package main

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/png"
	"io"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

func fixturePhoto(t *testing.T) []byte {
	t.Helper()
	var pic bytes.Buffer
	if err := png.Encode(&pic, image.NewRGBA(image.Rect(0, 0, 64, 64))); err != nil {
		t.Fatal(err)
	}
	return pic.Bytes()
}

func sendFiles(t *testing.T, s *Store, op object, parts ...[]byte) *httptest.ResponseRecorder {
	t.Helper()
	var data bytes.Buffer
	mw := multipart.NewWriter(&data)
	p, _ := mw.CreateFormField("action")
	if err := json.NewEncoder(p).Encode(op); err != nil {
		t.Fatal(err)
	}
	for _, b := range parts {
		p, _ = mw.CreateFormField("file")
		if _, err := p.Write(b); err != nil {
			t.Fatal(err)
		}
	}
	mw.Close()
	r := httptest.NewRequest("POST", "/v1/action/attachments", &data)
	r.RemoteAddr = "127.0.0.1:6000"
	r.Header.Set("Content-Type", mw.FormDataContentType())
	r.Header.Set("Authorization", "Bearer test")
	w := httptest.NewRecorder()
	s.api("test").ServeHTTP(w, r)
	return w
}

func TestAttachmentLifecycle(t *testing.T) {
	home := t.TempDir()
	ctx, cancel := context.WithCancel(context.Background())
	cancel() // Preserve the pending queue for a synthetic restart.
	s, _ := load(ctx, filepath.Join(home, "state"), nil)
	s.Projects = []*Project{{ID: "p", Mode: "parallel"}}
	photo := fixturePhoto(t)
	file := []byte("test fixture\r\n\x00")
	action := object{"op": "new", "id": "first", "project": "p", "prompt": "compare", "files": []object{{"name": "中文 note.txt"}, {"name": "photo.png", "image": true}, {"name": "中文 note.txt"}}}
	second := []byte("test fixture 2")
	for _, code := range []int{200, 200, 409} {
		if code == 409 {
			second = []byte("changed")
		}
		w := sendFiles(t, s, action, file, photo, second)
		if w.Code != code {
			t.Fatalf("receipt: %d %s", w.Code, w.Body)
		}
	}
	dirs, err := os.ReadDir(s.attachmentRoot())
	if err != nil || len(dirs) != 1 || len(s.Jobs) != 1 || len(s.Chats) != 1 {
		t.Fatal("retry duplicated task or files", err)
	}
	action = object{"op": "enqueue", "chat": s.Chats[0].ID, "id": "again", "text": "look", "files": []object{{"name": "sample.txt"}}}
	if w := sendFiles(t, s, action, file); w.Code != 200 {
		t.Fatal(w.Body.String())
	}
	stored, err := load(ctx, s.file, nil)
	if err != nil || len(stored.Jobs) != 2 || len(stored.Jobs[0].Attachments) != 3 || len(stored.Jobs[1].Attachments) != 1 {
		t.Fatal("restart lost attachment metadata", err)
	}
	j := stored.Jobs[0]
	inputs, err := stored.taskInput(j.Prompt, j.Attachments)
	if err != nil || len(inputs) != 2 || inputs[1]["type"] != "localImage" {
		t.Fatal("missing image", err)
	}
	text := inputs[0]["text"].(string)
	if strings.Count(text, "中文 note.txt") != 2 || strings.Contains(text, "photo.png") {
		t.Fatal(text)
	}
	for i, want := range [][]byte{file, photo, []byte("test fixture 2")} {
		ref := j.Attachments[i].Batch + "-" + strconv.Itoa(i)
		w := getFile(stored, j.Chat, j.ID, ref, false)
		if w.Code != 200 || !bytes.Equal(w.Body.Bytes(), want) {
			t.Fatal("wrong attachment after restart", i, w.Code)
		}
		if w = getFile(stored, j.Chat, "again", ref, false); w.Code != 404 {
			t.Fatal("cross-task access")
		}
	}
	imagePath := inputs[1]["path"].(string)
	j.Summary = generatedImage(imagePath)
	if w := getFile(stored, j.Chat, j.ID, fileHash(imagePath), false); !bytes.Equal(w.Body.Bytes(), photo) {
		t.Fatal("could not open a link to the original photo")
	}
	stored.Jobs[1].Summary = j.Summary
	if getFile(stored, j.Chat, "again", fileHash(imagePath), false).Code != 404 {
		t.Fatal("linked attachment from unrelated task")
	}
	info, err := os.Stat(imagePath)
	if err != nil || info.Mode().Perm() != 0600 {
		t.Fatal("image permissions", err)
	}
	if err = os.WriteFile(imagePath, make([]byte, len(photo)), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := stored.taskInput(j.Prompt, j.Attachments); err == nil {
		t.Fatal("same-size edit went unnoticed")
	}
	if w := getFile(stored, j.Chat, j.ID, j.Attachments[1].Batch+"-1", false); w.Code != 404 {
		t.Fatal("mutated attachment returned")
	}
	if err = os.Remove(imagePath); err != nil {
		t.Fatal(err)
	}
	if _, err := stored.taskInput(j.Prompt, j.Attachments); err == nil {
		t.Fatal("missing file silently dropped")
	}
}

func TestRejectBadAttachments(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	s, _ := load(ctx, filepath.Join(t.TempDir(), "state"), nil)
	s.Projects = []*Project{{ID: "p"}}
	for _, test := range []struct {
		op    string
		names []object
		parts [][]byte
	}{
		{"new", []object{{"name": "../state"}}, [][]byte{{1}}},
		{"new", []object{{"name": "x\r\ny.txt"}}, [][]byte{{1}}},
		{"new", []object{{"name": "x.jpg", "image": true}}, [][]byte{{1}}},
		{"new", []object{{"name": "x.png", "image": true}}, [][]byte{fixturePhoto(t)[:36]}},
		{"new", []object{{"name": "x"}}, nil},
		{"new", []object{{"name": "x"}}, [][]byte{{1}, {2}}},
		{"new", []object{{"name": "x"}}, [][]byte{make([]byte, fileLimit+1)}},
		{"new", make([]object, 9), nil},
		{"archive", []object{{"name": "x"}}, [][]byte{{1}}},
	} {
		action := object{"op": test.op, "project": "p", "prompt": "sample", "id": "id", "files": test.names}
		if w := sendFiles(t, s, action, test.parts...); w.Code != 400 {
			t.Fatal("accepted invalid batch", w.Code)
		}
	}
	dirs, _ := os.ReadDir(s.attachmentRoot())
	if len(dirs) != 0 || len(s.Jobs) != 0 || len(s.Chats) != 0 {
		t.Fatal("partial upload persisted")
	}
}

func TestRejectedSteerDiscardsUpload(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	s, _ := load(ctx, filepath.Join(t.TempDir(), "state"), nil)
	s.Chats = []*Chat{{ID: "c"}}
	r := &run{job: &Job{ID: "active", Turn: "running"}, commands: make(chan control), done: make(chan struct{})}
	s.active["c"] = r
	go func() {
		select {
		case c := <-r.commands:
			c.reply <- invalid
		case <-ctx.Done():
		}
	}()
	w := sendFiles(t, s, object{"op": "steer", "text": "help", "id": "new", "chat": "c", "job": "active", "files": []object{{"name": "guide.txt"}}}, []byte("sample"))
	dirs, err := os.ReadDir(s.attachmentRoot())
	if w.Code != 409 || err != nil || len(dirs) != 0 {
		t.Fatal("rejected upload left files behind", w.Code, err)
	}
}

// Exercise each local App Server version against a loopback-only Responses fixture.
func TestAttachmentProtocol(t *testing.T) {
	for _, prog := range []string{"codex", bundledCLI} {
		if prog == bundledCLI {
			if _, err := os.Stat(prog); err != nil {
				continue
			}
		}
		name := "cli"
		if prog == bundledCLI {
			name = "desktop"
		}
		t.Run(name, func(t *testing.T) {
			home := t.TempDir()
			ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
			defer cancel()
			s, _ := load(ctx, filepath.Join(home, "state"), nil)
			s.fullAccess = true
			// Use a blocked serial queue to exercise the real upload handler first.
			c := &Chat{ID: "c", Project: "p"}
			s.Chats = []*Chat{c}
			s.Projects = []*Project{{ID: "p", Mode: "serial"}}
			s.active[c.ID] = &run{}
			action := object{"op": "enqueue", "chat": "c", "text": "read-both", "id": "turn", "files": []object{{"name": "sample.txt"}, {"name": "photo.png", "image": true}}}
			w := sendFiles(t, s, action, []byte("fixture data"), fixturePhoto(t))
			if w.Code != 200 {
				t.Fatal(w.Body.String())
			}
			delete(s.active, c.ID)
			j := s.Jobs[0]
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if !strings.HasSuffix(r.URL.Path, "/responses") {
					http.NotFound(w, r)
					return
				}
				b, _ := io.ReadAll(r.Body)
				for _, v := range []string{"read-both", "sample.txt", "input_image", "data:image/"} {
					if !bytes.Contains(b, []byte(v)) {
						t.Errorf("missing %q in model input", v)
					}
				}
				fixtureAnswer(w, 1)
			}))
			defer server.Close()
			cmd := fixtureServer(ctx, prog, home, server.URL)
			if err := session(ctx, s, &run{path: home, job: j}, cmd); err != nil {
				t.Fatal(err)
			}
		})
	}
}
