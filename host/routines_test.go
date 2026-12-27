package main

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestReviewSchedule(t *testing.T) {
	s := planFixture(t, func(ctx context.Context, s *Store, r *run) error {
		s.Lock()
		defer s.Unlock()
		if r.job.Analysis != "scan" || r.job.Goal || !strings.Contains(r.job.Prompt, "review-only") || strings.Contains(r.job.Prompt, "goal-only") {
			t.Error("wrong stage or scope")
		}
		r.job.Summary = exampleProposals
		return nil
	})
	rule := reviewTemplate{ID: "T", Name: "质量", Review: "review-only", Design: "design-only", Goal: "goal-only"}
	a := planCommand{ID: "r1", Kind: "schedule", Limit: 3, Days: 2, Text: "UI", Template: rule}
	if requestPlan(s, a) == nil {
		t.Fatal("bad interval")
	}
	a.Days = 7
	if requestPlan(s, a) != nil || len(s.Reviews) != 1 || requestPlan(s, a) == nil {
		t.Fatal("stale writes")
	}
	a.ID, a.Previous, a.Days = "r2", "r1", 1
	if requestPlan(s, a) != nil || len(s.Reviews) != 1 {
		t.Fatal("reschedule")
	}
	due := time.Unix(s.Reviews[0].Next, 0)
	s.tickSchedules(due.Add(-time.Second))
	s.Projects[0].Hidden = true
	s.tickSchedules(due)
	s.Projects[0].Hidden = false
	s.Projects[0].ReadOnly = true
	s.tickSchedules(due)
	s.Projects[0].ReadOnly = false
	s.Chats = []*Chat{{ID: "busy", Project: "P", Busy: true}}
	s.tickSchedules(due)
	if len(s.Plans) != 0 {
		t.Fatal("not eligible")
	}
	s.Chats = nil
	now := due.Add(5*24*time.Hour + time.Minute)
	s.tickSchedules(now)
	s.workers.Wait()
	s.tickSchedules(now)
	if len(s.Plans) != 1 || len(s.Jobs) > 0 || s.Plans[0].Pending != 1 || s.Plans[0].Template != rule || s.Reviews[0].Next != due.Add(6*24*time.Hour).Unix() {
		t.Fatal("expected one review")
	}
	p := s.Plans[0]
	f := p.Features[0]
	if prompt := p.designPrompt(f, "design"); !strings.Contains(prompt, "design-only") || strings.Contains(prompt, "goal-only") {
		t.Fatal("design instructions")
	}
	f.Designs = []design{{Criteria: "test"}}
	if !strings.Contains(p.goalObjective(f), "goal-only") {
		t.Fatal("goal instructions")
	}
	saved, err := load(s.ctx, s.file, nil)
	if err != nil || len(saved.Reviews) != 1 || saved.Reviews[0].Template != rule {
		t.Fatal("restart", err)
	}
	p.Head = "example"
	if s.baseline("P", "UI", "") != "" || s.baseline("P", "UI", rule.Review) != "example" {
		t.Fatal("mixing template baselines")
	}
	a.Kind, a.ID = "unschedule", "r3"
	if requestPlan(s, a) == nil {
		t.Fatal("stale stop")
	}
	a.Previous = "r2"
	if requestPlan(s, a) != nil || len(s.Reviews) != 0 {
		t.Fatal("stop")
	}
	s.tickSchedules(now.Add(48 * time.Hour))
	if len(s.Plans) != 1 || p.Template != rule {
		t.Fatal("disabled")
	}
}
func TestReviewTemplate(t *testing.T) {
	s := planFixture(t, nil)
	a := planCommand{ID: "a", Kind: "scan", Limit: 5, Template: reviewTemplate{ID: "key", Name: "test", Review: strings.Repeat("a", 4097)}}
	if _, err := s.planAction(s.Projects[0], &a); err == nil {
		t.Fatal("too long")
	}
	a.Template.Review = "small"
	if _, err := s.planAction(s.Projects[0], &a); err != nil {
		t.Fatal(err)
	}
	a.Template.Goal = "new"
	if _, err := s.planAction(s.Projects[0], &a); err == nil || s.Plans[0].Template.Goal != "" {
		t.Fatal("mutated template")
	}
}

