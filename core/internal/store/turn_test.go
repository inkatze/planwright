package store

import (
	"testing"
	"time"
)

// REQ-F1.7: of the calls that find the turn due one takes it, the next is due
// when the first open timer is, and a turn that died is taken again.
func TestTheTurnIsDueWithTheFirstTimer(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.mc("mc", "alpha")
	p.worker("w", "alpha", "mc")
	rt := routing("")
	const hold = time.Minute
	claim := func(want bool, when string) {
		t.Helper()
		if got, err := s.ClaimTurn(t.Context(), hold); err != nil || got != want {
			t.Errorf("%s: claimed %t, %v", when, got, err)
		}
	}
	next := func() {
		t.Helper()
		if err := s.NextTurn(t.Context(), rt, 10*timer); err != nil {
			t.Fatal(err)
		}
	}
	claim(true, "the first call")
	claim(false, "a second call while the turn runs")
	fake(s).Advance(hold)
	claim(true, "after a turn that set no next one")

	s.raise(t, rt, "p", KindPrompt, "w", "which one?")
	fake(s).Advance(timer / 2)
	next()
	claim(false, "before the timer")
	fake(s).Advance(timer / 2)
	claim(true, "at the timer")

	if _, err := s.Escalate(t.Context(), rt); err != nil {
		t.Fatal(err)
	}
	if got := s.waiting(t); len(got) != 1 {
		t.Fatalf("the pushes owed are %v, want one", got)
	}
	if err := s.Notified(t.Context(), "p"); err != nil {
		t.Fatal(err)
	}
	next()
	fake(s).Advance(timer - time.Second)
	claim(false, "before an item raised since could be due")
	fake(s).Advance(time.Second)
	claim(true, "when one could be")

	next()
	fake(s).Advance(-48 * time.Hour)
	claim(true, "with the clock set back")
}

// A push that was not made brings the next turn no later than it may be tried
// again.
func TestAFailedPushBringsTheNextTurn(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.mc("mc", "alpha")
	p.worker("w", "alpha", "mc")
	rt := routing("")
	s.raise(t, rt, "p", KindPrompt, "w", "which one?")
	fake(s).Advance(timer)
	if _, err := s.Escalate(t.Context(), rt); err != nil {
		t.Fatal(err)
	}
	owed := func(want int) {
		t.Helper()
		if got := s.waiting(t); len(got) != want {
			t.Fatalf("the pushes owed are %v, want %d", got, want)
		}
	}
	claim := func(want bool) {
		t.Helper()
		if got, err := s.ClaimTurn(t.Context(), timer); err != nil || got != want {
			t.Errorf("claimed %t, want %t, %v", got, want, err)
		}
	}
	next := func() {
		t.Helper()
		if err := s.NextTurn(t.Context(), rt, timer); err != nil {
			t.Fatal(err)
		}
	}
	owed(1)
	next()
	fake(s).Advance(redeliver - time.Second)
	claim(false)
	fake(s).Advance(time.Second)
	claim(true)
	owed(1)
	if err := s.Notified(t.Context(), "p"); err != nil {
		t.Fatal(err)
	}
	next()
	fake(s).Advance(redeliver)
	claim(false)
}

// A turn that comes for another reason puts no failed push off: it is tried
// again an interval after it was tried.
func TestAnotherTurnPutsNoFailedPushOff(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.mc("mc", "alpha")
	p.worker("w", "alpha", "mc")
	rt := Routing{Timer: timer, Redeliver: 5 * time.Minute}
	s.raise(t, rt, "p", KindPrompt, "w", "which one?")
	fake(s).Advance(timer)
	if _, err := s.Escalate(t.Context(), rt); err != nil {
		t.Fatal(err)
	}
	if ps, err := s.Notifications(t.Context(), rt, 1); err != nil || len(ps) != 1 {
		t.Fatalf("claimed %v, %v", ps, err)
	}
	fake(s).Advance(3 * time.Minute)
	if err := s.NextTurn(t.Context(), rt, timer); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(2 * time.Minute)
	if due, err := s.ClaimTurn(t.Context(), timer); err != nil || !due {
		t.Errorf("the turn is due %t when the push may be tried again, %v", due, err)
	}
}
