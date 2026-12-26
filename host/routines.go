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
		return "", errors.New("定期体检设置已改变，请重新打开")
	}
	if a.Kind == "unschedule" {
		if i < 0 {
			return "", invalid
		}
		s.Reviews = slices.Delete(s.Reviews, i, i+1)
		return a.ID, nil
	}
	if !slices.Contains([]int{1, 7, 30}, a.Days) || a.Limit < 1 || a.Limit > 10 || !a.Template.valid() {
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

func (s *Store) reviewBusy(project string) bool {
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

// At most one missed review per project. Enqueue and advance its due date
// in the same durable write before launching any analysis.
func (s *Store) tickReviews(now time.Time) {
	s.Lock()
	defer s.Unlock()
	if s.ctx.Err() != nil {
		return
	}
	for i, r := range s.Reviews {
		if now.Unix() < r.Next || !slices.Contains([]int{1, 7, 30}, r.Days) || s.reviewBusy(r.Project) {
			continue
		}
		a := &planCommand{Kind: "scan", ID: uid(), Limit: r.Limit, Text: r.Focus, Template: r.Template, Base: s.baseline(r.Project, r.Focus, r.Template.Review)}
		id, err := s.planAction(s.project(r.Project), a)
		if err != nil {
			continue
		}
		p := s.plan(id)
		p.Title = "定期 · " + p.Title
		period := int64(r.Days) * 86400
		s.Reviews[i].Next = r.Next + ((now.Unix()-r.Next)/period+1)*period
		s.commit()
		s.schedule()
		return
	}
}
