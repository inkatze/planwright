//go:build !planwright_nofloor

package engine

import (
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
)

type floorTier struct{ f *floor.Floor }

// FloorTier adapts the floor. A nil floor asks for every call rather than
// passing one.
func FloorTier(f *floor.Floor) Tier { return floorTier{f} }

func (floorTier) Name() TierName { return TierFloor }

func (t floorTier) Judge(row *call.Session, c call.Call) *Verdict {
	if t.f == nil {
		return &Verdict{Outcome: Ask, Class: string(floor.ClassUnresolved), Reason: "the floor could not be loaded"}
	}
	hits := t.f.Classify(row, c)
	if len(hits) == 0 {
		return nil
	}
	v := &Verdict{Outcome: Ask}
	var classes []string
	seen := map[string]bool{}
	for _, h := range hits {
		if h.Certain {
			v.Outcome = Deny
		}
		if !seen[string(h.Class)] {
			seen[string(h.Class)] = true
			classes = append(classes, string(h.Class))
		}
	}
	v.Class = strings.Join(classes, ",")
	for _, h := range hits {
		if h.Certain || v.Outcome == Ask {
			v.Reason = h.Reason
			break
		}
	}
	return v
}
