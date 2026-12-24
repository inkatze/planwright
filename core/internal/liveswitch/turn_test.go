package liveswitch

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"
)

// reads counts the window settings a fixture's mechanism reads, by key.
func (f *fixture) reads() map[string]int {
	n := map[string]int{}
	read := f.opts.Window
	f.opts.Window = func(ctx context.Context, key string) (time.Duration, error) {
		n[key]++
		return read(ctx, key)
	}
	return n
}

// REQ-H1.12: a turn judges the slice it names alone, reading only its window
// setting.
func TestEvaluateJudgesOnlyTheSliceItNames(t *testing.T) {
	f := build(t, question, sessions)
	n := f.reads()
	f.see(question, "")
	f.see(sessions, "")
	f.clk.Advance(3 * day)
	out, err := f.Evaluate(context.Background(), question.Name)
	if err != nil {
		t.Fatal(err)
	}
	if len(out.Flips) != 1 || out.Flips[0].Slice != question.Name || len(out.Waiting) != 0 {
		t.Errorf("a turn naming %s did %+v", question.Name, out)
	}
	if f.live(sessions, "any") {
		t.Errorf("%s turned on in a turn that did not name it", sessions.Name)
	}
	if n[WindowAfterEngine] != 0 || n[WindowDefault] != 1 {
		t.Errorf("read the window settings %v; want %s alone, once", n, WindowDefault)
	}
}

// REQ-H1.15: a turn names its slice, so none passes a slice's own list by: a
// turn naming none is refused, judging, reading and writing nothing.
func TestATurnNamingNoSliceIsRefused(t *testing.T) {
	f := build(t, question)
	n := f.reads()
	f.see(question, "")
	f.clk.Advance(3 * day)
	out, err := f.Evaluate(context.Background(), "")
	if !errors.Is(err, ErrNoSlice) || len(out.Flips)+len(out.Waiting) != 0 || f.live(question, "any") || len(n) != 0 {
		t.Errorf("got %+v, %v, read %v; want ErrNoSlice with nothing judged or read", out, err, n)
	}
}

// A turn naming a slice the mechanism was not built with judges nothing.
func TestEvaluateRefusesAnUnknownSlice(t *testing.T) {
	f := build(t, question)
	n := f.reads()
	f.see(question, "")
	f.clk.Advance(3 * day)
	out, err := f.Evaluate(context.Background(), "no-such-slice")
	if !errors.Is(err, ErrUnknownSlice) || len(out.Flips) != 0 || f.live(question, "any") || len(n) != 0 {
		t.Errorf("got %+v, %v, read %v; want ErrUnknownSlice with nothing judged or read", out, err, n)
	}
}

// Every slice a turn judges comes back once, as a flip, a raise, or a wait
// saying why its switch did not move, so the caller can say what it did and
// tell a slice the turn never reached or could not write.
func TestEvaluateSaysWhyEachSwitchWaits(t *testing.T) {
	opened := epoch.Format(time.RFC3339)
	for _, c := range []struct {
		name  string
		slice Slice
		setup func(f *fixture)
		want  []string
	}{
		{"no window", question, func(*fixture) {}, []string{"no shadow window is open", "next input"}},
		{"still open", question, func(f *fixture) {
			f.see(question, "")
			f.clk.Advance(day)
		}, []string{"opened " + opened, "closes no earlier than " + epoch.Add(2*day).Format(time.RFC3339)}},
		{"unclean", question, func(f *fixture) {
			f.see(question, MustAllowRefusal)
			f.see(question, "")
			f.clk.Advance(3 * day)
		}, []string{"unclean", MustAllowRefusal, "return to its trial"}},
		{"must-allow failing", question, func(f *fixture) {
			f.see(question, "")
			f.clk.Advance(3 * day)
			f.mustAllow = errors.New("case ma-7 is asked")
		}, []string{"closed clean", "must-allow check fails", "case ma-7 is asked"}},
		{"already live", question, func(f *fixture) {
			f.see(question, "")
			f.clk.Advance(3 * day)
			f.eval()
		}, []string{"already live"}},
		{"held by the operator", question, func(f *fixture) {
			f.approve("off-1", ActOff, question.Name)
			if _, err := f.act(ActOff, question, "off-1"); err != nil {
				f.t.Fatal(err)
			}
		}, []string{"the operator turned it off", "return to its trial"}},
		{"second step", profile, func(f *fixture) {
			f.see(profile, "", sessionTypes...)
			f.clk.Advance(4 * day)
			f.eval()
		}, []string{"on for program planwright only", "slice report"}},
		{"types unseen", engine, func(f *fixture) {
			f.see(engine, "", sessionTypes[1:]...)
			f.clk.Advance(4 * day)
		}, []string{"opened " + opened, "no decision yet from " + sessionTypes[0], "raised if it still holds none at " + epoch.Add(6*day).Format(time.RFC3339)}},
		{"types unseen and unclean", engine, func(f *fixture) {
			f.see(engine, FloorDisagreement, sessionTypes[1])
			f.see(engine, "", sessionTypes[2:]...)
			f.clk.Advance(4 * day)
		}, []string{"no decision yet from " + sessionTypes[0], "unclean", FloorDisagreement, "return to its trial"}},
		{"raised", engine, func(f *fixture) {
			f.see(engine, "", sessionTypes[1:]...)
			f.clk.Advance(6 * day)
			if out := f.eval(); len(out.Raised) != 1 {
				f.t.Fatalf("the window was not raised: %+v", out)
			}
		}, []string{"twice its length", "raised on Task 8.1", sessionTypes[0]}},
		{"raised and unclean", engine, func(f *fixture) {
			f.see(engine, FloorDisagreement, sessionTypes[1])
			f.see(engine, "", sessionTypes[2:]...)
			f.clk.Advance(6 * day)
			if out := f.eval(); len(out.Raised) != 1 {
				f.t.Fatalf("the window was not raised: %+v", out)
			}
		}, []string{"raised on Task 8.1", sessionTypes[0], "also unclean", FloorDisagreement, "return to its trial"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			f := build(t, c.slice)
			c.setup(f)
			out := f.eval()
			if len(out.Flips) != 0 || len(out.Raised) != 0 || len(out.Waiting) != 1 || out.Waiting[0].Slice != c.slice.Name {
				t.Fatalf("got %+v; want one wait for %s", out, c.slice.Name)
			}
			for _, w := range c.want {
				if !strings.Contains(out.Waiting[0].Why, w) {
					t.Errorf("the wait %q does not say %q", out.Waiting[0].Why, w)
				}
			}
		})
	}
}

