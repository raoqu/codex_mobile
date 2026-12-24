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

	"github.com/coder/websocket"
)

// Only verifiers and fixed private destinations are provisioned here.
// A request cannot supply a host, port, or the credentials of a Mac.
func tunnel(routes map[string]string) (http.Handler, error) {
	if len(routes) == 0 {
		return nil, errors.New("no routes")
	}
	for digest, target := range routes {
		key, err := hex.DecodeString(digest)
		addr, e := netip.ParseAddrPort(target)
		if err != nil || len(key) != sha256.Size || e != nil || !addr.Addr().IsPrivate() || addr.Port() == 0 {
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
		target := routes[hex.EncodeToString(sum[:])]
		if !ok || len(key) != 64 || target == "" {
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
		c := websocket.NetConn(r.Context(), ws, websocket.MessageBinary)
		ws.SetReadLimit(128 << 10)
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
