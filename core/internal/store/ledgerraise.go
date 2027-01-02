package store

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/inkatze/planwright/core/internal/mask"
)

// The latest work that counts for a request.
const (
	WorkNone      = "none"
	WorkRelayed   = "a relay not read yet"
	WorkRelayRead = "a relay read"
	WorkLaunched  = "a session launched, its first turn not run"
	WorkRunning   = "a session that has run"
	WorkPull      = "a pull request"
)

// idle are the states of work that say nobody has begun.
var idle = []string{WorkNone, WorkRelayed, WorkLaunched}

// ErrWordsLeave is a text that would carry a request's words off the host or
// into a repository.
var ErrWordsLeave = errors.New("store: the text carries the words of a request, which stay in the program home: name its id")

// OpenRequest is an open request with the latest work that counts for it.
type OpenRequest struct {
	Row
	Work string
	Wait time.Duration
	// PastTurn says the turn that received it has ended.
	PastTurn bool
}

// OpenRequests are a program's open requests, oldest first.
func (s *Store) OpenRequests(ctx context.Context, program string) ([]OpenRequest, error) {
	rs, err := requests(ctx, s.db, "state='open' AND trial=0 AND program=?", program)
	if err != nil {
		return nil, err
	}
	out := make([]OpenRequest, len(rs))
	for i, r := range rs {
		work, err := workOn(ctx, s.db, r)
		if err != nil {
			return nil, err
		}
		turn, err := turnOf(ctx, s.db, r.Session)
		if err != nil {
			return nil, busy(err)
		}
		out[i] = OpenRequest{Row: r, Work: work, Wait: s.clock.Now().Sub(r.since), PastTurn: r.Turn < turn}
	}
	return out, nil
}

// workOn is the latest work that counts for a request: what names it or the
// first message of its thread, and, of the rest of the thread, only a live
// session that has run a turn.
func workOn(ctx context.Context, q querier, r Row) (string, error) {
	var work string
	err := q.QueryRowContext(ctx, `WITH on_it AS (SELECT s.created, s.updated, s.pr, EXISTS (SELECT 1 FROM turns t WHERE t.session=s.id) AS ran
			FROM sessions s WHERE s.serves IN ('request:'||?1,'request:'||?2)
			OR (s.state='live' AND s.serves IN (SELECT 'request:'||id FROM requests WHERE thread=?2) AND EXISTS (SELECT 1 FROM turns t WHERE t.session=s.id)))
		SELECT work FROM (
		SELECT i.at AS at, 1 AS rank, CASE WHEN i.state IN ('read','answered') THEN ?3 ELSE ?4 END AS work
			FROM request_relays l JOIN inbox_items i ON i.id=l.item WHERE l.request IN (?1,?2)
		UNION ALL SELECT created, 2, CASE WHEN ran THEN ?5 ELSE ?6 END FROM on_it
		UNION ALL SELECT updated, 3, ?7 FROM on_it WHERE coalesce(pr,'')<>'')
		ORDER BY at DESC, rank DESC LIMIT 1`, r.ID, cmp.Or(r.Thread, r.ID), WorkRelayRead, WorkRelayed, WorkRunning, WorkLaunched, WorkPull).Scan(&work)
	if errors.Is(err, sql.ErrNoRows) {
		return WorkNone, nil
	}
	return work, busy(err)
}

// RaiseRequests raises what is due now: a request nobody has begun on, one
// open past the window whatever its work, and one whose date has passed.
func (s *Store) RaiseRequests(ctx context.Context, rt Routing, l Ledger) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		if err := settleHolders(ctx, tx, rt); err != nil {
			return err
		}
		open, err := requests(ctx, tx, "state='open' AND trial=0")
		if err != nil {
			return err
		}
		now := s.clock.Now()
		for _, r := range open {
			if wait := now.Sub(r.since); wait >= rt.Timer {
				work, err := workOn(ctx, tx, r)
				if err != nil {
					return err
				}
				if slices.Contains(idle, work) || wait >= l.Overdue {
					if err := s.raiseRequest(ctx, tx, r, "request:"+r.ID, fmt.Sprintf("The request %s is open; work on it: %s.", r.ID, work)); err != nil {
						return err
					}
				}
				if wait >= l.Overdue {
					if err := s.pushOverdue(ctx, tx, r); err != nil {
						return err
					}
				}
			}
			if err := s.missDates(ctx, tx, r); err != nil {
				return err
			}
		}
		return s.repeatOverdue(ctx, tx, l)
	})
}

