// Package reviewloop decides a review loop's passes: which files a pass
// reviews and under which lens sets, when the project's gates run, and when
// the loop ends. It holds no state of its own; its caller keeps the Loop.
package reviewloop

import (
	"errors"
	"time"

	"github.com/inkatze/planwright/core/internal/liveswitch"
)

// The lens sets doctrine/artifact-lenses.md names, by artifact class.
const (
	ClassCode = "code"
	ClassSpec = "spec"
)

// How a loop ended by the core's own rule.
const (
	OutcomeConverged = "converged"
	OutcomeCap       = "cap"
	OutcomeBudget    = "budget"
)

// ReplacedCap is the polish skill's own iteration cap, which the replaced
// rule keeps whatever the round-cap setting says.
const ReplacedCap = 10

// The result fields a loop the replaced rule ran is compared on.
const (
	FieldEndHead = "end-head"
	FieldScope   = "scope"
)

// Slice is the review-loop rule's live switch.
var Slice = liveswitch.Slice{
	Name:      "review-loop",
	GoLive:    "14.1",
	Kind:      liveswitch.Replaces,
	Fields:    []string{FieldEndHead, FieldScope},
	WindowKey: liveswitch.WindowAfterEngine,
}

var (
	// ErrRefused is a move the loop's state does not allow.
	ErrRefused = errors.New("the review loop refused")
	// ErrGateFailed is an end asked for on the head its gate failed at.
	ErrGateFailed = errors.New("the gate failed at this head")
)

// Config is the new rule's limits.
type Config struct {
	Cap    int
	Budget time.Duration
}

// GateRun is one run of the project's gates.
type GateRun struct {
	Head  string    `json:"head"`
	Exit  int       `json:"exit"`
	Began time.Time `json:"began"`
	Ended time.Time `json:"ended"`
}

// Pass is one review pass.
type Pass struct {
	StartHead string    `json:"start_head"`
	EndHead   string    `json:"end_head,omitempty"`
	Began     time.Time `json:"began"`
	Ended     time.Time `json:"ended,omitzero"`
	// Files and Classes are what the pass reviews.
	Files   []string `json:"files"`
	Classes []string `json:"classes"`
	// New is the count of new dispositions the session reported, which the
	// replaced rule converges on; Changed the files the pass's commits touched.
	New     int       `json:"new"`
	Changed []string  `json:"changed"`
	Gates   []GateRun `json:"gates,omitempty"`
}

// Loop is one review loop. Live says which rule decides it, fixed at its
// start: the new rule, or the polish skill's that it replaces.
type Loop struct {
	Base    string    `json:"base"`
	Gate    string    `json:"gate,omitempty"`
	Live    bool      `json:"live"`
	Started time.Time `json:"started"`
	Passes  []Pass    `json:"passes"`
	Outcome string    `json:"outcome,omitempty"`
	Ended   time.Time `json:"ended,omitzero"`
}

// Decision is what Begin decided: a pass to run, or the loop's end.
type Decision struct {
	Stop    bool
	Outcome string
	Pass    int
	Files   []string
	Classes []string
}

// Action is what ending the pass under way takes next.
type Action int

const (
	// Close ends the pass.
	Close Action = iota
	// RunGates runs the project's gates first.
	RunGates
)

// Classes is the lens sets a review of files takes.
func Classes(files []string) []string { return nil }

// Scope is the range whose changed files the next pass reviews.
func Scope(l *Loop, head string) (from, to string) { return "", "" }

// Begin decides the next pass at head, files being the diff of Scope's range.
func Begin(l *Loop, cfg Config, now time.Time, head string, files []string) (Decision, error) {
	return Decision{}, ErrRefused
}

// Next says what ending the pass under way at head takes.
func Next(l *Loop, head string) (Action, error) { return Close, ErrRefused }

// RecordGate adds a gate run to the pass under way.
func RecordGate(l *Loop, g GateRun) error { return ErrRefused }

// End closes the pass under way at head.
func End(l *Loop, now time.Time, head string, newFound int, changed []string) error {
	return ErrRefused
}

// Finish ends the loop on the skill's own stop.
func Finish(l *Loop, now time.Time, head, outcome string) error { return ErrRefused }

// Shadow judges a loop the replaced rule ran against the new rule.
func Shadow(l Loop, cfg Config) (differs string, judged bool) { return "", false }
