package store

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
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
// ended the same way: Differs names the difference, Uncounted why a marked
// input is no difference, and both are empty for those that agreed.
type Tally struct {
	SessionType string
	Differs     string
	Uncounted   string
	Seen        int64
}

// Unread is why a call whose act could not be worked out is uncounted, and
// the mark its row is kept under.
const Unread = "unread"

// shellCalls counts the shell calls a window's slice allowed, and drawnPrefix
// marks a count as it stood when the sample was drawn; neither is a reason an
// input is uncounted.
const (
	shellCalls  = "shell"
	drawnPrefix = "drawn:"
)

// Window is one shadow window of a slice.
type Window struct {
	Opened time.Time
	// Ended is zero while the window is open.
	Ended time.Time
	// Raised says the window was already raised as open too long.
	Raised bool
	// Version and Judging are the check and the code judging its differences
	// that the window was opened under; empty when none was recorded.
	Version string
	Judging string
	// Host is the host the window opened on.
	Host    string
	Tallies []Tally
	// Shell counts the shell calls the slice allowed, by session type.
	Shell map[string]int64
	// Draw is nil until the sample of unread calls is drawn.
	Draw *Draw
}

// Unread counts the window's unread calls by session type.
func (w Window) Unread() map[string]int64 {
	n := map[string]int64{}
	for _, t := range w.Tallies {
		if t.Uncounted == Unread {
			n[t.SessionType] += t.Seen
		}
	}
	return n
}

// Draw is the sample of a window's unread calls, with the window's counts as
// they stood when it was drawn.
type Draw struct {
	At            time.Time
	Shell, Unread map[string]int64
	Calls         []ShadowCall
	// Reviewed is zero until a review of the whole sample is recorded, and
	// Reviewer the session that made it.
	Reviewed time.Time
	Reviewer string
	// Turns are the sessions that ran a turn over the window.
	Turns []string
}

// ShadowCall is one drawn call. Verdict is the first a reader recorded on it,
// and Ruling the operator's on one its reader could not judge.
type ShadowCall struct {
	ID          string
	SessionType string
	// Text is the call with its credentials masked, "" once it is gone.
	Text    string
	Verdict string
	Reader  string
	// Shown is when the core showed the operator the call.
	Shown  time.Time
	Ruling string
}

// Switch is a slice's live switch and its shadow record.
type Switch struct {
	State string
	// Held says the operator turned the switch off: no window opens until
	// the operator returns it to its trial.
	Held bool
	// Reported says the first step's slice report is recorded.
	Reported bool
	// Version is the slice's check as its shadow record judges it, and
	// Judging the code outside its own package that judges its differences;
	// each empty until one is recorded.
	Version string
	Judging string
	// Window is nil when no window is open.
	Window *Window
	// Ended are the windows ended since the switch was last on everywhere,
	// oldest first.
	Ended []Window
}

// SwitchWrite is one change to a switch, written whole or not at all.
type SwitchWrite struct {
	State    string
	Held     bool
	Reported bool
	// Version, when set, replaces the recorded one, and Judging with it;
	// empty keeps both.
	Version string
	Judging string
	// EndWindow closes the open window for good; Raise marks it raised.
	EndWindow bool
	Raise     bool
	// Turn is the session running the turn that makes this change, recorded
	// with the window; empty records none.
	Turn string
	// Sample draws that many of the window's unread calls at random, or all
	// when it holds fewer, and is refused on a window already drawn.
	Sample int
	// Settle records what became of drawn calls.
	Settle []Settled
	// Reviewer records the sample as reviewed by that session.
	Reviewer string
	// Forget removes the text of the window's calls.
	Forget bool
	// Log is appended to the decision log, Report told to the operator.
	Log    *DecisionEntry
	Report string
}

// Settled is what became of one drawn call. A verdict or a ruling is written
// only where none is recorded. Differs, when set, adds a difference to the
// window from the call's session type.
type Settled struct {
	ID      string
	Verdict string
	Reader  string
	Shown   bool
	Ruling  string
	RuledBy string
	Differs string
}

// Observed is one input a slice's shadow run saw.
type Observed struct {
	SessionType string
	Differs     string
	Uncounted   string
	// Shell says the input is a shell call the slice allowed.
	Shell bool
	// Host is the host the shadow run is on.
	Host string
	// Session, ToolUse and Text are kept for an unread call: whose it is and
	// what it said.
	Session string
	ToolUse string
	Text    string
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
	version, _, _, err := s.SwitchCheck(ctx, slice)
	return version, err
}

