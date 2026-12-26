package main

import "errors"

type nativeGoal struct {
	ThreadID, Status, Objective string
	TokensUsed, TimeUsedSeconds int64
}

// The native goal starts and continues its own turns. A completed turn is
// only a checkpoint. Query the authoritative goal before releasing the slot.
func (s *Store) observeGoal(j *Job, thread string, g *nativeGoal) error {
	if g == nil || g.ThreadID != thread || g.Objective != j.Prompt {
		return errors.New("原生目标缺失或内容已变化，请核对原会话")
	}
	s.Lock()
	defer s.Unlock()
	if p := s.plan(j.Plan); p != nil && p.Current == j.Feature {
		if f := p.feature(j.Feature); f != nil && f.Job == j.ID {
			if f.GoalState != g.Status || f.Tokens != g.TokensUsed || f.Seconds != g.TimeUsedSeconds {
				f.GoalState, f.Tokens, f.Seconds = g.Status, g.TokensUsed, g.TimeUsedSeconds
				p.update()
				s.commit()
			}
		}
	}
	return nil
}

func goalEnd(g *nativeGoal) error {
	switch g.Status {
	case "paused":
		return errors.New("目标已暂停")
	case "blocked":
		return errors.New("目标受阻")
	case "usageLimited", "budgetLimited":
		return errors.New("目标额度或预算已用尽")
	case "complete":
		return nil
	default:
		return errors.New("目标状态未知，未启动后续功能")
	}
}
