package liveswitch

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"maps"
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
	if st == nil || o.Window == nil || o.EarlyGoLive == nil || o.MustAllow == nil || o.Rules == nil {
		return nil, errors.New("liveswitch: want a store, a window reader, an early go-live reader, a must-allow check and a rules reader")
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

// Deciding reports a slice's switch state and whether the slice decides
// live for a session of program, and an error when the state cannot be read
// or is none it knows.
func (m *Mechanism) Deciding(ctx context.Context, slice, program string) (string, bool, error) {
	s, err := m.slice(slice)
	if err != nil {
		return "", false, err
	}
	state, err := m.st.SwitchState(ctx, s.Name)
	if err != nil {
		return "", false, err
	}
	switch state {
	case store.SwitchOn:
		return state, true, nil
	case store.SwitchProgram:
		return state, s.Program != "" && program == s.Program, nil
	case store.SwitchOff:
		return state, false, nil
	}
	return "", false, fmt.Errorf("liveswitch: slice %s has the unknown state %q", s.Name, state)
}

// Live reports whether a slice decides live for a session of program. A
// switch that cannot be read is off: the path the slice replaces still runs.
func (m *Mechanism) Live(ctx context.Context, slice, program string) bool {
	_, live, err := m.Deciding(ctx, slice, program)
	return err == nil && live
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

// version names the slice's check as its shadow record judges it.
func (s Slice) version(rules string) string {
	v := "code " + s.Code
	if rules != "" {
		v += "; rules " + rules
	}
	return v
}

// tested is the version of the slice's check a turn tests: the slice's own
// code with the rules it reads now, judged being what the must-allow check
// just judged. A slice whose version cannot be told has none.
func (m *Mechanism) tested(ctx context.Context, s Slice, judged string) (string, error) {
	if s.Code == "" {
		return "", errors.New("no version of its check is known, since it is registered with no digest of its own code")
	}
	rules, err := m.opts.Rules(ctx, s.Name, judged)
	if err != nil {
		return "", fmt.Errorf("the version of its check cannot be told: %w", err)
	}
	return s.version(rules), nil
}

// matches is nil when the version recorded for a slice is the one tested.
func matches(recorded, tested string) error {
	switch recorded {
	case tested:
		return nil
	case "":
		return errors.New("no version of its check is recorded, so none was tested")
	}
	return fmt.Errorf("the check recorded for it (%s) is not the one just tested (%s)", recorded, tested)
}

// Current reports whether the version recorded for the slice is this build's
// own, reading rules as Rebase does. It writes nothing. A slice with no digest
// of its own code has no version, so it is never current.
func (m *Mechanism) Current(ctx context.Context, slice, rules string) (bool, error) {
	s, err := m.slice(slice)
	if err != nil {
		return false, err
	}
	v, err := m.st.SwitchVersion(ctx, s.Name)
	return err == nil && s.Code != "" && v == s.version(rules), err
}

// Rebase records the version of the slice's check its shadow record judges:
// the digest of the slice's own code with rules, the digest of the rules the
// check reads, empty for a slice that reads none. The executable's build is
// no part of it, so a release that changes neither is the same check. The
// first version is recorded as it is. A different one is a changed
// check, which drops back to shadow until its window closes again: a live
// switch turns off, logged and reported, and an open clean window ends,
// logged, a new one opening with the next input. An unclean window and a
// switch the operator turned off stay as they are.
func (m *Mechanism) Rebase(ctx context.Context, slice, rules string) error {
	s, err := m.slice(slice)
	if err != nil {
		return err
	}
	if s.Code == "" {
		return fmt.Errorf("liveswitch: slice %s is registered with no digest of its own code", s.Name)
	}
	version := s.version(rules)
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

// Evaluate is the core's own turn over the slices named, in the order named,
// or over every registered slice in name order when none is: it turns on
// every switch whose window has closed clean with the must-allow check
// passing and whose recorded check is the version tested this turn, raises
// every window still open at twice its length, and says why each other switch
// stays as it is. It reads only the judged slices' window settings, and a setting it cannot read holds them all. A switch it cannot
// write holds that slice alone: the rest are still judged, and the outcome
// comes back with every such failure joined. A busy store or a cancelled turn
// ends the turn there, with what it did so far. A name the mechanism was not
// built with judges nothing.
func (m *Mechanism) Evaluate(ctx context.Context, only ...string) (Outcome, error) {
	names := only
	if len(names) == 0 {
		names = slices.Sorted(maps.Keys(m.slices))
	}
	for _, name := range names {
		if _, err := m.slice(name); err != nil {
			return Outcome{}, err
		}
	}
	lengths := map[string]time.Duration{}
	for _, name := range names {
		key := m.slices[name].windowKey()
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
	judging, mustAllow := m.opts.MustAllow()
	var out Outcome
	var failed []error
	judged := map[string]bool{}
	for _, name := range names {
		if judged[name] {
			continue
		}
		judged[name] = true
		s := m.slices[name]
		var flip *Flip
		var entry *Entry
		var why string
		var version string
		hold := mustAllow
		if hold != nil {
			hold = fmt.Errorf("the must-allow check fails: %w", hold)
		} else {
			version, hold = m.tested(ctx, s, judging)
		}
		err := m.st.UpdateSwitch(ctx, name, nil, func(sw store.Switch, now time.Time) (*store.SwitchWrite, error) {
			var w *store.SwitchWrite
			w, flip, entry, why = advance(s, sw, now, lengths[s.windowKey()], version, hold)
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
		if why != "" {
			out.Waiting = append(out.Waiting, Wait{Slice: name, Why: why})
		}
	}
	return out, errors.Join(failed...)
}

// Idle says why the core's own turn cannot move a switch, whatever its
// window's age, the settings or the must-allow check: it is live everywhere,
// the operator turned it off, or no window is open. A caller need not judge
// such a slice.
func Idle(sw store.Switch) (why string, idle bool) {
	switch {
	case sw.State == store.SwitchOn:
		return "it is already live", true
	case sw.Held:
		return "the operator turned it off, so it waits for the operator's return to its trial", true
	case sw.Window == nil:
		return "no shadow window is open: one opens with its next input", true
	}
	return "", false
}

// advance is what the core does to one switch on its own checks: nothing,
// with why, the next step on, or a raise. It turns a switch on only when
// nothing holds it and the version recorded, read under the write lock, is
// the one tested.
func advance(s Slice, sw store.Switch, now time.Time, length time.Duration, version string, hold error) (*store.SwitchWrite, *Flip, *Entry, string) {
	if why, idle := Idle(sw); idle {
		return nil, nil, nil, why
	}
	w := sw.Window
	opened := "its shadow window, opened " + w.Opened.Format(time.RFC3339) + ","
	unclean := func() string {
		return fmt.Sprintf("%s is unclean (an input differed on %s), and only the operator's return to its trial clears it",
			opened, strings.Join(differences(w), ", "))
	}
	age := now.Sub(w.Opened)
	if age < length {
		if !clean(w) {
			return nil, nil, nil, unclean()
		}
		return nil, nil, nil, fmt.Sprintf("%s closes no earlier than %s", opened, w.Opened.Add(length).Format(time.RFC3339))
	}
	if unseen := unseenTypes(s, w); len(unseen) > 0 {
		types := strings.Join(unseen, ", ")
		// Waiting on the missing types would be in vain on an unclean window.
		also := ""
		if !clean(w) {
			also = fmt.Sprintf("; it is also unclean (an input differed on %s), and only the operator's return to its trial clears that",
				strings.Join(differences(w), ", "))
		}
		switch {
		case w.Raised:
			return nil, nil, nil, fmt.Sprintf("%s is still open past twice its length and was raised on Task %s: it holds no decision from %s%s",
				opened, s.GoLive, types, also)
		case age-length < length:
			return nil, nil, nil, fmt.Sprintf("%s holds no decision yet from %s, and is raised if it still holds none at %s%s",
				opened, types, w.Opened.Add(2*length).Format(time.RFC3339), also)
		}
		e := &Entry{Slice: s.Name, Task: s.GoLive, Text: fmt.Sprintf(
			"the %s slice's shadow window, opened %s, is still open at twice its configured length (%s): it holds no decision from %s",
			s.Name, w.Opened.Format(time.RFC3339), length, types)}
		return &store.SwitchWrite{State: sw.State, Held: sw.Held, Reported: sw.Reported, Raise: true,
			Report: "Awaiting input on Task " + e.Task + ": " + e.Text}, nil, e, ""
	}
	if !clean(w) {
		return nil, nil, nil, unclean()
	}
	if hold == nil {
		hold = matches(sw.Version, version)
	}
	if hold != nil {
		return nil, nil, nil, fmt.Sprintf("its shadow window closed clean, but %v", hold)
	}
	write, flip := turnOn(s, sw, "its shadow window closed clean and the must-allow set passed")
	if write == nil {
		return nil, nil, nil, fmt.Sprintf("it is on for program %s only, and its second step waits for that step's slice report", s.Program)
	}
	return write, flip, nil, ""
}

// differences names each way the window's inputs differed, once.
func differences(w *store.Window) []string {
	var d []string
	for _, t := range w.Tallies {
		if t.Differs != "" && !slices.Contains(d, t.Differs) {
			d = append(d, t.Differs)
		}
	}
	return d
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
// trial. A go-live turns on only the version tested here. Anything else is
// refused and changes nothing; so is an act that would change nothing, and a
// go-live or a return to the trial once another version is recorded than the
// one the record names. A switch off is not held to that, since refusing it
// could leave a live switch on.
func (m *Mechanism) Act(ctx context.Context, r Request) (Flip, error) {
	s, err := m.slice(r.Slice)
	if err != nil {
		return Flip{}, err
	}
	var version string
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
		judged, err := m.opts.MustAllow()
		if err != nil {
			return Flip{}, refused("the must-allow check fails: %v", err)
		}
		if version, err = m.tested(ctx, s, judged); err != nil {
			if ctx.Err() != nil {
				return Flip{}, fmt.Errorf("liveswitch: slice %s: %w", s.Name, ctx.Err())
			}
			return Flip{}, refused("slice %s: %v", s.Name, err)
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
		if r.Act != ActOff && sw.Version != r.Commit {
			return nil, refused("slice %s's recorded check is now %s, not the %s its approval record names", s.Name, sw.Version, r.Commit)
		}
		if r.Act == ActOn {
			if err := matches(sw.Version, version); err != nil {
				return nil, refused("slice %s: %v", s.Name, err)
			}
		}
		w, f, err := operatorAct(s, sw, r)
		if err != nil {
			return nil, err
		}
		flip = *f
		return w, nil
	})
	if errors.Is(err, store.ErrNoApproval) {
		return Flip{}, fmt.Errorf("%w: %w", ErrRefused, err)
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
