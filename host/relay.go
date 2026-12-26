package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"codex-mobile/internal/reverse"
)

// A separate, domain-bound proof authorizes the Mac end of a reverse link.
// Never give the relay the pairing token or either of the bearer proofs.
func hostProof(token, endpoint string) string {
	return relayKey(token, "host "+endpoint)
}

func reverseRoutes(token, endpoint string) map[string]string {
	phone := sha256.Sum256([]byte(relayKey(token, endpoint)))
	mac := sha256.Sum256([]byte(hostProof(token, endpoint)))
	return map[string]string{fmt.Sprintf("%x", phone): fmt.Sprintf("reverse:%x", mac)}
}

func savedLink(dir, pin string) (string, bool) {
	var p struct {
		Pin, Relay, URL string
		Reverse         bool
	}
	b, err := os.ReadFile(filepath.Join(dir, "pair.json"))
	if err != nil || json.Unmarshal(b, &p) != nil || p.Pin != pin || !validRelay(p.Relay) || p.Relay == p.URL {
		return "", false
	}
	return p.Relay, p.Reverse && strings.HasPrefix(p.Relay, "wss://")
}

func localAddress(listen string) (string, error) {
	addr, err := net.ResolveTCPAddr("tcp4", listen)
	if err != nil || addr.Port == 0 {
		return "", errors.New("invalid host listener")
	}
	if addr.IP.IsUnspecified() || addr.IP == nil {
		addr.IP = net.IPv4(127, 0, 0, 1)
	}
	if !addr.IP.IsLoopback() && !addr.IP.IsPrivate() {
		return "", errors.New("expected a private host listener")
	}
	return addr.String(), nil
}

func connectBack(ctx context.Context, endpoint, token, local string, ready chan<- struct{}) {
	client := &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	reverse.Run(ctx, endpoint, hostProof(token, endpoint), local, client, ready)
}

// A menu-bar edit only changes the route. Existing SSE readers reconnect
// for the new header, without stopping any Codex processes or replaying POSTs.
func (s *Store) currentRelay() (string, <-chan struct{}) {
	s.Lock()
	defer s.Unlock()
	return s.relay, s.relayChanged
}

func (s *Store) updateRelay(endpoint string) {
	s.Lock()
	defer s.Unlock()
	if s.relayChanged != nil {
		close(s.relayChanged)
	}
	s.relayChanged = make(chan struct{})
	s.relay = endpoint
}

func (s *Store) startLink(endpoint, token, local string) context.CancelFunc {
	ctx, cancel := context.WithCancel(s.ctx)
	s.workers.Add(1)
	go func() {
		defer s.workers.Done()
		connectBack(ctx, endpoint, token, local, nil)
	}()
	return cancel
}

func (s *Store) watchRelay(dir string, c Credentials, listen string) {
	defer s.workers.Done()
	local, err := localAddress(listen)
	if err != nil {
		log.Print("当前监听地址不支持主动连接中继")
	}
	tick := time.NewTicker(2 * time.Second)
	defer tick.Stop()
	var cancel context.CancelFunc
	defer func() {
		if cancel != nil {
			cancel()
		}
	}()
	last, _ := s.currentRelay()
	var active bool
	for {
		endpoint, back := savedLink(dir, c.pin())
		if endpoint != last || active != back {
			if cancel != nil {
				cancel()
			}
			last, active = endpoint, back
			s.updateRelay(endpoint)
			if back && err == nil {
				cancel = s.startLink(endpoint, c.Token, local)
			}
		}
		select {
		case <-s.ctx.Done():
			return
		case <-tick.C:
		}
	}
}

func menuRelay(dir, action, endpoint, listen string) error {
	if !strings.HasPrefix(endpoint, "wss://") || !validRelay(endpoint) {
		return errors.New("invalid WSS endpoint")
	}
	b, err := os.ReadFile(filepath.Join(dir, "identity.json"))
	if err != nil {
		return err
	}
	var c Credentials
	if json.Unmarshal(b, &c) != nil || len(c.Token) != 64 {
		return errors.New("invalid identity")
	}
	if action == "relay-routes" {
		return json.NewEncoder(os.Stdout).Encode(reverseRoutes(c.Token, endpoint))
	}
	local, err := localAddress(listen)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	ready := make(chan struct{})
	go connectBack(ctx, endpoint, c.Token, local, ready)
	select {
	case <-ready:
	case <-time.After(10 * time.Second):
		return errors.New("reverse connection unavailable")
	}
	return probe(dir, endpoint, revision)
}
