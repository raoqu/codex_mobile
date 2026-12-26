package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"net/netip"
	"os"
	"strings"
	"time"

	"codex-mobile/internal/reverse"

	"github.com/coder/websocket"
)

// Routes provision either a fixed private destination or a second verifier.
// A request cannot supply a host, port, or the credentials of a Mac.
func tunnel(routes map[string]string) (http.Handler, error) {
	if len(routes) == 0 {
		return nil, errors.New("no routes")
	}
	clients := make(map[string]reverse.Queue)
	hosts := make(map[string]reverse.Queue)
	for digest, target := range routes {
		key, err := hex.DecodeString(digest)
		if err != nil || len(key) != sha256.Size || digest != hex.EncodeToString(key) {
			return nil, errors.New("invalid relay verifier")
		}
		if host, ok := strings.CutPrefix(target, "reverse:"); ok {
			check, err := hex.DecodeString(host)
			if err != nil || len(check) != sha256.Size || host != hex.EncodeToString(check) || routes[host] != "" || hosts[host] != nil {
				return nil, errors.New("invalid reverse verifier")
			}
			q := make(reverse.Queue)
			clients[digest], hosts[host] = q, q
			continue
		}
		addr, e := netip.ParseAddrPort(target)
		if e != nil || !addr.Addr().IsPrivate() || addr.Port() == 0 {
			return nil, errors.New("invalid relay route")
		}
	}
	slots := make(chan struct{}, 64)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		if r.Method != "GET" || r.URL.Path != "/v1/tunnel" || r.URL.RawQuery != "" {
			http.NotFound(w, r)
			return
		}
		key, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		sum := sha256.Sum256([]byte(key))
		digest := hex.EncodeToString(sum[:])
		target := routes[digest]
		if !ok || len(key) != 64 || (target == "" && hosts[digest] == nil) {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		select {
		case slots <- struct{}{}:
			defer func() { <-slots }()
		default:
			http.Error(w, "busy", http.StatusServiceUnavailable)
			return
		}
		ws, err := websocket.Accept(w, r, nil)
		if err != nil {
			return
		}
		defer ws.CloseNow()
		if q := hosts[digest]; q != nil {
			q.Host(r.Context(), ws)
			return
		}
		c := websocket.NetConn(r.Context(), ws, websocket.MessageBinary)
		ws.SetReadLimit(128 << 10)
		if q := clients[digest]; q != nil {
			q.Client(r.Context(), c)
			return
		}
		pipe(c, target)
	}), nil
}

func serveTunnel(listen, file string) error {
	address, err := netip.ParseAddrPort(listen)
	if err != nil || !address.Addr().IsLoopback() {
		return errors.New("tunnel must listen on loopback")
	}
	b, err := os.ReadFile(file)
	if err != nil {
		return err
	}
	var routes map[string]string
	if err = json.Unmarshal(b, &routes); err != nil {
		return err
	}
	handler, err := tunnel(routes)
	if err != nil {
		return err
	}
	log.Printf("Codex Mobile WSS relay %s on %s, %d routes", revision, listen, len(routes))
	s := &http.Server{Addr: listen, Handler: handler, ReadHeaderTimeout: 6 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16 << 10}
	return s.ListenAndServe()
}
