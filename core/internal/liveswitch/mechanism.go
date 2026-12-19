package liveswitch

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/store"
)

// Tier is the decision log tier a flip is logged under.
const Tier = "live-switch"

var (
	nameShape  = regexp.MustCompile(`^[a-z][a-z0-9-]*$`)
	fieldShape = regexp.MustCompile(`^[a-z][a-z0-9_-]*$`)
	taskShape  = regexp.MustCompile(`^[0-9]+(\.[0-9]+)?$`)
	keyShape   = regexp.MustCompile(`^[a-z][a-z0-9_]*$`)
)

// Mechanism holds the registered slices and the store their switches are in.
type Mechanism struct {
	st     *store.Store
	opts   Options
	slices map[string]Slice
}

// New registers the slices, refusing the whole registration when any part of
// it cannot be judged.
func New(st *store.Store, o Options) (*Mechanism, error) {
	if st == nil || o.Window == nil || o.EarlyGoLive == nil || o.MustAllow == nil {
		return nil, errors.New("liveswitch: want a store, a window reader, an early go-live reader and a must-allow check")
	}
	m := &Mechanism{st: st, opts: o, slices: map[string]Slice{}}
	for _, s := range o.Slices {
		if err := s.check(); err != nil {
			return nil, err
		}
		if _, dup := m.slices[s.Name]; dup {
			return nil, fmt.Errorf("liveswitch: slice %s is registered twice", s.Name)
		}
		m.slices[s.Name] = s
	}
	return m, nil
}

func (s Slice) check() error {
	bad := func(what string) error { return fmt.Errorf("liveswitch: slice %q: %s", s.Name, what) }
	switch {
	case !nameShape.MatchString(s.Name):
		return bad("the name is malformed")
	case !taskShape.MatchString(s.GoLive):
		return bad("the go-live task is not a task id")
	case s.Program != "" && !nameShape.MatchString(s.Program):
		return bad("the program is malformed")
	case s.WindowKey != "" && !keyShape.MatchString(s.WindowKey):
		return bad("the window setting's name is malformed")
	}
	switch s.Kind {
	case Permission, NoPath:
		if len(s.Fields) > 0 {
			return bad("only a slice replacing a path names fields")
		}
	case Replaces:
		if len(s.Fields) == 0 {
			return bad("a slice replacing a path names the fields it is compared on")
		}
		for _, f := range s.Fields {
			if !fieldShape.MatchString(f) {
				return bad("a field name is malformed")
			}
		}
	default:
		return bad("the kind is unknown")
	}
	return nil
}

func (s Slice) windowKey() string {
	if s.WindowKey == "" {
		return WindowDefault
	}
	return s.WindowKey
}

func (m *Mechanism) slice(name string) (Slice, error) {
	s, ok := m.slices[name]
	if !ok {
		return s, fmt.Errorf("%w: %q", ErrUnknownSlice, name)
	}
	return s, nil
}

// Live reports whether a slice decides live for a session of program. A
// switch that cannot be read is off: the path the slice replaces still runs.
func (m *Mechanism) Live(ctx context.Context, slice, program string) bool {
	s, err := m.slice(slice)
	if err != nil {
		return false
	}
	state, err := m.st.SwitchState(ctx, s.Name)
	if err != nil {
		return false
	}
	return state == store.SwitchOn || state == store.SwitchProgram && s.Program != "" && program == s.Program
}

// Observe adds one input to the slice's shadow record, opening its window
// with the first. It refuses what the slice's window is not judged on.
func (m *Mechanism) Observe(ctx context.Context, slice string, o Observation) error {
	s, err := m.slice(slice)
	if err != nil {
		return err
	}
	differs := []string{""}
	switch s.Kind {
	case Permission:
		differs = append(differs, FloorDisagreement)
	case Replaces:
		differs = append(differs, s.Fields...)
	case NoPath:
		differs = append(differs, MustAllowRefusal)
	}
	switch {
	case !slices.Contains(differs, o.Differs):
		return fmt.Errorf("liveswitch: slice %s is not judged on %q", s.Name, o.Differs)
	case s.Kind == Permission && !call.KnownType(o.SessionType):
		return fmt.Errorf("liveswitch: slice %s needs a known session type, not %q", s.Name, o.SessionType)
	case o.SessionType != "" && !call.KnownType(o.SessionType):
		return fmt.Errorf("liveswitch: %q is not a session type", o.SessionType)
	}
	return m.st.ObserveShadow(ctx, s.Name, o.SessionType, o.Differs)
}

