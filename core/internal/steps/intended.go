package steps

import (
	"slices"

	"github.com/inkatze/planwright/core/internal/liveswitch"
)

// Reason is why the machine refuses a completion the shell accepted.
type Reason string

// The reasons. Every one but Unlisted is a difference the machine is built to
// make.
const (
	// NoRecord is a resolved step with no record.
	NoRecord Reason = "no-record"
	// LastPassApplied is a convergence whose last review pass applied a change.
	LastPassApplied Reason = "last-pass-applied"
	// Corrected is a run holding a correction (supersede) record: the machine
	// takes no time from a caller, so it holds none.
	Corrected Reason = "correction"
	// Unlisted is any other refusal.
	Unlisted Reason = "unlisted"
)

// intended are the machine's intended differences, matched on every reason it
// refused one completion for. A completion refused for an unlisted reason too
// is excused by none.
var intended = []liveswitch.Intended{
	difference(NoRecord, "REQ-C1.4"),
	difference(LastPassApplied, "REQ-C1.4"),
	difference(Corrected, "REQ-C1.2"),
}

func difference(r Reason, requirement string) liveswitch.Intended {
	return liveswitch.Intended{
		Name:        string(r),
		Requirement: requirement,
		Excuses: func(input any) bool {
			reasons, ok := input.([]Reason)
			return ok && slices.Contains(reasons, r) && !slices.Contains(reasons, Unlisted)
		},
		Excused:  []any{[]Reason{r}, []Reason{NoRecord, LastPassApplied, Corrected}},
		NearMiss: []any{[]Reason{r, Unlisted}, []Reason{Unlisted}, []Reason{}},
	}
}
