package engine

import (
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
)

// DecideWithin bounds a decision. One not reached in time asks; it never
// allows. The floor is the first tier and its deny ends the decision, so a
// floor act denied in time is denied, with each tier judged once. The limit
// runs on clk; a clock that cannot keep it asks before anything is judged,
// since a panicking hook lets the call through.
func (e *Engine) DecideWithin(clk clock.Clock, limit time.Duration, row *call.Session, c call.Call) Decision {
	late := Decision{Outcome: Ask, Tier: TierAsk, Class: "time-limit", Owner: ownerOf(row), Digest: Digest(row, c),
		Reason: "no decision was reached within the hook's time limit"}
	if limit <= 0 {
		return late
	}
	expired := wait(clk, limit)
	if expired == nil {
		late.Reason = "the hook has no working clock to keep its time limit by"
		return late
	}
	full := make(chan Decision, 1)
	go func() { full <- e.Decide(row, c) }()
	select {
	case d := <-full:
		return d
	case <-expired:
		return late
	}
}

// wait starts the limit on clk, returning nil when clk cannot keep one: no
// clock, one that panics (a nil pointer of a clock type is not a nil Clock),
// or one that hands back no wait at all.
func wait(clk clock.Clock, limit time.Duration) (expired <-chan time.Time) {
	if clk == nil {
		return nil
	}
	defer func() {
		if recover() != nil {
			expired = nil
		}
	}()
	return clk.After(limit)
}
