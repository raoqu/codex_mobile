// The host is the single writer for a personal workspace. Only it ever sees paths.
package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
)

const defaultProjectMode = "parallel"

type Project struct {
	nativeID    string // resolved on desktop refresh, including registered path aliases
	SourceGroup string `json:"sourceGroup,omitempty"` // set on the wire only when a mobile choice overrides the source
	Desktop     bool   `json:"desktop,omitempty"`
	ReadOnly    bool   `json:"readOnly,omitempty"`
	Hidden      bool   `json:"hidden,omitempty"`
	ID          string `json:"id"`
	Group       string `json:"group"`
	Name        string `json:"name"`
	Path        string `json:"path,omitempty"`
	Mode        string `json:"mode"`
}

func (p *Project) linked() bool { return p.Desktop || p.nativeID != "" }

type Chat struct {
	Analysis    bool `json:"analysis,omitempty"`
	archiving   bool
	Archived    bool  `json:"archived,omitempty"`
	Desktop     bool  `json:"desktop,omitempty"`
	ReadOnly    bool  `json:"readOnly,omitempty"`
	Hidden      bool  `json:"hidden,omitempty"`
	Busy        bool  `json:"busy,omitempty"`
	Pinned      bool  `json:"pinned,omitempty"`
	Updated     int64 `json:"updated,omitempty"`
	version     string
	native      turnStamp
	ID          string `json:"id"`
	Project     string `json:"project"`
	Title       string `json:"title"`
	Mode        string `json:"mode"`
	Thread      string `json:"thread,omitempty"`
	ForkFrom    string `json:"forkFrom,omitempty"` // parent chat until the native fork is bound
	Compactions int    `json:"compactions"`
	Used        int64  `json:"used"`
	Window      int64  `json:"window"`
}
type Item struct {
	Questions   []question   `json:"questions,omitempty"`
	Attachments []Attachment `json:"attachments,omitempty"`
	ID          string       `json:"id"`
	Kind        string       `json:"kind"`
	Status      string       `json:"status,omitempty"`
	Text        string       `json:"text"`
	Detail      string       `json:"detail,omitempty"`
}
type Job struct {
	Goal          bool `json:"goal,omitempty"`
	ResumeGoal    bool `json:"resumeGoal,omitempty"`
	before, after string
	Plan          string       `json:"plan,omitempty"`
	Feature       string       `json:"feature,omitempty"`
	Analysis      string       `json:"analysis,omitempty"`
	Attachments   []Attachment `json:"attachments,omitempty"`
	FolderWait    string       `json:"waitingForFolder,omitempty"`
	WriterRetries int          `json:"writerRetries,omitempty"`
	Retry         string       `json:"retry,omitempty"` // "original" after rejection, "fork" when branching is also available
	Branch        string       `json:"branch,omitempty"`
	retryAt       time.Time
	signature     string
	ID            string `json:"id"`
	Chat          string `json:"chat"`
	StartsChat    bool   `json:"startsChat,omitempty"`
	Prompt        string `json:"prompt"`
	Status        string `json:"status"`
	Compact       bool   `json:"compact"`
	Created       int64  `json:"created"`
	Finished      int64  `json:"finished,omitempty"`
	Turn          string `json:"turn,omitempty"`
	Summary       string `json:"summary,omitempty"`
	Error         string `json:"error,omitempty"`
	Items         []Item `json:"items,omitempty"`
}

func (j *Job) waiting() bool { return j.Status == "queued" || j.Status == "steering" }

func (j *Job) interruptSteer() {
	j.Status = "interrupted"
	j.Error = "未收到引导确认，已保留输入。请核对本轮内容后再决定是否重发。"
}

