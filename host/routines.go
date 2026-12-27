package main

import (
	"errors"
	"slices"
	"strings"
	"time"
)

// Stage instructions are copied by value into the schedule and each plan.
// A saved template can never change what an existing approval authorizes.
type reviewTemplate struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Review string `json:"review"`
	Design string `json:"design"`
	Goal   string `json:"goal"`
}

func (t reviewTemplate) valid() bool {
	return t == (reviewTemplate{}) || (validFields(80, t.ID) && validFields(160, t.Name) && strings.TrimSpace(t.Review+t.Design+t.Goal) != "" && len(t.Review) <= 4096 && len(t.Design) <= 4096 && len(t.Goal) <= 4096)
}
func (p *plan) scope() string {
	if p.Template.Review == "" {
		return p.Focus
	}
	return p.Focus + "\x00" + p.Template.Review
}

// Keep ordinary prompts out of the legacy read-only schedule feed. A client
// that only understands reviews must never edit a write-capable schedule.
type taskSchedule struct {
	ID      string `json:"id"`
	Project string `json:"project"`
	Prompt  string `json:"prompt"`
	Days    int    `json:"days"`
	Next    int64  `json:"next"`
}

func validPeriod(days int) bool {
	return days == 1 || days == 7 || days == 30
}

func nextDue(due, now int64, days int) int64 {
	period := int64(days) * 86400
	return due + ((now-due)/period+1)*period
}

func (s *Store) canStartTask(p *Project) bool {
	return p != nil && !p.Hidden && !p.ReadOnly && (!p.linked() || s.desktop != nil && s.syncIssue == "")
}

func (s *Store) configureTask(project *Project, a *planCommand) (string, error) {
	i := slices.IndexFunc(s.ScheduledTasks, func(v taskSchedule) bool { return v.Project == project.ID })
	current := ""
	if i >= 0 {
		current = s.ScheduledTasks[i].ID
	}
	if current != a.Previous || a.ID == current {
		return "", errors.New("定时普通任务已改变，请重新打开")
	}
	if a.Kind == "unscheduleTask" {
		if i < 0 {
			return "", invalid
		}
		s.ScheduledTasks = slices.Delete(s.ScheduledTasks, i, i+1)
		return a.ID, nil
	}
	prompt := strings.TrimSpace(a.Text)
	if !s.canStartTask(project) || !validPeriod(a.Days) || !validFields(32768, prompt) || a.Template != (reviewTemplate{}) {
		return "", invalid
	}
	r := taskSchedule{ID: a.ID, Project: project.ID, Prompt: prompt, Days: a.Days, Next: time.Now().Unix() + int64(a.Days)*86400}
	if i < 0 {
		s.ScheduledTasks = append(s.ScheduledTasks, r)
	} else {
		s.ScheduledTasks[i] = r
	}
	return a.ID, nil
}

type reviewSchedule struct {
	ID       string         `json:"id"`
	Project  string         `json:"project"`
	Focus    string         `json:"focus"`
	Days     int            `json:"days"`
	Limit    int            `json:"limit"`
	Next     int64          `json:"next"`
	Template reviewTemplate `json:"template,omitzero"`
}

func (s *Store) configureReview(project string, a *planCommand) (string, error) {
	i := slices.IndexFunc(s.Reviews, func(v reviewSchedule) bool { return v.Project == project })
	current := ""
	if i >= 0 {
		current = s.Reviews[i].ID
	}
	if current != a.Previous || a.ID == current {
		return "", errors.New("定时多阶段任务已改变，请重新打开")
	}
	if a.Kind == "unschedule" {
		if i < 0 {
			return "", invalid
		}
		s.Reviews = slices.Delete(s.Reviews, i, i+1)
		return a.ID, nil
	}
	if !validPeriod(a.Days) || a.Limit < 1 || a.Limit > 10 || !a.Template.valid() {
		return "", invalid
	}
	r := reviewSchedule{ID: a.ID, Project: project, Days: a.Days, Limit: a.Limit, Focus: a.Text, Template: a.Template, Next: time.Now().Unix() + int64(a.Days)*86400}
	if i < 0 {
		s.Reviews = append(s.Reviews, r)
	} else {
		s.Reviews[i] = r
	}
	return a.ID, nil
}

func (s *Store) projectBusy(project string) bool {
	for _, c := range s.Chats {
		if c.Project == project && !c.Hidden && (c.Busy || s.active[c.ID] != nil) {
			return true
		}
	}
	for _, j := range s.Jobs {
		if j.waiting() || j.Status == "running" {
			if c := s.chat(j.Chat); c != nil && c.Project == project {
				return true
			}
		}
	}
	return false
}

// Catch up at most once per schedule. Enqueue and advance its due date
// in the same durable write before launching the task.
func (s *Store) tickSchedules(now time.Time) {
	s.Lock()
	defer s.Unlock()
	if s.ctx.Err() != nil {
		return
	}
	for i, r := range s.Reviews {
		if now.Unix() < r.Next || !validPeriod(r.Days) || s.projectBusy(r.Project) {
			continue
		}
		a := &planCommand{Kind: "scan", ID: uid(), Limit: r.Limit, Text: r.Focus, Template: r.Template, Base: s.baseline(r.Project, r.Focus, r.Template.Review)}
		id, err := s.planAction(s.project(r.Project), a)
		if err != nil {
			continue
		}
		p := s.plan(id)
		p.Title = "定时 · " + p.Title
		s.Reviews[i].Next = nextDue(r.Next, now.Unix(), r.Days)
		s.commit()
		s.schedule()
		return
	}
	for i, r := range s.ScheduledTasks {
		if now.Unix() < r.Next || !validPeriod(r.Days) || !validFields(32768, r.Prompt) ||
			!s.canStartTask(s.project(r.Project)) || s.projectBusy(r.Project) {
			continue
		}
		s.addConversation(r.Project, uid(), uid(), r.Prompt, nil, now.Unix())
		s.ScheduledTasks[i].Next = nextDue(r.Next, now.Unix(), r.Days)
		s.commit()
		s.schedule()
		return
	}
}
