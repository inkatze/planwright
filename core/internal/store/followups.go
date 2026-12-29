package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"
)

// ActCloseFixed is the act of an operator record that closes what was opened
// over a refusal, named as its target.
const ActCloseFixed = "close-fixed"

const (
	entryPrefix    = "decision:"
	approvalPrefix = "approval:"
)

// tierHarness is the tier of a refusal the harness made.
const tierHarness = "harness"

// answers holds for an entry d of the engine's or the harness's: a call's
// other entries are the sandbox profile's, a shell guard's and the question
// check's, under the tiers package hook gives them.
const answers = "d.tier NOT IN ('sandbox-profile','shell-guard','question-check')"

// ErrNotReplayed is a close as fixed with nothing to show that the refusal is
// gone.
var ErrNotReplayed = errors.New("store: it was opened over a refusal, and closes on a later entry of this host's decision log that allows the same call, or on an operator record")

func entryRef(id int64) string { return entryPrefix + strconv.FormatInt(id, 10) }

// OpenOver records the refusal a request is about, by its number in the
// decision log.
func (s *Store) OpenOver(ctx context.Context, rt Routing, id, by string, entry int64) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		if _, err := heldBy(ctx, tx, rt, id, by); err != nil {
			return err
		}
		return s.openOver(ctx, tx, Request+":"+id, entry)
	})
}

func (s *Store) openOver(ctx context.Context, tx *sql.Tx, subject string, entry int64) error {
	r, err := tx.ExecContext(ctx, `INSERT INTO opened_over (subject,host,entry,call,at)
		SELECT ?, (SELECT id FROM host), d.id, d.call, ? FROM decisions d WHERE d.id=? AND d.outcome='deny' AND d.call IS NOT NULL AND `+answers, subject, s.clock.Now().Unix(), entry)
	if err != nil {
		return err
	}
	if n, err := r.RowsAffected(); err != nil || n == 0 {
		return errors.Join(err, fmt.Errorf("store: %s is no refusal of a call in the decision log", entryRef(entry)))
	}
	return nil
}

// replayed refuses the close of what was opened over a refusal unless ref
// names a later entry of this host's log that allowed the same call and that
// the harness did not then refuse, or an operator record of the close. A log
// entry or an operator record settles nothing else.
func (s *Store) replayed(ctx context.Context, tx *sql.Tx, subject, ref string) error {
	var host, call string
	var over int64
	err := tx.QueryRowContext(ctx, "SELECT host, entry, call FROM opened_over WHERE subject=?", subject).Scan(&host, &over, &call)
	approval, approved := strings.CutPrefix(ref, approvalPrefix)
	entry, logged := strings.CutPrefix(ref, entryPrefix)
	if errors.Is(err, sql.ErrNoRows) {
		if approved || logged {
			return fmt.Errorf("%w: %s was opened over no refusal", ErrNoEvidence, subject)
		}
		return nil
	}
	if err != nil {
		return err
	}
	if approved {
		return s.consume(ctx, tx, ApprovalUse{ID: approval, Act: ActCloseFixed, Target: subject})
	}
	id, err := strconv.ParseInt(entry, 10, 64)
	if !logged || err != nil {
		return ErrNotReplayed
	}
	var ok bool
	err = tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM decisions d WHERE d.id=?1 AND d.id>?2 AND d.call=?3 AND d.outcome='allow' AND d.tool_use IS NOT NULL
		AND `+answers+` AND ?4=(SELECT id FROM host) AND NOT EXISTS (SELECT 1 FROM decisions r WHERE r.tool_use=d.tool_use AND r.session IS d.session AND r.tier=?5))`,
		id, over, call, host, tierHarness).Scan(&ok)
	if err == nil && !ok {
		err = ErrNotReplayed
	}
	return err
}

// consume uses an approval record for one act.
func (s *Store) consume(ctx context.Context, tx *sql.Tx, use ApprovalUse) error {
	now := s.clock.Now()
	single, err := matchApproval(ctx, tx, use, now)
	if err != nil || !single {
		return err
	}
	_, err = tx.ExecContext(ctx, "UPDATE approvals SET used=? WHERE id=?", now.Unix(), use.ID)
	return err
}

// FollowUps are a program's open follow-ups, oldest first.
func (s *Store) FollowUps(ctx context.Context, program string) ([]WorkProduct, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT id, text, coalesce(day,0), coalesce(event,''),
		coalesce((SELECT entry FROM opened_over WHERE subject='follow-up:'||w.id),0)
		FROM work_products w WHERE kind='follow-up' AND state='open' AND coalesce(program,'')=? ORDER BY at, id`, program)
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []WorkProduct
	for rows.Next() {
		p, day := WorkProduct{Kind: FollowUp, Program: program}, int64(0)
		if err := rows.Scan(&p.ID, &p.Text, &day, &p.Event, &p.Over); err != nil {
			return nil, err
		}
		if day != 0 {
			p.Day = time.Unix(day, 0).UTC()
		}
		out = append(out, p)
	}
	return out, rows.Err()
}

