package main

import (
	"bufio"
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
)

// Use the installed TLS identity as a trust anchor, independent of the OS's
// Python TLS stack. Never send the bearer token before host verification.
func probe(dir, address, expected string) error {
	if _, _, e := net.SplitHostPort(address); e != nil || strings.ContainsAny(address, "/@?#") {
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
	var res *http.Response
	for n := 0; n < 12; n++ {
		res, e = client.Get(base + "/health")
		if e == nil {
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
