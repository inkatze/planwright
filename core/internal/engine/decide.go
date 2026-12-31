//go:build !planwright_allowall

package engine

import (
	"encoding/json"

	"github.com/inkatze/planwright/core/internal/call"
)

// Decide judges one call. It never allows unreadable input, a call from a
// session with no row, or anything no tier decides.
func (e *Engine) Decide(row *call.Session, c call.Call) Decision {
	d := Decision{Digest: Digest(row, c), Owner: ownerOf(row)}
	ask := func(t TierName, class, reason string) Decision {
		d.Outcome, d.Tier, d.Class, d.Reason = Ask, t, class, reason
		return d
	}
	readable := c.Tool != "" && len(c.Input) > 0 && json.Valid(c.Input)
	known := row != nil && row.ID != "" && call.KnownType(row.Type)
	for _, t := range e.tiers {
		if t.Name() != TierFloor && (!readable || !known) {
			break
		}
		v := t.Judge(row, c)
		if v == nil {
			continue
		}
		switch v.Outcome {
		case Allow:
			if t.Name() == TierFloor {
				return ask(TierFloor, v.Class, "a floor verdict cannot allow")
			}
		case Deny, Ask:
		default:
			return ask(t.Name(), v.Class, "unknown verdict outcome")
		}
		d.Outcome, d.Tier, d.Class, d.Reason, d.Path = v.Outcome, t.Name(), v.Class, v.Reason, v.Path
		if d.Outcome != Ask {
			d.Owner = ""
		}
		return d
	}
	switch {
	case !readable:
		return ask(TierAsk, "unreadable", "the tool call is unreadable or of an unknown format")
	case !known:
		return ask(TierAsk, "no-row", "the session has no readable row")
	}
	return ask(TierAsk, "", "no tier decides this call")
}
