package store

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/redact"
)

// The refusals of the answer records.
var (
	// ErrNotGiven is an answer to nothing the core saw shown where it was given.
	ErrNotGiven = errors.New("store: the harness showed no such question in an attended session")
	// ErrNotAsking is a delivery to a session other than the one that asked.
	ErrNotAsking = errors.New("store: an answer goes only to the session that asked")
	// ErrDelivered is a second delivery of one answer.
	ErrDelivered = errors.New("store: the answer is already delivered")
)

// Approves is what an ask's approving option approves, and the act the record
// written from it answers for.
type Approves struct {
	Act, Target, Commit string
	// Text is the digest of the exact text the act sends, "" for an act that
	// sends none.
	Text string
	// Yes is the label of the option that approves; no other answer does.
	Yes string
	// Scope, when not "", lets the record answer for more than one act until
	// Expires.
	Scope   string
	Expires time.Time
}

// Ask is one question put to the operator for a session. Question is the
// selector's own question object, whole.
type Ask struct {
	ID       string
	Session  string
	Question json.RawMessage
	Approves *Approves
}

// Shown is a selector call the harness is about to show.
type Shown struct {
	Session, Agent, ToolUse string
	Questions               []json.RawMessage
}

// Given is what the harness returned for a shown selector call: the words
// answered, by question.
type Given struct {
	Session, Agent, ToolUse string
	Answers                 map[string]string
}

// AnswerRecord is the operator's answer to one ask.
type AnswerRecord struct {
	ID, Ask string
	// Session is the one that asked, GivenIn the one it was answered in.
	Session, GivenIn string
	Words            string
	// Text is the digest of the question's exact text.
	Text string
	At   time.Time
	// Approval is the approval record the answer wrote, "" for none.
	Approval string
}

// Where an ask came from: opened for its session, held by a worker's prompt, or
// shown by a session for itself, which only that session's selector answers.
const (
	originAsked  = "asked"
	originPrompt = "prompt"
	originShown  = "shown"
)

// ApprovalID is the id of the approval record the ask writes when approved.
func ApprovalID(ask string) string { return "approval:" + ask }

func textDigest(text string) string {
	sum := sha256.Sum256([]byte(text))
	return "sha256:" + hex.EncodeToString(sum[:])
}

// asked reads a selector's question object: its text, its option labels, and
// its shape, the digest of everything in it whatever the order of its keys.
func asked(raw json.RawMessage) (text string, labels []string, shape string, err error) {
	var q struct {
		Question string `json:"question"`
		Options  []struct {
			Label string `json:"label"`
		} `json:"options"`
	}
	if err := json.Unmarshal(raw, &q); err != nil {
		return "", nil, "", fmt.Errorf("store: the question: %w", err)
	}
	if strings.TrimSpace(q.Question) == "" {
		return "", nil, "", errors.New("store: the question has no text")
	}
	var whole any
	if err := json.Unmarshal(raw, &whole); err != nil {
		return "", nil, "", err
	}
	canonical, err := json.Marshal(whole)
	if err != nil {
		return "", nil, "", err
	}
	for _, o := range q.Options {
		labels = append(labels, o.Label)
	}
	return q.Question, labels, textDigest(string(canonical)), nil
}

// OpenAsk records a question a session puts to the operator, before any
// session shows it.
func (s *Store) OpenAsk(ctx context.Context, a Ask) error {
	if a.ID == "" {
		return errors.New("store: an ask needs an id")
	}
	text, labels, shape, err := asked(a.Question)
	if err != nil {
		return err
	}
	if p := a.Approves; p != nil {
		switch {
		case p.Act == "" || p.Target == "":
			return errors.New("store: an approval names an act and its target")
		case p.Scope != "" && p.Expires.IsZero():
			return errors.New("store: an approval with a scope has an expiry")
		case p.Yes == "" || !slices.Contains(labels, p.Yes):
			return errors.New("store: the approving answer is not one of the question's options")
		}
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		by, err := memberOf(ctx, tx, a.Session)
		if err != nil {
			return err
		}
		if !by.live() {
			return fmt.Errorf("store: the asking session %q has no live row", a.Session)
		}
		return s.insertAsk(ctx, tx, a, originAsked, text, shape)
	})
}

