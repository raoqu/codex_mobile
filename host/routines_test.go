package main

import (
	"context"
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
	s.tickReviews(due.Add(-time.Second))
	s.Projects[0].Hidden = true
	s.tickReviews(due)
	s.Projects[0].Hidden = false
	s.Projects[0].ReadOnly = true
	s.tickReviews(due)
	s.Projects[0].ReadOnly = false
	s.Chats = []*Chat{{ID: "busy", Project: "P", Busy: true}}
	s.tickReviews(due)
	if len(s.Plans) != 0 {
		t.Fatal("not eligible")
	}
	s.Chats = nil
	now := due.Add(5*24*time.Hour + time.Minute)
	s.tickReviews(now)
	s.workers.Wait()
	s.tickReviews(now)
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
	s.tickReviews(now.Add(48 * time.Hour))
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
