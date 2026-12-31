package liveswitch

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

// uncoded is a slice registered with no digest of its own code.
func uncoded(s Slice) Slice {
	s.Code = ""
	return s
}

// other is the mechanism of an executable whose slice holds other code, over
// the fixture's store.
func (f *fixture) other(s Slice) *Mechanism {
	f.t.Helper()
	s.Code = "sha256:d"
	o := f.opts
	o.Slices = []Slice{s}
	m, err := New(f.st, o)
	if err != nil {
		f.t.Fatal(err)
	}
	return m
}

// waits is the one wait an outcome holds, for the slice, saying each word.
func (f *fixture) waits(out Outcome, s Slice, says ...string) {
	f.t.Helper()
	if len(out.Flips) != 0 || len(out.Waiting) != 1 || out.Waiting[0].Slice != s.Name {
		f.t.Fatalf("got %+v; want one wait for %s", out, s.Name)
	}
	for _, w := range says {
		if !strings.Contains(out.Waiting[0].Why, w) {
			f.t.Errorf("the wait %q does not say %q", out.Waiting[0].Why, w)
		}
	}
}

// REQ-H1.5, REQ-H1.6: the core turns a switch on only for the version of the
// check that was tested this turn; a slice recorded under another version is
// held, saying both, and goes on once that version is the one tested.
func TestASwitchTurnsOnOnlyForTheVersionTested(t *testing.T) {
	recorded, other := question.version("sha256:a"), "code sha256:d; rules sha256:a"
	f := build(t, question)
	f.see(question, "")
	f.clk.Advance(3 * day)
	out, err := f.other(question).Evaluate(context.Background(), question.Name)
	if err != nil {
		t.Fatal(err)
	}
	f.waits(out, question, "closed clean", recorded, other)
	f.rules = "sha256:b"
	f.waits(f.eval(), question, "closed clean", recorded, question.version("sha256:b"))
	if f.live(question, "") || len(f.logged()) != 0 || len(f.reports()) != 0 {
		t.Error("a held slice was turned on, logged or reported")
	}
	f.rules = "sha256:a"
	if out := f.eval(); len(out.Flips) != 1 || !f.live(question, "") {
		t.Errorf("the version tested did not go on: %+v", out)
	}
}

// The second step of a two-step switch is held to the version tested too.
func TestASecondStepTurnsOnOnlyForTheVersionTested(t *testing.T) {
	f := build(t, profile)
	f.see(profile, "", sessionTypes...)
	f.clk.Advance(4 * day)
	f.eval()
	if err := f.RecordReport(context.Background(), profile.Name, "sha256:r"); err != nil {
		t.Fatal(err)
	}
	out, err := f.other(profile).Evaluate(context.Background(), profile.Name)
	if err != nil {
		t.Fatal(err)
	}
	f.waits(out, profile, "closed clean", "sha256:d")
	if f.live(profile, "dotfiles") || !f.live(profile, "planwright") {
		t.Error("the held second step moved the switch")
	}
	if out := f.eval(); len(out.Flips) != 1 || !f.live(profile, "dotfiles") {
		t.Errorf("second step: %+v", out)
	}
}

// Each slice is held to its own rules, which are handed what the must-allow
// check judged; rules that cannot be read hold their own slice alone.
func TestEachSliceIsHeldToItsOwnRules(t *testing.T) {
	f := build(t, engine, profile, question)
	own := map[string]string{engine.Name: "sha256:a", profile.Name: "", question.Name: "sha256:q"}
	for _, s := range []Slice{engine, profile, question} {
		f.rebase(s, own[s.Name])
	}
	f.see(engine, "", sessionTypes...)
	f.see(profile, "", sessionTypes...)
	f.see(question, "")
	f.clk.Advance(4 * day)
	f.opts.Rules = func(_ context.Context, slice, judged string) (string, error) {
		switch slice {
		case engine.Name:
			return judged, nil
		case question.Name:
			return "", errors.New("the rule file is gone")
		}
		return own[slice], nil
	}
	out := f.eval()
	if len(out.Flips) != 2 || !f.live(engine, "") || !f.live(profile, "planwright") {
		t.Errorf("flips %+v; want %s and %s on", out.Flips, engine.Name, profile.Name)
	}
	if f.live(question, "") || len(out.Waiting) != 1 || out.Waiting[0].Slice != question.Name ||
		!strings.Contains(out.Waiting[0].Why, "the rule file is gone") {
		t.Errorf("waits %+v; want %s held, saying its rules could not be read", out.Waiting, question.Name)
	}
}

