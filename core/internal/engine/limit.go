package engine

import (
	"context"
	"errors"

	"github.com/inkatze/planwright/core/internal/call"
)

// DecideContext bounds a decision by ctx's deadline. One not reached before
// ctx is done, or given no deadline to be bounded by, asks; it never allows.
// The floor is the first tier and its deny ends the decision, so a floor act
// denied in time is denied, with each tier judged once.
func (e *Engine) DecideContext(ctx context.Context, row *call.Session, c call.Call) Decision {
	unreached := func(class, reason string) Decision {
		return Decision{Outcome: Ask, Tier: TierAsk, Class: class, Owner: ownerOf(row), Digest: Digest(row, c), Reason: reason}
	}
	late := func() Decision {
		if errors.Is(ctx.Err(), context.Canceled) {
			return unreached("cancelled", "the decision was cancelled before it was reached")
		}
		return unreached("time-limit", "no decision was reached within the hook's time limit")
	}
	if _, ok := ctx.Deadline(); !ok {
		return unreached("time-limit", "the decision was given no time limit to be reached within")
	}
	if ctx.Err() != nil {
		return late()
	}
	full := make(chan Decision, 1)
	go func() { full <- e.Decide(row, c) }()
	select {
	case d := <-full:
		return d
	case <-ctx.Done():
		return late()
	}
}
