package main

import (
	"bufio"
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func sqlExec(t *testing.T, db *sql.DB, q string, args ...any) {
	t.Helper()
	if _, err := db.Exec(q, args...); err != nil {
		t.Fatal(err)
	}
}
func testDB(t *testing.T, dir, name string) *sql.DB {
	db, e := sql.Open("sqlite", filepath.Join(dir, name))
	if e != nil {
		t.Fatal(e)
	}
	sqlExec(t, db, "PRAGMA journal_mode=WAL")
	t.Cleanup(func() { db.Close() })
	return db
}
func testDesktopDBs(t *testing.T, home string) (*sql.DB, *sql.DB, *sql.DB) {
	t.Helper()
	meta := testDB(t, home, "state_5.sqlite")
	settings := testDB(t, home, ".codex-global-state.sqlite")
	history := testDB(t, home, "thread_history_1.sqlite")
	sqlExec(t, meta, `CREATE TABLE projects (id TEXT,name TEXT,position INT);
 CREATE TABLE project_roots(project_id TEXT,path TEXT,position INT);
 CREATE TABLE threads(id TEXT,cwd TEXT,project_id TEXT,name TEXT,title TEXT,preview TEXT,recency_at_ms INT,updated_at_ms INT,updated_at INT,is_pinned INT,source TEXT,originator TEXT,thread_source TEXT,archived INT,attached_thread_parent_id TEXT);
 INSERT INTO projects VALUES ('p','Codex project',0);`)
	sqlExec(t, settings, "CREATE TABLE settings(scope TEXT,key TEXT,value TEXT)")
	sqlExec(t, history, `CREATE TABLE thread_history_projection_state(thread_id TEXT,items_revision TEXT,next_rollout_ordinal INT,next_rollout_byte_offset INT);
 CREATE TABLE thread_turns(thread_id TEXT,turn_id TEXT,rollout_ordinal INT,started_at INT,status TEXT, first_user_item_id TEXT, final_agent_item_id TEXT,completed_at INT);
 CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_id TEXT,rollout_ordinal INT,item_type TEXT,item_json TEXT);`)
	return meta, settings, history
}

func TestDesktopSync(t *testing.T) {
	dir, home := t.TempDir(), t.TempDir()
	meta, settings, history := testDesktopDBs(t, home)
	sqlExec(t, meta, "INSERT INTO project_roots VALUES ('p',?,0)", dir)
	for _, id := range []string{"a", "other", "archived", "agent"} {
		sqlExec(t, meta, `INSERT INTO threads VALUES(?,?,NULL,NULL,?,'',1000,0,0,0,'vscode','Codex Desktop','user',?,?)`, id, dir, id, id == "archived", map[string]any{"agent": "parent"}[id])
	}
	sqlExec(t, settings, `INSERT INTO settings VALUES('global','projectless-thread-ids','["other"]'),('global','pinned-project-ids','["old"]'),('global','thread-project-assignments','{"a":{"projectKind":"local","projectId":"old"}}');`)
	alias, _ := json.Marshal(map[string]any{"local:" + home: map[string]string{"old": "p"}})
	sqlExec(t, settings, "INSERT INTO settings VALUES('global','app-server-project-id-by-legacy-project-id-by-host',?)", string(alias))
	sqlExec(t, history, `INSERT INTO thread_history_projection_state VALUES('a','r1',200,50),('other','r1',1,10);
 INSERT INTO thread_turns VALUES('other','invisible',1,1,'completed',NULL,NULL,2);
 WITH RECURSIVE seq(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM seq WHERE n<23)
 INSERT INTO thread_turns SELECT 'a','t'||n,n,n,'completed','u','a',n+1 FROM seq;
 INSERT INTO thread_items VALUES('a','t23','a',1,'userMessage','{"content":[{"type":"text","text":"question"}]}'),
 ('a','t23','b',2,'reasoning','{"text":"private"}'),
 ('a','t23','c',3,'commandExecution','{"command":"printf one","status":"completed","exitCode":0,"durationMs":18,"aggregatedOutput":"private"}'),
 ('a','t23','c2',4,'commandExecution','{"command":"printf two","status":"failed","exitCode":1}'),
 ('a','t23','d',5,'agentMessage','{"phase":"final_answer","text":"answer","questions":[{"title":"Choose","options":["A","B"]}]}');`)
	d, e := openDesktop(home, dir, os.Args[0])
	if e != nil {
		t.Fatal(e)
	}
	defer d.close()
	ctx := context.Background()
	s, _ := load(ctx, filepath.Join(dir, "state"), nil)
	s.desktop = d
	s.refreshDesktop()
	if len(s.Chats) != 2 || len(s.Projects) != 2 || s.Projects[0].Group != "置顶项目" || s.chat("mac-other").Project != looseProject || s.chat("mac-a").ReadOnly {
		t.Fatalf("index %v %v %s", s.Chats, s.Projects, s.syncIssue)
	}
	if _, e = d.meta.Exec("DELETE FROM projects"); e == nil {
		t.Fatal("source writable")
	}
	fetch := func(id string, n int, stream *streamState) Snapshot {
		raw, _ := s.view(ctx, id, n, stream)
		if strings.Contains(string(raw), "private") || strings.Contains(string(raw), dir) {
			t.Fatal("sensitive data exposed")
		}
		var v Snapshot
		if err := json.Unmarshal(raw, &v); err != nil {
			t.Fatal(err)
		}
		return v
	}
	client := &streamState{known: map[string]string{}, delta: true}
	index := fetch("", 20, client)
	if len(index.Jobs) > 0 || len(d.cache.pages) > 0 {
		t.Fatal("index eagerly loaded all history")
	}
	if done := index.Chats[0].Completion; done == nil || *done != (Completion{ID: "t23", At: 24, Desktop: true}) || index.Chats[1].Completion != nil {
		t.Fatalf("wrong desktop completion in index: %+v", done)
	}
	page := fetch("mac-a", 20, client)
	if !page.Older || !page.Reuse || len(page.Jobs) != 20 || page.Jobs[19].Summary != "answer" || page.Jobs[19].Prompt != "question" {
		t.Fatalf("initial page %d %s", len(page.Jobs), page.SyncIssue)
	}
	items := page.Jobs[19].Items
	if len(items) != 3 || items[0].Kind != "command" || items[0].Text != "printf one" ||
		items[0].Status != "completed" || items[0].Detail != "退出码 0 · 耗时 18 ms" ||
		items[1].Kind != "command" || items[1].Text != "printf two" || items[1].Status != "failed" {
		t.Fatalf("wrong command history: %+v", items)
	}
	if qs := items[2].Questions; len(qs) != 1 || qs[0].Question != "Choose" || qs[0].Options[1].Label != "B" {
		t.Fatal("lost desktop question")
	}
	if n := len(fetch("mac-a", 20, client).Jobs); n != 0 {
		t.Fatal("resent completed jobs")
	}
	d.cache, e = newPageCache(d.cache.dir)
	if e != nil {
		t.Fatal(e)
	}
	sqlExec(t, history, `UPDATE thread_items SET item_json='{"text":"edited"}' WHERE item_id='d'`)
	page = fetch("mac-a", 40, client)
	if page.Older || len(page.Jobs) != 3 || len(page.Order) != 23 {
		t.Fatal("paging")
	}
	if d.cache.pages == nil || len(d.cache.pages) != 2 {
		t.Fatal("cache")
	}
	cached, e := d.page(ctx, *s.chat("mac-a"), 0)
	if e != nil || cached.Jobs[19].Summary != "answer" {
		t.Fatal("cold restart disk cache")
	}
	sqlExec(t, history, `UPDATE thread_history_projection_state SET items_revision='r2'; UPDATE thread_turns SET status='inProgress' WHERE turn_id='t23'`)
	sqlExec(t, meta, `UPDATE threads SET name='Renamed' WHERE id='a'`)
	s.refreshDesktop()
	page = fetch("mac-a", 20, client)
	if page.Reuse || page.Chats[0].Completion != nil {
		t.Fatal("running desktop chat still marked completed")
	}
	if len(page.Jobs) != 1 || page.Jobs[0].Summary != "edited" || s.chat("mac-a").Title != "Renamed" || !s.chat("mac-a").Busy {
		t.Fatal("refresh failed")
	}
	if _, e = s.act(ctx, Action{Op: "enqueue", Chat: "mac-a", Text: "x"}); e != nil || len(s.active) != 0 || len(s.Jobs) != 1 || !s.Jobs[0].waiting() {
		t.Fatal("desktop turn should allow queuing only", e)
	}
	if _, e = s.act(ctx, Action{Op: "compact", Chat: "mac-a"}); e == nil {
		t.Fatal("busy desktop thread accepted compaction")
	}
	if _, e = s.act(ctx, Action{Op: "enqueue", Chat: "mac-other", Text: "x"}); e == nil {
		t.Fatal("projectless thread accepted")
	}
	s.Jobs = []*Job{{ID: "native", Turn: "t23", Created: 23, Chat: "mac-a", Status: "completed"}}
	page = fetch("mac-a", 20, client)
	if len(page.Order) != 20 || page.Order[19] != "native" {
		t.Fatal("duplicate mobile turn")
	}
	sqlExec(t, meta, "UPDATE threads SET archived=1 WHERE id='a'")
	s.refreshDesktop()
	page = fetch("mac-a", 20, client)
	if len(page.Chats) != 1 || len(page.Order) > 0 {
		t.Fatal("archive still visible")
	}
	// Simulate a sidebar deletion while the native project, pin, ID mapping
	// and an unsent mobile draft all still exist.
	draft, err := s.act(ctx, Action{Op: "new", Project: "mac-p", Text: "draft"})
	if err != nil || len(s.Jobs) != 1 || s.chat(draft).Thread != "" {
		t.Fatal("legacy draft should not start work", err)
	}
	sqlExec(t, settings, "INSERT INTO settings VALUES('global','local-projects','{}')")
	srv := httptest.NewServer(s.api("test"))
	defer srv.Close()
	req, _ := http.NewRequest("GET", srv.URL+"/v1/stream?delta=1", nil)
	req.Header.Set("Authorization", "Bearer test")
	res, err := srv.Client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	line, err := bufio.NewReader(res.Body).ReadString('\n')
	res.Body.Close()
	var first Snapshot
	if err != nil || json.Unmarshal([]byte(strings.TrimPrefix(line, "data: ")), &first) != nil ||
		first.SyncIssue != "" || len(first.Projects) != 1 || first.Projects[0].ID != looseProject || len(first.Chats) != 1 {
		t.Fatalf("reconnect sent stale sidebar: %s", line)
	}
	if !s.project("mac-p").Hidden || !s.chat(draft).Hidden || !s.chat("mac-a").Hidden {
		t.Fatal("draft or archived thread brought a removed project back")
	}
	if _, err = s.act(ctx, Action{Op: "enqueue", Chat: draft, Text: "x"}); err == nil {
		t.Fatal("removed project accepted work")
	}
	page = fetch("", 20, client)
	if page.Reuse || len(page.Projects) != 1 {
		t.Fatal("existing subscriber did not get removal")
	}
	sqlExec(t, settings, `UPDATE settings SET value='{"old":{}}' WHERE key='local-projects'`)
	s.refreshDesktop()
	if s.chat(draft).Hidden || s.project("mac-p").ReadOnly || s.project("mac-p").Hidden {
		t.Fatal("restoring the sidebar mapping lost the draft")
	}
	sqlExec(t, meta, "DELETE FROM projects")
	s.refreshDesktop()
	if !s.project("mac-p").Hidden || !s.chat(draft).Hidden {
		t.Fatal("stale sidebar mapping resurrected a deleted project")
	}
}

func TestMobileSymlinkRoot(t *testing.T) {
	home, dir, target := t.TempDir(), t.TempDir(), t.TempDir()
	link := filepath.Join(dir, "project")
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}
	meta, _, history := testDesktopDBs(t, home)
	sqlExec(t, meta, "INSERT INTO project_roots VALUES ('p',?,0)", link)
	sqlExec(t, meta, `INSERT INTO threads VALUES('t',?,'p','Phone','','',1000,0,0,0,'vscode','codex_mobile','user',0,NULL)`, target)
	sqlExec(t, history, `INSERT INTO thread_history_projection_state VALUES('t','r1',1,10);
 INSERT INTO thread_turns VALUES('t','turn',1,1,'inProgress','u',NULL,NULL);`)
	d, err := openDesktop(home, dir, os.Args[0])
	if err != nil {
		t.Fatal(err)
	}
	defer d.close()
	ctx := context.Background()
	s, err := load(ctx, filepath.Join(dir, "state"), nil)
	if err != nil {
		t.Fatal(err)
	}
	s.desktop = d
	s.Chats = []*Chat{{ID: "phone", Thread: "t", Project: "mac-p", Desktop: true, ReadOnly: true}}
	check := func(chatReadOnly, projectReadOnly bool) {
		t.Helper()
		s.refreshDesktop()
		c, p := s.chat("phone"), s.project("mac-p")
		if s.syncIssue != "" || len(s.Chats) != 1 || c == nil || !c.Busy || c.ReadOnly != chatReadOnly ||
			p == nil || c.Project != p.ID || p.Path != link || p.ReadOnly != projectReadOnly {
			t.Fatalf("want chat/project readOnly=%v/%v, got chat=%+v project=%+v issue=%s", chatReadOnly, projectReadOnly, c, p, s.syncIssue)
		}
	}
	check(false, false)
	if _, err := s.act(ctx, Action{Op: "enqueue", Chat: "phone", Text: "follow up"}); err != nil || len(s.Jobs) != 1 || !s.Jobs[0].waiting() {
		t.Fatal("could not queue on the original mobile chat", err)
	}
	subdir := filepath.Join(target, "child")
	if err := os.Mkdir(subdir, 0700); err != nil {
		t.Fatal(err)
	}
	sqlExec(t, meta, "UPDATE threads SET cwd=?", subdir)
	check(true, false)
	sqlExec(t, meta, "UPDATE threads SET cwd=?", target)
	check(false, false)
	if err := os.Remove(link); err != nil {
		t.Fatal(err)
	}
	check(true, true)
	if err := os.Symlink(t.TempDir(), link); err != nil {
		t.Fatal(err)
	}
	check(true, false)
	if _, err := s.act(ctx, Action{Op: "enqueue", Chat: "phone", Text: "wrong root"}); err == nil {
		t.Fatal("accepted work after the project link changed targets")
	}
	if err := os.Remove(link); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("/", link); err != nil {
		t.Fatal(err)
	}
	check(true, true)
}

