package store

import (
	"context"
	"database/sql"
	"time"
)

// turn names the core's own turn in direct mode, which a call of any session
// sets off: the timers due and the passes due. Its row in passes holds when
// the next one is due.
const turn = "turn"

// furthest is the most a turn is put off, so a clock that was set back delays
// none for longer.
const furthest = 24 * time.Hour

// soonest is the least it is put off: a push that keeps failing is due at once
// each time, and every call would start a turn.
const soonest = time.Minute

// ClaimTurn says whether the core's turn is due and the caller is the one to
// take it. The next is due after hold, for a turn that ends without setting it.
func (s *Store) ClaimTurn(ctx context.Context, hold time.Duration) (bool, error) {
	now := s.clock.Now()
	return s.takePass(ctx, turn, now.Add(min(hold, furthest)), func(at time.Time) bool {
		return !now.Before(at) || at.Sub(now) > furthest
	})
}

// NextTurn sets when the core's next turn is due: when the first timer now
// open is, but no later than within from now, or than an item raised from now
// on could be.
func (s *Store) NextTurn(ctx context.Context, rt Routing, within time.Duration) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		now := s.clock.Now()
		next := now.Add(min(within, rt.Timer, furthest))
		open, err := scan(ctx, tx, openTimers)
		if err != nil {
			return err
		}
		for _, it := range open {
			due := it.At.Add(rt.Timer)
			if it.RaisedTo != "" {
				due = due.Add(rt.Timer)
			}
			if due.Before(next) {
				next = due
			}
		}
		if first := now.Add(soonest); next.Before(first) {
			next = first
		}
		return setPass(ctx, tx, turn, next)
	})
}

// PushFailed gives back a push to the operator that was not made, for the next
// turn to make.
func (s *Store) PushFailed(ctx context.Context, id string) error {
	return s.exec(ctx, "UPDATE inbox_items SET pushed=NULL WHERE id=?", id)
}
