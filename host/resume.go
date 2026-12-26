package main

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"slices"
	"strconv"
	"strings"
)

// Resume hints are scoped to the first frame. Always build the authorized
// window and its order first, even when every job is already on the phone.
type resumeState struct {
	cached map[string]bool
	tail   string
}

type jobAppend struct {
	ID      string `json:"id"`
	Base    string `json:"base"`
	Text    string `json:"text,omitempty"`
	Detail  string `json:"detail,omitempty"`
	Items   []Item `json:"items,omitempty"`
	Summary bool   `json:"summaryFromLast,omitempty"`
}

func newStream(r *http.Request) *streamState {
	query := r.URL.Query()
	c := &streamState{known: map[string]string{}, delta: query.Get("delta") == "1"}
	c.queue = query.Get("queue") == "1" && query.Get("chat") == ""
	if !c.delta || query.Get("resume") != "1" {
		// Queue edits need job versions even on a full, non-resumed stream.
		if c.queue {
			c.resume = &resumeState{}
		}
		return c
	}
	if value := r.Header.Get("X-Codex-Index"); len(value) == 64 {
		if digest, err := hex.DecodeString(value); err == nil {
			copy(c.index[:], digest)
		}
	}
	c.resume = &resumeState{cached: map[string]bool{}}
	if raw := r.Header.Get("X-Codex-Jobs"); len(raw) <= 12<<10 {
		for _, token := range strings.Split(raw, ",") {
			if len(token) < 22 || len(token) > 80 || len(c.resume.cached) >= 500 {
				continue
			}
			c.resume.cached[token] = true
			if strings.Contains(token, ".") {
				c.resume.tail = token
			}
		}
	}
	return c
}

// Hash the actual wire representation (including chat, job ID, attachments,
// retries and projected desktop edits). Only a live job needs a suffix cursor.
func jobVersion(j *Job) string {
	data, _ := json.Marshal(j)
	digest := sha256.Sum256(data)
	token := base64.RawURLEncoding.EncodeToString(digest[:16])
	if n := len(j.Items); n > 0 && (j.Status == "running" || j.Status == "desktop") {
		last := j.Items[n-1]
		token += "." + strconv.Itoa(n) + "." + strconv.Itoa(len(last.Text)) + "." + strconv.Itoa(len(last.Detail))
	}
	return token
}

// Reconstruct the proposed prefix from the current live job. A changed tool
// result, truncation, edit, or different job fails the digest check and is
// sent in full. No previous output needs to be retained on the host.
func appendSince(j *Job, base string) *jobAppend {
	parts := strings.Split(base, ".")
	if len(parts) != 4 {
		return nil
	}
	n, e1 := strconv.Atoi(parts[1])
	text, e2 := strconv.Atoi(parts[2])
	detail, e3 := strconv.Atoi(parts[3])
	if e1 != nil || e2 != nil || e3 != nil || n <= 0 || n > len(j.Items) {
		return nil
	}
	last := j.Items[n-1]
	if text < 0 || text > len(last.Text) || detail < 0 || detail > len(last.Detail) {
		return nil
	}
	prior := *j
	prior.Items = slices.Clone(j.Items[:n])
	prior.Items[n-1].Text = last.Text[:text]
	prior.Items[n-1].Detail = last.Detail[:detail]
	// Desktop progress mirrors the latest message in the summary.
	mirror := n == len(j.Items) && j.Summary != "" && j.Summary == last.Text
	if mirror {
		prior.Summary = last.Text[:text]
	}
	if jobVersion(&prior) != base {
		return nil
	}
	return &jobAppend{ID: j.ID, Base: base, Text: last.Text[text:], Detail: last.Detail[detail:], Items: j.Items[n:], Summary: mirror}
}

func (c *streamState) selectJobs(v *Snapshot) {
	v.Order = make([]string, 0, len(v.Jobs))
	delta := make([]*Job, 0)
	next := make(map[string]string, len(v.Jobs))
	var tail string
	for _, job := range v.Jobs {
		v.Order = append(v.Order, job.ID)
		// Completed mobile jobs are immutable. Desktop projections carry
		// their own content signature. Avoid rehashing history on each tick.
		status := job.Status + job.signature
		// Edits change content without changing the status or queue length.
		if job.waiting() {
			status = jobVersion(job)
		}
		next[job.ID] = status
		live := job.Status == "running" || (c.resume != nil && job.Status == "desktop")
		if !live && c.known[job.ID] == status {
			continue
		}
		if c.resume != nil {
			version := job.signature
			if job.waiting() {
				version = status
			} else if version == "" {
				version = jobVersion(job)
			}
			if live {
				next[job.ID] = version
				tail = version
			}
			if c.resume.cached[version] || c.known[job.ID] == version {
				continue
			}
			if v.Versions == nil {
				v.Versions = make(map[string]string)
			}
			v.Versions[job.ID] = version
			if live && c.resume.tail != "" {
				if patch := appendSince(job, c.resume.tail); patch != nil {
					v.Appends = append(v.Appends, *patch)
					continue
				}
			}
		}
		delta = append(delta, job)
	}
	if c.resume != nil {
		c.resume.cached = nil
		c.resume.tail = tail
	}
	v.Jobs = delta
	c.known = next
}
