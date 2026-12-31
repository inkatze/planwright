package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/redact"
)

// Kind is the kind of an inbox item. Every kind but a message is a record the
// core itself writes: only those reach an attended session or the operator.
type Kind string

// The kinds of inbox item.
const (
	KindPrompt     Kind = "prompt"
	KindResult     Kind = "result"
	KindMessage    Kind = "message"
	KindQuestion   Kind = "question"
	KindAnswer     Kind = "answer"
	KindEscalation Kind = "escalation"
	KindFailure    Kind = "failure"
	KindReadiness  Kind = "readiness"
)

// Operator is the owner of last resort, reached by a push.
const Operator = "operator"

const (
	sessionPrefix = "session:"
	rolePrefix    = "role:"
)

// SessionOwner names a session as an item's owner.
func SessionOwner(id string) string { return sessionPrefix + id }

// RoleOwner names a program's mission-control role as an item's owner: the
// item goes to whichever session holds the name when it is delivered.
func RoleOwner(program string) string { return rolePrefix + program }

// The inbox's refusals.
var (
	// ErrTooLarge is an answer longer than its delivery channel carries whole.
	ErrTooLarge = errors.New("store: the answer is longer than its channel carries whole")
	// ErrAnswered is a second answer to a prompt.
	ErrAnswered = errors.New("store: the prompt is already answered")
	// ErrUnplaceable is a message whose addressee the core cannot place.
	ErrUnplaceable = errors.New("store: the core cannot place the message's addressee")
	// ErrUnreadItem is a retire refused while an item of the worker is unread.
	ErrUnreadItem = errors.New("store: an item of the worker is unread")
)

// Routing holds the inbox settings: the escalation hub's program ("" for
// none), the escalation timer, and how long a delivered item, other than an
// answer, waits before it is delivered again.
type Routing struct {
	Hub       string
	Timer     time.Duration
	Redeliver time.Duration
	// Sources, when not nil, are the only sessions whose items a pass moves.
	Sources []string
}

// moves reports whether a pass under rt takes the item.
func (rt Routing) moves(it *Item) bool {
	return rt.Sources == nil || slices.Contains(rt.Sources, it.Source)
}

// Item is one inbox row.
type Item struct {
	ID      string
	Kind    Kind
	Program string
	// Source is the session that raised the item, "core" for a record with no
	// session behind it.
	Source string
	Owner  string
	Body   string
	Answer string
	// State is queued, delivered, undeliverable (a message no session takes:
	// one for the operator, an attended session or a session since ended),
	// read or answered.
	State       string
	Attempts    int
	DeliveredTo string
	At          time.Time
	RaisedTo    string
	Refers      string
}

// Delivery is an item due at a session, or at the operator as a push.
type Delivery struct {
	Item Item
	To   string
}

// Push is a timer's push to the operator. Item comes without its body; Text
// says what is waiting.
type Push struct {
	Item Item
	Text string
}

// Listed is one row of a session's listing. A row raised to the escalation hub
// from another program carries no text: only its program, asking session and
// wait.
type Listed struct {
	Item   Item
	Raised bool
	Wait   time.Duration
}

const itemColumns = `id,kind,coalesce(program,''),source,owner,body,coalesce(answer,''),state,attempts,
	coalesce(delivered_to,''),at,coalesce(raised_to,''),coalesce(refers,'')`

func scanItem(sc interface{ Scan(...any) error }) (Item, error) {
	var it Item
	var at int64
	err := sc.Scan(&it.ID, &it.Kind, &it.Program, &it.Source, &it.Owner, &it.Body, &it.Answer, &it.State,
		&it.Attempts, &it.DeliveredTo, &at, &it.RaisedTo, &it.Refers)
	it.At = time.Unix(at, 0).UTC()
	return it, err
}

func itemOf(ctx context.Context, q querier, id string) (*Item, error) {
	it, err := scanItem(q.QueryRowContext(ctx, "SELECT "+itemColumns+" FROM inbox_items WHERE id=?", id))
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil //nolint:nilnil // no item is a lookup result, not a failure
	}
	if err != nil {
		return nil, busy(err)
	}
	return &it, nil
}

func items(ctx context.Context, q querier, where string, args ...any) ([]Item, error) {
	return selected(ctx, q, itemColumns, where, args...)
}

// scan reads items as items does but leaves their bodies unread, for a pass
// over many rows that needs the text of few or none.
func scan(ctx context.Context, q querier, where string, args ...any) ([]Item, error) {
	return selected(ctx, q, strings.Replace(itemColumns, ",body,", ",'',", 1), where, args...)
}

