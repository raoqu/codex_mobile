package main

import (
	"bufio"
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

func TestParseTitle(t *testing.T) {
	if got := parseTitle(`{"title":" 修复会话同步 "}`); got != "修复会话同步" {
		t.Fatal("valid short title lost", got)
	}
	for _, raw := range []string{"no json", `{}`, `{"title":" "}`, `{"title":"a\nb"}`, `{"title":"` + strings.Repeat("长", 65) + `"}`} {
		if got := parseTitle(raw); got != "" {
			t.Fatalf("invalid title replaced the first message: %q", got)
		}
	}
}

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
	physical := filepath.Join(home, "external drive")
	root := filepath.Join(home, "project")
	if err = os.Mkdir(physical, 0700); err != nil {
		t.Fatal(err)
	}
	if err = os.Symlink(filepath.Base(physical), root); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 35*time.Second)
	defer cancel()
	var calls, titles atomic.Int64
	release := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasSuffix(r.URL.Path, "/responses") {
			http.NotFound(w, r)
			return
		}
		b, _ := io.ReadAll(r.Body)
		if strings.Contains(string(b), "拟一个简短") {
			if !strings.Contains(string(b), "first-on-phone") || strings.Contains(string(b), "legacy fallback") {
				t.Error("title should use only the first prompt")
			}
			titles.Add(1)
			select {
			case <-release:
			case <-ctx.Done():
				return
			}
			fixtureStream(w, 99, `{"title":"Phone title"}`, nil)
			return
		}
		n := calls.Add(1)
		if n == 5 && (!strings.Contains(string(b), "third-on-phone") || !strings.Contains(string(b), "continue-in-branch")) {
			t.Error("fork lost recent history or retry input")
		}
		if n == 4 {
			if !strings.Contains(string(b), "new-desktop-chat") || strings.Contains(string(b), "first-on-phone") {
				t.Error("expected a separate desktop thread")
			}
		} else if !strings.Contains(string(b), "first-on-phone") || n >= 2 && !strings.Contains(string(b), "second-on-desktop") {
			t.Error("thread lost its prior context")
		}
		fixtureStream(w, n, "fixture answer", func() {
			select {
			case <-release:
			case <-ctx.Done():
			case <-r.Context().Done():
			}
		})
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
			if r.projectID != pid || r.desktop != d || r.rootInfo == nil {
				t.Error("missing desktop project or directory identity")
			}
			if err := s.prepareWorkspace(ctx, r); err != nil {
				return err
			}
			if r.path != physical || r.projectPath != root {
				t.Error("lost the physical workspace or the original project path")
			}
			return session(ctx, s, r, fixtureServer(ctx, bundledCLI, home, srv.URL))
		})
		if err != nil {
			t.Fatal(err)
		}
		s.desktop = d
		s.fullAccess = true
		s.refreshDesktop()
		if s.syncIssue != "" || s.project("mac-"+pid) == nil {
			t.Fatal("project load failed", s.syncIssue)
		}
		return s
	}
	s := boot()
	defer func() { cancel(); s.workers.Wait() }()
	phone := httptest.NewServer(s.api("test"))
	defer phone.Close()
	request := func(method, path, body string) *http.Response {
		t.Helper()
		req, err := http.NewRequestWithContext(ctx, method, phone.URL+path, strings.NewReader(body))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Authorization", "Bearer test")
		res, err := phone.Client().Do(req)
		if err != nil {
			t.Fatal(err)
		}
		if res.StatusCode != http.StatusOK {
			res.Body.Close()
			t.Fatal(res.Status)
		}
		return res
	}
	body := `{"op":"new","project":"mac-` + pid + `","id":"first","text":"legacy fallback","prompt":"first-on-phone"}`
	create := func() string {
		t.Helper()
		res := request("POST", "/v1/action", body)
		defer res.Body.Close()
		var reply struct{ ID, Job string }
		if err := json.NewDecoder(res.Body).Decode(&reply); err != nil || reply.ID == "" || reply.Job != "first" {
			t.Fatal("missing create and send receipt", err)
		}
		return reply.ID
	}
	id := create()
	if create() != id {
		t.Fatal("duplicate create")
	}
	if _, err = s.act(ctx, Action{Op: "mode", Chat: id, Text: "parallel"}); err != nil {
		t.Fatal(err)
	}
	// Keep the model fixture blocked until the phone receives a partial reply.
	res := request("GET", "/v1/stream?delta=1&chat="+id, "")
	defer res.Body.Close()
	scanner := bufio.NewScanner(res.Body)
	streamed := false
	for scanner.Scan() {
		line, ok := strings.CutPrefix(scanner.Text(), "data: ")
		if !ok {
			continue
		}
		var v Snapshot
		if err := json.Unmarshal([]byte(line), &v); err != nil || len(v.Order) != 1 || v.Order[0] != "first" {
			t.Fatalf("bad first snapshot: %s", line)
		}
		for _, j := range v.Jobs {
			if j.Status != "running" || j.Chat != id || j.Prompt != "first-on-phone" {
				t.Fatalf("unexpected first turn: %+v", j)
			}
			for _, it := range j.Items {
				if it.Kind == "message" && it.Text == "fixture" {
					streamed = true
				}
			}
		}
		if streamed {
			break
		}
	}
	res.Body.Close()
	if !streamed {
		t.Fatal("no first-turn delta", scanner.Err())
	}
	s.Lock()
	fallback := s.chat(id).Title
	s.Unlock()
	if fallback != "first-on-phone" {
		t.Fatalf("missing preview: %s", fallback)
	}
	close(release)
	finish := func() {
		s.workers.Wait()
		j := s.Jobs[len(s.Jobs)-1]
		if j.Status != "completed" {
			t.Fatalf("%s: %s", j.Status, j.Error)
		}
		s.refreshDesktop()
	}
	finish()
	c := s.chat(id)
	if len(s.Chats) != 1 || c == nil || !c.Desktop || c.ReadOnly || c.Title != "Phone title" || c.Mode != "parallel" {
		t.Fatalf("not promoted: %+v title requests: %d", c, titles.Load())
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
		// The desktop still owns the thread even though the turn has completed.
		r := &run{job: &Job{Chat: id, Prompt: "not submitted"}, thread: tid, path: physical, projectID: pid, desktop: d}
		if err := session(ctx, s, r, fixtureServer(ctx, bundledCLI, home, srv.URL)); err != errWriterBusy || r.job.Turn != "" || calls.Load() != 2 {
			t.Fatalf("expected a safe busy rejection before submitting a turn: %v, calls=%d", err, calls.Load())
		}
	})
	s = boot()
	if c := s.chat(id); c == nil || c.Title != "Desktop edit" || c.Mode != "parallel" || c.Thread != tid {
		t.Fatalf("lost binding: %+v", c)
	}
	verify := func(desktop bool, prompt ...string) {
		b, _ := s.view(ctx, id, 20, &streamState{known: map[string]string{}})
		var v Snapshot
		if err := json.Unmarshal(b, &v); err != nil || len(v.Jobs) != len(prompt) || len(v.Chats) != 1 {
			t.Fatalf("bad timeline length %d: %v", len(v.Jobs), err)
		}
		if done := v.Chats[0].Completion; done == nil || done.ID != v.Jobs[len(v.Jobs)-1].Turn || done.At <= 0 || done.Desktop != desktop {
			t.Fatalf("catalog missed latest successful turn: %+v", done)
		}
		for i, j := range v.Jobs {
			if j.Prompt != prompt[i] || j.Chat != id || j.Summary != "fixture answer" {
				t.Fatalf("wrong turn %d: %+v", i, j)
			}
		}
	}
	verify(true, "first-on-phone", "second-on-desktop")
	if _, err := s.act(ctx, Action{Op: "enqueue", Chat: id, Text: "third-on-phone"}); err != nil {
		t.Fatal(err)
	}
	finish()
	verify(false, "first-on-phone", "second-on-desktop", "third-on-phone")
	desktopClient(func(call func(string, object) object) {
		rows := call("thread/list", object{"projectId": pid})["data"].([]any)
		if len(rows) != 1 || rows[0].(object)["id"] != tid || rows[0].(object)["name"] != "Desktop edit" {
			t.Fatal("phone created a new thread or overwrote the desktop name")
		}
		receipt := request("POST", "/v1/action", `{"op":"archive","chat":"`+id+`"}`)
		receipt.Body.Close()
		archived := call("thread/list", object{"projectId": pid, "archived": true})["data"].([]any)
		if len(archived) != 1 || archived[0].(object)["id"] != tid || archived[0].(object)["name"] != "Desktop edit" {
			t.Fatal("phone did not archive the correct native thread")
		}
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
	verify(false, "first-on-phone", "second-on-desktop", "third-on-phone")
	if calls.Load() != 3 || titles.Load() != 1 || s.chat(id).Thread != tid {
		t.Fatal("extra call or duplicate thread")
	}

	// A desktop-only addition should trigger the same native archive while
	// no phone is connected. Read the result from a separate App Server.
	rule := Action{Op: "autoArchive", AutoArchive: &archiveRule{Enabled: true, Keep: 1}}
	if _, err := s.act(ctx, rule); err != nil {
		t.Fatal(err)
	}
	var newer string
	desktopClient(func(call func(string, object) object) {
		created := call("thread/start", object{"cwd": root, "projectId": pid, "threadSource": "user", "historyMode": "paginated"})
		newer = created["thread"].(object)["id"].(string)
		call("turn/start", object{"threadId": newer, "input": input("new-desktop-chat")})
	})
	s = boot()
	s.autoArchiveOne()
	desktopClient(func(call func(string, object) object) {
		archived := call("thread/list", object{"projectId": pid, "archived": true})["data"].([]any)
		active := call("thread/list", object{"projectId": pid})["data"].([]any)
		if len(archived) != 1 || archived[0].(object)["id"] != tid || len(active) != 1 || active[0].(object)["id"] != newer {
			t.Fatal("automatic archive did not keep only the latest desktop thread")
		}
		rule.AutoArchive.Enabled = false
		if _, err := s.act(ctx, rule); err != nil {
			t.Fatal(err)
		}
		call("thread/unarchive", object{"threadId": tid})
	})
	s.refreshDesktop()
	s.autoArchiveOne()
	if len(s.Chats) != 2 || s.chat(id) == nil || s.chat(id).Hidden || s.chat(id).Thread != tid ||
		calls.Load() != 4 || titles.Load() != 1 {
		t.Fatal("restore after disabling the rule lost a conversation or called the model")
	}

	// A deselected desktop conversation may keep its writer indefinitely.
	// Resume must fail before submission, but a user-requested native fork
	// can continue with the full history without touching the parent's lock.
	desktopClient(func(call func(string, object) object) {
		call("thread/resume", object{"threadId": tid, "cwd": root, "excludeTurns": true})
		failed := &Job{ID: "blocked", Chat: id, Status: "failed", Prompt: "continue-in-branch", Error: errWriterBusy.Error(), WriterRetries: 7}
		s.Jobs = append(s.Jobs, failed)
		if _, err := s.act(ctx, Action{Op: "retry", Chat: id, Job: failed.ID}); err != nil {
			t.Fatal(err)
		}
		s.workers.Wait()
		last := s.Jobs[len(s.Jobs)-1]
		if !last.unsent() || last.waiting() || calls.Load() != 4 || last.ID != failed.retryID() {
			t.Fatal("still locked, expected immediate rejection before turn/start")
		}
		a := Action{Op: "forkRetry", Chat: id, Job: last.ID}
		branch, err := s.act(ctx, a)
		if err != nil || branch == id || branch == "" {
			t.Fatal("fork", branch, err)
		}
		finish()
		if c := s.chat(branch); c == nil || c.Thread == tid || c.Thread == "" || c.Title != "分支 · Desktop edit" || c.Project != s.chat(id).Project || s.chat(id).Thread != tid {
			t.Fatalf("invalid branch %+v", c)
		}
		s = boot()
		if again, err := s.act(ctx, a); err != nil || again != branch || calls.Load() != 5 {
			t.Fatal("lost reply created another branch", again, err)
		}
	})
}
