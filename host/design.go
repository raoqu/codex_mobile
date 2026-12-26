package main

import (
	"encoding/json"
	"errors"
	"slices"
)

type design struct {
	Scenario       string          `json:"scenario"`
	Scope          string          `json:"scope"`
	Excluded       string          `json:"excluded"`
	Interaction    string          `json:"interaction"`
	EdgeCases      string          `json:"edgeCases"`
	Implementation string          `json:"implementation"`
	Criteria       string          `json:"criteria"`
	Requires       []string        `json:"requires"`
	Screens        []previewScreen `json:"screens"`
}
type previewScreen struct {
	Title  string `json:"title"`
	Body   string `json:"body"`
	Action string `json:"action"`
}
type discussion struct {
	Question string `json:"question"`
	Answer   string `json:"answer"`
}

func designSchema() object {
	schema := stringFields("scenario", "scope", "excluded", "interaction", "edgeCases", "implementation", "criteria", "requires", "screens")
	fields := schema["properties"].(object)
	fields["requires"] = object{"type": "array", "items": object{"type": "string"}}
	fields["screens"] = object{"type": "array", "items": stringFields("title", "body", "action")}
	return schema
}

func (p *plan) designPrompt(f *feature, stage string) string {
	titles := map[string]string{}
	for _, other := range p.Features {
		if other.ID != f.ID {
			titles[other.ID] = other.Title
		}
	}
	data := object{"设计补充要求": p.Template.Design, "提案": f.proposal, "用户补充": f.Note, "讨论": f.Discussion, "同计划其他提案ID与标题": titles}
	if len(f.Designs) > 0 {
		data["上版设计"] = f.Designs[len(f.Designs)-1]
	}
	if stage == "discuss" {
		data["用户问题"] = p.Question
	}
	raw, _ := json.Marshal(data)
	instruction := "为指定提案独立设计，覆盖场景、范围、排除项、交互、边界、涉及模块与技术方案、可测试验收标准。requires 仅列真正必须先完成的其他提案 ID，没有则空数组。涉及界面时 screens 按操作顺序给出 2 至 5 个示例画面，每屏包含标题、用户所见内容和进入下一屏的按钮文字，末屏按钮返回开头。无界面时给空数组。"
	if stage == "discuss" {
		instruction = "结合当前实现，针对指定提案回答用户问题，给出取舍与依据。"
	}
	return "只读分析，不执行项目变更。" + instruction + "请用中文精简作答。以下为背景数据：" + string(raw)
}

func uniqueIDs(ids []string) bool {
	seen := map[string]bool{}
	for _, id := range ids {
		if seen[id] {
			return false
		}
		seen[id] = true
	}
	return true
}

func (s *Store) designAction(p *plan, a *planCommand) error {
	if len(a.IDs) == 0 || !uniqueIDs(a.IDs) || len(a.IDs) > len(p.Features) {
		return invalid
	}
	for _, id := range a.IDs {
		f := p.feature(id)
		if f == nil || a.Kind != "discuss" && f.Decision != "accepted" {
			return invalid
		}
	}
	f := p.feature(a.IDs[0])
	if a.Kind != "design" && len(a.IDs) != 1 {
		return invalid
	}
	switch a.Kind {
	case "discuss":
		if a.Text == "" {
			return invalid
		}
		p.Question = a.Text
		s.analyze(p, "discuss", f.ID, p.designPrompt(f, "discuss"))
	case "design":
		if len(a.IDs) > 1 && a.Text != "" {
			return invalid
		}
		if a.Text != "" {
			f.Note = a.Text
			f.Stale = len(f.Designs) > 0
		}
		for _, id := range a.IDs {
			p.feature(id).Approved = false
		}
		p.Remaining = slices.Clone(a.IDs[1:])
		s.analyze(p, "design", f.ID, p.designPrompt(f, "design"))
	case "approve":
		if len(f.Designs) == 0 || f.Stale {
			return invalid
		}
		f.Approved = true
	case "revise":
		if a.Text == "" || len(f.Designs) == 0 || f.Stale {
			return invalid
		}
		copy := f.Designs[len(f.Designs)-1]
		copy.Criteria = a.Text
		f.Designs = append(f.Designs, copy)
		f.Approved = false
	case "hold":
		f.Approved = false
	default:
		return invalid
	}
	return nil
}
func (s *Store) parseDesign(p *plan, j *Job) error {
	f := p.feature(j.Feature)
	malformed := errors.New("设计或讨论结果格式不正确，请检查该提案并重试")
	if f == nil || len(j.Summary) > 48<<10 {
		return malformed
	}
	if j.Analysis == "discuss" {
		var out struct{ Answer string }
		if json.Unmarshal([]byte(j.Summary), &out) != nil || !validFields(8192, out.Answer) {
			return malformed
		}
		f.Discussion = append(f.Discussion, discussion{p.Question, out.Answer})
		p.Question = ""
	} else {
		var d design
		if json.Unmarshal([]byte(j.Summary), &d) != nil || !validFields(8192, d.Scenario, d.Scope, d.Excluded, d.Interaction, d.EdgeCases, d.Implementation, d.Criteria) || d.Requires == nil || d.Screens == nil || len(d.Screens) > 6 || !uniqueIDs(d.Requires) {
			return malformed
		}
		for _, screen := range d.Screens {
			if !validFields(2048, screen.Title, screen.Body, screen.Action) {
				return malformed
			}
		}
		for _, id := range d.Requires {
			if id == f.ID || p.feature(id) == nil {
				return errors.New("设计依赖无效，请重新设计")
			}
		}
		f.Designs = append(f.Designs, d)
		f.Approved, f.Stale = false, false
		if len(p.Remaining) > 0 {
			next := p.feature(p.Remaining[0])
			p.Remaining = p.Remaining[1:]
			if next == nil || next.Decision != "accepted" {
				return invalid
			}
			s.analyze(p, "design", next.ID, p.designPrompt(next, "design"))
			return nil
		}
	}
	p.Status = "review"
	return nil
}