func TestBootstrapAndDesktopProject(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	for _, tc := range []struct {
		name                                  string
		manual, hasChat, customized, disabled bool
	}{
		{name: "unused"}, {name: "different path", manual: true}, {name: "with history", hasChat: true},
		{name: "custom group", customized: true}, {name: "standalone", disabled: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s, _ := load(ctx, filepath.Join(t.TempDir(), "state"), nil)
			if !tc.disabled {
				s.desktop = &desktop{bootstrapRoot: dir}
			}
			local := &Project{ID: "old", Path: dir, Group: "移动应用", Name: "codex-mobile", Mode: "serial"}
			if tc.manual {
				local.Path = t.TempDir()
			}
			s.Projects = []*Project{local}
			if tc.hasChat {
				s.Chats = []*Chat{{ID: "draft", Project: local.ID, Mode: "inherit"}}
			}
			if tc.customized {
				s.GroupChoices = map[string]string{"old": "custom"}
				s.CustomGroups = []string{"custom"}
			}
			native := &Project{ID: "mac-p", nativeID: "p", Desktop: true, Path: dir, Group: "Codex 项目", Name: "codex-mobile", Mode: "serial"}
			var index catalog
			if !tc.disabled {
				index.projects = []*Project{native}
			}
			s.merge(index)
			hide := !tc.manual && !tc.hasChat && !tc.customized && !tc.disabled
			if s.project("old") == nil || s.project("old").Hidden != hide {
				t.Fatal("wrong legacy visibility")
			}
			if hide {
				s.desktop.bootstrapRoot = t.TempDir()
				s.merge(index)
				b, _ := s.view(ctx, "", 20, &streamState{known: map[string]string{}})
				var v Snapshot
				if err := json.Unmarshal(b, &v); err != nil || len(v.Projects) != 1 || v.Projects[0].ID != "mac-p" || len(v.Groups) != 1 || v.Groups[0] != "Codex 项目" {
					t.Fatalf("legacy entry or shadowed native project: %s", b)
				}
				if _, err := s.act(ctx, Action{Op: "new", Project: "old", Text: "hidden"}); err == nil {
					t.Fatal("hidden project accepted a new chat")
				}
			}
			if tc.hasChat && (s.chat("draft") == nil || s.project("old").nativeID != "p") {
				t.Fatal("registered project lost its draft or desktop mapping")
			}
		})
	}
}

