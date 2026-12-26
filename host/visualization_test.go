package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func visualMarker(path string) string {
	data, _ := json.Marshal(map[string]string{"title": "视图 \"一\"", "path": path, "mode": "wide"})
	return "\ue200visualize\ue202" + string(data) + "\ue201"
}

func TestVisualizationFiles(t *testing.T) {
	root := t.TempDir()
	s, _ := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	s.Projects = []*Project{{ID: "p", Path: root}}
	s.Chats = []*Chat{{ID: "c", Project: "p"}}
	path := filepath.Join(root, "示意 [1] #20%_a_b.html")
	const content = "<div>diagram</div>"
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
	marker := visualMarker(path)
	j := &Job{ID: "one", Chat: "c", Status: "running", Prompt: marker}
	s.Jobs = []*Job{j}
	check := func(name string, code int) {
		t.Helper()
		w := getFile(s, "c", j.ID, visualizationPrefix+fileHash(name), false)
		if w.Code != code || w.Header().Get("X-Codex-Mobile-Visualize") != "1" || code == 200 && w.Body.String() != content {
			t.Errorf("message %q got %d, want %d", j.Summary, w.Code, code)
		}
	}
	j.Items = []Item{{Kind: "tool", Text: marker}, {Kind: "steer", Text: marker}, {Kind: "image", Text: marker}}
	check(path, 404)
	j.Items = []Item{{Kind: "message", Text: "上文\n" + marker + "\n下文"}}
	check(path, 200)
	if getFile(s, "c", j.ID, fileHash(path), false).Code != 404 {
		t.Fatal("a visualization must not authorize an unrestricted file download")
	}
	j.Items = nil
	j.Summary = visualMarker(path+"2.html") + "\r\n  " + marker + "  \r\n\r\n## 下文"
	check(path, 200)
	check(path+"1.html", 404)
	for _, example := range []string{
		"~~~\n" + marker + "\n~~~", "    " + marker, "文字 " + marker, marker + " text",
		"`\n" + marker + "\n`", "[\n" + marker + "\n](example.org)", "<!--\n" + marker + "\n-->",
		marker[:len(marker)-3], "[普通文件](<" + path + ">)", "\ue200visualize\ue202{}\ue201",
	} {
		j.Summary = example
		check(path, 404)
	}
	if err := os.Symlink(path, filepath.Join(root, "link.html")); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{".hidden.html", "text.txt"} {
		if err := os.WriteFile(filepath.Join(root, name), []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{filepath.Base(path), root + "/link.html", root + "/.hidden.html",
		root + "/text.txt", root + "/nested/../" + filepath.Base(path), "https://example.org" + path, "/" + path} {
		j.Summary = visualMarker(name)
		check(name, 404)
	}
	j.Summary = marker
	if err := os.Truncate(path, visualizationLimit+1); err != nil {
		t.Fatal(err)
	}
	check(path, 413)
}

func TestDesktopVisualization(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, "outputs", "model-relations.html")
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("<svg></svg>"), 0600); err != nil {
		t.Fatal(err)
	}
	s, _ := load(context.Background(), filepath.Join(t.TempDir(), "state"), nil)
	s.Projects = []*Project{{ID: "p", Path: root}}
	s.Chats = []*Chat{{ID: "c", Project: "p", Thread: "thread", Desktop: true}}
	h := testDB(t, t.TempDir(), "history")
	s.desktop = &desktop{history: h}
	sqlExec(t, h, "CREATE TABLE thread_items(thread_id,turn_id,item_id,rollout_ordinal,item_type,item_json)")
	message, _ := json.Marshal(map[string]string{"phase": "final_answer", "text": "## 关系图\n\n\ue200visualize\ue202{\"path\":\"" + path + "\"}\ue201\n\n### 后文"})
	sqlExec(t, h, "INSERT INTO thread_items VALUES('thread','t','a',1,'agentMessage',?)", string(message))
	ref := visualizationPrefix + fileHash(path)
	if w := getFile(s, "c", "desktop-t", ref, false); w.Code != 200 || w.Body.String() != "<svg></svg>" {
		t.Fatal(w.Code, w.Body.String())
	}
	if w := getFile(s, "c", "desktop-other", ref, false); w.Code != 404 {
		t.Fatal("unrelated turn authorized a download")
	}
}