type State struct {
	ScheduledTasks    []taskSchedule    `json:"scheduledTasks,omitempty"`
	Reviews           []reviewSchedule  `json:"reviews,omitempty"`
	Plans             []*plan           `json:"plans,omitempty"`
	AutoArchive       archiveRule       `json:"autoArchive"`
	SchedulingVersion int               `json:"schedulingVersion"`
	CustomGroups      []string          `json:"customGroups,omitempty"`
	GroupChoices      map[string]string `json:"groupChoices,omitempty"`
	Projects          []*Project        `json:"projects"`
	Chats             []*Chat           `json:"chats"`
	Jobs              []*Job            `json:"jobs"`
}
type Action struct {
	Plan        *planCommand      `json:"plan,omitempty"`
	Version     string            `json:"version,omitempty"`  // queue order for a move, job content for edit/cancel
	Position    *int              `json:"position,omitempty"` // zero-based final index
	AutoArchive *archiveRule      `json:"autoArchive,omitempty"`
	Request     string            `json:"request,omitempty"`
	Answers     map[string]string `json:"answers,omitempty"`
	upload      *upload           // Only populated after an authenticated multipart upload.
	Op          string            `json:"op"`
	Project     string            `json:"project"`
	Chat        string            `json:"chat"`
	Job         string            `json:"job"`
	Queued      string            `json:"queued,omitempty"` // source job for steerQueued; Job identifies the active run
	Text        string            `json:"text"`
	Prompt      *string           `json:"prompt,omitempty"` // first message on new, omitted for legacy title-only drafts
	ID          string            `json:"id"`               // client-generated enqueue idempotency key
}
type control struct {
	request  string
	answers  map[string]string
	files    []Attachment
	op, text string
	source   *Job
	reply    chan error
}
type run struct {
	cancel           context.CancelFunc
	desktop          *desktop
	job              *Job
	path, thread     string
	projectPath      string
	rootInfo         os.FileInfo
	forkThread       string
	projectID, title string
	stopWaiting      context.CancelCauseFunc
	commands         chan control
	done             chan struct{}
}
type engine func(context.Context, *Store, *run) error
type Store struct {
	push           *pushService
	viewers        map[string]int
	archiveRetries map[string]time.Time
	folderChecks   sync.Map // project directory -> *folderCheck
	relay          string
	relayChanged   chan struct{}
	fullAccess     bool // launch-time Mac policy, never accepted from the mobile API
	started        bool
	desktop        *desktop
	projectRoots   catalogDirs // desktop identities for the next dispatch, never persisted
	syncIssue      string
	quota          *weeklyQuota
	sync.Mutex
	State
	file    string
	active  map[string]*run
	changed chan struct{}
	dirty   bool
	ctx     context.Context
	execute engine
	workers sync.WaitGroup
}

func uid() string { var b [16]byte; rand.Read(b[:]); return hex.EncodeToString(b[:]) }
func atomicWrite(path string, data []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".saving-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	if e := f.Close(); err == nil {
		err = e
	}
	if err == nil {
		err = os.Rename(f.Name(), path)
	}
	return err
}
func load(ctx context.Context, path string, exec engine) (*Store, error) {
	s := &Store{ctx: ctx, file: path, execute: exec, active: map[string]*run{}, changed: make(chan struct{})}
	b, e := os.ReadFile(path)
	if e == nil {
		if e = json.Unmarshal(b, &s.State); e != nil {
			return nil, e
		}
	} else if !os.IsNotExist(e) {
		return nil, e
	}
	// Never promote a legacy project choice to permission to archive all projects.
	if !s.AutoArchive.valid() {
		s.AutoArchive = archiveRule{Keep: 20}
	}
	// Earlier releases always stored "serial", even for untouched projects.
	// Apply the new default once. Keep per-chat overrides and future choices.
	if s.SchedulingVersion == 0 {
		for _, p := range s.Projects {
			p.Mode = defaultProjectMode
		}
		s.SchedulingVersion = 1
	}
	for _, j := range s.Jobs {
		if j.Status == "steering" {
			j.interruptSteer()
		}
		if j.Status == "running" {
			j.expireQuestions()
			j.FolderWait = ""
			j.Status = "interrupted"
			j.Error = "主机重启，未重放任务。请核对改动后再继续。"
			s.finishGoal(j)
		}
	}
	return s, nil
}
func (s *Store) notify() {
	close(s.changed)
	s.changed = make(chan struct{})
}
func (s *Store) signal() {
	s.notify()
	s.dirty = true
}
func (s *Store) save() error {
	b, e := json.Marshal(s.State)
	if e == nil {
		e = atomicWrite(s.file, b)
	}
	if e == nil {
		s.dirty = false
	}
	return e
}

