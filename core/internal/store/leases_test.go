package store

import (
	"errors"
	"testing"
)

// REQ-F1.1, REQ-F1.3: a lease is held until its holder gives it back or is
// shown to have exited; no age ends one.
func TestALeaseEndsOnlyWithItsHolder(t *testing.T) {
	s := open(t, options(t))
	ctx := t.Context()
	host := table{100: "a"}
	mine := Lease{Name: "fleet", Token: "t1", Holder: "pid 100", PID: 100, Start: "a"}
	if err := s.TakeLease(ctx, host, mine); err != nil {
		t.Fatal(err)
	}
	next := Lease{Name: "fleet", Token: "t2", Holder: "pid 200", PID: 200, Start: "b"}
	fake(s).Advance(1 << 50)
	if err := s.TakeLease(ctx, host, next); !errors.Is(err, ErrHeld) {
		t.Errorf("an old lease with a live holder was taken: %v", err)
	}
	if err := s.TakeLease(ctx, table{100: "?"}, next); !errors.Is(err, ErrHeld) {
		t.Errorf("a lease whose holder is unclear was taken: %v", err)
	}
	other := next
	other.Name = "spec:alpha"
	if err := s.TakeLease(ctx, host, other); err != nil {
		t.Errorf("another name is held too: %v", err)
	}
	if err := s.TakeLease(ctx, table{100: "reused"}, next); err != nil {
		t.Errorf("a lease whose holder's pid was reused: %v", err)
	}
	// The first holder comes back late and must not clear the second's.
	if err := s.ReleaseLease(ctx, "fleet", "t1"); !errors.Is(err, ErrHeld) {
		t.Errorf("a release by a token that lost the lease: %v", err)
	}
	if err := s.ReleaseLease(ctx, "fleet", "t2"); err != nil {
		t.Fatal(err)
	}
	if err := s.ReleaseLease(ctx, "fleet", "t2"); err != nil {
		t.Errorf("a second release: %v", err)
	}
}

// A lease that names no process is held until it is released or broken.
func TestADetachedLeaseIsNeverTakenForDead(t *testing.T) {
	s := open(t, options(t))
	ctx := t.Context()
	if err := s.TakeLease(ctx, table{}, Lease{Name: "fleet", Token: "detached-1", Holder: "detached"}); err != nil {
		t.Fatal(err)
	}
	if err := s.TakeLease(ctx, table{}, Lease{Name: "fleet", Token: "t2", Holder: "x"}); !errors.Is(err, ErrHeld) {
		t.Errorf("a detached lease was taken: %v", err)
	}
	if err := s.BreakLease(ctx, "fleet"); err != nil {
		t.Fatal(err)
	}
	if err := s.TakeLease(ctx, table{}, Lease{Name: "fleet", Token: "t2", Holder: "x"}); err != nil {
		t.Errorf("after a break: %v", err)
	}
	for _, bad := range []Lease{{Token: "t", Holder: "x"}, {Name: "n", Holder: "x"}, {Name: "n", Token: "t"}, {Name: "n", Token: "t", Holder: "x", PID: 1, Start: "a"}} {
		if err := s.TakeLease(ctx, table{}, bad); err == nil {
			t.Errorf("took %+v", bad)
		}
	}
}
