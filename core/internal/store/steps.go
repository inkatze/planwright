package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"
)

// How a step run came to the store.
const (
	// StepOff is a run opened while the step machine was off: the shell path
	// wrote its records, and the store holds only what the core's own verbs
	// added.
	StepOff = "off"
	// StepLive is a run opened while the machine decided: the store holds
	// every record of it.
	StepLive = "live"
	// StepAdopted is a run the machine took over whole when it first decided
	// in its worktree: its records stand as they were, and it takes no more.
	StepAdopted = "adopted"
)

// ErrNoStepRun is a run the store does not hold.
var ErrNoStepRun = errors.New("the store holds no such run")

// ErrStepRunExists is a run opened twice.
var ErrStepRunExists = errors.New("the store already holds that run")

// StepUnit is a unit of work: a spec task, a flight or a mission-control
// launch, known by the worktree and branch it runs on.
type StepUnit struct {
	Worktree string
	Branch   string
	Kind     string
}

// StepState is one resolved step of a point.
type StepState struct {
	Step    string
	Kind    string
	Posture string
	State   string
	// Started and StartHead are the core's stamps of the pass under way.
	Started   time.Time
	StartHead string
}

// StepPoint is one point of a run, with its steps in list order.
type StepPoint struct {
	Point    string
	State    string
	Resolved time.Time
	Ended    time.Time
	Steps    []StepState
}

// StepRecord is one record of a run as its cache file holds it.
type StepRecord struct {
	Seq     int
	Name    string
	Point   string
	Step    string
	Outcome string
	Body    []byte
	// Unverified marks a record adopted from a cache the machine did not
	// write: its bytes are whatever the cache held.
	Unverified bool
}

// StepRun is a run's whole state.
type StepRun struct {
	Worktree string
	Run      string
	Origin   string
	Points   []StepPoint
	// Records are in sequence order. A stored record never changes; a change
	// appends.
	Records []StepRecord
}

func nanos(t time.Time) sql.NullInt64 {
	return sql.NullInt64{Int64: t.UnixNano(), Valid: !t.IsZero()}
}

func fromNanos(n sql.NullInt64) time.Time {
	if !n.Valid {
		return time.Time{}
	}
	return time.Unix(0, n.Int64).UTC()
}

// OpenStepRun records a new run of a unit, and the unit with its first.
func (s *Store) OpenStepRun(ctx context.Context, u StepUnit, run, origin string) error {
	if u.Worktree == "" || run == "" {
		return errors.New("store: a step run needs a worktree and a run id")
	}
	at := s.clock.Now().UnixNano()
	return s.write(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, `INSERT INTO step_units (worktree, branch, kind, opened) VALUES (?,?,?,?)
			ON CONFLICT (worktree, branch) DO NOTHING`, u.Worktree, u.Branch, u.Kind, at); err != nil {
			return err
		}
		r, err := tx.ExecContext(ctx, `INSERT INTO step_runs (unit, worktree, run, origin, opened)
			SELECT id, ?, ?, ?, ? FROM step_units WHERE worktree=? AND branch=?
			ON CONFLICT (worktree, run) DO NOTHING`, u.Worktree, run, origin, at, u.Worktree, u.Branch)
		if err != nil {
			return err
		}
		if n, err := r.RowsAffected(); err != nil || n != 1 {
			return errors.Join(err, fmt.Errorf("%w: %s", ErrStepRunExists, run))
		}
		return nil
	})
}

// StepRun reads a run's state.
func (s *Store) StepRun(ctx context.Context, worktree, run string) (*StepRun, error) {
	var out *StepRun
	err := s.write(ctx, func(tx *sql.Tx) error {
		r, _, err := readStepRun(ctx, tx, worktree, run)
		out = r
		return err
	})
	return out, err
}

// UpdateStepRun hands change the run under the write lock and stores what it
// leaves: the points and their steps as changed, and each record past the
// ones stored. An error from change stores nothing.
func (s *Store) UpdateStepRun(ctx context.Context, worktree, run string, change func(*StepRun) error) error {
	at := s.clock.Now().UnixNano()
	return s.write(ctx, func(tx *sql.Tx) error {
		r, id, err := readStepRun(ctx, tx, worktree, run)
		if err != nil {
			return err
		}
		stored := len(r.Records)
		if err := change(r); err != nil {
			return err
		}
		if len(r.Records) < stored {
			return errors.New("store: a stored step record cannot be removed")
		}
		if _, err := tx.ExecContext(ctx, "UPDATE step_runs SET origin=? WHERE id=?", r.Origin, id); err != nil {
			return err
		}
		if err := writeStepPoints(ctx, tx, id, r.Points); err != nil {
			return err
		}
		return writeStepRecords(ctx, tx, id, r.Records[stored:], at)
	})
}

