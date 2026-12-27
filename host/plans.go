package main

import (
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"strings"
	"time"
)

// The catalog carries counts and a version only. Full proposal and design
// text is fetched for a single visible plan, never streamed per token.
type planSummary struct {
	ScanFocus       string `json:"scanFocus,omitempty"`
	Head            string `json:"head,omitempty"`
	Base            string `json:"base,omitempty"`
	Filtered        int    `json:"filtered,omitempty"`
	Rejected        int    `json:"rejected,omitempty"`
	Deferred        int    `json:"deferred,omitempty"`
	Delivered       int    `json:"delivered,omitempty"`
	ReviewDesigns   int    `json:"reviewDesigns,omitempty"`
	PlanningVersion int    `json:"planningVersion,omitempty"`
	ID              string `json:"id"`
	Project         string `json:"project"`
	Title           string `json:"title"`
	Version         int    `json:"version"`
	Created         int64  `json:"created"`
	Status          string `json:"status"`
	Pending         int    `json:"pending"`
	Accepted        int    `json:"accepted"`
}
type plan struct {
	Template  reviewTemplate `json:"template,omitzero"`
	Current   string         `json:"current,omitempty"`
	Sequence  []string       `json:"sequence,omitempty"`
	Pause     bool           `json:"pause,omitempty"`
	Remaining []string       `json:"remaining,omitempty"`
	Question  string         `json:"question,omitempty"`
	planSummary
	Focus    string     `json:"focus"`
	Limit    int        `json:"limit"`
	Features []*feature `json:"features"`
	Error    string     `json:"error,omitempty"`
	Task     string     `json:"task,omitempty"`
}
type proposal struct {
	Title        string `json:"title"`
	Category     string `json:"category"`
	Problem      string `json:"problem"`
	Evidence     string `json:"evidence"`
	Value        string `json:"value"`
	Effort       string `json:"effort"`
	Dependencies string `json:"dependencies"`
	Criteria     string `json:"criteria"`
}
type feature struct {
	Chat       string       `json:"chat,omitempty"`
	Job        string       `json:"job,omitempty"`
	GoalState  string       `json:"goalState,omitempty"`
	Tokens     int64        `json:"tokens,omitempty"`
	Seconds    int64        `json:"seconds,omitempty"`
	Report     string       `json:"report,omitempty"`
	Delivered  bool         `json:"delivered,omitempty"`
	Designs    []design     `json:"designs,omitempty"`
	Discussion []discussion `json:"discussion,omitempty"`
	Approved   bool         `json:"approved,omitempty"`
	Stale      bool         `json:"stale,omitempty"`
	proposal
	ID       string `json:"id"`
	Decision string `json:"decision"`
	Note     string `json:"note,omitempty"`
}
type planCommand struct {
	Template reviewTemplate `json:"template,omitzero"`
	Days     int            `json:"days,omitempty"`
	Previous string         `json:"previous,omitempty"`
	Base     string         `json:"base,omitempty"`
	Kind     string         `json:"kind"`
	ID       string         `json:"id"`
	Version  int            `json:"version"`
	Limit    int            `json:"limit"`
	Text     string         `json:"text"`
	IDs      []string       `json:"ids"`
}