// Never acknowledge new work if durable storage is unavailable.
func (s *Store) commit() {
	s.signal()
	if e := s.save(); e != nil {
		log.Fatal("保存状态失败，停止接收任务: ", e)
	}
}
func (s *Store) project(id string) *Project {
	for _, p := range s.Projects {
		if p.ID == id {
			return p
		}
	}
	return nil
}
func (s *Store) chat(id string) *Chat {
	for _, c := range s.Chats {
		if c.ID == id {
			return c
		}
	}
	return nil
}
func (s *Store) add(group, name, path string) error {
	path, e := filepath.Abs(path)
	if e != nil {
		return e
	}
	path, e = filepath.EvalSymlinks(path)
	if e != nil {
		return e
	}
	info, e := os.Stat(path)
	if e != nil || !info.IsDir() || path == "/" || name == "" || group == "" {
		return errors.New("项目名称、分组或路径无效")
	}
	for _, p := range s.Projects {
		if p.Path == path {
			p.Group = group
			p.Name = name
			return s.save()
		}
	}
	s.Projects = append(s.Projects, &Project{ID: uid(), Name: name, Group: group, Path: path, Mode: defaultProjectMode})
	return s.save()
}
func conflict(p *Project, a, b *Chat) bool {
	if a.ID == b.ID || a.Thread != "" && a.Thread == b.Thread || a.ForkFrom == b.ID || b.ForkFrom == a.ID {
		return true
	}
	if a.Project != b.Project {
		return false
	}
	if a.Mode == "serial" || b.Mode == "serial" {
		return true
	}
	return p.Mode == "serial" && a.Mode != "parallel" && b.Mode != "parallel"
}

