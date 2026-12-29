package liveswitch

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"path"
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
	for _, p := range s.Judging {
		if p.Path == "" || p.Code == "" {
			return bad("a judging package has no path or no digest")
		}
	}
	for i, d := range s.Intended {
		if !nameShape.MatchString(d.Name) || d.Excuses == nil || slices.ContainsFunc(s.Intended[:i], func(e Intended) bool { return e.Name == d.Name }) {
			return bad("an intended difference is malformed or listed twice")
		}
	}
	switch {
	case s.Unread && s.Kind != Permission:
		return bad("only a slice deciding permissions leaves an unread call uncounted")
	case len(s.Intended) > 0 && s.Kind != Replaces:
		return bad("only a slice replacing a path lists intended differences")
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
	if s.Hold != "" && state != store.SwitchOff {
		// Written off too, so it stays off once the hold is removed; a write
		// that fails is tried again at the next read.
		_ = m.holdOff(ctx, s)
		return store.SwitchOff, false, nil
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

// holdOff turns a held slice's switch off, logged and reported.
func (m *Mechanism) holdOff(ctx context.Context, s Slice) error {
	return m.st.UpdateSwitch(ctx, s.Name, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		if sw.State == store.SwitchOff {
			return nil, nil
		}
		w, _ := written(store.SwitchOff, false, Flip{Slice: s.Name, To: store.SwitchOff, Cause: s.held() + endsUnclean(sw.Window)})
		w.Held, w.EndWindow = sw.Held, true
		return w, nil
	})
}

func (s Slice) held() string { return "its registration holds it off: " + s.Hold }

// DecidingFor is Deciding for a check that reads rules, "" for one that reads
// none: a switch that is on is first held to the check deciding here, so a
// changed one turns it off before it decides anything. A switch that is off is
// only read.
func (m *Mechanism) DecidingFor(ctx context.Context, slice, rules, program string) (string, bool, error) {
	state, live, err := m.Deciding(ctx, slice, program)
	if err != nil || state == store.SwitchOff {
		return state, live, err
	}
	if err := m.Rebase(ctx, slice, rules); err != nil {
		return "", false, err
	}
	return m.Deciding(ctx, slice, program)
}

// Trial adds an input to the slice's shadow record under the check that judged
// it, the version of which is recorded first; an input whose version does not
// reach the switch is not counted.
func (m *Mechanism) Trial(ctx context.Context, slice, rules string, o Observation) error {
	if err := m.Rebase(ctx, slice, rules); err != nil {
		return err
	}
	return m.Observe(ctx, slice, o)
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
	case o.Unread != nil && (!s.Unread || o.Differs != ""):
		return fmt.Errorf("liveswitch: slice %s leaves no such call uncounted", s.Name)
	case o.Skipped != "" && (o.Unread != nil || o.Differs != ""):
		return fmt.Errorf("liveswitch: an input slice %s did not compare has no result", s.Name)
	}
	in := store.Observed{SessionType: o.SessionType, Differs: o.Differs, Shell: o.Shell, Host: m.opts.Host}
	switch {
	case o.Skipped != "":
		in.Uncounted = skipped + o.Skipped
		if err := m.logApart(ctx, s, notCompared(s, o)); err != nil {
			return err
		}
	case o.Unread != nil:
		in.Uncounted, in.Session, in.ToolUse, in.Text = store.Unread, o.Unread.Session, o.Unread.ToolUse, o.Unread.Text
	case o.Differs != "" && o.Case != nil:
		if i := slices.IndexFunc(s.Intended, func(d Intended) bool { return d.Excuses(o.Case) }); i >= 0 {
			in.Differs, in.Uncounted = "", intended+s.Intended[i].Name
			if err := m.logApart(ctx, s, excused(s, s.Intended[i], o)); err != nil {
				return err
			}
		}
	}
	return m.st.ObserveShadow(ctx, s.Name, in)
}

// intended begins the tally of the inputs an intended difference excuses, and
// skipped that of the inputs a slice did not compare.
const (
	intended = "intended "
	skipped  = "not compared, "
)