func selected(ctx context.Context, q querier, columns, where string, args ...any) ([]Item, error) {
	rows, err := q.QueryContext(ctx, "SELECT "+columns+" FROM inbox_items WHERE "+where+" ORDER BY at, id", args...)
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []Item
	for rows.Next() {
		it, err := scanItem(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, it)
	}
	return out, rows.Err()
}

// Item reads one item.
func (s *Store) Item(ctx context.Context, id string) (Item, error) {
	it, err := itemOf(ctx, s.db, id)
	if err == nil && it == nil {
		err = fmt.Errorf("store: no inbox item %q", id)
	}
	if err != nil {
		return Item{}, err
	}
	return *it, nil
}

func (s *Store) insertItem(ctx context.Context, tx *sql.Tx, it Item) error {
	_, err := tx.ExecContext(ctx, `INSERT INTO inbox_items (id,kind,program,source,owner,body,at,raised_to,refers)
		VALUES (?,?,?,?,?,?,?,?,?)`, it.ID, it.Kind, it.Program, it.Source, it.Owner, it.Body, it.At.Unix(),
		sql.NullString{String: it.RaisedTo, Valid: it.RaisedTo != ""}, sql.NullString{String: it.Refers, Valid: it.Refers != ""})
	return err
}

// fallback is the owner order past the asking session's own owner: its
// program's mission control, else the escalation hub's, else the operator.
// The session asking is never its own owner.
func fallback(ctx context.Context, q querier, rt Routing, program, asking string) (string, error) {
	h, err := holderOf(ctx, q, program)
	if err != nil {
		return "", err
	}
	if h != "" && h != asking {
		return RoleOwner(program), nil
	}
	if rt.Hub != "" && rt.Hub != program {
		h, err := holderOf(ctx, q, rt.Hub)
		if err != nil {
			return "", err
		}
		if h != "" && h != asking {
			return RoleOwner(rt.Hub), nil
		}
	}
	return Operator, nil
}

// ownerFor is the owner order for an item a session raises: the session's
// owner recorded at launch, a retired one passing to the order's next step.
func ownerFor(ctx context.Context, q querier, rt Routing, src *member) (string, error) {
	if src.ownerRole != "" {
		return RoleOwner(src.ownerRole), nil
	}
	if src.owner != "" {
		by, err := memberOf(ctx, q, src.owner)
		if err != nil {
			return "", err
		}
		if by.live() {
			return SessionOwner(src.owner), nil
		}
	}
	return fallback(ctx, q, rt, src.program, src.id)
}

// Raise stores a prompt a session asks, or what ended a worker's turn, whole
// with credentials redacted, for the owner the owner order gives. Raised
// again by its id it is left as it is.
func (s *Store) Raise(ctx context.Context, rt Routing, id string, kind Kind, source, body string) (Item, error) {
	if kind != KindPrompt && kind != KindResult {
		return Item{}, fmt.Errorf("store: a session raises a prompt or a result, not a %q", kind)
	}
	if id == "" {
		return Item{}, errors.New("store: an item needs an id")
	}
	var out Item
	err := s.write(ctx, func(tx *sql.Tx) error {
		if it, err := itemOf(ctx, tx, id); err != nil || it != nil {
			if it != nil {
				out = *it
			}
			return err
		}
		src, err := memberOf(ctx, tx, source)
		if err != nil {
			return err
		}
		if src == nil {
			return fmt.Errorf("store: the session %q has no row", source)
		}
		owner, err := ownerFor(ctx, tx, rt, src)
		if err != nil {
			return err
		}
		out = Item{ID: id, Kind: kind, Program: src.program, Source: source, Owner: owner,
			Body: redact.Text(body), State: "queued", At: s.clock.Now().UTC()}
		if err := s.insertItem(ctx, tx, out); err != nil || kind != KindPrompt {
			return err
		}
		return s.openPromptAsks(ctx, tx, out, body)
	})
	return out, err
}