// The versions are compared under the write lock: one recorded after the turn
// read the rules still holds the slice.
func TestAVersionRecordedDuringATurnHoldsTheSlice(t *testing.T) {
	f := build(t, question)
	f.see(question, "")
	f.clk.Advance(3 * day)
	read := f.opts.Rules
	f.opts.Rules = func(ctx context.Context, slice, judged string) (string, error) {
		if err := f.st.UpdateSwitch(ctx, slice, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
			return &store.SwitchWrite{State: sw.State, Version: "code sha256:d"}, nil
		}); err != nil {
			t.Fatal(err)
		}
		return read(ctx, slice, judged)
	}
	f.waits(f.eval(), question, "code sha256:d")
	if f.live(question, "") {
		t.Error("the slice went live under a version recorded during the turn")
	}
}

// A slice with no digest of its own code, or with no version recorded, names
// no check that was tested, so it never goes on.
func TestASliceWithNoVersionNeverTurnsOn(t *testing.T) {
	for says, s := range map[string]Slice{"registered with no digest of its own code": uncoded(question), "no version of its check is recorded": question} {
		t.Run(says, func(t *testing.T) {
			f := build(t, s)
			if err := f.Observe(context.Background(), s.Name, Observation{}); err != nil {
				t.Fatal(err)
			}
			f.clk.Advance(3 * day)
			f.waits(f.eval(), s, "closed clean", says)
			if f.live(s, "") {
				t.Error("the slice is live")
			}
		})
	}
}

// unused reports whether the approval record a-1 is still unused.
func (f *fixture) unused() bool {
	f.t.Helper()
	return f.one("SELECT used IS NULL FROM approvals WHERE id='a-1'") == "1"
}

// REQ-H1.5: the operator's early go-live turns a slice on only for the version
// that was tested, on a record naming that same version; a refusal over another
// version says both, and every refusal leaves the record unused.
func TestAnEarlyGoLiveTurnsOnOnlyTheVersionTested(t *testing.T) {
	f := build(t, question)
	f.see(question, "")
	f.approve("a-1", ActOn, question.Name)
	refused := func(m *Mechanism, says ...string) {
		t.Helper()
		_, err := m.Act(context.Background(), Request{Act: ActOn, Slice: question.Name, Approval: "a-1", Commit: commit})
		if !errors.Is(err, ErrRefused) || errors.Is(err, store.ErrNoApproval) {
			t.Fatalf("the act came back as %v; want a refusal on its own rules", err)
		}
		for _, w := range says {
			if !strings.Contains(err.Error(), w) {
				t.Errorf("the refusal %q does not say %q", err, w)
			}
		}
		if f.live(question, "") || !f.unused() || len(f.logged()) != 0 {
			t.Error("a refused go-live turned the switch on, used its record or logged a flip")
		}
	}
	refused(f.other(question), commit, "code sha256:d; rules sha256:a")
	f.rules = "sha256:b"
	refused(f.Mechanism, commit, question.version("sha256:b"))
	read := f.opts.Rules
	f.opts.Rules = func(context.Context, string, string) (string, error) { return "", errors.New("the rule file is gone") }
	refused(f.Mechanism, "the version of its check cannot be told: the rule file is gone")
	f.opts.Rules, f.rules = read, "sha256:a"
	if flip, err := f.act(ActOn, question, "a-1"); err != nil || flip.To != "on" || !f.live(question, "") {
		t.Errorf("the version tested did not go on: %+v, %v", flip, err)
	}
}