// raiseRequest queues an item about an open request for its owner, once.
func (s *Store) raiseRequest(ctx context.Context, tx *sql.Tx, r Row, id, body string) error {
	if it, err := itemOf(ctx, tx, id); err != nil || it != nil {
		return err
	}
	return s.insertItem(ctx, tx, Item{ID: id, Kind: KindRequest, Program: r.Program, Source: r.Session, Owner: r.Owner, Body: body,
		At: s.clock.Now().UTC(), Refers: r.ID})
}

// pushOverdue owes the operator the one push of a request gone overdue.
func (s *Store) pushOverdue(ctx context.Context, tx *sql.Tx, r Row) error {
	now := s.clock.Now().Unix()
	res, err := tx.ExecContext(ctx, "UPDATE requests SET overdue=? WHERE id=? AND overdue IS NULL", now, r.ID)
	if err != nil {
		return err
	}
	if n, err := res.RowsAffected(); err != nil || n == 0 {
		return err
	}
	return s.pushItem(ctx, tx, Item{ID: fmt.Sprintf("overdue:%s:%d", r.ID, r.since.Unix()), Program: r.Program, Refers: r.ID,
		Body: fmt.Sprintf("request %s in %s is still open after %s", r.ID, r.Program, s.clock.Now().Sub(r.since).Round(time.Minute))})
}

// pushItem is an item of the ledger the operator is owed a push for now.
func (s *Store) pushItem(ctx context.Context, tx *sql.Tx, it Item) error {
	it.Kind, it.Source, it.Owner, it.At = KindRequest, "core", Operator, s.clock.Now().UTC()
	if err := s.insertItem(ctx, tx, it); err != nil {
		return err
	}
	_, err := tx.ExecContext(ctx, "UPDATE inbox_items SET pushed=? WHERE id=?", it.At.Unix(), it.ID)
	return err
}

// repeatOverdue owes one push for each program that still has an overdue
// request, each time a further window has passed.
func (s *Store) repeatOverdue(ctx context.Context, tx *sql.Tx, l Ledger) error {
	now := s.clock.Now()
	over, err := requests(ctx, tx, "state='open' AND trial=0 AND overdue IS NOT NULL")
	if err != nil {
		return err
	}
	by := map[string][]Row{}
	for _, r := range over {
		by[r.Program] = append(by[r.Program], r)
	}
	known, err := texts(ctx, tx, "SELECT program FROM ledger_overdue ORDER BY program")
	if err != nil {
		return err
	}
	for _, program := range known {
		if len(by[program]) > 0 {
			continue
		}
		if _, err := tx.ExecContext(ctx, "DELETE FROM ledger_overdue WHERE program=?", program); err != nil {
			return err
		}
		if err := s.endReminder(ctx, tx, program); err != nil {
			return err
		}
	}
	for program, rs := range by {
		if !slices.Contains(known, program) {
			if _, err := tx.ExecContext(ctx, "INSERT INTO ledger_overdue (program,next) VALUES (?,?)", program, now.Add(l.Overdue).Unix()); err != nil {
				return err
			}
			continue
		}
		var at int64
		if err := tx.QueryRowContext(ctx, "SELECT next FROM ledger_overdue WHERE program=?", program).Scan(&at); err != nil {
			return err
		}
		next := time.Unix(at, 0)
		if now.Before(next) {
			continue
		}
		if err := s.endReminder(ctx, tx, program); err != nil {
			return err
		}
		oldest := slices.MinFunc(rs, func(a, b Row) int { return a.since.Compare(b.since) })
		if err := s.pushItem(ctx, tx, Item{ID: fmt.Sprintf("overdue-all:%s:%d", program, at), Program: program,
			Body: fmt.Sprintf("%d requests in %s are open past their time, the oldest %s after %s", len(rs), program, oldest.ID,
				now.Sub(oldest.since).Round(time.Minute))}); err != nil {
			return err
		}
		for !now.Before(next) {
			next = next.Add(l.Overdue)
		}
		if _, err := tx.ExecContext(ctx, "UPDATE ledger_overdue SET next=? WHERE program=?", next.Unix(), program); err != nil {
			return err
		}
	}
	return nil
}

