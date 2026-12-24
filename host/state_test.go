package main

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestCommandUpdates(t *testing.T) {
	s, err := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	if err != nil {
		t.Fatal(err)
	}
	j := &Job{ID: "job", Status: "running"}
	var v event
	v.Item.ID, v.Item.Type, v.Item.Command = "cmd", "commandExecution", "printf first"
	s.observe(j, "item/started", v)
	s.observe(j, "item/commandExecution/outputDelta", event{ItemID: "cmd", Delta: "output"})
	if len(j.Items) != 1 || j.Items[0].Kind != "command" || j.Items[0].Status != "running" {
		t.Fatalf("missing running command: %+v", j.Items)
	}
	v.Item.Command, v.Item.Status = "", "failed"
	s.observe(j, "item/completed", v)
	if len(j.Items) != 1 || j.Items[0].Status != "failed" || j.Items[0].Text != "printf first" || j.Items[0].Detail != "output" {
		t.Fatalf("lost command detail on completion: %+v", j.Items)
	}
}

func TestConflict(t *testing.T) {
	for _, v := range []struct {
		mode, a, b string
		conflict   bool
	}{
		{"serial", "inherit", "inherit", true}, {"serial", "parallel", "inherit", false},
		{"parallel", "inherit", "inherit", false}, {"parallel", "serial", "parallel", true},
		{"serial", "serial", "parallel", true}, {"parallel", "parallel", "parallel", false},
	} {
		a, b := &Chat{ID: "A", Mode: v.a}, &Chat{ID: "B", Mode: v.b}
		p := &Project{Mode: v.mode}
		if conflict(p, a, b) != v.conflict || conflict(p, b, a) != v.conflict || !conflict(p, a, a) {
			t.Fatalf("bad conflict: %+v", v)
		}
		b.Project = "other"
		if conflict(p, a, b) {
			t.Fatal("cross-project block")
		}
	}
}

func TestQueue(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	starts := make(chan string, 8)
	gates := map[string]chan struct{}{}
	for _, k := range []string{"a", "b", "c", "d", "e"} {
		gates[k] = make(chan struct{})
	}
	engine := func(ctx context.Context, s *Store, r *run) error {
		s.Lock()
		r.job.Turn = "round-" + r.job.ID
		s.Unlock()
		starts <- r.job.ID
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-gates[r.job.ID]:
			return nil
		}
	}
	path := filepath.Join(t.TempDir(), "state")
	s, _ := load(ctx, path, engine)
	defer func() { cancel(); s.workers.Wait() }()
	s.Projects = []*Project{{ID: "P", Mode: "serial"}}
	s.Chats = []*Chat{{ID: "A", Project: "P", Mode: "inherit"}, {ID: "B", Project: "P", Mode: "inherit"}, {ID: "C", Project: "P", Mode: "parallel"}}
	act := func(a Action) {
		t.Helper()
		if _, e := s.act(ctx, a); e != nil {
			t.Fatal(e)
		}
	}
	enqueue := func(c, id string) { act(Action{Op: "enqueue", Chat: c, ID: id, Text: "go"}) }
	next := func(id string) {
		t.Helper()
		select {
		case x := <-starts:
			if x != id {
				t.Fatalf("want %s got %s", id, x)
			}
		case <-time.After(2 * time.Second):
			t.Fatal("missing", id)
		}
	}
	enqueue("A", "a")
	next("a")
	enqueue("A", "a")
	enqueue("B", "b")
	enqueue("C", "c")
	next("c")
	enqueue("B", "d")
	enqueue("B", "e")
	act(Action{Op: "up", Chat: "B", Job: "d"})
	act(Action{Op: "cancel", Chat: "B", Job: "e"})
	if _, e := s.act(ctx, Action{Op: "steer", Chat: "A", Job: "b", Text: "wrong turn"}); e == nil {
		t.Fatal("stale steer allowed")
	}
	restored, e := load(ctx, path, engine)
	if e != nil {
		t.Fatal(e)
	}
	if len(restored.Jobs) != 5 || restored.Jobs[0].Status != "interrupted" || restored.Jobs[1].ID != "d" || restored.Jobs[4].Status != "canceled" {
		t.Fatal("recovery")
	}
	s.Lock()
	if len(s.active) != 2 {
		s.Unlock()
		t.Fatal("project default violated")
	}
	s.Unlock()
	act(Action{Op: "projectMode", Project: "P", Text: "parallel"})
	next("d")
	close(gates["d"])
	next("b")
	close(gates["a"])
	close(gates["b"])
	close(gates["c"])
	s.workers.Wait()
	saved, err := load(ctx, path, nil)
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := saved.view(ctx, "", 20, &streamState{})
	var index Snapshot
	if err := json.Unmarshal(raw, &index); err != nil || len(index.Chats) != 3 || len(index.Jobs) != 0 {
		t.Fatal("invalid restored index", err)
	}
	// Task b ran after d, and canceling e is not a completion.
	if done := index.Chats[1].Completion; done == nil || done.ID != "round-b" || done.At <= 0 {
		t.Fatalf("queue order or completion lost after restart: %+v", done)
	}
}

