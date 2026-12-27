// Package admission is the one check a launch passes: the usage hold, the
// host-wide bound on working sessions and the program's landing hold, read
// together and refused with one message that names each input that held.
//
// While its live switch is off the launch script's own two holds decide, and
// this package only compares its readings with theirs.
package admission

import (
	"context"
	"embed"
	"errors"
	"fmt"
	"slices"
	"strings"
	"unicode"

	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/slicecode"
)

//go:embed *
var files embed.FS

// Code is the digest of this package's own files.
var Code = slicecode.Digest(files)

// The inputs, by the names a refusal, an event and the comparison use.
const (
	Usage   = "usage"
	Bound   = "bound"
	Landing = "landing"
)

// Slice is the check's live switch: off when merged. The landing hold
// replaces nothing, so it is not compared.
var Slice = liveswitch.Slice{
	Name:      "launch-check",
	GoLive:    "15.1",
	Kind:      liveswitch.Replaces,
	Fields:    []string{Usage, Bound},
	Intended:  intended,
	WindowKey: liveswitch.WindowAfterEngine,
	Package:   "core/internal/admission",
	Code:      Code,
}

// State is what an input says of a launch.
type State string

// The states. Any other is one the check could not read.
const (
	Off        State = "off"
	Clear      State = "clear"
	Held       State = "held"
	Unreadable State = "unreadable"
)

// Reading is one input as read for a launch.
type Reading struct {
	Input string
	State State
	Why   string
	// Row is the session row that could not be read, where the input is
	// unreadable for one, and Rest what the input reads by the rest: every
	// other row, and what that one still tells.
	Row  string
	Rest State
}

// Ask is the launch asked for.
type Ask struct {
	Program, Name, Kind string
	// Pull is the open pull request the launch works on, and Branch the
	// branch it starts on, each empty when the launch names none.
	Pull, Branch string
	// Repo is the repository Branch is in, owner/name.
	Repo string
	// Launched and Seq place the launch among the registered sessions.
	Launched, Seq int64
	OperatorAsked bool
}

// Verdict is the check's answer.
type Verdict struct {
	Holds []Reading
	// Passed are the holds the operator's ask took the launch past.
	Passed []Reading
	judged bool
	asked  bool
}

// Admitted says whether the launch may start.
func (v Verdict) Admitted() bool { return v.judged && len(v.Holds) == 0 }

// Message is the one refusal, a single line, empty for an admitted launch.
// It offers the operator's ask only where asking would let the launch pass.
func (v Verdict) Message(name string) string {
	if len(v.Holds) == 0 {
		return ""
	}
	offer := !v.asked
	parts := make([]string, 0, len(v.Holds))
	for _, r := range v.Holds {
		if r.State != Held {
			offer = false
			parts = append(parts, r.Input+" could not be read: "+r.Why)
			continue
		}
		parts = append(parts, r.Input+": "+r.Why)
	}
	msg := fmt.Sprintf("refusing to launch %s, held by %s", name, strings.Join(parts, "; "))
	if v.Holds[0].Input == Usage && v.Holds[0].State == Held {
		msg += "; queue it for the usage window's reset with mc-usage.sh enqueue and these same arguments"
	}
	if offer {
		msg += "; pass --operator-asked only when the operator asked for this launch"
	}
	return Printable(msg)
}

// Printable is s with every control character a space.
func Printable(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return ' '
		}
		return r
	}, s)
}

// Check reads the inputs and judges launches.
type Check struct {
	Usage, Bound, Landing func(context.Context, Ask) Reading
	// Record writes the operator-asked pass of a hold before the launch.
	Record func(context.Context, Ask, Reading) error
	// Raise raises the event of an input that could not be read.
	Raise func(context.Context, Ask, Reading) error
}

// heldBy is the inputs that may hold each launch kind. The host's bound and
// the landing hold are for the kinds that do local work.
var heldBy = map[string][]string{
	"worker":          {Usage, Bound, Landing},
	"reviewer":        {Usage, Bound, Landing},
	"ad-hoc":          {Usage, Bound, Landing},
	"tower":           {Usage},
	"orchestrator":    {Usage},
	"mission-control": nil,
}

// Kind says whether kind is a launch kind the check knows.
func Kind(kind string) bool {
	_, ok := heldBy[kind]
	return ok
}

// Read reads every input that may hold the launch, in one order, or of those
// only the ones named.
func (c *Check) Read(ctx context.Context, a Ask, only ...string) ([]Reading, error) {
	by, ok := heldBy[a.Kind]
	if !ok {
		return nil, fmt.Errorf("unknown launch kind %q", a.Kind)
	}
	read := map[string]func(context.Context, Ask) Reading{Usage: c.Usage, Bound: c.Bound, Landing: c.Landing}
	var out []Reading
	for _, input := range by {
		if (input == Landing && a.Pull != "") || (len(only) > 0 && !slices.Contains(only, input)) {
			continue
		}
		r := read[input](ctx, a)
		r.Input = input
		switch r.State {
		case Off, Clear, Held, Unreadable:
		default:
			r = Reading{Input: input, State: Unreadable, Why: fmt.Sprintf("it reads %q, which is no state", r.State)}
		}
		out = append(out, r)
	}
	return out, nil
}

// Admit judges a launch. An input that could not be read holds it whoever
// asked, and is raised as an event; an error beside a verdict is an event that
// could not be raised, and never admits. The operator's ask passes the other
// holds once each pass is recorded, and only when nothing else refuses.
func (c *Check) Admit(ctx context.Context, a Ask) (Verdict, error) {
	readings, err := c.Read(ctx, a)
	if err != nil {
		return Verdict{}, err
	}
	v := Verdict{judged: true, asked: a.OperatorAsked}
	var held []Reading
	var errs []error
	for _, r := range readings {
		switch r.State {
		case Unreadable:
			v.Holds = append(v.Holds, r)
			errs = append(errs, c.Raise(ctx, a, r))
		case Held:
			held = append(held, r)
			if !a.OperatorAsked {
				v.Holds = append(v.Holds, r)
			}
		case Off, Clear:
		}
	}
	if !a.OperatorAsked || len(v.Holds) > 0 {
		return v, errors.Join(errs...)
	}
	for _, r := range held {
		if err := c.Record(ctx, a, r); err != nil {
			r.Why += fmt.Sprintf(" (the operator's pass could not be recorded: %v)", err)
			v.Holds = append(v.Holds, r)
			break
		}
		v.Passed = append(v.Passed, r)
	}
	return v, nil
}
