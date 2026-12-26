package admission

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
)

const name = "mc-alpha-worker-0123456789"

// desk is a check over readings a test sets, and what it recorded and raised.
type desk struct {
	usage, bound, landing Reading
	asked                 []string
	recorded, raised      []string
	recordErr, raiseErr   error
}

func newDesk() *desk {
	return &desk{usage: Reading{State: Clear}, bound: Reading{State: Clear}, landing: Reading{State: Clear}}
}

func (d *desk) check() *Check {
	read := func(input string, r *Reading) func(context.Context, Ask) Reading {
		return func(context.Context, Ask) Reading {
			d.asked = append(d.asked, input)
			return *r
		}
	}
	return &Check{
		Usage: read(Usage, &d.usage), Bound: read(Bound, &d.bound), Landing: read(Landing, &d.landing),
		Record: func(_ context.Context, _ Ask, r Reading) error {
			if d.recordErr == nil {
				d.recorded = append(d.recorded, r.Input)
			}
			return d.recordErr
		},
		Raise: func(_ context.Context, _ Ask, r Reading) error {
			d.raised = append(d.raised, r.Input)
			return d.raiseErr
		},
	}
}

func worker() Ask { return Ask{Program: "alpha", Name: name, Kind: "worker"} }

func held(why string) Reading { return Reading{State: Held, Why: why} }

func inputs(rs []Reading) string {
	var out []string
	for _, r := range rs {
		out = append(out, r.Input)
	}
	return strings.Join(out, " ")
}

func admit(t *testing.T, d *desk, a Ask) Verdict {
	t.Helper()
	v, err := d.check().Admit(t.Context(), a)
	if err != nil {
		t.Fatal(err)
	}
	return v
}

func TestALaunchNothingHoldsIsAdmitted(t *testing.T) {
	d := newDesk()
	if v := admit(t, d, worker()); !v.Admitted() || v.Message(name) != "" {
		t.Errorf("held: %+v", v)
	}
	if len(d.recorded)+len(d.raised) != 0 {
		t.Errorf("recorded %q and raised %q for a launch nothing held", d.recorded, d.raised)
	}
}

// core-rewrite REQ-G1.16: one refusal names every input that held.
func TestALaunchHeldByTwoInputsGetsOneRefusalNamingBoth(t *testing.T) {
	d := newDesk()
	d.usage, d.landing = held("the weekly usage window is at 95%"), held("3 pull requests are not ready to merge")
	v := admit(t, d, worker())
	if v.Admitted() || inputs(v.Holds) != "usage landing" {
		t.Fatalf("holds %q", inputs(v.Holds))
	}
	msg := v.Message(name)
	for _, want := range []string{name, d.usage.Why, d.landing.Why, "--operator-asked", "mc-usage.sh enqueue"} {
		if strings.Count(msg, want) != 1 {
			t.Errorf("the refusal names %q %d times: %s", want, strings.Count(msg, want), msg)
		}
	}
	if strings.Contains(msg, "\n") {
		t.Errorf("the refusal is more than one line: %q", msg)
	}
	if len(d.raised) != 0 {
		t.Errorf("raised %q for inputs that were read", d.raised)
	}
}

// core-rewrite REQ-A1.3, REQ-G1.16: an unreadable input holds and is raised.
func TestAnUnreadableInputHoldsAndRaisesAnEvent(t *testing.T) {
	for _, input := range []string{Usage, Bound, Landing} {
		for _, asked := range []bool{false, true} {
			d := newDesk()
			*map[string]*Reading{Usage: &d.usage, Bound: &d.bound, Landing: &d.landing}[input] = Reading{State: Unreadable, Why: "it is torn"}
			a := worker()
			a.OperatorAsked = asked
			v := admit(t, d, a)
			if v.Admitted() || inputs(v.Holds) != input {
				t.Errorf("%s unreadable, asked %v: holds %q", input, asked, inputs(v.Holds))
			}
			if !slices.Equal(d.raised, []string{input}) {
				t.Errorf("%s unreadable, asked %v: raised %q", input, asked, d.raised)
			}
			if msg := v.Message(name); strings.Contains(msg, "--operator-asked") || !strings.Contains(msg, "it is torn") {
				t.Errorf("%s unreadable, asked %v: %s", input, asked, msg)
			}
			if len(d.recorded) != 0 {
				t.Errorf("%s unreadable, asked %v: recorded a pass of %q", input, asked, d.recorded)
			}
		}
	}
}

