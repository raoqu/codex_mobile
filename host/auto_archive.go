package main

import (
	"cmp"
	"errors"
	"log"
	"slices"
	"time"
)

type archiveRule struct {
	Enabled bool `json:"enabled"`
	Keep    int  `json:"keep"`
}

type archiveStatus struct {
	archiveRule
	Counts map[string]int `json:"counts"`
	Retry  bool           `json:"retry,omitempty"`
}

// Do not close an open conversation (and lose an unsent draft) on any phone.
// Keep its place in the ranking, so opening it never displaces a newer chat.
func (s *Store) trackViewer(id string) func() {
	s.Lock()
	if s.viewers == nil {
		s.viewers = make(map[string]int)
	}
	s.viewers[id]++
	s.Unlock()
	return func() {
		s.Lock()
		defer s.Unlock()
		if s.viewers[id]--; s.viewers[id] == 0 {
			delete(s.viewers, id)
		}
	}
}

func (r archiveRule) valid() bool {
	return r.Keep >= 1 && r.Keep <= 9999
}

func (s *Store) setArchiveRule(rule *archiveRule) error {
	if rule == nil || !rule.valid() {
		return errors.New("保留数量须为 1 至 9999 的整数")
	}
	if rule.Enabled && s.syncIssue != "" {
		return errors.New("桌面索引暂不可用，请刷新后重试")
	}
	s.AutoArchive = *rule
	return nil
}

// A phone-created thread in a linked project is eligible only once it has
// appeared in the native index. Missing projections may still be starting.
func (c *Chat) archiveEligible(p *Project) bool {
	if p == nil || p.Hidden || p.ReadOnly || p.ID == looseProject || c.Hidden || c.Archived ||
		c.Pinned || c.ReadOnly || c.Busy || c.archiving || c.Thread == "" {
		return false
	}
	if c.Desktop {
		return c.native.status != ""
	}
	return !p.linked()
}

// Pick one at a time so a change to the rule, a new turn, a pin or a project
// move takes effect before the next archive. The caller holds the store lock.
func (s *Store) nextArchive() *Chat {
	rule := s.AutoArchive
	if !rule.Enabled || !rule.valid() || s.syncIssue != "" {
		return nil
	}
	projects := make(map[string]*Project, len(s.Projects))
	for _, p := range s.Projects {
		projects[p.ID] = p
	}
	// Earlier local sessions only have second-resolution timestamps on jobs.
	busy := make(map[string]bool)
	activity := make(map[string]int64)
	for _, j := range s.Jobs {
		if j.Status == "running" || j.waiting() {
			busy[j.Chat] = true
		} else if j.Status != "canceled" && j.Status != "steered" {
			activity[j.Chat] = max(activity[j.Chat], j.Created*1000, j.Finished*1000)
		}
	}
	groups := make(map[string][]*Chat)
	for _, c := range s.Chats {
		if s.currentGoal(c.ID) || !c.archiveEligible(projects[c.Project]) || busy[c.ID] || s.active[c.ID] != nil {
			continue
		}
		activity[c.ID] = max(activity[c.ID], c.Updated, c.native.at*1000)
		groups[c.Project] = append(groups[c.Project], c)
	}
	var oldest *Chat
	for _, group := range groups {
		excess := len(group) - rule.Keep
		if excess <= 0 {
			continue
		}
		slices.SortStableFunc(group, func(a, b *Chat) int {
			if order := cmp.Compare(activity[a.ID], activity[b.ID]); order != 0 {
				return order
			}
			// Desktop lists ties by ascending thread ID. Local entries are
			// already in creation order, oldest first.
			if a.Desktop && b.Desktop {
				return cmp.Compare(b.Thread, a.Thread)
			}
			return 0
		})
		for _, c := range group[:excess] {
			if _, failed := s.archiveRetries[c.ID]; !failed && s.viewers[c.ID] == 0 {
				if oldest == nil || activity[c.ID] < activity[oldest.ID] {
					oldest = c
				}
				break
			}
		}
	}
	return oldest
}

func (s *Store) autoArchiveOne() {
	if d := s.desktop; d != nil {
		d.refreshMu.Lock()
		defer d.refreshMu.Unlock()
	}
	s.Lock()
	defer s.Unlock()
	for id, until := range s.archiveRetries {
		if !time.Now().Before(until) {
			delete(s.archiveRetries, id)
			s.notify()
		}
	}
	if c := s.nextArchive(); c != nil {
		if err := s.archiveLocked(s.ctx, c, true); err != nil && s.ctx.Err() == nil {
			log.Printf("自动归档失败，稍后重试: %v", err)
			if s.archiveRetries == nil {
				s.archiveRetries = make(map[string]time.Time)
			}
			s.archiveRetries[c.ID] = time.Now().Add(time.Minute)
			s.notify()
		}
	}
}
