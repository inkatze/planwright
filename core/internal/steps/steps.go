// Package steps is the pipeline state machine: a unit's runs, their points
// and each point's steps move only by the verbs here, and a verb refuses any
// move the machine does not define. It decides over a run's state as the
// store holds it and reads no clock: the caller hands every verb the core's
// own reading.
package steps

import (
	"errors"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

// Entity is a kind of thing the machine holds a state for.
type Entity string

// The machine's entities.
const (
	Unit  Entity = "unit"
	Point Entity = "point"
	Step  Entity = "step"
)

// Verb is a move of the machine.
type Verb string

// The machine's verbs.
const (
	Open     Verb = "open"
	Resolve  Verb = "resolve"
	Begin    Verb = "begin"
	End      Verb = "end"
	Skip     Verb = "skip"
	Complete Verb = "complete"
	Halt     Verb = "halt"
)

// The states. None is an entity the machine has not seen.
const (
	None      = ""
	Opened    = "open"
	Resolved  = "resolved"
	Completed = "completed"
	Halted    = "halted"
	Begun     = "begun"
	Ended     = "ended"
	Skipped   = "skipped"
)

// The step kinds, and the postures a resolved step carries.
const (
	KindSkill   = "skill"
	KindCommand = "command"
	KindPrompt  = "prompt"

	PostureHalt     = "halt"
	PostureContinue = "continue"
)

// The outcomes a step record carries.
const (
	OutcomePassed  = "passed"
	OutcomeApplied = "applied"
	OutcomeHalted  = "halted"
	OutcomeFailed  = "failed"
	OutcomeLimited = "limited"
	OutcomeSkipped = "skipped"
)

// Convergence is the point whose completion waits for a pass that applied
// nothing.
const Convergence = "convergence"

var (
	// ErrUndefined is a move the machine does not define.
	ErrUndefined = errors.New("the step machine defines no such move")
	// ErrRefused is a defined move the machine's rules refuse.
	ErrRefused = errors.New("the step machine refused")
	// ErrUnreadable is an input the machine cannot read, which it refuses
	// rather than guess at.
	ErrUnreadable = errors.New("the step machine cannot read its input")
	// ErrNotDelivered is a resolve that runs nothing at its point: a step
	// parked, asked or refused, so no step was delivered.
	ErrNotDelivered = errors.New("the point's resolve delivered no step")
)

var errNotBuilt = errors.New("not built")

// Row is one step a point's resolve returned.
type Row struct {
	Step    string
	Kind    string
	Posture string
}

// Stamps are the core's own readings a step record carries.
type Stamps struct {
	Start     time.Time
	End       time.Time
	StartHead string
}

// Next is the state a verb moves an entity to.
func Next(Entity, string, Verb) (string, error) { return "", errNotBuilt }

// ResolvePoint records a point's resolve: the delivery of its steps.
func ResolvePoint(*store.StepRun, string, []Row, time.Time) error { return errNotBuilt }

// BeginStep starts a pass of a step.
func BeginStep(*store.StepRun, string, string, string, time.Time, string) error {
	return errNotBuilt
}

// EndStep ends the pass under way with an outcome.
func EndStep(*store.StepRun, string, string, string, time.Time) (Stamps, error) {
	return Stamps{}, errNotBuilt
}

// SkipStep records a step's skip as its outcome.
func SkipStep(*store.StepRun, string, string, time.Time) error { return errNotBuilt }

// CompletePoint ends a point and returns the state it ended in.
func CompletePoint(*store.StepRun, string, time.Time) (string, error) { return "", errNotBuilt }

// ParseRows reads the rows a resolve printed for one point.
func ParseRows(string, string) ([]Row, error) { return nil, errNotBuilt }