// A slice that flips or is raised is not also a wait.
func TestAFlipOrARaiseIsNoWait(t *testing.T) {
	f := build(t, question, engine)
	f.see(question, "")
	f.see(engine, "", sessionTypes[1:]...)
	f.clk.Advance(6 * day)
	out := f.eval()
	if len(out.Flips) != 1 || out.Flips[0].Slice != question.Name || len(out.Raised) != 1 || len(out.Waiting) != 0 {
		t.Errorf("got %+v; want %s on, %s raised, and no wait", out, question.Name, engine.Name)
	}
	judged := []string{}
	for _, w := range f.eval().Waiting {
		judged = append(judged, w.Slice)
	}
	if !slices.Equal(judged, []string{engine.Name, question.Name}) {
		t.Errorf("the next turn's waits name %v; want both slices in name order", judged)
	}
}

// An unclean window still short of its length says it is unclean, never when
// it closes: it can no longer close clean.
func TestAnUncleanWindowStillOpenSaysSo(t *testing.T) {
	f := build(t, question)
	f.see(question, MustAllowRefusal)
	f.clk.Advance(day)
	out := f.eval()
	if len(out.Waiting) != 1 || !strings.Contains(out.Waiting[0].Why, "unclean") || strings.Contains(out.Waiting[0].Why, "closes no earlier") {
		t.Errorf("got %+v; want an unclean wait with no closing time", out)
	}
}

// REQ-H1.5: a window raised for a session type it never saw also says when a
// difference keeps it from closing clean, to the go-live task and the operator.
func TestARaiseSaysTheWindowIsUnclean(t *testing.T) {
	for _, differs := range []string{"", FloorDisagreement} {
		f := build(t, engine)
		f.see(engine, differs, sessionTypes[1])
		f.see(engine, "", sessionTypes[2:]...)
		f.clk.Advance(6 * day)
		out, reports := f.eval(), f.reports()
		if len(out.Raised) != 1 || len(reports) != 1 {
			t.Fatalf("differing on %q: got %+v and the reports %q; want one raise, reported once", differs, out, reports)
		}
		for _, text := range []string{out.Raised[0].Text, reports[0]} {
			if !strings.Contains(text, "holds no decision from "+sessionTypes[0]) {
				t.Errorf("differing on %q: %q does not name the type missing", differs, text)
			}
			for _, want := range []string{"also unclean", FloorDisagreement, "only a changed check or the operator's return to its trial clears that"} {
				if strings.Contains(text, want) != (differs != "") {
					t.Errorf("differing on %q: %q; want %q only of an unclean window", differs, text, want)
				}
			}
		}
	}
}

// Each way a window's inputs differed is named once, however many session
// types saw it.
func TestADifferenceIsNamedOnce(t *testing.T) {
	f := build(t, engine)
	f.see(engine, FloorDisagreement, sessionTypes...)
	f.clk.Advance(4 * day)
	out := f.eval()
	if len(out.Waiting) != 1 || strings.Count(out.Waiting[0].Why, FloorDisagreement) != 1 {
		t.Errorf("got %+v; want %q named once", out, FloorDisagreement)
	}
}
