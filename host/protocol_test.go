package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// Run the installed Codex binary against a local deterministic Responses fixture.
// No account, external model, existing project or user session is used.
func TestInstalledProtocol(t *testing.T) {
	testProtocol(t, "codex", false)
}
func TestDesktopProtocol(t *testing.T) {
	if _, err := os.Stat(bundledCLI); err != nil {
		t.Skip("desktop app not installed")
	}
	testProtocol(t, bundledCLI, true)
}
func testProtocol(t *testing.T, path string, native bool) {
	bin, err := exec.LookPath(path)
	if err != nil {
		t.Fatal(err)
	}
	home := t.TempDir()
	project := filepath.Join(home, "repo")
	if err = os.Mkdir(project, 0700); err != nil {
		t.Fatal(err)
	}
	var calls atomic.Int64
	var remembered, guided atomic.Bool
	arrived := make(chan struct{})
	release := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasSuffix(r.URL.Path, "/responses") {
			http.NotFound(w, r)
			return
		}
		var body struct{ Input json.RawMessage }
		json.NewDecoder(r.Body).Decode(&body)
		if strings.Contains(string(body.Input), "first-pine") && strings.Contains(string(body.Input), "second-sky") {
			remembered.Store(true)
		}
		if strings.Contains(string(body.Input), "follow-the-river") && strings.Contains(string(body.Input), "guide.txt") && strings.Contains(string(body.Input), "input_image") {
			guided.Store(true)
		}
		n := calls.Add(1)
		if n == 1 {
			close(arrived)
			select {
			case <-release:
			case <-r.Context().Done():
				return
			case <-time.After(8 * time.Second):
				return
			}
		}
		fixtureAnswer(w, n)
	}))
	defer srv.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 35*time.Second)
	defer cancel()
	s, _ := load(ctx, filepath.Join(home, "state"), nil)
	c := &Chat{ID: "chat", Project: "p", Mode: "inherit"}
	s.Projects = []*Project{{ID: "p", Mode: defaultProjectMode}}
	s.Chats = []*Chat{c}
	for _, text := range []string{"first-pine", "second-sky", "compact"} {
		// The same stored thread must follow the Mac's current policy on resume.
		s.fullAccess = text == "second-sky"
		j := &Job{Chat: c.ID, Prompt: text, Compact: text == "compact"}
		r := &run{path: project, thread: c.Thread, job: j, commands: make(chan control)}
		if native {
			r.desktop = &desktop{home: home, bin: bin}
		}
		cmd := fixtureServer(ctx, bin, home, srv.URL)
		if text == "first-pine" {
			j.ID, j.Status = "running-job", "running"
			r.done = make(chan struct{})
			s.active[c.ID] = r
			s.Jobs = []*Job{j}
			result := make(chan error, 1)
			go func() { result <- session(ctx, s, r, cmd) }()
			select {
			case <-arrived:
			case err := <-result:
				t.Fatal(err)
			case <-ctx.Done():
				t.Fatal(ctx.Err())
			}
			// Wait for turn/start to cross the stdio boundary before steering.
			for {
				s.Lock()
				started, changed := j.Turn != "", s.changed
				s.Unlock()
				if started {
					break
				}
				select {
				case <-changed:
				case err := <-result:
					t.Fatal(err)
				case <-ctx.Done():
					t.Fatal(ctx.Err())
				}
			}
			guide := func(op string) {
				action := object{"op": op, "chat": c.ID, "job": j.ID, "id": "follow-the-river", "text": "follow-the-river", "files": []object{{"name": "guide.txt"}, {"name": "guide.png", "image": true}}}
				if w := sendFiles(t, s, action, []byte("directions"), fixturePhoto(t)); w.Code != 200 {
					t.Fatalf("attachment steer: %d %s", w.Code, w.Body)
				}
			}
			if native {
				for _, id := range []string{"keep-first", "follow-the-river", "keep-last"} {
					if id == "follow-the-river" {
						guide("enqueue")
						continue
					}
					if _, err = s.act(ctx, Action{Op: "enqueue", Chat: c.ID, ID: id, Text: id}); err != nil {
						t.Fatal(err)
					}
				}
				action := Action{Op: "steerQueued", Chat: c.ID, Job: j.ID, Queued: "follow-the-river", Text: "ignored"}
				_, err = s.act(ctx, action)
				if _, again := s.act(ctx, action); again == nil {
					t.Fatal("duplicate steer")
				}
				guide("enqueue") // idempotent retry of the original upload
				b, _ := s.view(ctx, c.ID, 20, &streamState{known: map[string]string{}})
				var snap Snapshot
				if json.Unmarshal(b, &snap) != nil || len(snap.Jobs) != 3 || snap.Chats[0].Waiting != 2 ||
					snap.Jobs[1].ID != "keep-first" || snap.Jobs[2].ID != "keep-last" {
					t.Fatalf("queue changed unexpectedly: %s", b)
				}
				stored, e := load(ctx, s.file, nil)
				if e != nil || len(stored.Jobs) != 4 || stored.Jobs[2].Status != "steered" ||
					len(stored.Jobs[0].Items) == 0 || stored.Jobs[0].Items[0].Text != action.Queued || len(stored.Jobs[0].Items[0].Attachments) != 2 {
					t.Fatal("steer not durable")
				}
			} else {
				guide("steer")
			}
			close(release)
			if err != nil {
				t.Fatal(err)
			}
			if err = <-result; err != nil {
				t.Fatal(err)
			}
			if len(j.Items) < 2 || j.Items[0].Kind != "steer" {
				t.Fatalf("steering missing: %+v", j.Items)
			}
		} else if err = session(ctx, s, r, cmd); err != nil {
			t.Fatal(text, err)
		}
		if c.Thread == "" || j.Turn == "" {
			t.Fatal("missing persisted ids")
		}
		if !j.Compact && j.Summary != "fixture answer" {
			t.Fatalf("reply %+v", j)
		}
	}
	if !guided.Load() {
		t.Fatal("steering not delivered")
	}
	if calls.Load() < 3 || !remembered.Load() || c.Compactions != 1 {
		t.Fatalf("calls=%v context=%v compactions=%d", calls.Load(), remembered.Load(), c.Compactions)
	}
}