// SwitchCheck reads what a switch's shadow record is judged by, with no write
// lock: its check's version, the digest of the code judging its differences,
// and whether an open window was opened under another of either.
func (s *Store) SwitchCheck(ctx context.Context, slice string) (version, judging string, stale bool, err error) {
	err = s.db.QueryRowContext(ctx, `SELECT coalesce(version,''), coalesce(judging,''), EXISTS (SELECT 1 FROM shadow_windows w
		WHERE w.slice=s.slice AND w.ended IS NULL
		AND (coalesce(w.version,'')<>coalesce(s.version,'') OR coalesce(w.judging,'')<>coalesce(s.judging,'')))
		FROM live_switches s WHERE slice=?`, slice).Scan(&version, &judging, &stale)
	if errors.Is(err, sql.ErrNoRows) {
		return "", "", false, nil
	}
	return version, judging, stale, busy(err)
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
// one, under the check recorded for the slice, when there is none. A switch
// that is on, or that the operator turned off, takes no record.
func (s *Store) ObserveShadow(ctx context.Context, slice string, o Observed) error {
	at := s.clock.Now().Unix()
	id, err := randomID()
	if err != nil {
		return err
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		var state string
		var held bool
		var version, judging sql.NullString
		err := tx.QueryRowContext(ctx, "SELECT state, held, version, judging FROM live_switches WHERE slice=?", slice).
			Scan(&state, &held, &version, &judging)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		if held || state == SwitchOn {
			return nil
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO shadow_windows (slice, opened, version, judging, host) SELECT ?, ?, ?, ?, ?
			WHERE NOT EXISTS (SELECT 1 FROM shadow_windows WHERE slice=? AND ended IS NULL)`, slice, at, version, judging, o.Host, slice); err != nil {
			return err
		}
		var window int64
		if err := tx.QueryRowContext(ctx, "SELECT id FROM shadow_windows WHERE slice=? AND ended IS NULL", slice).Scan(&window); err != nil {
			return err
		}
		if o.Uncounted == "" {
			err = tally(ctx, tx, window, o.SessionType, o.Differs)
		} else {
			err = count(ctx, tx, window, o.SessionType, o.Uncounted)
		}
		if err != nil {
			return err
		}
		if o.Shell {
			if err := count(ctx, tx, window, o.SessionType, shellCalls); err != nil {
				return err
			}
		}
		if o.Uncounted != Unread {
			return nil
		}
		// Once a reviewed window has forgotten its drawn calls' text nothing reads
		// another's.
		var done bool
		if err := tx.QueryRowContext(ctx, `SELECT reviewed IS NOT NULL AND NOT EXISTS
			(SELECT 1 FROM shadow_calls WHERE window=?1 AND drawn=1 AND text IS NOT NULL) FROM shadow_windows WHERE id=?1`, window).Scan(&done); err != nil {
			return err
		}
		text := sql.NullString{String: redact.Text(o.Text), Valid: o.Text != "" && !done}
		_, err = tx.ExecContext(ctx, `INSERT INTO shadow_calls (id, window, mark, session_type, session, tool_use, text, at)
			VALUES (?,?,?,?,?,?,?,?)`, id, window, Unread, o.SessionType, o.Session, o.ToolUse, text, at)
		return err
	})
}

// randomID names a call by nothing it says, so an id may be published.
func randomID() (string, error) {
	b := make([]byte, 8)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

func tally(ctx context.Context, tx *sql.Tx, window int64, sessionType, differs string) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO shadow_tallies (window, session_type, differs, seen) VALUES (?,?,?,1)
		ON CONFLICT (window, session_type, differs) DO UPDATE SET seen = seen + 1`, window, sessionType, differs)
	return err
}

func count(ctx context.Context, tx *sql.Tx, window int64, sessionType, what string) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO shadow_counts (window, session_type, what, seen) VALUES (?,?,?,1)
		ON CONFLICT (window, session_type, what) DO UPDATE SET seen = seen + 1`, window, sessionType, what)
	return err
}

// ProveSandbox records that a run on host showed the real sandbox refusing
// what the slice's profile denies, for that version of it.
func (s *Store) ProveSandbox(ctx context.Context, host, slice, version string) error {
	if host == "" || slice == "" || version == "" {
		return errors.New("store: a sandbox proof names its host, slice and version")
	}
	at := s.clock.Now().Unix()
	return s.write(ctx, func(tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, `INSERT INTO sandbox_proofs (host, slice, version, at) VALUES (?,?,?,?)
			ON CONFLICT (host, slice, version) DO UPDATE SET at=excluded.at`, host, slice, version, at)
		return err
	})
}

// SandboxProven reports whether such a run is recorded.
func (s *Store) SandboxProven(ctx context.Context, host, slice, version string) (bool, error) {
	var proven bool
	err := s.db.QueryRowContext(ctx, "SELECT EXISTS (SELECT 1 FROM sandbox_proofs WHERE host=? AND slice=? AND version=?)", host, slice, version).Scan(&proven)
	return proven, busy(err)
}

// UpdateSwitch hands decide the switch and the clock's reading under the
// write lock, and writes what it returns; nil leaves the switch as it is.
// With use, the write happens only on an approval record that matches it,
// unused and unexpired, and a record with no scope is used up by it.
// The switch's time stays the one it took its state at for its recorded check:
// a write that changes neither, such as another trial's, does not move it.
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
		if _, err := tx.ExecContext(ctx, `INSERT INTO live_switches (slice, state, held, reported, version, judging, at) VALUES (?,?,?,?,?,?,?)
			ON CONFLICT (slice) DO UPDATE SET state=excluded.state, held=excluded.held, reported=excluded.reported,
			judging=CASE WHEN excluded.version IS NULL THEN live_switches.judging ELSE excluded.judging END,
			version=coalesce(excluded.version, live_switches.version),
			at=CASE WHEN excluded.state=live_switches.state AND coalesce(excluded.version, live_switches.version) IS live_switches.version
				THEN live_switches.at ELSE excluded.at END`,
			slice, w.State, w.Held, w.Reported, version, w.Judging, now.Unix()); err != nil {
			return err
		}
		if w.State == SwitchOn && cur.State != SwitchOn {
			if _, err := tx.ExecContext(ctx, `UPDATE live_switches SET on_window=(SELECT max(id) FROM shadow_windows WHERE slice=?1) WHERE slice=?1`, slice); err != nil {
				return err
			}
		}
		if err := writeSample(ctx, tx, window, cur.Window, *w, now); err != nil {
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

// writeSample writes what a change does to the window's unread calls.
func writeSample(ctx context.Context, tx *sql.Tx, id int64, w *Window, change SwitchWrite, now time.Time) error {
	exec := func(q string, args ...any) error {
		_, err := tx.ExecContext(ctx, q, args...)
		return err
	}
	if w == nil {
		if change.Sample > 0 || len(change.Settle) > 0 || change.Reviewer != "" {
			return errors.New("store: no window is open to draw from or review")
		}
		return nil
	}
	if change.Turn != "" {
		if err := exec("INSERT OR IGNORE INTO shadow_turns (window, session) VALUES (?,?)", id, change.Turn); err != nil {
			return err
		}
	}
	if change.Sample > 0 {
		if w.Draw != nil {
			return errors.New("store: the window's sample is already drawn")
		}
		for _, q := range []struct {
			sql  string
			args []any
		}{
			{"UPDATE shadow_windows SET drawn=? WHERE id=?", []any{now.Unix(), id}},
			{`UPDATE shadow_calls SET drawn=1 WHERE id IN (SELECT id FROM shadow_calls WHERE window=? AND mark=? ORDER BY random() LIMIT ?)`,
				[]any{id, Unread, change.Sample}},
			{`INSERT INTO shadow_counts (window, session_type, what, seen) SELECT window, session_type, ?||what, seen
				FROM shadow_counts WHERE window=? AND what IN (?,?)`, []any{drawnPrefix, id, Unread, shellCalls}},
		} {
			if err := exec(q.sql, q.args...); err != nil {
				return err
			}
		}
	}
	for _, c := range change.Settle {
		var typ string
		if err := tx.QueryRowContext(ctx, "SELECT session_type FROM shadow_calls WHERE id=? AND window=? AND drawn=1", c.ID, id).Scan(&typ); err != nil {
			return fmt.Errorf("store: the call %s is not in the window's sample: %w", c.ID, err)
		}
		if err := exec(`UPDATE shadow_calls SET
			reader=CASE WHEN verdict IS NULL AND ?1<>'' THEN ?2 ELSE reader END, verdict=coalesce(verdict, nullif(?1,'')),
			ruled_by=CASE WHEN ruling IS NULL AND ?3<>'' THEN ?4 ELSE ruled_by END, ruling=coalesce(ruling, nullif(?3,'')),
			shown=CASE WHEN ?5 THEN coalesce(shown, ?6) ELSE shown END WHERE id=?7`,
			c.Verdict, c.Reader, c.Ruling, c.RuledBy, c.Shown, now.Unix(), c.ID); err != nil {
			return err
		}
		if c.Differs != "" {
			if err := tally(ctx, tx, id, typ, c.Differs); err != nil {
				return err
			}
		}
	}
	if change.Reviewer != "" {
		if err := exec("UPDATE shadow_windows SET reviewed=?, reviewer=? WHERE id=?", now.Unix(), change.Reviewer, id); err != nil {
			return err
		}
	}
	if change.Forget || change.EndWindow {
		return exec("UPDATE shadow_calls SET text=NULL WHERE window=?", id)
	}
	return nil
}

// readSwitch reads a switch with its open window, whose id it also returns,
// and the windows ended since it was last on everywhere.
func readSwitch(ctx context.Context, tx *sql.Tx, slice string) (Switch, int64, error) {
	sw := Switch{State: SwitchOff}
	var since int64
	err := tx.QueryRowContext(ctx, `SELECT state, held, reported, coalesce(version,''), coalesce(judging,''), coalesce(on_window,0)
		FROM live_switches WHERE slice=?`, slice).Scan(&sw.State, &sw.Held, &sw.Reported, &sw.Version, &sw.Judging, &since)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return sw, 0, err
	}
	rows, err := tx.QueryContext(ctx, `SELECT id, opened, ended, raised IS NOT NULL, coalesce(version,''), coalesce(judging,''), coalesce(host,''),
		drawn, reviewed, coalesce(reviewer,'') FROM shadow_windows WHERE slice=? AND (ended IS NULL OR id>?) ORDER BY id`, slice, since)
	if err != nil {
		return sw, 0, err
	}
	defer rows.Close()
	var ids []int64
	var windows []Window
	for rows.Next() {
		var id, opened int64
		var ended, drawn, reviewed sql.NullInt64
		var reviewer string
		var w Window
		if err := rows.Scan(&id, &opened, &ended, &w.Raised, &w.Version, &w.Judging, &w.Host, &drawn, &reviewed, &reviewer); err != nil {
			return sw, 0, err
		}
		w.Opened, w.Ended = time.Unix(opened, 0).UTC(), readStamp(ended)
		if drawn.Valid {
			w.Draw = &Draw{At: readStamp(drawn), Reviewed: readStamp(reviewed), Reviewer: reviewer}
		}
		ids, windows = append(ids, id), append(windows, w)
	}
	if err := rows.Err(); err != nil {
		return sw, 0, err
	}
	var open int64
	for i, w := range windows {
		if err := readCounts(ctx, tx, ids[i], &w); err != nil {
			return sw, 0, err
		}
		if !w.Ended.IsZero() {
			sw.Ended = append(sw.Ended, w)
			continue
		}
		if err := readSample(ctx, tx, ids[i], w.Draw); err != nil {
			return sw, 0, err
		}
		sw.Window, open = &w, ids[i]
	}
	return sw, open, nil
}

// readStamp is a stored time, zero when there is none.
func readStamp(at sql.NullInt64) time.Time {
	if !at.Valid {
		return time.Time{}
	}
	return time.Unix(at.Int64, 0).UTC()
}

func readCounts(ctx context.Context, tx *sql.Tx, id int64, w *Window) error {
	rows, err := tx.QueryContext(ctx, `SELECT session_type, differs, '', seen FROM shadow_tallies WHERE window=?1
		UNION ALL SELECT session_type, '', what, seen FROM shadow_counts WHERE window=?1 ORDER BY 3, 1, 2`, id)
	if err != nil {
		return err
	}
	defer rows.Close()
	if w.Draw != nil {
		w.Draw.Shell, w.Draw.Unread = map[string]int64{}, map[string]int64{}
	}
	for rows.Next() {
		var t Tally
		if err := rows.Scan(&t.SessionType, &t.Differs, &t.Uncounted, &t.Seen); err != nil {
			return err
		}
		switch {
		case t.Uncounted == shellCalls:
			if w.Shell == nil {
				w.Shell = map[string]int64{}
			}
			w.Shell[t.SessionType] = t.Seen
		case w.Draw != nil && t.Uncounted == drawnPrefix+shellCalls:
			w.Draw.Shell[t.SessionType] = t.Seen
		case w.Draw != nil && t.Uncounted == drawnPrefix+Unread:
			w.Draw.Unread[t.SessionType] = t.Seen
		default:
			w.Tallies = append(w.Tallies, t)
		}
	}
	return rows.Err()
}

func readSample(ctx context.Context, tx *sql.Tx, id int64, d *Draw) error {
	if d == nil {
		return nil
	}
	rows, err := tx.QueryContext(ctx, `SELECT id, session_type, coalesce(text,''), coalesce(verdict,''), coalesce(reader,''), shown, coalesce(ruling,'')
		FROM shadow_calls WHERE window=? AND drawn=1 ORDER BY id`, id)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var c ShadowCall
		var shown sql.NullInt64
		if err := rows.Scan(&c.ID, &c.SessionType, &c.Text, &c.Verdict, &c.Reader, &shown, &c.Ruling); err != nil {
			return err
		}
		c.Shown = readStamp(shown)
		d.Calls = append(d.Calls, c)
	}
	if err := rows.Err(); err != nil {
		return err
	}
	turns, err := tx.QueryContext(ctx, "SELECT session FROM shadow_turns WHERE window=? ORDER BY session", id)
	if err != nil {
		return err
	}
	defer turns.Close()
	for turns.Next() {
		var session string
		if err := turns.Scan(&session); err != nil {
			return err
		}
		d.Turns = append(d.Turns, session)
	}
	return turns.Err()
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
