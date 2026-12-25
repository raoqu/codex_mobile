package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"time"
)

type rpcError struct {
	Code    int
	Message string
}

// Keep upstream messages (including account details) out of logs and snapshots.
func (e *rpcError) Error() string { return fmt.Sprintf("Codex RPC error %d", e.Code) }

// One request without a thread session. The caller supplies a deadline.
func appServerCall(parent context.Context, bin, home, dir, method string, params object) (json.RawMessage, error) {
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, "app-server", "--listen", "stdio://")
	cmd.Dir = dir
	if home != "" {
		cmd.Env = append(os.Environ(), "CODEX_HOME="+home)
	}
	in, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	// A CLI wrapper can leave its child's stdout open after the parent exits.
	stop := context.AfterFunc(ctx, func() { out.Close() })
	defer func() {
		in.Close()
		timer := time.AfterFunc(2*time.Second, cancel)
		defer timer.Stop()
		cmd.Wait()
		stop()
	}()
	enc, dec := json.NewEncoder(in), json.NewDecoder(out)
	call := func(id int, name string, p object) (json.RawMessage, error) {
		if err := enc.Encode(object{"id": id, "method": name, "params": p}); err != nil {
			return nil, err
		}
		for {
			var m struct {
				ID     *int
				Method string
				Result json.RawMessage
				Error  *rpcError
			}
			if err := dec.Decode(&m); err != nil {
				return nil, err
			}
			if m.ID == nil && m.Method != "" {
				continue
			}
			if m.ID == nil || *m.ID != id || m.Method != "" {
				return nil, errors.New("unexpected Codex RPC response")
			}
			if m.Error != nil {
				return nil, m.Error
			}
			if len(m.Result) == 0 || m.Result[0] != '{' {
				return nil, errors.New("missing Codex RPC result")
			}
			return m.Result, nil
		}
	}
	if _, err := call(1, "initialize", initializeParams(false)); err != nil {
		return nil, err
	}
	if err := enc.Encode(object{"method": "initialized", "params": object{}}); err != nil {
		return nil, err
	}
	return call(2, method, params)
}
