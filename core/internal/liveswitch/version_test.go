package liveswitch

import (
	"context"
	"errors"
	"strings"
	"testing"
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
	out, err := f.other(question).Evaluate(context.Background())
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
	if err := f.RecordReport(context.Background(), profile.Name); err != nil {
		t.Fatal(err)
	}
	out, err := f.other(profile).Evaluate(context.Background())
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
