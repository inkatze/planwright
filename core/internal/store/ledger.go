package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/inkatze/planwright/core/internal/mask"
)

// The kinds of inbox item the ledger adds.
const (
	// KindThread is a message attached to a request a session was launched for.
	KindThread Kind = "thread"
	// KindRequest is an open request raised to its owner.
	KindRequest Kind = "request"
	// KindFollowUp is a follow-up that is due.
	KindFollowUp Kind = "follow-up"
	// KindOutcome is what became of an ask, shown to the operator.
	KindOutcome Kind = "outcome"
)

// Where a request came from.
const (
	FromOperator  = "operator"
	FromSelection = "selection"
	FromSession   = "session"
)

// LedgerMode says what the ledger does with an arrival.
type LedgerMode int

// The ledger's modes. In its trial it keeps the arrival and does nothing
// with it: nothing is shown, raised or refused over it.
const (
	LedgerOff LedgerMode = iota
	LedgerTrial
	LedgerLive
)

// Ledger holds the ledger's mode and settings: the longest item it shows, how
// many outcomes between two of the operator's messages, and how long a
// request may stay open before it is overdue.
type Ledger struct {
	Mode       LedgerMode
	MaxChars   int
	PerMessage int
	Overdue    time.Duration
}

// The ledger's refusals.
var (
	// ErrTooLong is an ask or an outcome longer than the item that shows it.
	ErrTooLong = errors.New("store: longer than an outcome item holds")
	// ErrUnsorted is a close over a later message of the operator's not yet
	// attached, closed or marked an ask of its own.
	ErrUnsorted = errors.New("store: a later message of the operator's is not sorted yet")
	// ErrNotHolder is an act on a request by a session that does not hold it.
	ErrNotHolder = errors.New("store: another session holds the request")
	// ErrMayRegister is a message kept aside whose session has no row yet.
	ErrMayRegister = errors.New("store: the receiving session may still register")
	// ErrNoEvidence is a close with no evidence the core read.
	ErrNoEvidence = errors.New("store: an ask closes on evidence the core read")
)

// Arrival is a message as a session's hook received it. ID and At are those
// of one kept aside earlier; a message that arrives now has neither.
type Arrival struct {
	ID      string
	At      time.Time
	Session string
	// Sender is Operator, or the session the message names as its own.
	Sender string
	Kind   string
	Words  string
}

// Row is one request of the ledger.
type Row struct {
	Seq                           int64
	ID, Program, Kind, Sender     string
	Session, Words, Owner, Thread string
	State, Nature, Reason         string
	Own, Trial                    bool
	Turn, replied, held           int64
	At, Due, since                time.Time
	reply                         string
	// answered is the turn of the holder's that answers a question.
	answered int64
}

// Evidence is what the core read of an ask's outcome at its source: Found is
// what it read there, Image the picture of anything that can be seen.
type Evidence struct {
	Kind, Ref, Found, Image string
}

// evidenceKinds are the sources the core can read. What a session or a worker
// says is none.
var evidenceKinds = map[string]bool{"check": true, "pull": true, "artifact": true, "image": true}

// Outcome is a session's call to close one ask: By comes from the harness,
// never from the caller's own words.
type Outcome struct {
	// Ask is a recorded ask's id, or a request's for its one ask.
	Ask, By, Text string
	Evidence      Evidence
	// Visible says the outcome is something that can be seen.
	Visible bool
	// Problem says the ask reports a problem, and Fix then names the record
	// that carries its fix, which the caller has found.
	Problem bool
	Fix     string
}

const requestColumns = `seq,id,program,kind,sender,session,words,owner,coalesce(thread,''),state,coalesce(nature,''),coalesce(reason,''),
	own,trial,replied,turn,held,at,coalesce(due,0),since,coalesce(reply,''),coalesce(answered,0)`

func scanRequest(sc interface{ Scan(...any) error }) (Row, error) {
	var r Row
	var at, due, since int64
	err := sc.Scan(&r.Seq, &r.ID, &r.Program, &r.Kind, &r.Sender, &r.Session, &r.Words, &r.Owner, &r.Thread, &r.State, &r.Nature,
		&r.Reason, &r.Own, &r.Trial, &r.replied, &r.Turn, &r.held, &at, &due, &since, &r.reply, &r.answered)
	r.At, r.since = time.Unix(at, 0).UTC(), time.Unix(since, 0).UTC()
	if due != 0 {
		r.Due = time.Unix(due, 0).UTC()
	}
	return r, err
}

