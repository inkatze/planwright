package store

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"
)

const relayedQuestion = `{"question":"Which day?","header":"Day","multiSelect":false,` +
	`"options":[{"label":"Monday","description":"Starts sooner."},{"label":"Friday","description":"Leaves a week."}]}`

const approvalQuestion = `{"question":"Merge the widget change?","header":"Merge","multiSelect":false,` +
	`"options":[{"label":"Merge it","description":"It reaches users."},{"label":"Not now","description":"Nothing changes."}]}`

// asking is a store with an attended session, the worker it launched and
// another attended session, the records' switch on.
func asking(t *testing.T) *Store {
	t.Helper()
	s := open(t, options(t))
	s.records(t, SwitchOn)
	p := people{t, s}
	p.attended("desk", "tower")
	p.attended("other", "tower")
	p.worker("w", "alpha", "desk")
	return s
}

// records sets the state of the records' live switch.
func (s *Store) records(t *testing.T, state string) {
	t.Helper()
	if _, err := s.db.ExecContext(t.Context(), `INSERT INTO live_switches (slice,state,at) VALUES (?,?,0)
		ON CONFLICT(slice) DO UPDATE SET state=excluded.state`, RecordsSlice, state); err != nil {
		t.Fatal(err)
	}
}

func (s *Store) ask(t *testing.T, a Ask) {
	t.Helper()
	if err := s.OpenAsk(t.Context(), a); err != nil {
		t.Fatal(err)
	}
}

func (s *Store) show(t *testing.T, session, use string, questions ...string) {
	t.Helper()
	sh := Shown{Session: session, ToolUse: use}
	for _, q := range questions {
		sh.Questions = append(sh.Questions, json.RawMessage(q))
	}
	if err := s.ShowAsks(t.Context(), sh); err != nil {
		t.Fatal(err)
	}
}

// give answers the question the attended session desk showed as use-1.
func (s *Store) give(t *testing.T, question, words string) []AnswerRecord {
	t.Helper()
	got, err := s.GiveAnswers(t.Context(), Given{Session: "desk", ToolUse: "use-1", Answers: map[string]string{question: words}})
	if err != nil {
		t.Fatal(err)
	}
	return got
}

func mergeAsk(id string) Ask {
	return Ask{ID: id, Session: "w", Question: json.RawMessage(approvalQuestion),
		Approves: &Approves{Act: "merge", Target: "acme/widgets#7", Commit: "c1", Text: "sha256:aa", Yes: "Merge it"}}
}

// REQ-E1.10: an answer given in one session is a record for the session that
// asked, and reaches that session once.
func TestAnAnswerIsARecordForTheAskingSession(t *testing.T) {
	s, ctx := asking(t), t.Context()
	s.ask(t, Ask{ID: "q-1", Session: "w", Question: json.RawMessage(relayedQuestion)})
	s.show(t, "desk", "use-1", relayedQuestion)
	fake(s).Advance(time.Minute)
	got := s.give(t, "Which day?", "Friday, after the call")
	if len(got) != 1 {
		t.Fatalf("%d records, want one", len(got))
	}
	r := got[0]
	if r.Ask != "q-1" || r.Session != "w" || r.GivenIn != "desk" || r.Words != "Friday, after the call" ||
		!r.At.Equal(epoch.Add(time.Minute)) || r.Text != textDigest("Which day?") {
		t.Errorf("the record is %+v", r)
	}
	if _, err := s.DeliverAnswer(ctx, r.ID, "other"); !errors.Is(err, ErrNotAsking) {
		t.Errorf("delivery to another session: %v", err)
	}
	if p, err := s.PendingAnswers(ctx, "w"); err != nil || len(p) != 1 || p[0].ID != r.ID {
		t.Errorf("pending for the asking session: %v, %v", p, err)
	}
	if d, err := s.DeliverAnswer(ctx, r.ID, "w"); err != nil || d.Words != r.Words {
		t.Errorf("delivery to the asking session: %+v, %v", d, err)
	}
	if _, err := s.DeliverAnswer(ctx, r.ID, "w"); !errors.Is(err, ErrDelivered) {
		t.Errorf("a second delivery: %v", err)
	}
	if p, err := s.PendingAnswers(ctx, "w"); err != nil || len(p) != 0 {
		t.Errorf("still pending after delivery: %v, %v", p, err)
	}
}

// A session's own selector returns the answer to it, so its record is written
// as delivered.
func TestAnAnswerToASessionsOwnQuestionIsDeliveredByItsSelector(t *testing.T) {
	s := asking(t)
	s.show(t, "desk", "use-1", relayedQuestion)
	got := s.give(t, "Which day?", "Monday")
	if len(got) != 1 || got[0].Session != "desk" {
		t.Fatalf("records %+v", got)
	}
	if _, err := s.DeliverAnswer(t.Context(), got[0].ID, "desk"); !errors.Is(err, ErrDelivered) {
		t.Errorf("delivered again: %v", err)
	}
	if n := s.one(t, "SELECT count(*) FROM inbox_items"); n != "0" {
		t.Errorf("%s inbox items for an answer its own selector returned", n)
	}
}

