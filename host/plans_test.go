package main

import (
	"context"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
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

func TestCancelPlan(t *testing.T) {
	s := planFixture(t, nil)
	s.Projects = append(s.Projects, &Project{ID: "other"})
	s.Reviews = []reviewSchedule{{ID: "scheduled", Project: "P", Days: 7}}
	p := approvedPlan(s)
	p.Head = "recent"
	p.Status = "paused"
	p.Sequence = []string{"a", "b"}
	old := &plan{planSummary: planSummary{ID: "old", Project: "P", Version: 3, Status: "review", Head: "previous"}}
	s.Plans = []*plan{old, p}
	stream := &streamState{delta: true}
	catalog := func() []planSummary {
		t.Helper()
		var snap Snapshot
		if json.Unmarshal(s.snapshot("", 20, stream, nil, false, nil), &snap) != nil || snap.Plans == nil || snap.Reuse {
			t.Fatal("plan catalog missing")
		}
		return *snap.Plans
	}
	if items := catalog(); len(items) != 2 || items[1].PlanningVersion < 7 {
		t.Fatal(items)
	}
	a := planCommand{Kind: "cancel", ID: p.ID, Version: p.Version}
	if _, err := s.act(s.ctx, Action{Op: "plan", Project: "other", Plan: &a}); err == nil {
		t.Fatal("accepted another project")
	}
	p.update()
	if requestPlan(s, a) == nil || s.plan(p.ID) != p {
		t.Fatal("stale deletion")
	}
	a.Version = p.Version
	if err := requestPlan(s, a); err != nil {
		t.Fatal(err)
	}
	if items := catalog(); len(items) != 1 || items[0].ID != old.ID {
		t.Fatal(items)
	}
	w := httptest.NewRecorder()
	s.getPlan(w, httptest.NewRequest("GET", "/v1/plan?id=plan", nil))
	if w.Code != 404 || s.baseline("P", "", "") != "previous" || len(s.prior(old)) != 0 {
		t.Fatal("retained plan detail or decision history")
	}
	restored, err := load(s.ctx, s.file, nil)
	if err != nil || len(restored.Plans) != 1 || restored.plan(old.ID) == nil || len(restored.Reviews) != 1 || restored.Reviews[0].ID != "scheduled" {
		t.Fatal("unexpected plans or settings after restart", err)
	}
	if err := requestPlan(s, planCommand{Kind: "cancel", ID: old.ID, Version: old.Version}); err != nil || len(catalog()) != 0 {
		t.Fatal("failed to clear last plan", err)
	}
}

func TestCancelPlanQueued(t *testing.T) {
	for _, kind := range []string{"scan", "design", "start", "resumeGoal"} {
		t.Run(kind, func(t *testing.T) {
			s := planFixture(t, nil)
			s.Chats = []*Chat{{ID: "busy", Project: "P", Busy: true}}
			p := approvedPlan(s)
			a := planCommand{Kind: kind, ID: p.ID, Version: p.Version, IDs: []string{"a", "b"}}
			switch kind {
			case "scan":
				s.Plans = nil
				a = planCommand{Kind: "scan", ID: p.ID, Limit: 5}
			case "resumeGoal":
				p.Status, p.Current = "blocked", "a"
				p.Features[0].Chat = "original"
				s.Chats = append(s.Chats, &Chat{ID: "original", Project: "P", Thread: "thread"})
				a.IDs = []string{"a"}
			}
			wantChats := len(s.Chats)
			if err := requestPlan(s, a); err != nil || len(s.Jobs) != 1 || s.Jobs[0].Status != "queued" {
				t.Fatal("expected a queued step", err)
			}
			if err := requestPlan(s, planCommand{Kind: "cancel", ID: a.ID, Version: s.plan(a.ID).Version}); err != nil {
				t.Fatal(err)
			}
			if len(s.Plans) != 0 || len(s.Jobs) != 0 || len(s.Chats) != wantChats || s.chat("busy") == nil {
				t.Fatal("incorrect queue or placeholder cleanup")
			}
		})
	}
}

func TestCancelPlanRunningAnalysis(t *testing.T) {
	started := make(chan struct{})
	s := planFixture(t, func(ctx context.Context, s *Store, r *run) error {
		close(started)
		<-ctx.Done()
		s.Lock()
		defer s.Unlock()
		r.job.Summary = exampleDesign // A late successful response cannot start the next design.
		return nil
	})
	p := approvedPlan(s)
	if err := requestPlan(s, planCommand{Kind: "design", ID: p.ID, IDs: []string{"a", "b"}, Version: p.Version}); err != nil {
		t.Fatal(err)
	}
	<-started
	if err := requestPlan(s, planCommand{Kind: "cancel", ID: p.ID, Version: p.Version}); err != nil {
		t.Fatal(err)
	}
	s.workers.Wait()
	if len(s.Plans) != 0 || len(s.Jobs) != 0 || len(s.Chats) != 0 || len(p.Features[0].Designs) != 1 {
		t.Fatal("analysis survived cancellation")
	}
}

func TestCancelPlanRunningGoal(t *testing.T) {
	s := planFixture(t, codex)
	p := approvedPlan(s)
	bin := filepath.Join(t.TempDir(), "app-server")
	err := os.WriteFile(bin, []byte(`#!/usr/bin/env python3
import json,sys,pathlib
def emit(**m):
    print(json.dumps(m),flush=True)
for line in sys.stdin:
    m=json.loads(line)
    if m["method"]=="initialize":emit(id=1,result={})
    if m["method"]=="thread/start":
        emit(id=2,result=dict(thread=dict(id="original"),approvalPolicy="never",sandbox=dict(type="workspaceWrite")))
    if m["method"]=="thread/goal/set":
        emit(id=3,result=dict(goal=dict(threadId="original",objective=m["params"]["objective"],status="active")))
        emit(method="turn/started",params=dict(threadId="original",turn=dict(id="current")))
    if m["method"]=="turn/interrupt":
        assert m["params"]==dict(threadId="original",turnId="current")
        pathlib.Path("stopped").touch()
        break
`), 0700)
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("CODEX_BIN", bin)
	if err := requestPlan(s, planCommand{Kind: "start", ID: p.ID, IDs: []string{"a", "b"}, Version: p.Version}); err != nil {
		t.Fatal(err)
	}
	timeout := time.After(5 * time.Second)
	for {
		s.Lock()
		turn, version, changed := s.Jobs[0].Turn, p.Version, s.changed
		s.Unlock()
		if turn == "current" {
			if err := requestPlan(s, planCommand{Kind: "cancel", ID: p.ID, Version: version}); err != nil {
				t.Fatal(err)
			}
			break
		}
		select {
		case <-changed:
		case <-timeout:
			t.Fatal("goal did not start")
		}
	}
	s.workers.Wait()
	if _, err := os.Stat(filepath.Join(s.Projects[0].Path, "stopped")); err != nil {
		t.Fatal("missing native interrupt", err)
	}
	if len(s.Plans) != 0 || len(s.Jobs) != 1 || s.Jobs[0].Status != "interrupted" || len(s.Chats) != 1 || s.Chats[0].Thread != "original" || s.currentGoal(s.Chats[0].ID) {
		t.Fatal("executed next goal or lost original chat")
	}
}