// A launch refused for one input passes no other, so no pass is recorded.
func TestARefusedLaunchRecordsNoPass(t *testing.T) {
	d := newDesk()
	d.usage, d.bound = held("u"), Reading{State: Unreadable, Why: "torn"}
	a := worker()
	a.OperatorAsked = true
	if v := admit(t, d, a); inputs(v.Holds) != "bound" || len(d.recorded) != 0 {
		t.Errorf("holds %q, recorded %q", inputs(v.Holds), d.recorded)
	}
}

// A reading in no state the check knows is one it could not read.
func TestAReadingInAnUnknownStateHolds(t *testing.T) {
	for _, s := range []State{"", "maybe"} {
		d := newDesk()
		d.bound.State = s
		if v := admit(t, d, worker()); v.Admitted() || len(v.Holds) != 1 || v.Holds[0].State != Unreadable {
			t.Errorf("state %q: %+v", s, v)
		}
	}
}

func TestAnEventThatCannotBeRaisedStillHolds(t *testing.T) {
	d := newDesk()
	d.usage, d.raiseErr = Reading{State: Unreadable, Why: "gone"}, errors.New("the event store is full")
	v, err := d.check().Admit(t.Context(), worker())
	if v.Admitted() || !errors.Is(err, d.raiseErr) {
		t.Errorf("%+v, %v", v, err)
	}
}

func TestAnOperatorAskedLaunchPassesEveryHoldRecordedFirst(t *testing.T) {
	d := newDesk()
	d.usage, d.bound, d.landing = held("u"), held("b"), held("l")
	a := worker()
	a.OperatorAsked = true
	v := admit(t, d, a)
	if !v.Admitted() || inputs(v.Passed) != "usage bound landing" || !slices.Equal(d.recorded, []string{Usage, Bound, Landing}) {
		t.Errorf("%+v, recorded %q", v, d.recorded)
	}
}

func TestAnOperatorAskedLaunchWhosePassCannotBeRecordedIsRefused(t *testing.T) {
	d := newDesk()
	d.bound, d.recordErr = held("b"), errors.New("no space")
	a := worker()
	a.OperatorAsked = true
	v := admit(t, d, a)
	if v.Admitted() || inputs(v.Holds) != Bound || !strings.Contains(v.Message(name), "could not be recorded") {
		t.Errorf("%+v: %s", v, v.Message(name))
	}
}

func TestEachKindIsHeldByItsOwnInputs(t *testing.T) {
	for kind, want := range map[string]string{
		"worker": "usage bound landing", "reviewer": "usage bound landing", "ad-hoc": "usage bound landing",
		"tower": "usage", "orchestrator": "usage", "mission-control": "",
	} {
		d := newDesk()
		d.usage, d.bound, d.landing = held("u"), held("b"), held("l")
		a := worker()
		a.Kind = kind
		if v := admit(t, d, a); inputs(v.Holds) != want || strings.Join(d.asked, " ") != want {
			t.Errorf("%s: held by %q, read %q, want %q", kind, inputs(v.Holds), d.asked, want)
		}
	}
}

func TestAnUnknownKindIsRefused(t *testing.T) {
	d := newDesk()
	a := worker()
	a.Kind = "helper"
	if v, err := d.check().Admit(t.Context(), a); err == nil || v.Admitted() {
		t.Errorf("%+v, %v", v, err)
	}
}

func TestALaunchOntoAnOpenPullRequestIsNotHeldByLanding(t *testing.T) {
	d := newDesk()
	d.landing = held("l")
	a := worker()
	a.Pull = "7"
	if v := admit(t, d, a); !v.Admitted() || slices.Contains(d.asked, Landing) {
		t.Errorf("%+v, read %q", v, d.asked)
	}
}
