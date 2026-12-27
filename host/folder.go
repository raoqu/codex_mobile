package main

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Resolve only the trusted project root. Resolving arbitrary paths inside it
// would turn links to unrelated files into authorized download paths.
func projectRoot(path string) (string, os.FileInfo, error) {
	if !filepath.IsAbs(path) {
		return "", nil, os.ErrInvalid
	}
	real, err := filepath.EvalSymlinks(path)
	if err != nil {
		return "", nil, err
	}
	info, err := os.Stat(real)
	if err != nil {
		return "", nil, err
	}
	if !info.IsDir() || real == "/" {
		return "", nil, os.ErrInvalid
	}
	if real != path {
		link, err := os.Stat(path)
		if err != nil {
			return "", nil, err
		}
		if !os.SameFile(info, link) {
			return "", nil, os.ErrInvalid
		}
	}
	return real, info, nil
}

var errProjectChanged = errors.New("项目目录或符号链接的目标已变化，任务未发送。请检查挂载位置并刷新项目。")

// Keep the desktop's spelling for project membership, but give the sandbox
// a physical writable root. This runs outside the scheduler lock on every try.
func (s *Store) prepareWorkspace(ctx context.Context, r *run) error {
	real, info, err := projectRoot(r.path)
	if errors.Is(err, os.ErrPermission) {
		return errors.New("Mac 不允许 host 访问项目目录，任务未发送。请检查目标目录和磁盘的访问权限。")
	}
	if err != nil {
		return errors.New("无法访问项目目录，任务未发送。请检查磁盘是否已挂载、符号链接是否有效。")
	}
	if r.rootInfo != nil && !os.SameFile(r.rootInfo, info) {
		return errProjectChanged
	}
	r.projectPath, r.path, r.rootInfo = r.path, real, info
	if folder := cmp.Or(protectedFolder(real), protectedFolder(r.projectPath)); folder != "" {
		if err := s.awaitFolder(ctx, r, folder, time.Second, 15*time.Minute); err != nil {
			return err
		}
		return r.checkWorkspace()
	}
	return ctx.Err()
}

func (r *run) checkWorkspace() error {
	path, info, err := projectRoot(r.projectPath)
	if err != nil || path != r.path || !os.SameFile(info, r.rootInfo) {
		return errProjectChanged
	}
	return nil
}

// A stat of the project directory can succeed while the first directory read
// waits for macOS consent. Only probe on a task, never during catalog sync.
func protectedFolder(path string) string {
	if strings.HasPrefix(path, "/Volumes/") {
		return "外置或网络磁盘"
	}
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
