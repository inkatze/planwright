package admission

import (
	"strconv"

	"github.com/inkatze/planwright/core/internal/liveswitch"
)

// Comparison is one launch's readings, the launch script's beside the core's.
type Comparison struct {
	// Differs is the first input the two disagree on, empty where they agree
	// on all, and Script and Core what each read of it.
	Differs string
	Script  State
	Core    Reading
}

// Compare compares the readings the script took. It has no landing hold, so
// that one differs where the core's refuses the launch.
func Compare(script map[string]State, core []Reading) Comparison {
	for _, r := range core {
		s, read := script[r.Input]
		if read && s != r.State || !read && r.Input == Landing && r.refuses() {
			return Comparison{Differs: r.Input, Script: s, Core: r}
		}
	}
	return Comparison{}
}

func (r Reading) refuses() bool { return r.State != Off && r.State != Clear }

// Detail names the session row that could not be read, quoted, for a
// comparison that differs for one.
func (c Comparison) Detail() string {
	if c.Core.Row == "" {
		return ""
	}
	return "the session row " + strconv.Quote(c.Core.Row)
}

// intended are the check's intended differences, matched on a Comparison.
var intended = []liveswitch.Intended{
	{
		// The script counts the sessions without the row, so its bound may let
		// through a launch the host has no room for.
		Name: "session-row", Requirement: "REQ-G1.16",
		Excuses: matching(func(c Comparison) bool {
			return c.Differs == Bound && c.Core.State == Unreadable && c.Core.Row != "" &&
				(c.Script == Clear || c.Script == Held)
		}),
		Excused: []any{rowCase(Clear, "mc-beta-torn"), rowCase(Held, "mc-beta-torn")},
		// The same readings with no row to blame, and a bound only the script
		// reads as off.
		NearMiss: []any{rowCase(Clear, ""), rowCase(Off, "mc-beta-torn")},
	},
	{
		// The trial does not read the landing hold, so this matches nothing
		// until something reads it there.
		Name: "landing-hold", Requirement: "REQ-G1.16",
		Excuses: matching(func(c Comparison) bool {
			return c.Differs == Landing && c.Script == "" && c.Core.refuses()
		}),
		Excused: []any{landingCase(Clear, Held), landingCase(Clear, Unreadable)},
		// The same refusal of a launch the bound differs on as well.
		NearMiss: []any{landingCase(Held, Held)},
	},
}

func matching(excuses func(Comparison) bool) func(any) bool {
	return func(input any) bool {
		c, ok := input.(Comparison)
		return ok && excuses(c)
	}
}

// rowCase is a launch whose bound the core could not read, for the session
// row given, if any.
func rowCase(script State, row string) Comparison {
	return Compare(map[string]State{Usage: Clear, Bound: script},
		[]Reading{{Input: Usage, State: Clear}, {Input: Bound, State: Unreadable, Row: row}})
}

// landingCase is a launch the landing hold refuses, its bound clear to the
// script.
func landingCase(bound, landing State) Comparison {
	return Compare(map[string]State{Usage: Clear, Bound: Clear},
		[]Reading{{Input: Usage, State: Clear}, {Input: Bound, State: bound}, {Input: Landing, State: landing}})
}
