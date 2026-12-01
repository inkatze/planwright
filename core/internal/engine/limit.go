package engine

import (
	"time"

	"github.com/inkatze/planwright/core/internal/call"
)

// DecideWithin bounds a decision. One not reached in time asks, or denies when
// the floor had already denied the call; it never allows.
func (e *Engine) DecideWithin(limit time.Duration, row *call.Session, c call.Call) Decision {
	floor := make(chan Decision, 1)
	full := make(chan Decision, 1)
	go func() {
		only := &Engine{}
		for _, t := range e.tiers {
			if t.Name() == TierFloor {
				only.tiers = append(only.tiers, t)
			}
		}
		if d := only.Decide(row, c); d.Outcome == Deny {
			floor <- d
		}
		full <- e.Decide(row, c)
	}()
	late := func() Decision {
		select {
		case d := <-floor:
			return d
		default:
			return Decision{Outcome: Ask, Tier: TierAsk, Class: "time-limit", Owner: ownerOf(row), Digest: Digest(row, c),
				Reason: "no decision was reached within the hook's time limit"}
		}
	}
	if limit <= 0 {
		return late()
	}
	timer := time.NewTimer(limit)
	defer timer.Stop()
	select {
	case d := <-full:
		return d
	case <-timer.C:
		return late()
	}
}