func fixtureAnswer(w http.ResponseWriter, n int64) {
	fixtureStream(w, n, "fixture answer", nil)
}

func fixtureStream(w http.ResponseWriter, n int64, answer string, afterDelta func()) {
	w.Header().Set("Content-Type", "text/event-stream")
	write := func(kind string, data object) {
		data["type"] = kind
		b, _ := json.Marshal(data)
		fmt.Fprintf(w, "event: %s\ndata: %s\n\n", kind, b)
		w.(http.Flusher).Flush()
	}
	item := object{"id": fmt.Sprint("msg_", n), "type": "message", "role": "assistant", "phase": "final_answer", "content": []object{}}
	write("response.created", object{"response": object{"id": "resp_1", "status": "in_progress"}})
	write("response.output_item.added", object{"output_index": 0, "item": item})
	delta, _, _ := strings.Cut(answer, " ")
	write("response.output_text.delta", object{"item_id": item["id"], "output_index": 0, "content_index": 0, "delta": delta})
	if afterDelta != nil {
		afterDelta()
	}
	item["content"] = []object{{"type": "output_text", "text": answer}}
	write("response.output_item.done", object{"output_index": 0, "item": item})
	write("response.completed", object{"response": object{"id": "resp_1", "status": "completed", "output": []object{item}, "usage": object{"input_tokens": 50, "output_tokens": 2, "total_tokens": 52}}})
}

func fixtureServer(ctx context.Context, bin, home, endpoint string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, bin, "-c", `model="gpt-5.4"`, "-c", `model_provider="fixture"`, "-c", `model_providers.fixture.name="Fixture"`, "-c", `model_providers.fixture.base_url="`+endpoint+`/v1"`, "-c", `model_providers.fixture.wire_api="responses"`, "app-server", "--listen", "stdio://")
	cmd.Env = []string{"CODEX_HOME=" + home, "HOME=" + home, "PATH=" + os.Getenv("PATH"), "RUST_LOG=error", "NO_PROXY=127.0.0.1,localhost", "HTTP_PROXY=http://127.0.0.1:1", "HTTPS_PROXY=http://127.0.0.1:1"}
	cmd.Stderr = os.Stderr
	cmd.Dir = home
	return cmd
}