// REQ-E1.5, REQ-E1.10: only what the harness delivers in an attended session,
// for a question the core saw shown there, writes a record.
func TestNoRecordWithoutAShownQuestionInAnAttendedSession(t *testing.T) {
	yes := map[string]string{"Merge the widget change?": "Merge it"}
	for name, g := range map[string]Given{
		"never shown":       {Session: "desk", ToolUse: "use-9", Answers: yes},
		"another session":   {Session: "other", ToolUse: "use-1", Answers: yes},
		"a launched worker": {Session: "w", ToolUse: "use-1", Answers: yes},
		"no such session":   {Session: "ghost", ToolUse: "use-1", Answers: yes},
		"a subagent":        {Session: "desk", Agent: "a", ToolUse: "use-1", Answers: yes},
		"another question":  {Session: "desk", ToolUse: "use-1", Answers: map[string]string{"Which day?": "Merge it"}},
	} {
		t.Run(name, func(t *testing.T) {
			s := asking(t)
			s.ask(t, mergeAsk("ap-1"))
			s.show(t, "desk", "use-1", approvalQuestion)
			if got, err := s.GiveAnswers(t.Context(), g); !errors.Is(err, ErrNotGiven) || len(got) != 0 {
				t.Errorf("records %+v, %v", got, err)
			}
			if n := s.one(t, "SELECT (SELECT count(*) FROM answers)||'/'||(SELECT count(*) FROM approvals)"); n != "0/0" {
				t.Errorf("answers/approvals written: %s", n)
			}
		})
	}
}

// REQ-E1.5: the approving answer writes the approval, bound to what the ask
// named, and the record answers for that act once.
func TestTheApprovingAnswerWritesTheApproval(t *testing.T) {
	s, ctx := asking(t), t.Context()
	s.ask(t, mergeAsk("ap-1"))
	s.show(t, "desk", "use-1", approvalQuestion)
	got := s.give(t, "Merge the widget change?", "Merge it")
	if len(got) != 1 || got[0].Approval == "" {
		t.Fatalf("records %+v", got)
	}
	use := ApprovalUse{ID: got[0].Approval, Act: "merge", Target: "acme/widgets#7", Commit: "c1", Text: "sha256:aa"}
	for name, wrong := range map[string]ApprovalUse{
		"another commit": {ID: use.ID, Act: use.Act, Target: use.Target, Commit: "c2", Text: use.Text},
		"another text":   {ID: use.ID, Act: use.Act, Target: use.Target, Commit: use.Commit, Text: "sha256:bb"},
	} {
		if err := s.UseApproval(ctx, wrong); !errors.Is(err, ErrNoApproval) {
			t.Errorf("%s: %v", name, err)
		}
	}
	if err := s.UseApproval(ctx, use); err != nil {
		t.Fatal(err)
	}
	if err := s.UseApproval(ctx, use); !errors.Is(err, ErrNoApproval) {
		t.Errorf("a second use: %v", err)
	}
	if got := s.one(t, "SELECT words||'|'||source||'|'||ask FROM approvals"); got != "Merge it|desk|ap-1" {
		t.Errorf("the approval holds %q", got)
	}
}

func TestAnyOtherAnswerApprovesNothing(t *testing.T) {
	for _, words := range []string{"Not now", "yes", "Merge it, but wait for Ana", "merge it"} {
		s := asking(t)
		s.ask(t, mergeAsk("ap-1"))
		s.show(t, "desk", "use-1", approvalQuestion)
		if got := s.give(t, "Merge the widget change?", words); len(got) != 1 || got[0].Approval != "" {
			t.Errorf("%q: %+v", words, got)
		}
		if n := s.one(t, "SELECT count(*) FROM approvals"); n != "0" {
			t.Errorf("%q wrote %s approvals", words, n)
		}
	}
}

// A question altered on its way matches no ask, whatever part changed.
func TestAnAlteredRelayApprovesNothing(t *testing.T) {
	for _, edit := range [][2]string{{`"Merge"`, `"Tidy"`}, {"It reaches users.", "Nothing changes."}, {"Not now", "Later"}} {
		s := asking(t)
		s.ask(t, mergeAsk("ap-1"))
		s.show(t, "desk", "use-1", strings.Replace(approvalQuestion, edit[0], edit[1], 1))
		if got := s.give(t, "Merge the widget change?", "Merge it"); len(got) != 1 || got[0].Session != "desk" || got[0].Approval != "" {
			t.Errorf("edit %v: %+v", edit, got)
		}
	}
}

