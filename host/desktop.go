package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"sync"
	"time"

	_ "modernc.org/sqlite"
)

const bundledCLI = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
const looseProject = "desktop-inbox"

// Only the Go service's own index and cache are writable. Keep the original
// WAL databases live (immutable=1 would miss new data in uncheckpointed WAL).
type desktop struct {
	meta, settings, history *sql.DB
	home, bin               string
	bootstrapRoot           string
	cache                   *pageCache
	refresh                 chan struct{}
	refreshMu               sync.Mutex
	lastRefresh             time.Time
}

func readDB(dir, name string) (*sql.DB, error) {
	u := url.URL{Scheme: "file", Path: filepath.Join(dir, name)}
	db, err := sql.Open("sqlite", u.String()+"?mode=ro&_pragma=query_only(1)&_pragma=busy_timeout(800)&_pragma=trusted_schema(0)")
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(2)
	return db, nil
}
func openDesktop(home, dir, bin string) (*desktop, error) {
	if !filepath.IsAbs(home) {
		return nil, errors.New("Codex 数据目录应为绝对路径")
	}
	d := &desktop{home: home, bin: bin, bootstrapRoot: os.Getenv("MOBILE_BOOTSTRAP_ROOT"), refresh: make(chan struct{}, 1)}
	var err error
	for db, name := range map[**sql.DB]string{&d.meta: "state_5.sqlite", &d.settings: ".codex-global-state.sqlite", &d.history: "thread_history_1.sqlite"} {
		if *db, err = readDB(home, name); err != nil {
			d.close()
			return nil, err
		}
	}
	d.cache, err = newPageCache(filepath.Join(dir, "desktop-pages"))
	if err != nil {
		d.close()
		return nil, err
	}
	return d, nil
}
func (d *desktop) close() {
	for _, db := range []*sql.DB{d.meta, d.settings, d.history} {
		if db != nil {
			db.Close()
		}
	}
}

type sidebar struct {
	ids           map[string]map[string]string
	local         map[string]json.RawMessage
	assigned      map[string]struct{ ProjectID, ProjectKind string }
	pinned, loose []string
}

func (d *desktop) sidebar(ctx context.Context) (sidebar, error) {
	var v sidebar
	rows, e := d.settings.QueryContext(ctx, `SELECT key,value FROM settings WHERE scope='global' AND key IN ('app-server-project-id-by-legacy-project-id-by-host','local-projects','thread-project-assignments','pinned-project-ids','projectless-thread-ids')`)
	if e != nil {
		return v, e
	}
	defer rows.Close()
	for rows.Next() {
		var k string
		var raw []byte
		if e = rows.Scan(&k, &raw); e != nil {
			return v, e
		}
		var dst any
		switch k {
		case "app-server-project-id-by-legacy-project-id-by-host":
			dst = &v.ids
		case "local-projects":
			dst = &v.local
		case "thread-project-assignments":
			dst = &v.assigned
		case "pinned-project-ids":
			dst = &v.pinned
		case "projectless-thread-ids":
			dst = &v.loose
		}
		if e = json.Unmarshal(raw, dst); e != nil {
			return v, e
		}
	}
	return v, rows.Err()
}

func shortText(text string, n int) string {
	text = strings.TrimSpace(text)
	if r := []rune(text); len(r) > n {
		return string(r[:n]) + "…"
	}
	return text
}

// Stat each directory once per scan. A project symlink can change targets
// between refreshes, and many threads can share the same resolved cwd.
type catalogDirs map[string]os.FileInfo

func (dirs catalogDirs) lookup(path string) os.FileInfo {
	if !filepath.IsAbs(path) {
		return nil
	}
	if info, ok := dirs[path]; ok {
		return info
	}
	info, err := os.Stat(path)
	if err != nil || !info.IsDir() {
		info = nil
	}
	dirs[path] = info
	return info
}

func (dirs catalogDirs) same(a, b string) bool {
	left, right := dirs.lookup(a), dirs.lookup(b)
	return left != nil && right != nil && os.SameFile(left, right)
}