func readStepRun(ctx context.Context, tx *sql.Tx, worktree, run string) (*StepRun, int64, error) {
	r := &StepRun{Worktree: worktree, Run: run}
	var id int64
	err := tx.QueryRowContext(ctx, "SELECT id, origin FROM step_runs WHERE worktree=? AND run=?", worktree, run).Scan(&id, &r.Origin)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, 0, fmt.Errorf("%w: %s", ErrNoStepRun, run)
	}
	if err != nil {
		return nil, 0, err
	}
	if r.Points, err = readStepPoints(ctx, tx, id); err != nil {
		return nil, 0, err
	}
	if r.Records, err = readStepRecords(ctx, tx, id); err != nil {
		return nil, 0, err
	}
	return r, id, nil
}

func readStepPoints(ctx context.Context, tx *sql.Tx, id int64) ([]StepPoint, error) {
	rows, err := tx.QueryContext(ctx, "SELECT point, state, resolved, ended FROM step_points WHERE run=? ORDER BY resolved, point", id)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var points []StepPoint
	for rows.Next() {
		var p StepPoint
		var resolved, ended sql.NullInt64
		if err := rows.Scan(&p.Point, &p.State, &resolved, &ended); err != nil {
			return nil, err
		}
		p.Resolved, p.Ended = fromNanos(resolved), fromNanos(ended)
		points = append(points, p)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	for i := range points {
		if points[i].Steps, err = readStepStates(ctx, tx, id, points[i].Point); err != nil {
			return nil, err
		}
	}
	return points, nil
}

func readStepStates(ctx context.Context, tx *sql.Tx, id int64, point string) ([]StepState, error) {
	rows, err := tx.QueryContext(ctx, `SELECT step, kind, posture, state, started, coalesce(start_head,'')
		FROM step_states WHERE run=? AND point=? ORDER BY position`, id, point)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var steps []StepState
	for rows.Next() {
		var st StepState
		var started sql.NullInt64
		if err := rows.Scan(&st.Step, &st.Kind, &st.Posture, &st.State, &started, &st.StartHead); err != nil {
			return nil, err
		}
		st.Started = fromNanos(started)
		steps = append(steps, st)
	}
	return steps, rows.Err()
}

func readStepRecords(ctx context.Context, tx *sql.Tx, id int64) ([]StepRecord, error) {
	rows, err := tx.QueryContext(ctx, "SELECT seq, name, point, step, outcome, body, verified FROM step_records WHERE run=? ORDER BY seq", id)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var recs []StepRecord
	for rows.Next() {
		var rec StepRecord
		var verified bool
		if err := rows.Scan(&rec.Seq, &rec.Name, &rec.Point, &rec.Step, &rec.Outcome, &rec.Body, &verified); err != nil {
			return nil, err
		}
		rec.Unverified = !verified
		recs = append(recs, rec)
	}
	return recs, rows.Err()
}

func writeStepPoints(ctx context.Context, tx *sql.Tx, id int64, points []StepPoint) error {
	if _, err := tx.ExecContext(ctx, "DELETE FROM step_states WHERE run=?", id); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, "DELETE FROM step_points WHERE run=?", id); err != nil {
		return err
	}
	for _, p := range points {
		if _, err := tx.ExecContext(ctx, "INSERT INTO step_points (run, point, state, resolved, ended) VALUES (?,?,?,?,?)",
			id, p.Point, p.State, p.Resolved.UnixNano(), nanos(p.Ended)); err != nil {
			return err
		}
		for i, st := range p.Steps {
			if _, err := tx.ExecContext(ctx, `INSERT INTO step_states (run, point, position, step, kind, posture, state, started, start_head)
				VALUES (?,?,?,?,?,?,?,?,?)`, id, p.Point, i, st.Step, st.Kind, st.Posture, st.State, nanos(st.Started), st.StartHead); err != nil {
				return err
			}
		}
	}
	return nil
}

func writeStepRecords(ctx context.Context, tx *sql.Tx, id int64, recs []StepRecord, at int64) error {
	for _, rec := range recs {
		if _, err := tx.ExecContext(ctx, "INSERT INTO step_records (run, seq, name, point, step, outcome, body, verified, at) VALUES (?,?,?,?,?,?,?,?,?)",
			id, rec.Seq, rec.Name, rec.Point, rec.Step, rec.Outcome, rec.Body, !rec.Unverified, at); err != nil {
			return err
		}
	}
	return nil
}

