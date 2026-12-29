package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"
)

const missionControl = "mission-control"

// ActWaive is the act of an operator record that lets a successor take a
// program's name with the record named as its target not acknowledged.
const ActWaive = "waive-handover"

// The modes of a take's refusal: enforced, recorded alone, and not judged.
const (
	TakeEnforce = "enforce"
	TakeShadow  = "shadow"
	TakeOff     = "off"
)

// ErrUnacknowledged is a take over open requests or commitments the successor
// has not acknowledged and no operator record waives.
var ErrUnacknowledged = errors.New("store: the successor has not acknowledged each open request and commitment")

// Taken is what became of a take.
type Taken struct {
	Predecessor string
	Moved       bool
	// Left are the open requests and commitments neither acknowledged nor
	// waived, as kind:id.
	Left []string
	// Unread are the items the predecessor was given and never read.
	Unread []Item
}

// Acknowledge records that a session has the program's open requests and
// commitments it names, each as request:<id> or commitment:<id>.
func (s *Store) Acknowledge(ctx context.Context, program, by string, names []string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		if m, err := memberOf(ctx, tx, by); err != nil || !m.live() {
			return errors.Join(err, fmt.Errorf("store: %q has no live row", by))
		}
		for _, name := range names {
			r, err := tx.ExecContext(ctx, "INSERT INTO acknowledged (record,session,at) SELECT record, ?3, ?4 FROM ("+carried+
				") WHERE record=?2 ON CONFLICT DO NOTHING", program, name, by, s.clock.Now().Unix())
			if err != nil {
				return err
			}
			if n, err := r.RowsAffected(); err != nil || n > 0 {
				if err != nil {
					return err
				}
				continue
			}
			var had bool
			if err := tx.QueryRowContext(ctx, "SELECT EXISTS (SELECT 1 FROM acknowledged WHERE record=? AND session=?)", name, by).Scan(&had); err != nil {
				return err
			}
			if !had {
				return fmt.Errorf("store: %s is no open request or commitment of %s", name, program)
			}
		}
		return nil
	})
}

// carried are the open requests, then the open commitments, of the program ?1
// that its next holder is to have.
const carried = `SELECT 'request:'||id AS record, 0 AS kind, seq AS at FROM requests WHERE program=?1 AND state='open' AND trial=0
	UNION ALL SELECT 'commitment:'||id, 1, at FROM commitments WHERE program=?1 AND state='open'`

// CheckTake is TakeOver with nothing moved and no waiver used, for any live
// session: one the shell path launched may have no mission control's row.
func (s *Store) CheckTake(ctx context.Context, program, successor, mode string) (Taken, error) {
	return s.take(ctx, program, successor, mode, false)
}

// TakeOver moves a program's name to its successor, a live mission control of
// that program, and retires the session that held it. Enforced, it moves
// nothing while an open request or commitment is neither acknowledged by the
// successor nor waived. What would have been refused is recorded once.
func (s *Store) TakeOver(ctx context.Context, program, successor, mode string) (Taken, error) {
	return s.take(ctx, program, successor, mode, true)
}

func (s *Store) take(ctx context.Context, program, successor, mode string, move bool) (Taken, error) {
	var out Taken
	err := s.write(ctx, func(tx *sql.Tx) error {
		out = Taken{}
		succ, err := memberOf(ctx, tx, successor)
		if err != nil {
			return err
		}
		if !succ.live() || program == "" || move && (succ.typ != missionControl || succ.program != program) {
			return fmt.Errorf("store: %q is no live mission control of %q", successor, program)
		}
		if out.Predecessor, err = holderOf(ctx, tx, program); err != nil || out.Predecessor == successor {
			return err
		}
		if mode != TakeOff {
			if err := s.unacknowledged(ctx, tx, &out, program, successor, move); err != nil {
				return err
			}
		}
		if len(out.Left) > 0 {
			if _, err := tx.ExecContext(ctx, "INSERT INTO takes_refused (program,session,records,mode,at) VALUES (?,?,?,?,?) ON CONFLICT DO NOTHING",
				program, successor, strings.Join(out.Left, " "), mode, s.clock.Now().Unix()); err != nil || mode == TakeEnforce {
				return err
			}
		}
		if !move {
			return nil
		}
		if out.Predecessor != "" {
			err = s.handover(ctx, tx, out.Predecessor, successor)
		} else {
			_, err = tx.ExecContext(ctx, "UPDATE sessions SET holds=?, updated=? WHERE id=?", program, s.clock.Now().Unix(), successor)
		}
		if err != nil {
			return err
		}
		out.Moved = true
		out.Unread, err = s.takeUnread(ctx, tx, successor)
		return err
	})
	if err == nil && mode == TakeEnforce && len(out.Left) > 0 {
		err = fmt.Errorf("%w: %s", ErrUnacknowledged, strings.Join(out.Left, ", "))
	}
	return out, err
}

