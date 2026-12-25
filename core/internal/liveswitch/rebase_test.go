package liveswitch

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

func (f *fixture) rebase(s Slice, rules string) {
	f.t.Helper()
	if err := f.Rebase(context.Background(), s.Name, rules); err != nil {
		f.t.Fatal(err)
	}
}

// liveOn brings a slice live on its own checks under the rules sha256:a.
func (f *fixture) liveOn(s Slice) {
	f.t.Helper()
	f.rebase(s, "sha256:a")
	f.see(s, "")
	f.clk.Advance(windows[s.windowKey()])
	if out := f.eval(); len(out.Flips) != 1 || !f.live(s, "") {
		f.t.Fatalf("the slice did not go live: %+v", out)
	}
}

// The first version a slice's check records is where its window starts:
// nothing flips and nothing is logged.
func TestTheFirstVersionIsRecordedQuietly(t *testing.T) {
	f := build(t, question)
	f.rebase(question, "sha256:a")
	if got := f.one("SELECT version FROM live_switches WHERE slice='question-check'"); got != "code sha256:c; rules sha256:a" {
		t.Errorf("version %q, want %q", got, "code sha256:c; rules sha256:a")
	}
	if len(f.logged()) != 0 || len(f.reports()) != 0 {
		t.Error("recording the first version was logged or reported")
	}
	f.rebase(question, "sha256:a")
	if len(f.logged()) != 0 {
		t.Error("the same version again was logged")
	}
}

// REQ-H1.5: a changed check drops back to shadow, logged and reported, and
// goes live again only once its new window closes clean.
func TestAChangedCheckDropsBackToShadow(t *testing.T) {
	f := build(t, question)
	f.liveOn(question)
	f.rebase(question, "sha256:b")
	if f.live(question, "") {
		t.Fatal("a changed check stayed live")
	}
	logs := f.logged()
	if last := logs[len(logs)-1]; last.Outcome != store.SwitchOff || !strings.Contains(last.Reason, "check changed") {
		t.Errorf("the drop logged %+v", last)
	}
	if r := f.reports(); !strings.Contains(r[len(r)-1], "question-check turned off") {
		t.Errorf("the drop was not reported: %q", r)
	}
	f.rules = "sha256:b"
	f.see(question, "")
	f.clk.Advance(windows[WindowDefault] - 1)
	f.eval()
	if f.live(question, "") {
		t.Fatal("the check went live before its new window closed")
	}
	f.clk.Advance(1)
	f.eval()
	if !f.live(question, "") {
		t.Error("the check did not go live once its new window closed clean")
	}
}

// A change while the check is still in shadow restarts its window: what the
// old check saw is no record of the new one.
func TestAChangeInShadowRestartsTheWindow(t *testing.T) {
	f := build(t, question)
	f.rebase(question, "sha256:a")
	f.see(question, "")
	f.clk.Advance(windows[WindowDefault] - 1)
	f.rebase(question, "sha256:b")
	f.clk.Advance(1)
	f.eval()
	if f.live(question, "") {
		t.Fatal("the window the old check opened turned the new one on")
	}
	if len(f.reports()) != 0 {
		t.Error("a restart in shadow, which changes nothing the operator sees, was reported")
	}
	if logs := f.logged(); len(logs) != 1 || !strings.Contains(logs[0].Reason, "window restarts") {
		t.Errorf("the restart logged %+v", logs)
	}
	f.rules = "sha256:b"
	f.see(question, "")
	f.clk.Advance(windows[WindowDefault])
	f.eval()
	if !f.live(question, "") {
		t.Error("the new window, closed clean, did not turn the check on")
	}
}

// A change before any input opened a window records the new version and
// restarts nothing.
func TestAChangeWithNoWindowIsRecordedQuietly(t *testing.T) {
	f := build(t, question)
	f.rebase(question, "sha256:a")
	f.rebase(question, "sha256:b")
	if got := f.one("SELECT version FROM live_switches WHERE slice='question-check'"); got != "code sha256:c; rules sha256:b" {
		t.Errorf("version %q, want %q", got, "code sha256:c; rules sha256:b")
	}
	if len(f.logged()) != 0 || len(f.reports()) != 0 {
		t.Error("a change with no window open was logged or reported")
	}
}

// judged is the slice with a judging package of the digest given.
func judged(s Slice, digest string) Slice {
	s.Judging = []Package{{Path: "core/internal/floor", Code: digest}}
	return s
}

