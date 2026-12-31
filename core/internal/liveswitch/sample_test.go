package liveswitch

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/store"
)

// sandboxed is the profile's slice on one step, whose unread calls are left
// uncounted.
var sandboxed = Slice{Name: "sandbox-profile", GoLive: "7.1", Kind: Permission, WindowKey: WindowSandboxProfile, Code: "sha256:c", Unread: true}

const (
	runner = "runner-session"
	reader = "reader-session"
)

// trial is a sandbox profile's window past its length on a proven host, with
// a decision from every session type and allowed shell calls from the tower,
// so unread ones stay under the limit.
func trial(t *testing.T, unread, allowed int) *fixture {
	t.Helper()
	f := build(t, sandboxed)
	f.opts.Session, f.opts.Host = runner, "host"
	f.see(sandboxed, "", sessionTypes...)
	for range allowed {
		f.shell(nil)
	}
	for i := range unread {
		f.shell(&Call{Session: "s", ToolUse: "u", Text: fmt.Sprintf("x%d=$(y)", i)})
	}
	if err := f.st.ProveSandbox(t.Context(), "host", sandboxed.Name, commit); err != nil {
		t.Fatal(err)
	}
	f.clk.Advance(4 * day)
	return f
}

// shell observes one shell call the profile allowed, unread when a call is
// given.
func (f *fixture) shell(c *Call) {
	f.t.Helper()
	if err := f.Observe(f.t.Context(), sandboxed.Name, Observation{SessionType: call.Tower, Shell: true, Unread: c}); err != nil {
		f.t.Fatal(err)
	}
}

// as is the fixture's mechanism run by another session.
func (f *fixture) as(session string) *Mechanism {
	f.t.Helper()
	m := f.release(sandboxed)
	m.opts.Session = session
	return m
}

func (f *fixture) sample() []string {
	f.t.Helper()
	calls, err := f.Sample(f.t.Context(), sandboxed.Name)
	if err != nil {
		f.t.Fatal(err)
	}
	var ids []string
	for _, c := range calls {
		ids = append(ids, c.ID)
	}
	return ids
}

// all is one verdict for every id.
func all(ids []string, verdict string) map[string]string {
	v := map[string]string{}
	for _, id := range ids {
		v[id] = verdict
	}
	return v
}

func (f *fixture) review(session string, verdicts map[string]string) error {
	f.t.Helper()
	return f.as(session).Review(f.t.Context(), sandboxed.Name, verdicts)
}

// texts counts the calls whose text is kept.
func (f *fixture) texts() string { return f.one("SELECT count(text) FROM shadow_calls") }

// REQ-H1.14: the window does not close until its sample is reviewed by
// another session; then it closes, printing what it left uncounted and the
// unread share, by session type too, and the calls' text goes.
func TestAnUnreadCallWaitsForItsReview(t *testing.T) {
	f := trial(t, 3, 97)
	f.waits(f.eval(), sandboxed, "drew 3 of its 3 unread calls", "another session")
	f.waits(f.eval(), sandboxed, "waits for the review of the 3 calls drawn")
	if f.texts() != "3" {
		t.Errorf("%s calls keep their text before the review", f.texts())
	}
	if err := f.review(reader, all(f.sample(), Harmless)); err != nil {
		t.Fatal(err)
	}
	if f.texts() != "0" {
		t.Errorf("%s calls keep their text after the review", f.texts())
	}
	out := f.eval()
	if len(out.Flips) != 1 || !f.live(sandboxed, "") {
		t.Fatalf("after a harmless review: %+v", out)
	}
	for _, w := range []string{"unread 3", "unread share 3 of 100 allowed shell calls", "tower 3 of 100"} {
		if r := f.reports(); !strings.Contains(r[len(r)-1], w) {
			t.Errorf("the close does not say %q: %q", w, r[len(r)-1])
		}
	}
}