type turnStamp struct {
	id, status string
	at         int64
}

type catalog struct {
	projects []*Project
	chats    []*Chat
	roots    catalogDirs
}

func (d *desktop) catalog(ctx context.Context) (catalog, error) {
	index := catalog{roots: catalogDirs{}}
	sidebar, err := d.sidebar(ctx)
	if err != nil {
		return index, err
	}
	ids := sidebar.ids["local:"+d.home]
	translate := func(id string) string {
		if mapped := ids[id]; mapped != "" {
			return mapped
		}
		return id
	}
	// The native database and migration map can outlive a sidebar removal.
	// An explicit empty sidebar is different from an installation without it.
	listed := map[string]bool{}
	for id := range sidebar.local {
		listed[translate(id)] = true
	}
	pins := map[string]int{}
	for i, id := range sidebar.pinned {
		pins[translate(id)] = i + 1
	}
	rows, err := d.meta.QueryContext(ctx, `SELECT p.id,p.name,r.path FROM projects p JOIN project_roots r ON r.project_id=p.id ORDER BY p.position,r.position`)
	if err != nil {
		return index, err
	}
	defer rows.Close()
	byID := map[string]*Project{}
	byRoot := map[string]*Project{}
	dirs := catalogDirs{}
	_, binErr := os.Stat(d.bin)
	for rows.Next() {
		var id, name, path string
		if err = rows.Scan(&id, &name, &path); err != nil {
			return index, err
		}
		if sidebar.local != nil && !listed[id] {
			continue
		}
		path = filepath.Clean(path)
		if byID[id] == nil {
			group := "Codex 项目"
			if pins[id] > 0 {
				group = "置顶项目"
			}
			index.roots[path] = dirs.lookup(path)
			readOnly := binErr != nil || index.roots[path] == nil || dirs.same(path, "/")
			p := &Project{nativeID: id, ID: "mac-" + id, Name: name, Path: path, Group: group, Mode: defaultProjectMode, Desktop: true, ReadOnly: readOnly}
			index.projects = append(index.projects, p)
			byID[id] = p
		}
		byRoot[path] = byID[id]
	}
	if err = rows.Err(); err != nil {
		return index, err
	}
	slices.SortStableFunc(index.projects, func(a, b *Project) int {
		i, j := pins[strings.TrimPrefix(a.ID, "mac-")], pins[strings.TrimPrefix(b.ID, "mac-")]
		if i == 0 {
			i = 1 << 30
		}
		if j == 0 {
			j = 1 << 30
		}
		return i - j
	})
	// Empty phone threads stay drafts until the first turn reaches the native history.
	rows, err = d.meta.QueryContext(ctx, `SELECT id, cwd, coalesce(project_id,''), substr(coalesce(nullif(name,''),nullif(title,''),preview,''),1,160),
    coalesce(recency_at_ms,updated_at_ms,updated_at*1000,0),coalesce(is_pinned,0),coalesce(originator,'')
    FROM threads WHERE archived=0 AND source='vscode' AND attached_thread_parent_id IS NULL
    AND (originator='Codex Desktop' OR (originator IS NULL AND thread_source='user')
         OR (originator='codex_mobile' AND thread_source='user'))
    ORDER BY 6 DESC,5 DESC,id`)
	if err != nil {
		return index, err
	}
	defer rows.Close()
	// Codex initializes the projection database lazily on the first thread.
	if !rows.Next() {
		return index, rows.Err()
	}
	type stamp struct {
		version string
		turnStamp
	}
	stamps := map[string]stamp{}
	versions, err := d.history.QueryContext(ctx, `SELECT s.thread_id, coalesce(items_revision,'')||':'||next_rollout_ordinal||':'||next_rollout_byte_offset,
 coalesce(t.status,''),
 CASE WHEN t.status='completed' AND NOT `+visibleTurn+` THEN '' ELSE coalesce(t.turn_id,'') END,
 coalesce(t.completed_at,t.started_at,0)
 FROM thread_history_projection_state s LEFT JOIN thread_turns t ON t.thread_id=s.thread_id
 AND t.rollout_ordinal=(SELECT max(rollout_ordinal) FROM thread_turns WHERE thread_id=s.thread_id)`)
	if err != nil {
		return index, err
	}
	defer versions.Close()
	for versions.Next() {
		var thread string
		var st stamp
		if err = versions.Scan(&thread, &st.version, &st.status, &st.id, &st.at); err != nil {
			return index, err
		}
		stamps[thread] = st
	}
	if err = versions.Err(); err != nil {
		return index, err
	}
	loose := &Project{ID: looseProject, Group: "其他会话", Name: "未归入项目", Mode: defaultProjectMode, Desktop: true, ReadOnly: true}
	hasLoose := false
	for more := true; more; more = rows.Next() {
		var cwd, pid, origin string
		c := &Chat{Mode: "inherit", Desktop: true}
		if err = rows.Scan(&c.Thread, &cwd, &pid, &c.Title, &c.Updated, &c.Pinned, &origin); err != nil {
			return index, err
		}
		st := stamps[c.Thread]
		if origin == "codex_mobile" && st.status == "" {
			continue
		}
		c.ID = "mac-" + c.Thread
		c.Title = shortText(strings.Join(strings.Fields(c.Title), " "), 110)
		if c.Title == "" {
			c.Title = "未命名会话"
		}
		p := byID[pid]
		if pid == "" && !slices.Contains(sidebar.loose, c.Thread) {
			if a, ok := sidebar.assigned[c.Thread]; ok && a.ProjectKind == "local" {
				p = byID[translate(a.ProjectID)]
			} else {
				p = byRoot[filepath.Clean(cwd)]
			}
		}
		if p == nil {
			p = loose
			hasLoose = true
		}
		c.Project = p.ID
		c.version = fmt.Sprintf("%s:%s:%s:%d", st.version, st.status, st.id, c.Updated)
		c.native = st.turnStamp
		c.Busy = st.status == "inProgress"
		c.ReadOnly = p.ReadOnly || st.version == "" || !dirs.same(cwd, p.Path)
		index.chats = append(index.chats, c)
	}
	if hasLoose {
		index.projects = append(index.projects, loose)
	}
	return index, rows.Err()
}

