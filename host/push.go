package main

import (
	"cmp"
	"context"
	"encoding/hex"
	"encoding/json"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"time"
)

type pushDevice struct {
	Token   string
	Merge   bool
	Until   int64
	Pending map[string]int
	Outbox  []pushBatch
}

type pushState struct {
	Pin     string
	Since   int64
	Seen    map[string]bool
	Devices map[string]*pushDevice
}

type pushService struct {
	mu sync.Mutex
	pushState
	file     string
	provider *apnsProvider
	dirty    bool
}

func openPush(dir, pin string) *pushService {
	p := &pushService{file: filepath.Join(dir, "push.json"), provider: newAPNs(dir)}
	if data, err := os.ReadFile(p.file); err == nil {
		if json.Unmarshal(data, &p.pushState) == nil && p.Pin == pin && p.valid() {
			return p
		}
		log.Print("忽略无效或不属于本主机的推送订阅")
	}
	p.pushState = pushState{Pin: pin, Seen: map[string]bool{}, Devices: map[string]*pushDevice{}}
	return p
}

func (p *pushService) valid() bool {
	if p.Devices == nil || p.Seen == nil {
		return false
	}
	for id, d := range p.Devices {
		if d == nil || d.Pending == nil || !validPushID(id, 32, 32) || !validPushID(d.Token, 16, 256) {
			return false
		}
		for _, batch := range d.Outbox {
			if len(batch.Chats) == 0 || batch.Count < 1 || !validPushID(batch.ID, 16, 16) {
				return false
			}
		}
	}
	return true
}

func (p *pushService) save() bool {
	if !p.dirty {
		return true
	}
	if len(p.Devices) == 0 {
		p.Seen = map[string]bool{}
		p.Since = 0
	}
	data, err := json.Marshal(p.pushState)
	if err != nil || atomicWrite(p.file, data) != nil {
		log.Print("无法保存推送订阅")
		return false
	}
	p.dirty = false
	return true
}

type pushCatalog struct {
	titles  map[string]string
	busy    map[string]bool
	results map[string]map[string]int64
}

// Take only identifiers and display titles. Do not fetch histories or call
// Apple under the scheduler lock. A native projection of a mobile turn shares
// its turn identifier, even if the desktop index catches up much later.
func (s *Store) pushCatalog() *pushCatalog {
	s.Lock()
	defer s.Unlock()
	if s.syncIssue != "" {
		return nil
	}
	c := &pushCatalog{map[string]string{}, map[string]bool{}, map[string]map[string]int64{}}
	for _, chat := range s.Chats {
		if chat.Hidden || chat.Analysis {
			continue
		}
		c.titles[chat.ID] = chat.Title
		if chat.Busy {
			c.busy[chat.ID] = true
		}
		if n := chat.native; n.id != "" && n.status == "completed" {
			c.results[chat.ID] = map[string]int64{n.id: n.at}
		}
	}
	for _, j := range s.Jobs {
		if _, visible := c.titles[j.Chat]; !visible || j.Status == "steered" {
			continue
		}
		if j.waiting() || j.Status == "running" {
			c.busy[j.Chat] = true
		}
		if j.Status == "completed" {
			if c.results[j.Chat] == nil {
				c.results[j.Chat] = map[string]int64{}
			}
			c.results[j.Chat][cmp.Or(j.Turn, j.ID)] = cmp.Or(j.Finished, j.Created)
		} else if j.Turn != "" {
			delete(c.results[j.Chat], j.Turn)
		}
	}
	return c
}

// Reconcile before adding a new subscriber, so installing or re-pairing
// never replays the existing catalog. Keep pending counts across restarts.
func (p *pushService) collect(c *pushCatalog, now int64) {
	for id, d := range p.Devices {
		if d.Until <= now {
			delete(p.Devices, id)
			p.dirty = true
		}
	}
	if len(p.Devices) == 0 {
		p.Since = now
		p.Seen = map[string]bool{}
		p.dirty = true
	}
	for chat, turns := range c.results {
		for turn, at := range turns {
			if at < p.Since {
				continue
			}
			key := chat + "\n" + turn
			if p.Seen[key] {
				continue
			}
			p.Seen[key] = true
			p.dirty = true
			for _, d := range p.Devices {
				d.Pending[chat]++
			}
		}
	}
	for _, d := range p.Devices {
		var chats []string
		count := 0
		for id, n := range d.Pending {
			if _, exists := c.titles[id]; !exists {
				delete(d.Pending, id)
				p.dirty = true
				continue
			}
			if c.busy[id] || (d.Merge && len(c.busy) > 0) {
				continue
			}
			chats = append(chats, id)
			count += n
			delete(d.Pending, id)
			p.dirty = true
		}
		if count == 0 {
			continue
		}
		slices.Sort(chats)
		enqueue := func(ids []string, total int) {
			d.Outbox = append(d.Outbox, pushBatch{ID: uid(), Chats: ids, Count: total, Expires: now + 86400})
		}
		if d.Merge {
			enqueue(chats, count)
		} else {
			for _, id := range chats {
				enqueue([]string{id}, 1)
			}
		}
	}
}

