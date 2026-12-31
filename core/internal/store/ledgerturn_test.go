package store

import (
	"slices"
	"testing"
	"time"
)

// control-plane REQ-J1.3: a message kept aside while the store could not take
// it comes in later under the id and the time it had, once.
func TestAMessageKeptAsideComesInOnce(t *testing.T) {
	s := desk(t)
	at := s.clock.Now().Add(-time.Hour)
	a := Arrival{ID: "req-1798156800000000001", At: at, Session: "mc", Sender: Operator, Kind: FromOperator, Words: "Look at the page."}
	for range 2 {
		r, err := s.Capture(t.Context(), routing("hub"), ledgerOf, a)
		if err != nil || r.ID != a.ID || !r.At.Equal(at) || r.Words != a.Words {
			t.Errorf("captured %+v, %v", r, err)
		}
	}
	if open, err := s.OpenRequests(t.Context(), "alpha"); err != nil || len(open) != 1 || open[0].Wait != time.Hour {
		t.Errorf("open %+v, %v", open, err)
	}
}

func TestASessionIsFoundByItsNameWhenOneHoldsIt(t *testing.T) {
	s := desk(t)
	for _, id := range []string{"w", "mc"} {
		if _, err := s.db.ExecContext(t.Context(), "UPDATE sessions SET name='builder' WHERE id=?", id); err != nil {
			t.Fatal(err)
		}
		got, err := s.NamedSession(t.Context(), "builder")
		if want := map[string]string{"w": "w", "mc": ""}[id]; err != nil || got != want {
			t.Errorf("after naming %s: %q, %v; want %q", id, got, err, want)
		}
	}
}

// control-plane REQ-J1.6, REQ-J1.12: a turn that would end over a request it
// received and left open is recorded once, naming each.
func TestATurnEndingOverAnOpenRequestIsRecorded(t *testing.T) {
	s := desk(t)
	ctx := t.Context()
	first, second := s.types(t, "mc", "Move the card."), s.types(t, "mc", "Thanks.")
	if err := s.CloseNothing(ctx, routing("hub"), second.ID, "mc", "an acknowledgement"); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		got, err := s.HoldTurn(ctx, "mc", "shadow")
		if err != nil || !slices.Equal(got, []string{first.ID}) {
			t.Errorf("held %q, %v", got, err)
		}
	}
	if err := s.EndTurn(ctx, routing("hub"), ledgerOf, "mc", 10, "/t.jsonl"); err != nil {
		t.Fatal(err)
	}
	if got, err := s.HoldTurn(ctx, "mc", "shadow"); err != nil || len(got) != 0 {
		t.Errorf("the next turn held %q, %v", got, err)
	}
	if n, err := s.Holds(ctx, s.clock.Now().Add(-time.Hour)); err != nil || n != 1 {
		t.Errorf("%d turns recorded, %v; want 1", n, err)
	}
	open, err := s.OpenRequests(ctx, "alpha")
	if err != nil || len(open) != 1 || !open[0].PastTurn {
		t.Errorf("open %+v, %v; want it marked as past its turn's end", open, err)
	}
}

func TestARecordIsFoundInItsProgram(t *testing.T) {
	s := desk(t)
	r := s.types(t, "mc", "Move the card.")
	if err := s.PutRule(t.Context(), "r-1", "One gate per change."); err != nil {
		t.Fatal(err)
	}
	if err := s.OpenProduct(t.Context(), WorkProduct{Kind: "follow-up", ID: "f-1", Program: "alpha", Text: "Look again."}); err != nil {
		t.Fatal(err)
	}
	for name, want := range map[string][2]bool{"rule:r-1": {true, true}, "follow-up:f-1": {true, false}, "request:" + r.ID: {true, false},
		"rule:r-2": {}, "follow-up:f-2": {}, "request:req-9": {}} {
		for i, program := range []string{"alpha", "beta"} {
			if got, err := s.HasRecord(t.Context(), program, name); err != nil || got != want[i] {
				t.Errorf("%s in %s: %v, %v", name, program, got, err)
			}
		}
	}
	for _, name := range []string{"", "rule", "rule:", "word:x"} {
		if _, err := s.HasRecord(t.Context(), "alpha", name); err == nil {
			t.Errorf("%q names a record", name)
		}
	}
}
