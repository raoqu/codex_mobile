package main

import (
	"context"
	"errors"
	"os/exec"
	"strings"
	"testing"
	"time"
)

func approvedPlan(s *Store) *plan {
	p := &plan{planSummary: planSummary{ID: "plan", Project: "P", Version: 1, Status: "review"}}
	for _, id := range []string{"a", "b", "c"} {
		f := &feature{ID: id, Decision: "accepted", Approved: true, Designs: []design{{Criteria: "test"}}}
		f.Title = id
		p.Features = append(p.Features, f)
	}
	p.Features[1].Designs[0].Requires = []string{"a"}
	s.Plans = []*plan{p}
	return p
}
func TestGoalSequence(t *testing.T) {
	s := planFixture(t, nil)
	p := approvedPlan(s)
	if s.executePlan(p, &planCommand{Kind: "start", IDs: []string{"b", "a"}}) == nil {
		t.Fatal("dependency")
	}
	if s.executePlan(p, &planCommand{Kind: "start", IDs: []string{"a", "b", "c"}}) != nil || len(s.Jobs) != 1 || s.Chats[0].Mode != "serial" {
		t.Fatal("start")
	}
	if err := s.executePlan(p, &planCommand{Kind: "reorder", IDs: []string{"c", "b"}}); err != nil {
		t.Fatal(err)
	}
	j := s.Jobs[0]
	j.Status = "completed"
	j.before = "old"
	j.after = "new"
	p.Features[0].GoalState = "complete"
	j.Summary = `{"commit":"wrong","checks":"ok","build":"ok","deployment":"ok","verified":true}`
	s.finishGoal(j)
	if p.Status != "verify" || len(s.Jobs) != 1 {
		t.Fatal("unverified goal advanced")
	}
	if s.executePlan(p, &planCommand{Kind: "verify", IDs: []string{"a"}, Text: "manually verified"}) != nil || p.Current != "c" {
		t.Fatal("verification")
	}
	s.finishGoal(j)
	if len(s.Jobs) != 2 {
		t.Fatal("replay")
	}
	if s.executePlan(p, &planCommand{Kind: "pauseNext"}) != nil {
		t.Fatal("pause")
	}
	j = s.Jobs[1]
	j.Status = "completed"
	j.before = "old"
	j.after = "new"
	p.Features[2].GoalState = "complete"
	j.Summary = `{"commit":"new","checks":"ok","build":"ok","deployment":"ok","verified":true}`
	s.finishGoal(j)
	if p.Status != "paused" || len(s.Jobs) != 2 || !p.Features[2].Delivered {
		t.Fatal("held", p)
	}
	if s.executePlan(p, &planCommand{Kind: "continue"}) != nil || len(s.Jobs) != 3 || s.Jobs[2].Chat == s.Jobs[0].Chat {
		t.Fatal("resume")
	}
	s.Jobs[2].Status = "running"
	s.commit()
	restored, err := load(s.ctx, s.file, nil)
	if err != nil || restored.Plans[0].Status != "blocked" || restored.Jobs[2].Status != "interrupted" {
		t.Fatal("restart")
	}
}
func TestBlockedGoal(t *testing.T) {
	s := planFixture(t, func(ctx context.Context, s *Store, r *run) error {
		return errors.New("blocked")
	})
	p := approvedPlan(s)
	if err := requestPlan(s, planCommand{Kind: "start", ID: p.ID, IDs: []string{"a", "b"}, Version: 1}); err != nil {
		t.Fatal(err)
	}
	s.workers.Wait()
	if p.Status != "blocked" || len(s.Jobs) != 1 {
		t.Fatal("failure advanced")
	}
	if err := requestPlan(s, planCommand{Kind: "skip", IDs: []string{"a"}, ID: p.ID, Version: p.Version}); err != nil {
		t.Fatal(err)
	}
	if p.locked() || len(s.Jobs) != 1 || !strings.Contains(p.Error, "需要先完成") {
		t.Fatal("dependency bypassed")
	}
}
func TestGoalTurns(t *testing.T) {
	for _, status := range []string{"complete", "budgetLimited", "blocked", "paused", "usageLimited", "mismatch"} {
		t.Run(status, func(t *testing.T) {
			s := planFixture(t, nil)
			p := approvedPlan(s)
			if err := s.executePlan(p, &planCommand{Kind: "start", IDs: []string{"a", "b"}}); err != nil {
				t.Fatal(err)
			}
			j := s.Jobs[0]
			r := &run{path: s.Projects[0].Path, job: j, commands: make(chan control)}
			ctx, cancel := context.WithTimeout(s.ctx, 5*time.Second)
			defer cancel()
			cmd := exec.CommandContext(ctx, "python3", "-u", "-c", `
import json,sys
def emit(**args):print(json.dumps(args))
def turn(n):
    emit(method='turn/started',params=dict(threadId='fixture',turn=dict(id=str(n))))
    emit(method='turn/completed',params=dict(threadId='fixture',turn=dict(id=str(n),status='completed')))
for raw in sys.stdin:
 m=json.loads(raw)
 method=m['method']
 if method=='initialize':emit(id=1,result={})
 if method=='thread/start':emit(id=2,result=dict(thread=dict(id='fixture'),approvalPolicy='never',sandbox=dict(type='workspaceWrite')))
 if method=='turn/start':raise Exception("duplicate send")
 if method=='thread/goal/set':
    g=dict(threadId="fixture",objective=m['params']['objective'],status="active")
    emit(id=m["id"],result=dict(goal=g))
    n=1
    turn(n)
 if method=='thread/goal/get':
    if n==2:
       g["status"]=sys.argv[1]
       if sys.argv[1]=="mismatch":g["objective"]="changed"
    emit(id=m["id"],result=dict(goal=g))
    if n==1:
       n+=1
       turn(n)
`, status)
			err := session(ctx, s, r, cmd)
			if (err == nil) != (status == "complete") || j.Turn != "2" || ctx.Err() != nil || len(s.Jobs) != 1 {
				t.Fatalf("status %s turn %s result %v", status, j.Turn, err)
			}
		})
	}
}
