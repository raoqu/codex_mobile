package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// The app server must actually receive the result of the tool call, not a
// second prompt that happens to contain the same text.
func TestInputProtocol(t *testing.T) {
	for _, bin := range []string{"codex", bundledCLI} {
		t.Run(bin, func(t *testing.T) {
			if bin == bundledCLI {
				if _, err := os.Stat(bin); err != nil {
					t.Skip("desktop app not installed")
				}
			}
			var calls atomic.Int64
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if !strings.HasSuffix(r.URL.Path, "/responses") {
					http.NotFound(w, r)
					return
				}
				var body struct {
					Input []struct {
						Type, Output string
						CallID       string `json:"call_id"`
					}
				}
				if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
					t.Error(err)
					return
				}
				n := calls.Add(1)
				if n != 1 {
					last := body.Input[len(body.Input)-1]
					if last.Type != "function_call_output" || last.CallID != "ask" ||
						last.Output != `{"answers":{"letter":{"answers":["B"]}}}` {
						t.Errorf("unexpected input: %+v", last)
					}
					fixtureStream(w, n, "Next letter C", nil)
					return
				}
				w.Header().Set("Content-Type", "text/event-stream")
				emit := func(kind string, data object) {
					data["type"] = kind
					b, _ := json.Marshal(data)
					fmt.Fprintf(w, "event: %s\ndata: %s\n\n", kind, b)
				}
				call := object{"id": "fc_1", "type": "function_call", "name": "request_user_input", "call_id": "ask",
					"arguments": `{"questions":[{"id":"letter","header":"Letter","question":"Choose one","options":[{"label":"A","description":"First"},{"label":"B","description":"Second"}]}]}`}
				emit("response.created", object{"response": object{"id": "resp_a", "status": "in_progress"}})
				for _, phase := range []string{"added", "done"} {
					emit("response.output_item."+phase, object{"output_index": 0, "item": call})
				}
				emit("response.completed", object{"response": object{"id": "resp_a", "status": "completed", "output": []object{call}}})
			}))
			defer srv.Close()
			ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
			home := t.TempDir()
			s, err := load(ctx, filepath.Join(home, "state"), func(ctx context.Context, s *Store, r *run) error {
				return session(ctx, s, r, fixtureServer(ctx, bin, home, srv.URL))
			})
			if err != nil {
				cancel()
				t.Fatal(err)
			}
			defer func() { cancel(); s.workers.Wait() }()
			s.Projects = []*Project{{ID: "p", Path: home}}
			s.Chats = []*Chat{{ID: "c", Project: "p"}}
			if _, err = s.act(ctx, Action{Op: "enqueue", Chat: "c", ID: "j", Text: "choose"}); err != nil {
				t.Fatal(err)
			}
			snapshot := func() (Snapshot, chan struct{}) {
				raw, changed := s.view(ctx, "c", 20, &streamState{known: map[string]string{}})
				var v Snapshot
				if json.Unmarshal(raw, &v) != nil {
					t.Fatal(string(raw))
				}
				return v, changed
			}
			for {
				v, changed := snapshot()
				if v.Chats[0].NeedsInput {
					break
				}
				if !v.Chats[0].Running {
					t.Fatalf("no request: %+v", v.Jobs[0])
				}
				select {
				case <-changed:
				case <-ctx.Done():
					t.Fatal(ctx.Err())
				}
			}
			v, _ := snapshot() // reopen while waiting
			item := v.Jobs[0].Items[0]
			if item.Status != "pending" || len(item.Questions) != 1 || item.Questions[0].Options[1].Description != "Second" {
				t.Fatalf("bad options: %+v", item)
			}
			reloaded, err := load(ctx, s.file, nil)
			if err != nil || reloaded.Jobs[0].Items[0].Status != "expired" {
				t.Fatal("request survived a restart")
			}
			a := Action{Op: "answer", Chat: "c", Job: "j", Request: item.ID, Answers: map[string]string{"letter": "B"}}
			if _, err := s.act(ctx, a); err != nil {
				t.Fatal(err)
			}
			if _, err := s.act(ctx, a); err == nil {
				t.Fatal("duplicate answer accepted")
			}
			s.workers.Wait()
			v, _ = snapshot()
			if v.Chats[0].NeedsInput || len(v.Jobs) != 1 || v.Jobs[0].Summary != "Next letter C" ||
				v.Jobs[0].Items[0].Detail != "B" || calls.Load() != 2 {
				t.Fatalf("bad result: %+v", v.Jobs[0])
			}
		})
	}
}

func TestInputValidation(t *testing.T) {
	s, _ := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	j := &Job{Turn: "turn"}
	requests := inputRequests{}
	params := object{"threadId": "thread", "turnId": "turn", "itemId": "q"}
	accept := func(id, method string, qs ...question) bool {
		params["questions"] = qs
		raw, _ := json.Marshal(params)
		return requests.accept(s, j, "thread", message{ID: json.RawMessage(id), Method: method, Params: raw})
	}
	const method = "item/tool/requestUserInput"
	q := question{ID: "choice", Question: "Pick", Options: []option{{Label: "A"}, {Label: "B"}}}
	note := question{ID: "note", Question: "Why?"}
	if accept("1", "item/commandExecution/requestApproval", q) || accept("2", method, q, q) ||
		accept("3", method, question{ID: "secret", Question: "Key?", IsSecret: true}) {
		t.Fatal("accepted unsupported input")
	}
	params["turnId"] = "stale"
	if accept("4", method, q) {
		t.Fatal("wrong turn")
	}
	params["turnId"] = "turn"
	if !accept("0", method, q) || !accept(`"second"`, method, q, note) {
		t.Fatal("missing questions")
	}
	requests.expire(s, j, json.RawMessage("0"))
	var out bytes.Buffer
	reply := func(i int, values map[string]string) error {
		c := control{request: j.Items[i].ID, answers: values, reply: make(chan error, 1)}
		if err := requests.answer(s, j, c, json.NewEncoder(&out)); err != nil {
			t.Fatal(err)
		}
		return <-c.reply
	}
	if reply(0, map[string]string{"choice": "B"}) == nil ||
		reply(1, map[string]string{"choice": "A"}) == nil ||
		reply(1, map[string]string{"choice": "Z", "note": "Hi"}) == nil ||
		reply(1, map[string]string{"choice": "B", "note": " "}) == nil || out.Len() != 0 {
		t.Fatal("invalid answer sent")
	}
	if reply(1, map[string]string{"choice": "B", "note": " Hi "}) != nil ||
		out.String() != `{"id":"second","result":{"answers":{"choice":{"answers":["B"]},"note":{"answers":["Hi"]}}}}`+"\n" {
		t.Fatal(out.String())
	}
}