// Send stores a session's message to another: a live session by its id, a
// program's mission-control role, or the operator. A message is no record:
// it never reaches an attended session or the operator unasked, and one the
// core cannot place is refused.
func (s *Store) Send(ctx context.Context, id, from, to, body string) (Item, error) {
	if id == "" {
		return Item{}, errors.New("store: an item needs an id")
	}
	var out Item
	err := s.write(ctx, func(tx *sql.Tx) error {
		src, err := memberOf(ctx, tx, from)
		if err != nil {
			return err
		}
		if !src.live() {
			return fmt.Errorf("store: the sending session %q has no live row", from)
		}
		var owner string
		switch {
		case to == Operator:
			owner = Operator
		case strings.HasPrefix(to, rolePrefix):
			h, err := holderOf(ctx, tx, strings.TrimPrefix(to, rolePrefix))
			if err != nil {
				return err
			}
			if h == "" {
				return fmt.Errorf("%w: no session holds %s", ErrUnplaceable, to)
			}
			owner = to
		default:
			m, err := memberOf(ctx, tx, to)
			if err != nil {
				return err
			}
			if !m.live() {
				return fmt.Errorf("%w: no live session %q", ErrUnplaceable, to)
			}
			owner = SessionOwner(to)
		}
		out = Item{ID: id, Kind: KindMessage, Program: src.program, Source: from, Owner: owner,
			Body: redact.Text(body), State: "queued", At: s.clock.Now().UTC()}
		return s.insertItem(ctx, tx, out)
	})
	return out, err
}

// recordKinds are the records the core writes for an owner it names itself.
var recordKinds = map[Kind]bool{KindQuestion: true, KindAnswer: true, KindEscalation: true, KindFailure: true, KindReadiness: true}

// Record stores a record the core itself wrote (a question from the question
// path, an answer record, an escalation, a failure, a readiness record) for
// the owner it names.
func (s *Store) Record(ctx context.Context, id string, kind Kind, owner, source, program, body, refers string) (Item, error) {
	if !recordKinds[kind] {
		return Item{}, fmt.Errorf("store: %q is not a record the core writes", kind)
	}
	if id == "" || !validOwner(owner) {
		return Item{}, errors.New("store: a record needs an id and an owner")
	}
	if source == "" {
		source = "core"
	}
	out := Item{ID: id, Kind: kind, Program: program, Source: source, Owner: owner, Body: redact.Text(body),
		State: "queued", At: s.clock.Now().UTC(), Refers: refers}
	err := s.write(ctx, func(tx *sql.Tx) error {
		if it, err := itemOf(ctx, tx, id); err != nil || it != nil {
			if it != nil {
				out = *it
			}
			return err
		}
		return s.insertItem(ctx, tx, out)
	})
	return out, err
}

func validOwner(o string) bool {
	return o == Operator || (strings.HasPrefix(o, sessionPrefix) && len(o) > len(sessionPrefix)) ||
		(strings.HasPrefix(o, rolePrefix) && len(o) > len(rolePrefix))
}

// target is where an item goes now: its owner session while that is live, the
// session holding its role, or the operator. An owner session since retired
// passes a record on by the owner order, which is written back; a message or
// an answer, meant for that session alone, goes to no one. "" is no one.
func target(ctx context.Context, tx *sql.Tx, rt Routing, it *Item) (string, error) {
	switch {
	case it.Owner == Operator:
		return Operator, nil
	case strings.HasPrefix(it.Owner, rolePrefix):
		return holderOf(ctx, tx, strings.TrimPrefix(it.Owner, rolePrefix))
	}
	id := strings.TrimPrefix(it.Owner, sessionPrefix)
	m, err := memberOf(ctx, tx, id)
	if err != nil || m.live() {
		return id, err
	}
	if it.Kind == KindMessage || it.Kind == KindAnswer {
		return "", nil
	}
	owner, err := fallback(ctx, tx, rt, it.Program, it.Source)
	if err != nil {
		return "", err
	}
	if _, err := tx.ExecContext(ctx, "UPDATE inbox_items SET owner=? WHERE id=?", owner, it.ID); err != nil {
		return "", err
	}
	it.Owner = owner
	return target(ctx, tx, rt, it)
}

