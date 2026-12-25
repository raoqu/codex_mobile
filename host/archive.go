package main

import (
	"context"
	"database/sql"
	"errors"
	"path/filepath"
	"slices"
	"time"
)

// Hold the same scan lock as refreshDesktop so a pre-archive snapshot cannot
// bring the thread back. Release the scheduler lock during SQLite and RPC I/O.
func (s *Store) archive(ctx context.Context, id string) error {
	d := s.desktop
	if d != nil {
		d.refreshMu.Lock()
		defer d.refreshMu.Unlock()
	}
	s.Lock()
	defer s.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	c := s.chat(id)
	if c == nil {
		return invalid
	}
	if c.Hidden {
		return nil
	}
	if c.archiving || c.Busy || s.active[id] != nil || slices.ContainsFunc(s.Jobs, func(j *Job) bool {
		return j.Chat == id && (j.Status == "running" || j.waiting())
	}) {
		return errors.New("会话正在执行或排队，请等待任务结束后归档")
	}
	if c.Thread != "" {
		p := s.project(c.Project)
		native := c.Desktop || (p != nil && p.linked())
		if native && (d == nil || s.syncIssue != "") {
			return errors.New("桌面索引暂不可用，请刷新后重试")
		}
		thread := c.Thread
		c.archiving = true
		s.Unlock()
		var err error
		if native {
			err = d.archive(ctx, thread)
		} else {
			err = archiveThread(ctx, cliPath(), "", filepath.Dir(s.file), thread)
		}
		s.Lock()
		c.archiving = false
		if err != nil {
			return err
		}
	}
	// Preserve past jobs and the mobile ID for a possible desktop unarchive.
	// A local-only entry must remain hidden even if its project reappears.
	c.Hidden = true
	c.Archived = true
	s.commit()
	return nil
}

func (d *desktop) archive(ctx context.Context, thread string) error {
	var archived bool
	err := d.meta.QueryRowContext(ctx, "SELECT archived FROM threads WHERE id=?", thread).Scan(&archived)
	if errors.Is(err, sql.ErrNoRows) || archived {
		return nil
	}
	if err != nil {
		return errors.New("无法确认桌面会话状态，请刷新后重试")
	}
	var status string
	err = d.history.QueryRowContext(ctx, "SELECT status FROM thread_turns WHERE thread_id=? ORDER BY rollout_ordinal DESC LIMIT 1", thread).Scan(&status)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return errors.New("无法确认桌面任务状态，请刷新后重试")
	}
	if status == "inProgress" {
		return errors.New("桌面端正在执行，请等待本轮结束后归档")
	}
	if err := archiveThread(ctx, d.bin, d.home, d.home, thread); err != nil {
		return err
	}
	// A missing rollout alone is not enough to discard a still-listed thread.
	err = d.meta.QueryRowContext(ctx, "SELECT archived FROM threads WHERE id=?", thread).Scan(&archived)
	if errors.Is(err, sql.ErrNoRows) || (err == nil && archived) {
		return nil
	}
	return errors.New("桌面索引尚未确认归档，请刷新后核对会话状态")
}

// Archive by the stored thread ID only. Never resume a thread or start a turn.
func archiveThread(parent context.Context, bin, home, dir, thread string) error {
	ctx, cancel := context.WithTimeout(parent, 12*time.Second)
	defer cancel()
	_, err := appServerCall(ctx, bin, home, dir, "thread/archive", object{"threadId": thread})
	var rpc *rpcError
	if errors.As(err, &rpc) && rpc.Code == -32600 && rpc.Message == "no rollout found for thread id "+thread {
		return nil
	}
	if err != nil {
		return errors.New("Codex 未确认归档，请检查主机配置并刷新会话状态")
	}
	return nil
}
