package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestMenuRouteChange(t *testing.T) {
	dir := t.TempDir()
	c, err := identity(dir)
	if err != nil {
		t.Fatal(err)
	}
	write := func(p Pair) {
		t.Helper()
		b, err := json.Marshal(p)
		if err != nil {
			t.Fatal(err)
		}
		if err := atomicWrite(filepath.Join(dir, "pair.json"), b); err != nil {
			t.Fatal(err)
		}
	}
	p := Pair{Pin: c.pin(), URL: "https://192.168.1.12:8765", Relay: "wss://relay.example.com/v1/tunnel", Reverse: true}
	write(p)
	if route, enabled := savedLink(dir, c.pin()); route != p.Relay || !enabled {
		t.Fatal("missing reverse link")
	}
	if route, enabled := savedLink(dir, "unrelated"); route != "" || enabled {
		t.Fatal("must not carry over another Mac's settings")
	}
	p.Relay = p.URL
	write(p)
	if route, enabled := savedLink(dir, c.pin()); route != "" || enabled {
		t.Fatal("accepted direct URL as a relay")
	}
	p.Reverse = false
	p.Relay = "https://192.168.1.2:8766"
	write(p)
	ctx, cancel := context.WithCancel(context.Background())
	s := &Store{ctx: ctx}
	s.updateRelay("")
	_, changed := s.currentRelay()
	s.workers.Add(1)
	go s.watchRelay(dir, c, "0.0.0.0:8765")
	defer func() { cancel(); s.workers.Wait() }()
	for _, expect := range []string{p.Relay, ""} {
		select {
		case <-changed:
		case <-time.After(4 * time.Second):
			t.Fatal("SSE was not notified")
		}
		req := httptest.NewRequest("GET", "/v1/relay", nil)
		req.RemoteAddr = "127.0.0.1:80"
		req.Header.Set("Authorization", "Bearer fixture")
		w := httptest.NewRecorder()
		s.api("fixture").ServeHTTP(w, req)
		if w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != `{"relay":"`+expect+`"}` {
			t.Fatal("wrong route")
		}
		_, changed = s.currentRelay()
		p.Relay = ""
		write(p)
	}
}