func (s *Store) insertAsk(ctx context.Context, tx *sql.Tx, a Ask, origin, text, shape string) error {
	var act, target, commit, sent, yes, scope sql.NullString
	var expires sql.NullInt64
	if p := a.Approves; p != nil {
		some := func(v string) sql.NullString { return sql.NullString{String: v, Valid: true} }
		act, target, commit, sent, yes = some(p.Act), some(p.Target), some(p.Commit), some(p.Text), some(p.Yes)
		scope = sql.NullString{String: p.Scope, Valid: p.Scope != ""}
		expires = sql.NullInt64{Int64: p.Expires.Unix(), Valid: !p.Expires.IsZero()}
	}
	_, err := tx.ExecContext(ctx, `INSERT INTO asks (id,session,origin,question,body,text_sha,shape,act,target,commit_sha,sends_sha,yes,scope,expires,at)
		VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`, a.ID, a.Session, origin, redact.Text(text), redact.Text(string(a.Question)), textDigest(text), shape,
		act, target, commit, sent, yes, scope, expires, s.clock.Now().Unix())
	return err
}

// ShowAsks records what an attended session is about to show the operator,
// each question tied to the open ask it is: the one opened with exactly that
// question, or, where there is none or more than one, the session's own. Any
// other session's selector is not answered by the operator there, so nothing
// is recorded for it.
func (s *Store) ShowAsks(ctx context.Context, sh Shown) error {
	if sh.Agent != "" || sh.ToolUse == "" {
		return nil
	}
	return s.write(ctx, func(tx *sql.Tx) error {
		in, err := memberOf(ctx, tx, sh.Session)
		if err != nil || !in.live() || !in.attended {
			return err
		}
		for i, raw := range sh.Questions {
			text, _, shape, err := asked(raw)
			if err != nil {
				return err
			}
			open, err := texts(ctx, tx, "SELECT id FROM asks WHERE shape=? AND state='open' AND origin<>'shown' AND session<>? ORDER BY id LIMIT 2", shape, sh.Session)
			if err != nil {
				return err
			}
			id := fmt.Sprintf("%s:%s:%d", sh.Session, sh.ToolUse, i+1)
			if len(open) == 1 {
				id = open[0]
			} else if err := s.insertAsk(ctx, tx, Ask{ID: id, Session: sh.Session, Question: raw}, originShown, text, shape); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, "INSERT INTO asks_shown (session,tool_use,text_sha,ask,at) VALUES (?,?,?,?,?)",
				sh.Session, sh.ToolUse, textDigest(text), id, s.clock.Now().Unix()); err != nil {
				return err
			}
		}
		return nil
	})
}