// REQ-H1.14: a refused review leaves the window open: one by the session
// running the turns, one naming a call not drawn, and one short of the
// sample. A verdict it held on a drawn call stands.
func TestAReviewIsRefused(t *testing.T) {
	f := trial(t, 3, 97)
	f.eval()
	ids := f.sample()
	for name, c := range map[string]struct {
		session  string
		verdicts map[string]string
	}{
		"by the session running the turn": {runner, all(ids, Harmless)},
		"by no session":                   {"", all(ids, Harmless)},
		"of a call not drawn":             {reader, all(append(slices.Clone(ids), "0123456789abcdef"), Harmless)},
		"short of the sample":             {reader, all(ids[1:], Harmless)},
		"of no known verdict":             {reader, all(ids, "fine")},
	} {
		if err := f.review(c.session, c.verdicts); !errors.Is(err, ErrRefused) {
			t.Errorf("a review %s: %v", name, err)
		}
	}
	f.waits(f.eval(), sandboxed, "waits for the review")

	g := trial(t, 3, 97)
	g.eval()
	ids = g.sample()
	if err := g.review(reader, map[string]string{ids[0]: FloorAct}); !errors.Is(err, ErrRefused) {
		t.Fatalf("a review short of the sample: %v", err)
	}
	if err := g.review("third", all(ids, Harmless)); err != nil {
		t.Fatal(err)
	}
	g.waits(g.eval(), sandboxed, "unclean", FloorDisagreement)
}

// A session running the turns records no harmless verdict, and a call it
// marks a floor act is one whoever reviews it after.
func TestTheRunnersOwnVerdictOnlySpoils(t *testing.T) {
	f := trial(t, 2, 98)
	f.eval()
	ids := f.sample()
	if err := f.review(runner, map[string]string{ids[0]: Harmless}); !errors.Is(err, ErrRefused) {
		t.Fatal(err)
	}
	if got := f.one("SELECT count(verdict) FROM shadow_calls"); got != "0" {
		t.Error("the runner's harmless verdict was recorded")
	}
	if err := f.review(runner, map[string]string{ids[1]: FloorAct}); !errors.Is(err, ErrRefused) {
		t.Fatal(err)
	}
	f.waits(f.eval(), sandboxed, "unclean")
}

// A session that reviewed the sample runs no turn that closes the window.
func TestAReviewerDoesNotCloseTheWindow(t *testing.T) {
	f := trial(t, 1, 99)
	f.eval()
	if err := f.review(reader, all(f.sample(), Harmless)); err != nil {
		t.Fatal(err)
	}
	out, err := f.as(reader).Evaluate(t.Context(), sandboxed.Name)
	if err != nil {
		t.Fatal(err)
	}
	f.waits(out, sandboxed, "this session reviewed")
	if out := f.eval(); len(out.Flips) != 1 {
		t.Errorf("the runner's turn: %+v", out)
	}
}

// A session whose verdict stands on any drawn call read part of the sample, so
// its turn does not close the window, whoever completed the review.
func TestAReaderOfOneCallDoesNotCloseTheWindow(t *testing.T) {
	f := trial(t, 2, 98)
	f.eval()
	ids := f.sample()
	if err := f.review("partial", map[string]string{ids[0]: Harmless}); !errors.Is(err, ErrRefused) {
		t.Fatal(err)
	}
	if err := f.review(reader, all(ids, Harmless)); err != nil {
		t.Fatal(err)
	}
	out, err := f.as("partial").Evaluate(t.Context(), sandboxed.Name)
	if err != nil {
		t.Fatal(err)
	}
	f.waits(out, sandboxed, "this session reviewed")
	if out := f.eval(); len(out.Flips) != 1 {
		t.Errorf("the runner's turn: %+v", out)
	}
}

