package engine

import (
	"context"

	"github.com/inkatze/planwright/core/internal/call"
)

// DecideContext bounds a decision by ctx. One not reached before ctx is done
// asks; it never allows. The floor is the first tier and its deny ends the
// decision, so a floor act denied in time is denied, with each tier judged
// once.
func (e *Engine) DecideContext(ctx context.Context, row *call.Session, c call.Call) Decision {
	late := Decision{Outcome: Ask, Tier: TierAsk, Class: "time-limit", Owner: ownerOf(row), Digest: Digest(row, c),
		Reason: "no decision was reached within the hook's time limit"}
	if ctx.Err() != nil {
		return late
	}
	full := make(chan Decision, 1)
	go func() { full <- e.Decide(row, c) }()
	select {
	case d := <-full:
		return d
	case <-ctx.Done():
		return late
	}
}
