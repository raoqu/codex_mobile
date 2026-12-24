package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// Talk to a second, independent desktop App Server in a disposable CODEX_HOME.
// Its first turn must see the mobile prompt, and vice versa after a restart.
func TestMobileDesktopRoundTrip(t *testing.T) {
	if _, err := os.Stat(bundledCLI); err != nil {
		t.Skip("desktop app not installed")
	}
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	root := filepath.Join(home, "project")
	if err = os.Mkdir(root, 0700); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 35*time.Second)
	defer cancel()
	var calls atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasSuffix(r.URL.Path, "/responses") {
			http.NotFound(w, r)
			return
		}
		b, _ := io.ReadAll(r.Body)
		n := calls.Add(1)
		if !strings.Contains(string(b), "first-on-phone") || n >= 2 && !strings.Contains(string(b), "second-on-desktop") {
			t.Error("thread lost its prior context")
		}
		fixtureAnswer(w, n)
	}))
	defer srv.Close()
	// Use native project and thread methods without reading a real sidebar.
	desktopClient := func(work func(func(string, object) object)) {
		cmd := fixtureServer(ctx, bundledCLI, home, srv.URL)
		in, err := cmd.StdinPipe()
		if err != nil {
			t.Fatal(err)
		}
		out, err := cmd.StdoutPipe()
		if err != nil {
			t.Fatal(err)
		}
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		defer func() { in.Close(); cmd.Wait() }()
		enc, dec := json.NewEncoder(in), json.NewDecoder(out)
		next := 0
		rpc := func(method string, params object) object {
			next++
			if err := enc.Encode(object{"id": next, "method": method, "params": params}); err != nil {
				t.Fatal(err)
			}
			var result object
			for {
				var msg struct {
					ID     int
					Method string
					Result object
					Error  *struct{ Message string }
					Params struct{ Turn turn }
				}
				if err := dec.Decode(&msg); err != nil {
					t.Fatal(method, err)
				}
				if msg.Error != nil {
					t.Fatal(method, msg.Error.Message)
				}
				if msg.ID == next {
					result = msg.Result
					if method != "turn/start" {
						return result
					}
				}
				if method == "turn/start" && msg.Method == "turn/completed" {
					if msg.Params.Turn.Status != "completed" {
						t.Fatal("desktop turn failed")
					}
					return result
				}
			}
		}
		rpc("initialize", object{"clientInfo": object{"name": "Codex Desktop", "version": "test"}, "capabilities": object{"experimentalApi": true}})
		if err := enc.Encode(object{"method": "initialized", "params": object{}}); err != nil {
			t.Fatal(err)
		}
		work(rpc)
	}
	var pid string
	desktopClient(func(call func(string, object) object) {
		pid = call("project/create", object{"name": "Fixture", "roots": []object{{"path": root}}, "idempotencyKey": "fixture"})["project"].(object)["id"].(string)
	})
	sqlExec(t, testDB(t, home, ".codex-global-state.sqlite"), "CREATE TABLE settings(scope,key,value)")
	dir := t.TempDir()
	d, err := openDesktop(home, dir, bundledCLI)
	if err != nil {
		t.Fatal(err)
	}
	defer d.close()
	state := filepath.Join(dir, "state")
	boot := func() *Store {
		s, err := load(ctx, state, func(ctx context.Context, s *Store, r *run) error {
			if r.projectID != pid || r.desktop != d {
				t.Error("missing desktop project")
			}
			return session(ctx, s, r, fixtureServer(ctx, bundledCLI, home, srv.URL))
		})
		if err != nil {
			t.Fatal(err)
		}
		s.desktop = d
		s.refreshDesktop()
		if s.syncIssue != "" || s.project("mac-"+pid) == nil {
			t.Fatal("project load failed", s.syncIssue)
		}
		return s
	}
	s := boot()
	id, err := s.act(ctx, Action{Op: "new", Project: "mac-" + pid, Text: "Phone title"})
	if err != nil {
		t.Fatal(err)
	}
	if calls.Load() != 0 || s.chat(id).Thread != "" {
		t.Fatal("starting a draft ran a model")
	}
	if _, err = s.act(ctx, Action{Op: "mode", Chat: id, Text: "parallel"}); err != nil {
		t.Fatal(err)
	}
	send := func(prompt string) {
		if _, err := s.act(ctx, Action{Op: "enqueue", Chat: id, Text: prompt}); err != nil {
			t.Fatal(err)
		}
		s.workers.Wait()
		j := s.Jobs[len(s.Jobs)-1]
		if j.Status != "completed" {
			t.Fatalf("%s: %s", j.Status, j.Error)
		}
		s.refreshDesktop()
	}
	send("first-on-phone")
	c := s.chat(id)
	if len(s.Chats) != 1 || c == nil || !c.Desktop || c.ReadOnly || c.Title != "Phone title" || c.Mode != "parallel" {
		t.Fatalf("not promoted: %+v", c)
	}
	tid := c.Thread
	desktopClient(func(call func(string, object) object) {
		rows := call("thread/list", object{"projectId": pid, "sourceKinds": []string{"vscode"}})["data"].([]any)
		if len(rows) != 1 || rows[0].(object)["id"] != tid || rows[0].(object)["name"] != "Phone title" {
			t.Fatal("not listed under the native project")
		}
		call("thread/resume", object{"threadId": tid, "cwd": root, "excludeTurns": true})
		call("thread/name/set", object{"threadId": tid, "name": "Desktop edit"})
		call("turn/start", object{"threadId": tid, "input": input("second-on-desktop")})
	})
	s = boot()
	if c := s.chat(id); c == nil || c.Title != "Desktop edit" || c.Mode != "parallel" || c.Thread != tid {
		t.Fatalf("lost binding: %+v", c)
	}
	verify := func(prompt ...string) {
		b, _ := s.view(ctx, id, 20, &streamState{known: map[string]string{}})
		var v Snapshot
		if err := json.Unmarshal(b, &v); err != nil || len(v.Jobs) != len(prompt) || len(v.Chats) != 1 {
			t.Fatalf("bad timeline length %d: %v", len(v.Jobs), err)
		}
		for i, j := range v.Jobs {
			if j.Prompt != prompt[i] || j.Chat != id || j.Summary != "fixture answer" {
				t.Fatalf("wrong turn %d: %+v", i, j)
			}
		}
	}
	verify("first-on-phone", "second-on-desktop")
	send("third-on-phone")
	verify("first-on-phone", "second-on-desktop", "third-on-phone")
	desktopClient(func(call func(string, object) object) {
		rows := call("thread/list", object{"projectId": pid})["data"].([]any)
		if len(rows) != 1 || rows[0].(object)["id"] != tid || rows[0].(object)["name"] != "Desktop edit" {
			t.Fatal("phone created a new thread or overwrote the desktop name")
		}
		call("thread/archive", object{"threadId": tid})
		s.refreshDesktop()
		if c := s.chat(id); c == nil || !c.Hidden || !c.ReadOnly {
			t.Fatal("archived mobile thread was not hidden")
		}
		call("thread/unarchive", object{"threadId": tid})
	})
	s.refreshDesktop()
	if c := s.chat(id); c == nil || c.Hidden || c.ReadOnly || c.Mode != "parallel" {
		t.Fatalf("lost restored mobile thread: %+v", c)
	}
	verify("first-on-phone", "second-on-desktop", "third-on-phone")
	if calls.Load() != 3 || s.chat(id).Thread != tid {
		t.Fatal("extra call or duplicate thread")
	}
}