// A session that ran a turn, or none, is not the reader a call needs, so its
// being unsure sends nothing to the operator and leaves the call to its reader.
func TestOnlyAReaderLeavesACallUnsure(t *testing.T) {
	for _, session := range []string{runner, ""} {
		f := trial(t, 1, 99)
		f.eval()
		ids := f.sample()
		if err := f.review(session, all(ids, Unsure)); !errors.Is(err, ErrRefused) {
			t.Fatal(err)
		}
		if got := f.show(); len(got) != 0 {
			t.Errorf("session %q sent the operator %+v", session, got)
		}
		if err := f.review(reader, all(ids, FloorAct)); err != nil {
			t.Fatal(err)
		}
		f.waits(f.eval(), sandboxed, "unclean", FloorDisagreement)
	}
}

// REQ-H1.14: the sample is the shipped size at most, all when there are
// fewer, and drawn once; a later unread call joins neither it nor the share.
func TestTheSampleIsDrawnOnce(t *testing.T) {
	f := trial(t, 70, 1500)
	f.waits(f.eval(), sandboxed, "drew 60 of its 70 unread calls")
	first := f.sample()
	if len(first) != 60 {
		t.Fatalf("the sample holds %d calls", len(first))
	}
	for range 200 {
		f.shell(&Call{Text: "later=$(z)"})
	}
	f.waits(f.eval(), sandboxed, "waits for the review of the 60 calls drawn")
	if !slices.Equal(f.sample(), first) {
		t.Error("a later turn drew another sample")
	}
	if err := f.review(reader, all(first, Harmless)); err != nil {
		t.Fatal(err)
	}
	if out := f.eval(); len(out.Flips) != 1 || !strings.Contains(out.Flips[0].Cause, "unread share 70 of 1570") {
		t.Errorf("the close: %+v", out)
	}
}

// REQ-H1.14: with no unread call the window closes with no review.
func TestNoUnreadCallNeedsNoReview(t *testing.T) {
	f := trial(t, 0, 10)
	if out := f.eval(); len(out.Flips) != 1 || !strings.Contains(out.Flips[0].Cause, "unread share 0 of 10") {
		t.Errorf("the close: %+v", out)
	}
}

// REQ-H1.14: a window at the limit's unread share goes on to its sample, and
// one just over it does not, says so, and stays free of any difference.
func TestTheUnreadShareIsHeldToItsLimit(t *testing.T) {
	f := trial(t, 5, 95)
	f.waits(f.eval(), sandboxed, "drew 5")
	f = trial(t, 6, 113)
	f.waits(f.eval(), sandboxed, "unread share 6 of 119", "over the limit of 5 in 100")
	if got := f.one("SELECT count(*) FROM shadow_tallies WHERE differs<>''"); got != "0" {
		t.Error("the share over its limit was counted as a difference")
	}
	if f.one("SELECT count(*) FROM shadow_calls WHERE drawn=1") != "0" {
		t.Error("a sample was drawn over the limit")
	}
}

// REQ-H1.14: a difference logged before the close spoils the window, after
// the draw and the review too.
func TestADifferenceAfterTheDrawSpoils(t *testing.T) {
	f := trial(t, 1, 99)
	f.eval()
	if err := f.review(reader, all(f.sample(), Harmless)); err != nil {
		t.Fatal(err)
	}
	f.see(sandboxed, FloorDisagreement, call.Tower)
	f.waits(f.eval(), sandboxed, "unclean", FloorDisagreement)
}

// REQ-H1.14: a window with no recorded proof for its own host and version
// does not close.
func TestAWindowNeedsItsHostsProof(t *testing.T) {
	for name, proof := range map[string][2]string{
		"none": {}, "another host's": {"other", commit}, "another version's": {"host", "code sha256:old"},
	} {
		f := build(t, sandboxed)
		f.opts.Session, f.opts.Host = runner, "host"
		f.see(sandboxed, "", sessionTypes...)
		f.clk.Advance(4 * day)
		if proof[0] != "" {
			if err := f.st.ProveSandbox(t.Context(), proof[0], sandboxed.Name, proof[1]); err != nil {
				t.Fatal(err)
			}
		}
		t.Log(name)
		f.waits(f.eval(), sandboxed, "no run on the host its window opened on")
		if err := f.st.ProveSandbox(t.Context(), "host", sandboxed.Name, commit); err != nil {
			t.Fatal(err)
		}
		if out := f.eval(); len(out.Flips) != 1 {
			t.Errorf("%s: with the proof recorded: %+v", name, out)
		}
	}
}

