package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"github.com/inkatze/planwright/core/internal/mask"
)

// Wait is what a worker waits for with its process ended: a time, or an event
// named as a follow-up's trigger is.
type Wait struct {
	Session string
	Until   time.Time
	Event   string
	Reason  string
	// TurnEnded says the turn the wait was begun in is over, and Over what
	// ended the wait, "" while it lasts.
	TurnEnded bool
	Over      string
}

// BeginWait records that a worker nobody types into waits. A second takes the
// place of the first.
func (s *Store) BeginWait(ctx context.Context, w Wait) error {
	if w.Reason == "" || w.Until.IsZero() == (w.Event == "") {
		return errors.New("store: a wait has a reason, and a time or an event")
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		m, err := memberOf(ctx, tx, w.Session)
		if err != nil {
			return err
		}
		if !m.live() || !m.launched || m.attended || m.typ == missionControl {
			return fmt.Errorf("store: %q is no worker the core launched, so it cannot be ended for a wait", w.Session)
		}
		turn, err := turnOf(ctx, tx, w.Session)
		if err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `INSERT INTO waits (session,until,event,reason,turn,at) VALUES (?,?,nullif(?,''),?,?,?)
			ON CONFLICT(session) DO UPDATE SET until=excluded.until, event=excluded.event, reason=excluded.reason, turn=excluded.turn, at=excluded.at`,
			w.Session, dayOf(w.Until), w.Event, mask.Text(w.Reason), turn, s.clock.Now().Unix())
		return err
	})
}

// Waits are the workers that wait, by session.
func (s *Store) Waits(ctx context.Context) ([]Wait, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT session, coalesce(until,0), coalesce(event,''), reason,
		coalesce((SELECT n FROM turns t WHERE t.session=w.session),0)>turn,
		CASE WHEN until<=?1 THEN 'its time came' WHEN event IS NOT NULL AND EXISTS (SELECT 1 FROM events e
			WHERE e.at>=w.at AND w.event IN (e.kind, e.kind||' '||e.subject)) THEN event ELSE '' END
		FROM waits w ORDER BY session`, s.clock.Now().Unix())
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []Wait
	for rows.Next() {
		var w Wait
		var until int64
		if err := rows.Scan(&w.Session, &until, &w.Event, &w.Reason, &w.TurnEnded, &w.Over); err != nil {
			return nil, err
		}
		if until != 0 {
			w.Until = time.Unix(until, 0).UTC()
		}
		out = append(out, w)
	}
	return out, rows.Err()
}

// DropWait forgets a wait nobody will be launched again for.
func (s *Store) DropWait(ctx context.Context, session string) error {
	return s.exec(ctx, "DELETE FROM waits WHERE session=?", session)
}

// UnreadOf are the items a session has not read.
func (s *Store) UnreadOf(ctx context.Context, session string) ([]Item, error) {
	return items(ctx, s.db, "state IN ('queued','delivered') AND owner=?", SessionOwner(session))
}

// Serves is the record a session was launched for, "" for none.
func (s *Store) Serves(ctx context.Context, session string) (string, error) {
	got, err := texts(ctx, s.db, "SELECT coalesce(serves,'') FROM sessions WHERE id=?", session)
	if err != nil || len(got) == 0 {
		return "", err
	}
	return got[0], nil
}

// StepRecords are the step records of a worktree's branch, in order.
func (s *Store) StepRecords(ctx context.Context, worktree, branch string) ([]StepRecord, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT c.seq, c.name, c.point, c.step, c.outcome FROM step_records c
		JOIN step_runs r ON r.id=c.run JOIN step_units u ON u.id=r.unit WHERE u.worktree=? AND u.branch=? ORDER BY r.id, c.seq`, worktree, branch)
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []StepRecord
	for rows.Next() {
		var r StepRecord
		if err := rows.Scan(&r.Seq, &r.Name, &r.Point, &r.Step, &r.Outcome); err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// TakePlace writes the row of the worker launched after another's wait, from
// the row of the one that waited, and retires that one. The new one has its
// requests, its unanswered questions and its unread items; those in given are
// in its brief, and are read.
func (s *Store) TakePlace(ctx context.Context, waited, next string, l Launch, given []string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		was, err := memberOf(ctx, tx, waited)
		if err != nil {
			return err
		}
		now := s.clock.Now().Unix()
		r, err := tx.ExecContext(ctx, `INSERT INTO sessions (id,type,program,owner,owner_role,unit,branch,pr,worktree,protected,policy,repo,release,
			launcher,attended,serves,scratch,root,created,updated)
			SELECT ?2,type,program,owner,owner_role,unit,branch,pr,worktree,protected,policy,repo,release,launcher,0,serves,?3,nullif(?4,''),?5,?5
			FROM sessions s WHERE id=?1 AND state='live' AND EXISTS (SELECT 1 FROM waits w WHERE w.session=s.id)`, waited, next, l.Scratch, l.Root, now)
		if err != nil {
			return err
		}
		if n, err := r.RowsAffected(); err != nil || n == 0 {
			return errors.Join(err, fmt.Errorf("store: %q is no live worker that waits", waited))
		}
		if _, err := tx.ExecContext(ctx, "DELETE FROM waits WHERE session=?", waited); err != nil {
			return err
		}
		var its []Item
		for _, id := range given {
			its = append(its, Item{ID: id})
		}
		if err := s.markTaken(ctx, tx, its); err != nil {
			return err
		}
		if err := s.handover(ctx, tx, waited, next); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, "UPDATE inbox_items SET owner=?, state='queued', delivered_to=NULL, delivered=NULL WHERE owner=? AND state IN ('queued','delivered')",
			SessionOwner(next), SessionOwner(was.id))
		return err
	})
}

// Unbriefed queues again the items a brief gave a worker that did not start.
func (s *Store) Unbriefed(ctx context.Context, session string, given []string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		for _, id := range given {
			if _, err := tx.ExecContext(ctx, `UPDATE inbox_items SET owner=?, state='queued', done=NULL, delivered_to=NULL, delivered=NULL
				WHERE id=? AND state='read'`, SessionOwner(session), id); err != nil {
				return err
			}
		}
		return nil
	})
}

// passAsks gives a session's successor the questions it asked that are not
// answered, or whose answer it was not given.
func passAsks(ctx context.Context, tx *sql.Tx, from, to string) error {
	_, err := tx.ExecContext(ctx, "UPDATE asks SET session=? WHERE session=? AND state='open'", to, from)
	if err == nil {
		_, err = tx.ExecContext(ctx, "UPDATE answers SET session=? WHERE session=? AND delivered IS NULL", to, from)
	}
	if err == nil {
		_, err = tx.ExecContext(ctx, "UPDATE inbox_items SET owner=? WHERE owner=? AND kind='answer' AND state='queued'", SessionOwner(to), SessionOwner(from))
	}
	return err
}
