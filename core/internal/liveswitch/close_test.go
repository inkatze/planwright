package liveswitch

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/store"
)

// REQ-H1.13: a window another check or other judging code judged is no
// evidence for this build, though no input has ended it yet.
func TestAWindowOtherCodeJudgedDoesNotClose(t *testing.T) {
	f := build(t, judged(question, "sha256:j"))
	f.rebase(question, "sha256:a")
	f.see(question, "")
	f.clk.Advance(windows[WindowDefault])
	out, err := f.release(judged(question, "sha256:k")).Evaluate(t.Context(), question.Name)
	if err != nil {
		t.Fatal(err)
	}
	f.waits(out, question, "the judging package floor (sha256:j to sha256:k)")
	if _, err := f.db().ExecContext(t.Context(), "UPDATE shadow_windows SET version=NULL"); err != nil {
		t.Fatal(err)
	}
	f.waits(f.eval(), question, "its own code (none to sha256:c)")
	if _, err := f.db().ExecContext(t.Context(), "UPDATE shadow_windows SET version='"+commit+"'"); err != nil {
		t.Fatal(err)
	}
	if out := f.eval(); len(out.Flips) != 1 {
		t.Errorf("the build that judged the window: %+v", out)
	}
}

// Every session that ran a turn over the window is barred from its review, not
// the one whose turn drew the sample alone.
func TestEverySessionThatRanATurnIsNoReviewer(t *testing.T) {
	f := trial(t, 1, 99)
	early := f.as("early")
	f.clk.Advance(-2 * day)
	if _, err := early.Evaluate(t.Context(), sandboxed.Name); err != nil {
		t.Fatal(err)
	}
	f.clk.Advance(2 * day)
	f.eval()
	if _, err := f.as("late").Evaluate(t.Context(), sandboxed.Name); err != nil {
		t.Fatal(err)
	}
	for _, session := range []string{"early", "late"} {
		if err := f.review(session, all(f.sample(), Harmless)); !errors.Is(err, ErrRefused) {
			t.Errorf("%s reviewed the sample: %v", session, err)
		}
	}
}

// REQ-H1.14: a drawn call whose text can no longer be read is a difference,
// whatever a reader says of it.
func TestAReviewOfACallWithNoTextIsADifference(t *testing.T) {
	f := trial(t, 0, 99)
	f.shell(&Call{Session: "s", ToolUse: "u"})
	f.eval()
	if err := f.review(reader, all(f.sample(), Harmless)); err != nil {
		t.Fatal(err)
	}
	f.waits(f.eval(), sandboxed, "unclean", FloorDisagreement)
}

// REQ-H1.14: text lost while its ruling is awaited is a difference too, and is
// never recorded as shown.
func TestTextLostBeforeItsRulingIsADifference(t *testing.T) {
	f, _ := unsure(t)
	if _, err := f.db().ExecContext(t.Context(), "UPDATE shadow_calls SET text=NULL"); err != nil {
		t.Fatal(err)
	}
	err := f.ShowUnjudged(t.Context(), sandboxed.Name, func([]store.ShadowCall) error { return nil })
	if !errors.Is(err, ErrRefused) {
		t.Errorf("a call with no text was shown: %v", err)
	}
	if got := f.one("SELECT count(shown) FROM shadow_calls"); got != "0" {
		t.Error("a call with no text is recorded as shown")
	}
	f.waits(f.eval(), sandboxed, "unclean", FloorDisagreement)
}

// A showing whose window ended meanwhile recorded nothing, and says so.
func TestAShowingThatRecordsNothingIsRefused(t *testing.T) {
	f, _ := unsure(t)
	changed := sandboxed
	changed.Code = "sha256:e"
	err := f.ShowUnjudged(t.Context(), sandboxed.Name, func([]store.ShadowCall) error {
		return f.release(changed).Rebase(t.Context(), sandboxed.Name, "sha256:a")
	})
	if !errors.Is(err, ErrRefused) {
		t.Errorf("the showing over an ended window: %v", err)
	}
}

