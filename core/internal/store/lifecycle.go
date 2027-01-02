package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/proc"
)

// ErrStillRuns is a relaunch refused because the worker's recorded process is
// not shown to have exited.
var ErrStillRuns = errors.New("store: the recorded process is not shown to have exited")

// The kinds of a recorded process. ProcessSession is the process of a
// session, and ProcessTold one of its others that was told to end and had not
// yet; the rest are long-lived and belong to a program.
const (
	ProcessSession = "session"
	ProcessTold    = "told"
	ProcessDaemon  = "daemon"
	ProcessRunner  = "runner"
	ProcessLoop    = "loop"
)

// The states of a recorded process: running until it is ended, and stuck once
// it was signalled and did not end.
const (
	ProcessRunning = "running"
	ProcessEnded   = "ended"
	ProcessStuck   = "stuck"
)

// Process is one process planwright started, recorded at its start with the
// install root it runs from. Number is its row.
type Process struct {
	proc.ID
	Number  int64
	Session string
	Program string
	Kind    string
	Name    string
	Root    string
	PGID    int
	State   string
	// At is when it was recorded and Seen when it was last read as running.
	At, Seen time.Time
}

// Registration is a session's entry in the worker registry.
type Registration struct {
	Scope, Backend, StateDir, Death, Name, Inbox string
}

// Worker is a session's row with what its collection is judged on.
type Worker struct {
	Session
	Registration
	// OwnerRole is the program whose mission control owns the session, when
	// a role and not a session does.
	OwnerRole string
	State     string
	Completed bool
	Created   time.Time
	// Updated is when the row last changed, and Registered when its registry
	// entry did.
	Updated, Registered time.Time
	// Heard is when the row last changed or an event of the session came in.
	Heard     time.Time
	Processes []Process
}

// ProcessQuery picks recorded processes. A zero field matches every one.
type ProcessQuery struct {
	Session, Program string
	// Running leaves out the ones that ended.
	Running bool
}

func (p Process) check() error {
	switch {
	case p.PID <= 1 || p.PGID <= 1:
		return fmt.Errorf("%w: pid %d, group %d", proc.ErrProtected, p.PID, p.PGID)
	case p.Start == "":
		return errors.New("store: a process is recorded with its start time")
	case !filepath.IsAbs(p.Root):
		return fmt.Errorf("store: a process is recorded with the root it runs from, not %q", p.Root)
	case p.Kind == "":
		return errors.New("store: a process is recorded with its kind")
	}
	return nil
}

func (s *Store) putProcess(ctx context.Context, tx *sql.Tx, p Process) (int64, error) {
	if err := p.check(); err != nil {
		return 0, err
	}
	at := s.clock.Now().Unix()
	seen := at
	if !p.Seen.IsZero() {
		seen = p.Seen.Unix()
	}
	var id int64
	err := tx.QueryRowContext(ctx, `INSERT INTO processes (session,program,kind,name,root,pid,start,pgid,at,seen)
		VALUES (nullif(?,''),nullif(?,''),?,?,?,?,?,?,?,?)
		ON CONFLICT (pid,start) DO UPDATE SET session=excluded.session, program=excluded.program, kind=excluded.kind,
		name=excluded.name, root=excluded.root, pgid=excluded.pgid, state='running', seen=excluded.seen RETURNING id`,
		p.Session, p.Program, p.Kind, p.Name, p.Root, p.PID, p.Start, p.PGID, at, seen).Scan(&id)
	return id, err
}

// RecordProcess records a process at its start and gives its row's number.
func (s *Store) RecordProcess(ctx context.Context, p Process) (int64, error) {
	var id int64
	err := s.write(ctx, func(tx *sql.Tx) (err error) {
		id, err = s.putProcess(ctx, tx, p)
		return err
	})
	return id, err
}

// RecordTold records processes of a session that were told to end and still
// run. One on record already stays as it is, and one that is refused keeps no
// other from being recorded.
func (s *Store) RecordTold(ctx context.Context, session string, ps []Process) error {
	var refused error
	err := s.write(ctx, func(tx *sql.Tx) error {
		refused = nil
		at := s.clock.Now().Unix()
		for _, p := range ps {
			p.Kind = ProcessTold
			if err := p.check(); err != nil {
				refused = errors.Join(refused, err)
				continue
			}
			if _, err := tx.ExecContext(ctx, `INSERT INTO processes (session,kind,root,pid,start,pgid,at,seen)
				VALUES (?,?,?,?,?,?,?,?) ON CONFLICT (pid,start) DO NOTHING`, session, p.Kind, p.Root, p.PID, p.Start, p.PGID, at, at); err != nil {
				return err
			}
		}
		return nil
	})
	return errors.Join(refused, err)
}

