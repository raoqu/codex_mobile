package main

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
)

// A completed turn must be readable on the phone before the catalog can
// advertise it as unread. Keep the same visibility rule as the history page.
const visibleTurn = `(t.first_user_item_id IS NOT NULL OR t.final_agent_item_id IS NOT NULL OR
 EXISTS(SELECT 1 FROM thread_items i WHERE i.thread_id=t.thread_id AND i.turn_id=t.turn_id AND i.item_type IN ('userMessage','agentMessage','imageGeneration','contextCompaction')))`

const pageSize = 20
const maxMemory = 16 << 20
const maxDisk = 96 << 20

// Cached pages are immutable and detached from the scheduler. A page key
// includes the source projection revision, so an edited turn cannot reuse stale text.
type historyPage struct {
	Version string
	Jobs    []*Job
	Older   bool
	size    int
	access  uint64
}
type pageCache struct {
	sync.Mutex
	dir   string
	pages map[string]*historyPage
	used  int
	tick  uint64
}

func newPageCache(dir string) (*pageCache, error) {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	return &pageCache{dir: dir, pages: map[string]*historyPage{}}, nil
}
func (c *pageCache) remember(key string, p *historyPage, n int) {
	for _, job := range p.Jobs {
		job.signature = jobVersion(job)
	}
	if n > maxMemory {
		return
	}
	if old := c.pages[key]; old != nil {
		c.used -= old.size
	}
	c.tick++
	p.size = n
	p.access = c.tick
	c.pages[key] = p
	c.used += n
	for c.used > maxMemory || len(c.pages) > 64 {
		var oldest string
		for k, page := range c.pages {
			if oldest == "" || page.access < c.pages[oldest].access {
				oldest = k
			}
		}
		c.used -= c.pages[oldest].size
		delete(c.pages, oldest)
	}
}
func (c *pageCache) prune() {
	type entry struct {
		name    string
		size    int64
		updated time.Time
	}
	files, _ := os.ReadDir(c.dir)
	var entries []entry
	var total int64
	for _, f := range files {
		if !strings.HasSuffix(f.Name(), ".page") {
			continue
		}
		info, e := f.Info()
		if e != nil {
			continue
		}
		entries = append(entries, entry{f.Name(), info.Size(), info.ModTime()})
		total += info.Size()
	}
	slices.SortFunc(entries, func(a, b entry) int { return a.updated.Compare(b.updated) })
	for _, f := range entries {
		if total <= maxDisk && time.Since(f.updated) < 7*24*time.Hour {
			break
		}
		if os.Remove(filepath.Join(c.dir, f.name)) == nil {
			total -= f.size
		}
	}
}
func (d *desktop) page(ctx context.Context, chat Chat, offset int) (*historyPage, error) {
	cache := d.cache
	key := fmt.Sprintf("%x-%d.page", sha256.Sum256([]byte(d.home+"\x00"+chat.Thread)), offset)
	path := filepath.Join(cache.dir, key)
	version := "5:" + chat.ID + ":" + chat.version
	cache.Lock()
	p := cache.pages[key]
	if p != nil && p.Version == version {
		cache.tick++
		p.access = cache.tick
		cache.Unlock()
		return p, nil
	}
	cache.Unlock()
	if data, err := os.ReadFile(path); err == nil && !chat.Busy {
		var cached historyPage
		if json.Unmarshal(data, &cached) == nil && cached.Version == version {
			cache.Lock()
			cache.remember(key, &cached, len(data))
			cache.Unlock()
			return &cached, nil
		}
	}
	page, err := d.readPage(ctx, chat, offset)
	if err != nil {
		return nil, err
	}
	page.Version = version
	data, err := json.Marshal(page)
	if err != nil {
		return nil, err
	}
	cache.Lock()
	cache.remember(key, page, len(data))
	cache.Unlock()
	// Persist completed snapshots only. Busy threads change frequently.
	if !chat.Busy && len(data) <= 4<<20 {
		if err = atomicWrite(path, data); err != nil {
			log.Print("desktop cache: ", err)
		} else {
			cache.prune()
		}
	}
	return page, nil
}
func (d *desktop) readPage(ctx context.Context, chat Chat, offset int) (*historyPage, error) {
	tx, err := d.history.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	rows, err := tx.QueryContext(ctx, `SELECT turn_id,status,coalesce(started_at,0)
 FROM thread_turns t WHERE thread_id=? AND
 `+visibleTurn+`
 ORDER BY rollout_ordinal DESC LIMIT ? OFFSET ?`, chat.Thread, pageSize+1, offset)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	p := &historyPage{}
	for rows.Next() {
		if len(p.Jobs) == pageSize {
			p.Older = true
			break
		}
		j := &Job{Chat: chat.ID}
		if err = rows.Scan(&j.Turn, &j.Status, &j.Created); err != nil {
			return nil, err
		}
		j.ID = "desktop-" + j.Turn
		if j.Status == "inProgress" {
			j.Status = "desktop"
		}
		p.Jobs = append(p.Jobs, j)
	}
	if err = rows.Err(); err != nil {
		return nil, err
	}
	rows.Close()
	slices.Reverse(p.Jobs)
	for _, j := range p.Jobs {
		if err = fillTurn(ctx, tx, chat.Thread, j, nil); err != nil {
			return nil, err
		}
	}
	return p, nil
}