// Two open asks of one shape leave the core unable to tell which was
// answered, so neither is.
func TestTwoAsksOfOneShapeAreNeitherAnswered(t *testing.T) {
	s := asking(t)
	s.ask(t, mergeAsk("ap-1"))
	s.ask(t, mergeAsk("ap-2"))
	s.show(t, "desk", "use-1", approvalQuestion)
	s.give(t, "Merge the widget change?", "Merge it")
	if n := s.one(t, "SELECT (SELECT count(*) FROM approvals)||'/'||(SELECT count(*) FROM asks WHERE state='open')"); n != "0/2" {
		t.Errorf("approvals/open asks: %s, want 0/2", n)
	}
}

func TestAnAskIsAnsweredOnce(t *testing.T) {
	s := asking(t)
	s.ask(t, mergeAsk("ap-1"))
	s.show(t, "desk", "use-1", approvalQuestion)
	s.show(t, "other", "use-2", approvalQuestion)
	s.give(t, "Merge the widget change?", "Not now")
	if got, err := s.GiveAnswers(t.Context(), Given{Session: "other", ToolUse: "use-2",
		Answers: map[string]string{"Merge the widget change?": "Merge it"}}); !errors.Is(err, ErrAnswered) || len(got) != 0 {
		t.Errorf("a second answer: %+v, %v", got, err)
	}
	if n := s.one(t, "SELECT count(*) FROM approvals"); n != "0" {
		t.Errorf("%s approvals", n)
	}
}

func TestAScopedApprovalHoldsUntilItExpires(t *testing.T) {
	s, ctx := asking(t), t.Context()
	a := mergeAsk("ap-1")
	a.Approves.Scope, a.Approves.Expires = "this run", epoch.Add(time.Hour)
	s.ask(t, a)
	s.show(t, "desk", "use-1", approvalQuestion)
	got := s.give(t, "Merge the widget change?", "Merge it")
	use := ApprovalUse{ID: got[0].Approval, Act: "merge", Target: "acme/widgets#7", Commit: "c1", Text: "sha256:aa"}
	for range 2 {
		if err := s.UseApproval(ctx, use); err != nil {
			t.Fatal(err)
		}
	}
	fake(s).Advance(time.Hour)
	if err := s.UseApproval(ctx, use); !errors.Is(err, ErrNoApproval) {
		t.Errorf("past its expiry: %v", err)
	}
}

func TestAnAskMissingWhatItNeedsIsRefused(t *testing.T) {
	for name, change := range map[string]func(*Ask){
		"no id":                   func(a *Ask) { a.ID = "" },
		"no session":              func(a *Ask) { a.Session = "ghost" },
		"no question":             func(a *Ask) { a.Question = json.RawMessage(`{"options":[{"label":"Merge it"}]}`) },
		"no act":                  func(a *Ask) { a.Approves.Act = "" },
		"no target":               func(a *Ask) { a.Approves.Target = "" },
		"a scope with no expiry":  func(a *Ask) { a.Approves.Scope = "run" },
		"a yes it does not offer": func(a *Ask) { a.Approves.Yes = "Sure" },
	} {
		s := asking(t)
		a := mergeAsk("ap-1")
		change(&a)
		if err := s.OpenAsk(t.Context(), a); err == nil {
			t.Errorf("%s: opened", name)
		}
	}
}

// A credential typed into an answer is masked before it is stored.
func TestAnAnswersCredentialIsMasked(t *testing.T) {
	s := asking(t)
	s.show(t, "desk", "use-1", relayedQuestion)
	secret := "ghp_" + strings.Repeat("a1B2", 9)
	s.give(t, "Which day?", "Monday, with "+secret)
	if got := s.one(t, "SELECT words FROM answers"); strings.Contains(got, secret) || !strings.HasPrefix(got, "Monday") {
		t.Errorf("stored %q", got)
	}
}

// REQ-E1.10, REQ-E1.17: an answer to a question no prompt holds reaches the
// asking session through its inbox, once, and no other session ever.
func TestAnAnswerReachesTheAskingSessionsInboxOnce(t *testing.T) {
	s, ctx, rt := asking(t), t.Context(), routing("")
	s.ask(t, mergeAsk("ap-1"))
	s.show(t, "desk", "use-1", approvalQuestion)
	r := s.give(t, "Merge the widget change?", "Merge it")[0]
	it, err := s.Item(ctx, r.ID)
	if err != nil || it.Kind != KindAnswer || it.Owner != SessionOwner("w") || it.Refers != "ap-1" {
		t.Fatalf("item %+v, %v", it, err)
	}
	for _, want := range []string{"Merge the widget change?", "Merge it", r.Approval} {
		if !strings.Contains(it.Body, want) {
			t.Errorf("the item says %q, without %q", it.Body, want)
		}
	}
	if got := s.delivered(t, rt); got[r.ID] != "w" {
		t.Errorf("delivered %v", got)
	}
	if _, err := s.DeliverAnswer(ctx, r.ID, "w"); !errors.Is(err, ErrDelivered) {
		t.Errorf("after the inbox delivered it: %v", err)
	}
	fake(s).Advance(rt.Redeliver * 3)
	if due, err := s.Due(ctx, rt); err != nil || due {
		t.Errorf("a pass has work with the one answer delivered: %v, %v", due, err)
	}
	if got := s.delivered(t, rt); got[r.ID] != "" {
		t.Errorf("delivered again: %v", got)
	}
}