// EndProcess records that a process ended, or would not.
func (s *Store) EndProcess(ctx context.Context, number int64, state string) error {
	if state != ProcessEnded && state != ProcessStuck {
		return fmt.Errorf("store: %q is not how a process ends", state)
	}
	return s.exec(ctx, "UPDATE processes SET state=? WHERE id=?", state, number)
}

// SeenProcess records that a process was read as running now.
func (s *Store) SeenProcess(ctx context.Context, number int64) error {
	return s.exec(ctx, "UPDATE processes SET seen=? WHERE id=?", s.clock.Now().Unix(), number)
}

// Processes lists the recorded processes a query picks, oldest first.
func (s *Store) Processes(ctx context.Context, q ProcessQuery) ([]Process, error) {
	return processes(ctx, s.db, q)
}

func processes(ctx context.Context, q querier, pick ProcessQuery) ([]Process, error) {
	where, args := []string{"1"}, []any{}
	for column, v := range map[string]string{"session": pick.Session, "program": pick.Program} {
		if v != "" {
			where, args = append(where, column+"=?"), append(args, v)
		}
	}
	if pick.Running {
		where = append(where, "state<>'ended'")
	}
	rows, err := q.QueryContext(ctx, `SELECT id,coalesce(session,''),coalesce(program,''),kind,name,root,pid,start,pgid,state,at,seen
		FROM processes WHERE `+strings.Join(where, " AND ")+" ORDER BY id", args...)
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []Process
	for rows.Next() {
		var p Process
		var at, seen int64
		if err := rows.Scan(&p.Number, &p.Session, &p.Program, &p.Kind, &p.Name, &p.Root, &p.PID, &p.Start, &p.PGID, &p.State, &at, &seen); err != nil {
			return nil, err
		}
		p.At, p.Seen = time.Unix(at, 0).UTC(), time.Unix(seen, 0).UTC()
		out = append(out, p)
	}
	return out, rows.Err()
}

// Register writes the row of a session the core launched, its registry entry
// and its recorded process, all or none.
func (s *Store) Register(ctx context.Context, r Session, l Launch, reg Registration, p *Process) error {
	return s.launch(ctx, r, l, func(tx *sql.Tx) error {
		if err := s.putRegistration(ctx, tx, r.ID, reg); err != nil || p == nil {
			return err
		}
		p.Session, p.Kind = r.ID, ProcessSession
		_, err := s.putProcess(ctx, tx, *p)
		return err
	})
}

// putRegistration writes a session's registry entry, later than the one before
// it in the same second or with the clock set back too: its time tells two
// lives of one worker apart.
func (s *Store) putRegistration(ctx context.Context, tx *sql.Tx, id string, reg Registration) error {
	_, err := tx.ExecContext(ctx, `UPDATE sessions SET scope=nullif(?,''), backend=nullif(?,''), state_dir=nullif(?,''),
		death=nullif(?,''), name=nullif(?,''), inbox=nullif(?,''), registered=max(?,coalesce(registered+1,0)) WHERE id=?`,
		reg.Scope, reg.Backend, reg.StateDir, reg.Death, reg.Name, reg.Inbox, s.clock.Now().Unix(), id)
	if err != nil {
		return err
	}
	return oweRegistry(ctx, tx, id)
}

// Mirrored is what the shell registry says of a worker.
type Mirrored struct {
	ID string
	// Owner is a session's id and OwnerRole a program, one of them or neither.
	Owner, OwnerRole string
	Registration
	// Process is the worker's own, nil when the registry names none that runs.
	Process *Process
	// Closed is a worker the registry retired, and Live a row the core is to
	// act on, which a shadow row is not.
	Closed, Live bool
}

