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

// REQ-H1.5: an unclean window stays unclean through a changed check; only
// the operator's return to the trial clears it.
func TestAChangeKeepsAnUncleanWindow(t *testing.T) {
	f := build(t, question)
	f.rebase(question, "sha256:a")
	f.see(question, MustAllowRefusal)
	f.rebase(question, "sha256:b")
	if got := f.one("SELECT count(*) FROM shadow_windows WHERE slice='question-check' AND ended IS NULL"); got != "1" {
		t.Fatalf("%s open windows after the change, want the unclean one kept", got)
	}
	f.see(question, "")
	f.clk.Advance(2 * windows[WindowDefault])
	f.eval()
	if f.live(question, "") {
		t.Error("a changed check cleared an unclean window and went live")
	}
	if len(f.logged()) != 0 {
		t.Error("keeping an unclean window was logged as a restart")
	}
	if got := f.one("SELECT version FROM live_switches WHERE slice='question-check'"); got != "code sha256:c; rules sha256:b" {
		t.Errorf("version %q, want %q recorded", got, "code sha256:c; rules sha256:b")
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