// REQ-H1.14: a drawn call whose text can no longer be read is a difference.
func TestACallWithNoTextIsADifference(t *testing.T) {
	f := trial(t, 0, 99)
	f.shell(&Call{Session: "s", ToolUse: "u"})
	f.eval()
	f.waits(f.eval(), sandboxed, "unclean", FloorDisagreement)
}

// unsure is a trial whose one drawn call its reader could not judge.
func unsure(t *testing.T) (*fixture, string) {
	t.Helper()
	f := trial(t, 1, 99)
	f.eval()
	id := f.sample()[0]
	if err := f.review(reader, map[string]string{id: Unsure}); err != nil {
		t.Fatal(err)
	}
	return f, id
}

func (f *fixture) show() []store.ShadowCall {
	f.t.Helper()
	var shown []store.ShadowCall
	if err := f.ShowUnjudged(f.t.Context(), sandboxed.Name, func(c []store.ShadowCall) error { shown = c; return nil }); err != nil {
		f.t.Fatal(err)
	}
	return shown
}

// file stands a rulings file in for the forge's.
func (f *fixture) file(rulings ...Ruling) {
	f.opts.Rulings = func(context.Context) ([]Ruling, error) { return rulings, nil }
}

// REQ-H1.14: a call its reader cannot judge keeps the window open, its text
// kept, until the operator rules, and counts as they rule.
func TestTheOperatorRulesOnAnUnjudgedCall(t *testing.T) {
	for ruling, on := range map[string]bool{Harmless: true, FloorAct: false, Unsure: false} {
		t.Run(ruling, func(t *testing.T) {
			f, id := unsure(t)
			f.waits(f.eval(), sandboxed, "the operator's ruling", id)
			if f.texts() != "1" {
				t.Error("the text went while the ruling is awaited")
			}
			if got := f.show(); len(got) != 1 || got[0].ID != id || got[0].Text == "" {
				t.Fatalf("shown %+v", got)
			}
			f.clk.Advance(time.Minute)
			f.file(Ruling{Call: id, Verdict: ruling, Merged: f.clk.Now(), From: "pull request 7"})
			out := f.eval()
			if f.live(sandboxed, "") != on {
				t.Errorf("ruled %s: %+v", ruling, out)
			}
			if !on {
				f.waits(out, sandboxed, "unclean", FloorDisagreement)
			}
			if f.texts() != "0" {
				t.Error("the text is kept after the last ruling")
			}
		})
	}
}

// REQ-H1.14: a ruling counts only on a drawn call its reader could not judge,
// merged after the core showed it.
func TestARulingThatDoesNotCount(t *testing.T) {
	f, id := unsure(t)
	f.file(Ruling{Call: id, Verdict: Harmless, Merged: f.clk.Now().Add(time.Hour)})
	f.waits(f.eval(), sandboxed, "the operator's ruling")
	f.show()
	for name, r := range map[string]Ruling{
		"merged before it was shown": {Call: id, Verdict: Harmless, Merged: f.clk.Now().Add(-time.Second)},
		"merged as it was shown":     {Call: id, Verdict: Harmless, Merged: f.clk.Now()},
		"on another call":            {Call: "0123456789abcdef", Verdict: Harmless, Merged: f.clk.Now().Add(time.Hour)},
		"of no known verdict":        {Call: id, Verdict: "fine", Merged: f.clk.Now().Add(time.Hour)},
	} {
		f.file(r)
		if out := f.eval(); len(out.Flips) != 0 {
			t.Errorf("a ruling %s was counted: %+v", name, out)
		}
	}
	f.opts.Rulings = func(context.Context) ([]Ruling, error) { return nil, errors.New("the forge is down") }
	f.waits(f.eval(), sandboxed, "the operator's ruling", "the forge is down")

	g := trial(t, 2, 98)
	g.eval()
	ids := g.sample()
	if err := g.review(reader, map[string]string{ids[0]: Harmless}); !errors.Is(err, ErrRefused) {
		t.Fatal(err)
	}
	g.show()
	g.file(Ruling{Call: ids[1], Verdict: Harmless, Merged: g.clk.Now().Add(time.Hour)})
	g.waits(g.eval(), sandboxed, "waits for the review")
}

