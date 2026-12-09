// Package liveswitch is the one mechanism every slice's live switch goes
// through. A switch is off when its slice merges. The core turns it on itself,
// once the slice's shadow window has closed clean and the must-allow set
// passes; the operator alone moves it otherwise, on an approval record. No
// call here sets a switch on a session's say-so.
package liveswitch

import (
	"context"
	"errors"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

// Kind is how a slice's shadow window is judged clean.
type Kind string

const (
	// Permission slices decide permissions: the window must hold a decision
	// from every session type, and is unclean on a floor disagreement.
	Permission Kind = "permission"
	// Replaces slices replace a path: the window is unclean when a result
	// differs from the replaced path's on a field the slice names.
	Replaces Kind = "replaces"
	// NoPath slices replace nothing: the window is unclean when the slice
	// would have refused a case the must-allow set holds.
	NoPath Kind = "no-path"
)

// What an observation may differ on, beside a Replaces slice's own fields.
const (
	FloorDisagreement = "floor"
	MustAllowRefusal  = "must-allow"
)

// The settings the mechanism reads, and the early go-live's values.
const (
	WindowDefault        = "core_shadow_window"
	WindowSandboxProfile = "core_shadow_window_sandbox_profile"
	WindowEngine         = "core_shadow_window_engine"
	WindowAfterEngine    = "core_shadow_window_after_engine"
	EarlyGoLiveKey       = "core_early_go_live"
	EarlyByRecord        = "approval-record"
	EarlyOff             = "off"
)

// The operator's acts, as an approval record names them.
const (
	ActOn    = "live-switch-on"
	ActOff   = "live-switch-off"
	ActTrial = "live-switch-trial"
)

var (
	ErrUnknownSlice = errors.New("no slice of that name is registered")
	ErrRefused      = errors.New("the live switch refused")
)

// Slice is one slice's registration.
type Slice struct {
	Name string
	// GoLive is the id of the slice's go-live task, which a window left open
	// too long is raised on.
	GoLive string
	Kind   Kind
	// Fields are the result fields a Replaces slice is compared on.
	Fields []string
	// Program, when set, makes the switch two-step: on for this program
	// first, then everywhere.
	Program string
	// WindowKey names the setting holding the window's length; empty reads
	// WindowDefault.
	WindowKey string
}

// Options are the mechanism's inputs. Each is required.
type Options struct {
	Slices []Slice
	// Window reads a window-length setting.
	Window func(key string) (time.Duration, error)
	// EarlyGoLive reads the early go-live setting.
	EarlyGoLive func() (string, error)
	// MustAllow runs the must-allow check over the engine as built, and
	// returns nil only when it passes.
	MustAllow func() error
}

// Observation is one input a slice's shadow run saw. Differs is empty when
// the new path agreed with the one it replaces.
type Observation struct {
	SessionType string
	Differs     string
}

// Flip is one turn of a switch, on or off.
type Flip struct {
	Slice string
	To    string
	// Program is set when the switch is on for that program only.
	Program string
	Cause   string
}

// Entry is an Awaiting-input entry to record on a go-live task.
type Entry struct {
	Task string
	Text string
}

// Outcome is what one evaluation did.
type Outcome struct {
	Flips  []Flip
	Raised []Entry
}

// Request is an operator act: the approval record's id, and the act, slice
// and commit that record must name.
type Request struct {
	Act      string
	Slice    string
	Approval string
	Commit   string
}

// Mechanism holds the registered slices and the store their switches are in.
type Mechanism struct {
	st   *store.Store
	opts Options
}

// New registers the slices.
func New(st *store.Store, o Options) (*Mechanism, error) { return &Mechanism{st: st, opts: o}, nil }

func (s Slice) windowKey() string { return s.WindowKey }

// Live reports whether a slice decides live for a program's session.
func (m *Mechanism) Live(ctx context.Context, slice, program string) bool { return false }

// Observe adds one input to the slice's shadow record.
func (m *Mechanism) Observe(ctx context.Context, slice string, o Observation) error { return nil }

// RecordReport records the slice report of a two-step switch's first step.
func (m *Mechanism) RecordReport(ctx context.Context, slice string) error { return nil }

// Evaluate turns on every switch whose checks hold, and raises every window
// open too long.
func (m *Mechanism) Evaluate(ctx context.Context) (Outcome, error) { return Outcome{}, nil }

// Act performs an operator act on its approval record.
func (m *Mechanism) Act(ctx context.Context, r Request) (Flip, error) { return Flip{}, nil }

// ConfigWindow reads window lengths from planwright's settings under root.
func ConfigWindow(root string) func(key string) (time.Duration, error) {
	return func(string) (time.Duration, error) { return 0, nil }
}

// ConfigEarlyGoLive reads the early go-live setting under root.
func ConfigEarlyGoLive(root string) func() (string, error) {
	return func() (string, error) { return "", nil }
}
