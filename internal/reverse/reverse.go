// Package reverse joins an outbound Mac WebSocket to one mobile connection.
// Only the first two control messages are text. Application data stays inside
// the end-to-end TLS connection between the phone and the paired Mac.
package reverse

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"sync"
	"time"

	"github.com/coder/websocket"
)

type request struct {
	conn net.Conn
	done chan struct{}
}

// Each pair of provisioned verifiers gets a separate, unbuffered queue.
type Queue chan request

func (q Queue) Client(ctx context.Context, client net.Conn) {
	r := request{client, make(chan struct{})}
	select {
	case q <- r:
		<-r.done
	case <-ctx.Done():
	case <-time.After(5 * time.Second):
	}
}

func message(ctx context.Context, ws *websocket.Conn, want string) error {
	ws.SetReadLimit(64)
	kind, data, err := ws.Read(ctx)
	if err != nil {
		return err
	}
	if kind != websocket.MessageText || string(data) != want {
		return errors.New("unexpected relay handshake")
	}
	return nil
}

func ping(ctx context.Context, ws *websocket.Conn) error {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	return ws.Ping(ctx)
}

func binary(ctx context.Context, ws *websocket.Conn) net.Conn {
	conn := websocket.NetConn(ctx, ws, websocket.MessageBinary)
	ws.SetReadLimit(128 << 10)
	return conn
}

// Host keeps reading while idle, so closed sockets leave the queue and
// WebSocket ping/pong continues to work even behind an idle-timeout proxy.
func (q Queue) Host(ctx context.Context, ws *websocket.Conn) {
	tick := time.NewTicker(20 * time.Second)
	defer tick.Stop()
	ack := make(chan error, 1)
	go func() { ack <- message(ctx, ws, "ok") }()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ack:
			return
		case <-tick.C:
			if ping(ctx, ws) != nil {
				return
			}
		case r := <-q:
			defer close(r.done)
			open, cancel := context.WithTimeout(ctx, 6*time.Second)
			defer cancel()
			if ws.Write(open, websocket.MessageText, []byte("open")) != nil {
				return
			}
			select {
			case err := <-ack:
				if err == nil {
					bridge(ctx, binary(ctx, ws), r.conn)
				}
			case <-open.Done():
			}
			return
		}
	}
}

func bridge(ctx context.Context, a, b net.Conn) {
	done := make(chan struct{}, 2)
	copyTo := func(dst, src net.Conn) {
		_, _ = io.Copy(dst, src)
		done <- struct{}{}
	}
	go copyTo(a, b)
	go copyTo(b, a)
	select {
	case <-ctx.Done():
	case <-time.After(6 * time.Hour):
	case <-done:
	}
	// Both owners close their own sockets on return. Interrupt the other
	// copy even when one end is a quiet, long-lived SSE connection.
	_ = a.SetDeadline(time.Now())
	_ = b.SetDeadline(time.Now())
}

func accept(ctx context.Context, ws *websocket.Conn, local string) (net.Conn, error) {
	tick := time.NewTicker(20 * time.Second)
	defer tick.Stop()
	ready := make(chan error, 1)
	go func() { ready <- message(ctx, ws, "open") }()
	for {
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-tick.C:
			if err := ping(ctx, ws); err != nil {
				return nil, err
			}
		case err := <-ready:
			if err != nil {
				return nil, err
			}
			dial := net.Dialer{Timeout: 4 * time.Second}
			conn, err := dial.DialContext(ctx, "tcp", local)
			if err != nil {
				return nil, err
			}
			reply, cancel := context.WithTimeout(ctx, 4*time.Second)
			defer cancel()
			if err := ws.Write(reply, websocket.MessageText, []byte("ok")); err != nil {
				conn.Close()
				return nil, err
			}
			return conn, nil
		}
	}
}

// Run maintains a standby connection and replenishes it as phones arrive.
// local is always the host's own listener. The server cannot choose a target.
func Run(ctx context.Context, endpoint, proof, local string, client *http.Client, ready chan<- struct{}) {
	options := websocket.DialOptions{
		HTTPClient: client,
		HTTPHeader: http.Header{"Authorization": {"Bearer " + proof}},
	}
	var active sync.WaitGroup
	defer active.Wait()
	slots := make(chan struct{}, 16)
	delay := time.Second
	for ctx.Err() == nil {
		select {
		case slots <- struct{}{}:
		case <-ctx.Done():
			return
		}
		dial, cancel := context.WithTimeout(ctx, 12*time.Second)
		ws, _, err := websocket.Dial(dial, endpoint, &options)
		cancel()
		if err == nil {
			if ready != nil {
				close(ready)
				ready = nil
			}
			start := time.Now()
			conn, err := accept(ctx, ws, local)
			if err == nil {
				delay = time.Second
				active.Add(1)
				go func() {
					defer active.Done()
					defer func() { <-slots }()
					defer ws.CloseNow()
					defer conn.Close()
					bridge(ctx, binary(ctx, ws), conn)
				}()
				continue
			}
			ws.CloseNow()
			if time.Since(start) > time.Minute {
				delay = time.Second
			}
		}
		<-slots
		select {
		case <-ctx.Done():
			return
		case <-time.After(delay):
			delay = min(30*time.Second, delay*2)
		}
	}
}