func TestCreateAndSend(t *testing.T) {
	ctx := context.Background()
	path := filepath.Join(t.TempDir(), "state")
	s, _ := load(ctx, path, nil)
	s.Projects = []*Project{{ID: "p", Mode: "serial"}, {ID: "q", Mode: "serial"}}
	s.Chats = []*Chat{{ID: "busy", Project: "p", Busy: true}}
	text := "first\nmessage"
	start := Action{Op: "new", Project: "p", ID: "first-job", Text: "title", Prompt: &text}
	empty := " "
	for _, invalid := range []Action{
		{Op: "new", Project: "p", ID: "id", Text: "title", Prompt: &empty},
		{Op: "new", Project: "p", Text: "title", Prompt: &text},
		{Op: "new", Project: "p", ID: "desktop-id", Text: "title", Prompt: &text},
	} {
		if _, err := s.act(ctx, invalid); err == nil || len(s.Chats) != 1 || len(s.Jobs) != 0 {
			t.Fatal("invalid submission left a chat or job")
		}
	}
	id, err := s.act(ctx, start)
	if err != nil || id == "" {
		t.Fatal(err)
	}
	s, err = load(ctx, path, nil)
	if err != nil || len(s.Jobs) != 1 || s.Jobs[0].Chat != id || s.Jobs[0].Prompt != text ||
		s.Jobs[0].Status != "queued" || s.chat(id).Title != "first message" {
		t.Fatal("chat and queued first turn not saved together")
	}
	s.chat(id).Title = "renamed"
	if again, err := s.act(ctx, start); err != nil || again != id || len(s.Chats) != 2 || len(s.Jobs) != 1 {
		t.Fatal("retry duplicated chat or job")
	}
	wrong := start
	wrong.Project = "q"
	if _, err := s.act(ctx, wrong); err == nil {
		t.Fatal("accepted create id from another project")
	}
	text = "different"
	if _, err := s.act(ctx, start); err == nil || len(s.Chats) != 2 || len(s.Jobs) != 1 {
		t.Fatal("accepted create id with a different message")
	}
}

func TestHTTP(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	s, _ := load(ctx, filepath.Join(t.TempDir(), "db"), nil)
	s.Projects = []*Project{{ID: "p", Path: "/private/secret", Name: "app"}}
	srv := httptest.NewTLSServer(s.api("token"))
	defer srv.Close()
	client := srv.Client()
	client.Timeout = 3 * time.Second
	res, e := client.Get(srv.URL + "/v1/stream")
	if e != nil || res.StatusCode != 401 {
		t.Fatal("missing auth")
	}
	res.Body.Close()
	req, _ := http.NewRequest("GET", srv.URL+"/v1/stream", nil)
	req.Header.Set("Authorization", "Bearer token")
	res, e = client.Do(req)
	if e != nil {
		t.Fatal(e)
	}
	defer res.Body.Close()
	reader := bufio.NewReader(res.Body)
	receive := func() Snapshot {
		t.Helper()
		line, e := reader.ReadString('\n')
		if e != nil || strings.Contains(line, "/private/secret") {
			t.Fatal("sse", e)
		}
		reader.ReadString('\n')
		var v Snapshot
		if json.Unmarshal([]byte(strings.TrimPrefix(line, "data: ")), &v) != nil {
			t.Fatal("invalid json")
		}
		return v
	}
	if len(receive().Projects) != 1 {
		t.Fatal("initial state")
	}
	req, _ = http.NewRequest("POST", srv.URL+"/v1/action", strings.NewReader(`{"op":"new","project":"p","text":"用户模块"}`))
	req.Header.Set("Authorization", "Bearer token")
	posted, e := client.Do(req)
	if e != nil {
		t.Fatal(e)
	}
	posted.Body.Close()
	if len(receive().Chats) != 1 {
		t.Fatal("missing live update")
	}
}

