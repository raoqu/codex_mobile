package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os/exec"
	"slices"
	"strings"
	"time"
)

type delivery struct {
	Commit     string `json:"commit"`
	Checks     string `json:"checks"`
	Build      string `json:"build"`
	Deployment string `json:"deployment"`
	Verified   bool   `json:"verified"`
}

func revisionAt(ctx context.Context, path string) string {
	if path == "" {
		return ""
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "git", "-C", path, "rev-parse", "--verify", "HEAD").Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(out))
}
func (p *plan) goalObjective(f *feature) string {
	d := f.Designs[len(f.Designs)-1]
	d.Screens = nil
	payload := object{"功能": f.Title, "设计": d, "补充要求": f.Note}
	// Preserve the objective of pre-template goals on resume.
	if p.Template.Goal != "" {
		payload["执行补充要求"] = p.Template.Goal
	}
	data, _ := json.Marshal(payload)
	return "逐项计划中的单个已批准目标。仅实现下列功能，按设计验收。遵循项目 AGENTS.md 和部署约定，验证、仅提交相关文件、构建、签名、部署和核验。不可伪造结果。如需更新正在承载任务的主机，完成构建后停在待外部发布，禁止停止自身服务。失败、受阻或无法核实发布时明确说明并停止，禁止自动执行其他功能。最终一行给出单行 JSON 回执（commit 用完整 Git HEAD，checks 写实际检查结果，build 写产物和签名，deployment 写实际目标版本与健康结果，verified 仅在实际部署核验通过时为 true）。格式：{\"commit\":\"...\",\"checks\":\"...\",\"build\":\"...\",\"deployment\":\"...\",\"verified\":true}。已批设计：" + string(data)
}

func (p *plan) checkSequence(ids []string) error {
	if !uniqueIDs(ids) {
		return invalid
	}
	done := map[string]bool{}
	for _, f := range p.Features {
		if f.Delivered || f.ID == p.Current {
			done[f.ID] = true
		}
	}
	for _, id := range ids {
		f := p.feature(id)
		if f == nil || f.Decision != "accepted" || !f.Approved || f.Stale || len(f.Designs) == 0 || done[id] {
			return invalid
		}
		for _, dep := range f.Designs[len(f.Designs)-1].Requires {
			if !done[dep] {
				if other := p.feature(dep); other != nil {
					return fmt.Errorf("「%s」需要先完成「%s」", f.Title, other.Title)
				}
				return invalid
			}
		}
		done[id] = true
	}
	return nil
}
func (p *plan) locked() bool { return p.Current != "" || len(p.Sequence) > 0 }
func (s *Store) executePlan(p *plan, a *planCommand) error {
	switch a.Kind {
	case "start":
		if p.locked() || len(a.IDs) == 0 {
			return invalid
		}
		if err := p.checkSequence(a.IDs); err != nil {
			return err
		}
		for _, id := range a.IDs {
			if len(p.goalObjective(p.feature(id))) > 30000 {
				return errors.New("设计过长，请精简后再执行")
			}
		}
		p.Sequence = slices.Clone(a.IDs)
		p.Pause = false
		s.advance(p)
	case "pauseNext":
		if p.Status != "executing" || len(p.Sequence) == 0 {
			return invalid
		}
		p.Pause = !p.Pause
	case "reorder":
		if len(p.Sequence) == 0 {
			return invalid
		}
		for _, id := range a.IDs {
			if !slices.Contains(p.Sequence, id) {
				return invalid
			}
		}
		if err := p.checkSequence(a.IDs); err != nil {
			return err
		}
		p.Sequence = slices.Clone(a.IDs)
		if len(p.Sequence) == 0 && p.Current == "" {
			p.Status = "review"
			p.Pause = false
		}
	case "continue":
		if p.Status != "paused" || len(p.Sequence) == 0 {
			return invalid
		}
		p.Pause = false
		s.advance(p)
	case "verify", "skip":
		if p.Status != "blocked" && p.Status != "verify" {
			return invalid
		}
		f := p.feature(p.Current)
		if f == nil || len(a.IDs) != 1 || a.IDs[0] != f.ID {
			return invalid
		}
		if a.Kind == "verify" {
			if !validFields(4096, a.Text) {
				return errors.New("请填写已核实的提交、验证与部署结果")
			}
			f.Delivered = true
			f.Report += "\n人工核验：" + a.Text
		} else {
			f.Report += "\n已跳过，留在待办。"
			f.Approved = false
		}
		p.Current = ""
		if err := p.checkSequence(p.Sequence); err != nil {
			p.Sequence = nil
			p.Status = "review"
			p.Error = err.Error() + "，其余功能已退回待办。"
			return nil
		}
		s.advance(p)
	case "resumeGoal":
		if p.Status != "blocked" || len(a.IDs) != 1 || a.IDs[0] != p.Current {
			return invalid
		}
		f := p.feature(p.Current)
		if f == nil {
			return invalid
		}
		c := s.chat(f.Chat)
		if c == nil || c.Hidden || c.Project != p.Project || c.ReadOnly || c.Busy || c.archiving || c.Thread == "" {
			return errors.New("原会话不可恢复，请核对执行记录")
		}
		c.Mode = "serial"
		s.queueGoal(p, f, c, true)
	default:
		return invalid
	}
	return nil
}

