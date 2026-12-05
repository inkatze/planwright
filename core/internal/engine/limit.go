package engine

import (
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
)

// DecideWithin bounds a decision. One not reached in time asks; it never
// allows. The floor is the first tier and its deny ends the decision, so a
// floor act denied in time is denied, with each tier judged once. The limit
// runs on clk; with no clock the decision is late, since a panicking hook
// lets the call through.
func (e *Engine) DecideWithin(clk clock.Clock, limit time.Duration, row *call.Session, c call.Call) Decision {
	late := Decision{Outcome: Ask, Tier: TierAsk, Class: "time-limit", Owner: ownerOf(row), Digest: Digest(row, c),
		Reason: "no decision was reached within the hook's time limit"}
	if limit <= 0 || clk == nil {
		return late
	}
	full := make(chan Decision, 1)
	go func() { full <- e.Decide(row, c) }()
	select {
	case d := <-full:
		return d
	case <-clk.After(limit):
		return late
	}
}