// A blocked exclusive task is a barrier for later conflicting tasks.
func (s *Store) schedule() {
	defer s.pruneAnalyses()
	if s.ctx.Err() != nil {
		return
	}
	blocked := []*Chat{}
	for _, j := range s.Jobs {
		if j.Status != "queued" {
			continue
		}
		c := s.chat(j.Chat)
		p := s.project(c.Project)
		if c.Hidden || p.Hidden || c.ReadOnly || p.ReadOnly {
			j.Status = "canceled"
			j.Error = "项目或会话已不可用"
			s.finishGoal(j)
			s.commit()
			continue
		}
		if (c.Desktop || p.linked()) && (s.desktop == nil || s.syncIssue != "") {
			blocked = append(blocked, c)
			continue
		}
		busy := time.Now().Before(j.retryAt) || slices.ContainsFunc(blocked, func(b *Chat) bool { return conflict(p, c, b) })
		for _, other := range s.Chats {
			if other.Busy && !other.Hidden && conflict(p, c, other) {
				busy = true
				break
			}
		}
		for id := range s.active {
			if conflict(p, c, s.chat(id)) {
				busy = true
				break
			}
		}
		if busy {
			blocked = append(blocked, c)
			continue
		}
		r := &run{job: j, path: p.Path, rootInfo: s.projectRoots[p.Path], thread: c.Thread, commands: make(chan control), done: make(chan struct{})}
		if c.ForkFrom != "" {
			parent := s.chat(c.ForkFrom)
			if parent == nil || parent.Project != p.ID || !parent.Desktop || parent.Hidden || parent.ReadOnly || parent.Thread == "" || p.nativeID == "" {
				j.Status, j.Error = "canceled", "原会话已不可用，未创建分支。"
				s.commit()
				continue
			}
			if parent.archiving {
				blocked = append(blocked, c)
				continue
			}
			r.forkThread = parent.Thread
		}
		j.Status = "running"
		j.retryAt = time.Time{}
		if c.Desktop || p.linked() {
			r.desktop = s.desktop
			r.projectID, r.title = p.nativeID, c.Title
		}
		// Publish the cancellation handle before a plan can be removed.
		ctx, cancel := context.WithTimeout(s.ctx, 2*time.Hour)
		r.cancel = cancel
		s.active[c.ID] = r
		s.commit()
		s.workers.Add(1)
		go s.work(ctx, r)
	}
}
func (s *Store) work(ctx context.Context, r *run) {
	defer s.workers.Done()
	defer r.cancel()
	var after string
	e := ctx.Err()
	if e == nil {
		e = s.execute(ctx, s, r)
	}
	if r.job.Goal && e == nil {
		after = revisionAt(ctx, r.path)
	}
	s.Lock()
	r.job.after = after
	defer s.Unlock()
	j := r.job
	j.expireQuestions()
	if ctx.Err() == context.Canceled && s.ctx.Err() == nil {
		e = errStopped
	}
	rejected := e == errWriterBusy && r.thread != "" && j.Turn == "" && ctx.Err() == nil
	if rejected && !isRetryID(j.ID) && j.WriterRetries >= 0 && j.WriterRetries < len(writerDelays) {
		// Release the worker and keep this input in its original queue slot.
		// The next attempt must pass all scheduling and desktop checks again.
		delay := writerDelays[j.WriterRetries]
		j.WriterRetries++
		j.Status = "queued"
		j.retryAt = time.Now().Add(delay)
		time.AfterFunc(delay, func() {
			s.Lock()
			defer s.Unlock()
			if j.Status == "queued" {
				s.schedule()
			}
		})
	} else if e != nil {
		j.Status = "failed"
		j.Error = e.Error()
		if rejected && !j.Compact {
			j.Retry = "original"
		}
		if errors.Is(e, errStopped) || ctx.Err() != nil {
			j.Status = "interrupted"
		}
	} else {
		j.Status = "completed"
		if j.Summary == "" {
			for _, it := range j.Items {
				if it.Kind == "message" {
					j.Summary = it.Text
				}
			}
		}
		if j.Compact && j.Summary == "" {
			j.Summary = "上下文已压缩"
		}
	}
	if !j.waiting() {
		now := time.Now()
		j.Finished = now.Unix()
		if r.desktop == nil {
			s.chat(j.Chat).Updated = now.UnixMilli()
		}
	}
	if r.desktop != nil {
		select {
		case r.desktop.refresh <- struct{}{}:
		default:
		}
	}
	// A disconnected App Server may already have accepted the prompt.
	// Do not replay a still-unconfirmed steer as a separate turn.
	for _, source := range s.Jobs {
		if source.Chat == j.Chat && source.Status == "steering" {
			source.interruptSteer()
		}
	}
	close(r.done)
	delete(s.active, j.Chat)
	s.finishAnalysis(j)
	s.finishGoal(j)
	s.commit()
	s.schedule()
}

var errStopped = errors.New("已停止")
var errWriterBusy = errors.New("其他窗口仍占用这个会话，本条消息尚未发送。切换会话可能不会释放占用。请在 Mac 上完全退出占用会话的应用后重试。")
var writerDelays = [...]time.Duration{
	2 * time.Second, 4 * time.Second, 8 * time.Second, 16 * time.Second,
	30 * time.Second, 30 * time.Second, 30 * time.Second,
}
var invalid = errors.New("操作无效或任务状态已变化")

func validJobID(id string) bool {
	return len(id) <= 128 && !strings.HasPrefix(id, "desktop-")
}

// The caller commits the chat and first message together under the scheduler lock.
func (s *Store) addConversation(project, chat, job, prompt string, files []Attachment, created int64) {
	s.Chats = append(s.Chats, &Chat{ID: chat, Title: initialTitle(prompt), Project: project, Mode: "inherit"})
	s.Jobs = append(s.Jobs, &Job{ID: job, Chat: chat, StartsChat: true, Prompt: prompt, Attachments: files, Created: created, Status: "queued"})
}