// Reconcile by desktop thread ID, retaining mobile IDs, local jobs and overrides.
// A removed thread with mobile jobs stays as a hidden scheduling record.
func (s *Store) merge(index catalog) {
	s.Lock()
	defer s.Unlock()
	s.projectRoots = index.roots
	projects := []*Project{}
	chats := []*Chat{}
	seen := map[string]bool{}
	byPath := map[string]*Project{}
	for _, p := range s.Projects {
		if !p.Desktop {
			// A hidden legacy installation record must not shadow a real project.
			local := *p
			local.nativeID = ""
			local.Hidden = s.desktop != nil && (p.Hidden || p.Path == s.desktop.bootstrapRoot) &&
				p.Group == "移动应用" && p.Name == "codex-mobile" &&
				s.GroupChoices[p.ID] == "" && !slices.ContainsFunc(s.Chats, func(c *Chat) bool { return c.Project == p.ID })
			projects = append(projects, &local)
			if !local.Hidden {
				byPath[p.Path] = &local
			}
		}
	}
	aliases := map[string]string{}
	for _, p := range index.projects {
		if local := byPath[p.Path]; p.Path != "" && local != nil {
			if local.nativeID == "" {
				local.nativeID = p.nativeID
			}
			aliases[p.ID] = local.ID
			continue
		}
		if prev := s.project(p.ID); prev != nil {
			p.Mode = prev.Mode
		}
		projects = append(projects, p)
		seen[p.ID] = true
	}
	// Link both timelines by native thread ID and retain the mobile chat ID.
	previous := map[string]*Chat{}
	present := map[string]bool{}
	for _, c := range index.chats {
		present[c.Thread] = true
	}
	keep := map[string]bool{}
	for _, j := range s.Jobs {
		keep[j.Chat] = true
	}
	for _, c := range s.Chats {
		if c.Thread != "" {
			previous[c.Thread] = c
		}
		if !c.Desktop && (c.Thread == "" || !present[c.Thread]) {
			// A draft or a not-yet-indexed first turn must not resurrect a
			// removed desktop project. Restore it only for the same project ID.
			copy := *c
			if p := s.project(c.Project); p != nil && p.Desktop {
				copy.Hidden = copy.Archived || !seen[c.Project]
			}
			chats = append(chats, &copy)
		}
	}
	for _, c := range index.chats {
		if pid := aliases[c.Project]; pid != "" {
			c.Project = pid
		}
		if prev := previous[c.Thread]; prev != nil {
			c.ID = prev.ID
			c.Mode, c.Compactions, c.Used, c.Window = prev.Mode, prev.Compactions, prev.Used, prev.Window
		}
		chats = append(chats, c)
		seen[c.ID] = true
	}
	for _, c := range s.Chats {
		if c.Desktop && !seen[c.ID] && keep[c.ID] {
			copy := *c
			copy.Hidden = true
			copy.ReadOnly = true
			copy.Busy = false
			chats = append(chats, &copy)
		}
	}
	for _, p := range s.Projects {
		if p.Desktop && !seen[p.ID] && slices.ContainsFunc(chats, func(c *Chat) bool { return c.Project == p.ID }) {
			copy := *p
			copy.ReadOnly = true
			copy.Hidden = true
			projects = append(projects, &copy)
		}
	}
	if s.syncIssue == "" && reflect.DeepEqual(projects, s.Projects) && reflect.DeepEqual(chats, s.Chats) {
		return
	}
	s.Projects = projects
	s.Chats = chats
	s.syncIssue = ""
	s.signal()
	if s.started {
		s.schedule()
	}
}