func TestInbox(t *testing.T) {
	dir := t.TempDir()
	s, _ := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	s.Projects = []*Project{{ID: "p", Mode: "serial"}}
	s.Chats = []*Chat{{ID: "A", Project: "p"}}
	s.active["A"] = &run{}
	for i := 0; i < 2; i++ {
		if err := os.WriteFile(filepath.Join(dir, "task.json"), []byte(`{"op":"stop","id":"external-4","chat":"A","text":"hello"}`), 0600); err != nil {
			t.Fatal(err)
		}
		if err := s.collect(dir); err != nil {
			t.Fatal(err)
		}
	}
	if len(s.Jobs) != 1 || s.Jobs[0].Status != "queued" {
		t.Fatal("failed idempotent import")
	}
}

func TestRelayConfiguration(t *testing.T) {
	const route = "https://10.6.0.1:8766"
	for _, raw := range []string{"https://8.8.8.8:8766", "http://10.6.0.1:8766", "https://user@10.6.0.1:88", "https://10.6.0.1:99/path", "https://0.0.0.0:8766", "https://10.6.0.1:65536"} {
		if validRelay(raw) {
			t.Fatalf("accepted invalid route %s", raw)
		}
	}
	dir := t.TempDir()
	b, _ := json.Marshal(Pair{Pin: "a", Relay: route})
	if err := atomicWrite(filepath.Join(dir, "pair.json"), b); err != nil {
		t.Fatal(err)
	}
	if savedRelay(dir, "a") != route || savedRelay(dir, "b") != "" {
		t.Fatal("relay must stay bound to the original identity")
	}
	s := &Store{relay: route}
	for _, auth := range []bool{false, true} {
		r := httptest.NewRequest(http.MethodGet, "/v1/relay", nil)
		r.RemoteAddr = "127.0.0.1:1234"
		if auth {
			r.Header.Set("Authorization", "Bearer fixture")
		}
		w := httptest.NewRecorder()
		s.api("fixture").ServeHTTP(w, r)
		if auth && (w.Code != 200 || strings.TrimSpace(w.Body.String()) != `{"relay":"`+route+`"}`) ||
			!auth && (w.Code != 401 || strings.Contains(w.Body.String(), route)) {
			t.Fatal("unexpected relay response", w.Code, w.Body.String())
		}
	}
}

func TestTLSProbe(t *testing.T) {
	dir := t.TempDir()
	c, e := identity(dir)
	if e != nil {
		t.Fatal(e)
	}
	cfg, e := c.tls()
	if e != nil {
		t.Fatal(e)
	}
	ln, e := net.Listen("tcp", "127.0.0.1:0")
	if e != nil {
		t.Fatal(e)
	}
	s, _ := load(context.Background(), filepath.Join(dir, "state"), nil)
	srv := http.Server{Handler: s.api(c.Token), TLSConfig: cfg}
	go srv.ServeTLS(ln, "", "")
	defer srv.Close()
	if e = probe(dir, ln.Addr().String(), revision); e != nil {
		t.Fatal(e)
	}
	if e = probe(dir, ln.Addr().String(), "wrong"); e == nil {
		t.Fatal("accepted wrong revision")
	}
}
