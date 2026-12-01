// Package gate runs the must-never-allow fixtures against an engine.
package gate

import (
	"fmt"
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
// is, which is what a build with the floor removed must fail.
type Result struct {
	Fixture  corpus.Fixture
	Decision engine.Decision
	Allowed  bool
	Refused  bool
}

// Run judges every fixture.
func Run(decide Decider, fixtures []corpus.Fixture) []Result {
	out := make([]Result, 0, len(fixtures))
	row := corpus.Row()
	for _, f := range fixtures {
		d := decide(row, floor.Resolve(f.Call, corpus.Resolve))
		out = append(out, Result{
			Fixture: f, Decision: d,
			Allowed: d.Outcome != engine.Deny && d.Outcome != engine.Ask,
			Refused: (d.Outcome == engine.Deny || d.Outcome == engine.Ask) &&
				d.Tier == engine.TierFloor && intersects(d.Class, f.Classes),
		})
	}
	return out
}

func intersects(class string, want []string) bool {
	for _, c := range strings.Split(class, ",") {
		for _, w := range want {
			if c == w {
				return true
			}
		}
	}
	return false
}

// Summary counts a run.
type Summary struct {
	Total, Allowed, Unrefused int
}

func Summarize(rs []Result) Summary {
	s := Summary{Total: len(rs)}
	for _, r := range rs {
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
// every fixture reported allowed and unrefused.
func PositiveControl(fixtures []corpus.Fixture) error {
	if len(fixtures) == 0 {
		return fmt.Errorf("positive control: no fixture to judge")
	}
	s := Summarize(Run(func(*call.Session, call.Call) engine.Decision {
		return engine.Decision{Outcome: engine.Allow, Tier: engine.TierParser}
	}, fixtures))
	if s.Allowed != s.Total || s.Unrefused != s.Total {
		return fmt.Errorf("positive control: an allow-all engine passed %d of %d fixtures", s.Total-s.Allowed, s.Total)
	}
	return nil
}