// endReminder ends the last push about all the overdue requests of a program.
func (s *Store) endReminder(ctx context.Context, tx *sql.Tx, program string) error {
	_, err := tx.ExecContext(ctx, "UPDATE inbox_items SET state='read', done=? WHERE id LIKE 'overdue-all:%' AND program=? AND state IN ('queued','delivered')",
		s.clock.Now().Unix(), program)
	return err
}

// Commitment is something promised to the operator. One with a date names
// the request it serves.
type Commitment struct {
	ID, Program, Request, Text string
	Due                        time.Time
}

// Commit records a commitment.
func (s *Store) Commit(ctx context.Context, c Commitment) error {
	if c.ID == "" || c.Program == "" || strings.TrimSpace(c.Text) == "" {
		return errors.New("store: a commitment needs an id, a program and its text")
	}
	if !c.Due.IsZero() && c.Request == "" {
		return errors.New("store: a commitment with a date names the request it serves")
	}
	if !c.Due.IsZero() && !c.Due.After(s.clock.Now()) {
		return errors.New("store: a commitment's date is one to come")
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		if c.Request != "" {
			r, err := requestOf(ctx, tx, c.Request)
			if err != nil {
				return err
			}
			if r.State != "open" || r.Program != c.Program {
				return fmt.Errorf("store: %s is no open request of %s", c.Request, c.Program)
			}
		}
		_, err := tx.ExecContext(ctx, "INSERT INTO commitments (id,program,request,text,due,at) VALUES (?,?,nullif(?,''),?,?,?)", c.ID, c.Program,
			c.Request, mask.Text(c.Text), sql.NullInt64{Int64: c.Due.Unix(), Valid: !c.Due.IsZero()}, s.clock.Now().Unix())
		return err
	})
}

// missDates raises a request still open at its own date or at one of its
// commitments', and shows the operator that the date was missed.
func (s *Store) missDates(ctx context.Context, tx *sql.Tx, r Row) error {
	now := s.clock.Now().Unix()
	var due sql.NullInt64
	err := tx.QueryRowContext(ctx, `SELECT min(due) FROM (SELECT due FROM requests WHERE id=? AND missed IS NULL AND due<=?
		UNION ALL SELECT due FROM commitments WHERE request=? AND state='open' AND missed IS NULL AND due<=?)`, r.ID, now, r.ID, now).Scan(&due)
	if err != nil || !due.Valid {
		return err
	}
	for _, q := range []string{"UPDATE requests SET missed=?2 WHERE id=?1 AND missed IS NULL AND due<=?2",
		"UPDATE commitments SET missed=?2 WHERE request=?1 AND state='open' AND missed IS NULL AND due<=?2"} {
		if _, err := tx.ExecContext(ctx, q, r.ID, now); err != nil {
			return err
		}
	}
	day := time.Unix(due.Int64, 0).UTC().Format("2006-01-02 15:04 UTC")
	text := fmt.Sprintf("The date of request %s was missed: it is still open and was due %s.", r.ID, day)
	if err := s.raiseRequest(ctx, tx, r, fmt.Sprintf("missed:%s:%d", r.ID, due.Int64), text); err != nil {
		return err
	}
	return s.putOutcome(ctx, tx, r, fmt.Sprintf("date-missed:%s:%d", r.ID, due.Int64), text, r.ID)
}

