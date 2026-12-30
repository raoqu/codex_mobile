package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

func pushKey(t *testing.T, p *apnsProvider) *ecdsa.PrivateKey {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	data, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.MkdirAll(p.dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(filepath.Join(p.dir, "AuthKey_ABC1234567.p8"), pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: data}), 0600); err != nil {
		t.Fatal(err)
	}
	return key
}

func TestPushProvider(t *testing.T) {
	p := newAPNs(t.TempDir())
	if _, err := p.bearer(time.Now()); !os.IsNotExist(err) {
		t.Fatal("missing key accepted")
	}
	key := pushKey(t, p)
	now := time.Now()
	jwt, err := p.bearer(now)
	if err != nil {
		t.Fatal(err)
	}
	pieces := strings.Split(jwt, ".")
	decode := func(i int) []byte {
		t.Helper()
		b, e := base64.RawURLEncoding.DecodeString(pieces[i])
		if e != nil {
			t.Fatal(e)
		}
		return b
	}
	if string(decode(0)) != `{"alg":"ES256","kid":"ABC1234567"}` || string(decode(1)) != fmt.Sprintf(`{"iss":"4KWT6HL672","iat":%d}`, now.Unix()) {
		t.Fatal("unexpected APNs authorization")
	}
	h := sha256.Sum256([]byte(pieces[0] + "." + pieces[1]))
	sig := decode(2)
	if len(sig) != 64 || !ecdsa.Verify(&key.PublicKey, h[:], new(big.Int).SetBytes(sig[:32]), new(big.Int).SetBytes(sig[32:])) {
		t.Fatal("invalid signature")
	}
	if same, _ := p.bearer(now.Add(45 * time.Minute)); same != jwt {
		t.Fatal("token refreshed too early")
	}
	if fresh, _ := p.bearer(now.Add(51 * time.Minute)); fresh == jwt {
		t.Fatal("stale token")
	}
	if err := os.Chmod(filepath.Join(p.dir, "AuthKey_ABC1234567.p8"), 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := p.bearer(now); err == nil {
		t.Fatal("insecure key accepted")
	}
}

func pushRegister(t *testing.T, s *Store, a pushRequest, auth string, code int) string {
	t.Helper()
	data, _ := json.Marshal(a)
	r := httptest.NewRequest("POST", "https://local/v1/push", strings.NewReader(string(data)))
	r.RemoteAddr = "127.0.0.1:1234"
	r.Header.Set("Authorization", "Bearer "+auth)
	w := httptest.NewRecorder()
	s.api("paired").ServeHTTP(w, r)
	if w.Code != code || (a.Token != "" && strings.Contains(w.Body.String(), a.Token)) {
		t.Fatalf("unexpected response %d", w.Code)
	}
	if code != 200 {
		return ""
	}
	var result struct{ Status string }
	if json.Unmarshal(w.Body.Bytes(), &result) != nil {
		t.Fatal("malformed response")
	}
	return result.Status
}

func TestPushSubscriptions(t *testing.T) {
	dir := t.TempDir()
	s := &Store{push: openPush(dir, "host")}
	a := pushRequest{Device: uid() + uid(), Token: uid() + uid(), Merge: true}
	pushRegister(t, s, a, "wrong", 401)
	pushRegister(t, s, pushRequest{Device: a.Device, Token: "../bad"}, "paired", 400)
	if pushRegister(t, s, a, "paired", 200) != "missing" || len(s.push.Devices) != 0 {
		t.Fatal("unconfigured provider advertised push")
	}
	pushKey(t, s.push.provider)
	if pushRegister(t, s, a, "paired", 200) != "active" {
		t.Fatal("registration failed")
	}
	a.Token = uid() + uid() + uid()
	a.Merge = false
	pushRegister(t, s, a, "paired", 200)
	if s.push.Devices[a.Device].Token != a.Token || s.push.Devices[a.Device].Merge {
		t.Fatal("rotation or preference lost")
	}
	a.Device = uid() + uid()
	pushRegister(t, s, a, "paired", 200)
	loaded := openPush(dir, "host")
	if len(loaded.Devices) != 1 || loaded.Devices[a.Device] == nil || len(openPush(dir, "other").Devices) != 0 {
		t.Fatal("duplicate device or wrong pin")
	}
	info, err := os.Stat(s.push.file)
	if err != nil || info.Mode().Perm() != 0600 {
		t.Fatal("state must be private")
	}
	a.Token = ""
	if pushRegister(t, s, a, "paired", 200) != "local" || len(openPush(dir, "host").Devices) != 0 {
		t.Fatal("unsubscribe failed")
	}
}

func TestPushCompletion(t *testing.T) {
	dir := t.TempDir()
	s := &Store{push: openPush(dir, "host")}
	pushKey(t, s.push.provider)
	a := pushRequest{Device: uid() + uid(), Token: uid() + uid(), Merge: true}
	now := time.Now().Unix()
	s.Chats = []*Chat{{ID: "a", Title: "secret title"}, {ID: "b", Busy: true}, {ID: "h", Hidden: true}, {ID: "x", Analysis: true}}
	s.Jobs = []*Job{{ID: "previous", Chat: "a", Status: "completed", Finished: now}, {ID: "1", Chat: "a", Status: "running", Turn: "one"}, {Chat: "h", Status: "running"}, {Chat: "x", Status: "queued"}}
	pushRegister(t, s, a, "paired", 200)
	if len(s.push.Devices[a.Device].Outbox) > 0 {
		t.Fatal("replayed history")
	}
	s.Jobs[1].Status = "completed"
	s.Jobs[1].Finished = now
	s.Chats[0].native = turnStamp{"one", "completed", now}
	s.Jobs = append(s.Jobs, &Job{ID: "2", Chat: "a", Status: "queued"})
	s.push.collect(s.pushCatalog(), now)
	if d := s.push.Devices[a.Device]; d.Pending["a"] != 1 || len(d.Outbox) != 0 {
		t.Fatal("sent early or counted the same turn twice")
	}
	if !s.push.save() {
		t.Fatal("save")
	}
	data, _ := os.ReadFile(s.push.file)
	if strings.Contains(string(data), "secret title") {
		t.Fatal("stored title")
	}
	s.push = openPush(dir, "host")
	s.Jobs[len(s.Jobs)-1].Status = "completed"
	s.Jobs[len(s.Jobs)-1].Finished = now
	for _, status := range []string{"failed", "canceled", "interrupted", "steered"} {
		s.Jobs = append(s.Jobs, &Job{ID: status, Chat: "a", Status: status, Finished: now})
	}
	s.push.collect(s.pushCatalog(), now)
	d := s.push.Devices[a.Device]
	if d.Pending["a"] != 2 || len(d.Outbox) != 0 {
		t.Fatal("lost pending successes while desktop busy")
	}
	s.Chats[1].Busy = false
	s.Chats[1].native = turnStamp{"desktop", "completed", now}
	s.push.collect(s.pushCatalog(), now)
	s.push.collect(s.pushCatalog(), now)
	if len(d.Outbox) != 1 || d.Outbox[0].Count != 3 || !slices.Equal(d.Outbox[0].Chats, []string{"a", "b"}) {
		t.Fatal("incorrect queue count")
	}
	payload := string(d.Outbox[0].payload("host", "secret title"))
	if !strings.Contains(payload, "已完成 3 个任务") || strings.Contains(payload, "secret title") || !strings.Contains(payload, `"queue":["a","b"]`) {
		t.Fatal("incorrect queue payload")
	}
	d.Merge = false
	s.Chats[1].Busy = true
	s.Jobs = append(s.Jobs, &Job{ID: "last", Chat: "a", Status: "completed", Finished: now})
	s.push.collect(s.pushCatalog(), now)
	if len(d.Outbox) != 2 || d.Outbox[1].Count != 1 {
		t.Fatal("per-chat delivery waited for other chat")
	}
	s.push.collect(s.pushCatalog(), d.Until)
	if len(s.push.Devices) != 0 {
		t.Fatal("expired device retained")
	}
}

func TestPushHTTP2(t *testing.T) {
	dir := t.TempDir()
	s := &Store{push: openPush(dir, "host")}
	p := s.push
	pushKey(t, p.provider)
	now := time.Now().Unix()
	s.Chats = []*Chat{{ID: "chat", Title: " 场景 \n " + strings.Repeat("图", 35)}}
	a := pushRequest{Device: uid() + uid(), Token: uid() + uid(), Merge: true}
	pushRegister(t, s, a, "paired", 200)
	s.Jobs = []*Job{{ID: "job", Chat: "chat", Status: "completed", Finished: now, Prompt: "private", Summary: "private"}}
	sent := make(chan string, 5)
	replies := make(chan int, 5)
	mock := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := r.Header
		if r.ProtoMajor != 2 || r.Method != "POST" || r.URL.Path != "/3/device/"+a.Token || h.Get("apns-topic") != "cc.raoqu.codex-mobile" || h.Get("apns-push-type") != "alert" || h.Get("apns-priority") != "10" || !strings.HasPrefix(h.Get("authorization"), "bearer ") || h.Get("apns-expiration") == "" {
			t.Error("bad APNs request")
		}
		body, _ := io.ReadAll(r.Body)
		if strings.Contains(string(body), "private") || !strings.Contains(string(body), "场景 "+strings.Repeat("图", 29)+"……") || !strings.Contains(string(body), `"chat":"chat"`) {
			t.Error("bad single task payload")
		}
		sent <- h.Get("apns-collapse-id")
		w.WriteHeader(<-replies)
	}))
	mock.EnableHTTP2 = true
	mock.StartTLS()
	defer mock.Close()
	p.provider.endpoint = mock.URL + "/3/device/"
	p.provider.client = mock.Client()
	replies <- 503
	p.deliver(context.Background(), s.pushCatalog(), now)
	first := <-sent
	if first == "" || p.Devices[a.Device].Outbox[0].Retry != now+900 {
		t.Fatal("missing retry")
	}
	p = openPush(dir, "host")
	p.provider.endpoint = mock.URL + "/3/device/"
	p.provider.client = mock.Client()
	replies <- 200
	p.deliver(context.Background(), s.pushCatalog(), now+900)
	if <-sent != first || len(p.Devices[a.Device].Outbox) != 0 {
		t.Fatal("retry changed id or remained queued")
	}
	p.deliver(context.Background(), s.pushCatalog(), now+901)
	s.Jobs = append(s.Jobs, &Job{ID: "new", Chat: "chat", Status: "completed", Finished: now + 902})
	replies <- 410
	p.deliver(context.Background(), s.pushCatalog(), now+902)
	if len(p.Devices) != 0 {
		t.Fatal("revoked token retained")
	}
}

func TestPushLargeQueue(t *testing.T) {
	b := pushBatch{Count: 500}
	for range b.Count {
		b.Chats = append(b.Chats, uid())
	}
	data := b.payload(uid()+uid(), "")
	if len(data) > 4096 || !strings.Contains(string(data), "已完成 500 个任务") || !strings.Contains(string(data), b.Chats[0]) {
		t.Fatal("large queue lost count or route")
	}
}

func TestPushRejectedKey(t *testing.T) {
	s := &Store{push: openPush(t.TempDir(), "host")}
	p := s.push.provider
	pushKey(t, p)
	mock := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusForbidden) }))
	defer mock.Close()
	p.endpoint = mock.URL + "/"
	a := pushRequest{Device: uid() + uid(), Token: uid() + uid(), Test: true}
	if pushRegister(t, s, a, "paired", 200) != "auth" || len(s.push.Devices) > 0 {
		t.Fatal("rejected subscription retained")
	}
	a.Test = false
	if pushRegister(t, s, a, "paired", 200) != "key" {
		t.Fatal("reused rejected key")
	}
	pushKey(t, p)
	if pushRegister(t, s, a, "paired", 200) != "active" {
		t.Fatal("key rotation not recognized")
	}
}