// Project the command text and status, never raw tool results, reasoning,
// image bytes, environment variables or system instructions.
func fillTurn(ctx context.Context, tx *sql.Tx, thread string, j *Job, lookup *nativeLookup) error {
	rows, err := tx.QueryContext(ctx, `SELECT item_id,item_type,
 CASE WHEN item_type IN ('userMessage','agentMessage','imageGeneration','plan','commandExecution') THEN item_json ELSE NULL END
 FROM thread_items WHERE thread_id=? AND turn_id=? AND item_type IN
 ('userMessage','agentMessage','imageGeneration','plan','contextCompaction','commandExecution','fileChange','webSearch','mcpToolCall','dynamicToolCall')
 ORDER BY rollout_ordinal`, thread, j.Turn)
	if err != nil {
		return err
	}
	defer rows.Close()
	var last string
	for rows.Next() {
		var it Item
		var raw []byte
		if err = rows.Scan(&it.ID, &it.Kind, &raw); err != nil {
			return err
		}
		var msg struct {
			Questions                      []asyncQuestion
			Text, Phase, SavedPath, Result string
			Command, Status                string
			ExitCode, DurationMs           *int64
			Content                        []struct{ Type, Text, Path, URL string }
		}
		if len(raw) > 0 {
			if err = json.Unmarshal(raw, &msg); err != nil {
				return err
			}
		}
		switch it.Kind {
		case "userMessage":
			var parts []string
			for _, v := range msg.Content {
				if v.Type == "text" {
					parts = append(parts, v.Text)
				} else if v.Type == "image" || v.Type == "localImage" {
					if file, ok := lookup.image(v.Path, v.URL); ok {
						it.Attachments = append(it.Attachments, file)
					} else {
						parts = append(parts, "[图片]")
					}
				}
			}
			text := shortText(strings.Join(parts, "\n"), 32000)
			if text == "" && len(it.Attachments) == 0 {
				continue
			}
			if j.Prompt == "" && len(j.Attachments) == 0 {
				j.Prompt, j.Attachments = text, it.Attachments
				continue
			}
			it.Kind = "steer"
			it.Text = text
		case "imageGeneration":
			var src string
			if msg.SavedPath == "" && msg.Result != "" {
				src = "data:image/png;base64," + msg.Result
			}
			file, ok := lookup.image(msg.SavedPath, src)
			if !ok {
				continue
			}
			it.Attachments = []Attachment{file}
			it.Kind = "image"
		case "agentMessage":
			it.Kind = "message"
			it.Questions = messageQuestions(msg.Questions)
			if msg.Text == "" {
				msg.Text = questionText(it.Questions)
			}
			it.Text = shortText(msg.Text, 64000)
			if it.Text == "" {
				continue
			}
			last = it.Text
			if msg.Phase == "final_answer" {
				j.Summary = it.Text
			}
		case "commandExecution":
			it.Kind = "command"
			it.Text = shortText(msg.Command, 32000)
			it.Status = msg.Status
			if it.Status == "inProgress" {
				it.Status = "running"
			}
			var details []string
			if msg.ExitCode != nil {
				details = append(details, fmt.Sprintf("退出码 %d", *msg.ExitCode))
			}
			if msg.DurationMs != nil {
				details = append(details, fmt.Sprintf("耗时 %d ms", *msg.DurationMs))
			}
			it.Detail = strings.Join(details, " · ")
		case "contextCompaction":
			it.Kind = "compact"
			it.Text = "已压缩上下文"
		case "plan":
			it.Text = shortText(msg.Text, 8000)
		default:
			it.Text = map[string]string{"fileChange": "修改文件", "webSearch": "网页搜索", "mcpToolCall": "调用工具", "dynamicToolCall": "调用工具"}[it.Kind]
			it.Kind = "activity"
			if n := len(j.Items); n > 0 && j.Items[n-1].Kind == "activity" && j.Items[n-1].Text == it.Text {
				continue
			}
		}
		j.Items = append(j.Items, it)
	}
	if j.Summary == "" {
		j.Summary = last
	}
	if j.Prompt == "" && len(j.Attachments) == 0 {
		j.Prompt = "桌面端进度"
	}
	return rows.Err()
}
func (d *desktop) recent(ctx context.Context, c Chat, limit int) ([]*Job, bool, error) {
	var jobs []*Job
	for offset := 0; ; offset += pageSize {
		p, err := d.page(ctx, c, offset)
		if err != nil {
			return nil, false, err
		}
		jobs = append(slices.Clone(p.Jobs), jobs...)
		if !p.Older || len(jobs) >= limit {
			return jobs, p.Older, nil
		}
	}
}