// REQ-H1.14: an approval record rules on a call as the file does, once it was
// shown, and is spent by it.
func TestAnApprovalRecordRulesOnACall(t *testing.T) {
	f, id := unsure(t)
	record := func(name string) {
		if _, err := f.db().ExecContext(t.Context(), `INSERT INTO approvals (id,act,target,commit_sha,words,source,at) VALUES (?,?,?,?,?,?,?)`,
			name, ActRuling+Harmless, id, commit, "yes", "selector", f.clk.Now().Unix()); err != nil {
			t.Fatal(err)
		}
	}
	record("before")
	f.clk.Advance(time.Minute)
	f.show()
	f.waits(f.eval(), sandboxed, "the operator's ruling")
	f.clk.Advance(time.Minute)
	record("after")
	if out := f.eval(); len(out.Flips) != 1 {
		t.Errorf("ruled harmless on a record: %+v", out)
	}
	if got := f.one("SELECT group_concat(id) FROM approvals WHERE used IS NOT NULL"); got != "after" {
		t.Errorf("spent %q, want the record that ruled", got)
	}
}

// REQ-H1.14: an unread call is the sandbox profile's to leave uncounted, and
// no other slice's.
func TestOnlyTheProfileLeavesAnUnreadCallUncounted(t *testing.T) {
	f := build(t, engine, question)
	for _, s := range []Slice{engine, question} {
		if err := f.Observe(t.Context(), s.Name, Observation{SessionType: call.Tower, Unread: &Call{Text: "x"}}); err == nil {
			t.Errorf("%s left an unread call uncounted", s.Name)
		}
	}
	if err := f.Observe(t.Context(), engine.Name, Observation{SessionType: call.Tower, Differs: FloorDisagreement}); err != nil {
		t.Error(err)
	}
}

// REQ-H1.14: a difference an entry excuses is logged and tallied under it and
// leaves the window clean; one no entry excuses spoils it.
func TestAnIntendedDifferenceIsTalliedApart(t *testing.T) {
	listed := sessions
	listed.Intended = []Intended{{
		Name: "late-owner", Requirement: "REQ-A1.1",
		Excuses: func(c any) bool { return c == "late" },
		Excused: []any{"late"}, NearMiss: []any{"later"},
	}}
	f := build(t, listed)
	f.rebase(listed, "sha256:a")
	see := func(c any) {
		t.Helper()
		if err := f.Observe(t.Context(), listed.Name, Observation{Differs: "owner", Case: c}); err != nil {
			t.Fatal(err)
		}
	}
	see("late")
	f.clk.Advance(day)
	if out := f.eval(); len(out.Flips) != 1 || !strings.Contains(out.Flips[0].Cause, "intended late-owner 1") {
		t.Fatalf("an excused difference: %+v", out)
	}
	log, err := f.st.Decisions(t.Context(), time.Time{}, f.clk.Now().Add(day))
	if err != nil {
		t.Fatal(err)
	}
	var said []string
	for _, e := range log {
		if e.Uncounted != "" {
			said = append(said, e.Class+": "+e.Uncounted+": "+e.Reason)
		}
	}
	if len(said) != 1 || !strings.HasPrefix(said[0], listed.Name+": intended late-owner: ") ||
		!strings.Contains(said[0], "owner") || !strings.Contains(said[0], "REQ-A1.1") {
		t.Errorf("logged %q, want the one excused difference, its field, entry and requirement", said)
	}

	f = build(t, listed)
	f.rebase(listed, "sha256:a")
	see("late")
	see("later")
	see(nil)
	f.clk.Advance(day)
	f.waits(f.eval(), listed, "unclean", "owner")
	if got := f.one("SELECT seen FROM shadow_tallies WHERE differs='owner'"); got != "2" {
		t.Errorf("%s differences counted, want the two no entry excuses", got)
	}
}

