package store

import (
	"context"
	"database/sql"
	"strings"
	"time"
)

// NamedSession is the live session of that name, "" when none or more than
// one has it.
func (s *Store) NamedSession(ctx context.Context, name string) (string, error) {
	ids, err := texts(ctx, s.db, "SELECT id FROM sessions WHERE name=? AND state='live' LIMIT 2", name)
	if err != nil || len(ids) != 1 {
		return "", busy(err)
	}
	return ids[0], nil
}

// HoldTurn gives the open requests a session received in the turn it is about
// to end, and records them once a turn, under the mode that says whether the
// end is held over them.
func (s *Store) HoldTurn(ctx context.Context, session, mode string) ([]string, error) {
	var out []string
	err := s.write(ctx, func(tx *sql.Tx) error {
		turn, err := turnOf(ctx, tx, session)
		if err != nil {
			return err
		}
		out, err = texts(ctx, tx, "SELECT id FROM requests WHERE session=? AND turn=? AND state='open' AND trial=0 ORDER BY seq", session, turn)
		if err != nil || len(out) == 0 {
			return err
		}
		_, err = tx.ExecContext(ctx, "INSERT INTO ledger_holds (session,turn,mode,requests,at) VALUES (?,?,?,?,?) ON CONFLICT DO NOTHING",
			session, turn, mode, strings.Join(out, " "), s.clock.Now().Unix())
		return err
	})
	return out, err
}

// Holds counts the turns recorded since then as ending over an open request.
func (s *Store) Holds(ctx context.Context, since time.Time) (int, error) {
	var n int
	err := s.db.QueryRowContext(ctx, "SELECT count(*) FROM ledger_holds WHERE at>=?", since.Unix()).Scan(&n)
	return n, busy(err)
}