func (s *Store) act(ctx context.Context, a Action) (string, error) {
	if a.Op == "archive" {
		return a.Chat, s.archive(ctx, a.Chat)
	}
	s.Lock()
	defer s.Unlock()
	a.Text = strings.TrimSpace(a.Text)
	c := s.chat(a.Chat)
	p := s.project(a.Project)
	i := slices.IndexFunc(s.Jobs, func(j *Job) bool { return j.ID == a.Job && j.Chat == a.Chat })
	var id string
	switch a.Op {
	case "plan":
		var e error
		id, e = s.planAction(p, a.Plan)
		if e != nil {
			return "", e
		}
	case "new":
		if p != nil && !s.canStartTask(p) {
			return "", errors.New("桌面项目不可用")
		}
		if p == nil {
			return "", invalid
		}
		id = uid()
		if a.Prompt != nil {
			prompt := strings.TrimSpace(*a.Prompt)
			if prompt == "" || a.ID == "" || !validJobID(a.ID) {
				return "", invalid
			}
			for _, j := range s.Jobs {
				if j.ID != a.ID {
					continue
				}
				// A lost response can be retried even after the desktop renamed the chat.
				existing := s.chat(j.Chat)
				if j.StartsChat && j.Prompt == prompt && a.upload.matches(j.Attachments) && existing != nil && !existing.Hidden && existing.Project == p.ID {
					return existing.ID, nil
				}
				return "", invalid
			}
			s.addConversation(p.ID, id, a.ID, prompt, a.upload.take(), time.Now().Unix())
		} else {
			if a.Text == "" || len(a.Text) > 256 {
				return "", invalid
			}
			s.Chats = append(s.Chats, &Chat{ID: id, Title: a.Text, Project: p.ID, Mode: "inherit"})
		}
	case "createGroup", "assignGroup":
		if p == nil || p.Hidden {
			return "", invalid
		}
		if err := s.groupProject(p, a.Op == "createGroup", a.Text); err != nil {
			return "", err
		}
	case "projectMode":
		if p == nil || (a.Text != "parallel" && a.Text != "serial") {
			return "", invalid
		}
		p.Mode = a.Text
	case "autoArchive":
		if a.Project != "" {
			return "", errors.New("自动归档已改为所有项目共用，请升级手机应用")
		}
		if err := s.setArchiveRule(a.AutoArchive); err != nil {
			return "", err
		}
	default:
		if c == nil || c.Hidden || c.archiving || c.Analysis {
			return "", invalid
		}
		if s.currentGoal(c.ID) && a.Op != "cancel" && a.Op != "stop" && a.Op != "steer" && a.Op != "answer" {
			return "", errors.New("请在项目计划管理执行中的目标")
		}
		switch a.Op {
		case "retry", "forkRetry":
			if i < 0 {
				return "", invalid
			}
			var err error
			id, err = s.retry(c, s.Jobs[i], a.Op == "forkRetry")
			if err != nil {
				return "", err
			}
		case "mode":
			if !slices.Contains([]string{"parallel", "serial", "inherit"}, a.Text) {
				return "", invalid
			}
			c.Mode = a.Text
		case "enqueue", "compact":
			project := s.project(c.Project)
			if c.ReadOnly || project == nil || project.ReadOnly || project.Hidden || (c.Desktop || project.linked()) && (s.desktop == nil || s.syncIssue != "") {
				return "", errors.New("桌面会话当前仅供查看")
			}
			if a.Op == "compact" && c.Desktop && c.Busy && s.active[c.ID] == nil {
				return "", errors.New("桌面端正在执行，请等待本轮结束")
			}
			if a.Op == "compact" {
				if c.Thread == "" {
					return "", errors.New("请先完成一轮对话")
				}
				a.Text = "压缩上下文"
			}
			if a.Text == "" || !validJobID(a.ID) {
				return "", invalid
			}
			id = a.ID
			if id == "" {
				id = uid()
			}
			for _, j := range s.Jobs {
				if j.ID == id {
					if j.Chat == a.Chat && j.Prompt == a.Text && a.upload.matches(j.Attachments) && j.Compact == (a.Op == "compact") {
						return id, nil
					}
					return "", invalid
				}
			}
			if a.Op == "enqueue" {
				source, err := s.checkEnqueue(a)
				if err != nil {
					return "", err
				}
				if source != nil {
					if _, err := s.retry(c, source, false); err != nil {
						return "", err
					}
					break
				}
			}
			s.Jobs = append(s.Jobs, &Job{ID: id, Chat: c.ID, Prompt: a.Text, Attachments: a.upload.take(), Created: time.Now().Unix(), Status: "queued", Compact: a.Op == "compact"})
		case "cancel", "up", "moveQueued", "editQueued":
			if i < 0 || s.Jobs[i].Status != "queued" {
				return "", invalid
			}
			switch a.Op {
			case "moveQueued":
				if err := s.moveQueued(s.Jobs[i], a); err != nil {
					return "", err
				}
			case "editQueued":
				if err := s.editQueued(c, s.Jobs[i], a); err != nil {
					return "", err
				}
			case "cancel":
				if a.Version != "" && a.Version != jobVersion(s.Jobs[i]) {
					return "", errQueueChanged
				}
				s.Jobs[i].Status = "canceled"
				s.finishGoal(s.Jobs[i])
			case "up":
				for k := i - 1; k >= 0; k-- {
					if s.Jobs[k].Chat == a.Chat && s.Jobs[k].Status == "queued" {
						s.Jobs[k], s.Jobs[i] = s.Jobs[i], s.Jobs[k]
						break
					}
				}
			}
		case "steer", "steerQueued", "stop", "answer":
			r := s.active[a.Chat]
			if r == nil || r.job.ID != a.Job {
				return "", invalid
			}
			if a.Op == "stop" && r.stopWaiting != nil {
				r.stopWaiting(errStopped)
				r.stopWaiting = nil
				return "", nil
			}
			if r.job.Turn == "" || (a.Op != "stop" && r.job.Compact) {
				return "", invalid
			}
			cmd := control{op: a.Op, text: a.Text, reply: make(chan error, 1)}
			if a.Op == "answer" {
				if a.Request == "" || len(a.Answers) == 0 {
					return "", invalid
				}
				cmd.request, cmd.answers = a.Request, a.Answers
			}
			if a.Op == "steerQueued" {
				k := slices.IndexFunc(s.Jobs, func(j *Job) bool {
					return j.ID == a.Queued && j.Chat == c.ID && j.Status == "queued" && !j.Compact
				})
				if k == -1 || a.Queued == "" {
					return "", invalid
				}
				cmd.op, cmd.source, cmd.text = "steer", s.Jobs[k], s.Jobs[k].Prompt
				cmd.files = s.Jobs[k].Attachments
			}
			if cmd.op == "steer" && cmd.text == "" {
				return "", invalid
			}
			if a.upload != nil {
				cmd.files = a.upload.files
			}
			s.Unlock()
			defer s.Lock()
			select {
			case r.commands <- cmd:
				a.upload.take() // The running turn may retain files even if the HTTP client disconnects.
			case <-r.done:
				return "", invalid
			case <-ctx.Done():
				return "", ctx.Err()
			}
			// An explicit rejection means the new upload was not attached to
			// the turn. On timeout keep it, since Codex may have accepted it.
			confirmed := func(err error) (string, error) {
				if err != nil && a.upload != nil {
					a.upload.retained = false
				}
				return "", err
			}
			select {
			case e := <-cmd.reply:
				return confirmed(e)
			case <-r.done:
				select {
				case e := <-cmd.reply:
					return confirmed(e)
				default:
					return "", invalid
				}
			case <-ctx.Done():
				return "", ctx.Err()
			}
		default:
			return "", invalid
		}
	}
	s.commit()
	s.schedule()
	return id, nil
}
func (s *Store) start() {
	s.Lock()
	s.started = true
	defer s.Unlock()
	s.commit()
	s.schedule()
	go func() {
		t := time.NewTicker(time.Second)
		defer t.Stop()
		for {
			select {
			case <-s.ctx.Done():
				return
			case <-t.C:
				s.Lock()
				if s.dirty {
					if e := s.save(); e != nil {
						log.Print(fmt.Errorf("checkpoint: %w", e))
					}
				}
				s.Unlock()
			}
		}
	}()
}
