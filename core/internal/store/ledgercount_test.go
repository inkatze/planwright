package store

import (
	"testing"
	"time"
)

// control-plane REQ-J1.11, REQ-J1.12: each local day's requests, how each
// closed, those raised as unanswered, and what the hold and the take's refusal
// would have stopped.
func TestTheLedgersDaysAreCounted(t *testing.T) {
	s := desk(t)
	ctx := t.Context()
	r := s.types(t, "mc", "Move the card.")
	thanks := s.types(t, "mc", "Thanks.")
	if err := s.CloseNothing(ctx, routing("hub"), thanks.ID, "mc", "an acknowledgement"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.HoldTurn(ctx, "mc", "shadow"); err != nil {
		t.Fatal(err)
	}
	if err := s.exec(ctx, "INSERT INTO takes_refused (program,session,records,mode,at) VALUES ('alpha','mc-next',?,'shadow',?)", "request:"+r.ID, s.clock.Now().Unix()); err != nil {
		t.Fatal(err)
	}
	if err := s.exec(ctx, "UPDATE requests SET overdue=? WHERE id=?", s.clock.Now().Unix(), r.ID); err != nil {
		t.Fatal(err)
	}
	if err := s.closes(t, done(r.ID, "mc")); err != nil {
		t.Fatal(err)
	}
	s.shows(t, "mc")
	s.types(t, "mc", "And the other one.")
	// A zone in which the fixture's hour falls on the day after.
	now := s.clock.Now()
	east := time.FixedZone("east", 24*60*60-(now.UTC().Hour()*60*60))
	days, err := s.LedgerDays(ctx, "alpha", now.Add(-24*time.Hour), east)
	if err != nil {
		t.Fatal(err)
	}
	if len(days) != 1 {
		t.Fatalf("%+v; want one day", days)
	}
	d := days[0]
	if d.Day != now.UTC().AddDate(0, 0, 1).Format(time.DateOnly) || d.Captured != 3 || d.Raised != 1 || d.Held != 1 || d.TakesRefused != 1 ||
		d.Closed["nothing"] != 1 || d.Closed["artifact"] != 1 || len(d.Closed) != 2 {
		t.Errorf("%+v", d)
	}
	for name, at := range map[string]struct {
		program string
		since   time.Time
	}{"another program": {"beta", now.Add(-time.Hour)}, "a later day": {"alpha", now.Add(time.Hour)}} {
		if days, err := s.LedgerDays(ctx, at.program, at.since, time.UTC); err != nil || len(days) != 0 {
			t.Errorf("%s: %+v, %v", name, days, err)
		}
	}
}