func TestRejectUnexpectedTaskPermissions(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	dir := t.TempDir()
	s, err := load(ctx, filepath.Join(dir, "state"), nil)
	if err != nil {
		t.Fatal(err)
	}
	s.Chats = []*Chat{{ID: "c"}}
	for _, full := range []bool{false, true} {
		s.fullAccess = full
		for _, thread := range []string{"", "existing"} {
			for _, mismatch := range []string{"sandbox", "approval", "cwd"} {
				cmd := exec.CommandContext(ctx, "python3", "-u", "-c", `
import json,pathlib,sys
for raw in sys.stdin:
    m=json.loads(raw)
    if m["method"]=="initialize": print(json.dumps({"id":1,"result":{}}))
    if m["method"] in ("thread/start","thread/resume"):
        wrong="workspaceWrite" if m["params"]["sandbox"]=="danger-full-access" else "dangerFullAccess"
        expected="dangerFullAccess" if m["params"]["sandbox"]=="danger-full-access" else "workspaceWrite"
        mode=wrong if sys.argv[1]=="sandbox" else expected
        approval="on-request" if sys.argv[1]=="approval" else "never"
        cwd="/" if sys.argv[1]=="cwd" else m["params"]["cwd"]
        print(json.dumps({"id":2,"result":{"thread":{"id":"existing"},"sandbox":{"type":mode},"approvalPolicy":approval,"cwd":cwd}}))
    if m["method"]=="turn/start":
        pathlib.Path("sent").touch()
        break
`, mismatch)
				r := &run{path: dir, thread: thread, job: &Job{Chat: "c", Prompt: "must not send"}}
				err := session(ctx, s, r, cmd)
				want := "未确认主机配置的任务权限"
				if mismatch == "cwd" {
					want = "工作目录"
				}
				if err == nil || !strings.Contains(err.Error(), want) {
					t.Fatal("permission mismatch not rejected", mismatch, err)
				}
			}
		}
	}
	if _, err := os.Stat(filepath.Join(dir, "sent")); !os.IsNotExist(err) {
		t.Fatal("prompt sent despite permission mismatch")
	}
}

// Use an isolated local Responses provider to verify that both installed
// variants start and continue without an extra turn/start from the host.
func TestInstalledGoalContinuation(t *testing.T) {
	for _, bin := range []string{"codex", bundledCLI} {
		t.Run(filepath.Base(bin)+"-goal", func(t *testing.T) {
			if _, err := exec.LookPath(bin); err != nil {
				t.Skip("not installed")
			}
			ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
			defer cancel()
			home := t.TempDir()
			var calls atomic.Int64
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if !strings.HasSuffix(r.URL.Path, "/responses") {
					http.NotFound(w, r)
					return
				}
				var body struct{ Input json.RawMessage }
				json.NewDecoder(r.Body).Decode(&body)
				if !strings.Contains(string(body.Input), "fixture-only-goal") {
					http.Error(w, "wrong fixture", 400)
					return
				}
				n := calls.Add(1)
				if n >= 2 {
					cancel()
					return
				}
				fixtureAnswer(w, n)
			}))
			defer srv.Close()
			s, err := load(ctx, filepath.Join(home, "state"), nil)
			if err != nil {
				t.Fatal(err)
			}
			p := approvedPlan(s)
			if err := s.executePlan(p, &planCommand{Kind: "start", IDs: []string{"a"}}); err != nil {
				t.Fatal(err)
			}
			j := s.Jobs[0]
			j.Prompt = "fixture-only-goal"
			cmd := fixtureServer(ctx, bin, home, srv.URL)
			cmd.Args = append([]string{cmd.Args[0], "--enable", "goals"}, cmd.Args[1:]...)
			r := &run{path: home, job: j, commands: make(chan control)}
			err = session(ctx, s, r, cmd)
			if calls.Load() < 2 || j.Turn == "" || p.Features[0].GoalState != "active" || err == nil {
				t.Fatalf("calls %d state %s err %v", calls.Load(), p.Features[0].GoalState, err)
			}
		})
	}
}

func fixtureCommand(w http.ResponseWriter, command string) {
	args, _ := json.Marshal(object{"cmd": command, "login": false})
	w.Header().Set("Content-Type", "text/event-stream")
	emit := func(kind string, data object) {
		data["type"] = kind
		b, _ := json.Marshal(data)
		fmt.Fprintf(w, "event: %s\ndata: %s\n\n", kind, b)
	}
	call := object{"id": "fc_1", "type": "function_call", "name": "exec_command", "call_id": "read", "arguments": string(args)}
	emit("response.created", object{"response": object{"id": "resp_a", "status": "in_progress"}})
	for _, phase := range []string{"added", "done"} {
		emit("response.output_item."+phase, object{"output_index": 0, "item": call})
	}
	emit("response.completed", object{"response": object{"id": "resp_a", "status": "completed", "output": []object{call}}})
}