// REQ-H1.14: a ruling removes the texts only once the review and every other
// ruling are recorded.
func TestTheTextsStayUntilTheLastRuling(t *testing.T) {
	f := trial(t, 2, 98)
	f.eval()
	ids := f.sample()
	rule := func(id string) {
		t.Helper()
		f.show()
		f.clk.Advance(time.Second)
		f.file(Ruling{Call: id, Verdict: Harmless, Merged: f.clk.Now(), From: "pull request 7"})
	}
	if err := f.review(reader, map[string]string{ids[0]: Unsure}); !errors.Is(err, ErrRefused) {
		t.Fatal(err)
	}
	rule(ids[0])
	f.waits(f.eval(), sandboxed, "waits for the review")
	if f.texts() != "2" {
		t.Errorf("%s texts kept before the review", f.texts())
	}

	f = trial(t, 2, 98)
	f.eval()
	ids = f.sample()
	if err := f.review(reader, all(ids, Unsure)); err != nil {
		t.Fatal(err)
	}
	rule(ids[0])
	f.waits(f.eval(), sandboxed, "the operator's ruling", ids[1])
	if f.texts() != "2" {
		t.Errorf("%s texts kept while a ruling is awaited", f.texts())
	}
	rule(ids[1])
	if out := f.eval(); len(out.Flips) != 1 || f.texts() != "0" {
		t.Errorf("after the last ruling: %+v, %s texts kept", out, f.texts())
	}
}

// REQ-H1.14: a call no reader has left unsure is neither shown nor ruled on.
func TestAnUnreviewedCallTakesNoRuling(t *testing.T) {
	f := trial(t, 1, 99)
	f.eval()
	id := f.sample()[0]
	if got := f.show(); len(got) != 0 {
		t.Errorf("shown %+v with no verdict on it", got)
	}
	f.clk.Advance(time.Second)
	f.file(Ruling{Call: id, Verdict: Harmless, Merged: f.clk.Now()})
	f.eval()
	if got := f.one("SELECT count(ruling) FROM shadow_calls"); got != "0" {
		t.Error("a ruling was counted before the reader's verdict")
	}
}

// REQ-H1.12: a window its unread calls still hold open at twice its length is
// raised once, saying what it waits for.
func TestAWindowHeldByItsUnreadCallsIsRaised(t *testing.T) {
	over := trial(t, 6, 113)
	reviewing := trial(t, 1, 99)
	reviewing.eval()
	for want, f := range map[string]*fixture{"over the limit": over, "waits for the review": reviewing} {
		f.waits(f.eval(), sandboxed, want)
		f.clk.Advance(4 * day)
		out := f.eval()
		if len(out.Raised) != 1 || out.Raised[0].Task != "7.1" || !strings.Contains(out.Raised[0].Text, want) {
			t.Fatalf("at twice its length: %+v; want it raised saying %q", out, want)
		}
		if r := f.reports(); len(r) != 1 || !strings.Contains(r[0], "Awaiting input on Task 7.1") {
			t.Errorf("reported %q", r)
		}
		f.waits(f.eval(), sandboxed, want)
	}
}

// A window raised while its rulings cannot be read says so, in the one report
// the operator keeps, as one line.
func TestARaiseSaysTheRulingsCouldNotBeRead(t *testing.T) {
	f, _ := unsure(t)
	f.show()
	f.opts.Rulings = func(context.Context) ([]Ruling, error) { return nil, errors.New("line 9\n\x1b[2Jis malformed") }
	f.clk.Advance(4 * day)
	out := f.eval()
	if len(out.Raised) != 1 || !strings.Contains(out.Raised[0].Text, "the rulings could not be read: line 9 [2Jis malformed") {
		t.Errorf("raised %+v", out)
	}
	if r := f.reports(); len(r) != 1 || !strings.Contains(r[0], "the rulings could not be read") || strings.ContainsAny(r[0], "\n\x1b") {
		t.Errorf("reported %q", r)
	}
	f.waits(f.eval(), sandboxed, "the rulings could not be read")
}

