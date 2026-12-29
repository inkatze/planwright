package store

import (
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"
)

var ledgerOf = Ledger{Mode: LedgerLive, MaxChars: 600, PerMessage: 3, Overdue: 24 * time.Hour}

// desk is a store with a mission control the operator types into and the
// worker it launched.
func desk(t *testing.T) *Store {
	t.Helper()
	s := open(t, options(t))
	p := people{t, s}
	p.attended("mc", "mission-control")
	p.worker("w", "alpha", "mc")
	return s
}

func (s *Store) types(t *testing.T, session, words string) Row {
	t.Helper()
	r, err := s.Capture(t.Context(), routing("hub"), ledgerOf, Arrival{Session: session, Sender: Operator, Kind: FromOperator, Words: words})
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func (s *Store) shows(t *testing.T, session string) []string {
	t.Helper()
	its, err := s.ShowOutcomes(t.Context(), routing("hub"), ledgerOf, session)
	if err != nil {
		t.Fatal(err)
	}
	var out []string
	for _, it := range its {
		out = append(out, it.Body)
	}
	return out
}

func (s *Store) request(t *testing.T, id string) Row {
	t.Helper()
	r, err := s.Request(t.Context(), id)
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func done(ask, by string) Outcome {
	return Outcome{Ask: ask, By: by, Text: "The page shows it.", Evidence: Evidence{Kind: "artifact", Ref: "/p/shot.md", Found: "sha256:1"}}
}

func (s *Store) closes(t *testing.T, o Outcome) error {
	t.Helper()
	return s.CloseAsk(t.Context(), routing("hub"), ledgerOf, o)
}

// REQ-E1.19: a message is stored whole with its time, only the values that
// must not be kept masked, in a mission control and in a worker alike.
func TestAMessageIsStoredWholeAndMasked(t *testing.T) {
	s := desk(t)
	long := strings.Repeat("whole words. ", 400)
	for _, session := range []string{"mc", "w"} {
		fake(s).Advance(time.Minute)
		r := s.types(t, session, long+"ana@example.com, 999 123 4567")
		if got := s.request(t, r.ID); got.Words != long+"[email], [phone]" || got.Session != session || !got.At.Equal(s.clock.Now()) ||
			got.State != "open" || got.Program != "alpha" {
			t.Errorf("%s: stored %d bytes as %s at %s", session, len(got.Words), got.State, got.At)
		}
	}
	if _, err := s.Capture(t.Context(), routing(""), ledgerOf, Arrival{Session: "nobody", Sender: Operator, Kind: FromOperator, Words: "x"}); err == nil {
		t.Error("a session with no row took a message")
	}
}

// REQ-E1.19: an ask closes only once the operator has seen its outcome, and
// has seen it once they speak there after it was shown.
func TestAnAskClosesOnceItsOutcomeIsSeen(t *testing.T) {
	s := desk(t)
	r := s.types(t, "mc", "Show the total on the page.")
	if err := s.closes(t, done(r.ID, "mc")); err != nil {
		t.Fatal(err)
	}
	s.types(t, "mc", "ok") // before the item is shown
	if got := s.request(t, r.ID); got.State != "open" {
		t.Error("a message before the item was shown closed the ask")
	}
	got := s.shows(t, "mc")
	if len(got) != 1 || !strings.Contains(got[0], "Show the total on the page.") || !strings.Contains(got[0], "The page shows it.") ||
		!strings.Contains(got[0], "/p/shot.md") || len(got[0]) > ledgerOf.MaxChars {
		t.Fatalf("shown %q", got)
	}
	if again := s.shows(t, "mc"); len(again) != 0 {
		t.Errorf("shown twice: %q", again)
	}
	s.types(t, "w", "typed elsewhere")
	if got := s.request(t, r.ID); got.State != "open" {
		t.Error("a message in another session closed the ask")
	}
	s.types(t, "mc", "thanks")
	if got := s.request(t, r.ID); got.State != "closed" || got.Nature != "ask" {
		t.Errorf("after the outcome was seen the ask is %s", got.State)
	}
}

// REQ-E1.19: what a close is refused on.
func TestACloseIsRefusedWithoutItsEvidence(t *testing.T) {
	s := desk(t)
	r := s.types(t, "mc", "Fix the total.")
	for name, change := range map[string]func(*Outcome){
		"no evidence":               func(o *Outcome) { o.Evidence = Evidence{} },
		"a word":                    func(o *Outcome) { o.Evidence = Evidence{Kind: "word", Ref: "w", Found: "done"} },
		"evidence not read":         func(o *Outcome) { o.Evidence.Found = "" },
		"something seen, no image":  func(o *Outcome) { o.Visible = true },
		"a problem with no fix":     func(o *Outcome) { o.Problem = true },
		"no outcome":                func(o *Outcome) { o.Text = " " },
		"an outcome past the bound": func(o *Outcome) { o.Text = strings.Repeat("x", 600) },
		"another session":           func(o *Outcome) { o.By = "w" },
		"no such ask":               func(o *Outcome) { o.Ask = "req-99" },
	} {
		o := done(r.ID, "mc")
		change(&o)
		if err := s.closes(t, o); err == nil {
			t.Errorf("%s: the close was taken", name)
		}
	}
	if n := s.one(t, "SELECT count(*) FROM evidence"); n != "0" {
		t.Errorf("%s evidence rows after refusals only", n)
	}
	o := done(r.ID, "mc")
	o.Visible, o.Evidence.Image, o.Problem, o.Fix = true, "/p/shot.png", true, "pull:acme/widgets#7"
	if err := s.closes(t, o); err != nil {
		t.Error(err)
	}
	if err := s.closes(t, o); err == nil {
		t.Error("an ask whose outcome waits took a second one")
	}
}

// REQ-E1.19: a message holding several asks closes when each has, and one too
// long to show is not closed whole.
func TestEachAskOfAMessageClosesOnItsOwn(t *testing.T) {
	s, ctx := desk(t), t.Context()
	filler := strings.Repeat("Some background. ", 60)
	r := s.types(t, "mc", filler+"Move the button. "+filler+"Rename the page.")
	if err := s.closes(t, done(r.ID, "mc")); !errors.Is(err, ErrTooLong) {
		t.Errorf("a message past the bound closed whole: %v", err)
	}
	if _, err := s.RecordAsks(ctx, routing("hub"), r.ID, "mc", []string{"Move the button.", "Paint it red."}); err == nil {
		t.Error("a span the message does not hold was taken")
	}
	asks, err := s.RecordAsks(ctx, routing("hub"), r.ID, "mc", []string{"Move the button.", "Rename the page."})
	if err != nil || len(asks) != 2 {
		t.Fatalf("asks %v, %v", asks, err)
	}
	if err := s.closes(t, done(r.ID, "mc")); err == nil {
		t.Error("a message with asks recorded closed whole")
	}
	for i, a := range asks {
		if err := s.closes(t, done(a, "mc")); err != nil {
			t.Fatal(err)
		}
		if got := s.shows(t, "mc"); len(got) != 1 {
			t.Errorf("ask %d: shown %q", i, got)
		}
		s.types(t, "mc", "seen")
		if got, want := s.request(t, r.ID).State, []string{"open", "closed"}[i]; got != want {
			t.Errorf("after %d asks the message is %s, want %s", i+1, got, want)
		}
		// The message that marked it seen is no part of the next close.
		s.sorted(t, "mc")
	}
}

// sorted marks every message in a session an ask of its own.
func (s *Store) sorted(t *testing.T, session string) {
	t.Helper()
	rs, err := s.Unsorted(t.Context(), session)
	if err != nil {
		t.Fatal(err)
	}
	for _, r := range rs {
		if err := s.MarkOwn(t.Context(), routing("hub"), r, session); err != nil {
			t.Fatal(err)
		}
	}
}

// REQ-E1.19: a later message in the session is sorted before the work it may
// correct is called done.
func TestACloseWaitsForLaterMessagesToBeSorted(t *testing.T) {
	for name, sort := range map[string]func(*Store, string, string) error{
		"attached": func(s *Store, m, to string) error { return s.Attach(t.Context(), routing("hub"), m, to, "mc") },
		"closed": func(s *Store, m, _ string) error {
			return s.CloseNothing(t.Context(), routing("hub"), m, "mc", "thanks only")
		},
		"its own": func(s *Store, m, _ string) error { return s.MarkOwn(t.Context(), routing("hub"), m, "mc") },
	} {
		t.Run(name, func(t *testing.T) {
			s := desk(t)
			s.types(t, "mc", "An earlier message.")
			r := s.types(t, "mc", "Move the button.")
			later := s.types(t, "mc", "To the left, I mean.")
			if err := s.closes(t, done(r.ID, "mc")); !errors.Is(err, ErrUnsorted) || !strings.Contains(err.Error(), later.ID) {
				t.Fatalf("closed over an unsorted message: %v", err)
			}
			if err := sort(s, later.ID, r.ID); err != nil {
				t.Fatal(err)
			}
			if err := s.closes(t, done(r.ID, "mc")); err != nil {
				t.Error(err)
			}
			s.types(t, "mc", "After the call.")
			if len(s.shows(t, "mc")) != 1 {
				t.Error("a message after the call held the outcome")
			}
		})
	}
}

// REQ-E1.19: no more outcomes than the setting between two messages.
func TestOutcomesAreShownAFewAtATime(t *testing.T) {
	s := desk(t)
	var ids []string
	for range 5 {
		ids = append(ids, s.types(t, "mc", "One more.").ID)
	}
	s.sorted(t, "mc")
	for _, id := range ids {
		if err := s.closes(t, done(id, "mc")); err != nil {
			t.Fatal(err)
		}
	}
	if got := s.shows(t, "mc"); len(got) != 3 {
		t.Fatalf("%d shown, want 3", len(got))
	}
	s.types(t, "mc", "ok")
	if n := s.one(t, "SELECT count(*) FROM requests WHERE state='closed'"); n != "3" {
		t.Errorf("%s closed, want the three shown", n)
	}
	if got := s.shows(t, "mc"); len(got) != 2 {
		t.Errorf("%d shown after the message, want the other 2", len(got))
	}
}

// REQ-E1.19: a message asking for nothing closes on a reason, a question on
// the reply that answers it; both are one line of the next status.
func TestNothingAndQuestionsCloseWithNoItem(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	turn := func(reply int) {
		t.Helper()
		if err := s.EndTurn(ctx, rt, ledgerOf, "mc", reply, "transcript:1"); err != nil {
			t.Fatal(err)
		}
	}
	thanks := s.types(t, "mc", "thank you")
	if err := s.CloseNothing(ctx, rt, thanks.ID, "mc", " "); err == nil {
		t.Error("closed as nothing with no reason")
	}
	if err := s.CloseNothing(ctx, rt, thanks.ID, "mc", "an acknowledgement"); err != nil {
		t.Fatal(err)
	}
	q := s.types(t, "mc", "Which port is it?")
	if err := s.CloseQuestion(ctx, rt, q.ID, "mc"); err != nil {
		t.Fatal(err)
	}
	turn(100)
	if got := s.request(t, q.ID); got.State != "open" {
		t.Error("the question closed before the operator spoke again")
	}
	next := s.types(t, "mc", "And the host?")
	if got := s.request(t, q.ID); got.State != "closed" || got.Nature != "question" {
		t.Errorf("the question is %s", got.State)
	}
	if got := s.shows(t, "mc"); len(got) != 0 {
		t.Errorf("shown %q", got)
	}
	line, err := s.ClosedLine(ctx, "mc")
	if err != nil || !strings.HasPrefix(line, "2 ") || !strings.Contains(line, "thank you") || !strings.Contains(line, "Which port is it?") {
		t.Errorf("status line %q, %v", line, err)
	}
	if line, _ := s.ClosedLine(ctx, "mc"); line != "" {
		t.Errorf("listed twice: %q", line)
	}
	turn(10)
	turn(10)
	if err := s.CloseQuestion(ctx, rt, next.ID, "mc"); err != nil {
		t.Fatal(err)
	}
	turn(10)
	if got := s.shows(t, "mc"); len(got) != 1 || !strings.Contains(got[0], "And the host?") || !strings.Contains(got[0], "transcript:1") {
		t.Errorf("a late answer is shown as %q", got)
	}
	long := s.types(t, "mc", "Why?")
	if got := s.request(t, next.ID); got.State != "closed" {
		t.Error("the late answer was seen and its question is open")
	}
	if err := s.CloseQuestion(ctx, rt, long.ID, "mc"); err != nil {
		t.Fatal(err)
	}
	turn(ledgerOf.MaxChars + 1)
	if got := s.shows(t, "mc"); len(got) != 1 {
		t.Errorf("an answer past the bound is shown as %q", got)
	}
}

func (s *Store) picks(t *testing.T, question, words string) Row {
	t.Helper()
	var got Row
	for _, rec := range s.give(t, question, words) {
		r, err := s.CaptureSelection(t.Context(), routing("hub"), ledgerOf, rec)
		if err != nil {
			t.Fatal(err)
		}
		got = r
	}
	return got
}

// REQ-E1.19: a selection is one row, with the question and the chosen
// option's whole text; left with no close it is an open ask.
func TestASelectionIsOneRow(t *testing.T) {
	s, ctx := asking(t), t.Context()
	s.ask(t, Ask{ID: "q-1", Session: "w", Question: json.RawMessage(relayedQuestion)})
	s.show(t, "desk", "use-1", relayedQuestion)
	r := s.picks(t, "Which day?", "Friday")
	if r.Kind != FromSelection || r.State != "open" || r.Session != "desk" || !strings.Contains(r.Words, "Which day?") ||
		!strings.Contains(r.Words, "Friday: Leaves a week.") || strings.Contains(r.Words, "Monday") {
		t.Errorf("the row is %+v", r)
	}
	again, err := s.CaptureSelection(ctx, routing("hub"), ledgerOf, AnswerRecord{ID: "answer:q-1"})
	if err != nil || again.ID != r.ID || s.one(t, "SELECT count(*) FROM requests") != "1" {
		t.Errorf("captured again as %s, %v", again.ID, err)
	}
	if err := s.CloseNothing(ctx, routing("hub"), r.ID, "desk", ""); err == nil {
		t.Error("closed as nothing with no reason")
	}
}

// REQ-E1.19: a question withdrawn after it was shown reopens what it
// settled, with no call from a session; one never shown reopens nothing.
func TestAWithdrawnQuestionReopensItsRequest(t *testing.T) {
	s, ctx, rt := asking(t), t.Context(), routing("hub")
	s.ask(t, mergeAsk("ap-1"))
	s.show(t, "desk", "use-1", approvalQuestion)
	r := s.picks(t, "Merge the widget change?", "Merge it")
	if err := s.CloseNothing(ctx, rt, r.ID, "desk", "the approval is on record"); err != nil {
		t.Fatal(err)
	}
	if err := s.WithdrawAsk(ctx, "ap-1", "desk"); err == nil {
		t.Error("another session withdrew the question")
	}
	if err := s.WithdrawAsk(ctx, "ap-1", "w"); err != nil {
		t.Fatal(err)
	}
	if got := s.request(t, r.ID); got.State != "open" {
		t.Error("the request stayed closed")
	}
	if got := s.shows(t, "desk"); len(got) != 1 || !strings.Contains(got[0], "withdrawn") {
		t.Errorf("shown %q", got)
	}
	if err := s.UseApproval(ctx, ApprovalUse{ID: ApprovalID("ap-1"), Act: "merge", Target: "acme/widgets#7", Commit: "c1", Text: "sha256:aa"}); err == nil {
		t.Error("the approval of a withdrawn question still answers")
	}
	s.ask(t, Ask{ID: "q-2", Session: "w", Question: json.RawMessage(relayedQuestion)})
	before := s.one(t, "SELECT count(*) FROM inbox_items WHERE kind='outcome'")
	if err := s.WithdrawAsk(ctx, "q-2", "w"); err != nil {
		t.Fatal(err)
	}
	if n := s.one(t, "SELECT count(*) FROM inbox_items WHERE kind='outcome'"); n != before {
		t.Error("a question never shown brought an item")
	}
}

// REQ-E1.19: in its trial the ledger keeps what arrives and does nothing
// with it.
func TestTheTrialOnlyKeepsArrivals(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("")
	trial := ledgerOf
	trial.Mode = LedgerTrial
	r, err := s.Capture(ctx, rt, trial, Arrival{Session: "w", Sender: Operator, Kind: FromOperator, Words: "Rename it."})
	if err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(72 * time.Hour)
	s.raises(t)
	if n := s.one(t, "SELECT count(*) FROM inbox_items"); n != "0" {
		t.Errorf("%s items in the trial", n)
	}
	if err := s.Retire(ctx, "w"); err != nil {
		t.Errorf("the trial held a retire: %v", err)
	}
	if got := s.request(t, r.ID); !got.Trial {
		t.Error("the row is not marked as the trial's")
	}
}

// REQ-E1.19: an answer the operator was not seen to have before a handover
// is shown again by the successor.
func TestAnAnswerPendingAtAHandoverIsShownAgain(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	q := s.types(t, "mc", "Which port is it?")
	if err := s.CloseQuestion(ctx, rt, q.ID, "mc"); err != nil {
		t.Fatal(err)
	}
	if err := s.EndTurn(ctx, rt, ledgerOf, "mc", 20, "transcript:7"); err != nil {
		t.Fatal(err)
	}
	people{t, s}.attended("next", "mission-control")
	if err := s.Handover(ctx, "mc", "next"); err != nil {
		t.Fatal(err)
	}
	s.types(t, "next", "hello")
	if s.request(t, q.ID).State != "open" {
		t.Error("a message before it was shown again closed it")
	}
	if got := s.shows(t, "next"); len(got) != 1 || !strings.Contains(got[0], "transcript:7") {
		t.Fatalf("shown %q", got)
	}
	s.types(t, "next", "fine")
	if s.request(t, q.ID).State != "closed" {
		t.Error("seen and still open")
	}
}

// openBefore opens o.Dir as the migrations ahead of the one that holds adds
// leave it.
func openBefore(t *testing.T, o Options, adds string) *Store {
	t.Helper()
	at := slices.IndexFunc(migrations, func(m string) bool { return strings.Contains(m, adds) })
	if at < 0 {
		t.Fatalf("no migration holds %q", adds)
	}
	s, err := openWith(t.Context(), o, migrations[:at])
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

// REQ-B1.10: a store with items and their notices keeps both through the
// ledger's migration.
func TestTheLedgersMigrationKeepsTheInbox(t *testing.T) {
	o := options(t)
	s := openBefore(t, o, "CREATE TABLE requests (")
	for _, q := range []string{
		"INSERT INTO inbox_items (id,kind,program,source,owner,state,at,delivered,delivered_to,pushed,refers,body) VALUES ('p1','prompt','alpha','w','operator','delivered',5,6,'mc',7,'x','Which one?')",
		"INSERT INTO inbox_notices (item,tried,at) VALUES ('p1',8,9)",
	} {
		if err := s.exec(t.Context(), q); err != nil {
			t.Fatal(err)
		}
	}
	before, err := s.Item(t.Context(), "p1")
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	s = openFresh(t, o)
	if after, err := s.Item(t.Context(), "p1"); err != nil || after != before {
		t.Errorf("the item is %+v, was %+v, %v", after, before, err)
	}
	if ps := s.pushes(t); len(ps) != 0 {
		t.Errorf("a push already made is owed again: %q", ps)
	}
}

// REQ-B1.10: a store that already has rows keeps each of them, value for
// value, through the ledger's later migrations, whichever it opens at. A
// follow-up from before has no trigger, so it is not due until it is given one.
func TestTheLedgersLaterMigrationsKeepEveryRow(t *testing.T) {
	seeds := []string{
		"INSERT INTO sessions (id,type,program,state,created,updated) VALUES ('w','headless-worker','alpha','live',1,2)",
		"INSERT INTO decisions (id,session,outcome,tier,class,digest,call,log_offset,at) VALUES (7,'w','deny','parser','c','sha256:r','sha256:c',0,3), (8,NULL,'allow','rule',NULL,'sha256:r',NULL,9,4)",
		"INSERT INTO work_products (kind,id,program,text,state,evidence,at) VALUES ('follow-up','f-1','alpha','Look again.','open',NULL,5), ('follow-up','f-2',NULL,'Done.','closed','pull:a/b#1',6), ('request','old','alpha','Asked.','open',NULL,7)",
		"INSERT INTO inbox_items (id,kind,program,source,owner,state,at,body) VALUES ('p1','prompt','alpha','w','operator','queued',5,'Which one?')",
		`INSERT INTO requests (id,program,kind,sender,session,words,text_sha,trial,owner,held,turn,since,at) VALUES
			('req-1','alpha','operator','operator','w','Move it.','sha256:m',0,'session:w',8,1,8,8), ('req-2','alpha','operator','operator','w','And this.','sha256:n',1,'session:w',9,1,9,9)`,
		"INSERT INTO commitments (id,program,request,text,at) VALUES ('c-1','alpha','req-1','Ship it.',10)",
	}
	tables := []string{"sessions", "decisions", "work_products", "inbox_items", "requests", "commitments"}
	for _, adds := range []string{"CREATE TABLE ledger_holds (", "CREATE TABLE opened_over (", "CREATE TABLE briefs ("} {
		t.Run(adds, func(t *testing.T) {
			o, ctx := options(t), t.Context()
			s := openBefore(t, o, adds)
			for _, q := range seeds {
				if err := s.exec(ctx, q); err != nil {
					t.Fatal(err)
				}
			}
			reads, before := map[string]string{}, map[string][]string{}
			rows := func(table string) []string {
				t.Helper()
				got, err := texts(ctx, s.db, reads[table])
				if err != nil || len(got) == 0 {
					t.Fatalf("%s holds %q, %v", table, got, err)
				}
				return got
			}
			for _, table := range tables {
				reads[table] = "SELECT json_array(" + s.one(t, "SELECT group_concat(name) FROM pragma_table_info(?)", table) + ") FROM " + table + " ORDER BY rowid"
				before[table] = rows(table)
			}
			if err := s.Close(); err != nil {
				t.Fatal(err)
			}
			s = openFresh(t, o)
			for _, table := range tables {
				if after := rows(table); !slices.Equal(after, before[table]) {
					t.Errorf("%s holds %q, held %q", table, after, before[table])
				}
			}
			s.falls(t)
			if n := s.one(t, followItems); n != "0" {
				t.Fatalf("%s follow-ups with no trigger were raised", n)
			}
			if err := s.SetTrigger(ctx, "f-1", s.clock.Now().Add(time.Hour), ""); err != nil {
				t.Fatal(err)
			}
			fake(s).Advance(2 * time.Hour)
			s.falls(t)
			if n := s.one(t, followItems); n != "1" {
				t.Errorf("a follow-up given a day raised %s items once it came", n)
			}
		})
	}
}
