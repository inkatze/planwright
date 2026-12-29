package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
)

// Launch is the launch record a session's row is written from: the session
// that launched it (empty when the core launched it for no session), the
// scratch directory it was given and the planwright root it runs from.
type Launch struct {
	Launcher string
	Scratch  string
	Root     string
	// Serves is the record the session is launched for, as kind:id.
	Serves string
}

// querier is what a read inside or outside a transaction needs.
type querier interface {
	QueryRowContext(ctx context.Context, q string, args ...any) *sql.Row
	QueryContext(ctx context.Context, q string, args ...any) (*sql.Rows, error)
}

// member is the part of a session row the inbox routes by.
type member struct {
	id, typ, program, owner, ownerRole, holds, state string
	attended, launched                               bool
}

func (m *member) live() bool { return m != nil && m.state == "live" }

// memberOf reads a session row in any state, nil when there is none.
func memberOf(ctx context.Context, q querier, id string) (*member, error) {
	var m member
	var launcher sql.NullString
	var attended int
	err := q.QueryRowContext(ctx, `SELECT id,type,coalesce(program,''),coalesce(owner,''),coalesce(owner_role,''),
		coalesce(holds,''),state,attended,launcher FROM sessions WHERE id=?`, id).
		Scan(&m.id, &m.typ, &m.program, &m.owner, &m.ownerRole, &m.holds, &m.state, &attended, &launcher)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil //nolint:nilnil // no row is a lookup result, not a failure
	}
	if err != nil {
		return nil, busy(err)
	}
	m.attended, m.launched = attended == 1, launcher.Valid
	return &m, nil
}

// holderOf is the live session holding a program's mission-control name, ""
// when none does.
func holderOf(ctx context.Context, q querier, program string) (string, error) {
	if program == "" {
		return "", nil
	}
	var id string
	err := q.QueryRowContext(ctx, "SELECT id FROM sessions WHERE holds=? AND state='live'", program).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return id, busy(err)
}

// LaunchSession writes the row of a session the core launched, from its launch
// record. The session is never attended. Its owner is the launching session,
// or that session's mission-control role when it holds a program's name. A
// worker launched for a program with no mission control counts as a session
// of its launcher's program. A mission control launched while no session
// holds its program's name takes the name.
func (s *Store) LaunchSession(ctx context.Context, r Session, l Launch) error {
	return s.launch(ctx, r, l, func(*sql.Tx) error { return nil })
}

// launch is LaunchSession with more to write in the same transaction.
func (s *Store) launch(ctx context.Context, r Session, l Launch, more func(*sql.Tx) error) error {
	protected, policy, err := rowValues(r)
	if err != nil {
		return err
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		if m, err := memberOf(ctx, tx, r.ID); err != nil || m != nil {
			return errors.Join(err, fmt.Errorf("store: session %q already has a row", r.ID))
		}
		var owner, ownerRole, holds sql.NullString
		program := r.Program
		holder, err := holderOf(ctx, tx, program)
		if err != nil {
			return err
		}
		if l.Launcher != "" {
			by, err := memberOf(ctx, tx, l.Launcher)
			if err != nil {
				return err
			}
			if !by.live() {
				return fmt.Errorf("store: the launching session %q has no live row", l.Launcher)
			}
			if by.holds != "" {
				ownerRole = sql.NullString{String: by.holds, Valid: true}
			} else {
				owner = sql.NullString{String: by.id, Valid: true}
			}
			if r.Type != "mission-control" && holder == "" && by.program != "" {
				program = by.program
			}
		}
		if r.Type == "mission-control" && program != "" && holder == "" {
			holds = sql.NullString{String: program, Valid: true}
		}
		at := s.clock.Now().Unix()
		_, err = tx.ExecContext(ctx, `INSERT INTO sessions (id,type,program,owner,owner_role,unit,branch,pr,worktree,
			protected,policy,repo,release,launcher,attended,holds,scratch,root,serves,created,updated)
			VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,0,?,?,nullif(?,''),nullif(?,''),?,?)`,
			r.ID, r.Type, program, owner, ownerRole, r.Unit, r.Branch, r.PR, r.Worktree, protected, policy,
			r.Repo, r.Release, l.Launcher, holds, l.Scratch, l.Root, l.Serves, at, at)
		if err != nil {
			return err
		}
		return more(tx)
	})
}

// RegisterSelf writes the row of a session that registered from its own hook
// call, with no launch record: one a person started, which is attended. A
// session that already has a row keeps it as it is, so a launched session
// cannot make itself attended.
func (s *Store) RegisterSelf(ctx context.Context, r Session) error {
	protected, policy, err := rowValues(r)
	if err != nil {
		return err
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		if m, err := memberOf(ctx, tx, r.ID); err != nil || m != nil {
			return err
		}
		var holds sql.NullString
		if r.Type == "mission-control" && r.Program != "" {
			holder, err := holderOf(ctx, tx, r.Program)
			if err != nil {
				return err
			}
			if holder == "" {
				holds = sql.NullString{String: r.Program, Valid: true}
			}
		}
		at := s.clock.Now().Unix()
		_, err = tx.ExecContext(ctx, `INSERT INTO sessions (id,type,program,unit,branch,pr,worktree,protected,policy,
			repo,release,attended,holds,created,updated) VALUES (?,?,?,?,?,?,?,?,?,?,?,1,?,?,?)`,
			r.ID, r.Type, r.Program, r.Unit, r.Branch, r.PR, r.Worktree, protected, policy, r.Repo, r.Release,
			holds, at, at)
		return err
	})
}

