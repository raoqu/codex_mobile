package main

import (
	"context"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestDecisionMemory(t *testing.T) {
	s := planFixture(t, nil)
	old := &plan{planSummary: planSummary{Project: "P", ID: "one", Status: "review", Head: "old"}, Features: []*feature{
		{proposal: proposal{Title: "测试 A"}, Decision: "rejected", Note: "拒绝原因"},
		{proposal: proposal{Title: "暂缓"}, Decision: "later"},
		{proposal: proposal{Title: "已交付"}, Decision: "accepted", Delivered: true},
	}}
	other := &plan{planSummary: planSummary{Project: "Z", ID: "two", Head: "no"}, Features: []*feature{{proposal: proposal{Title: "其他项目"}, Decision: "accepted"}}}
	p := &plan{planSummary: planSummary{Project: "P", ID: "three", Status: "scan"}}
	s.Plans = []*plan{old, other, p}
	h := s.remember(p)
	if !strings.Contains(h, "拒绝原因") || !strings.Contains(h, "delivered") || strings.Contains(h, "其他项目") || s.baseline("P", "", "") != "old" || s.baseline("P", "ui", "") != "" {
		t.Fatal(h)
	}
	for _, name := range []string{"测试-a", "暂缓", "已交付", "其他项目", "其他 项目"} {
		p.Features = append(p.Features, &feature{proposal: proposal{Title: name}, Decision: "review"})
	}
	s.deduplicate(p)
	if p.Filtered != 3 || len(p.Features) != 2 || p.Features[0].Title != "暂缓" {
		t.Fatal(p)
	}
}
func TestIncrementalScan(t *testing.T) {
	s := planFixture(t, nil)
	dir := s.Projects[0].Path
	git := func(args ...string) string {
		cmd := exec.Command("git", args...)
		cmd.Dir = dir
		cmd.Env = append(cmd.Environ(), "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null")
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatal(err, string(out))
		}
		return strings.TrimSpace(string(out))
	}
	git("init", "-q")
	commit := func(parent string) {
		tree := git("mktree")
		cmd := exec.Command("git", "hash-object", "-w", "-t", "commit", "--stdin")
		cmd.Dir = dir
		identity := "Fixture <test@example.invalid> 1234567890 +0000\n"
		cmd.Stdin = strings.NewReader("tree " + tree + "\n" + parent + "author " + identity + "committer " + identity + "\nfixture\n")
		b, err := cmd.Output()
		if err != nil {
			t.Fatal(err)
		}
		git("update-ref", "HEAD", strings.TrimSpace(string(b)))
	}
	commit("")
	base := revisionAt(s.ctx, dir)
	old := &plan{planSummary: planSummary{Project: "P", Head: base, ID: "old", Status: "review"}}
	s.Plans = []*plan{old}
	a := planCommand{Kind: "scan", ID: "new", Limit: 5, Base: "HEAD"}
	if _, err := s.planAction(s.Projects[0], &a); err == nil {
		t.Fatal("client revision")
	}
	a.Base = base
	if _, err := s.planAction(s.Projects[0], &a); err != nil {
		t.Fatal(err)
	}
	r := &run{path: dir, job: s.Jobs[0]}
	if skip, err := s.scanContext(context.Background(), r); err != nil || !skip || r.job.Summary == "" {
		t.Fatal("unchanged", skip, err)
	}
	commit("parent " + base + "\n")
	if skip, err := s.scanContext(context.Background(), r); err != nil || skip || !strings.Contains(r.job.Prompt, base+" "+revisionAt(s.ctx, dir)) {
		t.Fatal(skip, err)
	}
	r.path = filepath.Join(dir, "missing")
	if _, err := s.scanContext(context.Background(), r); err == nil {
		t.Fatal("missing history")
	}
}
