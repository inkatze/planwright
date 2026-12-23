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
	next()
	fake(s).Advance(timer - time.Second)
	claim(false, "before an item raised since could be due")
	fake(s).Advance(time.Second)
	claim(true, "when one could be")

	next()
	fake(s).Advance(-48 * time.Hour)
	claim(true, "with the clock set back")
}

// A push that was not made is owed again.
func TestAFailedPushIsMadeAgain(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.mc("mc", "alpha")
	p.worker("w", "alpha", "mc")
	rt := routing("")
	s.raise(t, rt, "p", KindPrompt, "w", "which one?")
	fake(s).Advance(timer)
	pushes := func(want int) {
		t.Helper()
		if ps, err := s.Escalate(t.Context(), rt); err != nil || len(ps) != want {
			t.Errorf("%d pushes, want %d, %v", len(ps), want, err)
		}
	}
	pushes(1)
	pushes(0)
	if err := s.PushFailed(t.Context(), "p"); err != nil {
		t.Fatal(err)
	}
	// Not by every call that comes meanwhile.
	if err := s.NextTurn(t.Context(), rt, timer); err != nil {
		t.Fatal(err)
	}
	for _, want := range []bool{false, true} {
		if got, err := s.ClaimTurn(t.Context(), timer); err != nil || got != want {
			t.Errorf("claimed %t, want %t, %v", got, want, err)
		}
		fake(s).Advance(time.Minute)
	}
	pushes(1)
}