// logApart logs an input left uncounted, unless the switch takes no record.
func (m *Mechanism) logApart(ctx context.Context, s Slice, e store.DecisionEntry) error {
	sw, err := m.st.ReadSwitch(ctx, s.Name)
	if err != nil || sw.Held || sw.State == store.SwitchOn {
		return err
	}
	return m.st.LogDecision(ctx, e)
}

// notCompared is the log entry of an input the slice did not compare.
func notCompared(s Slice, o Observation) store.DecisionEntry {
	sum := sha256.Sum256([]byte(s.Name + "\x00" + skipped + o.Skipped))
	return store.DecisionEntry{Kind: o.SessionType, Outcome: "skipped", Tier: Tier, Class: s.Name,
		Reason: fmt.Sprintf("an input was not compared in slice %s's trial: %s", s.Name, o.Skipped),
		Digest: "sha256:" + hex.EncodeToString(sum[:]), Uncounted: skipped + o.Skipped}
}

// excused is the log entry of a difference the slice's list excuses.
func excused(s Slice, d Intended, o Observation) store.DecisionEntry {
	reason := fmt.Sprintf("an input that differed on %s is left out of slice %s's differences: %s asks for it", o.Differs, s.Name, d.Requirement)
	sum := sha256.Sum256([]byte(s.Name + "\x00" + d.Name + "\x00" + o.Differs))
	return store.DecisionEntry{Kind: o.SessionType, Outcome: store.Excused, Tier: Tier, Class: s.Name, Reason: reason,
		Digest: "sha256:" + hex.EncodeToString(sum[:]), Uncounted: intended + d.Name, Detail: o.Detail}
}

// version names the slice's check as its shadow record judges it.
func (s Slice) version(rules string) string {
	v := "code " + s.Code
	if rules != "" {
		v += "; rules " + rules
	}
	return v
}