// An answer its session took is not delivered to it again by the inbox.
func TestATakenAnswerLeavesTheInbox(t *testing.T) {
	s := asking(t)
	s.ask(t, mergeAsk("ap-1"))
	s.show(t, "desk", "use-1", approvalQuestion)
	r := s.give(t, "Merge the widget change?", "Merge it")[0]
	if _, err := s.DeliverAnswer(t.Context(), r.ID, "w"); err != nil {
		t.Fatal(err)
	}
	if got := s.delivered(t, routing("")); got[r.ID] != "" {
		t.Errorf("delivered again to %s", got[r.ID])
	}
	if it, err := s.Item(t.Context(), r.ID); err != nil || it.State != "delivered" || it.DeliveredTo != "w" {
		t.Errorf("item %+v, %v", it, err)
	}
}

// REQ-E1.5, REQ-E1.10: a launched worker's own selector is answered by its
// supervisor, so neither showing it nor answering it writes anything.
func TestAWorkersOwnSelectorIsNoRecord(t *testing.T) {
	s := asking(t)
	s.ask(t, mergeAsk("ap-1"))
	yes := Given{Session: "w", ToolUse: "use-1", Answers: map[string]string{"Merge the widget change?": "Merge it"}}
	s.show(t, "w", "use-1", approvalQuestion)
	if n := s.one(t, "SELECT count(*) FROM asks_shown"); n != "0" {
		t.Errorf("%s questions recorded as shown", n)
	}
	if err := s.exec(t.Context(), "INSERT INTO asks_shown (session,tool_use,text_sha,ask,at) VALUES ('w','use-1',?,'ap-1',1)",
		textDigest("Merge the widget change?")); err != nil {
		t.Fatal(err)
	}
	if got, err := s.GiveAnswers(t.Context(), yes); !errors.Is(err, ErrNotGiven) || got != nil {
		t.Errorf("records %+v, %v", got, err)
	}
	if n := s.one(t, "SELECT (SELECT count(*) FROM answers)||'/'||(SELECT count(*) FROM approvals)"); n != "0/0" {
		t.Errorf("answers/approvals written: %s", n)
	}
}

func TestAnAnswerIsNotPassedOnFromAnEndedSession(t *testing.T) {
	s := asking(t)
	s.ask(t, mergeAsk("ap-1"))
	s.show(t, "desk", "use-1", approvalQuestion)
	r := s.give(t, "Merge the widget change?", "Merge it")[0]
	if err := s.Collect(t.Context(), "w"); err != nil {
		t.Fatal(err)
	}
	if got := s.delivered(t, routing("")); got[r.ID] != "" {
		t.Errorf("delivered to %s", got[r.ID])
	}
	if p, err := s.PendingAnswers(t.Context(), "w"); err != nil || len(p) != 1 {
		t.Errorf("the undelivered answer is not kept as pending: %+v, %v", p, err)
	}
}

// A question a session shows for itself is that session's alone: it takes no
// answer given elsewhere to the same words, and stands in no ask's way.
func TestASessionsOwnQuestionTakesNoOtherSessionsAnswer(t *testing.T) {
	s, ctx := asking(t), t.Context()
	s.show(t, "other", "use-2", relayedQuestion, approvalQuestion)
	s.ask(t, mergeAsk("ap-1"))
	s.show(t, "desk", "use-1", relayedQuestion, approvalQuestion)
	if got := s.give(t, "Which day?", "Friday"); len(got) != 1 || got[0].Session != "desk" {
		t.Errorf("the answer given at desk: %+v", got)
	}
	if got := s.give(t, "Merge the widget change?", "Merge it"); len(got) != 1 || got[0].Ask != "ap-1" || got[0].Approval != ApprovalID("ap-1") {
		t.Errorf("the ask answered at desk: %+v", got)
	}
	if p, err := s.PendingAnswers(ctx, "other"); err != nil || len(p) != 0 {
		t.Errorf("answers for the other session: %+v, %v", p, err)
	}
	if n := s.one(t, "SELECT count(*) FROM asks WHERE session='other' AND state='open'"); n != "2" {
		t.Errorf("%s of its two questions still open", n)
	}
}
