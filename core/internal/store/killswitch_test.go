package store

import (
	"errors"
	"testing"
)

// REQ-H1.3: the kill switch is thrown only on an operator approval record
// naming the throw, and the throw is logged and reported.
func TestTheKillSwitchIsThrownOnlyOnARecord(t *testing.T) {
	s := open(t, options(t))
	ctx := t.Context()
	thrown := func() bool {
		t.Helper()
		on, err := s.KillSwitchThrown(ctx)
		if err != nil {
			t.Fatal(err)
		}
		return on
	}
	if thrown() {
		t.Fatal("a new store's kill switch is thrown")
	}
	s.approval(t, "rec-other", ActKillSwitchReset, KillSwitchTarget, commitA)
	for name, id := range map[string]string{"no record": "", "a missing record": "rec-none", "a record for another act": "rec-other"} {
		if err := s.ThrowKillSwitch(ctx, id, commitA); !errors.Is(err, ErrNoApproval) {
			t.Errorf("%s: %v", name, err)
		}
	}
	if thrown() {
		t.Fatal("a throw without its record threw the switch")
	}
	s.approval(t, "rec-throw", ActKillSwitch, KillSwitchTarget, commitA)
	if err := s.ThrowKillSwitch(ctx, "rec-throw", commitA); err != nil {
		t.Fatal(err)
	}
	if !thrown() {
		t.Fatal("the switch is not thrown")
	}
	if n := s.one(t, "SELECT count(*) FROM events WHERE kind=? AND body LIKE '%kill switch%'", OperatorReport); n != "1" {
		t.Errorf("the throw was reported %s times", n)
	}
	if err := s.ThrowKillSwitch(ctx, "rec-throw", commitA); !errors.Is(err, ErrNoApproval) {
		t.Errorf("a used record threw again: %v", err)
	}
	s.approval(t, "rec-reset", ActKillSwitchReset, KillSwitchTarget, commitA)
	if err := s.ResetKillSwitch(ctx, "rec-reset", commitA); err != nil || thrown() {
		t.Errorf("the reset: %v, thrown %v", err, thrown())
	}
	if n := s.one(t, "SELECT count(*) FROM decisions"); n != "2" {
		t.Errorf("the throw and the reset logged %s entries", n)
	}
}