// Test an actual shell invocation: thread/start alone can succeed even when
// the sandbox will reject every command because a parent directory is a link.
func TestInstalledSymlinkWorkspace(t *testing.T) {
	for _, bin := range []string{"codex", bundledCLI} {
		t.Run(filepath.Base(bin), func(t *testing.T) {
			if _, err := exec.LookPath(bin); err != nil {
				t.Skip("not installed")
			}
			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			defer cancel()
			home := t.TempDir()
			disk := t.TempDir()
			target := filepath.Join(disk, "sample project")
			if err := os.Mkdir(target, 0700); err != nil {
				t.Fatal(err)
			}
			link := filepath.Join(home, "projects")
			if err := os.Symlink(disk, link); err != nil {
				t.Fatal(err)
			}
			root := filepath.Join(link, filepath.Base(target))
			var calls atomic.Int64
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
				if !strings.HasSuffix(req.URL.Path, "/responses") {
					http.NotFound(w, req)
					return
				}
				n := calls.Add(1)
				if n == 1 {
					fixtureCommand(w, "printf verified > result.txt")
					return
				}
				fixtureAnswer(w, n)
			}))
			defer srv.Close()
			s, err := load(ctx, filepath.Join(home, "state"), nil)
			if err != nil {
				t.Fatal(err)
			}
			s.Chats = []*Chat{{ID: "chat"}}
			r := &run{path: root, job: &Job{Chat: "chat", Prompt: "workspace write"}}
			if err := s.prepareWorkspace(ctx, r); err != nil {
				t.Fatal(err)
			}
			if err := session(ctx, s, r, fixtureServer(ctx, bin, home, srv.URL)); err != nil {
				t.Fatal(err)
			}
			if b, err := os.ReadFile(filepath.Join(target, "result.txt")); err != nil || string(b) != "verified" || calls.Load() != 2 {
				t.Fatalf("sandbox did not write through the project link: %q %v", b, err)
			}
		})
	}
}

func TestInstalledReadOnlyReview(t *testing.T) {
	for _, bin := range []string{"codex", bundledCLI} {
		t.Run(filepath.Base(bin)+"-review", func(t *testing.T) {
			if _, err := exec.LookPath(bin); err != nil {
				t.Skip("not installed")
			}
			home := t.TempDir()
			var calls atomic.Int64
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if !strings.HasSuffix(r.URL.Path, "/responses") {
					http.NotFound(w, r)
					return
				}
				var body struct {
					Input, Text json.RawMessage
					Tools       []struct{ Type, Name string }
				}
				json.NewDecoder(r.Body).Decode(&body)
				if !strings.Contains(string(body.Input), "fixture-review") || !strings.Contains(string(body.Text), "proposals") || strings.Contains(string(body.Input), "fixture-goal") {
					t.Error("missing scan schema or wrong template stage")
				}
				for _, tool := range body.Tools {
					if tool.Type == "web_search" || tool.Name == "spawn_agent" || tool.Name == "goals" {
						t.Error("unwanted review tool", tool)
					}
				}
				if calls.Add(1) == 1 {
					fixtureCommand(w, "cat example.swift; touch forbidden-write.txt")
					return
				}
				if !strings.Contains(string(body.Input), "fixture-content") {
					t.Error("unable to read synthetic project")
				}

				fixtureStream(w, 1, exampleProposals, nil)
			}))
			defer srv.Close()
			s := planFixture(t, func(parent context.Context, s *Store, r *run) error {
				ctx, cancel := context.WithTimeout(parent, 12*time.Second)
				defer cancel()
				if _, err := s.scanContext(ctx, r); err != nil {
					return err
				}
				return session(ctx, s, r, fixtureServer(ctx, bin, home, srv.URL))
			})
			if err := os.WriteFile(filepath.Join(s.Projects[0].Path, "example.swift"), []byte("// fixture-content"), 0600); err != nil {
				t.Fatal(err)
			}
			s.fullAccess = true
			a := planCommand{Kind: "scan", ID: "local", Limit: 3, Template: reviewTemplate{ID: "abc", Name: "例子", Review: "fixture-review", Goal: "fixture-goal"}}
			if err := requestPlan(s, a); err != nil {
				t.Fatal(err)
			}
			s.workers.Wait()
			if _, e := os.Stat(filepath.Join(s.Projects[0].Path, "forbidden-write.txt")); !os.IsNotExist(e) {
				t.Fatal("review sandbox allowed a write")
			}
			p := s.plan(a.ID)
			if calls.Load() != 2 || p.Pending != 1 || p.Error != "" || len(s.Chats) > 0 || len(s.Jobs) > 0 {
				t.Fatalf("read-only review failed: %s", p.Error)
			}
		})
	}
}
