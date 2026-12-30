package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

// The device build is development-signed. Neither topic, environment nor
// credentials can be supplied by a paired client.
const pushTopic = "cc.raoqu.codex-mobile"
const pushTeam = "4KWT6HL672"

type apnsProvider struct {
	dir, endpoint string
	client        *http.Client
	mu            sync.Mutex
	keyID, jwt    string
	key           *ecdsa.PrivateKey
	issued        time.Time
	rejected      bool
}

func newAPNs(dir string) *apnsProvider {
	return &apnsProvider{
		dir: filepath.Join(dir, "apns"), endpoint: "https://api.sandbox.push.apple.com/3/device/",
		client: &http.Client{Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
	}
}

var keyName = regexp.MustCompile(`^AuthKey_([A-Z0-9]{10})\.p8$`)

func (p *apnsProvider) load() (*ecdsa.PrivateKey, string, error) {
	invalid := errors.New("需要唯一的 APNs 密钥，目录权限 0700，文件权限 0600")
	d, err := os.Lstat(p.dir)
	if os.IsNotExist(err) {
		return nil, "", os.ErrNotExist
	}
	if err != nil || !d.IsDir() || d.Mode().Perm()&0077 != 0 {
		return nil, "", invalid
	}
	names, err := os.ReadDir(p.dir)
	if err != nil {
		return nil, "", invalid
	}
	var path, id string
	for _, entry := range names {
		if !strings.HasSuffix(entry.Name(), ".p8") {
			continue
		}
		parts := keyName.FindStringSubmatch(entry.Name())
		info, err := entry.Info()
		if id != "" || parts == nil || err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 || info.Size() > 4096 {
			return nil, "", invalid
		}
		path, id = filepath.Join(p.dir, entry.Name()), parts[1]
	}
	if id == "" {
		return nil, "", os.ErrNotExist
	}
	data, err := os.ReadFile(path)
	block, _ := pem.Decode(data)
	if err != nil || block == nil || block.Type != "PRIVATE KEY" {
		return nil, "", invalid
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	key, ok := parsed.(*ecdsa.PrivateKey)
	if err != nil || !ok || key.Curve != elliptic.P256() {
		return nil, "", invalid
	}
	return key, id, nil
}

// Recheck the private directory when registering or sending. A key can be
// installed or removed without restarting the host or interrupting a job.
func (p *apnsProvider) bearer(now time.Time) (string, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	key, id, err := p.load()
	if err != nil {
		return "", err
	}
	if id == p.keyID && key.Equal(p.key) && !now.Before(p.issued) && now.Sub(p.issued) < 50*time.Minute {
		if p.rejected {
			return "", errors.New("APNs 拒绝了当前发送凭据")
		}
		return p.jwt, nil
	}
	encode := base64.RawURLEncoding.EncodeToString
	header := fmt.Sprintf(`{"alg":"ES256","kid":"%s"}`, id)
	claims := fmt.Sprintf(`{"iss":"%s","iat":%d}`, pushTeam, now.Unix())
	message := encode([]byte(header)) + "." + encode([]byte(claims))
	digest := sha256.Sum256([]byte(message))
	r, s, err := ecdsa.Sign(rand.Reader, key, digest[:])
	if err != nil {
		return "", err
	}
	sig := make([]byte, 64)
	r.FillBytes(sig[:32])
	s.FillBytes(sig[32:])
	if p.key != nil && (id != p.keyID || !key.Equal(p.key)) {
		p.client.CloseIdleConnections()
	}
	p.rejected = false
	p.key, p.keyID, p.issued, p.jwt = key, id, now, message+"."+encode(sig)
	return p.jwt, nil
}

type pushBatch struct {
	ID             string
	Chats          []string
	Count          int
	Expires, Retry int64
}

func (b pushBatch) payload(pin, title string) []byte {
	data := object{}
	body := "已通过 APNs 开启任务完成提醒。"
	switch b.Count {
	case 0:
		title = "APNs 测试通知"
	case 1:
		data["host"], data["chat"] = pin, b.Chats[0]
		title = strings.Join(strings.Fields(title), " ")
		if title == "" {
			title = "未命名会话"
		}
		if runes := []rune(title); len(runes) > 32 {
			title = string(runes[:32]) + "……"
		}
		body = "任务已完成，轻点查看会话。"
	default:
		title = fmt.Sprintf("已完成 %d 个任务", b.Count)
		body = "队列已清空，轻点查看任务列表。"
		data["host"], data["queue"] = pin, b.Chats
	}
	data["aps"] = object{"alert": object{"title": title, "body": body}, "sound": "default"}
	payload, _ := json.Marshal(data)
	// Preserve the exact count and a usable queue route for very large batches.
	for n := len(b.Chats); len(payload) > 4096 && n > 1; {
		n /= 2
		data["queue"] = b.Chats[:n]
		payload, _ = json.Marshal(data)
	}
	return payload
}

// Never surface transport errors (the URL contains the device token), Apple's
// response body or the bearer token in logs or API responses.
func (p *apnsProvider) send(ctx context.Context, token, pin, title string, b pushBatch) string {
	jwt, err := p.bearer(time.Now())
	if err != nil {
		return "key"
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, p.endpoint+token, bytes.NewReader(b.payload(pin, title)))
	if err != nil {
		return "invalid"
	}
	req.Header.Set("authorization", "bearer "+jwt)
	req.Header.Set("apns-topic", pushTopic)
	req.Header.Set("apns-push-type", "alert")
	req.Header.Set("apns-priority", "10")
	req.Header.Set("apns-collapse-id", b.ID)
	req.Header.Set("apns-expiration", fmt.Sprint(b.Expires))
	req.Header.Set("content-type", "application/json")
	response, err := p.client.Do(req)
	if err != nil {
		return "network"
	}
	defer response.Body.Close()
	var reply struct{ Reason string }
	_ = json.NewDecoder(io.LimitReader(response.Body, 4096)).Decode(&reply)
	switch {
	case response.StatusCode == http.StatusOK:
		return "accepted"
	case response.StatusCode == 410 || reply.Reason == "BadDeviceToken" || reply.Reason == "DeviceTokenNotForTopic":
		return "device"
	case response.StatusCode == 403:
		// Don't re-enable remote delivery on the next foreground sync with
		// the same rejected credential. Rotation and expiry clear this flag.
		p.mu.Lock()
		if p.jwt == jwt {
			p.rejected = true
		}
		p.mu.Unlock()
		return "auth"
	case response.StatusCode >= 500:
		return "unavailable"
	case response.StatusCode == 429:
		return "limited"
	default:
		return "invalid"
	}
}