// REQ-H1.14: what an excused difference held is logged and shown in the
// slice's report, one line each with nothing in it a terminal acts on, still
// there once the switch is on; one that says nothing is only tallied.
func TestTheReportShowsWhatAnExcusedDifferenceHeld(t *testing.T) {
	listed := sessions
	listed.Intended = []Intended{{
		Name: "late-owner", Requirement: "REQ-A1.1",
		Excuses: func(c any) bool { return c == "late" },
		Excused: []any{"late"}, NearMiss: []any{"later"},
	}}
	f := build(t, listed)
	f.rebase(listed, "sha256:a")
	for _, o := range []Observation{
		{Differs: "owner", Case: "late", Detail: "pass 2: two  spaces.go"},
		{Differs: "owner", Case: "late", Detail: "x\x1b[2J\nwindow: none open"},
		{Differs: "owner", Case: "late"},
		{Differs: "owner", Case: "later", Detail: "not excused"},
	} {
		if err := f.Observe(t.Context(), listed.Name, o); err != nil {
			t.Fatal(err)
		}
	}
	report := func() {
		t.Helper()
		got, err := f.Report(t.Context(), listed.Name)
		if err != nil {
			t.Fatal(err)
		}
		var lines []string
		for l := range strings.SplitSeq(got, "\n") {
			if strings.HasPrefix(l, "intended late-owner, ") {
				lines = append(lines, l)
			}
		}
		if len(lines) != 2 || !strings.HasSuffix(lines[0], ": pass 2: two  spaces.go") || !strings.HasSuffix(lines[1], ": x[2Jwindow: none open") {
			t.Errorf("the report shows %q", got)
		}
	}
	report()
	// A changed check ends the window that held them.
	f.rebase(listed, "sha256:b")
	if err := f.Observe(t.Context(), listed.Name, Observation{}); err != nil {
		t.Fatal(err)
	}
	report()
	if got, err := f.Report(t.Context(), listed.Name); err != nil || !strings.Contains(got, "\nearlier window: ") {
		t.Errorf("the changed check ended no window: %q, %v", got, err)
	}

	f = build(t, listed)
	f.rebase(listed, "sha256:a")
	for _, d := range []string{"pass 2: two  spaces.go", "x\x1b[2J\nwindow: none open"} {
		if err := f.Observe(t.Context(), listed.Name, Observation{Differs: "owner", Case: "late", Detail: d}); err != nil {
			t.Fatal(err)
		}
	}
	f.clk.Advance(day)
	f.eval()
	if !f.live(listed, "") {
		t.Fatal("the switch did not turn on")
	}
	report()
}

// REQ-H1.14: a switch the operator turned off, or one live everywhere, takes no
// record, so an excused difference is not logged as left out of one; one live
// for a single program still takes it.
func TestAnExcusedDifferenceNoWindowTakesIsNotLogged(t *testing.T) {
	listed := sessions
	listed.Intended = []Intended{{
		Name: "late-owner", Requirement: "REQ-A1.1",
		Excuses: func(c any) bool { return c == "late" },
		Excused: []any{"late"}, NearMiss: []any{"later"},
	}}
	excusals := func(f *fixture) string {
		t.Helper()
		if err := f.Observe(t.Context(), listed.Name, Observation{Differs: "owner", Case: "late"}); err != nil {
			t.Fatal(err)
		}
		return f.one("SELECT count(*) FROM decisions WHERE outcome='excused'")
	}

	f := build(t, listed)
	f.rebase(listed, "sha256:a")
	f.approve("a-1", ActOff, listed.Name)
	if _, err := f.act(ActOff, listed, "a-1"); err != nil {
		t.Fatal(err)
	}
	if got := excusals(f); got != "0" {
		t.Errorf("switched off: %s logged, want none", got)
	}

	f = build(t, listed)
	f.rebase(listed, "sha256:a")
	if got := excusals(f); got != "1" {
		t.Fatalf("on trial: %s logged, want 1", got)
	}
	f.clk.Advance(day)
	f.eval()
	if !f.live(listed, "") {
		t.Fatal("the switch did not turn on")
	}
	if got := excusals(f); got != "1" {
		t.Errorf("live: %s logged, want the trial's one", got)
	}

	listed.Program = "planwright"
	f = build(t, listed)
	f.rebase(listed, "sha256:a")
	excusals(f)
	f.clk.Advance(day)
	f.eval()
	if !f.live(listed, "planwright") || f.live(listed, "") {
		t.Fatal("the first step did not turn on alone")
	}
	if got := excusals(f); got != "2" {
		t.Errorf("live for one program: %s logged, want 2", got)
	}
}