// unacknowledged fills in what the successor has neither acknowledged nor been
// excused by an operator record. A take that goes on uses each record it
// rests on; one that is refused uses none.
func (s *Store) unacknowledged(ctx context.Context, tx *sql.Tx, out *Taken, program, successor string, use bool) error {
	open, err := texts(ctx, tx, "SELECT record FROM ("+carried+`) c WHERE NOT EXISTS
		(SELECT 1 FROM acknowledged a WHERE a.record=c.record AND a.session=?2) ORDER BY kind, at, record`, program, successor)
	if err != nil {
		return err
	}
	var rests []ApprovalUse
	for _, name := range open {
		ids, err := texts(ctx, tx, "SELECT id FROM approvals WHERE act=? AND target=? AND used IS NULL AND (expires IS NULL OR expires>?) ORDER BY at, id LIMIT 1",
			ActWaive, name, s.clock.Now().Unix())
		if err != nil {
			return err
		}
		if len(ids) == 0 {
			out.Left = append(out.Left, name)
			continue
		}
		rests = append(rests, ApprovalUse{ID: ids[0], Act: ActWaive, Target: name})
	}
	if !use || len(out.Left) > 0 {
		return nil
	}
	for _, r := range rests {
		if err := s.consume(ctx, tx, r); err != nil {
			return err
		}
	}
	return nil
}

// OpenUnits are a program's units of work with no completed session, each as
// its latest session's row, oldest first.
func (s *Store) OpenUnits(ctx context.Context, program string) ([]Worker, error) {
	return s.workersWhere(ctx, `program=?1 AND unit<>'' AND state<>'shadow'
		AND NOT EXISTS (SELECT 1 FROM sessions d WHERE d.program=?1 AND d.unit=s.unit AND d.completed IS NOT NULL)
		AND NOT EXISTS (SELECT 1 FROM sessions n WHERE n.program=?1 AND n.unit=s.unit AND n.state<>'shadow'
			AND (n.created>s.created OR n.created=s.created AND n.rowid>s.rowid))`, program)
}

// LiveSessions are a program's live sessions, by name.
func (s *Store) LiveSessions(ctx context.Context, program string) ([]Worker, error) {
	return s.workersWhere(ctx, "program=?1 AND state='live'", program)
}

func (s *Store) workersWhere(ctx context.Context, where string, args ...any) ([]Worker, error) {
	ids, err := texts(ctx, s.db, "SELECT id FROM sessions s WHERE "+where+" ORDER BY id", args...)
	if err != nil {
		return nil, err
	}
	var out []Worker
	for _, id := range ids {
		w, err := workerOf(ctx, s.db, id)
		if err != nil {
			return nil, err
		}
		if w != nil {
			out = append(out, *w)
		}
	}
	return out, nil
}

// Commitments are a program's open commitments, oldest first.
func (s *Store) Commitments(ctx context.Context, program string) ([]Commitment, error) {
	return s.dated(ctx, "SELECT id, program, coalesce(request,''), text, due FROM commitments WHERE program=? AND state='open' ORDER BY at, id", program)
}

// Duties are a program's open duties, oldest first, each in a commitment's
// shape.
func (s *Store) Duties(ctx context.Context, program string) ([]Commitment, error) {
	return s.dated(ctx, "SELECT id, program, '', text, due FROM duties WHERE program=? AND state='open' ORDER BY at, id", program)
}

func (s *Store) dated(ctx context.Context, q, program string) ([]Commitment, error) {
	rows, err := s.db.QueryContext(ctx, q, program)
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []Commitment
	for rows.Next() {
		var c Commitment
		var due sql.NullInt64
		if err := rows.Scan(&c.ID, &c.Program, &c.Request, &c.Text, &due); err != nil {
			return nil, err
		}
		if due.Valid {
			c.Due = time.Unix(due.Int64, 0).UTC()
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

// CloseCommitment closes a program's commitment on the evidence given.
func (s *Store) CloseCommitment(ctx context.Context, program, id, evidence string) error {
	if evidence == "" {
		return fmt.Errorf("store: the commitment %s closes on evidence", id)
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		r, err := tx.ExecContext(ctx, "UPDATE commitments SET state='closed', evidence=? WHERE id=? AND program=? AND state='open'", evidence, id, program)
		if err != nil {
			return err
		}
		if n, err := r.RowsAffected(); err != nil || n == 0 {
			return errors.Join(err, fmt.Errorf("store: %s has no open commitment %q", program, id))
		}
		return nil
	})
}

// UnreadFor are the unread items of whoever holds a program's name.
func (s *Store) UnreadFor(ctx context.Context, program string) ([]Item, error) {
	h, err := holderOf(ctx, s.db, program)
	if err != nil {
		return nil, err
	}
	return items(ctx, s.db, "state IN ('queued','delivered') AND (owner=? OR owner=?)", RoleOwner(program), SessionOwner(h))
}

// PutBrief keeps the brief generated for a subject and gives the one before
// it, "" for a first.
func (s *Store) PutBrief(ctx context.Context, subject, text string) (was string, err error) {
	err = s.write(ctx, func(tx *sql.Tx) error {
		if was, err = briefOf(ctx, tx, subject); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, "INSERT INTO briefs (subject,text,at) VALUES (?,?,?) ON CONFLICT(subject) DO UPDATE SET text=excluded.text, at=excluded.at",
			subject, text, s.clock.Now().Unix())
		return err
	})
	return was, err
}

// Brief is the last brief generated for a subject, "" for none.
func (s *Store) Brief(ctx context.Context, subject string) (string, error) {
	return briefOf(ctx, s.db, subject)
}

func briefOf(ctx context.Context, q querier, subject string) (string, error) {
	var text string
	err := q.QueryRowContext(ctx, "SELECT text FROM briefs WHERE subject=?", subject).Scan(&text)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return text, busy(err)
}
