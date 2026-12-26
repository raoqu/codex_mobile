package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"slices"
	"strings"
)

var errQueueChanged = errors.New("排队任务已变化，请核对最新列表后重试。")

// The queue is a projection of the scheduler's order, never a second work list.
// Include the scheduling policy in the drag token, even when all IDs still match.
func (s *Store) queue() ([]*Job, string) {
	jobs := []*Job{}
	digest := sha256.New()
	enc := json.NewEncoder(digest)
	for _, j := range s.Jobs {
		if !j.waiting() || j.Analysis != "" {
			continue
		}
		c := s.chat(j.Chat)
		if c == nil || c.Hidden {
			continue
		}
		p := s.project(c.Project)
		if p == nil || p.Hidden {
			continue
		}
		jobs = append(jobs, j)
		_ = enc.Encode([4]string{jobVersion(j), p.ID, p.Mode, c.Mode})
	}
	return jobs, hex.EncodeToString(digest.Sum(nil))
}

// Called with the scheduler lock held. Apply a single insertion atomically so
// no worker can start in an intermediate ordering while a drag crosses rows.
func (s *Store) moveQueued(job *Job, a Action) error {
	jobs, version := s.queue()
	from := slices.Index(jobs, job)
	if a.Version != version || from < 0 || a.Position == nil || *a.Position < 0 || *a.Position >= len(jobs) {
		return errQueueChanged
	}
	to := *a.Position
	for _, j := range jobs[min(from, to) : max(from, to)+1] {
		if j.Status != "queued" {
			return errors.New("正在确认引导，请稍后再调整顺序。")
		}
	}
	jobs = slices.Delete(jobs, from, from+1)
	jobs = slices.Insert(jobs, to, job)
	// A task from another chat can move before an earlier running turn in
	// its own chat if only the old slots are swapped. Keep the entire history
	// (including running turns) in place relative to itself, ahead of the queue.
	moving := make(map[*Job]bool, len(jobs))
	for _, j := range jobs {
		moving[j] = true
	}
	s.Jobs = slices.DeleteFunc(s.Jobs, func(j *Job) bool { return moving[j] })
	s.Jobs = append(s.Jobs, jobs...)
	return nil
}

func (s *Store) editQueued(c *Chat, j *Job, a Action) error {
	p := s.project(c.Project)
	if j.Compact || a.Text == "" || c.ReadOnly || p == nil || p.Hidden || p.ReadOnly {
		return invalid
	}
	if a.Version != jobVersion(j) {
		return errQueueChanged
	}
	if j.Prompt == a.Text {
		return nil
	}
	// Apply the same duplicate-retry protection as enqueue, using the
	// existing attachments. Editing never cancels and re-submits the job.
	if _, err := s.checkEnqueue(Action{Chat: c.ID, Text: a.Text, upload: &upload{files: j.Attachments}}); err != nil {
		return err
	}
	if j.StartsChat && c.Thread == "" && c.Title == initialTitle(j.Prompt) {
		c.Title = initialTitle(a.Text)
	}
	j.Prompt = a.Text
	return nil
}

func initialTitle(prompt string) string {
	return shortText(strings.Join(strings.Fields(prompt), " "), 110)
}
