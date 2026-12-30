package main

import (
	"cmp"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"
)

var revision = "dev"

type Credentials struct {
	Cert  []byte `json:"cert"`
	Key   []byte `json:"key"`
	Token string `json:"token"`
}
type Pair struct {
	Name    string `json:"name,omitempty"`
	URL     string `json:"url"`
	Relay   string `json:"relay,omitempty"`
	Reverse bool   `json:"reverse,omitempty"`
	Pin     string `json:"pin"`
	Token   string `json:"token"`
}

func validRelay(addr string) bool {
	if addr == "" {
		return true
	}
	if strings.HasPrefix(addr, "wss://") {
		u, e := url.Parse(addr)
		return e == nil && u.Hostname() != "" && u.Host == u.Hostname() &&
			addr == "wss://"+u.Hostname()+"/v1/tunnel" && !strings.ContainsAny(u.Host, " @?#\\")
	}
	host, port, err := net.SplitHostPort(strings.TrimPrefix(addr, "https://"))
	ip := net.ParseIP(host)
	n, e := strconv.Atoi(port)
	return err == nil && strings.HasPrefix(addr, "https://") && ip.To4() != nil &&
		ip.String() == host && (ip.IsPrivate() || ip.IsLoopback()) &&
		e == nil && n > 0 && n <= 65535 && strconv.Itoa(n) == port
}

// Relay settings follow the installed certificate across upgrades. Never
// carry a route over to an unrelated identity or read a token from this file.
func savedRelay(dir, pin string) string {
	endpoint, _ := savedLink(dir, pin)
	return endpoint
}