// release is the mechanism of an executable registering the slice given, over
// the fixture's store.
func (f *fixture) release(s Slice) *Mechanism {
	f.t.Helper()
	o := f.opts
	o.Slices = []Slice{s}
	m, err := New(f.st, o)
	if err != nil {
		f.t.Fatal(err)
	}
	return m
}

func (f *fixture) openWindows(s Slice) string {
	return f.one("SELECT count(*) FROM shadow_windows WHERE slice='" + s.Name + "' AND ended IS NULL")
}

// REQ-H1.13: a changed check ends an unclean window as it ends a clean one,
// reported naming what it was unclean on and which digest changed; the new
// window takes no tally over and runs its whole length.
func TestAChangeEndsAnUncleanWindow(t *testing.T) {
	f := build(t, question)
	f.rebase(question, "sha256:a")
	f.see(question, MustAllowRefusal)
	f.clk.Advance(day)
	f.rebase(question, "sha256:b")
	if got := f.openWindows(question); got != "0" {
		t.Fatalf("%s open windows after the change, want none", got)
	}
	r := f.reports()
	if len(r) != 1 || !strings.Contains(r[0], MustAllowRefusal) || !strings.Contains(r[0], "its rules (sha256:a to sha256:b)") || strings.Contains(r[0], "its own code") {
		t.Errorf("reported %q; want what it was unclean on and the digest that changed", r)
	}
	f.rules = "sha256:b"
	f.see(question, "")
	f.clk.Advance(windows[WindowDefault] - 1)
	f.eval()
	if f.live(question, "") {
		t.Error("the new window closed before its whole length")
	}
	f.clk.Advance(1)
	f.eval()
	if !f.live(question, "") {
		t.Error("the new window, closed clean, did not turn the check on")
	}
}

// REQ-H1.13: changed judging code ends the window, clean or not, and leaves a
// live switch on, a slice live everywhere opening no new window.
func TestChangedJudgingCodeEndsTheWindowAlone(t *testing.T) {
	for _, differs := range []string{"", MustAllowRefusal} {
		f := build(t, judged(question, "sha256:j"))
		f.rebase(question, "sha256:a")
		f.see(question, differs)
		if err := f.release(judged(question, "sha256:k")).Rebase(t.Context(), question.Name, "sha256:a"); err != nil {
			t.Fatal(err)
		}
		if got := f.openWindows(question); got != "0" {
			t.Errorf("differing on %q: the window is still open", differs)
		}
		if logs := f.logged(); len(logs) != 1 || !strings.Contains(logs[0].Reason, "the judging package floor (sha256:j to sha256:k)") {
			t.Errorf("differing on %q: logged %+v", differs, logs)
		}
		if want := map[string]int{"": 0, MustAllowRefusal: 1}[differs]; len(f.reports()) != want {
			t.Errorf("differing on %q: reported %q, want %d", differs, f.reports(), want)
		}
	}

	f := build(t, judged(question, "sha256:j"))
	f.liveOn(question)
	later := f.release(judged(question, "sha256:k"))
	if err := later.Rebase(t.Context(), question.Name, "sha256:a"); err != nil {
		t.Fatal(err)
	}
	if !later.Live(t.Context(), question.Name, "") {
		t.Error("changed judging code turned a live switch off")
	}
	if logs := f.logged(); strings.Contains(logs[len(logs)-1].Reason, "restarts with its next input") || !strings.Contains(logs[len(logs)-1].Reason, "none opens while it is live everywhere") {
		t.Errorf("the ending under a live switch logged %q", logs[len(logs)-1].Reason)
	}
	if err := later.Observe(t.Context(), question.Name, Observation{}); err != nil {
		t.Fatal(err)
	}
	if got := f.openWindows(question); got != "0" {
		t.Errorf("a slice live everywhere has %s open windows after its judging code changed", got)
	}
}

// REQ-H1.13: a window holding no version, or no judging digest, ends when the
// first is recorded.
func TestAWindowHoldingNoDigestEndsAtTheFirst(t *testing.T) {
	f := build(t, question)
	if err := f.Observe(t.Context(), question.Name, Observation{}); err != nil {
		t.Fatal(err)
	}
	f.rebase(question, "sha256:a")
	if got := f.openWindows(question); got != "0" {
		t.Error("a window holding no version outlived the first recorded")
	}
	f.see(question, "")
	if err := f.release(judged(question, "sha256:j")).Rebase(t.Context(), question.Name, "sha256:a"); err != nil {
		t.Fatal(err)
	}
	if got := f.openWindows(question); got != "0" {
		t.Error("a window holding no judging digest outlived the first recorded")
	}
	if logs := f.logged(); len(logs) != 2 || !strings.Contains(logs[1].Reason, "the judging package floor (none to sha256:j)") {
		t.Errorf("logged %+v", logs)
	}
}

