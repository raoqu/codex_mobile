package main

import (
	"encoding/json"
	"path/filepath"
	"strings"

	"github.com/yuin/goldmark/ast"
	"github.com/yuin/goldmark/text"
)

const visualizationPrefix = "visualize-"
const visualizationLimit = 1 << 20

// Look up only standalone directives in ordinary assistant prose. The separate
// reference namespace prevents links and attachments from becoming scripts.
func visualizationPath(message, ref string) string {
	const marker = "\ue200visualize\ue202"
	if !strings.Contains(message, marker) {
		return ""
	}
	tree := markdown.Parser().Parse(text.NewReader([]byte(message)))
	var path string
	_ = ast.Walk(tree, func(node ast.Node, entering bool) (ast.WalkStatus, error) {
		n, ok := node.(*ast.Text)
		if !entering || !ok || !strings.HasPrefix(message[n.Segment.Start:], marker) {
			return ast.WalkContinue, nil
		}
		if _, ok := n.Parent().(*ast.Paragraph); !ok {
			return ast.WalkContinue, nil
		}
		start := n.Segment.Start
		padding := message[strings.LastIndexByte(message[:start], '\n')+1 : start]
		if len(padding) > 3 || strings.Trim(padding, " ") != "" {
			return ast.WalkContinue, nil
		}
		line, _, _ := strings.Cut(message[start+len(marker):], "\n")
		payload, ok := strings.CutSuffix(strings.TrimRight(line, " \t\r"), "\ue201")
		var data map[string]json.RawMessage
		var name string
		if ok && json.Unmarshal([]byte(payload), &data) == nil && json.Unmarshal(data["path"], &name) == nil &&
			filepath.IsAbs(name) && !strings.HasPrefix(name, "//") && !strings.ContainsAny(name, "\x00\r\n\\") &&
			strings.EqualFold(filepath.Ext(name), ".html") && visualizationPrefix+fileHash(name) == ref {
			path = name
			return ast.WalkStop, nil
		}
		return ast.WalkContinue, nil
	})
	return path
}