// Deliveries marks delivered, and returns, every item due at its owner now:
// queued, or delivered and unacknowledged past the redelivery interval, save
// an answer, which is delivered once. A message reaches neither an attended
// session nor the operator: it is stored as undeliverable and listed when
// asked for.
func (s *Store) Deliveries(ctx context.Context, rt Routing) ([]Delivery, error) {
	var out []Delivery
	err := s.write(ctx, func(tx *sql.Tx) error {
		out = nil
		now := s.clock.Now()
		due, err := scan(ctx, tx, "kind<>'outcome' AND (state='queued' OR (state='delivered' AND kind<>'answer' AND delivered <= ?))", now.Add(-rt.Redeliver).Unix())
		if err != nil {
			return err
		}
		for i := range due {
			it := &due[i]
			if !rt.moves(it) {
				continue
			}
			to, err := deliverable(ctx, tx, rt, it)
			if err != nil {
				return err
			}
			if to == "" {
				continue
			}
			if err := tx.QueryRowContext(ctx, "SELECT body FROM inbox_items WHERE id=?", it.ID).Scan(&it.Body); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, `UPDATE inbox_items SET state='delivered', attempts=attempts+1, delivered=?,
				delivered_to=? WHERE id=?`, now.Unix(), to, it.ID); err != nil {
				return err
			}
			if it.Kind == KindAnswer {
				if _, err := tx.ExecContext(ctx, "UPDATE answers SET delivered=? WHERE id=? AND delivered IS NULL", now.Unix(), it.ID); err != nil {
					return err
				}
			}
			it.State, it.Attempts, it.DeliveredTo = "delivered", it.Attempts+1, to
			out = append(out, Delivery{Item: *it, To: to})
		}
		return nil
	})
	return out, err
}

// deliverable is the session an item is delivered to now, "" for none. A
// message no session will take (its session ended, or it is for the operator
// or an attended session) is marked undeliverable; a role no one holds yet
// may still be taken.
func deliverable(ctx context.Context, tx *sql.Tx, rt Routing, it *Item) (string, error) {
	to, err := target(ctx, tx, rt, it)
	if err != nil || it.Kind != KindMessage {
		return to, err
	}
	never := to == "" && strings.HasPrefix(it.Owner, sessionPrefix)
	if to != "" {
		never = to == Operator
		if !never {
			m, err := memberOf(ctx, tx, to)
			if err != nil {
				return "", err
			}
			never = m != nil && m.attended
		}
	}
	if !never {
		return to, nil
	}
	_, err = tx.ExecContext(ctx, "UPDATE inbox_items SET state='undeliverable' WHERE id=?", it.ID)
	return "", err
}

// acknowledger reports whether by may acknowledge the item: the operator, the
// session it was last delivered to, or the one its owner names now. It routes
// nothing on.
func acknowledger(ctx context.Context, q querier, it *Item, by string) (bool, error) {
	switch {
	case by == "":
		return false, nil
	case by == Operator || by == it.DeliveredTo:
		return true, nil
	case strings.HasPrefix(it.Owner, rolePrefix):
		h, err := holderOf(ctx, q, strings.TrimPrefix(it.Owner, rolePrefix))
		return h == by, err
	case it.Owner == SessionOwner(by):
		m, err := memberOf(ctx, q, by)
		return m.live(), err
	}
	return false, nil
}

// MarkRead acknowledges an item, ending its redelivery and its timer. A verb
// that exposes it passes as by the session id the harness gives, never one
// the caller names: by is who the store believes acknowledged.
func (s *Store) MarkRead(ctx context.Context, id, by string) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		it, err := itemOf(ctx, tx, id)
		if err != nil || it == nil {
			return errors.Join(err, fmt.Errorf("store: no inbox item %q", id))
		}
		if it.State == "read" || it.State == "answered" {
			return nil
		}
		if it.Kind == KindOutcome {
			return fmt.Errorf("store: only the operator's next message marks %s seen", id)
		}
		ok, err := acknowledger(ctx, tx, it, by)
		if err != nil || !ok {
			return errors.Join(err, fmt.Errorf("store: %q is not the owner of %s", by, id))
		}
		_, err = tx.ExecContext(ctx, "UPDATE inbox_items SET state='read', done=? WHERE id=?", s.clock.Now().Unix(), id)
		return err
	})
}