// Rebase records the version of the slice's check its shadow record judges.
// The first version is recorded as it is. A different one is a changed
// check, which drops back to shadow until its window closes again: a live
// switch turns off, logged and reported, and an open clean window ends,
// logged, a new one opening with the next input. An unclean window and a
// switch the operator turned off stay as they are.
func (m *Mechanism) Rebase(ctx context.Context, slice, version string) error {
	s, err := m.slice(slice)
	if err != nil {
		return err
	}
	if version == "" {
		return fmt.Errorf("liveswitch: slice %s: an empty version", s.Name)
	}
	// The common case, a version already recorded, is read without the write
	// lock; a change is decided again under it.
	if cur, err := m.st.SwitchVersion(ctx, s.Name); err == nil && cur == version {
		return nil
	}
	return m.st.UpdateSwitch(ctx, s.Name, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		keep := &store.SwitchWrite{State: sw.State, Held: sw.Held, Reported: sw.Reported, Version: version}
		switch {
		case sw.Version == version:
			return nil, nil
		case sw.Version == "", sw.Held:
			return keep, nil
		case sw.State != store.SwitchOff:
			w, _ := written(store.SwitchOff, false, Flip{Slice: s.Name, To: store.SwitchOff,
				Cause: "its check changed, so it is back in shadow until a new window closes clean"})
			w.EndWindow, w.Version = true, version
			return w, nil
		case sw.Window == nil, !clean(sw.Window):
			// An unclean window stays unclean: only the operator's return
			// to the trial clears it.
			return keep, nil
		}
		keep.EndWindow = true
		text := fmt.Sprintf("slice %s's check changed while in shadow: its window restarts with its next input", s.Name)
		sum := sha256.Sum256([]byte(s.Name + "\x00" + version))
		keep.Log = &store.DecisionEntry{Outcome: store.SwitchOff, Tier: Tier, Class: s.Name, Reason: text,
			Digest: "sha256:" + hex.EncodeToString(sum[:])}
		return keep, nil
	})
}

// RecordReport records the slice report of a two-step switch's first step,
// which its second step waits for.
func (m *Mechanism) RecordReport(ctx context.Context, slice string) error {
	s, err := m.slice(slice)
	if err != nil {
		return err
	}
	return m.st.UpdateSwitch(ctx, s.Name, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		if sw.State != store.SwitchProgram {
			return nil, fmt.Errorf("liveswitch: slice %s has no first step on to report", s.Name)
		}
		return &store.SwitchWrite{State: sw.State, Held: sw.Held, Reported: true}, nil
	})
}

// Evaluate is the core's own turn: it turns on every switch whose window has
// closed clean with the must-allow check passing, and raises every window
// still open at twice its length. A setting it cannot read holds them all. A
// switch it cannot write holds that slice alone: the rest are still judged,
// and the outcome comes back with every such failure joined. A busy store or
// a cancelled turn ends the turn there, with what it did so far.
func (m *Mechanism) Evaluate(ctx context.Context) (Outcome, error) {
	names := make([]string, 0, len(m.slices))
	lengths := map[string]time.Duration{}
	for name, s := range m.slices {
		names = append(names, name)
		key := s.windowKey()
		if _, read := lengths[key]; read {
			continue
		}
		d, err := m.opts.Window(ctx, key)
		if err == nil && d <= 0 {
			err = errors.New("not a positive length")
		}
		if err != nil {
			return Outcome{}, fmt.Errorf("liveswitch: setting %s: %w", key, err)
		}
		lengths[key] = d
	}
	slices.Sort(names)
	mustAllow := m.opts.MustAllow()
	var out Outcome
	var failed []error
	for _, name := range names {
		s := m.slices[name]
		var flip *Flip
		var entry *Entry
		err := m.st.UpdateSwitch(ctx, name, nil, func(sw store.Switch, now time.Time) (*store.SwitchWrite, error) {
			var w *store.SwitchWrite
			w, flip, entry = advance(s, sw, now, lengths[s.windowKey()], mustAllow)
			return w, nil
		})
		if err != nil {
			failed = append(failed, fmt.Errorf("liveswitch: slice %s: %w", name, err))
			// Neither is this slice's own failure: the next would wait out
			// the same lock, or fail on the same cancelled turn.
			if ctx.Err() != nil || errors.Is(err, store.ErrBusy) {
				break
			}
			continue
		}
		if flip != nil {
			out.Flips = append(out.Flips, *flip)
		}
		if entry != nil {
			out.Raised = append(out.Raised, *entry)
		}
	}
	return out, errors.Join(failed...)
}

