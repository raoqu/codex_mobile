package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"codex-mobile/internal/reverse"

	"github.com/coder/websocket"
)

func TestTunnel(t *testing.T) {
	one, two := strings.Repeat("a", 64), strings.Repeat("b", 64)
	digest := func(s string) string { return fmt.Sprintf("%x", sha256.Sum256([]byte(s))) }
	for _, bad := range []string{"8.8.8.8:80", "127.0.0.1:1234", "localhost:1234"} {
		if _, err := tunnel(map[string]string{digest(one): bad}); err == nil {
			t.Fatal("accepted unsafe target")
		}
	}
	routes := map[string]string{digest(one): "10.6.0.2:8765", digest(two): "10.6.0.3:8765"}
	handler, err := tunnel(routes)
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	// A file response must span many messages without hitting the per-frame
	// limit or changing binary data inside the paired TLS connection.
	payload := func(key string) []byte { return bytes.Repeat([]byte(key+"\x00\xff"), 32768) }
	for _, key := range []string{one, two} {
		host := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Header.Get("Authorization") != "Bearer inner" {
				t.Error("missing inner auth")
			}
			w.Header().Set("Content-Type", "application/octet-stream")
			w.Write(payload(key))
		}))
		defer host.Close()
		roots.AddCert(host.Certificate())
		// Use isolated loopback fixtures after checking the configuration.
		routes[digest(key)] = host.Listener.Addr().String()
	}
	s := httptest.NewTLSServer(handler)
	defer s.Close()
	for _, key := range []string{"", "inner", strings.Repeat("c", 64), one, two} {
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		ws, res, err := websocket.Dial(ctx, "ws"+s.URL[4:]+"/v1/tunnel", &websocket.DialOptions{
			HTTPClient: s.Client(),
			HTTPHeader: http.Header{"Authorization": {"Bearer " + key}},
		})
		if key != one && key != two {
			cancel()
			if err == nil || res == nil || res.StatusCode != 401 {
				t.Fatal("accepted invalid tunnel key")
			}
			continue
		}
		if err != nil {
			cancel()
			t.Fatal(err)
		}
		client := http.Client{Transport: &http.Transport{
			TLSClientConfig: &tls.Config{RootCAs: roots, ServerName: "127.0.0.1"},
			DialContext: func(context.Context, string, string) (net.Conn, error) {
				return websocket.NetConn(ctx, ws, websocket.MessageBinary), nil
			},
		}}
		req, _ := http.NewRequestWithContext(ctx, "GET", "https://fixture.invalid/v1/file?chat=c&job=j&ref=f", nil)
		req.Header.Set("Authorization", "Bearer inner")
		resp, err := client.Do(req)
		if err != nil {
			cancel()
			t.Fatal(err)
		}
		b, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		client.CloseIdleConnections()
		ws.CloseNow()
		cancel()
		if err != nil || resp.StatusCode != 200 || !bytes.Equal(b, payload(key)) {
			t.Fatal("wrong host or incomplete file", resp.StatusCode, len(b), err)
		}
	}
}

func TestReverseRelay(t *testing.T) {
	phone, mac := strings.Repeat("1", 64), strings.Repeat("2", 64)
	other := strings.Repeat("3", 64)
	hash := func(s string) string { return fmt.Sprintf("%x", sha256.Sum256([]byte(s))) }
	for _, invalid := range []map[string]string{
		{hash(phone): "reverse:" + hash(phone)},
		{hash(phone): "reverse:bad"},
		{hash(phone): "reverse:" + hash(mac), hash(other): "reverse:" + hash(mac)},
		{hash(phone): "reverse:" + hash(mac), hash(mac): "10.0.0.2:8765"},
	} {
		if _, err := tunnel(invalid); err == nil {
			t.Fatal("allowed ambiguous role")
		}
	}
	handler, err := tunnel(map[string]string{hash(phone): "reverse:" + hash(mac)})
	if err != nil {
		t.Fatal(err)
	}
	relay := httptest.NewTLSServer(handler)
	defer relay.Close()
	endpoint := "ws" + relay.URL[4:] + "/v1/tunnel"
	private := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer inner" || r.URL.Path != "/v1/stream" {
			t.Error("lost inner request")
		}
		_, _ = w.Write(bytes.Repeat([]byte("data: ok\n\n"), 22000))
	}))
	defer private.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	headers := func(proof string) *websocket.DialOptions {
		return &websocket.DialOptions{HTTPClient: relay.Client(), HTTPHeader: http.Header{"Authorization": {"Bearer " + proof}}}
	}
	if _, resp, err := websocket.Dial(ctx, endpoint, headers(other)); err == nil || resp == nil || resp.StatusCode != 401 {
		t.Fatal("unexpected guest")
	}
	closed := make(chan struct{})
	go func() {
		defer close(closed)
		reverse.Run(ctx, endpoint, mac, private.Listener.Addr().String(), relay.Client(), nil)
	}()
	roots := x509.NewCertPool()
	roots.AddCert(private.Certificate())
	live := make([]*websocket.Conn, 0)
	for range 3 {
		ws, _, err := websocket.Dial(ctx, endpoint, headers(phone))
		if err != nil {
			t.Fatal(err)
		}
		live = append(live, ws)
		tr := &http.Transport{
			TLSClientConfig: &tls.Config{RootCAs: roots, ServerName: "127.0.0.1"},
			DialContext: func(context.Context, string, string) (net.Conn, error) {
				return websocket.NetConn(ctx, ws, websocket.MessageBinary), nil
			},
		}
		defer tr.CloseIdleConnections()
		req, _ := http.NewRequestWithContext(ctx, "GET", "https://fixture.invalid/v1/stream", nil)
		req.Header.Set("Authorization", "Bearer inner")
		resp, err := tr.RoundTrip(req)
		if err != nil {
			t.Fatal(err)
		}
		data, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil || len(data) != 220000 {
			t.Fatalf("incomplete response: %v %d", err, len(data))
		}
	}
	cancel()
	select {
	case <-closed:
	case <-time.After(2 * time.Second):
		t.Fatal("Mac connections did not shut down")
	}
	for _, ws := range live {
		ws.CloseNow()
	}
}