func TestPromoteActiveMobileChat(t *testing.T) {
	ctx := context.Background()
	s, _ := load(ctx, filepath.Join(t.TempDir(), "state"), nil)
	s.desktop = &desktop{}
	s.Projects = []*Project{{ID: "mac-p", Desktop: true, Mode: "serial"}}
	s.Chats = []*Chat{{ID: "phone", Thread: "t", Project: "mac-p", Mode: "parallel", Title: "draft", Compactions: 1}}
	j := &Job{ID: "task", Chat: "phone", Status: "running", Turn: "u"}
	s.Jobs = []*Job{j}
	s.active["phone"] = &run{job: j}
	s.merge(catalog{projects: []*Project{{ID: "mac-p", Desktop: true}}, chats: []*Chat{{ID: "mac-t", Thread: "t", Project: "mac-p", Title: "renamed", Desktop: true, Busy: true}}})
	c := s.chat("phone")
	if c == nil || len(s.Chats) != 1 || !c.Desktop || !c.Busy || c.Mode != "parallel" || c.Compactions != 1 || c.Title != "renamed" {
		t.Fatalf("promotion failed: %+v", c)
	}
	if _, err := s.act(ctx, Action{Op: "enqueue", Chat: "phone", Text: "follow up"}); err != nil || len(s.Jobs) != 2 || s.Jobs[1].Status != "queued" {
		t.Fatal("queue not retained", err)
	}
	delete(s.active, "phone")
	j.Status = "completed"
	if _, err := s.act(ctx, Action{Op: "enqueue", Chat: "phone", Text: "after desktop"}); err != nil || len(s.active) != 0 || !s.Jobs[2].waiting() {
		t.Fatal("desktop execution was not protected", err)
	}
	var order []string
	s.execute = func(_ context.Context, _ *Store, r *run) error {
		order = append(order, r.job.Prompt)
		return nil
	}
	s.started = true
	s.merge(catalog{projects: []*Project{{ID: "mac-p", Desktop: true}}, chats: []*Chat{{ID: "mac-t", Thread: "t", Project: "mac-p", Desktop: true}}})
	s.workers.Wait()
	if strings.Join(order, ",") != "follow up,after desktop" {
		t.Fatal("queue did not resume after desktop became idle", order)
	}
}

