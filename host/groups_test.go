package main

import (
	"context"
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
)

func TestProjectGroups(t *testing.T) {
	path := filepath.Join(t.TempDir(), "state")
	ctx := context.Background()
	s, _ := load(ctx, path, nil)
	s.Projects = []*Project{{ID: "mac-a", Name: "a", Group: "Codex 项目", Desktop: true, ReadOnly: true}, {ID: "b", Name: "b", Group: "工作"}}
	client := &streamState{known: map[string]string{}, delta: true}
	read := func() Snapshot {
		t.Helper()
		b, _ := s.view(ctx, "", 20, client)
		var v Snapshot
		if err := json.Unmarshal(b, &v); err != nil {
			t.Fatal(err)
		}
		return v
	}
	set := func(id, op, text string) error {
		_, err := s.act(ctx, Action{Op: op, Project: id, Text: text})
		return err
	}
	read()
	for _, v := range []string{"  ", "工作", "a\nb", strings.Repeat("测", 33)} {
		if set("b", "createGroup", v) == nil {
			t.Fatal("invalid group accepted", v)
		}
	}
	if set("missing", "createGroup", "X") == nil || set("b", "assignGroup", "unknown") == nil {
		t.Fatal("invalid target")
	}
	if e := set("mac-a", "createGroup", "  Mobile  "); e != nil {
		t.Fatal(e)
	}
	if set("b", "createGroup", "mobile") == nil {
		t.Fatal("duplicate")
	}
	v := read()
	if v.Reuse || v.Projects[0].Group != "Mobile" || v.Projects[0].SourceGroup != "Codex 项目" || len(v.Groups) != 3 {
		t.Fatalf("bad group response: %+v", v)
	}
	if e := set("b", "assignGroup", "Mobile"); e != nil {
		t.Fatal(e)
	}
	var err error
	s, err = load(ctx, path, nil)
	if err != nil {
		t.Fatal(err)
	}
	s.merge(catalog{projects: []*Project{{ID: "mac-a", Name: "renamed", Group: "置顶项目", Desktop: true}}})
	v = read()
	if len(v.Projects) != 2 || v.Projects[0].Group != "Mobile" || v.Projects[1].Group != "Mobile" || v.Projects[1].Name != "renamed" {
		t.Fatal("lost group on restart or sync")
	}
	if !read().Reuse {
		t.Fatal("expected index reuse")
	}
	if e := set("mac-a", "assignGroup", ""); e != nil {
		t.Fatal(e)
	}
	if e := set("b", "assignGroup", ""); e != nil {
		t.Fatal(e)
	}
	v = read()
	if v.Projects[1].Group != "置顶项目" || v.Projects[0].Group != "工作" || len(v.Groups) != 3 {
		t.Fatal("reset or empty group lost")
	}
}