// judging names the code outside the slice's own package that judges its
// differences, each package by its last element; "" when there is none.
func (s Slice) judging() string {
	var parts []string
	for _, p := range s.Judging {
		parts = append(parts, path.Base(p.Path)+" "+p.Code)
	}
	slices.Sort(parts)
	return strings.Join(parts, "; ")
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

// judgedHere is nil when the window was judged by the version and the judging
// code given: a changed check ends a window only with its next input, and until
// then what the old one saw is still open.
func judgedHere(w *store.Window, version, judging string) error {
	if w.Version == version && w.Judging == judging {
		return nil
	}
	return fmt.Errorf("another check judged it, so it ends with its next input: %s", strings.Join(changes(*w, version, judging), " and "))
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

// Rebase records what the slice's shadow record is judged by: its check's
// version, which is the digest of the slice's own code with rules, the digest
// of the rules the check reads, empty for a slice that reads none; and the
// digest of each package that judges its differences from outside. The
// executable's build is no part of either, so a release that changes none of
// them changes nothing here. Otherwise the window ends, open or closed, clean
// or unclean, as it does at the first digest recorded where it held none, and
// a new one opens with the next input unless the slice is live everywhere. A changed version also turns a live
// switch off; changed judging code alone leaves it on. A switch the operator
// turned off stays off. Each ending is logged, and that of an unclean window
// reported.
func (m *Mechanism) Rebase(ctx context.Context, slice, rules string) error {
	s, err := m.slice(slice)
	if err != nil {
		return err
	}
	if s.Code == "" {
		return fmt.Errorf("liveswitch: slice %s is registered with no digest of its own code", s.Name)
	}
	version, judging := s.version(rules), s.judging()
	// The common case, a check already recorded, is read without the write
	// lock; a change is decided again under it.
	if v, j, stale, err := m.st.SwitchCheck(ctx, s.Name); err == nil && v == version && j == judging && !stale {
		return nil
	}
	return m.st.UpdateSwitch(ctx, s.Name, nil, func(sw store.Switch, now time.Time) (*store.SwitchWrite, error) {
		w := sw.Window
		held := store.Window{Version: sw.Version, Judging: sw.Judging}
		if w != nil {
			held = *w
		}
		stale := held.Version != version || held.Judging != judging
		if sw.Version == version && sw.Judging == judging && !stale {
			return nil, nil
		}
		what := strings.Join(changes(held, version, judging), " and ")
		ended := ""
		if w != nil && stale {
			closed := *w
			closed.Ended = now
			ended = describe(closed)
		}
		var write *store.SwitchWrite
		if sw.State != store.SwitchOff && sw.Version != "" && sw.Version != version {
			cause := "its check changed, " + what + ", so it is back in shadow until a new window closes clean"
			if ended != "" && !clean(w) {
				cause += "; its window ended: " + ended
			}
			write, _ = written(store.SwitchOff, false, Flip{Slice: s.Name, To: store.SwitchOff, Cause: cause})
		} else {
			write = &store.SwitchWrite{State: sw.State, Held: sw.Held, Reported: sw.Reported}
			if ended != "" {
				next := "its window restarts with its next input"
				if sw.State == store.SwitchOn {
					next = "none opens while it is live everywhere"
				}
				text := fmt.Sprintf("slice %s's trial changed, %s: %s, and the one it had ended: %s", s.Name, what, next, ended)
				sum := sha256.Sum256([]byte(s.Name + "\x00" + version + "\x00" + judging))
				write.Log = &store.DecisionEntry{Outcome: sw.State, Tier: Tier, Class: s.Name, Reason: text,
					Digest: "sha256:" + hex.EncodeToString(sum[:])}
				if !clean(w) {
					write.Report = text
				}
			}
		}
		write.EndWindow, write.Version, write.Judging = ended != "", version, judging
		return write, nil
	})
}

// RecordReport logs the slice report of a live slice, known by its digest. The
// second step of a two-step switch waits for the first step's.
func (m *Mechanism) RecordReport(ctx context.Context, slice, digest string) error {
	s, err := m.slice(slice)
	if err != nil {
		return err
	}
	return m.st.UpdateSwitch(ctx, s.Name, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		if sw.State == store.SwitchOff || s.Hold != "" {
			return nil, s.notLive()
		}
		text := fmt.Sprintf("slice %s's slice report recorded, with the switch on everywhere", s.Name)
		if sw.State == store.SwitchProgram {
			text = fmt.Sprintf("slice %s's slice report recorded, with the switch on for program %s only", s.Name, s.Program)
		}
		return &store.SwitchWrite{State: sw.State, Held: sw.Held, Reported: sw.Reported || sw.State == store.SwitchProgram,
			Report: text, Log: &store.DecisionEntry{Outcome: sw.State, Tier: Tier, Class: s.Name, Reason: text, Digest: digest}}, nil
	})
}

// Evaluate is the core's own turn over the slice named: it turns the switch on
// when its window has closed clean, the must-allow check passes and its
// recorded check is the version tested this turn, raises a window still open
// at twice its length, and says why it otherwise left the switch as it is. A
// turn naming no slice, or one the mechanism was not built with, judges
// nothing.
func (m *Mechanism) Evaluate(ctx context.Context, name string) (Outcome, error) {
	if name == "" {
		return Outcome{}, fmt.Errorf("liveswitch: %w", ErrNoSlice)
	}
	s, err := m.slice(name)
	if err != nil {
		return Outcome{}, err
	}
	if s.Hold != "" {
		if _, _, err := m.Deciding(ctx, name, ""); err != nil {
			return Outcome{}, fmt.Errorf("liveswitch: slice %s: %w", name, err)
		}
		return Outcome{Waiting: []Wait{{Slice: name, Why: s.held()}}}, nil
	}
	length, err := m.opts.Window(ctx, s.windowKey())
	if err == nil && length <= 0 {
		err = errors.New("not a positive length")
	}
	if err != nil {
		return Outcome{}, fmt.Errorf("liveswitch: setting %s: %w", s.windowKey(), err)
	}
	var version string
	judged, hold := m.opts.MustAllow()
	if hold != nil {
		hold = fmt.Errorf("the must-allow check fails: %w", hold)
	} else {
		version, hold = m.tested(ctx, s, judged)
	}
	t := turn{slice: s, length: length, version: version, hold: hold, session: m.opts.Session, limit: UnreadLimit, sample: UnreadSample}
	if s.Unread {
		if t.unruled, err = m.beforeClose(ctx, &t); err != nil {
			return Outcome{}, fmt.Errorf("liveswitch: slice %s: %w", name, err)
		}
	}
	var flip *Flip
	var entry *Entry
	var why string
	err = m.st.UpdateSwitch(ctx, name, nil, func(sw store.Switch, now time.Time) (*store.SwitchWrite, error) {
		var w *store.SwitchWrite
		t.now = now
		w, flip, entry, why = t.advance(sw)
		return w, nil
	})
	if err != nil {
		return Outcome{}, fmt.Errorf("liveswitch: slice %s: %w", name, err)
	}
	var out Outcome
	switch {
	case flip != nil:
		out.Flips = []Flip{*flip}
	case entry != nil:
		out.Raised = []Entry{*entry}
	default:
		out.Waiting = []Wait{{Slice: name, Why: why}}
	}
	return out, nil
}

// idle says why the core's own turn cannot move a switch, whatever its
// window's age, the settings or the must-allow check: it is live everywhere,
// the operator turned it off, or no window is open.
func idle(sw store.Switch) (why string, is bool) {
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

// turn is one turn over a slice: what it read before it took the write lock,
// and the clock's reading under it.
type turn struct {
	slice   Slice
	now     time.Time
	length  time.Duration
	version string
	// hold is why the switch does not turn on whatever its window holds.
	hold    error
	session string
	// limit and sample are the bounds the unread calls are held to, and
	// proven the host a sandbox proof is recorded for.
	limit, sample int
	proven        string
	// unruled is why the rulings awaited could not be read.
	unruled error
}

// advance is what the core does to one switch on its own checks: nothing,
// with why, the next step on, or a raise. Each says the windows ended since
// the switch was last on everywhere, and why awaited rulings could not be read.
func (t turn) advance(sw store.Switch) (*store.SwitchWrite, *Flip, *Entry, string) {
	w, flip, entry, why := t.judge(sw)
	earlier := endedWindows(sw.Ended)
	if t.unruled != nil {
		earlier += "; the rulings could not be read: " + plain(t.unruled.Error())
	}
	if why != "" {
		why += earlier
	}
	if entry != nil {
		entry.Text += earlier
		w.Report = "Awaiting input on Task " + entry.Task + ": " + entry.Text
	}
	if t.slice.Unread && t.session != "" && sw.Window != nil {
		if w == nil {
			w = &store.SwitchWrite{State: sw.State, Held: sw.Held, Reported: sw.Reported}
		}
		w.Turn = t.session
	}
	return w, flip, entry, why
}

// judge turns the switch on only when nothing holds it and the version
// recorded and the window's own check, read under the write lock, are the ones
// tested.
func (t turn) judge(sw store.Switch) (*store.SwitchWrite, *Flip, *Entry, string) {
	if why, is := idle(sw); is {
		return nil, nil, nil, why
	}
	s, w := t.slice, sw.Window
	opened := "its shadow window, opened " + w.Opened.Format(time.RFC3339) + ","
	raise := func(write *store.SwitchWrite, why string) (*store.SwitchWrite, *Flip, *Entry, string) {
		write.Raise = true
		return write, nil, &Entry{Slice: s.Name, Task: s.GoLive, Text: fmt.Sprintf(
			"the %s slice's shadow window, opened %s, is still open at twice its configured length (%s): it %s",
			s.Name, w.Opened.Format(time.RFC3339), t.length, why)}, ""
	}
	unclean := fmt.Sprintf("unclean (an input differed on %s), and only a changed check or the operator's return to its trial clears",
		strings.Join(differences(w), ", "))
	age := t.now.Sub(w.Opened)
	if age < t.length {
		if !clean(w) {
			return nil, nil, nil, opened + " is " + unclean + " it"
		}
		return nil, nil, nil, fmt.Sprintf("%s closes no earlier than %s", opened, w.Opened.Add(t.length).Format(time.RFC3339))
	}
	if missing, from := lacks(s, w); missing != "" {
		// Waiting on what is missing would be in vain on an unclean window.
		also := ""
		if !clean(w) {
			also = "; it is also " + unclean + " that"
		}
		switch {
		case w.Raised:
			return nil, nil, nil, fmt.Sprintf("%s is still open past twice its length and was raised on Task %s: it holds %s%s%s",
				opened, s.GoLive, missing, from, also)
		case age-t.length < t.length:
			return nil, nil, nil, fmt.Sprintf("%s holds %s yet%s, and is raised if it still holds none at %s%s",
				opened, missing, from, w.Opened.Add(2*t.length).Format(time.RFC3339), also)
		}
		return raise(kept(sw), "holds "+missing+from+also)
	}
	if !clean(w) {
		return nil, nil, nil, opened + " is " + unclean + " it"
	}
	hold := t.hold
	if hold == nil {
		hold = matches(sw.Version, t.version)
	}
	if hold == nil {
		hold = judgedHere(w, t.version, s.judging())
	}
	if hold != nil {
		return nil, nil, nil, fmt.Sprintf("its shadow window closed clean, but %v", hold)
	}
	if s.Unread {
		if write, why := t.unread(sw); why != "" {
			if write == nil {
				write = kept(sw)
			}
			// A call just settled spoils the window, which no longer waits.
			if len(write.Settle) > 0 || w.Raised || age-t.length < t.length {
				return write, nil, nil, opened + " " + why
			}
			return raise(write, why)
		}
	}
	write, flip := turnOn(s, sw, "its shadow window closed clean and the must-allow set passed"+uncounted(s, w)+endedWindows(sw.Ended))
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

// lacks says what a window needs before its record can be judged and does not
// hold, "" for nothing, and from whom.
func lacks(s Slice, w *store.Window) (what, from string) {
	if unseen := unseenTypes(s, w); len(unseen) > 0 {
		return "no decision", " from " + strings.Join(unseen, ", ")
	}
	if len(w.Tallies) > 0 && !slices.ContainsFunc(w.Tallies, func(t store.Tally) bool { return !strings.HasPrefix(t.Uncounted, skipped) }) {
		return "no input that was compared", ""
	}
	return "", ""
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
	text := turnText(f.Slice, f.To) + scope + ": " + f.Cause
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
		if s.Hold != "" {
			return Flip{}, refused("slice %s: %s", s.Name, s.held())
		}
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

// endsUnclean says what an unclean window held, to follow the cause of a flip
// that ends it; "" for a clean one or none.
func endsUnclean(w *store.Window) string {
	if w == nil || clean(w) {
		return ""
	}
	return "; the window this ends: " + describe(*w)
}

// operatorAct is the write an operator's act makes on a switch.
func operatorAct(s Slice, sw store.Switch, r Request) (*store.SwitchWrite, *Flip, error) {
	switch r.Act {
	case ActOn:
		if sw.State == store.SwitchOn {
			return nil, nil, refused("slice %s is already live", s.Name)
		}
		cause := "the operator's early go-live on approval record " + r.Approval
		if sw.Window != nil {
			cause += "; its window: " + describe(*sw.Window)
		}
		w, f := turnOn(s, sw, cause+endedWindows(sw.Ended))
		if w == nil {
			return nil, nil, refused("slice %s's first step has no slice report recorded", s.Name)
		}
		return w, f, nil
	case ActOff:
		if sw.State == store.SwitchOff && sw.Held {
			return nil, nil, refused("slice %s is already off, where the operator left it", s.Name)
		}
		w, f := written(store.SwitchOff, false, Flip{Slice: s.Name, To: store.SwitchOff,
			Cause: "the operator's switch back on approval record " + r.Approval + endsUnclean(sw.Window)})
		w.Held, w.EndWindow = true, true
		return w, f, nil
	}
	// An unclean window is the one thing a trial already running has to clear.
	if sw.State == store.SwitchOff && !sw.Held && (sw.Window == nil || clean(sw.Window)) {
		return nil, nil, refused("slice %s is already in its trial, with no unclean window to clear", s.Name)
	}
	w, f := written(store.SwitchOff, false, Flip{Slice: s.Name, To: store.SwitchOff,
		Cause: "the operator's return to its trial on approval record " + r.Approval + ", a new shadow window opening with its next input" + endsUnclean(sw.Window)})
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