// advance is what the core does to one switch on its own checks: nothing, the
// next step on, or a raise.
func advance(s Slice, sw store.Switch, now time.Time, length time.Duration, mustAllow error) (*store.SwitchWrite, *Flip, *Entry) {
	w := sw.Window
	if sw.State == store.SwitchOn || sw.Held || w == nil {
		return nil, nil, nil
	}
	age := now.Sub(w.Opened)
	if age < length {
		return nil, nil, nil
	}
	if unseen := unseenTypes(s, w); len(unseen) > 0 {
		if age-length < length || w.Raised {
			return nil, nil, nil
		}
		e := &Entry{Task: s.GoLive, Text: fmt.Sprintf(
			"the %s slice's shadow window, opened %s, is still open at twice its configured length (%s): it holds no decision from %s",
			s.Name, w.Opened.Format(time.RFC3339), length, strings.Join(unseen, ", "))}
		return &store.SwitchWrite{State: sw.State, Held: sw.Held, Reported: sw.Reported, Raise: true,
			Report: "Awaiting input on Task " + e.Task + ": " + e.Text}, nil, e
	}
	if !clean(w) || mustAllow != nil {
		return nil, nil, nil
	}
	write, flip := turnOn(s, sw, "its shadow window closed clean and the must-allow set passed")
	return write, flip, nil
}

// unseenTypes lists the session types a permission slice's window holds no
// decision from. Any other slice's window is open only because it saw an
// input, so it lacks none.
func unseenTypes(s Slice, w *store.Window) []string {
	if s.Kind != Permission {
		return nil
	}
	var unseen []string
	for _, typ := range call.Types() {
		if !slices.ContainsFunc(w.Tallies, func(t store.Tally) bool { return t.SessionType == typ && t.Seen > 0 }) {
			unseen = append(unseen, typ)
		}
	}
	return unseen
}

func clean(w *store.Window) bool {
	return !slices.ContainsFunc(w.Tallies, func(t store.Tally) bool { return t.Differs != "" })
}

// turnOn is a switch's next step on, or nil while a two-step switch's second
// step waits for the first step's slice report.
func turnOn(s Slice, sw store.Switch, cause string) (*store.SwitchWrite, *Flip) {
	next, program := store.SwitchOn, ""
	if s.Program != "" {
		switch {
		case sw.State == store.SwitchOff:
			next, program = store.SwitchProgram, s.Program
		case !sw.Reported:
			return nil, nil
		}
	}
	return written(next, sw.Reported, Flip{Slice: s.Name, To: store.SwitchOn, Program: program, Cause: cause})
}

// written is the write that makes a flip, logged and reported.
func written(state string, reported bool, f Flip) (*store.SwitchWrite, *Flip) {
	scope := ""
	if f.Program != "" {
		scope = " for program " + f.Program + " only"
	}
	text := fmt.Sprintf("live switch %s turned %s%s: %s", f.Slice, f.To, scope, f.Cause)
	sum := sha256.Sum256([]byte(f.Slice + "\x00" + f.To + "\x00" + f.Program))
	return &store.SwitchWrite{State: state, Reported: reported, Report: text, Log: &store.DecisionEntry{
		Outcome: f.To, Tier: Tier, Class: f.Slice, Reason: text, Digest: "sha256:" + hex.EncodeToString(sum[:]),
	}}, &f
}