func (s *Store) advance(p *plan) {
	p.Error = ""
	if len(p.Sequence) == 0 {
		p.Status = "review"
		p.Pause = false
		return
	}
	if p.Pause {
		p.Status = "paused"
		return
	}
	f := p.feature(p.Sequence[0])
	p.Sequence = p.Sequence[1:]
	c := &Chat{ID: uid(), Project: p.Project, Title: "实现 · " + f.Title, Mode: "serial"}
	s.Chats = append(s.Chats, c)
	s.queueGoal(p, f, c, false)
}
func (s *Store) queueGoal(p *plan, f *feature, c *Chat, resume bool) {
	j := &Job{ID: uid(), Chat: c.ID, Plan: p.ID, Feature: f.ID, Goal: true, ResumeGoal: resume, Prompt: p.goalObjective(f), Created: time.Now().Unix(), Status: "queued"}
	s.Jobs = append(s.Jobs, j)
	p.Current, p.Status, p.Error = f.ID, "executing", ""
	f.Chat, f.Job, f.GoalState = c.ID, j.ID, "queued"
}
func (s *Store) currentGoal(chat string) bool {
	for _, p := range s.Plans {
		if p.Current != "" {
			if f := p.feature(p.Current); f != nil && f.Chat == chat {
				return true
			}
		}
	}
	return false
}

func (s *Store) finishGoal(j *Job) {
	if !j.Goal || j.waiting() || j.Status == "running" {
		return
	}
	p := s.plan(j.Plan)
	if p == nil || p.Status != "executing" || p.Current != j.Feature {
		return
	}
	f := p.feature(j.Feature)
	if f == nil || f.Job != j.ID {
		return
	}
	f.Report = shortText(strings.TrimSpace(j.Summary+"\n"+j.Error), 8192)
	if j.Status != "completed" || f.GoalState != "complete" {
		p.Status = "blocked"
		if f.GoalState == "active" || f.GoalState == "queued" {
			f.GoalState = j.Status
		}
		p.Error = "目标受阻或尚未确认完成，后续功能已暂停。请先核对原会话。"
	} else {
		var receipt delivery
		lines := strings.Split(strings.TrimSpace(j.Summary), "\n")
		err := json.Unmarshal([]byte(lines[len(lines)-1]), &receipt)
		if err == nil && receipt.Verified && validFields(4096, receipt.Commit, receipt.Checks, receipt.Build, receipt.Deployment) && j.before != "" && j.after != j.before && receipt.Commit == j.after {
			f.Delivered = true
			p.Current = ""
			s.advance(p)
		} else {
			p.Status = "verify"
			p.Error = "目标已完成，等待核对提交、构建和实际发布结果。"
		}
	}
	p.update()
}