// Mirror writes a registry row into the store. The owner recorded for a
// worker not retired stays, whoever writes its row again. A session the core
// launched has a row of its own, which only a live mirror adds to.
func (s *Store) Mirror(ctx context.Context, host proc.Reader, m Mirrored) error {
	protected, policy, err := rowValues(Session{ID: m.ID, Type: "headless-worker"})
	if err != nil {
		return err
	}
	fresh := ShadowState
	if m.Live {
		fresh = LiveState
	}
	if same, err := s.mirrors(ctx, m, fresh); err != nil || same {
		return err
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		var state string
		var registered bool
		err := tx.QueryRowContext(ctx, "SELECT state, registered IS NOT NULL FROM sessions WHERE id=?", m.ID).Scan(&state, &registered)
		at := s.clock.Now().Unix()
		switch {
		case errors.Is(err, sql.ErrNoRows):
			if m.Closed {
				return nil
			}
			if _, err := tx.ExecContext(ctx, `INSERT INTO sessions (id,type,program,owner,owner_role,protected,policy,attended,state,created,updated)
				VALUES (?,'headless-worker',?,nullif(?,''),nullif(?,''),?,?,0,?,?,?)`,
				m.ID, m.OwnerRole, m.Owner, m.OwnerRole, protected, policy, fresh, at, at); err != nil {
				return err
			}
		case err != nil:
			return err
		case !registered && !m.Live:
			return nil
		case m.Closed:
			return s.mirrorClosed(ctx, tx, m.ID)
		case state == RetiredState:
			if _, err := tx.ExecContext(ctx, `UPDATE sessions SET state=?1, completed=NULL, updated=?2,
				owner=CASE WHEN ?3||?4='' THEN owner ELSE nullif(?3,'') END,
				owner_role=CASE WHEN ?3||?4='' THEN owner_role ELSE nullif(?4,'') END WHERE id=?5`, fresh, at, m.Owner, m.OwnerRole, m.ID); err != nil {
				return err
			}
		default:
			if _, err := tx.ExecContext(ctx, `UPDATE sessions SET state=CASE WHEN ?1 THEN 'live' ELSE state END, updated=?2,
				owner=CASE WHEN owner IS NULL AND owner_role IS NULL THEN nullif(?3,'') ELSE owner END,
				owner_role=CASE WHEN owner IS NULL AND owner_role IS NULL THEN nullif(?4,'') ELSE owner_role END WHERE id=?5`,
				m.Live, at, m.Owner, m.OwnerRole, m.ID); err != nil {
				return err
			}
		}
		if err := s.putRegistration(ctx, tx, m.ID, m.Registration); err != nil {
			return err
		}
		if m.Process == nil {
			// Later than every process on record, in the same second or with
			// the clock set back too: none of them is this registration's.
			_, err := tx.ExecContext(ctx, `UPDATE sessions SET registered=max(registered,
				(SELECT coalesce(max(at),-1)+1 FROM processes WHERE session=?1 AND kind=?2)) WHERE id=?1`, m.ID, ProcessSession)
			return err
		}
		before, err := processes(ctx, tx, ProcessQuery{Session: m.ID, Running: true})
		if err != nil {
			return err
		}
		for _, was := range before {
			if was.Kind == ProcessSession && was.ID != m.Process.ID && proc.Check(host, was.ID) == proc.Exited {
				if _, err := tx.ExecContext(ctx, "UPDATE processes SET state='ended' WHERE id=?", was.Number); err != nil {
					return err
				}
			}
		}
		p := *m.Process
		p.Session, p.Kind = m.ID, ProcessSession
		_, err = s.putProcess(ctx, tx, p)
		return err
	})
}

// mirrorClosed retires the row of a worker the registry retired. What a live
// one held goes where any ended session's does.
func (s *Store) mirrorClosed(ctx context.Context, tx *sql.Tx, id string) error {
	was, err := memberOf(ctx, tx, id)
	if err != nil {
		return err
	}
	if was.live() {
		if err := errors.Join(s.leaveRequests(ctx, tx, id), s.leaveAnswers(ctx, tx, was)); err != nil {
			return err
		}
	}
	if _, err := tx.ExecContext(ctx, "UPDATE sessions SET state='retired', holds=NULL, updated=? WHERE id=? AND state<>'retired'", s.clock.Now().Unix(), id); err != nil || !was.live() {
		return err
	}
	return settleHolders(ctx, tx, Routing{})
}