// Answer stores the owner's answer to a prompt whole. One longer than
// capacity, what its delivery channel carries whole, is refused and nothing
// is stored: never cut. As with MarkRead, by comes from the harness.
func (s *Store) Answer(ctx context.Context, id, by, text string, capacity int) error {
	return s.write(ctx, func(tx *sql.Tx) error {
		it, err := itemOf(ctx, tx, id)
		if err != nil || it == nil {
			return errors.Join(err, fmt.Errorf("store: no inbox item %q", id))
		}
		if it.Kind != KindPrompt {
			return fmt.Errorf("store: %s is a %s, not a prompt", id, it.Kind)
		}
		if it.State == "answered" {
			return ErrAnswered
		}
		if by == it.Source {
			return fmt.Errorf("store: the asking session cannot answer its own prompt %s", id)
		}
		ok, err := acknowledger(ctx, tx, it, by)
		if err != nil || !ok {
			return errors.Join(err, fmt.Errorf("store: %q is not the owner of %s", by, id))
		}
		if len(text) > capacity {
			return fmt.Errorf("%w: %d bytes, the channel carries %d", ErrTooLarge, len(text), capacity)
		}
		_, err = tx.ExecContext(ctx, "UPDATE inbox_items SET state='answered', answer=?, done=? WHERE id=?",
			text, s.clock.Now().Unix(), id)
		if err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, "UPDATE asks SET state='withdrawn' WHERE prompt=? AND state='open'", id)
		return err
	})
}

// Answers are the answered prompts of a session not yet sent to it.
func (s *Store) Answers(ctx context.Context, source string) ([]Item, error) {
	return items(ctx, s.db, "source=? AND kind='prompt' AND state='answered' AND sent IS NULL", source)
}

// AnswerSent marks an answer delivered to its asking session, and with it the
// operator's answers it was made of. One its owner gave withdrew a question of
// the prompt; whether it passes the operator's words on is not known, so
// theirs stay pending.
func (s *Store) AnswerSent(ctx context.Context, id string) error {
	now := s.clock.Now().Unix()
	return s.write(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, "UPDATE inbox_items SET sent=? WHERE id=? AND state='answered'", now, id); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `UPDATE answers SET delivered=?1 WHERE delivered IS NULL AND ask IN (SELECT id FROM asks WHERE prompt=?2)
			AND NOT EXISTS (SELECT 1 FROM asks WHERE prompt=?2 AND state='withdrawn')`, now, id)
		return err
	})
}

// summary says what is waiting without its text.
func summary(it Item, wait time.Duration) string {
	program := it.Program
	if program == "" {
		program = "no program"
	}
	if it.Kind == KindRequest || it.Kind == KindFollowUp {
		return fmt.Sprintf("a %s in %s has waited %s", it.Kind, program, wait)
	}
	return fmt.Sprintf("a %s from session %s in %s has waited %s unacknowledged", it.Kind, it.Source, program, wait)
}

// openTimers picks the items whose escalation timer still runs.
const openTimers = "kind IN ('prompt','result','request','follow-up') AND state IN ('queued','delivered') AND pushed IS NULL"

// Escalate fires every timer due now. A prompt or result still unacknowledged
// at its timer is raised to the escalation hub's mission control, unless the
// setting names no hub, the item's program is the hub, the hub's is its owner
// or no hub's is live, and pushed to the operator at twice its
// timer; one never raised is pushed at its timer. A raise carries no text.
func (s *Store) Escalate(ctx context.Context, rt Routing) ([]Push, error) {
	var out []Push
	err := s.write(ctx, func(tx *sql.Tx) error {
		out = nil
		now := s.clock.Now()
		open, err := scan(ctx, tx, openTimers)
		if err != nil {
			return err
		}
		for _, it := range open {
			wait := now.Sub(it.At)
			if wait < rt.Timer || !rt.moves(&it) {
				continue
			}
			if it.RaisedTo == "" && rt.Hub != "" && rt.Hub != it.Program && it.Owner != RoleOwner(rt.Hub) {
				h, err := holderOf(ctx, tx, rt.Hub)
				if err != nil {
					return err
				}
				if h != "" {
					if _, err := tx.ExecContext(ctx, "UPDATE inbox_items SET raised_to=?, raised=? WHERE id=?", rt.Hub, now.Unix(), it.ID); err != nil {
						return err
					}
					esc := Item{ID: "escalation:" + it.ID, Kind: KindEscalation, Program: it.Program, Source: it.Source,
						Owner: RoleOwner(rt.Hub), Body: summary(it, wait), State: "queued", At: now.UTC(), Refers: it.ID}
					if err := s.insertItem(ctx, tx, esc); err != nil {
						return err
					}
					it.RaisedTo = rt.Hub
				}
			}
			if it.RaisedTo != "" && wait < 2*rt.Timer {
				continue
			}
			if _, err := tx.ExecContext(ctx, "UPDATE inbox_items SET pushed=? WHERE id=?", now.Unix(), it.ID); err != nil {
				return err
			}
			text := summary(it, wait)
			if _, err := tx.ExecContext(ctx, "INSERT INTO events (session,kind,body,at) VALUES (?,?,?,?)",
				it.Source, OperatorReport, text, now.Unix()); err != nil {
				return err
			}
			out = append(out, Push{Item: it, Text: text})
		}
		unseen, err := s.pushUnseen(ctx, tx, rt)
		out = append(out, unseen...)
		return err
	})
	return out, err
}