func refused(format string, args ...any) error {
	return fmt.Errorf("%w: "+format, append([]any{ErrRefused}, args...)...)
}

// Act performs an operator act, and only on an approval record naming that
// act, the slice and the commit: an early go-live (while its setting allows
// one and the must-allow check passes), a switch off, or a return to the
// trial. Anything else is refused and changes nothing; so is an act that
// would change nothing.
func (m *Mechanism) Act(ctx context.Context, r Request) (Flip, error) {
	s, err := m.slice(r.Slice)
	if err != nil {
		return Flip{}, err
	}
	switch r.Act {
	case ActOff, ActTrial:
	case ActOn:
		early, err := m.opts.EarlyGoLive(ctx)
		if err != nil {
			// A read cut short by the turn ending need not carry the turn's
			// error, and is no refusal.
			if ctx.Err() != nil {
				return Flip{}, fmt.Errorf("liveswitch: setting %s: %w", EarlyGoLiveKey, ctx.Err())
			}
			return Flip{}, refused("setting %s: %v", EarlyGoLiveKey, err)
		}
		if early != EarlyByRecord {
			return Flip{}, refused("setting %s is %q, so no slice goes live before its window closes", EarlyGoLiveKey, early)
		}
		if err := m.opts.MustAllow(); err != nil {
			return Flip{}, refused("the must-allow check fails: %v", err)
		}
	default:
		return Flip{}, refused("%q is not an act", r.Act)
	}
	if r.Approval == "" {
		return Flip{}, refused("no approval record is named")
	}
	var flip Flip
	use := &store.ApprovalUse{ID: r.Approval, Act: r.Act, Target: s.Name, Commit: r.Commit}
	err = m.st.UpdateSwitch(ctx, s.Name, use, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		w, f, err := operatorAct(s, sw, r)
		if err != nil {
			return nil, err
		}
		flip = *f
		return w, nil
	})
	if errors.Is(err, store.ErrNoApproval) {
		return Flip{}, refused("%v", err)
	}
	if err != nil {
		return Flip{}, err
	}
	return flip, nil
}

// operatorAct is the write an operator's act makes on a switch.
func operatorAct(s Slice, sw store.Switch, r Request) (*store.SwitchWrite, *Flip, error) {
	switch r.Act {
	case ActOn:
		if sw.State == store.SwitchOn {
			return nil, nil, refused("slice %s is already live", s.Name)
		}
		w, f := turnOn(s, sw, "the operator's early go-live on approval record "+r.Approval)
		if w == nil {
			return nil, nil, refused("slice %s's first step has no slice report recorded", s.Name)
		}
		return w, f, nil
	case ActOff:
		if sw.State == store.SwitchOff && sw.Held {
			return nil, nil, refused("slice %s is already off, where the operator left it", s.Name)
		}
		w, f := written(store.SwitchOff, false, Flip{Slice: s.Name, To: store.SwitchOff,
			Cause: "the operator's switch back on approval record " + r.Approval})
		w.Held, w.EndWindow = true, true
		return w, f, nil
	}
	// An unclean window is the one thing a trial already running has to clear.
	if sw.State == store.SwitchOff && !sw.Held && (sw.Window == nil || clean(sw.Window)) {
		return nil, nil, refused("slice %s is already in its trial, with no unclean window to clear", s.Name)
	}
	w, f := written(store.SwitchOff, false, Flip{Slice: s.Name, To: store.SwitchOff,
		Cause: "the operator's return to its trial on approval record " + r.Approval + ", a new shadow window opening with its next input"})
	w.EndWindow = true
	return w, f, nil
}

// ConfigWindow reads window lengths from planwright's settings under root.
func ConfigWindow(root string) func(ctx context.Context, key string) (time.Duration, error) {
	return func(ctx context.Context, key string) (time.Duration, error) {
		return knobs.Duration(ctx, root, key, "")
	}
}

// ConfigEarlyGoLive reads the early go-live setting under root.
func ConfigEarlyGoLive(root string) func(ctx context.Context) (string, error) {
	return func(ctx context.Context) (string, error) {
		return knobs.Choice(ctx, root, EarlyGoLiveKey, EarlyByRecord, EarlyOff)
	}
}