// mirrors says whether the store already has what the registry says, so a row
// read again changes nothing, the time it last changed included.
func (s *Store) mirrors(ctx context.Context, m Mirrored, fresh string) (bool, error) {
	w, err := s.Worker(ctx, m.ID)
	if err != nil || w == nil {
		return w == nil && m.Closed, err
	}
	if m.Closed {
		return w.State == RetiredState, nil
	}
	if (w.State != fresh && (m.Live || w.State != LiveState)) || w.Registration != m.Registration ||
		(w.Owner == "" && w.OwnerRole == "" && m.Owner+m.OwnerRole != "") {
		return false, nil
	}
	return m.Process == nil || slices.ContainsFunc(w.Processes, func(p Process) bool { return p.ID == m.Process.ID }), nil
}

// oweRegistry marks a registered session's line of the shell registry as one
// to write again from its row. The time of the line it replaces stays with it.
func oweRegistry(ctx context.Context, tx *sql.Tx, id string) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO registry_exports_due (session) SELECT id FROM sessions
		WHERE id=? AND registered IS NOT NULL AND state<>'shadow' ON CONFLICT DO UPDATE SET written=0`, id)
	return err
}

// RegistryDue lists the sessions whose line of the shell registry is not
// known to say what their row does.
func (s *Store) RegistryDue(ctx context.Context) ([]string, error) {
	return texts(ctx, s.db, "SELECT session FROM registry_exports_due WHERE written=0 ORDER BY session")
}

// RegistryLine is the time of the session's line last taken in or written,
// which one still due is to replace, 0 when it is not known. It is kept once
// nothing is due, so that the next change finds it.
func (s *Store) RegistryLine(ctx context.Context, id string) (int64, error) {
	var line int64
	err := s.db.QueryRowContext(ctx, "SELECT coalesce(max(line),0) FROM registry_exports_due WHERE session=?", id).Scan(&line)
	return line, busy(err)
}

// RegistryWritten records that a session's line says what its row does, and
// the time that line has, 0 for one not known.
func (s *Store) RegistryWritten(ctx context.Context, id string, line int64) error {
	return s.exec(ctx, `INSERT INTO registry_exports_due (session,line,written) SELECT id,nullif(?,0),1 FROM sessions WHERE id=?
		ON CONFLICT DO UPDATE SET line=excluded.line, written=1`, line, id)
}

// Recover brings back the row of a session that was retired or completed. The
// owner, launcher and program recorded at its launch stay.
func (s *Store) Recover(ctx context.Context, id string) error {
	return s.write(ctx, func(tx *sql.Tx) error { return s.revive(ctx, tx, id) })
}

func (s *Store) revive(ctx context.Context, tx *sql.Tx, id string) error {
	r, err := tx.ExecContext(ctx, "UPDATE sessions SET state='live', completed=NULL, updated=? WHERE id=?", s.clock.Now().Unix(), id)
	if err != nil {
		return err
	}
	if n, err := r.RowsAffected(); err != nil || n == 0 {
		return errors.Join(err, fmt.Errorf("store: session %q has no row to bring back", id))
	}
	return oweRegistry(ctx, tx, id)
}

// Relaunch records a new process for a session whose recorded one exited, in
// the session's own row. host reads the recorded process again inside the
// transaction: one not shown to have exited refuses.
func (s *Store) Relaunch(ctx context.Context, host proc.Reader, id string, p Process) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		if err := s.revive(ctx, tx, id); err != nil {
			return err
		}
		before, err := processes(ctx, tx, ProcessQuery{Session: id, Running: true})
		if err != nil {
			return err
		}
		for _, was := range before {
			if was.Kind != ProcessSession {
				continue
			}
			if state := proc.Check(host, was.ID); state != proc.Exited {
				return fmt.Errorf("%w: %s has pid %d, which is %s", ErrStillRuns, id, was.PID, state)
			}
			if _, err := tx.ExecContext(ctx, "UPDATE processes SET state='ended' WHERE id=?", was.Number); err != nil {
				return err
			}
		}
		p.Session, p.Kind = id, ProcessSession
		_, err = s.putProcess(ctx, tx, p)
		return err
	})
}

// Complete marks a session's work as done. It ends nothing: a completed row
// stays until its process is shown to have exited.
func (s *Store) Complete(ctx context.Context, id string) error {
	return s.exec(ctx, "UPDATE sessions SET completed=?, updated=? WHERE id=? AND completed IS NULL",
		s.clock.Now().Unix(), s.clock.Now().Unix(), id)
}

// Worker reads a session's row in any state, nil when there is none.
func (s *Store) Worker(ctx context.Context, id string) (*Worker, error) {
	return workerOf(ctx, s.db, id)
}

// The states of a session's row a reader outside this package names.
const (
	LiveState    = "live"
	RetiredState = "retired"
)

// ShadowState is the state of a row kept while the session path's live switch
// is off. It is a copy of the shell registry's row, and no reader of live
// sessions sees it.
const ShadowState = "shadow"

// Workers lists the sessions in a state, live or shadow, that the core
// launched or a registration named, oldest first. An attended session is a
// person's and is never one.
func (s *Store) Workers(ctx context.Context, state string) ([]Worker, error) {
	ids, err := texts(ctx, s.db, `SELECT id FROM sessions WHERE state=? AND attended=0
		AND (launcher IS NOT NULL OR registered IS NOT NULL) ORDER BY created, id`, state)
	if err != nil {
		return nil, err
	}
	var out []Worker
	for _, id := range ids {
		w, err := workerOf(ctx, s.db, id)
		if err != nil {
			return nil, err
		}
		if w != nil && w.State == state {
			out = append(out, *w)
		}
	}
	return out, nil
}

func workerOf(ctx context.Context, q querier, id string) (*Worker, error) {
	var w Worker
	var created, updated, registered, heard int64
	err := q.QueryRowContext(ctx, `SELECT id,type,coalesce(program,''),coalesce(owner,''),coalesce(owner_role,''),coalesce(unit,''),
		coalesce(branch,''),coalesce(pr,''),coalesce(worktree,''),coalesce(repo,''),state,completed IS NOT NULL,created,updated,coalesce(registered,0),
		coalesce(scope,''),coalesce(backend,''),coalesce(state_dir,''),coalesce(death,''),coalesce(name,''),coalesce(inbox,''),
		max(updated, coalesce((SELECT max(at) FROM events WHERE session=sessions.id),0))
		FROM sessions WHERE id=?`, id).
		Scan(&w.ID, &w.Type, &w.Program, &w.Owner, &w.OwnerRole, &w.Unit, &w.Branch, &w.PR, &w.Worktree, &w.Repo, &w.State,
			&w.Completed, &created, &updated, &registered, &w.Scope, &w.Backend, &w.StateDir, &w.Death, &w.Name, &w.Inbox, &heard)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil //nolint:nilnil // no row is a lookup result, not a failure
	}
	if err != nil {
		return nil, busy(err)
	}
	w.Created, w.Heard = time.Unix(created, 0).UTC(), time.Unix(heard, 0).UTC()
	w.Updated, w.Registered = time.Unix(updated, 0).UTC(), time.Unix(registered, 0).UTC()
	w.Processes, err = processes(ctx, q, ProcessQuery{Session: id})
	return &w, err
}

// CollectProven retires a session proven dead. evidence reads the proof again
// inside the transaction, and an error from it retires nothing. An unread item
// does not hold it: the item outlives the row.
func (s *Store) CollectProven(ctx context.Context, id string, evidence func(Worker) error) error {
	if evidence == nil {
		return errors.New("store: a collection reads its evidence at the moment it acts")
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		w, err := workerOf(ctx, tx, id)
		if err != nil {
			return err
		}
		if w == nil {
			return fmt.Errorf("store: session %q has no row to retire", id)
		}
		if err := evidence(*w); err != nil {
			return err
		}
		return s.retire(ctx, tx, id)
	})
}

// Place is where a worker works: its worktree, the branch checked out there,
// and the repository and pull request that branch is on.
type Place struct {
	Worktree, Branch, Repo, PR string
}

// PlaceWorker writes where a worker works. What its row already says stays.
func (s *Store) PlaceWorker(ctx context.Context, id string, p Place) error {
	if _, _, err := rowValues(Session{ID: id, Type: "headless-worker", Repo: p.Repo}); err != nil {
		return err
	}
	return s.exec(ctx, `UPDATE sessions SET worktree=coalesce(nullif(worktree,''),nullif(?,'')), branch=coalesce(nullif(branch,''),nullif(?,'')),
		repo=coalesce(nullif(repo,''),nullif(?,'')), pr=coalesce(nullif(pr,''),nullif(?,'')), updated=? WHERE id=?`,
		p.Worktree, p.Branch, p.Repo, p.PR, s.clock.Now().Unix(), id)
}
