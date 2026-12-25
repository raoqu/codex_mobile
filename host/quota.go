package main

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"os"
	"path/filepath"
	"time"
)

const quotaWeek = 7 * 24 * time.Hour

type weeklyQuota struct {
	RemainingPercent int   `json:"remainingPercent"`
	ResetsAt         int64 `json:"resetsAt"`
	UpdatedAt        int64 `json:"updatedAt"`
}

func (q weeklyQuota) valid(now time.Time) bool {
	return q.RemainingPercent >= 0 && q.RemainingPercent <= 100 &&
		q.UpdatedAt > 0 && q.UpdatedAt <= now.Unix() && q.ResetsAt > now.Unix() &&
		q.ResetsAt-q.UpdatedAt <= int64(quotaWeek/time.Second)
}

func (q weeklyQuota) nextUpdate() time.Time {
	return time.Unix(min(q.UpdatedAt+int64(time.Hour/time.Second), q.ResetsAt), 0)
}

func parseWeeklyQuota(raw json.RawMessage, now time.Time) (*weeklyQuota, error) {
	type window struct {
		UsedPercent        *int
		WindowDurationMins int
		ResetsAt           int64
	}
	type bucket struct {
		LimitID            string
		Primary, Secondary *window
	}
	var result struct {
		RateLimits          *bucket
		RateLimitsByLimitID map[string]*bucket
	}
	if err := json.Unmarshal(raw, &result); err != nil {
		return nil, err
	}
	b := result.RateLimitsByLimitID["codex"]
	if b == nil {
		b = result.RateLimits
	}
	if b != nil && (b.LimitID == "" || b.LimitID == "codex") {
		for _, w := range []*window{b.Primary, b.Secondary} {
			if w == nil || w.WindowDurationMins != int(quotaWeek/time.Minute) || w.UsedPercent == nil {
				continue
			}
			q := weeklyQuota{RemainingPercent: 100 - *w.UsedPercent, ResetsAt: w.ResetsAt, UpdatedAt: now.Unix()}
			if q.valid(now) {
				return &q, nil
			}
		}
	}
	return nil, errors.New("未收到有效的 Codex 周额度")
}

func cachedQuota(path string, now time.Time) *weeklyQuota {
	data, err := os.ReadFile(path)
	q := weeklyQuota{RemainingPercent: -1} // A missing percentage is not zero remaining.
	if err != nil || json.Unmarshal(data, &q) != nil || !q.valid(now) {
		return nil
	}
	return &q
}

func updateQuota(ctx context.Context, path string) (*weeklyQuota, error) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	raw, err := appServerCall(ctx, cliPath(), "", filepath.Dir(path), "account/rateLimits/read", object{})
	if err != nil {
		return nil, err
	}
	q, err := parseWeeklyQuota(raw, time.Now())
	if err != nil {
		return nil, err
	}
	data, err := json.Marshal(q)
	if err != nil {
		return nil, err
	}
	if err := atomicWrite(path, data); err != nil {
		return nil, err
	}
	return q, nil
}

func (s *Store) publishQuota(q *weeklyQuota) {
	s.Lock()
	defer s.Unlock()
	s.quota = q
	s.notify()
}

// One worker per host, independent of the number of clients and active tasks.
func (s *Store) watchQuota(dir string) {
	defer s.workers.Done()
	path := filepath.Join(dir, "weekly-quota.json")
	var next time.Time
	if q := cachedQuota(path, time.Now()); q != nil {
		s.publishQuota(q)
		next = q.nextUpdate()
	}
	for s.ctx.Err() == nil {
		if wait := time.Until(next); wait > 0 {
			// Recheck wall time after Mac sleep, even if the monotonic clock paused.
			select {
			case <-s.ctx.Done():
				return
			case <-time.After(min(wait, time.Minute)):
				continue
			}
		}
		next = s.refreshQuota(path)
	}
}

func (s *Store) refreshQuota(path string) time.Time {
	q, err := updateQuota(s.ctx, path)
	if err != nil {
		if s.ctx.Err() == nil {
			log.Print("周额度更新失败，2 分钟后重试: ", err)
		}
		return time.Now().Add(2 * time.Minute).Round(0)
	}
	s.publishQuota(q)
	return q.nextUpdate()
}
