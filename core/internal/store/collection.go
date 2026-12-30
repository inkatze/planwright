package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"github.com/inkatze/planwright/core/internal/redact"
)

// CoreSource is the source of an item the core itself raised.
const CoreSource = "core"

// What a collection pass did with a worker.
const (
	Collected = "collected"
	LeftAlone = "left"
	// WouldCollect is a worker the pass judged dead while the live switch is
	// off, and so did not touch.
	WouldCollect = "would-collect"
)

// Collection is one line of the collection log.
type Collection struct {
	Session, Outcome, Reason string
	At                       time.Time
}

// TakePass says whether the caller is the one to make a named pass now: the
// first to ask in each interval is. A clock set back takes it at once.
func (s *Store) TakePass(ctx context.Context, name string, interval time.Duration) (bool, error) {
	now := s.clock.Now()
	return s.takePass(ctx, name, now, func(at time.Time) bool { return now.Before(at) || !now.Before(at.Add(interval)) })
}

// takePass sets a named pass to a time when due holds of the one it has, or it
// has none, and says whether it did.
func (s *Store) takePass(ctx context.Context, name string, set time.Time, due func(time.Time) bool) (bool, error) {
	isDue := func(q querier) (bool, error) {
		var at int64
		err := q.QueryRowContext(ctx, "SELECT at FROM passes WHERE name=?", name).Scan(&at)
		if errors.Is(err, sql.ErrNoRows) {
			return true, nil
		}
		return due(time.Unix(at, 0)), busy(err)
	}
	// Most askers are early, and take no write lock.
	if ok, err := isDue(s.db); err != nil || !ok {
		return false, err
	}
	taken := false
	err := s.write(ctx, func(tx *sql.Tx) (err error) {
		if taken, err = isDue(tx); err != nil || !taken {
			return err
		}
		return setPass(ctx, tx, name, set)
	})
	return taken && err == nil, err
}

func setPass(ctx context.Context, tx *sql.Tx, name string, at time.Time) error {
	_, err := tx.ExecContext(ctx, "INSERT INTO passes (name,at) VALUES (?,?) ON CONFLICT (name) DO UPDATE SET at=excluded.at", name, at.Unix())
	return err
}

// CountCandidate counts one more interval in which a session was a candidate
// for collection and was left running, and gives how many that makes. The caller
// may give a key of its own in place of the session, for a count apart.
func (s *Store) CountCandidate(ctx context.Context, session, reason string) (int, error) {
	var n int
	err := s.write(ctx, func(tx *sql.Tx) error {
		return tx.QueryRowContext(ctx, `INSERT INTO collection_candidates (session,reason,intervals,first) VALUES (?,?,1,?)
			ON CONFLICT (session) DO UPDATE SET reason=excluded.reason, intervals=intervals+1 RETURNING intervals`,
			session, reason, s.clock.Now().Unix()).Scan(&n)
	})
	return n, err
}

// ForgetCandidate drops the count of a session that is no candidate now, or the
// one under a key of the caller's.
func (s *Store) ForgetCandidate(ctx context.Context, session string) error {
	var known bool
	if err := s.db.QueryRowContext(ctx, "SELECT EXISTS (SELECT 1 FROM collection_candidates WHERE session=?)", session).Scan(&known); err != nil || !known {
		return busy(err)
	}
	return s.exec(ctx, "DELETE FROM collection_candidates WHERE session=?", session)
}

// LogCollection writes one line of the collection log.
func (s *Store) LogCollection(ctx context.Context, session, outcome, reason string) error {
	return s.exec(ctx, "INSERT INTO collections (session,outcome,reason,at) VALUES (?,?,?,?)", session, outcome, redact.Text(reason), s.clock.Now().Unix())
}

// Collections reads the collection log from a time on, oldest first.
func (s *Store) Collections(ctx context.Context, since time.Time) ([]Collection, error) {
	rows, err := s.db.QueryContext(ctx, "SELECT session,outcome,reason,at FROM collections WHERE at>=? ORDER BY id", since.Unix())
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []Collection
	for rows.Next() {
		var c Collection
		var at int64
		if err := rows.Scan(&c.Session, &c.Outcome, &c.Reason, &at); err != nil {
			return nil, err
		}
		c.At = time.Unix(at, 0).UTC()
		out = append(out, c)
	}
	return out, rows.Err()
}

// RaiseAbout stores a failure the core found with a session for that
// session's own owner. Raised again by its id it is left as it is.
func (s *Store) RaiseAbout(ctx context.Context, rt Routing, id, session, body string) (Item, error) {
	var out Item
	err := s.write(ctx, func(tx *sql.Tx) error {
		if it, err := itemOf(ctx, tx, id); err != nil || it != nil {
			if it != nil {
				out = *it
			}
			return err
		}
		about, err := memberOf(ctx, tx, session)
		if err != nil {
			return err
		}
		if about == nil {
			return fmt.Errorf("store: the session %q has no row", session)
		}
		owner, err := ownerFor(ctx, tx, rt, about)
		if err != nil {
			return err
		}
		out = Item{ID: id, Kind: KindFailure, Program: about.program, Source: CoreSource, Owner: owner, Body: redact.Text(body),
			State: "queued", At: s.clock.Now().UTC()}
		return s.insertItem(ctx, tx, out)
	})
	return out, err
}

// RaiseFailure stores a failure the core found that is about no session, for
// the operator. Raised again by its id it is left as it is.
func (s *Store) RaiseFailure(ctx context.Context, id, program, body string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		if it, err := itemOf(ctx, tx, id); err != nil || it != nil {
			return err
		}
		return s.insertItem(ctx, tx, Item{ID: id, Kind: KindFailure, Program: program, Source: CoreSource, Owner: Operator,
			Body: redact.Text(body), State: "queued", At: s.clock.Now().UTC()})
	})
}