// Handover moves a predecessor's place to its successor in one transaction:
// the mission-control name it holds and its attended mark go to the
// successor, and the predecessor's row is retired.
func (s *Store) Handover(ctx context.Context, predecessor, successor string) error {
	return s.write(ctx, func(tx *sql.Tx) error { return s.handover(ctx, tx, predecessor, successor) })
}

func (s *Store) handover(ctx context.Context, tx *sql.Tx, predecessor, successor string) error {
	pred, err := memberOf(ctx, tx, predecessor)
	if err != nil {
		return err
	}
	succ, err := memberOf(ctx, tx, successor)
	if err != nil {
		return err
	}
	if !pred.live() || !succ.live() || predecessor == successor {
		return fmt.Errorf("store: a handover needs two live sessions, %q and %q", predecessor, successor)
	}
	if pred.holds != "" && succ.holds != "" && pred.holds != succ.holds {
		return fmt.Errorf("store: %q holds %s's mission-control name and %q holds %s's; a session holds one", predecessor, pred.holds, successor, succ.holds)
	}
	at := s.clock.Now().Unix()
	if _, err := tx.ExecContext(ctx, "UPDATE sessions SET state='retired', holds=NULL, updated=? WHERE id=?", at, predecessor); err != nil {
		return err
	}
	if err := oweRegistry(ctx, tx, predecessor); err != nil {
		return err
	}
	holds := sql.NullString{String: pred.holds, Valid: pred.holds != ""}
	if !holds.Valid && succ.holds != "" {
		holds = sql.NullString{String: succ.holds, Valid: true}
	}
	_, err = tx.ExecContext(ctx, "UPDATE sessions SET holds=?, attended=max(attended,?), updated=? WHERE id=?",
		holds, boolInt(pred.attended), at, successor)
	if err != nil {
		return err
	}
	if err := passAsks(ctx, tx, predecessor, successor); err != nil {
		return err
	}
	return s.handLedger(ctx, tx, pred, successor, holds.String)
}

func boolInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

// Attended reports whether a session is attended, false for one with no row.
func (s *Store) Attended(ctx context.Context, id string) (bool, error) {
	m, err := memberOf(ctx, s.db, id)
	return m != nil && m.attended, err
}

// Holder is the live session holding a program's mission-control name, ""
// when none does.
func (s *Store) Holder(ctx context.Context, program string) (string, error) {
	return holderOf(ctx, s.db, program)
}

// Retire is a session's request to retire a worker. It is refused, naming the
// item, while a prompt or result of that worker is unread; the worker's status
// does not change that.
func (s *Store) Retire(ctx context.Context, id string) error {
	return s.RetireIf(ctx, id, func(Worker) error { return nil })
}

// RetireIf is Retire of the row the caller judged: still reads it again inside
// the transaction, and an error from it retires nothing.
func (s *Store) RetireIf(ctx context.Context, id string, still func(Worker) error) error {
	// Kept whatever the retire comes to: the items are what its owner reads
	// before the next try.
	if err := s.write(ctx, func(tx *sql.Tx) error { return s.leaveRequests(ctx, tx, id) }); err != nil {
		return err
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		var item string
		err := tx.QueryRowContext(ctx, `SELECT id FROM inbox_items WHERE source=? AND kind IN ('prompt','result')
			AND state IN ('queued','delivered') ORDER BY at, id LIMIT 1`, id).Scan(&item)
		switch {
		case err == nil:
			return fmt.Errorf("%w: the worker %s has an unread item, %s", ErrUnreadItem, id, item)
		case !errors.Is(err, sql.ErrNoRows):
			return err
		}
		if err := unreadThere(ctx, tx, id); err != nil {
			return err
		}
		w, err := workerOf(ctx, tx, id)
		if err != nil {
			return err
		}
		if w != nil {
			if err := still(*w); err != nil {
				return err
			}
		}
		return s.retire(ctx, tx, id)
	})
}

// Collect retires a session its caller saw end. An unread item does not hold
// it: the item outlives the row.
func (s *Store) Collect(ctx context.Context, id string) error {
	return s.write(ctx, func(tx *sql.Tx) error { return s.retire(ctx, tx, id) })
}

func (s *Store) retire(ctx context.Context, tx *sql.Tx, id string) error {
	if err := s.leaveRequests(ctx, tx, id); err != nil {
		return err
	}
	m, err := memberOf(ctx, tx, id)
	if err != nil {
		return err
	}
	if m.live() {
		if err := s.leaveAnswers(ctx, tx, m); err != nil {
			return err
		}
	}
	r, err := tx.ExecContext(ctx, "UPDATE sessions SET state='retired', holds=NULL, updated=? WHERE id=? AND state<>'retired'",
		s.clock.Now().Unix(), id)
	if err != nil {
		return err
	}
	if n, err := r.RowsAffected(); err != nil || n == 0 {
		return errors.Join(err, fmt.Errorf("store: session %q has no row to retire", id))
	}
	if err := settleHolders(ctx, tx, Routing{}); err != nil {
		return err
	}
	return oweRegistry(ctx, tx, id)
}

// Place says what a messaging call's addressee is: the operator, an attended
// session, or another live session, by its id or a held mission-control name
// as RoleOwner spells it. "" is an addressee the core cannot place.
func (s *Store) Place(ctx context.Context, name string) (string, error) {
	if name == Operator {
		return call.TargetOperator, nil
	}
	id := name
	if program, ok := strings.CutPrefix(name, rolePrefix); ok {
		h, err := holderOf(ctx, s.db, program)
		if err != nil || h == "" {
			return "", err
		}
		id = h
	}
	m, err := memberOf(ctx, s.db, id)
	switch {
	case err != nil || !m.live():
		return "", err
	case m.attended:
		return call.TargetAttended, nil
	}
	return call.TargetSession, nil
}
