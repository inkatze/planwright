//go:build !planwright_nofloor

package engine

import (
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
)

type floorTier struct{ f *floor.Floor }

// FloorTier adapts the floor. A nil floor asks for every call, naming each
// kind of act, rather than passing one.
func FloorTier(f *floor.Floor) Tier { return floorTier{f} }

func (floorTier) Name() TierName { return TierFloor }

func (t floorTier) Judge(row *call.Session, c call.Call) *Verdict {
	hits := t.f.Classify(row, c)
	if len(hits) == 0 {
		return nil
	}
	v := &Verdict{Outcome: Ask}
	var classes []string
	var kinds []floor.Class
	seen := map[floor.Class]bool{}
	for _, h := range hits {
		if h.Certain {
			v.Outcome = Deny
		}
		if !seen[h.Class] {
			seen[h.Class] = true
			classes = append(classes, string(h.Class))
			if h.Class != floor.ClassUnresolved {
				kinds = append(kinds, h.Class)
			}
		}
	}
	v.Class = strings.Join(classes, ",")
	for _, h := range hits {
		if h.Certain || v.Outcome == Ask {
			v.Reason = h.Reason
			break
		}
	}
	if v.Outcome == Ask && len(kinds) > 0 {
		v.Reason += "; it may be " + floor.Describe(kinds)
	}
	return v
}
