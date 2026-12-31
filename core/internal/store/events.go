package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/redact"
)

// RoutineEvent is the one event class that waits for its session's window;
// every other class wakes it at once.
const RoutineEvent = "routine"

// KindEventGate is the event the gate raises about itself. It passes no gate.
const KindEventGate = "event-gate"

// Event is one event offered to the gate at its source.
type Event struct {
	// Session is the session the event would wake.
	Session string
	Kind    string
	// Subject is what the event is about, as <subject kind>:<name>, and
	// Version the subject's state when it happened (a head, a prompt id, a
	// worker's generation). Seq counts the subject's events up.
	Subject string
	Version string
	Seq     int64
	Class   string
	Body    string
	// Requests are the ids of the requests the event carries.
	Requests []string
}

// EventPrior is what the store holds of an event's subject before it.
type EventPrior struct {
	// Known says an event of this kind was applied for the subject, Version
	// and Seq are the last one's, and Since is how long ago it was.
	Known   bool
	Version string
	Seq     int64
	Since   time.Duration
	// Delivered says this very key and version was delivered before.
	Delivered bool
	// OpenRequests are the event's requests the request ledger does not show
	// closed.
	OpenRequests []string
}

// Verdict is the gate's answer: the reason to drop the event, "" to deliver.
type Verdict struct {
	Drop string
}

// DropCount is how many events of a class were dropped for one reason about
// one kind of subject.
type DropCount struct {
	Reason, SubjectKind, Class string
	Count                      int64
}

// WaitingEvent is an event a wake carries.
type WaitingEvent struct {
	Kind, Subject, Version, Class, Body string
}

// Wake is one wake of a session: every event waiting for it, and every
// request they carry.
type Wake struct {
	Events   []WaitingEvent
	Requests []string
	// Coalesced counts the events past the first that share the wake.
	Coalesced int
}

func (ev Event) check() error {
	kind, name, ok := strings.Cut(ev.Subject, ":")
	if ev.Kind == "" || ev.Class == "" || !ok || kind == "" || name == "" {
		return errors.New("store: an event needs a kind, a class and a subject as <kind>:<name>")
	}
	return nil
}

// GateEvent judges one event against what the store holds of its subject and
// stores it, or counts it as dropped, in one transaction.
func (s *Store) GateEvent(ctx context.Context, ev Event, judge func(EventPrior) Verdict) (Verdict, error) {
	if judge == nil {
		return Verdict{}, errors.New("store: an event passes the gate before it is stored")
	}
	if err := ev.check(); err != nil {
		return Verdict{}, err
	}
	var v Verdict
	err := s.write(ctx, func(tx *sql.Tx) error {
		now := s.clock.Now()
		prior, err := priorOf(ctx, tx, ev, now)
		if err != nil {
			return err
		}
		if v = judge(prior); v.Drop != "" {
			_, err := tx.ExecContext(ctx, `INSERT INTO event_drops (reason,class,kind,subject,version,seq,at) VALUES (?,?,?,?,?,?,?)`,
				v.Drop, ev.Class, ev.Kind, ev.Subject, ev.Version, ev.Seq, now.Unix())
			return err
		}
		return deliverEvent(ctx, tx, ev, now)
	})
	return v, err
}