// A go-live or a return to the trial is held to the version its record names:
// one recorded since leaves the switch and the record as they were.
func TestAnActNeedsTheVersionItsRecordNames(t *testing.T) {
	for _, act := range []string{ActOn, ActTrial} {
		t.Run(act, func(t *testing.T) {
			f := build(t, question)
			f.see(question, MustAllowRefusal)
			f.approve("a-1", act, question.Name)
			f.rules = "sha256:b"
			f.rebase(question, f.rules)
			before := len(f.logged())
			_, err := f.act(act, question, "a-1")
			if !errors.Is(err, ErrRefused) || !strings.Contains(err.Error(), commit) || !strings.Contains(err.Error(), question.version("sha256:b")) {
				t.Errorf("the act came back as %v; want a refusal naming both versions", err)
			}
			if !f.unused() || len(f.logged()) != before || f.live(question, "") {
				t.Error("the refused act used its record, logged a flip or moved the switch")
			}
		})
	}
}

// The operator's go-live compares the version under the write lock too: one
// recorded while the act tests its own is refused, the record left unused.
func TestAVersionRecordedDuringAGoLiveRefusesIt(t *testing.T) {
	f := build(t, question)
	f.see(question, "")
	f.approve("a-1", ActOn, question.Name)
	read := f.opts.Rules
	f.opts.Rules = func(ctx context.Context, slice, judged string) (string, error) {
		if err := f.Rebase(ctx, slice, "sha256:b"); err != nil {
			t.Fatal(err)
		}
		return read(ctx, slice, judged)
	}
	if _, err := f.act(ActOn, question, "a-1"); !errors.Is(err, ErrRefused) || !strings.Contains(err.Error(), question.version("sha256:b")) {
		t.Errorf("the act came back as %v; want a refusal naming the version recorded meanwhile", err)
	}
	if f.live(question, "") || !f.unused() {
		t.Error("the refused go-live turned the switch on or used its record")
	}
}

// An early go-live whose turn ends while its rules are read comes back as the
// turn's own error, not as a refusal.
func TestAGoLiveEndedWhileItsRulesAreReadIsNotARefusal(t *testing.T) {
	f := build(t, question)
	f.see(question, "")
	f.approve("a-1", ActOn, question.Name)
	ctx, end := context.WithCancel(context.Background())
	defer end()
	f.opts.Rules = func(context.Context, string, string) (string, error) {
		end()
		return "", errors.New("signal: killed")
	}
	_, err := f.Act(ctx, Request{Act: ActOn, Slice: question.Name, Approval: "a-1", Commit: commit})
	if !errors.Is(err, context.Canceled) || errors.Is(err, ErrRefused) {
		t.Errorf("the act came back as %v", err)
	}
	if f.live(question, "") || !f.unused() {
		t.Error("the ended go-live turned the switch on or used its record")
	}
}

// The operator's switch off never waits on a version: it goes through, and
// holds the switch off, over a version recorded since its record was written,
// whether that version is still in its trial or has gone live.
func TestASwitchOffIsNotHeldToAVersion(t *testing.T) {
	for _, live := range []bool{false, true} {
		f := build(t, question)
		f.see(question, "")
		f.approve("a-1", ActOff, question.Name)
		f.rules = "sha256:b"
		f.rebase(question, f.rules)
		f.see(question, "")
		if live {
			f.clk.Advance(3 * day)
			f.eval()
		}
		if f.live(question, "") != live {
			t.Fatalf("the later version is live: %v, want %v", !live, live)
		}
		if _, err := f.act(ActOff, question, "a-1"); err != nil || f.live(question, "") || f.unused() {
			t.Errorf("a later version live %v: the switch off came back as %v", live, err)
		}
		f.see(question, "")
		f.clk.Advance(30 * day)
		if out := f.eval(); len(out.Flips) != 0 || f.live(question, "") {
			t.Errorf("a later version live %v: the switch turned back on: %+v", live, out)
		}
	}
}