// REQ-H1.13: a release that changes none of them leaves the window as it was,
// clean or unclean, whichever release observes.
func TestTheSameDigestsKeepTheWindow(t *testing.T) {
	for _, differs := range []string{"", MustAllowRefusal} {
		f := build(t, judged(question, "sha256:j"))
		f.rebase(question, "sha256:a")
		f.see(question, differs)
		same := f.release(judged(question, "sha256:j"))
		if err := same.Rebase(t.Context(), question.Name, "sha256:a"); err != nil {
			t.Fatal(err)
		}
		if err := same.Observe(t.Context(), question.Name, Observation{}); err != nil {
			t.Fatal(err)
		}
		if got := f.one("SELECT count(*) FROM shadow_windows"); got != "1" || len(f.logged()) != 0 {
			t.Errorf("differing on %q: %s windows, logged %+v; want the one kept", differs, got, f.logged())
		}
	}
}

// REQ-H1.13: every window ended since the switch was last on is shown with
// the present one's state and in the report of the switch turning on, with
// its dates, counts and digests.
func TestEndedWindowsStayInView(t *testing.T) {
	f := build(t, judged(question, "sha256:j"))
	f.rebase(question, "sha256:a")
	f.see(question, MustAllowRefusal)
	f.see(question, "")
	f.clk.Advance(day)
	f.rebase(question, "sha256:b")
	f.see(question, "")
	f.clk.Advance(time.Hour)
	f.rebase(question, "sha256:e")
	f.rules = "sha256:e"
	f.see(question, "")
	at := func(d time.Duration) string { return epoch.Add(d).Format(time.RFC3339) }
	want := []string{
		"opened " + at(0) + ", ended " + at(day) + ": 2 inputs, unclean (must-allow 1)",
		"opened " + at(day) + ", ended " + at(day+time.Hour) + ": 1 input, clean",
		"rules sha256:a", "rules sha256:b", "judged by floor sha256:j",
	}
	out := f.eval()
	for _, w := range want {
		if len(out.Waiting) != 1 || !strings.Contains(out.Waiting[0].Why, w) {
			t.Errorf("the turn's line does not say %q: %+v", w, out)
		}
	}
	f.clk.Advance(windows[WindowDefault])
	f.eval()
	r := f.reports()
	for _, w := range want {
		if !strings.Contains(r[len(r)-1], w) || !strings.Contains(r[len(r)-1], "turned on") {
			t.Errorf("the report of the turn on does not say %q: %q", w, r[len(r)-1])
		}
	}
	if len(r) != 2 {
		t.Errorf("%d reports, want one for the unclean window's end and one for the turn on: %q", len(r), r)
	}
	f.rebase(question, "sha256:f")
	f.rules = "sha256:f"
	f.see(question, "")
	if out := f.eval(); strings.Contains(out.Waiting[0].Why, "ended "+at(day)) {
		t.Errorf("a window ended before the switch was last on is still shown: %q", out.Waiting[0].Why)
	}
}

// A switch the operator turned off stays off; the new version is recorded.
func TestAChangeKeepsTheOperatorsHold(t *testing.T) {
	f := build(t, question)
	f.liveOn(question)
	f.approve("ap-off", ActOff, question.Name)
	if _, err := f.act(ActOff, question, "ap-off"); err != nil {
		t.Fatal(err)
	}
	before := len(f.logged())
	f.rebase(question, "sha256:b")
	if got := f.one("SELECT held FROM live_switches WHERE slice='question-check'"); got != "1" {
		t.Errorf("held %q after a change, want the operator's hold kept", got)
	}
	if got := f.one("SELECT version FROM live_switches WHERE slice='question-check'"); got != "code sha256:c; rules sha256:b" {
		t.Errorf("version %q, want %q", got, "code sha256:c; rules sha256:b")
	}
	if len(f.logged()) != before {
		t.Error("a change under the operator's hold was logged as a flip")
	}
}

// Other writes keep the recorded version.
func TestAFlipKeepsTheVersion(t *testing.T) {
	f := build(t, question)
	f.liveOn(question)
	if got := f.one("SELECT version FROM live_switches WHERE slice='question-check'"); got != "code sha256:c; rules sha256:a" {
		t.Errorf("version %q after the flip on, want %q", got, "code sha256:c; rules sha256:a")
	}
}