// GiveAnswers writes the answer records of a shown selector call, and the
// approval of each ask whose approving option was chosen. It writes all of
// them or none.
func (s *Store) GiveAnswers(ctx context.Context, g Given) ([]AnswerRecord, error) {
	if g.Agent != "" || g.ToolUse == "" {
		return nil, ErrNotGiven
	}
	questions := make([]string, 0, len(g.Answers))
	for q := range g.Answers {
		questions = append(questions, q)
	}
	slices.Sort(questions)
	var out []AnswerRecord
	err := s.write(ctx, func(tx *sql.Tx) error {
		out = nil
		in, err := memberOf(ctx, tx, g.Session)
		if err != nil {
			return err
		}
		if !in.live() || !in.attended {
			return ErrNotGiven
		}
		for _, q := range questions {
			r, err := s.giveAnswer(ctx, tx, g, q)
			if err != nil {
				return err
			}
			out = append(out, r)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return out, nil
}

func (s *Store) giveAnswer(ctx context.Context, tx *sql.Tx, g Given, question string) (AnswerRecord, error) {
	now := s.clock.Now().UTC().Truncate(time.Second)
	r := AnswerRecord{GivenIn: g.Session, Words: redact.Text(g.Answers[question]), Text: textDigest(question), At: now}
	var state string
	var prompt, act, target, commit, sent, yes, scope sql.NullString
	var expires sql.NullInt64
	err := tx.QueryRowContext(ctx, `SELECT a.id, a.session, a.state, a.prompt, a.act, a.target, a.commit_sha, a.sends_sha, a.yes, a.scope, a.expires
		FROM asks_shown w JOIN asks a ON a.id=w.ask WHERE w.session=? AND w.tool_use=? AND w.text_sha=?`, g.Session, g.ToolUse, r.Text).
		Scan(&r.Ask, &r.Session, &state, &prompt, &act, &target, &commit, &sent, &yes, &scope, &expires)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		return r, ErrNotGiven
	case err != nil:
		return r, err
	case state != "open":
		return r, fmt.Errorf("%w: the ask %s", ErrAnswered, r.Ask)
	}
	r.ID = "answer:" + r.Ask
	// The selector itself returns the answer to a session that asked there.
	delivered := sql.NullInt64{Int64: now.Unix(), Valid: r.Session == g.Session}
	if _, err := tx.ExecContext(ctx, `INSERT INTO answers (id,ask,session,given_in,words,text_sha,delivered,at) VALUES (?,?,?,?,?,?,?,?)`,
		r.ID, r.Ask, r.Session, r.GivenIn, r.Words, r.Text, delivered, now.Unix()); err != nil {
		return r, err
	}
	if _, err := tx.ExecContext(ctx, "UPDATE asks SET state='answered' WHERE id=?", r.Ask); err != nil {
		return r, err
	}
	if prompt.Valid {
		if err := s.answerPrompt(ctx, tx, prompt.String); err != nil {
			return r, err
		}
	}
	if !act.Valid || g.Answers[question] != yes.String {
		return r, s.queueAnswer(ctx, tx, r, question, prompt.Valid)
	}
	r.Approval = ApprovalID(r.Ask)
	_, err = tx.ExecContext(ctx, `INSERT INTO approvals (id,act,target,commit_sha,words,source,scope,expires,at,text_sha,ask)
		VALUES (?,?,?,?,?,?,?,?,?,nullif(?,''),?)`, r.Approval, act, target, commit, r.Words, g.Session, scope, expires, now.Unix(), sent.String, r.Ask)
	if err != nil {
		return r, err
	}
	return r, s.queueAnswer(ctx, tx, r, question, prompt.Valid)
}

// queueAnswer puts an answer into the inbox of the session that asked, unless
// its own selector or prompt already takes it there.
func (s *Store) queueAnswer(ctx context.Context, tx *sql.Tx, r AnswerRecord, question string, prompted bool) error {
	if prompted || r.Session == r.GivenIn {
		return nil
	}
	by, err := memberOf(ctx, tx, r.Session)
	if err != nil {
		return err
	}
	program := ""
	if by != nil {
		program = by.program
	}
	body := fmt.Sprintf("The operator answered %q: %q.", redact.Text(question), r.Words)
	if r.Approval != "" {
		body += " Approval record: " + r.Approval
	}
	return s.insertItem(ctx, tx, Item{ID: r.ID, Kind: KindAnswer, Program: program, Source: "core", Owner: SessionOwner(r.Session),
		Body: body, At: r.At, Refers: r.Ask})
}

const answerColumns = "id, ask, session, given_in, words, text_sha, at"

func scanAnswer(sc interface{ Scan(...any) error }, more ...any) (AnswerRecord, error) {
	var r AnswerRecord
	var at int64
	err := sc.Scan(append([]any{&r.ID, &r.Ask, &r.Session, &r.GivenIn, &r.Words, &r.Text, &at}, more...)...)
	r.At = time.Unix(at, 0).UTC()
	return r, err
}

// PendingAnswers are the answers a session asked for and has not been given.
func (s *Store) PendingAnswers(ctx context.Context, session string) ([]AnswerRecord, error) {
	return s.answers(ctx, "session=? AND delivered IS NULL", session)
}

// AnswersIn are the answers the operator gave in a session, oldest first.
func (s *Store) AnswersIn(ctx context.Context, session string) ([]AnswerRecord, error) {
	return s.answers(ctx, "given_in=?", session)
}

func (s *Store) answers(ctx context.Context, where, session string) ([]AnswerRecord, error) {
	rows, err := s.db.QueryContext(ctx, "SELECT "+answerColumns+" FROM answers WHERE "+where+" ORDER BY at, id", session) //nolint:gosec // G202: each condition is one of this file's own
	if err != nil {
		return nil, busy(err)
	}
	defer rows.Close()
	var out []AnswerRecord
	for rows.Next() {
		r, err := scanAnswer(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// DeliverAnswer marks an answer delivered to the session that asked, its inbox
// item with it, and returns it for that delivery.
func (s *Store) DeliverAnswer(ctx context.Context, id, to string) (AnswerRecord, error) {
	var out AnswerRecord
	err := s.write(ctx, func(tx *sql.Tx) error {
		var delivered sql.NullInt64
		r, err := scanAnswer(tx.QueryRowContext(ctx, "SELECT "+answerColumns+", delivered FROM answers WHERE id=?", id), &delivered)
		switch {
		case errors.Is(err, sql.ErrNoRows):
			return fmt.Errorf("store: no answer %q to deliver", id)
		case err != nil:
			return err
		case r.Session != to:
			return fmt.Errorf("%w: %s was asked by %s", ErrNotAsking, id, r.Session)
		case delivered.Valid:
			return fmt.Errorf("%w: %s", ErrDelivered, id)
		}
		out = r
		now := s.clock.Now().Unix()
		if _, err := tx.ExecContext(ctx, "UPDATE answers SET delivered=? WHERE id=?", now, id); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `UPDATE inbox_items SET state='delivered', attempts=attempts+1, delivered=?, delivered_to=?
			WHERE id=? AND state='queued'`, now, to, id)
		return err
	})
	if err != nil {
		return AnswerRecord{}, err
	}
	return out, nil
}
