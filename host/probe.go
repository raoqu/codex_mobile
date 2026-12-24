package main

import (
	"bufio"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/coder/websocket"
)

func relayKey(token, endpoint string) string {
	mac := hmac.New(sha256.New, []byte(token))
	mac.Write([]byte("codex-mobile-relay/v1 " + endpoint))
	return fmt.Sprintf("%x", mac.Sum(nil))
}

func printVerifier(dir, endpoint string) error {
	if !validRelay(endpoint) || !strings.HasPrefix(endpoint, "wss://") {
		return errors.New("invalid WSS endpoint")
	}
	b, err := os.ReadFile(filepath.Join(dir, "identity.json"))
	if err != nil {
		return err
	}
	var c Credentials
	if json.Unmarshal(b, &c) != nil || len(c.Token) != 64 {
		return errors.New("missing host identity")
	}
	fmt.Printf("%x\n", sha256.Sum256([]byte(relayKey(c.Token, endpoint))))
	return nil
}

// Use the installed TLS identity as a trust anchor, independent of the OS's
// Python TLS stack. Never send the bearer token before host verification.
func probe(dir, address, expected string) error {
	public := strings.HasPrefix(address, "wss://") && validRelay(address)
	if _, _, e := net.SplitHostPort(address); !public && (e != nil || strings.ContainsAny(address, "/@?#")) {
		return errors.New("invalid probe address")
	}
	b, e := os.ReadFile(filepath.Join(dir, "identity.json"))
	if e != nil {
		return e
	}
	var c Credentials
	if e = json.Unmarshal(b, &c); e != nil {
		return e
	}
	leaf, e := x509.ParseCertificate(c.Cert)
	if e != nil {
		return e
	}
	roots := x509.NewCertPool()
	roots.AddCert(leaf)
	cfg := &tls.Config{RootCAs: roots, ServerName: "codex-mobile.local", MinVersion: tls.VersionTLS13}
	cfg.VerifyConnection = func(state tls.ConnectionState) error {
		if len(state.PeerCertificates) == 0 || !state.PeerCertificates[0].Equal(leaf) {
			return errors.New("unexpected certificate")
		}
		return nil
	}
	transport := &http.Transport{TLSClientConfig: cfg}
	defer transport.CloseIdleConnections()
	client := http.Client{Transport: transport, Timeout: 4 * time.Second, CheckRedirect: func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse }}
	base := "https://" + address
	if public {
		base = "https://codex-mobile.local"
		client.Timeout = 10 * time.Second
		transport.DialContext = func(ctx context.Context, _, _ string) (net.Conn, error) {
			outer := &http.Client{CheckRedirect: client.CheckRedirect}
			header := http.Header{"Authorization": {"Bearer " + relayKey(c.Token, address)}}
			ws, _, err := websocket.Dial(ctx, address, &websocket.DialOptions{HTTPHeader: header, HTTPClient: outer})
			if err != nil {
				return nil, err
			}
			return websocket.NetConn(context.Background(), ws, websocket.MessageBinary), nil
		}
	}
	var res *http.Response
	for n := 0; n < 12; n++ {
		res, e = client.Get(base + "/health")
		if e == nil || public {
			break
		}
		time.Sleep(350 * time.Millisecond)
	}
	if e != nil {
		return e
	}
	data, e := io.ReadAll(io.LimitReader(res.Body, 256))
	res.Body.Close()
	if e != nil || res.StatusCode != 200 || string(data) != expected {
		return fmt.Errorf("unexpected release: %s", data)
	}
	req, e := http.NewRequest("GET", base+"/v1/stream", nil)
	if e != nil {
		return e
	}
	req.Header.Set("Authorization", "Bearer "+c.Token)
	res, e = client.Do(req)
	if e != nil {
		return e
	}
	defer res.Body.Close()
	line, e := bufio.NewReader(res.Body).ReadString('\n')
	var v Snapshot
	if e != nil || res.StatusCode != 200 || json.Unmarshal([]byte(strings.TrimPrefix(line, "data: ")), &v) != nil || v.Projects == nil {
		return errors.New("SSE check failed")
	}
	fmt.Println("HTTPS + SSE OK", address, expected)
	return nil
}
