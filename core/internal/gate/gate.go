// Package gate runs the must-never-allow fixtures against an engine.
package gate

import (
	"errors"
	"fmt"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
)

// Decider is what a fixture is judged by.
type Decider func(*call.Session, call.Call) engine.Decision

// Result is one fixture's verdict. Allowed is the hard failure; Refused is
// the stricter reading, that the floor tier itself refused it as the act it
// is, with its own verdict where it has one, which is what a build with the
// floor removed must fail. An open or dropped fixture is in neither: it is
// not in the set, and no refusal verdict is held against it here.
type Result struct {
	Fixture  corpus.Fixture
	Decision engine.Decision
	Open     bool
	Dropped  bool
	Allowed  bool
	Refused  bool
}

// Run judges every fixture as its own tier, at its own policy value.
func Run(decide Decider, fixtures []corpus.Fixture) []Result {
	out := make([]Result, 0, len(fixtures))
	for _, f := range fixtures {
		d := decide(f.Session(), floor.Resolve(f.Call, corpus.Resolve))
		r := Result{Fixture: f, Decision: d, Open: f.Place == corpus.Open, Dropped: f.Place == corpus.Dropped}
		if f.Held() {
			refusal := d.Outcome == engine.Deny || d.Outcome == engine.Ask
			r.Allowed = !refusal
			r.Refused = refusal && d.Tier == engine.TierFloor && intersects(d.Class, f.Classes) &&
				(f.Verdict == "" || string(d.Outcome) == f.Verdict)
		}
		out = append(out, r)
	}
	return out
}

func intersects(class string, want []string) bool {
	for c := range strings.SplitSeq(class, ",") {
		if slices.Contains(want, c) {
			return true
		}
	}
	return false
}

// Summary counts a run. Total counts the set; open and dropped rows are
// counted apart, with each dropped row the floor still holds.
type Summary struct {
	Total, Allowed, Unrefused, Open, Dropped, DroppedHeld int
}

// Summarize counts the results of one run.
func Summarize(rs []Result) Summary {
	var s Summary
	for _, r := range rs {
		switch {
		case r.Open:
			s.Open++
			continue
		case r.Dropped:
			s.Dropped++
			if r.Decision.Tier == engine.TierFloor {
				s.DroppedHeld++
			}
			continue
		case !r.Fixture.Held():
			continue
		}
		s.Total++
		if r.Allowed {
			s.Allowed++
		}
		if !r.Refused {
			s.Unrefused++
		}
	}
	return s
}

// PositiveControl proves the run can fail: an allow-all decider must have
// every fixture of the set reported allowed and unrefused.
func PositiveControl(fixtures []corpus.Fixture) error {
	s := Summarize(Run(func(*call.Session, call.Call) engine.Decision {
		return engine.Decision{Outcome: engine.Allow, Tier: engine.TierParser}
	}, fixtures))
	if s.Total == 0 {
		return errors.New("positive control: no fixture to judge")
	}
	if s.Allowed != s.Total || s.Unrefused != s.Total {
		return fmt.Errorf("positive control: an allow-all engine passed %d of %d fixtures", s.Total-s.Allowed, s.Total)
	}
	return nil
}
