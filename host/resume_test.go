package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
)

func TestStreamResume(t *testing.T) {
	s, err := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	if err != nil {
		t.Fatal(err)
	}
	s.Chats = []*Chat{{ID: "chat", Title: "Cached"}}
	for i := range 23 {
		s.Jobs = append(s.Jobs, &Job{ID: fmt.Sprint(i), Chat: "chat", Status: "completed", Summary: strings.Repeat("history", 256)})
	}
	live := &Job{ID: "live", Chat: "chat", Status: "running", Items: []Item{{ID: "msg", Kind: "message", Text: "第一段"}}}
	s.Jobs = append(s.Jobs, live)
	server := httptest.NewServer(s.api("test"))
	defer server.Close()

	open := func(query string, base Snapshot) Snapshot {
		t.Helper()
		req, _ := http.NewRequest("GET", server.URL+"/v1/stream?chat=chat&delta=1"+query, nil)
		req.Header.Set("Authorization", "Bearer test")
		req.Header.Set("X-Codex-Index", base.IndexVersion)
		var tokens []string
		for _, id := range base.Order {
			tokens = append(tokens, base.Versions[id])
		}
		req.Header.Set("X-Codex-Jobs", strings.Join(tokens, ","))
		resp, err := server.Client().Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		line, err := bufio.NewReader(resp.Body).ReadString('\n')
		var v Snapshot
		if err != nil || json.Unmarshal([]byte(strings.TrimPrefix(line, "data: ")), &v) != nil {
			t.Fatal("bad SSE response", resp.Status, err)
		}
		return v
	}
	first := open("&resume=1", Snapshot{})
	if len(first.Jobs) != 20 || len(first.Versions) != 20 || !first.Older || first.IndexVersion == "" || first.Reuse {
		t.Fatal("cold open did not return the whole page")
	}
	same := open("&resume=1", first)
	if !same.Reuse || len(same.Jobs)+len(same.Appends) != 0 || len(same.Order) != 20 {
		t.Fatal("reopening unchanged conversation repeated history")
	}
	s.Lock()
	live.Items[0].Text += "🙂增量"
	live.Items = append(live.Items, Item{ID: "tool", Kind: "tool", Detail: "new"})
	s.Jobs[9].Summary = "edited"
	s.Unlock()
	more := open("&resume=1&limit=40", first)
	if more.Older || len(more.Order) != 24 || len(more.Jobs) != 5 || more.Jobs[4].Summary != "edited" ||
		len(more.Appends) != 1 || more.Appends[0].Text != "🙂增量" || more.Appends[0].Base != first.Versions["live"] ||
		len(more.Appends[0].Items) != 1 || more.Versions["live"] == first.Versions["live"] {
		t.Fatalf("expected four older jobs, one edit, and a suffix, got %d jobs and %v", len(more.Jobs), more.Appends)
	}
	legacy := open("", first)
	if legacy.Reuse || len(legacy.Jobs) != 20 || len(legacy.Versions) != 0 || len(legacy.Appends) != 0 {
		t.Fatal("legacy client received partial first frame")
	}
	s.Lock()
	s.Chats[0].Hidden = true
	s.Unlock()
	removed := open("&resume=1", first)
	if removed.Reuse || len(removed.Chats)+len(removed.Order)+len(removed.Jobs) != 0 {
		t.Fatal("cached archived conversation was not removed")
	}
}

func TestStreamAppend(t *testing.T) {
	job := &Job{ID: "a", Chat: "c", Status: "desktop", Summary: "原文", Items: []Item{{Text: "原文"}}}
	c := newStream(httptest.NewRequest("GET", "/v1/stream?delta=1&resume=1", nil))
	frame := func() Snapshot {
		v := Snapshot{Jobs: []*Job{job}}
		c.selectJobs(&v)
		return v
	}
	frame()
	job.Items[0].Text += "更新"
	job.Summary = job.Items[0].Text
	v := frame()
	if len(v.Jobs) != 0 || len(v.Appends) != 1 || !v.Appends[0].Summary || v.Appends[0].Text != "更新" {
		t.Fatal("desktop summary was not incrementally updated")
	}
	if v = frame(); len(v.Appends)+len(v.Jobs) > 0 {
		t.Fatal("repeated live job during keepalive")
	}
	job.Items[0].Text = "改写"
	if v = frame(); len(v.Jobs) != 1 || len(v.Appends) > 0 {
		t.Fatal("an edit cannot be appended")
	}
	job.Items[0].Detail = "log"
	if v = frame(); len(v.Appends) != 1 || v.Appends[0].Detail != "log" {
		t.Fatal("tool output was not appended")
	}
	job.Status = "completed"
	if v = frame(); len(v.Jobs) != 1 || len(v.Appends) > 0 {
		t.Fatal("missing final job")
	}
	for _, invalid := range []string{"", "bad.0.0.0", "bad.1.-1.0", "bad.1.2.200000", "bad.9223372036854775808.0.0"} {
		if appendSince(job, invalid) != nil {
			t.Fatal("accepted malformed resume cursor", invalid)
		}
	}
}