func requests(ctx context.Context, q querier, where string, args ...any) ([]Row, error) {
	rows, err := q.QueryContext(ctx, "SELECT "+requestColumns+" FROM requests WHERE "+where+" ORDER BY seq", args...)
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []Row
	for rows.Next() {
		r, err := scanRequest(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

func requestOf(ctx context.Context, q querier, id string) (Row, error) {
	r, err := scanRequest(q.QueryRowContext(ctx, "SELECT "+requestColumns+" FROM requests WHERE id=?", id))
	if errors.Is(err, sql.ErrNoRows) {
		return r, fmt.Errorf("store: no request %q", id)
	}
	return r, busy(err)
}

// Request reads one row of the ledger.
func (s *Store) Request(ctx context.Context, id string) (Row, error) {
	return requestOf(ctx, s.db, id)
}

// Capture stores a message whole as it arrives, with only the values that may
// not be kept masked. A message of the operator's also marks what was shown
// to them there as seen, and closes what that settles.
func (s *Store) Capture(ctx context.Context, rt Routing, l Ledger, a Arrival) (Row, error) {
	if a.Kind != FromOperator && a.Kind != FromSession {
		return Row{}, fmt.Errorf("store: %q is no kind of message", a.Kind)
	}
	var out Row
	err := s.write(ctx, func(tx *sql.Tx) error {
		out = Row{}
		if a.ID != "" {
			had, err := requests(ctx, tx, "id=?", a.ID)
			if err != nil {
				return err
			}
			if len(had) > 0 {
				out = had[0]
				return nil
			}
		}
		in, err := memberOf(ctx, tx, a.Session)
		if err != nil {
			return err
		}
		// One kept aside was received, whatever became of its session since. A
		// session with no row may still register and sort it, until it is
		// overdue.
		if in == nil && a.ID != "" && s.clock.Now().Sub(a.At) < l.Overdue {
			return fmt.Errorf("%w: %q", ErrMayRegister, a.Session)
		}
		if !in.live() && a.ID == "" {
			return fmt.Errorf("store: the receiving session %q has no live row", a.Session)
		}
		if in == nil {
			in = &member{id: a.Session}
		}
		if err := settleHolders(ctx, tx, rt); err != nil {
			return err
		}
		if a.Kind == FromOperator && l.Mode == LedgerLive {
			at := a.At
			if at.IsZero() {
				at = s.clock.Now()
			}
			if err := s.sawOutcomes(ctx, tx, a.Session, at); err != nil {
				return err
			}
		}
		if out, err = s.arrive(ctx, tx, l, in, Row{ID: a.ID, At: a.At, Kind: a.Kind, Sender: a.Sender, Words: a.Words}); err != nil || in.live() {
			return err
		}
		if err := settleHolders(ctx, tx, rt); err != nil {
			return err
		}
		out, err = requestOf(ctx, tx, out.ID)
		return err
	})
	return out, err
}

// CaptureSelection gives an answer record its row: the question with the
// chosen option's whole text. The record is the arrival, so it has one row
// however often it is given.
func (s *Store) CaptureSelection(ctx context.Context, rt Routing, l Ledger, a AnswerRecord) (Row, error) {
	var out Row
	err := s.write(ctx, func(tx *sql.Tx) error {
		out = Row{}
		had, err := requests(ctx, tx, "answer=?", a.ID)
		if err != nil {
			return err
		}
		if len(had) > 0 {
			out = had[0]
			return nil
		}
		var session, words, body string
		if err := tx.QueryRowContext(ctx, "SELECT n.given_in, n.words, k.body FROM answers n JOIN asks k ON k.id=n.ask WHERE n.id=?", a.ID).
			Scan(&session, &words, &body); err != nil {
			return fmt.Errorf("store: the answer record %q: %w", a.ID, err)
		}
		in, err := memberOf(ctx, tx, session)
		if err != nil {
			return err
		}
		if !in.live() {
			return fmt.Errorf("store: the receiving session %q has no live row", session)
		}
		if err := settleHolders(ctx, tx, rt); err != nil {
			return err
		}
		if l.Mode == LedgerLive {
			if err := s.sawOutcomes(ctx, tx, session, s.clock.Now()); err != nil {
				return err
			}
		}
		if out, err = s.arrive(ctx, tx, l, in, Row{Kind: FromSelection, Sender: Operator, Words: chosen(body, words)}); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, "UPDATE requests SET answer=? WHERE id=?", a.ID, out.ID)
		return err
	})
	return out, err
}

// chosen is a question with the words of its answer, an option's description
// beside its label.
func chosen(question, words string) string {
	var q struct {
		Question string `json:"question"`
		Options  []struct {
			Label       string `json:"label"`
			Description string `json:"description"`
		} `json:"options"`
	}
	if err := json.Unmarshal([]byte(question), &q); err != nil {
		return words
	}
	for _, o := range q.Options {
		if o.Label == words && o.Description != "" {
			words += ": " + o.Description
		}
	}
	return q.Question + "\n" + words
}

// arrive writes the row of one arrival in the session in.
func (s *Store) arrive(ctx context.Context, tx *sql.Tx, l Ledger, in *member, r Row) (Row, error) {
	words := mask.Text(r.Words)
	if mask.Shaped(words) {
		return r, errors.New("store: the message still holds a value that may not be kept")
	}
	if err := tx.QueryRowContext(ctx, "SELECT coalesce(max(seq),0)+1 FROM requests").Scan(&r.Seq); err != nil {
		return r, err
	}
	if r.ID == "" {
		r.ID = fmt.Sprintf("req-%d", r.Seq)
	}
	turn, err := turnOf(ctx, tx, in.id)
	if err != nil {
		return r, err
	}
	r.Program, r.Session, r.Words, r.Turn, r.held = in.program, in.id, words, turn, r.Seq
	r.State, r.Trial = "open", l.Mode != LedgerLive
	if r.At.IsZero() {
		r.At = s.clock.Now()
	}
	r.At = r.At.UTC().Truncate(time.Second)
	r.Owner = SessionOwner(in.id)
	if in.holds != "" {
		r.Owner, r.Program = RoleOwner(in.holds), in.holds
	}
	if r.Kind == FromOperator {
		if r.Thread, err = servedRequest(ctx, tx, in.id); err != nil {
			return r, err
		}
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO requests (seq,id,program,kind,sender,session,words,text_sha,trial,owner,held,thread,turn,at,since)
		VALUES (?,?,?,?,?,?,?,?,?,?,?,nullif(?,''),?,?,?)`, r.Seq, r.ID, r.Program, r.Kind, r.Sender, r.Session, r.Words, textDigest(r.Words),
		r.Trial, r.Owner, r.held, r.Thread, r.Turn, r.At.Unix(), r.At.Unix()); err != nil {
		return r, err
	}
	if _, err := tx.ExecContext(ctx, "INSERT INTO request_asks (id,request,n,span) VALUES (?,?,0,'')", r.ID, r.ID); err != nil {
		return r, err
	}
	if r.Thread != "" && !r.Trial {
		return r, s.deliverThread(ctx, tx, r, in.id)
	}
	return r, nil
}

// servedRequest is the first message of the thread a session was launched for,
// "" for none.
func servedRequest(ctx context.Context, q querier, session string) (string, error) {
	var id string
	err := q.QueryRowContext(ctx, "SELECT coalesce(r.thread, r.id) FROM sessions s JOIN requests r ON s.serves='request:'||r.id WHERE s.id=?", session).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return id, err
}

// deliverThread queues an attached message, its words whole, for every live
// session launched for any message of its thread, but the one that sorts
// it, the one it was typed into and those that have it already.
func (s *Store) deliverThread(ctx context.Context, tx *sql.Tx, r Row, but string) error {
	to, err := texts(ctx, tx, `SELECT id FROM sessions s WHERE state='live' AND id NOT IN (?1,?4) AND serves<>'request:'||?2
		AND serves IN (SELECT 'request:'||id FROM requests WHERE id=?3 OR thread=?3)
		AND NOT EXISTS (SELECT 1 FROM inbox_items WHERE id='thread:'||?2||':'||s.id) ORDER BY id`, but, r.ID, r.Thread, r.Session)
	if err != nil {
		return err
	}
	for _, id := range to {
		it := Item{ID: "thread:" + r.ID + ":" + id, Kind: KindThread, Program: r.Program, Source: r.Session, Owner: SessionOwner(id),
			Body: quoted(r), At: s.clock.Now().UTC(), Refers: r.ID}
		if err := s.insertItem(ctx, tx, it); err != nil {
			return err
		}
	}
	return nil
}

// quoted is a stored message as a quotation, which carries no answer and no
// approval.
func quoted(r Row) string {
	who := "The operator wrote"
	if r.Kind == FromSession {
		who = "Session " + r.Sender + " wrote"
	}
	return fmt.Sprintf("%s (%s, %s):\n> %s", who, r.ID, r.At.Format(time.RFC3339), strings.ReplaceAll(r.Words, "\n", "\n> "))
}

// holder is the live session that holds what owner owns, "" for none.
func holder(ctx context.Context, q querier, owner string) (string, error) {
	if program, ok := strings.CutPrefix(owner, rolePrefix); ok {
		return holderOf(ctx, q, program)
	}
	id, ok := strings.CutPrefix(owner, sessionPrefix)
	if !ok {
		return "", nil
	}
	m, err := memberOf(ctx, q, id)
	if err != nil || !m.live() {
		return "", err
	}
	return id, nil
}

// settleHolders passes the open requests of a session that has ended, or that
// no session holds yet, to the next of the owner order. A mission control's go
// to the name of each one's own program, held or not, where it has one. The new
// holder sorts only what arrives there from now on.
func settleHolders(ctx context.Context, tx *sql.Tx, rt Routing) error {
	owners, err := texts(ctx, tx, "SELECT DISTINCT owner FROM requests WHERE state='open' AND owner NOT LIKE 'role:%'")
	if err != nil {
		return err
	}
	for _, o := range owners {
		m, err := memberOf(ctx, tx, strings.TrimPrefix(o, sessionPrefix))
		if err != nil {
			return err
		}
		if m.live() {
			continue
		}
		if m == nil {
			if err := toPrograms(ctx, tx, rt, o); err != nil {
				return err
			}
			continue
		}
		if m.typ == missionControl {
			if err := toNames(ctx, tx, o); err != nil {
				return err
			}
		}
		next, err := ownerFor(ctx, tx, rt, m)
		if err != nil {
			return err
		}
		if err := passOn(ctx, tx, o, next); err != nil {
			return err
		}
	}
	return nil
}

// toNames gives each request of an owner to the name of the request's own
// program, where it waits for whoever takes that name while nobody holds it,
// and the unread items that raised it with it, whoever they were raised to.
// That it is overdue stays the operator's to read.
func toNames(ctx context.Context, tx *sql.Tx, owner string) error {
	if _, err := tx.ExecContext(ctx, `UPDATE inbox_items SET owner=?||(SELECT r.program FROM requests r WHERE r.id=inbox_items.refers)
		WHERE kind='request' AND id NOT LIKE 'overdue:%' AND state IN ('queued','delivered')
		AND refers IN (SELECT id FROM requests WHERE state='open' AND owner=? AND program<>'')`, rolePrefix, owner); err != nil {
		return err
	}
	_, err := tx.ExecContext(ctx, `UPDATE requests SET owner=?||program, held=(SELECT max(seq) FROM requests)
		WHERE state='open' AND owner=? AND program<>''`, rolePrefix, owner)
	return err
}

// toPrograms gives the requests of an owner that is no session the store knows,
// the operator among them, to the one the owner order names by now for each
// one's own program.
func toPrograms(ctx context.Context, tx *sql.Tx, rt Routing, owner string) error {
	programs, err := texts(ctx, tx, "SELECT DISTINCT program FROM requests WHERE state='open' AND owner=?", owner)
	if err != nil {
		return err
	}
	for _, p := range programs {
		next, err := fallback(ctx, tx, rt, p, "")
		if err != nil {
			return err
		}
		if next == owner {
			continue
		}
		if _, err := tx.ExecContext(ctx, `UPDATE requests SET owner=?, held=(SELECT max(seq) FROM requests)
			WHERE state='open' AND owner=? AND program=?`, next, owner, p); err != nil {
			return err
		}
	}
	return nil
}

func passOn(ctx context.Context, tx *sql.Tx, from, to string) error {
	_, err := tx.ExecContext(ctx, "UPDATE requests SET owner=?, held=(SELECT coalesce(max(seq),0) FROM requests) WHERE state='open' AND owner=?", to, from)
	return err
}

// heldBy reads an open request and refuses a caller that does not hold it.
func heldBy(ctx context.Context, tx *sql.Tx, rt Routing, id, by string) (Row, error) {
	if err := settleHolders(ctx, tx, rt); err != nil {
		return Row{}, err
	}
	r, err := requestOf(ctx, tx, id)
	if err != nil {
		return r, err
	}
	if r.State != "open" {
		return r, fmt.Errorf("store: the request %s is closed", id)
	}
	h, err := holder(ctx, tx, r.Owner)
	if err != nil {
		return r, err
	}
	if by == "" || h != by {
		return r, fmt.Errorf("%w: %s", ErrNotHolder, id)
	}
	return r, nil
}

// unsorted are the operator's messages in a session, after the one numbered
// after, that are open and neither attached nor marked an ask of their own.
func unsorted(ctx context.Context, q querier, session string, after int64) ([]string, error) {
	return texts(ctx, q, `SELECT id FROM requests WHERE session=? AND kind='operator' AND seq>? AND state='open' AND thread IS NULL
		AND own=0 AND trial=0 ORDER BY seq`, session, after)
}

// Unsorted names the messages a session has yet to sort.
func (s *Store) Unsorted(ctx context.Context, session string) ([]string, error) {
	return unsorted(ctx, s.db, session, 0)
}

// Attach makes a message part of an earlier request's thread. It stays a row
// of its own, brings with it what was attached to it before, and reaches every
// live session launched for that thread.
func (s *Store) Attach(ctx context.Context, rt Routing, id, to, by string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		r, err := heldBy(ctx, tx, rt, id, by)
		if err != nil {
			return err
		}
		root, err := requestOf(ctx, tx, to)
		if err != nil {
			return err
		}
		if root.Thread != "" {
			if root, err = requestOf(ctx, tx, root.Thread); err != nil {
				return err
			}
		}
		if r.Thread != "" || root.Seq >= r.Seq || root.Program != r.Program {
			return fmt.Errorf("store: %s is not a later message of %s's program with no thread yet", id, to)
		}
		moved, err := requests(ctx, tx, "id=?1 OR thread=?1", id)
		if err != nil {
			return err
		}
		// Given while the threads are still two: those on the one that moves
		// have its messages already.
		for _, m := range moved {
			if m.Thread = root.ID; m.Trial {
				continue
			}
			if err := s.deliverThread(ctx, tx, m, by); err != nil {
				return err
			}
		}
		_, err = tx.ExecContext(ctx, "UPDATE requests SET thread=?1 WHERE id=?2 OR thread=?2", root.ID, id)
		return err
	})
}

// MarkOwn sorts a message as an ask of its own.
func (s *Store) MarkOwn(ctx context.Context, rt Routing, id, by string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		if _, err := heldBy(ctx, tx, rt, id, by); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, "UPDATE requests SET own=1 WHERE id=?", id)
		return err
	})
}

// RecordAsks records the asks a message holds, each a span of its words, and
// gives their ids. Each then has its own outcome and its own close.
func (s *Store) RecordAsks(ctx context.Context, rt Routing, id, by string, spans []string) ([]string, error) {
	var out []string
	err := s.write(ctx, func(tx *sql.Tx) error {
		out = nil
		r, err := heldBy(ctx, tx, rt, id, by)
		if err != nil {
			return err
		}
		var begun bool
		if err := tx.QueryRowContext(ctx, "SELECT EXISTS (SELECT 1 FROM request_asks WHERE request=? AND (state<>'open' OR n>0))", id).Scan(&begun); err != nil {
			return err
		}
		if begun || len(spans) == 0 || r.Nature != "" {
			return fmt.Errorf("store: the asks of %s are already recorded or being closed, or none is given", id)
		}
		if _, err := tx.ExecContext(ctx, "DELETE FROM request_asks WHERE request=?", id); err != nil {
			return err
		}
		seen := map[string]bool{}
		for i, span := range spans {
			if strings.TrimSpace(span) == "" || !strings.Contains(r.Words, span) || seen[span] {
				return fmt.Errorf("store: %q is not one span of the words of %s", span, id)
			}
			seen[span] = true
			ask := fmt.Sprintf("%s.%d", id, i+1)
			if _, err := tx.ExecContext(ctx, "INSERT INTO request_asks (id,request,n,span) VALUES (?,?,?,?)", ask, id, i+1, span); err != nil {
				return err
			}
			out = append(out, ask)
		}
		return nil
	})
	return out, err
}

// CloseAsk records what became of an ask, on evidence the core read, and
// queues the item that shows it to the operator. The ask closes when they
// have seen it.
func (s *Store) CloseAsk(ctx context.Context, rt Routing, l Ledger, o Outcome) error {
	switch e := o.Evidence; {
	case !evidenceKinds[e.Kind] || e.Ref == "" || e.Found == "":
		return ErrNoEvidence
	case o.Visible && e.Image == "":
		return fmt.Errorf("%w: what can be seen is shown with an image", ErrNoEvidence)
	case o.Problem && o.Fix == "":
		return errors.New("store: a problem closes naming the record that carries its fix")
	case strings.TrimSpace(o.Text) == "":
		return errors.New("store: an outcome says what became of the ask")
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		var request, span, state string
		err := tx.QueryRowContext(ctx, "SELECT request, span, state FROM request_asks WHERE id=?", o.Ask).Scan(&request, &span, &state)
		if errors.Is(err, sql.ErrNoRows) {
			return fmt.Errorf("store: no ask %q", o.Ask)
		}
		if err != nil {
			return err
		}
		r, err := heldBy(ctx, tx, rt, request, o.By)
		if err != nil {
			return err
		}
		switch {
		case r.Kind == FromSession:
			return fmt.Errorf("store: %s came from a session and closes on an answer to it", request)
		case state != "open" || r.Nature != "":
			return fmt.Errorf("store: the ask %s already waits for the operator, or is closed", o.Ask)
		}
		late, err := unsorted(ctx, tx, o.By, r.held)
		if err != nil {
			return err
		}
		if len(late) > 0 {
			return fmt.Errorf("%w: %s", ErrUnsorted, strings.Join(late, ", "))
		}
		if span == "" {
			span = r.Words
		}
		if err := s.replayed(ctx, tx, Request+":"+request, o.Fix); err != nil {
			return err
		}
		body := fmt.Sprintf("You asked: %s\nOutcome: %s\nEvidence: %s", span, mask.Text(o.Text), o.Evidence.Ref)
		if o.Evidence.Image != "" {
			body += "\nImage: " + o.Evidence.Image
		}
		if utf8.RuneCountInString(body) > l.MaxChars {
			return fmt.Errorf("%w of %d characters: record its asks first, or say less", ErrTooLong, l.MaxChars)
		}
		res, err := tx.ExecContext(ctx, `INSERT INTO evidence (ask,kind,ref,found,image,outcome,session,at) VALUES (?,?,?,?,nullif(?,''),?,?,?)`,
			o.Ask, o.Evidence.Kind, o.Evidence.Ref, o.Evidence.Found, o.Evidence.Image, mask.Text(o.Text), o.By, s.clock.Now().Unix())
		if err != nil {
			return err
		}
		n, err := res.LastInsertId()
		if err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "UPDATE request_asks SET state='evidenced', problem=?, fix=nullif(?,'') WHERE id=?", o.Problem, o.Fix, o.Ask); err != nil {
			return err
		}
		return s.putOutcome(ctx, tx, r, fmt.Sprintf("outcome:%s:%d", o.Ask, n), body, o.Ask)
	})
}

// putOutcome queues an item to show the operator; one that refers to an ask
// settles it once seen. A trial shows nothing.
func (s *Store) putOutcome(ctx context.Context, tx *sql.Tx, r Row, id, body, refers string) error {
	if r.Trial {
		return nil
	}
	return s.insertItem(ctx, tx, Item{ID: id, Kind: KindOutcome, Program: r.Program, Source: r.Session, Owner: r.Owner,
		Body: body, At: s.clock.Now().UTC(), Refers: refers})
}

// CloseNothing closes a message that asks for nothing, on the reason given.
func (s *Store) CloseNothing(ctx context.Context, rt Routing, id, by, reason string) error {
	if strings.TrimSpace(reason) == "" {
		return errors.New("store: a message asking for nothing closes on a reason")
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		r, err := heldBy(ctx, tx, rt, id, by)
		if err != nil {
			return err
		}
		if err := untouched(ctx, tx, r); err != nil {
			return err
		}
		return s.closeRequest(ctx, tx, id, "nothing", mask.Text(reason))
	})
}

// untouched refuses a request whose asks are recorded or being closed.
func untouched(ctx context.Context, q querier, r Row) error {
	var whole bool
	err := q.QueryRowContext(ctx, "SELECT NOT EXISTS (SELECT 1 FROM request_asks WHERE request=? AND (n>0 OR state<>'open'))", r.ID).Scan(&whole)
	if err == nil && (!whole || r.Nature != "") {
		err = fmt.Errorf("store: %s holds asks, or is being closed another way", r.ID)
	}
	return err
}

func (s *Store) closeRequest(ctx context.Context, tx *sql.Tx, id, nature, reason string) error {
	if _, err := tx.ExecContext(ctx, "UPDATE requests SET state='closed', nature=?, reason=nullif(?,''), closed=? WHERE id=?",
		nature, reason, s.clock.Now().Unix(), id); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, "UPDATE request_asks SET state='closed' WHERE request=?", id); err != nil {
		return err
	}
	if err := s.unraise(ctx, tx, id); err != nil {
		return err
	}
	done, err := texts(ctx, tx, `SELECT program FROM requests r WHERE id=? AND NOT EXISTS (SELECT 1 FROM requests
		WHERE program=r.program AND state='open' AND trial=0 AND overdue IS NOT NULL)`, id)
	if err != nil {
		return err
	}
	for _, program := range done {
		if err := s.endReminder(ctx, tx, program); err != nil {
			return err
		}
	}
	return nil
}

// unraise ends the items that raised a request.
func (s *Store) unraise(ctx context.Context, tx *sql.Tx, id string) error {
	_, err := tx.ExecContext(ctx, "UPDATE inbox_items SET state='read', done=? WHERE kind='request' AND refers=? AND state IN ('queued','delivered')",
		s.clock.Now().Unix(), id)
	return err
}

// CloseQuestion names a message a plain question, answered in the turn now
// running. Where that turn ends decides how the operator is taken to have had
// the answer.
func (s *Store) CloseQuestion(ctx context.Context, rt Routing, id, by string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		r, err := heldBy(ctx, tx, rt, id, by)
		if err != nil {
			return err
		}
		if err := untouched(ctx, tx, r); err != nil {
			return err
		}
		if r.Kind == FromSession {
			return fmt.Errorf("store: %s came from a session and closes on an answer to it", id)
		}
		turn, err := turnOf(ctx, tx, by)
		if err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, "UPDATE requests SET nature='question', answered=? WHERE id=?", turn, id)
		return err
	})
}

// turnOf is the number of the turn a session is in: how many have ended.
func turnOf(ctx context.Context, q querier, session string) (int64, error) {
	var n int64
	err := q.QueryRowContext(ctx, "SELECT coalesce((SELECT n FROM turns WHERE session=?),0)", session).Scan(&n)
	return n, err
}

// EndTurn ends a session's turn with a reply of that many characters, found
// again at pointer. A question it answers closes at the operator's next
// message there when the reply is the turn that took it and is short enough
// to be read; any other answer is shown as an item of its own.
func (s *Store) EndTurn(ctx context.Context, _ Routing, l Ledger, session string, reply int, pointer string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		turn, err := turnOf(ctx, tx, session)
		if err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, "INSERT INTO turns (session,n,at) VALUES (?,1,?) ON CONFLICT (session) DO UPDATE SET n=n+1, at=excluded.at",
			session, s.clock.Now().Unix()); err != nil {
			return err
		}
		asked, err := requests(ctx, tx, "state='open' AND nature='question' AND answered=? AND replied=0", turn)
		if err != nil {
			return err
		}
		for _, r := range asked {
			h, err := holder(ctx, tx, r.Owner)
			if err != nil {
				return err
			}
			if h != session {
				continue
			}
			replied := 1
			if r.Session != session || r.Turn != turn || reply > l.MaxChars {
				replied = 2
				if err := s.putOutcome(ctx, tx, r, answerItem(r, session), answerBody(r, pointer, l.MaxChars), r.ID); err != nil {
					return err
				}
			}
			if _, err := tx.ExecContext(ctx, "UPDATE requests SET replied=?, reply=? WHERE id=?", replied, pointer, r.ID); err != nil {
				return err
			}
		}
		return nil
	})
}

// answerItem names the item that shows an answer by the turn that gave it: a
// question opened again is answered in another.
func answerItem(r Row, session string) string {
	return fmt.Sprintf("answer:%s:%s:%d", r.ID, session, r.answered)
}

func answerBody(r Row, pointer string, most int) string {
	tail := "\nAnswered: " + pointer
	words := []rune(r.Words)
	if room := max(0, most-utf8.RuneCountInString("You asked: "+tail)); len(words) > room {
		words = append(words[:max(0, room-1)], '…')
	}
	return "You asked: " + string(words) + tail
}

// ShowOutcomes gives a session the outcomes to show the operator there now,
// and marks them shown: no more than the setting between two of their
// messages.
func (s *Store) ShowOutcomes(ctx context.Context, rt Routing, l Ledger, session string) ([]Item, error) {
	var out []Item
	err := s.write(ctx, func(tx *sql.Tx) error {
		out = nil
		if err := settleHolders(ctx, tx, rt); err != nil {
			return err
		}
		var unseen int
		if err := tx.QueryRowContext(ctx, "SELECT count(*) FROM outcomes_shown WHERE session=? AND seen IS NULL", session).Scan(&unseen); err != nil {
			return err
		}
		open, err := items(ctx, tx, `kind='outcome' AND state IN ('queued','delivered')
			AND NOT EXISTS (SELECT 1 FROM outcomes_shown w WHERE w.item=inbox_items.id AND w.session=?)`, session)
		if err != nil {
			return err
		}
		now := s.clock.Now()
		for _, it := range open {
			if unseen+len(out) >= l.PerMessage {
				break
			}
			at, err := outcomeSteps(ctx, tx, rt, it)
			if err != nil {
				return err
			}
			step := -1
			for i, id := range at {
				if id == session {
					step = i
					break
				}
			}
			if step < 0 || now.Sub(it.At) < time.Duration(step)*rt.Timer {
				continue
			}
			if _, err := tx.ExecContext(ctx, "INSERT INTO outcomes_shown (item,session,at) VALUES (?,?,?)", it.ID, session, now.Unix()); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, "UPDATE inbox_items SET state='delivered', attempts=attempts+1, delivered=?, delivered_to=? WHERE id=?",
				now.Unix(), session, it.ID); err != nil {
				return err
			}
			out = append(out, it)
		}
		return nil
	})
	return out, err
}

// outcomeSteps are the sessions an outcome is shown in, one timer apart: the
// one that holds its request, the program's mission control, the escalation
// hub's.
func outcomeSteps(ctx context.Context, q querier, rt Routing, it Item) ([]string, error) {
	owner := it.Owner
	if request, err := outcomeRequest(ctx, q, it); err != nil {
		return nil, err
	} else if request != "" {
		if err := q.QueryRowContext(ctx, "SELECT owner FROM requests WHERE id=?", request).Scan(&owner); err != nil {
			return nil, err
		}
	}
	var out []string
	for _, o := range []string{owner, RoleOwner(it.Program), RoleOwner(rt.Hub)} {
		h, err := holder(ctx, q, o)
		if err != nil {
			return nil, err
		}
		if h == "" || len(out) > 0 && out[len(out)-1] == h || len(out) > 1 && out[0] == h {
			continue
		}
		out = append(out, h)
	}
	return out, nil
}

// outcomeRequest is the request an outcome item is about.
func outcomeRequest(ctx context.Context, q querier, it Item) (string, error) {
	var id string
	err := q.QueryRowContext(ctx, `SELECT id FROM requests WHERE id=? UNION SELECT request FROM request_asks WHERE id=? LIMIT 1`, it.Refers, it.Refers).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return "", nil
	}
	return id, err
}

// sawOutcomes takes a message of the operator's in a session as their having
// seen what was shown there before it, and closes the asks and questions that
// settles.
func (s *Store) sawOutcomes(ctx context.Context, tx *sql.Tx, session string, message time.Time) error {
	now, at := s.clock.Now().Unix(), message.Unix()
	shown, err := items(ctx, tx, `kind='outcome' AND state='delivered' AND EXISTS
		(SELECT 1 FROM outcomes_shown w WHERE w.item=inbox_items.id AND w.session=? AND w.seen IS NULL AND w.at<=?)`, session, at)
	if err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, "UPDATE outcomes_shown SET seen=? WHERE session=? AND seen IS NULL AND at<=?", now, session, at); err != nil {
		return err
	}
	for _, it := range shown {
		if _, err := tx.ExecContext(ctx, "UPDATE inbox_items SET state='read', done=? WHERE id=?", now, it.ID); err != nil {
			return err
		}
		if err := s.settleOutcome(ctx, tx, it); err != nil {
			return err
		}
	}
	replied, err := requests(ctx, tx, `state='open' AND nature='question' AND replied=1 AND session=?1
		AND EXISTS (SELECT 1 FROM turns WHERE turns.session=?1 AND turns.at<=?2)`, session, at)
	if err != nil {
		return err
	}
	for _, r := range replied {
		if err := s.closeRequest(ctx, tx, r.ID, "question", ""); err != nil {
			return err
		}
	}
	return nil
}

// settleOutcome closes the ask a seen item was the outcome of, and its
// message once every ask in it is closed; or the question it answered.
func (s *Store) settleOutcome(ctx context.Context, tx *sql.Tx, it Item) error {
	switch {
	case strings.HasPrefix(it.ID, "answer:"):
		return s.closeRequest(ctx, tx, it.Refers, "question", "")
	case !strings.HasPrefix(it.ID, "outcome:"):
		return nil
	}
	if _, err := tx.ExecContext(ctx, "UPDATE request_asks SET state='closed' WHERE id=? AND state='evidenced'", it.Refers); err != nil {
		return err
	}
	var request string
	var open bool
	if err := tx.QueryRowContext(ctx, `SELECT request, EXISTS (SELECT 1 FROM request_asks o WHERE o.request=a.request AND o.state<>'closed')
		FROM request_asks a WHERE a.id=?`, it.Refers).Scan(&request, &open); err != nil || open {
		return err
	}
	return s.closeRequest(ctx, tx, request, "ask", "")
}

// ClosedLine is one line on the messages a session closed as asking for
// nothing or as a question answered, how many and each one's first words, ""
// for none. Each is listed once.
func (s *Store) ClosedLine(ctx context.Context, session string) (string, error) {
	var line string
	err := s.write(ctx, func(tx *sql.Tx) error {
		line = ""
		rs, err := requests(ctx, tx, "session=? AND state='closed' AND nature IN ('nothing','question') AND listed=0 AND trial=0 AND kind<>'session'", session)
		if err != nil || len(rs) == 0 {
			return err
		}
		first := make([]string, len(rs))
		for i, r := range rs {
			first[i] = fmt.Sprintf("%q", firstWords(r.Words))
			if _, err := tx.ExecContext(ctx, "UPDATE requests SET listed=1 WHERE id=?", r.ID); err != nil {
				return err
			}
		}
		line = fmt.Sprintf("%d closed as answered or asking for nothing: %s", len(rs), strings.Join(first, ", "))
		return nil
	})
	return line, err
}

func firstWords(s string) string {
	f := strings.Fields(s)
	if len(f) > 6 {
		return strings.Join(f[:6], " ") + "…"
	}
	return strings.Join(f, " ")
}
