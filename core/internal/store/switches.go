package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"

	"github.com/inkatze/planwright/core/internal/redact"
)

// States of a live switch. A slice with no row is off.
const (
	SwitchOff = "off"
	// SwitchProgram is on for the slice's one named program only.
	SwitchProgram = "program"
	SwitchOn      = "on"
)

// OperatorReport is the kind of an event written for the operator to be told.
const OperatorReport = "operator-report"

// ErrNoApproval is why UpdateSwitch wrote nothing: the approval record named
// is missing, used or expired, or names another act, target or commit.
var ErrNoApproval = errors.New("no approval record matches the act")

// Tally counts the inputs a shadow window saw from one session type that
// differed the same way; Differs is empty for those that agreed.
type Tally struct {
	SessionType string
	Differs     string
	Seen        int64
}

// Window is a slice's open shadow window.
type Window struct {
	Opened time.Time
	// Raised says the window was already raised as open too long.
	Raised  bool
	Tallies []Tally
}

// Switch is a slice's live switch and its shadow record.
type Switch struct {
	State string
	// Held says the operator turned the switch off: no window opens until
	// the operator returns it to its trial.
	Held bool
	// Reported says the first step's slice report is recorded.
	Reported bool
	// Version is the slice's check as its shadow record judges it; empty
	// until one is recorded.
	Version string
	// Window is nil when no window is open.
	Window *Window
}

// SwitchWrite is one change to a switch, written whole or not at all.
type SwitchWrite struct {
	State    string
	Held     bool
	Reported bool
	// Version, when set, replaces the recorded one; empty keeps it.
	Version string
	// EndWindow closes the open window for good; Raise marks it raised.
	EndWindow bool
	Raise     bool
	// Log is appended to the decision log, Report told to the operator.
	Log    *DecisionEntry
	Report string
}

// ApprovalUse names the approval record an act rests on, and the act, target
// and commit the record must carry.
type ApprovalUse struct {
	ID     string
	Act    string
	Target string
	Commit string
	// Text is the digest of the exact text the record approves, for an act
	// that sends one; empty for every other.
	Text string
}

// MatchApproval holds the record an act rests on to that act, unused and
// unexpired, and leaves it as it is: for an act that is safe to repeat, which
// spends its record only once it is done.
func (s *Store) MatchApproval(ctx context.Context, use ApprovalUse) error {
	now := s.clock.Now().UTC()
	return s.write(ctx, func(tx *sql.Tx) error {
		_, err := matchApproval(ctx, tx, use, now)
		return err
	})
}

// UseApproval matches the record as MatchApproval does and spends it: a
// record with no scope answers for one act and no second.
func (s *Store) UseApproval(ctx context.Context, use ApprovalUse) error {
	now := s.clock.Now().UTC()
	return s.write(ctx, func(tx *sql.Tx) error {
		single, err := matchApproval(ctx, tx, use, now)
		if err != nil || !single {
			return err
		}
		_, err = tx.ExecContext(ctx, "UPDATE approvals SET used=? WHERE id=?", now.Unix(), use.ID)
		return err
	})
}

// SwitchState reads a switch's state alone.
func (s *Store) SwitchState(ctx context.Context, slice string) (string, error) {
	var state string
	err := s.db.QueryRowContext(ctx, "SELECT state FROM live_switches WHERE slice=?", slice).Scan(&state)
	if errors.Is(err, sql.ErrNoRows) {
		return SwitchOff, nil
	}
	return state, busy(err)
}

// SwitchVersion reads the version of a switch's check alone, with no write
// lock; "" when none is recorded.
func (s *Store) SwitchVersion(ctx context.Context, slice string) (string, error) {
	var version sql.NullString
	err := s.db.QueryRowContext(ctx, "SELECT version FROM live_switches WHERE slice=?", slice).Scan(&version)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return version.String, busy(err)
}

// ReadSwitch reads a switch with its open window, in one read that takes no
// write lock: what it returns can be stale by the time a write acts on it.
func (s *Store) ReadSwitch(ctx context.Context, slice string) (Switch, error) {
	tx, err := s.db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return Switch{}, busy(err)
	}
	// It only read, so the rollback ends it and its error says nothing.
	defer func() { _ = tx.Rollback() }()
	sw, _, err := readSwitch(ctx, tx, slice)
	if err != nil {
		return Switch{}, busy(err)
	}
	return sw, nil
}