func priorOf(ctx context.Context, tx *sql.Tx, ev Event, now time.Time) (EventPrior, error) {
	var p EventPrior
	var at int64
	err := tx.QueryRowContext(ctx, "SELECT version, seq, at FROM event_subjects WHERE kind=? AND subject=?", ev.Kind, ev.Subject).
		Scan(&p.Version, &p.Seq, &at)
	switch {
	case err == nil:
		p.Known, p.Since = true, now.Sub(time.Unix(at, 0))
	case !errors.Is(err, sql.ErrNoRows):
		return p, err
	}
	if err := tx.QueryRowContext(ctx, "SELECT EXISTS (SELECT 1 FROM events WHERE kind=? AND subject=? AND version=?)",
		ev.Kind, ev.Subject, ev.Version).Scan(&p.Delivered); err != nil {
		return p, err
	}
	for _, r := range ev.Requests {
		var closed bool
		if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM requests WHERE id=?1 AND state='closed')
			OR EXISTS (SELECT 1 FROM work_products WHERE kind='request' AND id=?1 AND state='closed')`, r).
			Scan(&closed); err != nil {
			return p, err
		}
		if !closed {
			p.OpenRequests = append(p.OpenRequests, r)
		}
	}
	return p, nil
}

func deliverEvent(ctx context.Context, tx *sql.Tx, ev Event, now time.Time) error {
	r, err := tx.ExecContext(ctx, "INSERT INTO events (session,kind,subject,version,seq,class,body,at) VALUES (?,?,?,?,?,?,?,?)",
		ev.Session, ev.Kind, ev.Subject, ev.Version, ev.Seq, ev.Class, redact.Text(ev.Body), now.Unix())
	if err != nil {
		return err
	}
	id, err := r.LastInsertId()
	if err != nil {
		return err
	}
	for _, req := range ev.Requests {
		if _, err := tx.ExecContext(ctx, "INSERT OR IGNORE INTO event_requests (event, request) VALUES (?,?)", id, req); err != nil {
			return err
		}
	}
	// An event delivered out of its order leaves the subject where a later
	// one put it.
	_, err = tx.ExecContext(ctx, `INSERT INTO event_subjects (kind,subject,version,seq,at) VALUES (?,?,?,?,?)
		ON CONFLICT (kind,subject) DO UPDATE SET version=excluded.version, seq=excluded.seq, at=excluded.at WHERE excluded.seq >= seq`,
		ev.Kind, ev.Subject, ev.Version, ev.Seq, now.Unix())
	return err
}

// Drops counts the events dropped since a time.
func (s *Store) Drops(ctx context.Context, since time.Time) ([]DropCount, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT reason, substr(subject,1,instr(subject,':')-1) AS kind, class, count(*) FROM event_drops
		WHERE at >= ? GROUP BY 1, 2, 3 ORDER BY 1, 2, 3`, since.Unix())
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []DropCount
	for rows.Next() {
		var d DropCount
		if err := rows.Scan(&d.Reason, &d.SubjectKind, &d.Class, &d.Count); err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

// ReportOverKeen stores the gate's own event once more than share percent of
// a class's events since a time were dropped, of at least most of them, and
// says whether it did. One such event stands for the whole span.
func (s *Store) ReportOverKeen(ctx context.Context, session, class string, since time.Time, share, least int) (bool, error) {
	raised := false
	err := s.write(ctx, func(tx *sql.Tx) error {
		raised = false
		var dropped, passed, told int
		if err := tx.QueryRowContext(ctx, `SELECT (SELECT count(*) FROM event_drops WHERE class=?1 AND at>=?2),
			(SELECT count(*) FROM events WHERE class=?1 AND subject IS NOT NULL AND at>=?2),
			(SELECT count(*) FROM events WHERE kind=?3 AND subject='class:'||?1 AND at>=?2)`, class, since.Unix(), KindEventGate).
			Scan(&dropped, &passed, &told); err != nil {
			return err
		}
		all := dropped + passed
		if told > 0 || all < least || dropped*100 <= share*all {
			return nil
		}
		raised = true
		_, err := tx.ExecContext(ctx, "INSERT INTO events (session,kind,subject,class,body,at) VALUES (?,?,?,'failure',?,?)",
			session, KindEventGate, "class:"+class, fmt.Sprintf("the event gate dropped %d of %d %s events, more than its share of %d%%", dropped, all, class, share),
			s.clock.Now().Unix())
		return err
	})
	return raised, err
}

// waitingEvents picks a session's events no wake has carried yet.
const waitingEvents = "session=? AND subject IS NOT NULL AND woke IS NULL"

// Wake gives a session its waiting events and marks them given, or nil when
// it is not to be woken: nothing waits, or only routine events do and the
// session was woken less than window ago.
func (s *Store) Wake(ctx context.Context, session string, window time.Duration) (*Wake, error) {
	// Most calls find nothing waiting, and take no write lock.
	var waiting bool
	if err := s.db.QueryRowContext(ctx, "SELECT EXISTS (SELECT 1 FROM events WHERE "+waitingEvents+")", session).Scan(&waiting); err != nil || !waiting {
		return nil, busy(err)
	}
	var out *Wake
	err := s.write(ctx, func(tx *sql.Tx) error {
		out = nil
		w, urgent, err := waitingFor(ctx, tx, session)
		if err != nil || len(w.Events) == 0 {
			return err
		}
		now := s.clock.Now()
		var last sql.NullInt64
		if err := tx.QueryRowContext(ctx, "SELECT max(at) FROM event_wakes WHERE session=?", session).Scan(&last); err != nil {
			return err
		}
		// A clock that stepped back says nothing about how long ago it was.
		if since := now.Sub(time.Unix(last.Int64, 0)); !urgent && last.Valid && since >= 0 && since < window {
			return nil
		}
		if _, err := tx.ExecContext(ctx, "UPDATE events SET woke=? WHERE "+waitingEvents, now.Unix(), session); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "INSERT INTO event_wakes (session,at) VALUES (?,?) ON CONFLICT (session) DO UPDATE SET at=excluded.at",
			session, now.Unix()); err != nil {
			return err
		}
		out = w
		return nil
	})
	return out, err
}

func waitingFor(ctx context.Context, tx *sql.Tx, session string) (w *Wake, urgent bool, err error) {
	w = &Wake{}
	rows, err := tx.QueryContext(ctx, "SELECT kind,subject,coalesce(version,''),coalesce(class,''),body FROM events WHERE "+waitingEvents+" ORDER BY id", session)
	if err != nil {
		return nil, false, err
	}
	defer rows.Close()
	for rows.Next() {
		var e WaitingEvent
		if err := rows.Scan(&e.Kind, &e.Subject, &e.Version, &e.Class, &e.Body); err != nil {
			return nil, false, err
		}
		urgent = urgent || e.Class != RoutineEvent
		w.Events = append(w.Events, e)
	}
	if err := rows.Err(); err != nil {
		return nil, false, err
	}
	w.Coalesced = max(0, len(w.Events)-1)
	w.Requests, err = texts(ctx, tx, "SELECT DISTINCT request FROM event_requests WHERE event IN (SELECT id FROM events WHERE "+waitingEvents+") ORDER BY request", session)
	return w, urgent, err
}

// texts reads one text column whole.
func texts(ctx context.Context, q querier, query string, args ...any) ([]string, error) {
	rows, err := q.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var v string
		if err := rows.Scan(&v); err != nil {
			return nil, err
		}
		out = append(out, v)
	}
	return out, rows.Err()
}
