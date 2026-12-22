package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"

	"github.com/inkatze/planwright/core/internal/proc"
)

// ErrHeld is a lease another holder has.
var ErrHeld = errors.New("store: the lease is held")

// Lease is one named exclusive hold. It ends when its token gives it back,
// when it is broken, or once the process it names is shown to have exited;
// never by age. One naming no process is detached and ends only by the first
// two.
type Lease struct {
	proc.ID
	Name   string
	Token  string
	Holder string
}

func leaseOf(ctx context.Context, q querier, name string) (*Lease, error) {
	l := Lease{Name: name}
	err := q.QueryRowContext(ctx, "SELECT token, holder, coalesce(pid,0), coalesce(start,'') FROM leases WHERE name=?", name).
		Scan(&l.Token, &l.Holder, &l.PID, &l.Start)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil //nolint:nilnil // a free name is a lookup result, not a failure
	}
	return &l, busy(err)
}

// Lease reads who holds a name, nil when nobody does.
func (s *Store) Lease(ctx context.Context, name string) (*Lease, error) {
	return leaseOf(ctx, s.db, name)
}

// TakeLease takes a name for a holder, or gives ErrHeld. host reads the
// present holder's process inside the transaction.
func (s *Store) TakeLease(ctx context.Context, host proc.Reader, l Lease) error {
	if l.Name == "" || l.Token == "" || l.Holder == "" {
		return errors.New("store: a lease needs a name, a token and a holder")
	}
	if l.PID != 0 && (l.PID <= 1 || l.Start == "") {
		return fmt.Errorf("%w: a lease's holder is a process with a start time, not pid %d", proc.ErrProtected, l.PID)
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		had, err := leaseOf(ctx, tx, l.Name)
		if err != nil {
			return err
		}
		if had != nil && had.Token != l.Token && (had.PID == 0 || proc.Check(host, had.ID) != proc.Exited) {
			return fmt.Errorf("%w: %s, by %s", ErrHeld, l.Name, had.Holder)
		}
		_, err = tx.ExecContext(ctx, `INSERT INTO leases (name,token,holder,pid,start,taken) VALUES (?,?,?,nullif(?,0),nullif(?,''),?)
			ON CONFLICT (name) DO UPDATE SET token=excluded.token, holder=excluded.holder, pid=excluded.pid, start=excluded.start, taken=excluded.taken`,
			l.Name, l.Token, l.Holder, l.PID, l.Start, s.clock.Now().Unix())
		return err
	})
}

// ReleaseLease gives a name back. A name nobody holds is already released;
// one another token holds is left alone, with ErrHeld.
func (s *Store) ReleaseLease(ctx context.Context, name, token string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		had, err := leaseOf(ctx, tx, name)
		if err != nil || had == nil {
			return err
		}
		if had.Token != token {
			return fmt.Errorf("%w: %s, by %s", ErrHeld, name, had.Holder)
		}
		_, err = tx.ExecContext(ctx, "DELETE FROM leases WHERE name=?", name)
		return err
	})
}

// BreakLease clears a name whoever holds it: the way back from a detached
// hold whose holder is gone.
func (s *Store) BreakLease(ctx context.Context, name string) error {
	return s.exec(ctx, "DELETE FROM leases WHERE name=?", name)
}
