package main

import (
	"encoding/json"
	"fmt"
	"slices"
	"strings"
)

type option struct {
	Label       string `json:"label"`
	Description string `json:"description,omitempty"`
}

type question struct {
	ID       string   `json:"id"`
	Header   string   `json:"header,omitempty"`
	Question string   `json:"question"`
	Options  []option `json:"options,omitempty"`
	IsOther  bool     `json:"isOther,omitempty"`
	IsSecret bool     `json:"isSecret,omitempty"`
}

// Async agent messages have no RPC to resolve. Their replies are normal
// user input, but the phone can present the same controls for both formats.
type asyncQuestion struct {
	Title   string
	Options []string
}

func messageQuestions(raw []asyncQuestion) []question {
	var questions []question
	for i, v := range raw {
		q := question{ID: fmt.Sprint(i), Question: v.Title, IsOther: true}
		for _, label := range v.Options {
			q.Options = append(q.Options, option{Label: label})
		}
		questions = append(questions, q)
	}
	if !validQuestions(questions) {
		return nil
	}
	return questions
}

func validQuestions(questions []question) bool {
	if len(questions) == 0 || len(questions) > 16 {
		return false
	}
	seen := make(map[string]bool)
	for _, q := range questions {
		// Answers are visible in history. Never collect credentials here.
		if q.IsSecret || strings.TrimSpace(q.ID) == "" || seen[q.ID] || strings.TrimSpace(q.Question) == "" {
			return false
		}
		seen[q.ID] = true
		labels := make(map[string]bool)
		for _, choice := range q.Options {
			if strings.TrimSpace(choice.Label) == "" || labels[choice.Label] {
				return false
			}
			labels[choice.Label] = true
		}
	}
	return true
}

func questionText(questions []question) string {
	var blocks []string
	for _, q := range questions {
		lines := []string{q.Question}
		for _, choice := range q.Options {
			lines = append(lines, "- "+choice.Label)
		}
		blocks = append(blocks, strings.Join(lines, "\n"))
	}
	return strings.Join(blocks, "\n\n")
}

// Only this app-server session knows the RPC IDs. The mobile API uses a
// fresh item ID, even if the next server also numbers its requests from 0.
type inputRequests map[string]int // encoded RPC id -> append-only job item index

func (requests inputRequests) accept(s *Store, j *Job, thread string, m message) bool {
	if m.Method != "item/tool/requestUserInput" || thread == "" || j.Turn == "" || j.Compact {
		return false
	}
	var params struct {
		ThreadID, TurnID, ItemID string
		Questions                []question
	}
	if json.Unmarshal(m.Params, &params) != nil || params.ThreadID != thread || params.TurnID != j.Turn ||
		params.ItemID == "" || !validQuestions(params.Questions) {
		return false
	}
	key := string(m.ID)
	if _, exists := requests[key]; exists {
		return true
	}
	s.Lock()
	defer s.Unlock()
	requests[key] = len(j.Items)
	j.Items = append(j.Items, Item{ID: uid(), Kind: "question", Status: "pending", Questions: params.Questions, Text: questionText(params.Questions)})
	s.commit()
	return true
}

func (requests inputRequests) expire(s *Store, j *Job, id json.RawMessage) {
	key := string(id)
	if index, ok := requests[key]; ok {
		delete(requests, key)
		s.Lock()
		j.Items[index].Status = "expired"
		s.commit()
		s.Unlock()
	}
}

func (j *Job) needsInput() bool {
	// A steer answers the latest async prompt. RPC requests can only
	// be answered individually, even if the user steers in the meantime.
	async := true
	for i := len(j.Items) - 1; i >= 0; i-- {
		it := j.Items[i]
		switch it.Kind {
		case "question":
			if it.Status == "pending" {
				return true
			}
			async = false
		case "steer":
			async = false
		case "message":
			if async && len(it.Questions) > 0 {
				return true
			}
		}
	}
	return false
}

func (j *Job) expireQuestions() {
	for i, item := range j.Items {
		if item.Kind == "question" && item.Status == "pending" {
			j.Items[i].Status = "expired"
		}
	}
}

// Run on the single stdio writer. A duplicate, withdrawn or stale reply
// must never become a steer or start another turn.
func (requests inputRequests) answer(s *Store, j *Job, c control, enc *json.Encoder) error {
	for key, index := range requests {
		item := j.Items[index]
		if item.ID != c.request {
			continue
		}
		if len(c.answers) != len(item.Questions) {
			break
		}
		answers := object{}
		var lines []string
		for _, q := range item.Questions {
			value := c.answers[q.ID]
			choice := slices.ContainsFunc(q.Options, func(o option) bool { return o.Label == value })
			if !choice {
				value = strings.TrimSpace(value)
			}
			if value == "" || (!choice && !q.IsOther && len(q.Options) > 0) {
				c.reply <- invalid
				return nil
			}
			answers[q.ID] = object{"answers": []string{value}}
			lines = append(lines, value)
		}
		if err := enc.Encode(object{"id": json.RawMessage(key), "result": object{"answers": answers}}); err != nil {
			return err
		}
		delete(requests, key)
		s.Lock()
		j.Items[index].Status = "answered"
		j.Items[index].Detail = strings.Join(lines, "\n")
		s.commit()
		s.Unlock()
		c.reply <- nil
		return nil
	}
	c.reply <- invalid
	return nil
}