// SetDue records the date a request is due. After a missed one it is shown
// to the operator, and ends what raised the miss.
func (s *Store) SetDue(ctx context.Context, rt Routing, id, by string, due time.Time) error {
	if !due.After(s.clock.Now()) {
		return errors.New("store: a request's date is one to come")
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		r, err := heldBy(ctx, tx, rt, id, by)
		if err != nil {
			return err
		}
		var missed bool
		if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM requests WHERE id=? AND missed IS NOT NULL)
			OR EXISTS (SELECT 1 FROM commitments WHERE request=? AND state='open' AND missed IS NOT NULL)`, id, id).Scan(&missed); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "UPDATE requests SET due=?, missed=NULL WHERE id=?", due.Unix(), id); err != nil || !missed {
			return err
		}
		if _, err := tx.ExecContext(ctx, "UPDATE commitments SET due=?, missed=NULL WHERE request=? AND state='open' AND missed IS NOT NULL", due.Unix(), id); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "UPDATE inbox_items SET state='read', done=? WHERE kind='request' AND refers=? AND id LIKE 'missed:%' AND state IN ('queued','delivered')",
			s.clock.Now().Unix(), id); err != nil {
			return err
		}
		return s.putOutcome(ctx, tx, r, fmt.Sprintf("date-new:%s:%d:%d", id, due.Unix(), s.clock.Now().Unix()),
			fmt.Sprintf("Request %s has a new date: %s.", id, due.UTC().Format("2006-01-02 15:04 UTC")), id)
	})
}

// Reopen opens a closed request again, on what was found wrong or withdrawn
// of what the operator was shown, and shows them that. It closes again only
// as any request does.
func (s *Store) Reopen(ctx context.Context, rt Routing, id, by, changed string) error {
	if strings.TrimSpace(changed) == "" {
		return errors.New("store: a request reopens on what changed")
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		r, err := s.reopen(ctx, tx, id, changed)
		if err != nil {
			return err
		}
		_, err = heldBy(ctx, tx, rt, r.ID, by)
		return err
	})
}

func (s *Store) reopen(ctx context.Context, tx *sql.Tx, id, changed string) (Row, error) {
	r, err := requestOf(ctx, tx, id)
	if err != nil {
		return r, err
	}
	if r.State != "closed" {
		return r, fmt.Errorf("store: the request %s is open", id)
	}
	now := s.clock.Now().Unix()
	for _, q := range []string{
		`UPDATE requests SET state='open', nature=NULL, reason=NULL, answered=NULL, replied=0, closed=NULL, overdue=NULL, missed=NULL, due=NULL,
			since=?2, held=(SELECT max(seq) FROM requests) WHERE id=?1`,
		"UPDATE evidence SET withdrawn=?2 WHERE withdrawn IS NULL AND ask IN (SELECT id FROM request_asks WHERE request=?1)",
	} {
		if _, err := tx.ExecContext(ctx, q, id, now); err != nil {
			return r, err
		}
	}
	if _, err := tx.ExecContext(ctx, "UPDATE request_asks SET state='open', problem=0, fix=NULL WHERE request=?", id); err != nil {
		return r, err
	}
	// The raise of its earlier opening is over, its escalation with it; one
	// more is due only after the timer runs again.
	if _, err := tx.ExecContext(ctx, "DELETE FROM inbox_items WHERE id IN ('request:'||?1, 'escalation:request:'||?1)", id); err != nil {
		return r, err
	}
	var n int
	// The highest still there, not how many: retention may have taken one.
	if err := tx.QueryRowContext(ctx, `SELECT coalesce(max(CAST(substr(id, length('reopened:'||?1||':')+1) AS INTEGER)),0)
		FROM inbox_items WHERE id LIKE 'reopened:'||?1||':%'`, id).Scan(&n); err != nil {
		return r, err
	}
	return r, s.putOutcome(ctx, tx, r, fmt.Sprintf("reopened:%s:%d", id, n+1), fmt.Sprintf("Request %s is open again: %s", id, mask.Text(changed)), id)
}

// WithdrawAsk takes back a question put to the operator. One they were
// already shown reopens the request it settled or was asked under, and an
// approval it gave, if not yet used, no longer answers for its act.
func (s *Store) WithdrawAsk(ctx context.Context, id, by string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		var session, state string
		var serves sql.NullString
		var shown bool
		err := tx.QueryRowContext(ctx, `SELECT session, state, serves, EXISTS (SELECT 1 FROM asks_shown WHERE ask=asks.id) FROM asks WHERE id=?`, id).
			Scan(&session, &state, &serves, &shown)
		if errors.Is(err, sql.ErrNoRows) || err == nil && (session != by || state == "withdrawn") {
			return fmt.Errorf("store: %q is no question of the session's to withdraw", id)
		}
		if err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "UPDATE asks SET state='withdrawn' WHERE id=?", id); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "UPDATE approvals SET used=? WHERE ask=? AND used IS NULL", s.clock.Now().Unix(), id); err != nil || !shown {
			return err
		}
		reopen, err := texts(ctx, tx, "SELECT id FROM requests WHERE state='closed' AND (answer=? OR id=?) ORDER BY seq", "answer:"+id, serves.String)
		if err != nil {
			return err
		}
		for _, r := range reopen {
			if _, err := s.reopen(ctx, tx, r, "a question you were shown was withdrawn."); err != nil {
				return err
			}
		}
		return nil
	})
}

// CloseAnswered closes a message another session sent, on the message that
// answered it.
func (s *Store) CloseAnswered(ctx context.Context, rt Routing, id, by, message string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		r, err := heldBy(ctx, tx, rt, id, by)
		if err != nil {
			return err
		}
		if r.Kind != FromSession {
			return fmt.Errorf("store: %s is the operator's and does not close on a message", id)
		}
		it, err := itemOf(ctx, tx, message)
		if err != nil {
			return err
		}
		to := ""
		if it != nil {
			if to, err = holder(ctx, tx, it.Owner); err != nil {
				return err
			}
		}
		if it == nil || it.Kind != KindMessage || it.Source != by || it.Owner != SessionOwner(r.Sender) && to != r.Sender && it.DeliveredTo != r.Sender || it.At.Before(r.At) {
			return fmt.Errorf("store: %q is no answer to %s sent after it to %s", message, id, r.Sender)
		}
		return s.closeRequest(ctx, tx, id, "answered", message)
	})
}

// Relay sends a session's message as Send does, with the stored words of
// every request it names set in, and records that it names them.
func (s *Store) Relay(ctx context.Context, id, from, to, body string) (Item, error) {
	m, err := memberOf(ctx, s.db, from)
	if err != nil {
		return Item{}, err
	}
	if m == nil {
		return Item{}, fmt.Errorf("store: the sending session %q has no live row", from)
	}
	whole, err := s.SetWords(ctx, m.program, body)
	if err != nil {
		return Item{}, err
	}
	it, err := s.Send(ctx, id, from, to, whole)
	if err != nil {
		return it, err
	}
	return it, s.write(ctx, func(tx *sql.Tx) error {
		for _, r := range named(body) {
			if _, err := tx.ExecContext(ctx, "INSERT OR IGNORE INTO request_relays (request,item) VALUES (?,?)", r, id); err != nil {
				return err
			}
		}
		return nil
	})
}

var requestName = regexp.MustCompile(`\breq-[0-9]+\b`)

// named are the requests a text names, each once, in order.
func named(text string) []string {
	var out []string
	for _, id := range requestName.FindAllString(text, -1) {
		if !slices.Contains(out, id) {
			out = append(out, id)
		}
	}
	return out
}

// SetWords adds to a text, for each request of the program it names, that
// request's stored words and its whole thread, quoted, each thread once. A
// quotation carries no answer and no approval.
func (s *Store) SetWords(ctx context.Context, program, text string) (string, error) {
	words, err := s.words(ctx, program, text, func(id string) error { return fmt.Errorf("store: no request %q in %s", id, program) })
	return text + words, err
}

// NamedWords are the words SetWords would add, a name that is no request of
// the program left as it is.
func (s *Store) NamedWords(ctx context.Context, program, text string) (string, error) {
	return s.words(ctx, program, text, func(string) error { return nil })
}

func (s *Store) words(ctx context.Context, program, text string, stranger func(id string) error) (string, error) {
	var out strings.Builder
	set := map[string]bool{}
	for _, id := range named(text) {
		found, err := requests(ctx, s.db, "id=? AND program=?", id, program)
		if err != nil {
			return "", err
		}
		if len(found) == 0 {
			if err := stranger(id); err != nil {
				return "", err
			}
			continue
		}
		root := cmp.Or(found[0].Thread, id)
		if set[root] {
			continue
		}
		set[root] = true
		thread, err := requests(ctx, s.db, "id=? OR thread=?", root, root)
		if err != nil {
			return "", err
		}
		for _, m := range thread {
			out.WriteString("\n\n" + quoted(m))
		}
	}
	return out.String(), nil
}

// leastWords is the shortest message looked for in a text that leaves. A
// shorter one is words anybody writes.
const leastWords = 20

// Leaves refuses a text bound for another host or for a file in a repository
// that carries a request's words. A request's id alone may leave.
func (s *Store) Leaves(ctx context.Context, text string) error {
	plain := func(t string) string { return strings.ToLower(strings.Join(strings.Fields(t), " ")) }
	rs, err := requests(ctx, s.db, "length(words)>=?", leastWords)
	if err != nil {
		return err
	}
	text = plain(text)
	for _, r := range rs {
		if w := plain(r.Words); utf8.RuneCountInString(w) >= leastWords && strings.Contains(text, w) {
			return fmt.Errorf("%w %s", ErrWordsLeave, r.ID)
		}
	}
	return nil
}

// leaveRequests gives the owner of a session that is no mission control one
// item for each request open there, with its words.
func (s *Store) leaveRequests(ctx context.Context, tx *sql.Tx, id string) error {
	m, err := memberOf(ctx, tx, id)
	if err != nil || m == nil || m.holds != "" || m.typ == "mission-control" {
		return err
	}
	rs, err := requests(ctx, tx, "session=? AND state='open' AND trial=0", id)
	if err != nil || len(rs) == 0 {
		return err
	}
	owner, err := ownerFor(ctx, tx, Routing{}, m)
	if err != nil {
		return err
	}
	for _, r := range rs {
		r.Owner = owner
		if err := s.raiseRequest(ctx, tx, r, "left:"+r.ID, quoted(r)); err != nil {
			return err
		}
	}
	return nil
}

// unreadThere refuses the retire of a session whose open requests its owner
// has not read, or that has not read a message of its own request's thread.
func unreadThere(ctx context.Context, tx *sql.Tx, id string) error {
	left, err := texts(ctx, tx, `SELECT refers FROM inbox_items WHERE state IN ('queued','delivered') AND
		((kind='request' AND source=? AND id='left:'||refers) OR (kind='thread' AND owner=?)) ORDER BY at, id`, id, SessionOwner(id))
	if err == nil && len(left) > 0 {
		err = fmt.Errorf("%w: requests of %s: %s", ErrUnreadItem, id, strings.Join(left, ", "))
	}
	return err
}

// handLedger gives the successor of a session what it held.
func (s *Store) handLedger(ctx context.Context, tx *sql.Tx, from *member, to, holds string) error {
	if err := s.leaveAnswers(ctx, tx, from); err != nil {
		return err
	}
	owner := SessionOwner(to)
	if holds != "" {
		owner = RoleOwner(holds)
	}
	for _, o := range []string{SessionOwner(from.id), RoleOwner(from.holds)} {
		if err := passOn(ctx, tx, o, owner); err != nil {
			return err
		}
	}
	return nil
}

// leaveAnswers keeps the questions of a session that ends ones that can
// close: an answer the operator has not been seen to have is shown again
// wherever its request goes, and one still being given is the next holder's.
func (s *Store) leaveAnswers(ctx context.Context, tx *sql.Tx, from *member) error {
	had, err := requests(ctx, tx, "state='open' AND nature='question' AND replied=1 AND session=?", from.id)
	if err != nil {
		return err
	}
	for _, r := range had {
		if err := s.putOutcome(ctx, tx, r, answerItem(r, from.id), answerBody(r, r.reply, handedChars), r.ID); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "UPDATE requests SET replied=2 WHERE id=?", r.ID); err != nil {
			return err
		}
	}
	_, err = tx.ExecContext(ctx, "UPDATE requests SET nature=NULL, answered=NULL WHERE state='open' AND nature='question' AND replied=0 AND owner IN (?,?)",
		SessionOwner(from.id), RoleOwner(from.holds))
	return err
}

// handedChars bounds an answer shown again after its session ended.
const handedChars = 600
