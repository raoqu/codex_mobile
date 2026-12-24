package main

import (
	"errors"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

// A project has a source group and an optional mobile choice. Desktop refreshes
// can freely replace Project records without overwriting the user's choice.
func (s *Store) groupNames() []string {
	groups := slices.Clone(s.CustomGroups)
	for _, p := range s.Projects {
		if !p.Hidden && p.Group != "" && !slices.Contains(groups, p.Group) {
			groups = append(groups, p.Group)
		}
	}
	return groups
}

func (s *Store) groupProject(p *Project, create bool, name string) error {
	if create {
		if name == "" || utf8.RuneCountInString(name) > 32 || strings.IndexFunc(name, unicode.IsControl) >= 0 {
			return errors.New("分组名称须为 1 至 32 个字符，不能包含换行或控制字符")
		}
		for _, existing := range s.groupNames() {
			if strings.EqualFold(name, existing) {
				return errors.New("已有同名分组，请直接选择该分组")
			}
		}
		s.CustomGroups = append(s.CustomGroups, name)
	} else if name != "" && !slices.Contains(s.groupNames(), name) {
		return errors.New("分组不存在，请重新选择")
	}
	if name == "" || name == p.Group {
		delete(s.GroupChoices, p.ID)
		return nil
	}
	if s.GroupChoices == nil {
		s.GroupChoices = map[string]string{}
	}
	s.GroupChoices[p.ID] = name
	// Keep a destination available even if its last original project disappears.
	if !slices.Contains(s.CustomGroups, name) {
		s.CustomGroups = append(s.CustomGroups, name)
	}
	return nil
}
