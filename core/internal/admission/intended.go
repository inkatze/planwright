package admission

import (
	"context"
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
// that one differs where the core's refuses the launch. An input that a session
// row left unreadable to the core differs whatever the script read.
func Compare(script map[string]State, core []Reading) Comparison {
	for _, r := range core {
		s, read := script[r.Input]
		if read && (s != r.State || r.Row != "") || !read && r.Input == Landing && r.refuses() {
			return Comparison{Differs: r.Input, Script: s, Core: r}
		}
	}
	return Comparison{}
}

// Same says whether two readings of an input say the same, one that a session
// row left unreadable by the rest of the rows.
func (r Reading) Same(o Reading) bool {
	return r.Input == o.Input && r.byTheRest() == o.byTheRest()
}

func (r Reading) byTheRest() State {
	if r.Row != "" {
		return r.Rest
	}
	return r.State
}

// Why CompareSettled compared nothing.
const (
	NoReading  = "one side gave no reading"
	HoldsMoved = "its holds moved while they were read"
)

// CompareSettled compares the readings the script took with the core's own,
// which read takes after them, for the trial. A session or a usage window that
// moved between the two would read as a difference, so one stands only where
// both sides, read again, say what they said before. A launch that could not be
// compared is given with why, beside the error behind it. counted is false for
// one the core reads nothing of, which is no launch of the trial.
func CompareSettled(ctx context.Context, script map[string]State, read func(context.Context) ([]Reading, error),
	scriptAgain func(context.Context) (map[string]State, error),
) (seen liveswitch.Observation, counted bool, err error) {
	apart := func(why string, err error) (liveswitch.Observation, bool, error) {
		return liveswitch.Observation{Skipped: why}, true, err
	}
	core, err := read(ctx)
	if err != nil {
		return apart(NoReading, err)
	}
	if len(core) == 0 {
		return liveswitch.Observation{}, false, nil
	}
	found := Compare(script, core)
	if first := found; first.Differs != "" {
		again, err := scriptAgain(ctx)
		if err != nil {
			return apart(NoReading, err)
		}
		for input := range script {
			if _, said := again[input]; !said {
				return apart(NoReading, nil)
			}
		}
		if core, err = read(ctx); err != nil {
			return apart(NoReading, err)
		}
		found = Compare(again, core)
		if found.Differs != "" && (found.Differs != first.Differs || again[first.Differs] != first.Script || !first.Core.Same(found.Core)) {
			return apart(HoldsMoved, nil)
		}
	}
	return liveswitch.Observation{Differs: found.Differs, Case: found, Detail: found.Detail()}, true, nil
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
		// The core holds a launch where it cannot count every session, and one
		// row it cannot read is enough.
		Name: "session-row", Requirement: "REQ-G1.16",
		Excuses: matching(func(c Comparison) bool {
			return c.Differs == Bound && c.Core.State == Unreadable && c.Core.Row != "" && c.Script == c.Core.Rest
		}),
		Excused: []any{rowCase(Clear, Clear, "mc-beta-torn"), rowCase(Held, Held, "mc-beta-torn")},
		// A bound the two sides read apart by the rest as well, and one with no
		// row to blame.
		NearMiss: []any{rowCase(Held, Clear, "mc-beta-torn"), rowCase(Clear, Held, "mc-beta-torn"), rowCase(Clear, "", "")},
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
// row given, if any, and what it reads by the rest.
func rowCase(script, rest State, row string) Comparison {
	return Compare(map[string]State{Usage: Clear, Bound: script},
		[]Reading{{Input: Usage, State: Clear}, {Input: Bound, State: Unreadable, Row: row, Rest: rest}})
}

// landingCase is a launch the landing hold refuses, its bound clear to the
// script.
func landingCase(bound, landing State) Comparison {
	return Compare(map[string]State{Usage: Clear, Bound: Clear},
		[]Reading{{Input: Usage, State: Clear}, {Input: Bound, State: bound}, {Input: Landing, State: landing}})
}