// pushUnseen owes the operator a push for each outcome they have not seen
// once the last session it is shown in has had it for a timer.
func (s *Store) pushUnseen(ctx context.Context, tx *sql.Tx, rt Routing) ([]Push, error) {
	now := s.clock.Now()
	open, err := scan(ctx, tx, "kind='outcome' AND state IN ('queued','delivered') AND pushed IS NULL AND at<=?", now.Add(-rt.Timer).Unix())
	if err != nil {
		return nil, err
	}
	var out []Push
	for _, it := range open {
		steps, err := outcomeSteps(ctx, tx, rt, it)
		if err != nil {
			return nil, err
		}
		wait := now.Sub(it.At)
		if wait < time.Duration(max(1, len(steps)))*rt.Timer || !rt.moves(&it) {
			continue
		}
		if _, err := tx.ExecContext(ctx, "UPDATE inbox_items SET pushed=? WHERE id=?", now.Unix(), it.ID); err != nil {
			return nil, err
		}
		out = append(out, Push{Item: it, Text: summary(it, wait)})
	}
	return out, nil
}

// Listing is what a session sees when it asks: every item of its own
// program's sessions, whole. The escalation hub's mission control also sees
// what it owns whole, and what was raised to it from another program as its
// program, asking session and wait alone.
func (s *Store) Listing(ctx context.Context, rt Routing, viewer string) ([]Listed, error) {
	v, err := memberOf(ctx, s.db, viewer)
	if err != nil {
		return nil, err
	}
	if !v.live() {
		return nil, fmt.Errorf("store: the session %q has no live row", viewer)
	}
	now := s.clock.Now()
	// A session in no program shares it with no one: it sees what it sent and
	// what it owns.
	own, err := items(ctx, s.db, "program=?", v.program)
	if v.program == "" {
		own, err = items(ctx, s.db, "coalesce(program,'')='' AND (source=? OR owner=?)", viewer, SessionOwner(viewer))
	}
	if err != nil {
		return nil, err
	}
	var out []Listed
	for _, it := range own {
		out = append(out, Listed{Item: it, Wait: now.Sub(it.At)})
	}
	if rt.Hub == "" || v.holds != rt.Hub {
		return out, nil
	}
	held, err := items(ctx, s.db, "program IS NOT ? AND (owner=? OR raised_to=?)", v.program, RoleOwner(rt.Hub), rt.Hub)
	if err != nil {
		return nil, err
	}
	for _, it := range held {
		l := Listed{Item: it, Wait: now.Sub(it.At)}
		if it.Owner != RoleOwner(rt.Hub) {
			l.Raised = true
			l.Item.Body, l.Item.Answer = "", ""
		}
		out = append(out, l)
	}
	return out, nil
}

// TakeBrief gives a successor the items of the role it now holds that were
// delivered to another session and are unread, and marks them read: they are
// in its brief once.
func (s *Store) TakeBrief(ctx context.Context, successor string) ([]Item, error) {
	var out []Item
	err := s.write(ctx, func(tx *sql.Tx) (err error) {
		out, err = s.takeUnread(ctx, tx, successor)
		return err
	})
	return out, err
}

func (s *Store) takeUnread(ctx context.Context, tx *sql.Tx, successor string) ([]Item, error) {
	m, err := memberOf(ctx, tx, successor)
	if err != nil {
		return nil, err
	}
	if !m.live() || m.holds == "" {
		return nil, fmt.Errorf("store: %q holds no mission-control name", successor)
	}
	out, err := items(ctx, tx, "owner=? AND state='delivered' AND delivered_to<>?", RoleOwner(m.holds), successor)
	if err != nil {
		return nil, err
	}
	return out, s.markTaken(ctx, tx, out)
}

// markTaken marks as read the items a successor is given whole.
func (s *Store) markTaken(ctx context.Context, tx *sql.Tx, its []Item) error {
	now := s.clock.Now().Unix()
	for i := range its {
		if _, err := tx.ExecContext(ctx, "UPDATE inbox_items SET state='read', done=? WHERE id=?", now, its[i].ID); err != nil {
			return err
		}
		its[i].State = "read"
	}
	return nil
}