type pushRequest struct {
	Device, Token string
	Merge, Test   bool
}

func (s *Store) registerPush(w http.ResponseWriter, r *http.Request) {
	var a pushRequest
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 2048))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&a) != nil || !validPushID(a.Device, 32, 32) || (a.Token != "" && !validPushID(a.Token, 16, 256)) || (a.Test && a.Token == "") {
		http.Error(w, "推送参数无效", 400)
		return
	}
	p := s.push
	now := time.Now()
	p.mu.Lock()
	status := "local"
	if a.Token != "" {
		if _, err := p.provider.bearer(now); os.IsNotExist(err) {
			status = "missing"
		} else if err != nil {
			status = "key"
		} else {
			status = "active"
		}
	}
	if status != "active" {
		if p.Devices[a.Device] != nil {
			delete(p.Devices, a.Device)
			p.dirty = true
		}
	} else {
		c := s.pushCatalog()
		if c == nil {
			p.mu.Unlock()
			http.Error(w, "目录同步中", 503)
			return
		}
		p.collect(c, now.Unix())
		d := p.Devices[a.Device]
		// A reinstall can keep the same APNs token but lose the installation ID.
		for id, other := range p.Devices {
			if id != a.Device && other.Token == a.Token {
				if d == nil {
					d = other
				}
				delete(p.Devices, id)
			}
		}
		if d == nil {
			d = &pushDevice{Pending: map[string]int{}}
		}
		p.Devices[a.Device] = d
		d.Token, d.Merge, d.Until = a.Token, a.Merge, now.Add(30*24*time.Hour).Unix()
		p.dirty = true
	}
	saved := p.save()
	p.mu.Unlock()
	if !saved {
		http.Error(w, "无法保存推送设置", 503)
		return
	}
	if a.Test && status == "active" {
		status = p.provider.send(r.Context(), a.Token, p.Pin, "", pushBatch{ID: uid(), Expires: now.Unix() + 300})
		if status == "device" || status == "auth" || status == "key" {
			p.disable(a.Device, a.Token)
		}
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(object{"status": status})
}

func validPushID(id string, low, high int) bool {
	b, e := hex.DecodeString(id)
	return e == nil && len(b) >= low && len(b) <= high && hex.EncodeToString(b) == id
}

func (p *pushService) disable(id, token string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if d := p.Devices[id]; d != nil && d.Token == token {
		delete(p.Devices, id)
		p.dirty = true
		p.save()
	}
}

func (p *pushService) deliver(ctx context.Context, c *pushCatalog, now int64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.collect(c, now)
	if !p.save() {
		return
	}
	for id, d := range p.Devices {
		if len(d.Outbox) == 0 {
			continue
		}
		batch := d.Outbox[0]
		title, exists := c.titles[batch.Chats[0]]
		if batch.Expires <= now || !exists {
			d.Outbox = d.Outbox[1:]
			p.dirty = true
			continue
		}
		if batch.Retry > now {
			continue
		}
		token := d.Token
		p.mu.Unlock()
		result := p.provider.send(ctx, token, p.Pin, title, batch)
		p.mu.Lock()
		if ctx.Err() != nil {
			return
		}
		// A registration may have changed while the HTTP/2 request was in flight.
		if p.Devices[id] != d || token != d.Token {
			continue
		}
		if result != "accepted" {
			log.Printf("APNs 发送未成功 (%s)", result)
		}
		switch result {
		case "device", "key", "auth":
			delete(p.Devices, id)
		case "accepted", "invalid":
			d.Outbox = d.Outbox[1:]
		case "unavailable":
			d.Outbox[0].Retry = now + 900
		default:
			d.Outbox[0].Retry = now + 60
		}
		p.dirty = true
		p.save()
		return
	}
	p.save()
}

func (s *Store) watchPush() {
	defer s.workers.Done()
	timer := time.NewTicker(time.Second)
	defer timer.Stop()
	p := s.push
	var last chan struct{}
	for {
		select {
		case <-s.ctx.Done():
			return
		case now := <-timer.C:
			p.mu.Lock()
			subscribed := len(p.Devices) > 0
			if !subscribed && p.dirty {
				p.save()
			}
			needed := p.dirty
			for _, d := range p.Devices {
				if len(d.Pending) > 0 || len(d.Outbox) > 0 || d.Until <= now.Unix() {
					needed = true
				}
			}
			p.mu.Unlock()
			if !subscribed {
				continue
			}
			s.Lock()
			changed := s.changed
			s.Unlock()
			if last == changed && !needed {
				continue
			}
			last = changed
			if c := s.pushCatalog(); c != nil {
				p.deliver(s.ctx, c, now.Unix())
			}
		}
	}
}
