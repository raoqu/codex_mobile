package main

import (
	"context"
	"strings"
	"testing"
)

const exampleDesign = `{"scenario":"列表","scope":"一页","excluded":"导出","interaction":"点击","edgeCases":"空","implementation":"排序","criteria":"排序正确","requires":[],"screens":[{"title":"首屏","body":"列表","action":"继续"}]}`

func TestDesignReview(t *testing.T) {
	s := planFixture(t, func(ctx context.Context, s *Store, r *run) error {
		s.Lock()
		defer s.Unlock()
		if r.job.Analysis == "discuss" {
			r.job.Summary = `{"answer":"可以"}`
		} else {
			r.job.Summary = exampleDesign
		}
		return nil
	})
	p := &plan{planSummary: planSummary{ID: "plan", Project: "P"}, Limit: 5}
	if p.parseProposals(exampleProposals) != nil {
		t.Fatal("fixture")
	}
	f := p.Features[0]
	g := &feature{ID: "b", Decision: "accepted"}
	p.Features = append(p.Features, g)
	s.Plans = []*plan{p}
	do := func(kind, text string, ids ...string) error {
		err := requestPlan(s, planCommand{Kind: kind, Text: text, IDs: ids, ID: p.ID, Version: p.Version})
		s.workers.Wait()
		return err
	}
	if do("design", "", f.ID) == nil || do("approve", "", f.ID) == nil {
		t.Fatal("unaccepted")
	}
	if do("accepted", "", f.ID) != nil || do("design", "", f.ID, g.ID) != nil || p.ReviewDesigns != 2 || len(f.Designs) != 1 || len(g.Designs) != 1 || p.Task != "" {
		t.Fatalf("batch %+v", p)
	}
	if do("approve", "", g.ID) != nil || do("approve", "", f.ID) != nil || len(s.Jobs) != 0 || !g.Approved {
		t.Fatal("approval")
	}
	if do("revise", "全量排序", f.ID) != nil || f.Approved || !g.Approved || len(f.Designs) != 2 || f.Designs[0].Criteria != "排序正确" {
		t.Fatal("design revision")
	}
	if do("note", "修改", f.ID) != nil || do("approve", "", f.ID) == nil || do("design", "", f.ID) != nil || f.Stale || !g.Approved {
		t.Fatal("invalidation")
	}
	if do("discuss", "能否撤销", f.ID) != nil || len(f.Discussion) != 1 || f.Discussion[0].Answer != "可以" {
		t.Fatal("discussion")
	}
	if s.parseDesign(p, &Job{Feature: f.ID, Summary: strings.Replace(exampleDesign, "[]", `["bad"]`, 1)}) == nil {
		t.Fatal("missing dependency")
	}
}
