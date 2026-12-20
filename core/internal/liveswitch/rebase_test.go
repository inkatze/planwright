package liveswitch

import (
	"context"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/store"
)

func (f *fixture) rebase(s Slice, version string) {
	f.t.Helper()
	if err := f.Rebase(context.Background(), s.Name, version); err != nil {
		f.t.Fatal(err)
	}
}

// liveOn brings a slice live on its own checks under version.
func (f *fixture) liveOn(s Slice, version string) {
	f.t.Helper()
	f.rebase(s, version)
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
	if got := f.one("SELECT version FROM live_switches WHERE slice='question-check'"); got != "sha256:a" {
		t.Errorf("version %q, want sha256:a", got)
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
	f.liveOn(question, "sha256:a")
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
	if got := f.one("SELECT version FROM live_switches WHERE slice='question-check'"); got != "sha256:b" {
		t.Errorf("version %q, want sha256:b", got)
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
	if got := f.one("SELECT version FROM live_switches WHERE slice='question-check'"); got != "sha256:b" {
		t.Errorf("version %q, want sha256:b recorded", got)
	}
}

// A switch the operator turned off stays off; the new version is recorded.
func TestAChangeKeepsTheOperatorsHold(t *testing.T) {
	f := build(t, question)
	f.liveOn(question, "sha256:a")
	f.approve("ap-off", ActOff, question.Name)
	if _, err := f.act(ActOff, question, "ap-off"); err != nil {
		t.Fatal(err)
	}
	before := len(f.logged())
	f.rebase(question, "sha256:b")
	if got := f.one("SELECT held FROM live_switches WHERE slice='question-check'"); got != "1" {
		t.Errorf("held %q after a change, want the operator's hold kept", got)
	}
	if got := f.one("SELECT version FROM live_switches WHERE slice='question-check'"); got != "sha256:b" {
		t.Errorf("version %q, want sha256:b", got)
	}
	if len(f.logged()) != before {
		t.Error("a change under the operator's hold was logged as a flip")
	}
}

// Other writes keep the recorded version.
func TestAFlipKeepsTheVersion(t *testing.T) {
	f := build(t, question)
	f.liveOn(question, "sha256:a")
	if got := f.one("SELECT version FROM live_switches WHERE slice='question-check'"); got != "sha256:a" {
		t.Errorf("version %q after the flip on, want sha256:a", got)
	}
}

func TestRebaseRefusesAnUnknownSliceAndAnEmptyVersion(t *testing.T) {
	f := build(t, question)
	if err := f.Rebase(context.Background(), "nope", "sha256:a"); err == nil {
		t.Error("an unknown slice was rebased")
	}
	if err := f.Rebase(context.Background(), question.Name, ""); err == nil {
		t.Error("an empty version was recorded")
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
