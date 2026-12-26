package main

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"
)

// Only a rejection *before* turn/start is eligible. Older hosts persisted
// the explicit error and the number of automatic retries instead of a flag.
func (j *Job) unsent() bool {
	return !j.Goal && j.Status == "failed" && !j.Compact && j.Turn == "" &&
		(j.Retry == "original" || j.Retry == "" && j.WriterRetries > 0 && strings.HasPrefix(j.Error, "其他窗口仍占用这个会话，本条消息尚未发送。"))
}

func (j *Job) retryID() string {
	return fmt.Sprintf("retry-%x", sha256.Sum256([]byte(j.ID)))
}

func isRetryID(id string) bool {
	digest, ok := strings.CutPrefix(id, "retry-")
	if !ok || len(digest) != sha256.Size*2 {
		return false
	}
	_, err := hex.DecodeString(digest)
	return err == nil
}

func (j *Job) sameInput(other *Job) bool {
	return j.Chat == other.Chat && j.Prompt == other.Prompt && !j.Compact && !other.Compact &&
		(&upload{files: j.Attachments}).matches(other.Attachments)
}

// Reconcile multiple independent failed sends, including failures from old
// clients. Check the full store under the scheduler lock, not a history page.
func (s *Store) superseded(source *Job) bool {
	key := source.retryID()
	for i := len(s.Jobs) - 1; i >= 0; i-- {
		j := s.Jobs[i]
		if j == source {
			break
		}
		if j.ID == key || j.Status != "canceled" && source.sameInput(j) {
			return true
		}
	}
	return false
}

func (s *Store) canFork(c *Chat, p *Project) bool {
	return c.Desktop && c.Thread != "" && !c.Busy && !c.Hidden && !c.ReadOnly && !c.archiving &&
		p != nil && p.nativeID != "" && !p.Hidden && !p.ReadOnly && s.desktop != nil && s.syncIssue == "" &&
		s.active[c.ID] == nil && !slices.ContainsFunc(s.Jobs, func(j *Job) bool { return j.Chat == c.ID && j.waiting() })
}

// Hide superseded failures without deleting any jobs, including queued jobs
// that the user may still want to inspect or cancel.
func (s *Store) retryView(j *Job, c *Chat) *Job {
	v := *j
	if j.Branch != "" {
		v.Retry, v.Error, v.Summary = "", "", "已转到分支会话"
	} else if s.superseded(j) {
		return nil
	} else {
		v.Error = errWriterBusy.Error()
		v.Retry = "original"
		if s.canFork(c, s.project(c.Project)) {
			v.Retry = "fork"
		}
	}
	v.signature = jobVersion(&v)
	return &v
}

var errDuplicate = errors.New("这条消息已重试或已有相同任务，请查看会话和队列。")

// The same deterministic receipt covers both choices and the old enqueue
// protocol. Never send to a second destination after a lost confirmation.
func (s *Store) retry(c *Chat, source *Job, fork bool) (string, error) {
	if source == nil || source.Chat != c.ID || !source.unsent() {
		return "", invalid
	}
	key := source.retryID()
	for _, j := range s.Jobs {
		if j.ID == key {
			if fork && source.Branch == j.Chat || !fork && source.sameInput(j) {
				return j.Chat, nil
			}
			return "", errDuplicate
		}
	}
	if source.Branch != "" || s.superseded(source) {
		return "", errDuplicate
	}
	p := s.project(c.Project)
	if c.ReadOnly || p == nil || p.ReadOnly || p.Hidden || (c.Desktop || p.linked()) && (s.desktop == nil || s.syncIssue != "") {
		return "", errors.New("会话当前不可写，请刷新后重试")
	}
	if fork {
		if !s.canFork(c, p) {
			return "", errors.New("请等原会话空闲后再创建分支")
		}
		source.Branch = uid()
		c = &Chat{ID: source.Branch, Project: c.Project, Mode: c.Mode, ForkFrom: c.ID, Title: shortText("分支 · "+c.Title, 110)}
		s.Chats = append(s.Chats, c)
	}
	s.Jobs = append(s.Jobs, &Job{ID: key, Chat: c.ID, Prompt: source.Prompt,
		Attachments: slices.Clone(source.Attachments), Created: time.Now().Unix(), Status: "queued"})
	return c.ID, nil
}

// Old phones send a regular enqueue with a deterministic retry ID. Validate
// it against the original, never trust a new upload as the retry payload.
func (s *Store) checkEnqueue(a Action) (*Job, error) {
	legacy := isRetryID(a.ID)
	for _, j := range s.Jobs {
		if j.Chat != a.Chat || j.Compact || j.Prompt != a.Text || !a.upload.matches(j.Attachments) {
			continue
		}
		if legacy && j.retryID() == a.ID {
			return j, nil
		}
		if (j.waiting() || j.Status == "running") && (j.WriterRetries > 0 || isRetryID(j.ID)) {
			return nil, errDuplicate
		}
	}
	if legacy {
		return nil, invalid
	}
	return nil, nil
}