// ObserveShadow counts one input in the slice's open shadow window, opening
// one when there is none. A switch that is on, or that the operator turned
// off, takes no record.
func (s *Store) ObserveShadow(ctx context.Context, slice, sessionType, differs string) error {
	at := s.clock.Now().Unix()
	return s.write(ctx, func(tx *sql.Tx) error {
		var state string
		var held bool
		err := tx.QueryRowContext(ctx, "SELECT state, held FROM live_switches WHERE slice=?", slice).Scan(&state, &held)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		if held || state == SwitchOn {
			return nil
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO shadow_windows (slice, opened) SELECT ?, ?
			WHERE NOT EXISTS (SELECT 1 FROM shadow_windows WHERE slice=? AND ended IS NULL)`, slice, at, slice); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `INSERT INTO shadow_tallies (window, session_type, differs, seen)
			SELECT id, ?, ?, 1 FROM shadow_windows WHERE slice=? AND ended IS NULL
			ON CONFLICT (window, session_type, differs) DO UPDATE SET seen = seen + 1`, sessionType, differs, slice)
		return err
	})
}

// UpdateSwitch hands decide the switch and the clock's reading under the
// write lock, and writes what it returns; nil leaves the switch as it is.
// With use, the write happens only on an approval record that matches it,
// unused and unexpired, and a record with no scope is used up by it.
func (s *Store) UpdateSwitch(ctx context.Context, slice string, use *ApprovalUse, decide func(Switch, time.Time) (*SwitchWrite, error)) error {
	now := s.clock.Now().UTC()
	return s.write(ctx, func(tx *sql.Tx) error {
		single := false
		if use != nil {
			var err error
			if single, err = matchApproval(ctx, tx, *use, now); err != nil {
				return err
			}
		}
		cur, window, err := readSwitch(ctx, tx, slice)
		if err != nil {
			return err
		}
		w, err := decide(cur, now)
		if err != nil || w == nil {
			return err
		}
		version := sql.NullString{String: w.Version, Valid: w.Version != ""}
		if _, err := tx.ExecContext(ctx, `INSERT INTO live_switches (slice, state, held, reported, version, at) VALUES (?,?,?,?,?,?)
			ON CONFLICT (slice) DO UPDATE SET state=excluded.state, held=excluded.held, reported=excluded.reported,
			version=coalesce(excluded.version, live_switches.version), at=excluded.at`,
			slice, w.State, w.Held, w.Reported, version, now.Unix()); err != nil {
			return err
		}
		mark := ""
		switch {
		case w.EndWindow:
			mark = "UPDATE shadow_windows SET ended=? WHERE id=?"
		case w.Raise:
			mark = "UPDATE shadow_windows SET raised=? WHERE id=?"
		}
		if mark != "" {
			if _, err := tx.ExecContext(ctx, mark, now.Unix(), window); err != nil {
				return err
			}
		}
		if w.Report != "" {
			if _, err := tx.ExecContext(ctx, "INSERT INTO events (kind, body, at) VALUES (?,?,?)",
				OperatorReport, redact.Text(w.Report), now.Unix()); err != nil {
				return err
			}
		}
		if single {
			if _, err := tx.ExecContext(ctx, "UPDATE approvals SET used=? WHERE id=?", now.Unix(), use.ID); err != nil {
				return err
			}
		}
		if w.Log == nil {
			return nil
		}
		// Last, so no later statement of this change can fail after the line
		// is in the file.
		return s.appendDecision(ctx, tx, *w.Log, now)
	})
}

// readSwitch reads a switch with its open window, whose id it also returns.
func readSwitch(ctx context.Context, tx *sql.Tx, slice string) (Switch, int64, error) {
	sw := Switch{State: SwitchOff}
	err := tx.QueryRowContext(ctx, "SELECT state, held, reported, coalesce(version,'') FROM live_switches WHERE slice=?", slice).
		Scan(&sw.State, &sw.Held, &sw.Reported, &sw.Version)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return sw, 0, err
	}
	var id, opened int64
	var w Window
	err = tx.QueryRowContext(ctx, "SELECT id, opened, raised IS NOT NULL FROM shadow_windows WHERE slice=? AND ended IS NULL", slice).
		Scan(&id, &opened, &w.Raised)
	if errors.Is(err, sql.ErrNoRows) {
		return sw, 0, nil
	}
	if err != nil {
		return sw, 0, err
	}
	w.Opened = time.Unix(opened, 0).UTC()
	rows, err := tx.QueryContext(ctx, "SELECT session_type, differs, seen FROM shadow_tallies WHERE window=? ORDER BY session_type, differs", id)
	if err != nil {
		return sw, 0, err
	}
	defer rows.Close()
	for rows.Next() {
		var t Tally
		if err := rows.Scan(&t.SessionType, &t.Differs, &t.Seen); err != nil {
			return sw, 0, err
		}
		w.Tallies = append(w.Tallies, t)
	}
	sw.Window = &w
	return sw, id, rows.Err()
}

// matchApproval holds the record to the act, target and commit asked for, and
// reports whether it is single-use.
func matchApproval(ctx context.Context, tx *sql.Tx, use ApprovalUse, now time.Time) (bool, error) {
	var act, target, commit, text string
	var scope sql.NullString
	var expires, used sql.NullInt64
	err := tx.QueryRowContext(ctx, "SELECT act, target, commit_sha, coalesce(text_sha,''), scope, expires, used FROM approvals WHERE id=?", use.ID).
		Scan(&act, &target, &commit, &text, &scope, &expires, &used)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return false, fmt.Errorf("%w: there is no record %q", ErrNoApproval, use.ID)
	case err != nil:
		return false, err
	case act != use.Act || target != use.Target || commit != use.Commit || text != use.Text:
		return false, fmt.Errorf("%w: record %q names another act, target, commit or text", ErrNoApproval, use.ID)
	case used.Valid:
		return false, fmt.Errorf("%w: record %q is used", ErrNoApproval, use.ID)
	case expires.Valid && expires.Int64 <= now.Unix():
		return false, fmt.Errorf("%w: record %q has expired", ErrNoApproval, use.ID)
	}
	return !scope.Valid, nil
}
