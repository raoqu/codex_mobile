package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestWeeklyQuota(t *testing.T) {
	now := time.Unix(1000, 0)
	const week = `{"usedPercent":39,"windowDurationMins":10080,"resetsAt":2000}`
	const short = `{"usedPercent":1,"windowDurationMins":300,"resetsAt":3000}`
	for _, raw := range []string{
		`{"rateLimits":{"primary":` + week + `}}`,
		`{"rateLimits":{"limitId":"codex","secondary":` + week + `}}`,
		`{"rateLimits":{"primary":` + short + `},"rateLimitsByLimitId":{"codex":{"primary":` + short + `,"secondary":` + week + `}}}`,
	} {
		q, err := parseWeeklyQuota([]byte(raw), now)
		if err != nil || q.RemainingPercent != 61 || q.UpdatedAt != 1000 || q.nextUpdate().Unix() != 2000 {
			t.Fatal("expected weekly remainder and early refresh at reset", q, err)
		}
	}
	for _, raw := range []string{
		`{}`, `{"rateLimits":{"primary":` + short + `}}`,
		`{"rateLimits":{"limitId":"other","primary":` + week + `}}`,
		`{"rateLimitsByLimitId":{"other":{"primary":` + week + `}}}`,
		`{"rateLimits":{"primary":{"windowDurationMins":10080,"resetsAt":2000}}}`,
		`{"rateLimits":{"primary":{"usedPercent":0,"resetsAt":2000}}}`,
		`{"rateLimits":{"primary":{"usedPercent":101,"windowDurationMins":10080,"resetsAt":2000}}}`,
		`{"rateLimits":{"primary":{"usedPercent":3,"windowDurationMins":10080,"resetsAt":1000}}}`,
	} {
		if q, err := parseWeeklyQuota([]byte(raw), now); err == nil || q != nil {
			t.Fatal("accepted invalid or unrelated quota", raw)
		}
	}
}

func TestQuotaRefresh(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "weekly-quota.json")
	bin := filepath.Join(dir, "fake")
	t.Setenv("CODEX_BIN", bin)
	t.Setenv("CODEX_HOME", dir)
	program := `#!/usr/bin/env python3
import json, sys, time, pathlib
def receive(method):
    m = json.loads(sys.stdin.readline())
    assert m["method"] == method
    return m.get("id")
print(json.dumps({"id":receive("initialize"),"result":{}}),flush=True)
assert receive("initialized") is None
i = receive("account/rateLimits/read")
print(json.dumps({"method":"account/updated","params":{}}),flush=True)
if pathlib.Path("fail").exists():
    print(json.dumps({"id":i,"error":{"code":-32603,"message":"private"}}),flush=True)
else:
    quota = dict(usedPercent=100,windowDurationMins=10080,resetsAt=int(time.time())+7200)
    print(json.dumps({"id":i,"result":{"rateLimits":{"primary":quota,"planType":"private"}}}),flush=True)
`
	if err := os.WriteFile(bin, []byte(program), 0700); err != nil {
		t.Fatal(err)
	}
	s, err := load(context.Background(), filepath.Join(dir, "state.json"), nil)
	if err != nil {
		t.Fatal(err)
	}
	stream := &streamState{delta: true, known: map[string]string{}}
	_, changed := s.view(s.ctx, "", 20, stream)
	next := s.refreshQuota(path)
	q := cachedQuota(path, time.Now())
	if q == nil || q.RemainingPercent != 0 || *q != *s.quota || next.Sub(time.Unix(q.UpdatedAt, 0)) != time.Hour {
		t.Fatal("missing quota, wrong refresh or cache", q, next)
	}
	if info, err := os.Stat(path); err != nil || info.Mode().Perm() != 0600 {
		t.Fatal("private quota cache expected", info, err)
	}
	select {
	case <-changed:
	default:
		t.Fatal("no SSE update")
	}
	for i := 0; i < 2; i++ {
		if err := os.WriteFile(filepath.Join(dir, "fail"), nil, 0600); err != nil {
			t.Fatal(err)
		}
		retry := time.Until(s.refreshQuota(path))
		after := cachedQuota(path, time.Now())
		if retry > 2*time.Minute || retry < 119*time.Second || after == nil || *after != *q || *s.quota != *q {
			t.Fatal("failed refresh changed cache or retry interval", retry, after)
		}
	}
	data, _ := s.view(s.ctx, "", 20, stream)
	var v Snapshot
	if json.Unmarshal(data, &v) != nil || !v.Reuse || v.WeeklyQuota == nil || *v.WeeklyQuota != *q || v.SyncIssue != "" || strings.Contains(string(data), "private") {
		t.Fatal("wrong delta after refresh", string(data))
	}
	if cachedQuota(path, time.Unix(q.ResetsAt, 0)) != nil || cachedQuota(path, time.Unix(q.UpdatedAt-1, 0)) != nil {
		t.Fatal("reused expired or future quota")
	}
	if err := os.WriteFile(path, []byte(`{"resetsAt":2000,"updatedAt":1000}`), 0600); err != nil || cachedQuota(path, time.Unix(1100, 0)) != nil {
		t.Fatal("cache with missing remainder", err)
	}
}