func TestCompletionIndex(t *testing.T) {
	s, _ := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	chat := &Chat{ID: "c"}
	s.Chats = []*Chat{chat}
	job := &Job{ID: "mobile", Chat: chat.ID, Created: 3, Status: "completed"}
	s.Jobs = []*Job{job}
	stream := &streamState{delta: true}
	check := func(id string, at int64) {
		t.Helper()
		var v Snapshot
		raw := s.snapshot("", 20, stream, nil, false, nil)
		if err := json.Unmarshal(raw, &v); err != nil || v.Reuse || len(v.Chats) != 1 || len(v.Jobs) != 0 {
			t.Fatalf("missing catalog change: %s", raw)
		}
		done := v.Chats[0].Completion
		if (id == "" && done != nil) || (id != "" && (done == nil || done.ID != id || done.At != at)) {
			t.Fatalf("expected %q at %d, got %+v", id, at, done)
		}
	}
	check("mobile", 3)
	job.Turn, job.Finished = "phone-turn", 10
	chat.native = turnStamp{id: "previous", status: "completed", at: 8}
	check("phone-turn", 10)
	chat.native = turnStamp{id: "desktop-turn", status: "completed", at: 10}
	check("desktop-turn", 10)
	chat.native.id = "another-desktop-turn"
	check("another-desktop-turn", 10)
	chat.native.status = "failed"
	check("", 0)
}