// REQ-H1.11: a slice's version is its own code with its rules, so a release
// changing either is a changed check and one changing neither is the same.
func TestTheVersionIsTheSlicesCodeAndRules(t *testing.T) {
	f := build(t, question)
	f.liveOn(question)
	release := func(code string) *Mechanism {
		t.Helper()
		s := question
		s.Code = code
		m, err := New(f.st, Options{Slices: []Slice{s}, Window: f.opts.Window, EarlyGoLive: f.opts.EarlyGoLive, MustAllow: f.opts.MustAllow, Rules: f.opts.Rules})
		if err != nil {
			t.Fatal(err)
		}
		return m
	}
	if err := release(question.Code).Rebase(context.Background(), question.Name, "sha256:a"); err != nil || !f.live(question, "") {
		t.Fatalf("a release changing neither turned the switch off: %v", err)
	}
	if err := release("sha256:d").Rebase(context.Background(), question.Name, "sha256:a"); err != nil || f.live(question, "") {
		t.Errorf("a release changing the slice's code left it live: %v", err)
	}
}

// A slice that reads no rules is judged on its code alone.
func TestASliceWithNoRulesIsItsCode(t *testing.T) {
	f := build(t, question)
	f.rebase(question, "")
	if got := f.one("SELECT version FROM live_switches WHERE slice='question-check'"); got != "code sha256:c" {
		t.Errorf("version %q, want the slice's code alone", got)
	}
}

func TestRebaseRefusesAnUnknownSliceAndOneWithNoCode(t *testing.T) {
	sessions := uncoded(sessions)
	f := build(t, question, sessions)
	if err := f.Rebase(context.Background(), "nope", "sha256:a"); err == nil {
		t.Error("an unknown slice was rebased")
	}
	if err := f.Rebase(context.Background(), sessions.Name, "sha256:a"); err == nil {
		t.Error("a slice registered with no digest of its code was rebased")
	}
}

// A check that asks whether its switch was turned for it, before it rebases,
// is told yes only for the same code and the same rules.
func TestCurrentIsTheSlicesCodeAndRules(t *testing.T) {
	sessions := uncoded(sessions)
	f := build(t, question, sessions)
	changed := question
	changed.Code = "sha256:d"
	other, err := New(f.st, Options{Slices: []Slice{changed}, Window: f.opts.Window, EarlyGoLive: f.opts.EarlyGoLive, MustAllow: f.opts.MustAllow, Rules: f.opts.Rules})
	if err != nil {
		t.Fatal(err)
	}
	current := func(m *Mechanism, slice, rules string) bool {
		t.Helper()
		ok, err := m.Current(context.Background(), slice, rules)
		if err != nil {
			t.Fatal(err)
		}
		return ok
	}
	if current(f.Mechanism, question.Name, "sha256:a") {
		t.Error("a switch with no version recorded is current")
	}
	f.rebase(question, "sha256:a")
	if !current(f.Mechanism, question.Name, "sha256:a") {
		t.Error("the version just recorded is not current")
	}
	if current(f.Mechanism, question.Name, "sha256:b") || current(other, question.Name, "sha256:a") {
		t.Error("other rules or other code are current")
	}
	// The version a slice with no digest would spell, which Rebase never
	// records.
	if err := f.st.UpdateSwitch(context.Background(), sessions.Name, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		return &store.SwitchWrite{State: sw.State, Version: sessions.version("")}, nil
	}); err != nil {
		t.Fatal(err)
	}
	if current(f.Mechanism, sessions.Name, "") {
		t.Error("a slice with no digest of its code is current")
	}
	if _, err := f.Current(context.Background(), "nope", ""); err == nil {
		t.Error("an unknown slice was judged")
	}
	ended, end := context.WithCancel(context.Background())
	end()
	if ok, err := f.Current(ended, question.Name, "sha256:a"); err == nil || ok {
		t.Errorf("a version that could not be read: current %v, %v", ok, err)
	}
}

// Recording the version a switch already holds takes no write lock, so a
// hook call judging under an unchanged check does not queue behind every
// other writer for it.
func TestAnUnchangedVersionTakesNoWriteLock(t *testing.T) {
	f := build(t, question)
	f.rebase(question, "sha256:a")
	free := f.hold()
	defer free()
	if err := f.Rebase(context.Background(), question.Name, "sha256:a"); err != nil {
		t.Errorf("the unchanged version waited on the write lock: %v", err)
	}
}