// StepCache reads every run the store holds for a worktree, in run order, and
// whether the machine has adopted the worktree's cache.
func (s *Store) StepCache(ctx context.Context, worktree string) (adopted bool, runs []StepRun, err error) {
	err = s.write(ctx, func(tx *sql.Tx) error {
		adopted, runs = false, nil
		var at int64
		switch err := tx.QueryRowContext(ctx, "SELECT adopted FROM step_caches WHERE worktree=?", worktree).Scan(&at); {
		case err == nil:
			adopted = true
		case !errors.Is(err, sql.ErrNoRows):
			return err
		}
		ids, err := stepRunIDs(ctx, tx, worktree)
		if err != nil {
			return err
		}
		for _, run := range ids {
			r, _, err := readStepRun(ctx, tx, worktree, run)
			if err != nil {
				return err
			}
			runs = append(runs, *r)
		}
		return nil
	})
	return adopted, runs, err
}

func stepRunIDs(ctx context.Context, tx *sql.Tx, worktree string) ([]string, error) {
	rows, err := tx.QueryContext(ctx, "SELECT run FROM step_runs WHERE worktree=? ORDER BY run", worktree)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var ids []string
	for rows.Next() {
		var run string
		if err := rows.Scan(&run); err != nil {
			return nil, err
		}
		ids = append(ids, run)
	}
	return ids, rows.Err()
}

// AdoptStepCache marks a worktree's cache adopted and takes over the runs
// found in it: one the store did not hold is stored whole, and one opened
// while the machine was off gains the records the shell path wrote. Every one
// of them is adopted and takes no more records. A cache already adopted is
// left as it is.
func (s *Store) AdoptStepCache(ctx context.Context, worktree string, found []StepRun) error {
	at := s.clock.Now().UnixNano()
	return s.write(ctx, func(tx *sql.Tx) error {
		r, err := tx.ExecContext(ctx, "INSERT INTO step_caches (worktree, adopted) VALUES (?,?) ON CONFLICT (worktree) DO NOTHING", worktree, at)
		if err != nil {
			return err
		}
		if n, err := r.RowsAffected(); err != nil || n == 0 {
			return err
		}
		for _, f := range found {
			if err := adoptStepRun(ctx, tx, worktree, f, at); err != nil {
				return err
			}
		}
		_, err = tx.ExecContext(ctx, "UPDATE step_runs SET origin=? WHERE worktree=? AND origin=?", StepAdopted, worktree, StepOff)
		return err
	})
}

func adoptStepRun(ctx context.Context, tx *sql.Tx, worktree string, f StepRun, at int64) error {
	if _, err := tx.ExecContext(ctx, `INSERT INTO step_runs (worktree, run, origin, opened) VALUES (?,?,?,?)
		ON CONFLICT (worktree, run) DO NOTHING`, worktree, f.Run, StepAdopted, at); err != nil {
		return err
	}
	var id int64
	var origin string
	if err := tx.QueryRowContext(ctx, "SELECT id, origin FROM step_runs WHERE worktree=? AND run=?", worktree, f.Run).Scan(&id, &origin); err != nil {
		return err
	}
	if origin == StepLive {
		return nil
	}
	have, err := readStepRecords(ctx, tx, id)
	if err != nil {
		return err
	}
	seqs := map[int]bool{}
	for _, rec := range have {
		seqs[rec.Seq] = true
	}
	var missing []StepRecord
	for _, rec := range f.Records {
		if !seqs[rec.Seq] {
			rec.Unverified = true
			missing = append(missing, rec)
		}
	}
	return writeStepRecords(ctx, tx, id, missing, at)
}

// PutStepBegin keeps the core's reading of its clock and of git at a step's
// begin, made while the machine does not decide, for the step's write.
func (s *Store) PutStepBegin(ctx context.Context, worktree, run, point, step string, at time.Time, head string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, `INSERT INTO step_begins (worktree, run, point, step, at, head) VALUES (?,?,?,?,?,?)
			ON CONFLICT (worktree, run, point, step) DO UPDATE SET at=excluded.at, head=excluded.head`,
			worktree, run, point, step, at.UnixNano(), head)
		return err
	})
}

// StepBegin reads a begin PutStepBegin kept; ok is false when there is none.
func (s *Store) StepBegin(ctx context.Context, worktree, run, point, step string) (at time.Time, head string, ok bool, err error) {
	err = s.write(ctx, func(tx *sql.Tx) error {
		var n int64
		switch err := tx.QueryRowContext(ctx, "SELECT at, head FROM step_begins WHERE worktree=? AND run=? AND point=? AND step=?",
			worktree, run, point, step).Scan(&n, &head); {
		case errors.Is(err, sql.ErrNoRows):
			return nil
		case err != nil:
			return err
		}
		at, ok = time.Unix(0, n).UTC(), true
		return nil
	})
	return at, head, ok, err
}

// DropStepBegin forgets a begin once its step is written.
func (s *Store) DropStepBegin(ctx context.Context, worktree, run, point, step string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, "DELETE FROM step_begins WHERE worktree=? AND run=? AND point=? AND step=?", worktree, run, point, step)
		return err
	})
}
