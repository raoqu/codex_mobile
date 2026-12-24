package main

import (
	"regexp"
	"strings"
)

// Codex emits literal paths, not URLs. Keep spaces, percent signs and
// fragments as part of the name. Match the same grammar as InlineSyntax.
const citationAttribute = `(?:purpose|line|start|end|startLine|endLine)[ \t]*=[ \t]*(?:"[^"\\\x00-\x1f\x60]*"|[0-9]+)`

var citation = regexp.MustCompile(`^:codex-file-citation\{[ \t]*(?:` + citationAttribute +
	`[ \t]+)*path[ \t]*=[ \t]*"([^"\\\x00-\x1f\x60]+)"(?:[ \t]+` + citationAttribute + `)*[ \t]*\}`)
var citationScheme = regexp.MustCompile(`^[a-zA-Z][a-zA-Z0-9+.\-]*:`)

// Require the marker to begin in visible Markdown text. A name can itself
// contain punctuation that splits it across multiple Markdown text nodes.
func citationPath(message string, start, stop int, ref string) string {
	for start < stop {
		i := strings.Index(message[start:stop], ":codex-file-citation{")
		if i < 0 {
			break
		}
		i += start
		start = i + len(":codex-file-citation{")
		if i > 0 && message[i-1] == '\\' {
			continue
		}
		m := citation.FindStringSubmatchIndex(message[i:])
		if m == nil {
			continue
		}
		start = i + m[1]
		raw := message[i+m[2] : i+m[3]]
		path := lineSuffix.ReplaceAllString(raw, "")
		if path != "" && !strings.HasPrefix(path, "//") && !strings.HasSuffix(path, "/") &&
			!citationScheme.MatchString(path) && fileHash(raw) == ref {
			return path
		}
	}
	return ""
}
