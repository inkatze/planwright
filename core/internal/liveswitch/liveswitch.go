// Package liveswitch is the one mechanism every slice's live switch goes
// through. A switch is off when its slice merges. The core turns it on itself,
// once the slice's shadow window has closed clean, the must-allow set passes
// and the version recorded for its check is the one tested, and back off when the slice's check changes; the operator alone
// moves it otherwise, on an approval record. No call here sets a switch on a
// session's say-so.
package liveswitch

import (
	"context"
	"errors"
	"time"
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
	// ErrUnknownSlice is returned for a slice the mechanism was not built with.
	ErrUnknownSlice = errors.New("no slice of that name is registered")
	// ErrNoSlice is returned for a turn that names no slice.
	ErrNoSlice = errors.New("a turn names the slice it judges")
	// ErrRefused is returned when Act refuses an operator act on its own rules.
	// An unknown slice, a store that is busy or cannot be written, or a
	// cancelled act also leaves the switch unchanged but comes back with its
	// own error.
	ErrRefused = errors.New("the live switch refused")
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
	// Hold, when set, says why nothing turns the switch on: every turn, and
	// every act that would, refuses and names it, and the switch reads as off.
	Hold string
	// Code is the digest of the slice's own package, which that package
	// embeds and exports (package slicecode). A slice with none cannot be
	// rebased and never goes live.
	Code string
}

// Options are the mechanism's inputs. Each is required.
type Options struct {
	Slices []Slice
	// Window reads a window-length setting.
	Window func(ctx context.Context, key string) (time.Duration, error)
	// EarlyGoLive reads the early go-live setting.
	EarlyGoLive func(ctx context.Context) (string, error)
	// MustAllow runs the must-allow check over the engine the hook runs, its
	// routine classes the ones in force. It returns the digest of the classes
	// it judged, which may be empty where no registered slice's rules are those
	// classes, and a nil error only when the check passes.
	MustAllow func() (judged string, err error)
	// Rules gives the digest of the rules a slice's check reads now, as the
	// slice passes it to Rebase; judged is what MustAllow returned this turn.
	Rules func(ctx context.Context, slice, judged string) (string, error)
}

// NoRules is Options.Rules for slices whose checks read none.
func NoRules(context.Context, string, string) (string, error) { return "", nil }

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
	Slice string
	Task  string
	Text  string
}

// Wait is a switch an evaluation judged and left as it was, and why.
type Wait struct {
	Slice string
	Why   string
}

// Outcome is what one evaluation did to the slice it judged: one entry, in one
// of the three lists, or none with the evaluation's error saying why.
type Outcome struct {
	Flips   []Flip
	Raised  []Entry
	Waiting []Wait
}

// Request is an operator act: the approval record's id, and the act, slice
// and commit that record must name.
type Request struct {
	Act      string
	Slice    string
	Approval string
	Commit   string
}
