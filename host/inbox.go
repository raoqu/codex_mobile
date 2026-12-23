package main

import (
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Optionally poll a trusted private directory. Only enqueue is accepted here.
func (s *Store) collect(dir string) error {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	for _, f := range entries {
		if !strings.HasSuffix(f.Name(), ".json") || !f.Type().IsRegular() {
			continue
		}
		path := filepath.Join(dir, f.Name())
		info, err := f.Info()
		if err != nil {
			return err
		}
		var a Action
		suffix := ".rejected"
		if info.Size() <= 128<<10 {
			data, e := os.ReadFile(path)
			if e != nil {
				return e
			}
			if json.Unmarshal(data, &a) == nil && a.ID != "" {
				a.Op = "enqueue"
				if _, e = s.act(s.ctx, a); e == nil {
					suffix = ".accepted"
				}
			}
		}
		// Leave an audit record without overwriting receipts or modifying input content.
		if err = os.Rename(path, fmt.Sprintf("%s.%s%s", path, uid(), suffix)); err != nil {
			return err
		}
	}
	return nil
}
func (s *Store) watchInbox(dir string) {
	ticker := time.NewTicker(5 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-s.ctx.Done():
			return
		case <-ticker.C:
			if e := s.collect(dir); e != nil {
				log.Print("inbox: ", e)
			}
		}
	}
}
