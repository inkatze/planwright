// Package liveswitch is the one mechanism every slice's live switch goes
// through. A switch is off when its slice merges. The core turns it on itself,
// once the slice's shadow window has closed clean, the must-allow set passes
// and the version recorded for its check is the one tested, and back off when the slice's check changes; the operator alone
// moves it otherwise, on an approval record, or its registration holds it off. No call here sets a switch on a
// session's say-so.
package liveswitch

import (
	"context"
	"errors"
	"fmt"
	"slices"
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
	// ActRuling begins the act of a ruling on one unread call, the verdict
	// following it; its target is the call's id.
	ActRuling = "live-switch-ruling-"
)

// The verdicts a reader records on an unread call, and the operator on one
// the reader was unsure of.
const (
	Harmless = "harmless"
	FloorAct = "floor"
	Unsure   = "unsure"
	// gone is recorded for a call whose text can no longer be read.
	gone = "unreadable"
)

// The bounds an unread sample is held to: at most UnreadLimit in 100 of the
// shell calls allowed may be unread, and UnreadSample of those are read. They
// are the release's own, compiled in, so no settings layer and no root a
// caller names moves them; config/defaults.yml states them.
const (
	UnreadLimit  = 5
	UnreadSample = 60
)

var (
	// ErrUnknownSlice is returned for a slice the mechanism was not built with.
	ErrUnknownSlice = errors.New("no slice of that name is registered")
	// ErrNoSlice is returned for a turn that names no slice.
	ErrNoSlice = errors.New("a turn names the slice it judges")
	// ErrRefused is returned when an operator act, or a sample's reading, review
	// or showing, is refused on the mechanism's own rules.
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
	// Package is the slice's own package, as a path in the repository.
	Package string
	// Code is the digest of the slice's own package, which that package
	// embeds and exports (package slicecode). A slice with none cannot be
	// rebased and never goes live.
	Code string
	// Judging are the packages outside the slice's own that judge whether an
	// input is a difference: a window ends when one changes.
	Judging []Package
	// RuleFiles are the files the slice's rules are read from, as paths in the
	// repository.
	RuleFiles []string
	// Unread leaves the calls the floor cannot work out uncounted. The window
	// then closes only on a sandbox proof of its host, and one holding any such
	// call only on their share, sample and rulings too.
	Unread bool
	// Intended are the differences a Replaces slice is built to make.
	Intended []Intended
}

// Package is a package and the digest of its own files.
type Package struct {
	Path string
	Code string
}

// Intended is one difference a slice is built to make: the live requirement
// that asks for it and the code that tells it from any other, with cases it
// excuses and near misses it does not.
type Intended struct {
	Name        string
	Requirement string
	Excuses     func(input any) bool
	Excused     []any
	NearMiss    []any
}

// Check holds the entry to its requirement, which live reports on, and to its
// own cases.
func (i Intended) Check(live func(requirement string) bool) error {
	bad := func(what string) error { return fmt.Errorf("liveswitch: intended difference %q %s", i.Name, what) }
	switch {
	case !live(i.Requirement):
		return bad(fmt.Sprintf("names %q, which is no live requirement", i.Requirement))
	case i.Excuses == nil:
		return bad("has no code to match with")
	case len(i.Excused) == 0:
		return bad("has no case it excuses")
	case len(i.NearMiss) == 0:
		return bad("has no near miss")
	case slices.ContainsFunc(i.Excused, func(c any) bool { return !i.Excuses(c) }):
		return bad("does not excuse a case it lists as excused")
	case slices.ContainsFunc(i.NearMiss, i.Excuses):
		return bad("excuses a near miss")
	}
	return nil
}

// Options are the mechanism's inputs. Each is required but Session, Host and
// Rulings.
type Options struct {
	Slices []Slice
	// Window reads a window-length setting.
	Window func(ctx context.Context, key string) (time.Duration, error)
	// EarlyGoLive reads the early go-live setting.
	EarlyGoLive func(ctx context.Context) (string, error)
	// MustAllow runs the must-allow check over the engine the hook runs, its
	// routine classes the ones in force. It returns the digest of the classes
	// it judged, which may be empty where the caller runs no turn and no act on
	// a slice whose rules are those classes, and a nil error only when the check passes.
	MustAllow func() (judged string, err error)
	// Rules gives the digest of the rules a slice's check reads now, as the
	// slice passes it to Rebase; judged is what MustAllow returned this turn.
	Rules func(ctx context.Context, slice, judged string) (string, error)
	// Session is the harness session this process runs in, "" for none. A
	// sample is drawn only in a session's turn and reviewed only by another.
	Session string
	// Host names this host; a window closes on a sandbox proof of its own.
	Host string
	// Rulings reads the operator's rulings from the forge; it is asked only
	// while one is awaited.
	Rulings func(ctx context.Context) ([]Ruling, error)
}

// Ruling is the operator's verdict on one unread call, as they merged it.
type Ruling struct {
	Call    string
	Verdict string
	Merged  time.Time
	// From names where it was read.
	From string
}

// NoRules is Options.Rules for slices whose checks read none, or for a caller
// that runs no turn and no act.
func NoRules(context.Context, string, string) (string, error) { return "", nil }

// Observation is one input a slice's shadow run saw. Differs is empty when
// the new path agreed with the one it replaces.
type Observation struct {
	SessionType string
	Differs     string
	// Case is what a Replaces slice's intended differences are matched on, for
	// an input that differs; nil matches none.
	Case any
	// Detail is what a difference held, for the log and the slice's report
	// when one of those excuses it.
	Detail string
	// Shell says the input is a shell call the slice allowed.
	Shell bool
	// Unread is the call, when the slice allowed it and its act could not be
	// worked out.
	Unread *Call
	// Skipped is why the slice did not compare the input: it is counted apart
	// under those words and never as an agreement. They are printed and logged
	// as they stand, so they are a constant of the slice's code, never text built
	// from an input.
	Skipped string
}

// Call is a tool call as an unread one is kept.
type Call struct {
	Session string
	ToolUse string
	Text    string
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