func TestScheduledTask(t *testing.T) {
	prompt := strings.Repeat("a", 9000)
	s := planFixture(t, func(ctx context.Context, s *Store, r *run) error {
		s.Lock()
		defer s.Unlock()
		j := r.job
		if j.Analysis != "" || j.Plan != "" || j.Goal || !j.StartsChat || j.Prompt != prompt || s.chat(j.Chat).Mode != "inherit" {
			t.Error("not an ordinary first message")
		}
		return nil
	})
	stream := &streamState{delta: true}
	catalog := func() []taskSchedule {
		t.Helper()
		var snap Snapshot
		if json.Unmarshal(s.snapshot("", 20, stream, nil, false, nil), &snap) != nil || snap.ScheduledTasks == nil || snap.Reuse {
			t.Fatal("missing schedule catalog")
		}
		return *snap.ScheduledTasks
	}
	if len(catalog()) != 0 {
		t.Fatal("default must be off")
	}
	a := planCommand{ID: "one", Kind: "scheduleTask", Days: 7}
	for _, text := range []string{"  ", strings.Repeat("x", 32769)} {
		a.Text = text
		if requestPlan(s, a) == nil {
			t.Fatal("invalid prompt")
		}
	}
	a.Text = prompt
	if _, err := s.act(s.ctx, Action{Op: "plan", Project: "R", Plan: &a}); err == nil {
		t.Fatal("read-only project")
	}
	a.Days = 2
	if requestPlan(s, a) == nil {
		t.Fatal("invalid period")
	}
	a.Days = 1
	if requestPlan(s, a) != nil || requestPlan(s, a) == nil || len(catalog()) != 1 || len(s.Jobs) != 0 {
		t.Fatal("schedule, stale write or immediate execution")
	}
	a.Previous, a.ID = a.ID, "two"
	if requestPlan(s, a) != nil || catalog()[0].ID != a.ID {
		t.Fatal("replace")
	}
	if requestPlan(s, planCommand{Kind: "schedule", Days: 30, Limit: 4, ID: "stages"}) != nil || len(s.ScheduledTasks) != 1 || len(s.Reviews) != 1 {
		t.Fatal("schedules must be independent")
	}
	due := time.Unix(s.ScheduledTasks[0].Next, 0)
	s.tickSchedules(due.Add(-time.Second))
	s.Projects[0].Hidden = true
	if len(catalog()) != 0 {
		t.Fatal("hidden project")
	}
	s.tickSchedules(due)
	s.Projects[0].Hidden = false
	s.Projects[0].ReadOnly = true
	s.tickSchedules(due)
	s.Projects[0].ReadOnly = false
	s.Chats = []*Chat{{ID: "busy", Project: "P", Busy: true}}
	s.tickSchedules(due)
	s.Chats[0].Busy = false
	s.Jobs = []*Job{{ID: "busy", Chat: "busy", Status: "queued"}}
	s.tickSchedules(due)
	if len(s.Chats) != 1 || len(s.Jobs) != 1 || s.ScheduledTasks[0].Next != due.Unix() {
		t.Fatal("started before eligible")
	}
	s.Chats, s.Jobs = nil, nil
	now := due.Add(49 * time.Hour)
	s.tickSchedules(now)
	s.workers.Wait()
	s.tickSchedules(now)
	s.workers.Wait()
	saved, err := load(s.ctx, s.file, nil)
	if err != nil || len(saved.Chats) != 1 || len(saved.Jobs) != 1 || saved.Jobs[0].Status != "completed" || len(saved.Plans) != 0 || len(saved.ScheduledTasks) != 1 || saved.ScheduledTasks[0].Next != due.Add(72*time.Hour).Unix() {
		t.Fatal("missed runs or restart", err)
	}
	s.tickSchedules(due.Add(72 * time.Hour))
	s.workers.Wait()
	if len(s.Chats) != 2 || s.Chats[0].ID == s.Chats[1].ID {
		t.Fatal("not a new conversation")
	}
	a.Kind, a.ID = "unscheduleTask", "stop"
	if requestPlan(s, a) == nil {
		t.Fatal("stale stop")
	}
	s.Projects[0].ReadOnly = true
	a.Previous = "two"
	if requestPlan(s, a) != nil || len(catalog()) != 0 || len(s.Reviews) != 1 || len(s.Jobs) != 2 {
		t.Fatal("disable should preserve history and reviews")
	}
}
