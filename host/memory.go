package main

import (
	"context"
	"encoding/json"
	"errors"
	"os/exec"
	"slices"
	"strings"
	"time"
	"unicode"
)

// Use the last successfully scanned revision for this scope. Later actions on
// a plan (including a failed implementation) do not change its scan baseline.
func (s *Store) baseline(project, focus, review string) string {
	for i := len(s.Plans) - 1; i >= 0; i-- {
		p := s.Plans[i]
		if p.Project == project && p.Focus == focus && p.Template.Review == review && p.Head != "" && p.Status != "scan" && p.Status != "failed" {
			return p.Head
		}
	}
	return ""
}
func titleKey(v string) string {
	key := strings.Map(func(c rune) rune {
		if unicode.IsLetter(c) || unicode.IsDigit(c) || strings.ContainsRune("+#", c) {
			return unicode.ToLower(c)
		}
		return -1
	}, v)
	if key == "" {
		return strings.TrimSpace(v)
	}
	return key
}
func (s *Store) prior(p *plan) map[string]*feature {
	previous := map[string]*feature{}
	for _, other := range s.Plans {
		if p == other || p.Project != other.Project {
			continue
		}
		for _, f := range other.Features {
			previous[titleKey(f.Title)] = f
		}
	}
	return previous
}
func (s *Store) remember(p *plan) string {
	// Supply a bounded, newest-first project history. Keep rejection reasons
	// separate from instructions and never include previous command output.
	previous := s.prior(p)
	rows := []object{}
	for i := len(s.Plans) - 1; i >= 0 && len(rows) < 50; i-- {
		old := s.Plans[i]
		if p == old || p.Project != old.Project {
			continue
		}
		for _, f := range old.Features {
			if previous[titleKey(f.Title)] != f || len(rows) >= 50 {
				continue
			}
			status := f.Decision
			if f.Delivered {
				status = "delivered"
			}
			rows = append(rows, object{"提案": f.Title, "决定": status, "备注": shortText(f.Note, 160), "版本": old.Head})
		}
	}
	b, _ := json.Marshal(rows)
	return "。本项目最近的历史决定如下，仅作参考。不要重复提出已交付、已拒绝、待评审或已采纳的相同功能。暂缓项只在条件变化时重新建议并说明变化。" + string(b)
}
func (s *Store) deduplicate(p *plan) {
	previous := s.prior(p)
	p.Filtered = 0
	p.Features = slices.DeleteFunc(p.Features, func(f *feature) bool {
		key := titleKey(f.Title)
		old := previous[key]
		if old != nil && old.Decision != "later" {
			p.Filtered++
			return true
		}
		previous[key] = f
		return false
	})
}

// Query Git only after the folder access check and outside the store lock.
// Do not follow arbitrary revision expressions supplied by a client.
func (s *Store) scanContext(ctx context.Context, r *run) (bool, error) {
	s.Lock()
	p := s.plan(r.job.Plan)
	if p == nil || p.Task != r.job.ID {
		s.Unlock()
		return false, invalid
	}
	base := p.Base
	history := s.remember(p)
	s.Unlock()
	head := revisionAt(ctx, r.path)
	unchanged := false
	if base != "" {
		if head == "" {
			return false, errors.New("无法读取当前提交，请改用完整体检")
		}
		gitCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
		defer cancel()
		if exec.CommandContext(gitCtx, "git", "-C", r.path, "merge-base", "--is-ancestor", base, head).Run() != nil {
			return false, errors.New("上次体检的提交已不在当前历史中，请改用完整体检")
		}
		unchanged = base == head
		history += "。仅对比已提交的变化，限定本项目目录。执行 git diff " + base + " " + head + " -- . 并按需阅读相关代码和测试。不要包含未提交改动。"
	}
	s.Lock()
	defer s.Unlock()
	if ctx.Err() != nil {
		return false, ctx.Err()
	}
	p.Head = head
	r.job.Prompt = p.scanPrompt() + history
	if unchanged {
		r.job.Summary = `{"proposals":[]}`
	}
	p.update()
	s.commit()
	return unchanged, nil
}