// REQ-H1.14: a showing before the sample is drawn is refused, not taken as one
// with no call waiting.
func TestAShowingWithNoSampleDrawnIsRefused(t *testing.T) {
	f := trial(t, 5, 95)
	err := f.ShowUnjudged(t.Context(), sandboxed.Name, func([]store.ShadowCall) error {
		t.Error("something was shown")
		return nil
	})
	if !errors.Is(err, ErrRefused) || !strings.Contains(err.Error(), "no sample drawn") {
		t.Errorf("got %v, want the refusal", err)
	}
}

// REQ-H1.14: an entry naming no live requirement, or with no excused case, no
// near miss, or either answered wrongly, fails its check.
func TestAnIntendedEntryIsChecked(t *testing.T) {
	good := Intended{Name: "a", Requirement: "REQ-A1.1", Excuses: func(c any) bool { return c == 1 }, Excused: []any{1}, NearMiss: []any{2}}
	live := func(id string) bool { return id == "REQ-A1.1" }
	with := func(edit func(*Intended)) Intended { e := good; edit(&e); return e }
	if err := good.Check(live); err != nil {
		t.Errorf("a good entry: %v", err)
	}
	bad := map[string]Intended{
		"no live requirement":   with(func(e *Intended) { e.Requirement = "REQ-A1.2" }),
		"no excused case":       with(func(e *Intended) { e.Excused = nil }),
		"no near miss":          with(func(e *Intended) { e.NearMiss = nil }),
		"an excused case kept":  with(func(e *Intended) { e.Excused = []any{1, 3} }),
		"a near miss excused":   with(func(e *Intended) { e.NearMiss = []any{1} }),
		"no code to match with": with(func(e *Intended) { e.Excuses = nil }),
	}
	for _, name := range slices.Sorted(maps.Keys(bad)) {
		if err := bad[name].Check(live); err == nil {
			t.Errorf("%s: passed", name)
		}
	}
}

// REQ-H1.14: the slice report shows the window with its uncounted tallies, the
// unread share by session type, the sample and each window ended since.
func TestTheReportShowsTheShareAndTheSample(t *testing.T) {
	f := trial(t, 3, 97)
	says := func(want ...string) {
		t.Helper()
		got, err := f.Report(t.Context(), sandboxed.Name)
		if err != nil {
			t.Fatal(err)
		}
		for _, w := range want {
			if !strings.Contains(got, w) {
				t.Errorf("the report does not say %q:\n%s", w, got)
			}
		}
	}
	says("sandbox-profile: off\n", "clean, uncounted (unread 3)", "unread share 3 of 100 allowed shell calls (tower 3 of 100)", "sample: not drawn")
	f.eval()
	says("sample: 3 drawn ", "(unread by its reviewer 3), not reviewed")
	changed := sandboxed
	changed.Code = "sha256:e"
	if err := f.release(changed).Rebase(t.Context(), sandboxed.Name, "sha256:a"); err != nil {
		t.Fatal(err)
	}
	says("window: none open\n", "earlier window: opened ")
}
