package store

import (
	"testing"
	"time"
)

// A pass runs once an interval, whoever asks and however often.
func TestAPassIsTakenOnceAnInterval(t *testing.T) {
	s := open(t, options(t))
	take := func(name string) bool {
		t.Helper()
		ok, err := s.TakePass(t.Context(), name, time.Hour)
		if err != nil {
			t.Fatal(err)
		}
		return ok
	}
	if !take("collect") || take("collect") || !take("other") {
		t.Error("a pass was taken twice, or one name held another")
	}
	fake(s).Advance(time.Hour)
	if !take("collect") {
		t.Error("the next interval's pass was refused")
	}
	// A clock set back must not hold every pass until it catches up.
	fake(s).Advance(-24 * time.Hour)
	if !take("collect") {
		t.Error("a pass waits for a clock that was set back")
	}
}

// REQ-F1.5: a candidate left running is counted over the intervals it stays
// one, and forgotten once it is none.
func TestACandidateIsCountedWhileItStaysOne(t *testing.T) {
	s := open(t, options(t))
	count := func() int {
		t.Helper()
		n, err := s.CountCandidate(t.Context(), "w", "unclear")
		if err != nil {
			t.Fatal(err)
		}
		return n
	}
	if a, b := count(), count(); a != 1 || b != 2 {
		t.Errorf("counted %d, then %d", a, b)
	}
	if err := s.ForgetCandidate(t.Context(), "w"); err != nil {
		t.Fatal(err)
	}
	if n := count(); n != 1 {
		t.Errorf("a new candidate starts at %d", n)
	}
}

// REQ-F1.5: a report about a worker goes to the worker's own owner.
func TestAReportAboutAWorkerGoesToItsOwner(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.mc("mc", "alpha")
	p.worker("w", "alpha", "mc")
	it, err := s.RaiseAbout(t.Context(), routing(""), "left:w:1", "w", "whether it runs is unclear")
	if err != nil || it.Owner != RoleOwner("alpha") || it.Kind != KindFailure || it.Source != CoreSource {
		t.Errorf("raised %+v, %v", it, err)
	}
	// It is the core's word, not the worker's, so it holds no retire.
	if err := s.Retire(t.Context(), "w"); err != nil {
		t.Errorf("the report holds its worker's retire: %v", err)
	}
	if again, err := s.RaiseAbout(t.Context(), routing(""), "left:w:1", "w", "again"); err != nil || again.Body != it.Body {
		t.Errorf("raised twice by one id: %+v, %v", again, err)
	}
	if _, err := s.RaiseAbout(t.Context(), routing(""), "x", "none", "x"); err == nil {
		t.Error("raised about a session with no row")
	}
}