func (s *Store) refreshDesktop() {
	d := s.desktop
	// List subscriptions and the watcher may race. Never merge an older
	// catalog after a newer one, and share a scan started after our request.
	requested := time.Now()
	d.refreshMu.Lock()
	defer d.refreshMu.Unlock()
	if d.lastRefresh.After(requested) {
		return
	}
	d.lastRefresh = time.Now()
	ctx, cancel := context.WithTimeout(s.ctx, 6*time.Second)
	defer cancel()
	index, err := d.catalog(ctx)
	if err != nil {
		if s.ctx.Err() != nil {
			return
		}
		s.Lock()
		if s.syncIssue == "" {
			log.Printf("Codex desktop index: %v", err)
			s.syncIssue = "桌面索引暂不可用，稍后自动重试"
			s.signal()
		}
		s.Unlock()
		return
	}
	s.merge(index)
}
func (s *Store) warmDesktop() {
	// Warm only a small set of recent finished conversations, never every history.
	s.Lock()
	var warm []Chat
	for _, c := range s.Chats {
		if c.Desktop && !c.Hidden && !c.Busy && c.version != "" {
			warm = append(warm, *c)
		}
		if len(warm) == 4 {
			break
		}
	}
	s.Unlock()
	s.desktop.cache.prune()
	for _, c := range warm {
		ctx, cancel := context.WithTimeout(s.ctx, 750*time.Millisecond)
		_, _ = s.desktop.page(ctx, c, 0)
		cancel()
	}
}

func (s *Store) watchCatalog() {
	defer s.workers.Done()
	var refresh <-chan struct{}
	if s.desktop != nil {
		defer s.desktop.close()
		refresh = s.desktop.refresh
		s.warmDesktop()
	}
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-s.ctx.Done():
			return
		case <-ticker.C:
			if s.desktop != nil {
				s.refreshDesktop()
			}
			s.autoArchiveOne()
			s.tickSchedules(time.Now())
		case <-refresh:
			s.refreshDesktop()
		}
	}
}
