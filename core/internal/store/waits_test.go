package store

import (
	"testing"
	"time"
)

// waiting is a desk whose worker w began a wait and ended its turn.
func waiting(t *testing.T, w Wait) *Store {
	t.Helper()
	s := desk(t)
	w.Session = "w"
	if err := s.BeginWait(t.Context(), w); err != nil {
		t.Fatal(err)
	}
	return s
}

func (s *Store) wait(t *testing.T) Wait {
	t.Helper()
	ws, err := s.Waits(t.Context())
	if err != nil || len(ws) != 1 {
		t.Fatalf("waits %+v, %v", ws, err)
	}
	return ws[0]
}

// REQ-G1.7: a wait is over at its time or at its event, and its worker may be
// ended once the turn it began in has.
func TestAWaitIsOverAtItsTimeOrEvent(t *testing.T) {
	s := waiting(t, Wait{Until: time.Time{}, Event: "ci pr:12", Reason: "The checks."})
	if w := s.wait(t); w.TurnEnded || w.Over != "" || w.Reason != "The checks." {
		t.Fatalf("a wait just begun: %+v", w)
	}
	if err := s.EndTurn(t.Context(), routing("hub"), ledgerOf, "w", 1, "p"); err != nil {
		t.Fatal(err)
	}
	if w := s.wait(t); !w.TurnEnded || w.Over != "" {
		t.Fatalf("its turn over: %+v", w)
	}
	s.gate(t, Event{Session: "w", Kind: "ci", Subject: "pr:11", Version: "a", Seq: 1, Class: "routine", Body: "green"}, deliver)
	if w := s.wait(t); w.Over != "" {
		t.Fatalf("over at another event: %+v", w)
	}
	s.gate(t, Event{Session: "w", Kind: "ci", Subject: "pr:12", Version: "a", Seq: 1, Class: "routine", Body: "green"}, deliver)
	if w := s.wait(t); w.Over != "ci pr:12" {
		t.Errorf("not over at its event: %+v", w)
	}
	s = desk(t)
	until := s.clock.Now().Add(2 * time.Hour)
	if err := s.BeginWait(t.Context(), Wait{Session: "w", Until: until, Reason: "The window."}); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(2*time.Hour - time.Second)
	if w := s.wait(t); w.Over != "" {
		t.Fatalf("over early: %+v", w)
	}
	fake(s).Advance(time.Second)
	if w := s.wait(t); w.Over == "" {
		t.Errorf("not over at its time: %+v", w)
	}
}

// REQ-G1.7: only a worker nobody types into can be ended for a wait.
func TestOnlyAWorkerWaits(t *testing.T) {
	s := desk(t)
	for _, w := range []Wait{
		{Session: "mc", Event: "ci", Reason: "r"}, {Session: "nobody", Event: "ci", Reason: "r"},
		{Session: "w", Reason: "r"}, {Session: "w", Event: "ci", Until: s.clock.Now(), Reason: "r"}, {Session: "w", Event: "ci"},
	} {
		if err := s.BeginWait(t.Context(), w); err == nil {
			t.Errorf("began %+v", w)
		}
	}
}

// REQ-G1.7: the worker launched after a wait takes the place of the one that
// waited: its row, its requests, its question and the items it was not given
// in the brief.
func TestTheNextWorkerTakesItsPlace(t *testing.T) {
	s, ctx := waiting(t, Wait{Event: "ci", Reason: "The checks."}), t.Context()
	if err := s.exec(ctx, "UPDATE sessions SET unit='demo/1', branch='b1', serves='request:req-1' WHERE id='w'"); err != nil {
		t.Fatal(err)
	}
	r := s.types(t, "w", "Rename it.")
	s.ask(t, mergeAsk("q"))
	for _, id := range []string{"m1", "m2"} {
		if _, err := s.Send(ctx, id, "mc", "w", "note "+id); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.TakePlace(ctx, "w", "w2", Launch{Root: "/r", Scratch: "/s"}, []string{"m1"}); err != nil {
		t.Fatal(err)
	}
	row, err := s.Worker(ctx, "w2")
	if err != nil || row.Unit != "demo/1" || row.Branch != "b1" || row.OwnerRole != "alpha" || row.Program != "alpha" || row.State != LiveState {
		t.Fatalf("the next worker's row: %+v, %v", row, err)
	}
	if got := s.one(t, "SELECT state FROM sessions WHERE id='w'"); got != RetiredState {
		t.Errorf("the one that waited is %s", got)
	}
	if got := s.request(t, r.ID); got.Owner != SessionOwner("w2") {
		t.Errorf("its request is with %s", got.Owner)
	}
	if s.one(t, "SELECT state FROM inbox_items WHERE id='m1'") != "read" || s.one(t, "SELECT owner FROM inbox_items WHERE id='m2'") != SessionOwner("w2") {
		t.Error("an item was given twice or lost")
	}
	if got := s.one(t, "SELECT session FROM asks WHERE id='q'"); got != "w2" {
		t.Errorf("its question is asked by %s", got)
	}
	if ws, _ := s.Waits(ctx); len(ws) != 0 {
		t.Errorf("the wait stays: %+v", ws)
	}
}