func identity(dir string) (Credentials, error) {
	var c Credentials
	path := filepath.Join(dir, "identity.json")
	data, e := os.ReadFile(path)
	if e == nil {
		e = json.Unmarshal(data, &c)
		if len(c.Token) != 64 {
			return c, errors.New("invalid identity")
		}
		return c, e
	}
	if !os.IsNotExist(e) {
		return c, e
	}
	key, e := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if e != nil {
		return c, e
	}
	now := time.Now()
	t := &x509.Certificate{SerialNumber: big.NewInt(now.UnixNano()), Subject: pkix.Name{CommonName: "codex-mobile.local"}, DNSNames: []string{"codex-mobile.local"}, NotBefore: now.Add(-time.Hour), NotAfter: now.AddDate(2, 0, 0), KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	c.Cert, e = x509.CreateCertificate(rand.Reader, t, t, &key.PublicKey, key)
	if e != nil {
		return c, e
	}
	c.Key, e = x509.MarshalECPrivateKey(key)
	if e != nil {
		return c, e
	}
	c.Token = uid() + uid()
	data, e = json.Marshal(c)
	if e != nil {
		return c, e
	}
	return c, atomicWrite(path, data)
}
func (c Credentials) pin() string { h := sha256.Sum256(c.Cert); return hex.EncodeToString(h[:]) }
func (c Credentials) tls() (*tls.Config, error) {
	block := func(name string, b []byte) []byte { return pem.EncodeToMemory(&pem.Block{Type: name, Bytes: b}) }
	pair, e := tls.X509KeyPair(block("CERTIFICATE", c.Cert), block("EC PRIVATE KEY", c.Key))
	if e != nil {
		return nil, e
	}
	return &tls.Config{Certificates: []tls.Certificate{pair}, MinVersion: tls.VersionTLS13}, nil
}

type Completion struct {
	ID      string `json:"id"`
	At      int64  `json:"at"`
	Desktop bool   `json:"desktop"`
}

type ChatView struct {
	Chat
	NeedsInput bool        `json:"needsInput,omitempty"`
	Running    bool        `json:"running"`
	Waiting    int         `json:"waiting"`
	Last       string      `json:"last"`
	Completion *Completion `json:"completion,omitempty"`
	latest     *Job
}

// The latest native turn wins ties: a desktop reply can follow a mobile
// turn within the same second. Until the projection catches up, use the
// mobile result with the same turn ID so an index refresh cannot re-flag it.
func (c *ChatView) completion() *Completion {
	if c.Running || c.Busy || c.Waiting > 0 {
		return nil
	}
	id, status, at := c.native.id, c.native.status, c.native.at
	desktop := true
	if j := c.latest; j != nil {
		finished := cmp.Or(j.Finished, j.Created)
		if id == "" || finished > at || j.Turn == id {
			id, status, at = cmp.Or(j.Turn, j.ID), j.Status, max(at, finished)
			desktop = false
		}
	}
	if status != "completed" || id == "" {
		return nil
	}
	return &Completion{ID: id, At: at, Desktop: desktop}
}

type Snapshot struct {
	ScheduledTasks *[]taskSchedule   `json:"scheduledTasks,omitempty"`
	Reviews        *[]reviewSchedule `json:"reviews,omitempty"`
	Plans          *[]planSummary    `json:"plans,omitempty"`
	QueueVersion   string            `json:"queueVersion,omitempty"`
	AutoArchive    *archiveStatus    `json:"autoArchive,omitempty"`
	WeeklyQuota    *weeklyQuota      `json:"weeklyQuota,omitempty"`
	Groups         []string          `json:"groups,omitempty"`
	Reuse          bool              `json:"reuseIndex,omitempty"`
	SyncIssue      string            `json:"syncIssue,omitempty"`
	Projects       []Project         `json:"projects"`
	Chats          []*ChatView       `json:"chats"`
	Selected       string            `json:"selected"`
	Jobs           []*Job            `json:"jobs"`
	Older          bool              `json:"older"`
	Order          []string          `json:"order"`
	IndexVersion   string            `json:"indexVersion,omitempty"`
	Versions       map[string]string `json:"versions,omitempty"`
	Appends        []jobAppend       `json:"appends,omitempty"`
}

type streamState struct {
	queue  bool
	known  map[string]string
	index  [32]byte
	delta  bool
	resume *resumeState
}

func (s *Store) history(ctx context.Context, id string, limit int) (Chat, []*Job, bool, error) {
	s.Lock()
	chat := s.chat(id)
	if chat == nil || chat.Hidden || !chat.Desktop || s.desktop == nil {
		s.Unlock()
		return Chat{}, nil, false, nil
	}
	copy := *chat
	s.Unlock()
	jobs, older, err := s.desktop.recent(ctx, copy, limit)
	return copy, jobs, older, err
}

// Do not hold the scheduler lock while waiting for desktop SQLite or the disk cache.
func (s *Store) view(ctx context.Context, selected string, limit int, client *streamState) ([]byte, chan struct{}) {
	for {
		c, jobs, older, err := s.history(ctx, selected, limit)
		s.Lock()
		current := s.chat(selected)
		if c.ID != "" && (current == nil || current.Hidden || current.version != c.version) && ctx.Err() == nil {
			s.Unlock()
			continue
		}
		data := s.snapshot(selected, limit, client, jobs, older, err)
		changed := s.changed
		s.Unlock()
		return data, changed
	}
}
func (s *Store) snapshot(selected string, limit int, client *streamState, prior []*Job, older bool, historyErr error) []byte {
	v := Snapshot{Groups: s.groupNames(), Projects: []Project{}, Chats: []*ChatView{}, Jobs: []*Job{}, Selected: selected, Older: older, SyncIssue: s.syncIssue}
	// Quota can change independently of the project index, including on resume.
	if s.quota != nil && s.quota.valid(time.Now()) {
		v.WeeklyQuota = s.quota
	}
	if historyErr != nil {
		v.SyncIssue = "无法读取桌面会话，正在重试"
	}
	v.AutoArchive = &archiveStatus{archiveRule: s.AutoArchive, Counts: make(map[string]int)}
	archiveProjects := make(map[string]*Project, len(s.Projects))
	for _, p := range s.Projects {
		if p.Hidden {
			continue
		}
		x := *p
		archiveProjects[p.ID] = p
		x.Desktop = p.linked()
		x.Path = ""
		if group := s.GroupChoices[p.ID]; group != "" {
			x.SourceGroup = x.Group
			x.Group = group
		}
		v.Projects = append(v.Projects, x)
	}
	plans := []planSummary{}
	for _, p := range s.Plans {
		if archiveProjects[p.Project] != nil {
			summary := p.planSummary
			summary.PlanningVersion = 7
			summary.ScanFocus = fmt.Sprintf("%x", sha256.Sum256([]byte(p.scope())))
			plans = append(plans, summary)
		}
	}
	v.Plans = &plans
	reviews := []reviewSchedule{}
	for _, r := range s.Reviews {
		if archiveProjects[r.Project] != nil {
			reviews = append(reviews, r)
		}
	}
	v.Reviews = &reviews
	tasks := []taskSchedule{}
	for _, r := range s.ScheduledTasks {
		if archiveProjects[r.Project] != nil {
			tasks = append(tasks, r)
		}
	}
	v.ScheduledTasks = &tasks
	m := map[string]*ChatView{}
	for _, c := range s.Chats {
		if c.Hidden || c.Analysis {
			continue
		}
		x := &ChatView{Chat: *c}
		m[c.ID] = x
		v.Chats = append(v.Chats, x)
	}
	// The native timeline defines the order even when several turns share
	// one timestamp. Substitute the live mobile result in its native slot.
	positions := make(map[string]int, len(prior))
	for i, j := range prior {
		if j.Turn != "" {
			positions[j.Turn] = i
		}
	}
	for _, j := range s.Jobs {
		c := m[j.Chat]
		if c == nil || j.Status == "steered" {
			continue
		}
		c.Last = j.Status
		if j.Status == "running" {
			c.Running = true
			c.NeedsInput = j.needsInput()
		}
		if j.waiting() {
			c.Waiting++
		} else if j.Status != "canceled" {
			c.latest = j
		}
		if j.Chat == selected {
			if i, ok := positions[j.Turn]; ok {
				copy := *j
				copy.Created = prior[i].Created
				// Older mobile jobs omitted imageGeneration events. Restore
				// those from the native turn without changing stored jobs.
				isImage := func(it Item) bool { return it.Kind == "image" }
				if !slices.ContainsFunc(j.Items, isImage) && slices.ContainsFunc(prior[i].Items, isImage) {
					copy.Items = slices.Clone(j.Items)
					for _, it := range prior[i].Items {
						if isImage(it) {
							copy.Items = append(copy.Items, it)
						}
					}
					copy.signature = jobVersion(&copy)
				}
				prior[i] = &copy
			} else {
				if j.unsent() {
					j = s.retryView(j, &c.Chat)
					if j == nil {
						continue
					}
				}
				// Translate old resume failures for existing phones without
				// changing history or resubmitting an earlier request.
				if j.Status == "failed" && j.Turn == "" && writerConflict(c.Thread, j.Error) {
					copy := *j
					copy.Error = "当时有其他窗口占用此会话。请先核对历史，再关闭占用的窗口重发，或点项目旁的「+」另开会话。"
					j = &copy
				}
				v.Jobs = append(v.Jobs, j)
			}
		}
	}
	for _, c := range v.Chats {
		c.Completion = c.completion()
		p := archiveProjects[c.Project]
		if !c.Running && c.Waiting == 0 && c.archiveEligible(p) && s.active[c.ID] == nil {
			v.AutoArchive.Counts[c.Project]++
			if _, retry := s.archiveRetries[c.ID]; retry && v.AutoArchive.Enabled {
				v.AutoArchive.Retry = true
			}
		}
	}
	if len(prior) > 0 || s.active[selected] != nil {
		v.Jobs = append(v.Jobs, prior...)
		slices.SortStableFunc(v.Jobs, func(a, b *Job) int {
			// Keep the explicit queue order, independent of enqueue time.
			rank := func(j *Job) int {
				if j.waiting() {
					return 2
				}
				// A newly canceled input must not push a live turn into
				// the lazy history section when reopening the conversation.
				if j.Status == "running" || j.Status == "desktop" {
					return 1
				}
				return 0
			}
			i, k := rank(a), rank(b)
			if i != 0 || k != 0 || len(prior) == 0 {
				return i - k
			}
			return cmp.Compare(a.Created, b.Created)
		})
	}
	if client.queue && selected == "" {
		v.Jobs, v.QueueVersion = s.queue()
	} else if n := len(v.Jobs); n > limit {
		start := n - limit
		for i, j := range v.Jobs[:start] {
			if j.Status == "running" || j.Status == "desktop" || j.waiting() {
				start = i
				break
			}
		}
		v.Older = v.Older || start > 0
		v.Jobs = v.Jobs[start:]
	}
	client.selectJobs(&v)
	if client.delta {
		catalog, _ := json.Marshal([]any{v.Projects, v.Chats, v.Groups, v.AutoArchive, v.Plans, v.Reviews, v.ScheduledTasks})
		digest := sha256.Sum256(catalog)
		if digest == client.index {
			v.Reuse = true
			v.Plans = nil
			v.Reviews = nil
			v.ScheduledTasks = nil
			v.AutoArchive = nil
			v.Groups = nil
			v.Projects = []Project{}
			v.Chats = []*ChatView{}
		}
		client.index = digest
		if client.resume != nil {
			v.IndexVersion = hex.EncodeToString(digest[:])
		}
	}
	data, _ := json.Marshal(v)
	return data
}
func (s *Store) api(token string) http.Handler {
	mux := http.NewServeMux()
	if s.push != nil {
		mux.HandleFunc("POST /v1/push", s.registerPush)
	}
	mux.HandleFunc("GET /v1/plan", s.getPlan)
	mux.HandleFunc("GET /v1/file", s.download)
	mux.HandleFunc("GET /health", func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, revision) })
	mux.HandleFunc("GET /v1/relay", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Type", "application/json")
		relay, _ := s.currentRelay()
		if err := json.NewEncoder(w).Encode(object{"relay": relay}); err == nil && relay != "" {
			log.Print("Relay configuration delivered to paired device")
		}
	})
	action := func(w http.ResponseWriter, r *http.Request) {
		var a Action
		if r.URL.Path == "/v1/action/attachments" {
			up := &upload{}
			defer up.cleanup()
			if err := s.readUpload(w, r, &a, up); err != nil {
				http.Error(w, err.Error(), http.StatusBadRequest)
				return
			}
			a.upload = up
		} else if json.NewDecoder(http.MaxBytesReader(w, r.Body, 128<<10)).Decode(&a) != nil {
			http.Error(w, "请求格式错误", 400)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
		defer cancel()
		id, e := s.act(ctx, a)
		if e != nil {
			http.Error(w, e.Error(), 409)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		result := object{"id": id}
		if a.Op == "new" && a.Prompt != nil {
			result["job"] = a.ID
		}
		json.NewEncoder(w).Encode(result)
	}
	mux.HandleFunc("POST /v1/action", action)
	mux.HandleFunc("POST /v1/action/attachments", action)
	mux.HandleFunc("GET /v1/stream", func(w http.ResponseWriter, r *http.Request) {
		f, ok := w.(http.Flusher)
		if !ok {
			http.Error(w, "stream unavailable", 500)
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		relay, routeChanged := s.currentRelay()
		w.Header().Set("X-Codex-Mobile-Relay", relay)
		w.Header().Set("Cache-Control", "no-store")
		id := r.URL.Query().Get("chat")
		if id != "" {
			defer s.trackViewer(id)()
		}
		limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
		if limit < 20 {
			limit = 20
		}
		keep := time.NewTicker(15 * time.Second)
		defer keep.Stop()
		rc := http.NewResponseController(w)
		client := newStream(r)
		limit = min(limit, 500)
		if s.desktop != nil && id == "" {
			// A pull-to-refresh or list reconnect should start with a fresh
			// sidebar. Live conversations must not wait for the catalog scan.
			s.refreshDesktop()
		} else if s.desktop != nil {
			select {
			case s.desktop.refresh <- struct{}{}:
			default:
			}
		}
		for {
			data, news := s.view(r.Context(), id, limit, client)
			rc.SetWriteDeadline(time.Now().Add(20 * time.Second))
			if _, err := fmt.Fprintf(w, "data: %s\n\n", data); err != nil {
				return
			}
			f.Flush()
			select {
			case <-s.ctx.Done():
				return
			case <-r.Context().Done():
				return
			case <-routeChanged:
				return
			case <-news:
				time.Sleep(140 * time.Millisecond)
			case <-keep.C:
			}
		}
	})
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host, _, _ := net.SplitHostPort(r.RemoteAddr)
		ip := net.ParseIP(host)
		if !ip.IsPrivate() && !ip.IsLoopback() {
			http.Error(w, "private network only", 403)
			return
		}
		if r.URL.Path != "/health" && subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), []byte("Bearer "+token)) != 1 {
			http.Error(w, "请重新配对主机", 401)
			return
		}
		mux.ServeHTTP(w, r)
	})
}
func must(e error) {
	if e != nil {
		log.Fatal(e)
	}
}
func main() {
	log.SetFlags(0)
	if len(os.Args) == 2 && os.Args[1] == "version" {
		fmt.Println(revision)
		return
	}
	dir := os.Getenv("MOBILE_HOME")
	if dir == "" {
		home, e := os.UserHomeDir()
		must(e)
		dir = filepath.Join(home, "Library", "Application Support", "codex-mobile")
	}
	must(os.MkdirAll(dir, 0700))
	if len(os.Args) == 3 && os.Args[1] == "relay-routes" {
		must(menuRelay(dir, os.Args[1], os.Args[2], ""))
		return
	}
	if len(os.Args) == 4 && os.Args[1] == "relay-test" {
		must(menuRelay(dir, os.Args[1], os.Args[2], os.Args[3]))
		return
	}
	if len(os.Args) == 3 && os.Args[1] == "relay-verifier" {
		must(printVerifier(dir, os.Args[2]))
		return
	}
	if len(os.Args) == 4 && os.Args[1] == "probe" {
		must(probe(dir, os.Args[2], os.Args[3]))
		return
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	if len(os.Args) == 3 && os.Args[1] == "pair" {
		if !strings.HasPrefix(os.Args[2], "https://") {
			log.Fatal("需要 https://主机:端口")
		}
		c, e := identity(dir)
		must(e)
		relay, set := os.LookupEnv("MOBILE_RELAY")
		back := false
		if !set {
			relay, back = savedLink(dir, c.pin())
		}
		if !validRelay(relay) || relay == os.Args[2] {
			log.Fatal("MOBILE_RELAY 需要 wss://域名/v1/tunnel 或独立的 https://私网IPv4:端口")
		}
		b, e := json.Marshal(Pair{Name: strings.TrimSpace(os.Getenv("MOBILE_HOST_NAME")), URL: os.Args[2], Relay: relay, Reverse: back, Pin: c.pin(), Token: c.Token})
		must(e)
		must(atomicWrite(filepath.Join(dir, "pair.json"), b))
		fmt.Println(filepath.Join(dir, "pair.json"))
		return
	}
	lock, e := os.OpenFile(filepath.Join(dir, "lock"), os.O_CREATE|os.O_RDWR, 0600)
	must(e)
	defer lock.Close()
	if syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) != nil {
		log.Fatal("主机已在运行，修改项目列表前请先停止服务")
	}
	s, e := load(ctx, filepath.Join(dir, "state.json"), codex)
	must(e)
	if len(os.Args) == 5 && os.Args[1] == "add" {
		must(s.add(os.Args[2], os.Args[3], os.Args[4]))
		return
	}
	if len(os.Args) != 1 {
		log.Fatal("usage: host [version | probe ADDRESS:PORT COMMIT | pair https://address:port | add GROUP NAME DIRECTORY]")
	}
	switch os.Getenv("MOBILE_SANDBOX") {
	case "workspace-write":
	case "", "danger-full-access":
		s.fullAccess = true
		log.Print("移动任务已启用完整访问，适用于本机所有可执行任务的项目")
	default:
		log.Fatal("MOBILE_SANDBOX 必须为 workspace-write 或 danger-full-access")
	}
	if os.Getenv("MOBILE_DESKTOP") == "1" {
		home := os.Getenv("CODEX_HOME")
		if home == "" {
			user, err := os.UserHomeDir()
			must(err)
			home = filepath.Join(user, ".codex")
		}
		bin := os.Getenv("MOBILE_DESKTOP_BIN")
		if bin == "" {
			bin = bundledCLI
		}
		s.desktop, e = openDesktop(home, dir, bin)
		must(e)
		s.refreshDesktop()
	} else {
		s.merge(catalog{})
	}
	if len(s.Projects) == 0 && s.desktop == nil {
		log.Fatal("先运行 host add GROUP NAME DIRECTORY 注册项目")
	}
	c, e := identity(dir)
	must(e)
	s.updateRelay(savedRelay(dir, c.pin()))
	s.push = openPush(dir, c.pin())
	address := os.Getenv("MOBILE_LISTEN")
	if address == "" {
		address = "127.0.0.1:8765"
	}
	cfg, e := c.tls()
	must(e)
	srv := http.Server{Addr: address, Handler: s.api(c.Token), TLSConfig: cfg, ReadHeaderTimeout: 8 * time.Second, ReadTimeout: 25 * time.Second, IdleTimeout: 60 * time.Second}
	ln, e := net.Listen("tcp", address)
	must(e)
	s.start()
	s.workers.Add(4)
	go s.watchPush()
	go s.watchRelay(dir, c, ln.Addr().String())
	go s.watchQuota(dir)
	go s.watchCatalog()
	if dir := os.Getenv("MOBILE_INBOX"); dir != "" {
		must(os.MkdirAll(dir, 0700))
		go s.watchInbox(dir)
	}
	go func() { <-ctx.Done(); srv.Close() }()
	log.Println("Codex Mobile", revision, "https://"+address)
	if e = srv.ServeTLS(ln, "", ""); !errors.Is(e, http.ErrServerClosed) {
		must(e)
	}
	s.workers.Wait()
}