// REQ-H1.14: the share counts every session type's calls, and says each.
func TestTheShareCountsEverySessionType(t *testing.T) {
	f := trial(t, 5, 95)
	for range 2 {
		if err := f.Observe(t.Context(), sandboxed.Name, Observation{SessionType: call.HeadlessWorker, Shell: true, Unread: &Call{Text: "x"}}); err != nil {
			t.Fatal(err)
		}
	}
	f.waits(f.eval(), sandboxed, "unread share 7 of 102", call.HeadlessWorker+" 2 of 2", "tower 5 of 100", "over the limit")
}

// REQ-H1.13: the ending of an unclean window by an act or a hold is reported
// with what it was unclean on, as a changed check's is.
func TestAnyEndingOfAnUncleanWindowSaysWhatItWas(t *testing.T) {
	for _, act := range []string{ActOff, ActTrial} {
		f := build(t, question)
		f.see(question, MustAllowRefusal)
		f.approve("a", act, question.Name)
		if _, err := f.act(act, question, "a"); err != nil {
			t.Fatal(err)
		}
		if r := f.reports(); len(r) != 1 || !strings.Contains(r[0], "unclean (must-allow 1)") {
			t.Errorf("%s reported %q", act, r)
		}
	}
	f := firstStep(t)
	f.see(profile, FloorDisagreement, call.HeadlessWorker)
	if _, live, err := f.under(profile).Deciding(t.Context(), profile.Name, "planwright"); live || err != nil {
		t.Fatal(live, err)
	}
	if r := f.reports(); !strings.Contains(r[len(r)-1], "unclean (floor 1)") {
		t.Errorf("the hold reported %q", r[len(r)-1])
	}
}

// firstStep is a two-step slice on for its one program.
func firstStep(t *testing.T) *fixture {
	t.Helper()
	f := build(t, judged(profile, "sha256:j"))
	f.see(profile, "", sessionTypes...)
	f.clk.Advance(4 * day)
	if out := f.eval(); len(out.Flips) != 1 {
		t.Fatalf("first step: %+v", out)
	}
	return f
}

// REQ-H1.13: on its first step a slice still has a window, which a change ends
// as any other: judging code leaves the program live, a version does not.
func TestAChangeOnTheFirstStepEndsTheWindow(t *testing.T) {
	f := firstStep(t)
	if err := f.RecordReport(t.Context(), profile.Name, "sha256:r"); err != nil {
		t.Fatal(err)
	}
	later := f.release(judged(profile, "sha256:k"))
	if err := later.Rebase(t.Context(), profile.Name, "sha256:a"); err != nil {
		t.Fatal(err)
	}
	if f.openWindows(profile) != "0" || !later.Live(t.Context(), profile.Name, "planwright") {
		t.Errorf("%s open windows, live %v; want none and the program still live", f.openWindows(profile), later.Live(t.Context(), profile.Name, "planwright"))
	}
	if out, err := later.Evaluate(t.Context(), profile.Name); err != nil || len(out.Flips) != 0 {
		t.Errorf("the second step on the old window: %+v, %v", out, err)
	}

	f = firstStep(t)
	f.see(profile, FloorDisagreement, call.HeadlessWorker)
	f.rebase(profile, "sha256:b")
	if r := f.reports(); f.live(profile, "planwright") || !strings.Contains(r[len(r)-1], "unclean (floor 1)") {
		t.Errorf("a changed version: live %v, reported %q", f.live(profile, "planwright"), r[len(r)-1])
	}
}

// REQ-H1.13: a window past its length, clean or unclean, ends as an open one
// does.
func TestAChangeEndsAClosedWindow(t *testing.T) {
	for _, differs := range []string{"", MustAllowRefusal} {
		f := build(t, question)
		f.see(question, differs)
		f.clk.Advance(10 * day)
		f.rebase(question, "sha256:b")
		if got := f.openWindows(question); got != "0" {
			t.Errorf("differing on %q: the closed window outlived the change", differs)
		}
	}
}

