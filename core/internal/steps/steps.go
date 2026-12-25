// Package steps is the pipeline state machine: a unit's runs, their points
// and each point's steps move only by the verbs here, and a verb refuses any
// move the machine does not define. It decides over a run's state as the
// store holds it and reads no clock: the caller hands every verb the core's
// own reading.
package steps

import (
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/liveswitch"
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
	// KindNone is the kind of a skipped id no catalog entry carries.
	KindNone = "-"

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
// nothing; PostPR is the one a re-fire records under.
const (
	Convergence = "convergence"
	PostPR      = "post-pr"
)

// Slice is the machine's live-switch registration: its results are compared
// with the shell recorder's on the verdict each gives a point's completion.
var Slice = liveswitch.Slice{
	Name:      "step-machine",
	GoLive:    "11.1",
	Kind:      liveswitch.Replaces,
	Fields:    []string{Verdict},
	WindowKey: liveswitch.WindowAfterEngine,
	Package:   "core/internal/steps",
	Code:      Code,
}

// Verdict is the result field the machine's shadow run is judged on.
const Verdict = "verdict"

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

type move struct {
	entity Entity
	from   string
	verb   Verb
}

// moves is the whole machine: a move not listed here does not exist.
var moves = map[move]string{
	{Unit, None, Open}:          Opened,
	{Unit, Opened, Open}:        Opened,
	{Point, None, Resolve}:      Resolved,
	{Point, Resolved, Resolve}:  Resolved,
	{Point, Resolved, Complete}: Completed,
	{Point, Resolved, Halt}:     Halted,
	{Step, Resolved, Begin}:     Begun,
	{Step, Begun, End}:          Ended,
	{Step, Ended, Begin}:        Begun,
	{Step, Resolved, Skip}:      Skipped,
}

// Next is the state a verb moves an entity to.
func Next(e Entity, from string, v Verb) (string, error) {
	to, ok := moves[move{e, from, v}]
	if !ok {
		return "", fmt.Errorf("%w: %s %q, %s", ErrUndefined, e, from, v)
	}
	return to, nil
}

// points is custom-steps' point vocabulary.
var points = []string{
	"pre-implementation", "pre-ci", Convergence, "pre-pr", PostPR, "pre-ready-flip", "pre-spec-ready-flip",
	"spec-drafted", "kickoff-signed-off", "unit-selected", "pre-dispatch", "post-dispatch", "unit-halted",
	"post-merge", "orchestrator-idle",
}

// KnownPoint reports whether p is a point of the vocabulary.
func KnownPoint(p string) bool { return slices.Contains(points, p) }

var stepID = regexp.MustCompile(`^[a-z][a-z0-9-]{0,63}$`)

// KnownStep reports whether id is a step id a record may carry.
func KnownStep(id string) bool { return stepID.MatchString(id) && id != "implementation" }

// KnownKind reports whether k is a step kind.
func KnownKind(k string) bool { return k == KindSkill || k == KindCommand || k == KindPrompt }

// Row is one step a point's resolve returned.
type Row struct {
	Step    string
	Kind    string
	Posture string
}

// check accepts KindNone, which only a skip row carries: an id that resolved
// to no catalog entry, delivered to be recorded skipped.
func (r Row) check() error {
	if !KnownStep(r.Step) || (!KnownKind(r.Kind) && r.Kind != KindNone) || (r.Posture != PostureHalt && r.Posture != PostureContinue) {
		return fmt.Errorf("%w: a resolved step needs a step id, a kind and a posture", ErrUnreadable)
	}
	return nil
}

// Stamps are the core's own readings a step record carries.
type Stamps struct {
	Start     time.Time
	End       time.Time
	StartHead string
}

func refuse(format string, args ...any) error {
	return fmt.Errorf("%w: "+format, append([]any{ErrRefused}, args...)...)
}

// open refuses a run that takes no more moves.
func open(r *store.StepRun) error {
	if r.Origin == store.StepAdopted {
		return refuse("run %s was recorded before the machine decided; open a new run", r.Run)
	}
	return nil
}

func point(r *store.StepRun, name string) *store.StepPoint {
	for i := range r.Points {
		if r.Points[i].Point == name {
			return &r.Points[i]
		}
	}
	return nil
}

func step(p *store.StepPoint, id string) *store.StepState {
	for i := range p.Steps {
		if p.Steps[i].Step == id {
			return &p.Steps[i]
		}
	}
	return nil
}

// ResolvePoint records a point's resolve: the delivery of its steps. It is
// the list or nothing, and a point resolves again only while none of its
// steps has moved.
func ResolvePoint(r *store.StepRun, name string, rows []Row, now time.Time) error {
	if !KnownPoint(name) {
		return fmt.Errorf("%w: %q is no point of the vocabulary", ErrUnreadable, name)
	}
	seen := map[string]bool{}
	for _, row := range rows {
		if err := row.check(); err != nil {
			return err
		}
		if seen[row.Step] {
			return fmt.Errorf("%w: step %s resolved twice at %s", ErrUnreadable, row.Step, name)
		}
		seen[row.Step] = true
	}
	if err := open(r); err != nil {
		return err
	}
	p, state := point(r, name), None
	if p != nil {
		state = p.State
	}
	to, err := Next(Point, state, Resolve)
	if err != nil {
		return err
	}
	if p == nil {
		r.Points = append(r.Points, store.StepPoint{Point: name})
		p = &r.Points[len(r.Points)-1]
	}
	for _, st := range p.Steps {
		if st.State != Resolved {
			return refuse("%s resolves again only before its first step runs, and %s has", name, st.Step)
		}
	}
	p.State, p.Resolved, p.Steps = to, now, nil
	for _, row := range rows {
		p.Steps = append(p.Steps, store.StepState{Step: row.Step, Kind: row.Kind, Posture: row.Posture, State: Resolved})
	}
	return nil
}

// delivered finds a step of a resolved point, refusing a prompt- or
// skill-kind step at any reading not strictly after the point's resolve.
func delivered(r *store.StepRun, name, id string, now time.Time) (*store.StepPoint, *store.StepState, error) {
	if err := open(r); err != nil {
		return nil, nil, err
	}
	p := point(r, name)
	if p == nil {
		return nil, nil, refuse("%s has not resolved in run %s, so none of its steps was delivered", name, r.Run)
	}
	if p.State != Resolved {
		return nil, nil, fmt.Errorf("%w: %s is %s in run %s", ErrUndefined, name, p.State, r.Run)
	}
	st := step(p, id)
	if st == nil {
		return p, nil, nil
	}
	if err := undelivered(p, st, now); err != nil {
		return nil, nil, err
	}
	return p, st, nil
}

// undelivered refuses a prompt- or skill-kind step at a reading not strictly
// after its point's resolve.
func undelivered(p *store.StepPoint, st *store.StepState, now time.Time) error {
	if st.Kind != KindCommand && !now.After(p.Resolved) {
		return refuse("a %s step is recorded only after its delivery, and %s resolved no earlier than now", st.Kind, p.Point)
	}
	return nil
}

// BeginStep starts a pass of a step, stamped with the core's reading and
// the head git holds. A re-fire names the point that declared the step and
// runs under post-pr.
func BeginStep(r *store.StepRun, name, id, refireOf string, now time.Time, head string) error {
	p, st, err := delivered(r, name, id, now)
	if err != nil {
		return err
	}
	if refireOf != "" {
		if st, err = refire(r, p, id, refireOf); err != nil {
			return err
		}
		if err := undelivered(p, st, now); err != nil {
			return err
		}
	}
	if st == nil {
		return refuse("the resolve of %s returned no step %s", name, id)
	}
	if st.Kind == KindNone {
		return refuse("step %s resolved to no catalog entry, so it is only recorded skipped", id)
	}
	to, err := Next(Step, st.State, Begin)
	if err != nil {
		return err
	}
	st.State, st.Started, st.StartHead = to, now, head
	return nil
}

// refire finds the step a re-fire runs, adding it to post-pr's list from the
// point that declared it.
func refire(r *store.StepRun, p *store.StepPoint, id, of string) (*store.StepState, error) {
	if p.Point != PostPR || (of != "pre-ci" && of != "pre-pr") {
		return nil, refuse("a re-fire runs under %s and names pre-ci or pre-pr", PostPR)
	}
	if st := step(p, id); st != nil {
		return st, nil
	}
	declaring := point(r, of)
	if declaring == nil || step(declaring, id) == nil {
		return nil, refuse("the resolve of %s returned no step %s to fire again", of, id)
	}
	from := step(declaring, id)
	p.Steps = append(p.Steps, store.StepState{Step: id, Kind: from.Kind, Posture: from.Posture, State: Resolved})
	return &p.Steps[len(p.Steps)-1], nil
}

// EndStep ends the pass under way with an outcome, and adds the pass's
// record to the run for the caller to give its file.
func EndStep(r *store.StepRun, name, id, outcome string, now time.Time) (Stamps, error) {
	switch outcome {
	case OutcomePassed, OutcomeApplied, OutcomeHalted, OutcomeFailed, OutcomeLimited:
	default:
		return Stamps{}, refuse("a pass ends passed, applied, halted, failed or limited, not %q", outcome)
	}
	_, st, err := delivered(r, name, id, now)
	if err != nil {
		return Stamps{}, err
	}
	if st == nil {
		return Stamps{}, refuse("the resolve of %s returned no step %s", name, id)
	}
	to, err := Next(Step, st.State, End)
	if err != nil {
		return Stamps{}, err
	}
	if now.Before(st.Started) {
		return Stamps{}, refuse("step %s would end before it began", id)
	}
	stamps := Stamps{Start: st.Started, End: now, StartHead: st.StartHead}
	st.State, st.Started, st.StartHead = to, time.Time{}, ""
	r.Records = append(r.Records, store.StepRecord{Point: name, Step: id, Outcome: outcome})
	return stamps, nil
}

// SkipStep records a step's skip as its outcome, and adds the record to the
// run for the caller to give its file.
func SkipStep(r *store.StepRun, name, id string, now time.Time) error {
	_, st, err := delivered(r, name, id, now)
	if err != nil {
		return err
	}
	if st == nil {
		return refuse("the resolve of %s returned no step %s", name, id)
	}
	to, err := Next(Step, st.State, Skip)
	if err != nil {
		return err
	}
	st.State = to
	r.Records = append(r.Records, store.StepRecord{Point: name, Step: id, Outcome: OutcomeSkipped})
	return nil
}

// CompletePoint ends a point and returns the state it ended in, adding the
// completion's record to the run for the caller to give its file. Every
// resolved step needs a record first, up to a step that halted the list; and
// convergence waits for a last pass that applied nothing.
func CompletePoint(r *store.StepRun, name string, now time.Time) (string, error) {
	if err := open(r); err != nil {
		return "", err
	}
	p := point(r, name)
	if p == nil {
		return "", refuse("%s has not resolved in run %s", name, r.Run)
	}
	verb := Complete
	for _, st := range p.Steps {
		if st.State == Begun {
			return "", refuse("step %s of %s has a pass under way", st.Step, name)
		}
		last := lastOutcome(r, name, st.Step)
		if last == "" {
			return "", refuse("step %s of %s has no record", st.Step, name)
		}
		if st.Posture == PostureHalt && (last == OutcomeHalted || last == OutcomeFailed) {
			verb = Halt
			break
		}
	}
	to, err := Next(Point, p.State, verb)
	if err != nil {
		return "", err
	}
	if name == Convergence && lastOutcome(r, name, "") == OutcomeApplied {
		return "", refuse("the last pass at %s applied a change; it completes after a pass that applies nothing", name)
	}
	p.State, p.Ended = to, now
	r.Records = append(r.Records, store.StepRecord{Point: name})
	return to, nil
}

// lastOutcome is the outcome of the newest record of a step at a point, or
// of any step there when id is empty.
func lastOutcome(r *store.StepRun, name, id string) string {
	for _, rec := range slices.Backward(r.Records) {
		if rec.Point == name && rec.Step != "" && (id == "" || rec.Step == id) {
			return rec.Outcome
		}
	}
	return ""
}

// rowFields is how many fields a resolved row carries.
const rowFields = 16

// ParseRows reads the rows a resolve printed for one point. A row that
// parked, asked or refused delivers nothing; output it cannot read whole is
// refused.
func ParseRows(out, name string) ([]Row, error) {
	if out != "" && !strings.HasSuffix(out, "\n") {
		return nil, fmt.Errorf("%w: the resolve's output ends inside a row", ErrUnreadable)
	}
	var rows []Row
	undelivered := false
	for line := range strings.Lines(out) {
		f := strings.Split(strings.TrimSuffix(line, "\n"), "\t")
		if len(f) != rowFields {
			return nil, fmt.Errorf("%w: a resolved row holds %d fields, not %d", ErrUnreadable, len(f), rowFields)
		}
		switch f[0] {
		case "run", "skip":
		case "park", "ask", "refuse":
			undelivered = undelivered || f[2] == name
			continue
		default:
			return nil, fmt.Errorf("%w: a resolved row decides %q", ErrUnreadable, f[0])
		}
		row := Row{Step: f[1], Kind: f[7], Posture: f[9]}
		if row.Posture == "-" {
			row.Posture = PostureHalt
		}
		if row.Kind == KindNone && f[0] != "skip" {
			return nil, fmt.Errorf("%w: a resolved row runs step %s with no kind", ErrUnreadable, row.Step)
		}
		if err := row.check(); err != nil {
			return nil, err
		}
		if f[2] == name {
			rows = append(rows, row)
		}
	}
	if undelivered {
		return nil, fmt.Errorf("%w: %s", ErrNotDelivered, name)
	}
	return rows, nil
}