func (s *Store) plan(id string) *plan {
	for _, p := range s.Plans {
		if p.ID == id {
			return p
		}
	}
	return nil
}
func (p *plan) feature(id string) *feature {
	for _, f := range p.Features {
		if f.ID == id {
			return f
		}
	}
	return nil
}
func (p *plan) update() {
	p.Version++
	p.ReviewDesigns = 0
	p.Rejected, p.Deferred, p.Delivered = 0, 0, 0
	p.Pending, p.Accepted = 0, 0
	for _, f := range p.Features {
		switch f.Decision {
		case "later":
			p.Deferred++
		case "rejected":
			p.Rejected++
		case "review":
			p.Pending++
		case "accepted":
			if f.Delivered {
				p.Delivered++
				continue
			}
			p.Accepted++
			if len(f.Designs) > 0 && !f.Approved {
				p.ReviewDesigns++
			}
		}
	}
}
func (s *Store) getPlan(w http.ResponseWriter, r *http.Request) {
	s.Lock()
	p := s.plan(r.URL.Query().Get("id"))
	if p != nil {
		if project := s.project(p.Project); project == nil || project.Hidden {
			p = nil
		}
	}
	b, _ := json.Marshal(p)
	s.Unlock()
	if p == nil {
		http.Error(w, "计划不存在或项目不可用", 404)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.Write(b)
}
func (s *Store) planAction(project *Project, a *planCommand) (string, error) {
	if a == nil || project == nil || project.Hidden || !validFields(80, a.ID) {
		return "", invalid
	}
	if a.Kind == "scheduleTask" || a.Kind == "unscheduleTask" {
		return s.configureTask(project, a)
	}
	if len(a.Text) > 8192 {
		return "", invalid
	}
	if a.Kind == "unschedule" {
		return s.configureReview(project.ID, a)
	}
	if !s.canStartTask(project) {
		return "", invalid
	}
	a.Text = strings.TrimSpace(a.Text)
	if a.Kind == "schedule" {
		return s.configureReview(project.ID, a)
	}
	p := s.plan(a.ID)
	if a.Kind == "scan" {
		if !a.Template.valid() || a.Limit < 1 || a.Limit > 10 {
			return "", invalid
		}
		if p != nil {
			if p.Project == project.ID && a.Text == p.Focus && p.Limit == a.Limit && p.Base == a.Base && p.Template == a.Template {
				return p.ID, nil
			}
			return "", invalid
		}
		if a.Base != "" && a.Base != s.baseline(project.ID, a.Text, a.Template.Review) {
			return "", errors.New("增量基线已更新，请重新选择")
		}
		p = &plan{planSummary: planSummary{ID: a.ID, Project: project.ID, Title: "多阶段任务", Created: time.Now().Unix()}, Focus: a.Text, Limit: a.Limit, Features: []*feature{}}
		if a.Base != "" {
			p.Base, p.Title = a.Base, "多阶段任务 · 增量"
		}
		p.Template = a.Template
		if p.Template.Name != "" {
			p.Title += " · " + p.Template.Name
		}
		s.Plans = append(s.Plans, p)
		s.analyze(p, "scan", "", p.scanPrompt())
	} else {
		if p == nil || p.Project != project.ID || p.Version != a.Version {
			return "", errors.New("计划已更新，请核对最新内容")
		}
		if a.Kind == "cancel" {
			if len(a.IDs) != 0 {
				return "", invalid
			}
			s.cancelPlan(p)
			return p.ID, nil
		}
		if p.Task != "" {
			if a.Kind != "stop" {
				return "", errors.New("请等待当前步骤完成")
			}
			for _, j := range s.Jobs {
				if j.ID == p.Task && j.Plan == p.ID && j.Analysis != "" {
					if j.Status == "queued" {
						j.Status = "canceled"
						s.finishAnalysis(j)
						return p.ID, nil
					}
					if r := s.active[j.Chat]; r != nil && r.job == j {
						r.cancel()
						return p.ID, nil
					}
				}
			}
			return "", invalid
		}
		if p.locked() || a.Kind == "start" {
			if err := s.executePlan(p, a); err != nil {
				return "", err
			}
			p.update()
			return p.ID, nil
		}
		for _, id := range a.IDs {
			if f := p.feature(id); f != nil && f.Delivered {
				return "", invalid
			}
		}
		switch a.Kind {
		case "design", "discuss", "approve", "hold", "revise":
			if err := s.designAction(p, a); err != nil {
				return "", err
			}
		case "retryScan":
			if p.Status != "failed" || len(p.Features) > 0 {
				return "", invalid
			}
			s.analyze(p, "scan", "", p.scanPrompt())
		case "accepted", "later", "rejected", "review", "note":
			if len(a.IDs) == 0 || len(a.IDs) > 10 {
				return "", invalid
			}
			for _, id := range a.IDs {
				if p.feature(id) == nil {
					return "", invalid
				}
			}
			for _, id := range a.IDs {
				f := p.feature(id)
				if a.Kind == "note" || a.Kind == "rejected" {
					if f.Note != a.Text && len(f.Designs) > 0 {
						f.Approved = false
						f.Stale = true
					}
					f.Note = a.Text
				}
				if a.Kind != "note" {
					if f.Decision != a.Kind {
						f.Approved = false
					}
					f.Decision = a.Kind
				}
			}
		default:
			return "", invalid
		}
	}
	p.update()
	return p.ID, nil
}

// Called under the scheduler lock. A late analysis or goal result must not
// restore the plan or advance its batch. Keep actual conversation history.
func (s *Store) cancelPlan(p *plan) {
	s.Plans = slices.DeleteFunc(s.Plans, func(other *plan) bool { return other == p })
	task := p.Task
	if f := p.feature(p.Current); f != nil {
		task = f.Job
	}
	if task == "" {
		return
	}
	for i, j := range s.Jobs {
		if j.ID != task || j.Plan != p.ID {
			continue
		}
		if r := s.active[j.Chat]; r != nil && r.job == j {
			r.cancel()
		}
		if j.Status != "queued" {
			return
		}
		// Only the current step is queued. Discard its unused placeholder,
		// never the original chat of a queued resume.
		j.Status = "canceled"
		s.Jobs = slices.Delete(s.Jobs, i, i+1)
		if !slices.ContainsFunc(s.Jobs, func(other *Job) bool { return other.Chat == j.Chat }) {
			s.Chats = slices.DeleteFunc(s.Chats, func(c *Chat) bool {
				return c.ID == j.Chat && c.Thread == "" && !c.Desktop
			})
		}
		break
	}
}

func (p *plan) scanPrompt() string {
	requirements := object{"提案要求": p.Template.Review, "数量上限": p.Limit}
	if p.Focus != "" { // Previously saved plans and older clients.
		requirements["补充要求"] = p.Focus
	}
	b, _ := json.Marshal(requirements)
	return "只读审查当前项目的文档、核心实现、测试与用户路径。禁止修改、提交或部署。按用户价值、影响范围、成本综合降序给出功能、缺陷、技术债提案。每项注明实际文件和代码依据、痛点、收益、影响范围与成本、依赖（无则写无）、可测试的验收标准。不重复已有功能，证据不足可以少于上限或返回空数组。每个字段简洁、使用中文。要求：" + string(b)
}
func stringFields(keys ...string) object {
	props := object{}
	for _, key := range keys {
		props[key] = object{"type": "string"}
	}
	return object{"type": "object", "properties": props, "required": keys, "additionalProperties": false}
}
func analysisSchema(stage string) object {
	if stage == "design" {
		return designSchema()
	}
	if stage == "discuss" {
		return stringFields("answer")
	}
	item := stringFields("title", "category", "problem", "evidence", "value", "effort", "dependencies", "criteria")
	item["properties"].(object)["category"] = object{"type": "string", "enum": []string{"功能", "缺陷", "技术债"}}
	return object{"type": "object", "properties": object{"proposals": object{"type": "array", "items": item}}, "required": []string{"proposals"}, "additionalProperties": false}
}
func validFields(max int, fields ...string) bool {
	for _, v := range fields {
		if strings.TrimSpace(v) == "" || len(v) > max {
			return false
		}
	}
	return true
}
func (p *plan) parseProposals(text string) error {
	var out struct{ Proposals []proposal }
	err := errors.New("提案格式不正确或超过数量上限，未导入提案")
	if len(text) > 128<<10 || json.Unmarshal([]byte(text), &out) != nil || out.Proposals == nil || len(out.Proposals) > p.Limit {
		return err
	}
	features := []*feature{}
	titles := map[string]bool{}
	for _, v := range out.Proposals {
		v.Title = strings.TrimSpace(v.Title)
		if titles[v.Title] || !validFields(240, v.Title) || !slices.Contains([]string{"功能", "缺陷", "技术债"}, v.Category) || !validFields(4096, v.Problem, v.Evidence, v.Value, v.Effort, v.Dependencies, v.Criteria) {
			return err
		}
		titles[v.Title] = true
		features = append(features, &feature{proposal: v, ID: uid(), Decision: "review"})
	}
	p.Features = features
	p.Status = "review"
	return nil
}

// Analyses use the same queue, folder checks and conflict rules as ordinary
// jobs. Their ephemeral threads never become writable mobile conversations.
func (s *Store) analyze(p *plan, stage, featureID, prompt string) {
	c := &Chat{ID: uid(), Project: p.Project, Title: p.Title, Mode: "serial", Analysis: true}
	j := &Job{ID: uid(), Chat: c.ID, Prompt: prompt, Created: time.Now().Unix(), Status: "queued", Plan: p.ID, Analysis: stage, Feature: featureID}
	s.Chats = append(s.Chats, c)
	s.Jobs = append(s.Jobs, j)
	p.Task, p.Status, p.Error = j.ID, stage, ""
}

func (s *Store) finishAnalysis(j *Job) {
	if j.Analysis == "" || j.waiting() || j.Status == "running" {
		return
	}
	p := s.plan(j.Plan)
	if p == nil || p.Task != j.ID {
		return
	}
	p.Task = ""
	var err error
	if j.Status != "completed" {
		err = errors.New("分析已中断，未自动重发")
		if j.Error != "" {
			err = errors.New(j.Error)
		}
	} else if j.Analysis != "scan" {
		err = s.parseDesign(p, j)
	} else {
		err = p.parseProposals(j.Summary)
		if err == nil {
			s.deduplicate(p)
		}
	}
	if err != nil {
		p.Remaining = nil
		p.Status = "failed"
		if j.Analysis != "scan" {
			p.Status = "review"
		}
		p.Error = shortText(err.Error(), 512)
	}
	p.update()
}

// Drop the transient trace once the structured result has been persisted.
// Do so outside queue iteration, including on restart or project removal.
func (s *Store) pruneAnalyses() {
	retired := map[string]bool{}
	s.Jobs = slices.DeleteFunc(s.Jobs, func(j *Job) bool {
		if j.Analysis == "" || j.waiting() || j.Status == "running" || s.active[j.Chat] != nil {
			return false
		}
		s.finishAnalysis(j)
		retired[j.Chat] = true
		return true
	})
	if len(retired) > 0 {
		s.Chats = slices.DeleteFunc(s.Chats, func(c *Chat) bool { return retired[c.ID] && c.Analysis })
		s.commit()
	}
}
