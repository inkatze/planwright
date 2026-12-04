// Package mustallow holds the must-allow set: recorded false refusals, calls
// the engine or today's guards refused or asked about that should have run.
// Every go-live task runs Check over the engine as built before its live
// switch turns on, and the switch stays off while a case fails.
package mustallow

import (
	"io"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
)

// Case is one recorded false refusal.
type Case struct {
	ID      string
	Sources []string
	Giver   string
	Session string
	Tool    string
	Expect  string
	From    string
	Refusal string
	Input   string
	Call    call.Call
}

// Exclusion is a recorded refusal left out of the set, with its reason.
type Exclusion struct {
	Source string
	Reason string
}

// Load reads the committed set.
func Load() ([]Case, []Exclusion, error) { return nil, nil, nil }

// Parse reads a set from its two tables.
func Parse(cases, excluded string) ([]Case, []Exclusion, error) { return nil, nil, nil }

// Lint refuses text a committed case may not carry.
func Lint(text string) error { return nil }

// Engine is what the check judges.
type Engine interface {
	Decide(*call.Session, call.Call) engine.Decision
	Verbs() []string
}

// Verdicts of one case.
const (
	Pass        = "pass"
	Refused     = "refused"
	Asked       = "asked"
	MissingVerb = "missing-verb"
	Raised      = "raised"
)

// Result is one case's verdict.
type Result struct {
	Case     Case
	Verdict  string
	Decision engine.Decision
}

// Report is one check.
type Report struct{ Results []Result }

// Check judges every case.
func Check(e Engine, cases []Case, never []corpus.Fixture) Report { return Report{} }

// OK reports whether the go-live may proceed.
func (r Report) OK() bool { return false }

// Print writes the report.
func (r Report) Print(w io.Writer) {}

// Refusals lists the refusal entries of a decisions log directory.
func Refusals(kb string, since, until time.Time) ([]string, error) { return nil, nil }

// Uncovered lists the refusals neither a case nor an exclusion names.
func Uncovered(program string, refusals []string, cases []Case, excluded []Exclusion) []string {
	return nil
}