// LoggedCall is an entry of the decision log that names its call.
type LoggedCall struct {
	ID                            int64
	Session, Outcome, Tier, Class string
	At                            time.Time
}

// Refusals are the latest refused calls of a program's sessions, newest first,
// or, after one of them, the later entries that allowed the same call.
func (s *Store) Refusals(ctx context.Context, program string, after int64, most int) ([]LoggedCall, error) {
	where := "d.outcome='deny' AND ?2=0"
	if after != 0 {
		where = "d.outcome='allow' AND d.id>?2 AND d.call=(SELECT call FROM decisions WHERE id=?2)"
	}
	rows, err := s.db.QueryContext(ctx, `SELECT d.id, d.session, d.outcome, d.tier, coalesce(d.class,''), d.at FROM decisions d JOIN sessions s ON s.id=d.session
		WHERE d.call IS NOT NULL AND `+answers+` AND coalesce(s.program,'')=?1 AND `+where+` ORDER BY d.id DESC LIMIT ?3`, program, after, most)
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []LoggedCall
	for rows.Next() {
		var c LoggedCall
		var at int64
		if err := rows.Scan(&c.ID, &c.Session, &c.Outcome, &c.Tier, &c.Class, &at); err != nil {
			return nil, err
		}
		c.At = time.Unix(at, 0).UTC()
		out = append(out, c)
	}
	return out, rows.Err()
}

// SetTrigger changes when an open follow-up is due, to a day or an event yet
// to come, and ends what its earlier trigger raised.
func (s *Store) SetTrigger(ctx context.Context, id string, day time.Time, event string) error {
	now := s.clock.Now()
	if day.IsZero() == (event == "") || !day.IsZero() && !day.After(now) {
		return errors.New("store: a follow-up's trigger is one day to come, or one event")
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		r, err := tx.ExecContext(ctx, "UPDATE work_products SET day=?, event=nullif(?,''), since=?, trigger_n=trigger_n+1 WHERE kind='follow-up' AND id=? AND state='open'",
			dayOf(day), event, now.Unix(), id)
		if err != nil {
			return err
		}
		if n, err := r.RowsAffected(); err != nil || n == 0 {
			return errors.Join(err, fmt.Errorf("store: no open follow-up %q", id))
		}
		return s.endRaise(ctx, tx, id)
	})
}

// endRaise ends the items a follow-up raised.
func (s *Store) endRaise(ctx context.Context, tx *sql.Tx, id string) error {
	_, err := tx.ExecContext(ctx, "UPDATE inbox_items SET state='read', done=? WHERE kind='follow-up' AND refers=? AND state IN ('queued','delivered')",
		s.clock.Now().Unix(), id)
	return err
}

// due is a follow-up whose trigger is met, since when.
type due struct {
	id, program, text string
	trigger           int
	since             int64
}

func dueFollowUps(ctx context.Context, q querier, now time.Time) ([]due, error) {
	rows, err := q.QueryContext(ctx, `SELECT id, program, text, trigger_n, fell FROM (
		SELECT id, coalesce(program,'') AS program, text, trigger_n, at, CASE WHEN day IS NOT NULL THEN day ELSE
			(SELECT min(e.at) FROM events e WHERE e.at>=w.since AND w.event IN (e.kind, e.kind||' '||e.subject)) END AS fell
		FROM work_products w WHERE kind='follow-up' AND state='open') WHERE fell<=? ORDER BY fell, id`, now.Unix())
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []due
	for rows.Next() {
		var d due
		if err := rows.Scan(&d.id, &d.program, &d.text, &d.trigger, &d.since); err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

// RaiseFollowUps queues one item for each open follow-up whose trigger is met,
// timed from when it fell due, for its program's mission control or the next
// in the owner order while nobody holds that name.
func (s *Store) RaiseFollowUps(ctx context.Context, rt Routing) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		all, err := dueFollowUps(ctx, tx, s.clock.Now())
		if err != nil {
			return err
		}
		for _, d := range all {
			owner, err := fallback(ctx, tx, rt, d.program, "")
			if err != nil {
				return err
			}
			id := fmt.Sprintf("follow-up:%s:%d", d.id, d.trigger)
			it, err := itemOf(ctx, tx, id)
			switch {
			case err != nil:
				return err
			case it == nil:
				err = s.insertItem(ctx, tx, Item{ID: id, Kind: KindFollowUp, Program: d.program, Source: "core", Owner: owner,
					Body: fmt.Sprintf("Follow-up %s is due: %s", d.id, d.text), At: time.Unix(d.since, 0).UTC(), Refers: d.id})
			case it.Owner != owner:
				_, err = tx.ExecContext(ctx, "UPDATE inbox_items SET owner=? WHERE id=? AND state IN ('queued','delivered')", owner, id)
			}
			if err != nil {
				return err
			}
		}
		return nil
	})
}
