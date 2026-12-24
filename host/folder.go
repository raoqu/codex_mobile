package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// A stat of the project directory can succeed while the first directory read
// waits for macOS consent. Only probe on a task, never during catalog sync.
func protectedFolder(path string) string {
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	rel, err := filepath.Rel(home, path)
	if err != nil || !filepath.IsLocal(rel) {
		return ""
	}
	first, _, _ := strings.Cut(rel, "/")
	switch strings.ToLower(first) {
	case "downloads":
		return "下载"
	case "documents":
		return "文稿"
	case "desktop":
		return "桌面"
	}
	return ""
}

type folderCheck struct {
	done chan struct{}
	err  error
}

// The OS call may outlive a canceled task. Share only outstanding checks,
// never cache permission decisions or hold the scheduler lock during I/O.
func (s *Store) checkFolder(path string) *folderCheck {
	check := &folderCheck{done: make(chan struct{})}
	if actual, loaded := s.folderChecks.LoadOrStore(path, check); loaded {
		return actual.(*folderCheck)
	}
	go func() {
		dir, err := os.Open(path)
		if err == nil {
			_, err = dir.Readdirnames(1)
			dir.Close()
			if errors.Is(err, io.EOF) {
				err = nil
			}
		}
		check.err = err
		s.folderChecks.Delete(path)
		close(check.done)
	}()
	return check
}

func (s *Store) awaitFolder(ctx context.Context, r *run, folder string, notifyAfter, limit time.Duration) error {
	check := s.checkFolder(r.path)
	notice := time.NewTimer(notifyAfter)
	defer notice.Stop()
	timeout := fmt.Errorf("等待 Mac 访问「%s」文件夹超时，任务未发送。请在 Mac 上确认权限后重发。", folder)
	ctx, cancel := context.WithTimeoutCause(ctx, limit, timeout)
	defer cancel()
	select {
	case <-ctx.Done():
		return context.Cause(ctx)
	case <-check.done:
	case <-notice.C:
		wait, stop := context.WithCancelCause(ctx)
		defer stop(nil)
		s.Lock()
		r.stopWaiting = stop
		r.job.FolderWait = folder
		s.signal()
		s.Unlock()
		select {
		case <-wait.Done():
		case <-check.done:
		}
		// Stop and release are serialized. If a stop succeeded, a concurrent
		// macOS grant must never cause the prompt to be submitted.
		s.Lock()
		r.stopWaiting = nil
		r.job.FolderWait = ""
		s.signal()
		s.Unlock()
		if cause := context.Cause(wait); cause != nil {
			return cause
		}
	}
	if errors.Is(check.err, os.ErrPermission) {
		return fmt.Errorf("Mac 不允许 host 读取「%s」文件夹，任务未发送。请在系统设置的「隐私与安全性」→「文件与文件夹」中检查权限后重发。", folder)
	}
	if check.err != nil {
		return errors.New("Mac 无法读取项目目录，任务未发送。请检查目录是否仍然可用。")
	}
	return ctx.Err()
}