// A slice that decides by DecidingFor is held to its check first, and an input
// whose version is not recorded is not counted.
func TestTheJoinedCallsHoldTheSliceToItsCheck(t *testing.T) {
	f := build(t, question)
	f.liveOn(question)
	if _, live, err := f.DecidingFor(t.Context(), question.Name, "sha256:a", ""); !live || err != nil {
		t.Fatalf("under the same check: live %v, %v", live, err)
	}
	if state, live, err := f.DecidingFor(t.Context(), question.Name, "sha256:b", ""); live || err != nil || state != store.SwitchOff {
		t.Errorf("under a changed check: %q, live %v, %v", state, live, err)
	}
	uncodedSlice := uncoded(sessions)
	g := build(t, uncodedSlice)
	if err := g.Trial(t.Context(), uncodedSlice.Name, "sha256:a", Observation{}); err == nil {
		t.Error("an input with no version was taken")
	}
	if got := g.one("SELECT count(*) FROM shadow_windows"); got != "0" {
		t.Error("an input whose version was not recorded opened a window")
	}
}

// A session's name reaches the operator's terminal as text alone.
func TestTheReportWritesASessionsNameOut(t *testing.T) {
	f := trial(t, 1, 99)
	f.eval()
	if err := f.review("r\x1b[2J\nsandbox-profile: on", all(f.sample(), Harmless)); err != nil {
		t.Fatal(err)
	}
	got, err := f.Report(context.Background(), sandboxed.Name)
	if err != nil || strings.Contains(got, "\x1b") || slices.Contains(strings.Split(got, "\n"), "sandbox-profile: on") {
		t.Errorf("the report prints %q, %v", got, err)
	}
}

// An input that was not compared is shown and counted apart, and a window
// holding no other has compared nothing, so it does not close.
func TestAnInputNotComparedIsNoAgreement(t *testing.T) {
	f := build(t, sessions)
	f.rebase(sessions, "sha256:a")
	skip := func() {
		t.Helper()
		if err := f.Observe(t.Context(), sessions.Name, Observation{Skipped: "it was dark"}); err != nil {
			t.Fatal(err)
		}
	}
	skip()
	logged := func() string { return f.one("SELECT count(*) FROM decisions WHERE outcome='skipped'") }
	if got := logged(); got != "1" {
		t.Errorf("%s logged, want 1", got)
	}
	log, err := f.st.Decisions(t.Context(), time.Time{}, f.clk.Now().Add(day))
	if err != nil || len(log) != 1 || log[0].Class != sessions.Name || log[0].Uncounted != "not compared, it was dark" || !strings.Contains(log[0].Reason, "it was dark") {
		t.Errorf("logged %+v, %v", log, err)
	}
	f.clk.Advance(day)
	f.waits(f.eval(), sessions, "no input that was compared")
	if said, err := f.Report(t.Context(), sessions.Name); err != nil || !strings.Contains(said, "uncounted (not compared, it was dark 1)") {
		t.Errorf("reported %q, %v", said, err)
	}
	f.clk.Advance(day)
	if out := f.eval(); len(out.Raised) != 1 || !strings.Contains(out.Raised[0].Text, "no input that was compared") {
		t.Errorf("past twice its length: %+v", out)
	}
	f.see(sessions, "")
	if out := f.eval(); len(out.Flips) != 1 || !strings.Contains(out.Flips[0].Cause, "not compared, it was dark 1") {
		t.Errorf("with one compared: %+v", out)
	}
	skip()
	if got := logged(); got != "1" {
		t.Errorf("live: %s logged, want the trial's one", got)
	}
	if err := f.Observe(t.Context(), sessions.Name, Observation{Skipped: "it was dark", Differs: "owner"}); err == nil {
		t.Error("an input both skipped and different was taken")
	}
}
