package main

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"path/filepath"
	"testing"
)

const exampleProposals = `{"proposals":[{"title":"排序","problem":"难找","category":"功能","evidence":"example.swift","value":"易用","effort":"小","dependencies":"无","criteria":"可排序"}]}`

func planFixture(t *testing.T, engine engine) *Store {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	s, err := load(ctx, filepath.Join(t.TempDir(), "state"), engine)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cancel(); s.workers.Wait() })
	s.Projects = []*Project{{ID: "P", Path: t.TempDir(), Mode: "parallel"}, {ID: "R", ReadOnly: true}}
	return s
}
func requestPlan(s *Store, a planCommand) error {
	_, err := s.act(s.ctx, Action{Op: "plan", Project: "P", Plan: &a})
	return err
}
func TestProjectPlan(t *testing.T) {
	s := planFixture(t, func(ctx context.Context, s *Store, r *run) error {
		s.Lock()
		defer s.Unlock()
		if r.job.Analysis != "scan" || !s.chat(r.job.Chat).Analysis {
			t.Error("not an analysis")
		}
		r.job.Summary = exampleProposals
		return nil
	})
	a := planCommand{Kind: "scan", ID: "plan", Limit: 5}
	if _, err := s.act(s.ctx, Action{Op: "plan", Project: "R", Plan: &a}); err == nil {
		t.Fatal("read-only project")
	}
	if err := requestPlan(s, a); err != nil {
		t.Fatal(err)
	}
	s.workers.Wait()
	if err := requestPlan(s, a); err != nil {
		t.Fatal(err)
	}
	p := s.plan("plan")
	if len(s.Jobs) != 0 || len(s.Chats) != 0 || len(s.Plans) != 1 || p.Pending != 1 || p.Status != "review" {
		t.Fatalf("scan %+v", p)
	}
	accept := planCommand{ID: p.ID, Kind: "accepted", Version: p.Version, IDs: []string{p.Features[0].ID, "missing"}}
	if requestPlan(s, accept) == nil || p.Accepted != 0 {
		t.Fatal("partial accept")
	}
	accept.IDs = accept.IDs[:1]
	if requestPlan(s, accept) != nil || p.Accepted != 1 || p.Pending != 0 || requestPlan(s, accept) == nil || len(s.Jobs) != 0 {
		t.Fatal("incorrect approval or stale write")
	}
	next, err := load(s.ctx, s.file, nil)
	if err != nil || next.plan(p.ID).Accepted != 1 {
		t.Fatal("lost decision", err)
	}
	w := httptest.NewRecorder()
	req := httptest.NewRequest("GET", "/v1/plan?id=plan", nil)
	req.RemoteAddr = "127.0.0.1:1234"
	req.Header.Set("Authorization", "Bearer test")
	s.api("test").ServeHTTP(w, req)
	var detail plan
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &detail) != nil || detail.Features[0].Decision != "accepted" {
		t.Fatal(w.Body.String())
	}
	s.Projects[0].Hidden = true
	w = httptest.NewRecorder()
	s.api("test").ServeHTTP(w, req)
	if w.Code != 404 {
		t.Fatal("invisible plan")
	}
}
func TestInvalidProposals(t *testing.T) {
	p := plan{Limit: 2}
	for _, s := range []string{"test", "{}", `{"proposals":[{"title":"a"}]}`, `{"proposals":null}`} {
		if p.parseProposals(s) == nil || p.Features != nil {
			t.Fatal(s)
		}
	}
	if p.parseProposals(`{"proposals":[]}`) != nil {
		t.Fatal("empty result")
	}
}
