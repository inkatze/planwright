package store

import (
	"errors"
	"fmt"
	"maps"
	"slices"
	"strings"
	"testing"
	"time"
)

// served launches a worker for a request.
func (s *Store) served(t *testing.T, id, request string) {
	t.Helper()
	err := s.LaunchSession(t.Context(), Session{ID: id, Type: "headless-worker", Program: "alpha"}, Launch{Launcher: "mc", Serves: "request:" + request})
	if err != nil {
		t.Fatal(err)
	}
}

func (s *Store) raises(t *testing.T) {
	t.Helper()
	if err := s.RaiseRequests(t.Context(), routing("hub"), ledgerOf); err != nil {
		t.Fatal(err)
	}
}

// pushes are the texts of the pushes owed now, each then taken by the seam.
func (s *Store) pushes(t *testing.T) []string {
	t.Helper()
	ps, err := s.Notifications(t.Context(), routing("hub"), 100)
	if err != nil {
		t.Fatal(err)
	}
	var out []string
	for _, p := range ps {
		out = append(out, p.Text)
		if err := s.Notified(t.Context(), p.Item.ID); err != nil {
			t.Fatal(err)
		}
	}
	return out
}

// REQ-E1.19: the list of open requests says what work names each.
func TestTheListSaysWhatWorkNamesARequest(t *testing.T) {
	s := desk(t)
	want := map[string]string{}
	add := func(work string, give func(id string)) {
		r := s.types(t, "mc", work)
		give(r.ID)
		want[r.ID] = work
	}
	relay := func(id string) string {
		it, err := s.Relay(t.Context(), "relay-"+id, "mc", "w", "please look at "+id)
		if err != nil {
			t.Fatal(err)
		}
		return it.ID
	}
	add(WorkNone, func(string) {})
	add(WorkRelayed, func(id string) { relay(id) })
	add(WorkRelayRead, func(id string) {
		if err := s.MarkRead(t.Context(), relay(id), "w"); err != nil {
			t.Fatal(err)
		}
	})
	add(WorkLaunched, func(id string) { s.served(t, "s-1", id) })
	add(WorkRunning, func(id string) {
		s.served(t, "s-2", id)
		if err := s.EndTurn(t.Context(), routing("hub"), ledgerOf, "s-2", 1, "x"); err != nil {
			t.Fatal(err)
		}
	})
	add(WorkPull, func(id string) {
		s.served(t, "s-3", id)
		if err := s.exec(t.Context(), "UPDATE sessions SET pr='acme/widgets#7' WHERE id='s-3'"); err != nil {
			t.Fatal(err)
		}
	})
	open, err := s.OpenRequests(t.Context(), "alpha")
	if err != nil || len(open) != len(want) {
		t.Fatalf("%d open, want %d: %v", len(open), len(want), err)
	}
	for _, o := range open {
		if o.Work != want[o.ID] {
			t.Errorf("%s: work %q, want %q", o.ID, o.Work, want[o.ID])
		}
	}
	// REQ-E1.19: at the timer, those no work has begun on are raised.
	s.raises(t)
	if n := s.one(t, "SELECT count(*) FROM inbox_items WHERE kind='request'"); n != "0" {
		t.Errorf("%s raised before the timer", n)
	}
	fake(s).Advance(timer)
	s.raises(t)
	s.raises(t)
	raised, err := texts(t.Context(), s.db, "SELECT r.words FROM inbox_items i JOIN requests r ON r.id=i.refers WHERE i.kind='request' ORDER BY r.words")
	if err != nil || !slices.Equal(raised, []string{WorkRelayed, WorkLaunched, WorkNone}) {
		t.Errorf("raised %q, %v", raised, err)
	}
	for _, d := range s.delivered(t, routing("hub")) {
		if d != "mc" && d != "w" && !strings.HasPrefix(d, "s-") {
			t.Errorf("delivered to %s", d)
		}
	}
	fake(s).Advance(timer)
	if ps, err := s.Escalate(t.Context(), routing("")); err != nil || len(ps) != 3 {
		t.Errorf("%d pushes past the timer, %v", len(ps), err)
	}
}

// REQ-E1.19: a request open past the window is pushed once whatever its
// work, and while any stays so one push for the program follows each window.
func TestAnOverdueRequestIsPushed(t *testing.T) {
	s := desk(t)
	s.types(t, "mc", "over the weekend")
	fake(s).Advance(time.Hour)
	b := s.types(t, "mc", "somewhat urgent")
	s.served(t, "s-1", b.ID)
	about := func(text string, ps []string) (n int) {
		for _, p := range ps {
			if strings.Contains(p, text) {
				n++
			}
		}
		return n
	}
	fake(s).Advance(23 * time.Hour)
	s.raises(t)
	if ps := s.pushes(t); about("req-1 ", ps) != 1 || about("req-2 ", ps) != 0 {
		t.Fatalf("at the first window: %q", ps)
	}
	fake(s).Advance(time.Hour)
	s.raises(t)
	if ps := s.pushes(t); about("req-2 ", ps) != 1 || about("are open", ps) != 0 {
		t.Fatalf("the second one overdue: %q", ps)
	}
	fake(s).Advance(23 * time.Hour)
	s.raises(t)
	s.raises(t)
	if ps := s.pushes(t); len(ps) != 1 || !strings.Contains(ps[0], "2 requests") || !strings.Contains(ps[0], "req-1") || !strings.Contains(ps[0], "alpha") {
		t.Fatalf("a window later: %q", ps)
	}
	if err := s.CloseNothing(t.Context(), routing("hub"), "req-1", "mc", "taken back"); err != nil {
		t.Fatal(err)
	}
	if err := s.CloseNothing(t.Context(), routing("hub"), "req-2", "mc", "taken back"); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(48 * time.Hour)
	s.raises(t)
	if ps := s.pushes(t); len(ps) != 0 {
		t.Errorf("with none open: %q", ps)
	}
}

// REQ-E1.19: the reminder of a program's overdue requests ends with the last
// of them, before any further turn.
func TestTheLastOverdueRequestEndsTheReminder(t *testing.T) {
	o := options(t)
	s := open(t, o)
	p := people{t, s}
	p.mc("mc", "alpha")
	p.mc("betamc", "beta")
	first, last := s.types(t, "mc", "Rename the page."), s.types(t, "mc", "Drop the old one.")
	s.types(t, "betamc", "Send the list.")
	for range 2 {
		fake(s).Advance(ledgerOf.Overdue)
		s.raises(t)
	}
	s.types(t, "mc", "And one not overdue, which keeps no reminder.")
	reminded := func() (of []string) {
		for _, program := range []string{"alpha", "beta"} {
			r, err := ReadPanel(t.Context(), o.Dir, panelBusy, program)
			if err != nil {
				t.Fatal(err)
			}
			for _, it := range r.Waiting {
				if strings.HasPrefix(it.ID, "overdue-all:") {
					of = append(of, it.Program)
				}
			}
		}
		return of
	}
	for _, c := range []struct {
		close string
		left  []string
	}{{first.ID, []string{"alpha", "beta"}}, {last.ID, []string{"beta"}}} {
		if err := s.CloseNothing(t.Context(), routing("hub"), c.close, "mc", "taken back"); err != nil {
			t.Fatal(err)
		}
		if got := reminded(); !slices.Equal(got, c.left) {
			t.Errorf("with %s closed the reminders are of %q, not %q", c.close, got, c.left)
		}
	}
}

// REQ-E1.19: a missed date is raised and shown, and so is the new one.
func TestAMissedDateIsShown(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	r, other := s.types(t, "mc", "Send the list."), s.types(t, "mc", "Another.")
	day := s.clock.Now().Add(2 * time.Hour)
	if err := s.Commit(ctx, Commitment{ID: "c-0", Program: "alpha", Text: "by noon", Due: day}); err == nil {
		t.Error("a commitment with a date and no request was taken")
	}
	if err := s.Commit(ctx, Commitment{ID: "c-1", Program: "alpha", Request: r.ID, Text: "by noon", Due: day}); err != nil {
		t.Fatal(err)
	}
	if err := s.SetDue(ctx, rt, other.ID, "mc", day); err != nil {
		t.Fatal(err)
	}
	if err := s.CloseNothing(ctx, rt, other.ID, "mc", "taken back"); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(2 * time.Hour)
	s.raises(t)
	s.raises(t)
	if got := s.shows(t, "mc"); len(got) != 1 || !strings.Contains(got[0], r.ID) || !strings.Contains(got[0], "missed") {
		t.Fatalf("shown %q", got)
	}
	raised := "SELECT count(*) FROM inbox_items WHERE kind='request' AND id LIKE 'missed:%' AND state IN ('queued','delivered')"
	if n := s.one(t, raised); n != "1" {
		t.Errorf("%s raised for the date", n)
	}
	s.types(t, "mc", "ok")
	if s.request(t, r.ID).State != "open" || s.one(t, raised) != "1" {
		t.Error("the operator seeing the missed date ended more than its showing")
	}
	next := s.clock.Now().Add(24 * time.Hour)
	if err := s.SetDue(ctx, rt, r.ID, "mc", next); err != nil {
		t.Fatal(err)
	}
	if got := s.shows(t, "mc"); len(got) != 1 || !strings.Contains(got[0], next.Format("2006-01-02")) {
		t.Errorf("the new date is shown as %q", got)
	}
	if n := s.one(t, raised); n != "0" {
		t.Errorf("%s still raised after a new date", n)
	}
}

// REQ-E1.19: a closed request reopens on what changed, and its close is then
// earned again.
func TestAClosedRequestReopens(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	r := s.types(t, "mc", "Show the total.")
	if err := s.closes(t, done(r.ID, "mc")); err != nil {
		t.Fatal(err)
	}
	s.shows(t, "mc")
	s.types(t, "mc", "good")
	if err := s.Reopen(ctx, rt, r.ID, "mc", ""); err == nil {
		t.Error("reopened with nothing named")
	}
	if err := s.Reopen(ctx, rt, r.ID, "mc", "The total was last week's."); err != nil {
		t.Fatal(err)
	}
	if got := s.shows(t, "mc"); len(got) != 1 || !strings.Contains(got[0], "last week's") {
		t.Errorf("shown %q", got)
	}
	s.types(t, "mc", "I see")
	if s.request(t, r.ID).State != "open" {
		t.Error("seeing the change closed the request")
	}
	s.sorted(t)
	if err := s.closes(t, done(r.ID, "mc")); err != nil {
		t.Error(err)
	}
}

// REQ-E1.19: a worker is not retired over a request typed into it, or a
// thread message to it, that nobody has read; one that ends leaves its own
// with its owner.
func TestAWorkersRequestsOutliveIt(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	r := s.types(t, "w", "While you are there, rename it.")
	for range 2 {
		if err := s.Retire(ctx, "w"); !errors.Is(err, ErrUnreadItem) || !strings.Contains(err.Error(), r.ID) {
			t.Fatalf("retired over an open request: %v", err)
		}
	}
	got := s.delivered(t, rt)
	if len(got) != 1 {
		t.Fatalf("delivered %v", got)
	}
	for id, to := range got {
		if to != "mc" {
			t.Errorf("%s went to %s", id, to)
		}
		if err := s.MarkRead(ctx, id, "mc"); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.Retire(ctx, "w"); err != nil {
		t.Error(err)
	}
	s.served(t, "s-1", r.ID)
	later := s.types(t, "mc", "And move it.")
	if err := s.Attach(ctx, rt, later.ID, r.ID, "mc"); err != nil {
		t.Fatal(err)
	}
	if err := s.Retire(ctx, "s-1"); !errors.Is(err, ErrUnreadItem) {
		t.Errorf("retired over an unread thread message: %v", err)
	}
	it, err := s.Item(ctx, "thread:"+later.ID+":s-1")
	if err != nil || !strings.Contains(it.Body, "And move it.") {
		t.Errorf("thread item %q, %v", it.Body, err)
	}
	typed := s.types(t, "s-1", "Also this.")
	if typed.Thread != r.ID {
		t.Errorf("typed into a session launched for %s, it is in thread %q", r.ID, typed.Thread)
	}
	if err := s.Collect(ctx, "s-1"); err != nil {
		t.Fatal(err)
	}
	if n := s.one(t, "SELECT count(*) FROM inbox_items WHERE refers=? AND kind='request' AND owner='role:alpha'", typed.ID); n != "1" {
		t.Errorf("%s items left with the owner of an ended worker", n)
	}
}

// REQ-E1.19: the mission control that takes a retired worker's ask sorts what
// arrives after, and nothing from before.
func TestTheNextHolderOfAnAskClosesIt(t *testing.T) {
	s, ctx := desk(t), t.Context()
	r := s.types(t, "w", "Rename it.")
	s.types(t, "mc", "An unsorted one from before.")
	if err := s.Collect(ctx, "w"); err != nil {
		t.Fatal(err)
	}
	late := s.types(t, "mc", "One after the takeover.")
	if err := s.closes(t, done(r.ID, "w")); !errors.Is(err, ErrNotHolder) {
		t.Errorf("the ended worker closed it: %v", err)
	}
	if err := s.closes(t, done(r.ID, "mc")); !errors.Is(err, ErrUnsorted) || strings.Contains(err.Error(), "req-2") || !strings.Contains(err.Error(), late.ID) {
		t.Fatalf("closed over it: %v", err)
	}
	if err := s.MarkOwn(ctx, routing("hub"), late.ID, "mc"); err != nil {
		t.Fatal(err)
	}
	people{t, s}.attended("next", "mission-control")
	if err := s.Handover(ctx, "mc", "next"); err != nil {
		t.Fatal(err)
	}
	if err := s.closes(t, done(r.ID, "mc")); !errors.Is(err, ErrNotHolder) {
		t.Errorf("the predecessor closed it: %v", err)
	}
	if err := s.closes(t, done(r.ID, "next")); err != nil {
		t.Fatal(err)
	}
	if got := s.shows(t, "next"); len(got) != 1 {
		t.Errorf("the successor shows %q", got)
	}
}

// REQ-E1.19: an outcome not seen at the timer is shown in the next session of
// the owner order, and ends in a push.
func TestAnUnseenOutcomeMovesOn(t *testing.T) {
	s, ctx := desk(t), t.Context()
	if err := s.RegisterSelf(ctx, Session{ID: "hub-mc", Type: "mission-control", Program: "hub"}); err != nil {
		t.Fatal(err)
	}
	people{t, s}.attended("w2", "tower")
	r := s.types(t, "w2", "Rename it.")
	if err := s.closes(t, done(r.ID, "w2")); err != nil {
		t.Fatal(err)
	}
	if len(s.shows(t, "w2")) != 1 || len(s.shows(t, "mc")) != 0 {
		t.Fatal("not shown first where the ask was made alone")
	}
	fake(s).Advance(timer)
	if len(s.shows(t, "mc")) != 1 || len(s.shows(t, "hub-mc")) != 0 {
		t.Error("not shown next in the program's mission control alone")
	}
	fake(s).Advance(timer)
	if got := s.shows(t, "hub-mc"); len(got) != 1 || !strings.Contains(got[0], "Rename it.") {
		t.Errorf("shown at the hub as %q", got)
	}
	fake(s).Advance(timer)
	if ps, err := s.Escalate(ctx, routing("hub")); err != nil || len(ps) != 1 {
		t.Errorf("%d pushes, %v", len(ps), err)
	}
	s.types(t, "hub-mc", "good")
	if s.request(t, r.ID).State != "closed" {
		t.Error("seen at the hub and still open")
	}
}

// REQ-E1.19: a session's message closes on an answer to its sender.
func TestASessionsMessageClosesOnAnAnswer(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	r, err := s.Capture(ctx, rt, ledgerOf, Arrival{Session: "mc", Sender: "w", Kind: FromSession, Words: "Which branch?"})
	if err != nil {
		t.Fatal(err)
	}
	if err := s.closes(t, done(r.ID, "mc")); err == nil {
		t.Error("closed on an outcome")
	}
	if err := s.CloseAnswered(ctx, rt, r.ID, "mc", "m-1"); err == nil {
		t.Error("closed on a message never sent")
	}
	fake(s).Advance(time.Second)
	if _, err := s.Send(ctx, "m-1", "mc", "w", "main"); err != nil {
		t.Fatal(err)
	}
	if err := s.CloseAnswered(ctx, rt, r.ID, "mc", "m-1"); err != nil {
		t.Error(err)
	}
	if n := s.one(t, "SELECT count(*) FROM inbox_items WHERE kind='outcome'"); n != "0" {
		t.Errorf("%s outcome items for a session's message", n)
	}
}

// REQ-E1.19: words named by a request's id are set in whole by the core, and
// never leave with the text.
func TestARequestsWordsAreSetInByTheCore(t *testing.T) {
	s, ctx := desk(t), t.Context()
	r := s.types(t, "mc", "Please move the save button to the left.")
	later := s.types(t, "mc", "Only on the phone, I mean.")
	if err := s.Attach(ctx, routing("hub"), later.ID, r.ID, "mc"); err != nil {
		t.Fatal(err)
	}
	got, err := s.SetWords(ctx, "alpha", "Do "+r.ID+" now.")
	if err != nil || !strings.HasPrefix(got, "Do "+r.ID+" now.") || !strings.Contains(got, "Please move the save button to the left.") ||
		!strings.Contains(got, "Only on the phone, I mean.") {
		t.Errorf("set in as %q, %v", got, err)
	}
	if _, err := s.SetWords(ctx, "alpha", "Do req-77 now."); err == nil {
		t.Error("a request the store does not hold was named")
	}
	if err := s.Leaves(ctx, "see "+r.ID); err != nil {
		t.Errorf("the id alone: %v", err)
	}
	if err := s.Leaves(ctx, "they said: please MOVE the save\nbutton to the left."); !errors.Is(err, ErrWordsLeave) {
		t.Errorf("the words themselves: %v", err)
	}
}

// REQ-E1.15, REQ-E1.19: a request closed and opened again is raised and
// escalated again as any is, and no other item's escalation waits on it.
func TestAReopenedRequestIsEscalatedAgain(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	people{t, s}.mc("hubmc", "hub")
	r := s.types(t, "mc", "Show the total.")
	for range 2 {
		fake(s).Advance(timer)
		s.raises(t)
		fake(s).Advance(timer)
		if _, err := s.Escalate(ctx, rt); err != nil {
			t.Fatal(err)
		}
		if n := s.one(t, "SELECT count(*) FROM inbox_items WHERE kind='escalation' AND refers=?", "request:"+r.ID); n != "1" {
			t.Fatalf("%s escalations", n)
		}
		if err := s.CloseNothing(ctx, rt, r.ID, "mc", "taken back"); err != nil {
			t.Fatal(err)
		}
		if err := s.Reopen(ctx, rt, r.ID, "mc", "It was not."); err != nil {
			t.Fatal(err)
		}
	}
}

// REQ-E1.19: a question reopened after its answer was shown is answered again,
// and its session's turns go on ending.
func TestAReopenedQuestionIsAnsweredAgain(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	turn := func() {
		t.Helper()
		if err := s.EndTurn(ctx, rt, ledgerOf, "mc", 10, "transcript:1"); err != nil {
			t.Fatal(err)
		}
	}
	q := s.types(t, "mc", "Which port is it?")
	for range 2 {
		turn()
		if err := s.CloseQuestion(ctx, rt, q.ID, "mc"); err != nil {
			t.Fatal(err)
		}
		turn()
		if got := s.shows(t, "mc"); len(got) != 1 || !strings.Contains(got[0], "transcript:1") {
			t.Fatalf("shown %q", got)
		}
		s.types(t, "mc", "ok")
		if err := s.Reopen(ctx, rt, q.ID, "mc", "It was another port."); err != nil {
			t.Fatal(err)
		}
		s.shows(t, "mc")
		s.types(t, "mc", "I see")
	}
}

// REQ-E1.19: a question whose session ends stays one that can close: an answer
// the operator was not seen to have is shown where the question goes, and one
// the session ended in the middle of is the next holder's to answer.
func TestAQuestionOutlivesItsSession(t *testing.T) {
	ends := map[string]func(t *testing.T, s *Store, session string) error{
		"retired": func(t *testing.T, s *Store, session string) error {
			t.Helper()
			return s.Collect(t.Context(), session)
		},
		"retired by the registry": func(t *testing.T, s *Store, session string) error {
			t.Helper()
			err := s.Mirror(t.Context(), table{}, Mirrored{ID: session, Closed: true, Live: true})
			s.raises(t)
			return err
		},
		"handed over": func(t *testing.T, s *Store, session string) error {
			t.Helper()
			people{t, s}.attended("next", "headless-worker")
			return s.Handover(t.Context(), session, "next")
		},
	}
	for name, end := range ends {
		t.Run(name, func(t *testing.T) {
			s, ctx, rt := desk(t), t.Context(), routing("hub")
			holds := func(id string) string {
				t.Helper()
				h, err := holder(t.Context(), s.db, s.request(t, id).Owner)
				if err != nil || h == "" || h == "w" {
					t.Fatalf("%s is held by %q, %v", id, h, err)
				}
				return h
			}
			had := s.types(t, "w", "Which port is it?")
			if err := s.CloseQuestion(ctx, rt, had.ID, "w"); err != nil {
				t.Fatal(err)
			}
			if err := s.EndTurn(ctx, rt, ledgerOf, "w", 10, "transcript:7"); err != nil {
				t.Fatal(err)
			}
			cut := s.askedIn(t, "w", "And the host?")
			if err := end(t, s, "w"); err != nil {
				t.Fatal(err)
			}
			by := holds(had.ID)
			if got := s.shows(t, by); len(got) != 1 || !strings.Contains(got[0], "transcript:7") {
				t.Errorf("shown %q", got)
			}
			s.types(t, by, "thanks")
			if got := s.request(t, had.ID); got.State != "closed" {
				t.Error("its answer was seen and it is open")
			}
			if err := s.CloseNothing(ctx, rt, cut, holds(cut), "answered elsewhere"); err != nil {
				t.Error(err)
			}
		})
	}
}

// askedIn is a question of the operator's a session is answering, which came
// as a selection does: with no word that what was shown before it was seen.
func (s *Store) askedIn(t *testing.T, session, words string) string {
	t.Helper()
	unseen := ledgerOf
	unseen.Mode = LedgerTrial
	r, err := s.Capture(t.Context(), routing("hub"), unseen, Arrival{Session: session, Sender: Operator, Kind: FromOperator, Words: words})
	if err != nil {
		t.Fatal(err)
	}
	if err := errors.Join(s.exec(t.Context(), "UPDATE requests SET trial=0 WHERE id=?", r.ID), s.CloseQuestion(t.Context(), routing("hub"), r.ID, session)); err != nil {
		t.Fatal(err)
	}
	return r.ID
}

// REQ-E1.19: a commitment's date is one to come, as a request's is: one
// already past would be missed at once, beside the miss already shown.
func TestACommitmentsDateIsToCome(t *testing.T) {
	s, ctx := desk(t), t.Context()
	r := s.types(t, "mc", "Send the list.")
	c := Commitment{ID: "c-1", Program: "alpha", Request: r.ID, Text: "By noon.", Due: s.clock.Now().Add(time.Hour)}
	if err := s.Commit(ctx, c); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(2 * time.Hour)
	s.raises(t)
	c.ID = "c-2"
	if err := s.Commit(ctx, c); err == nil {
		t.Error("a commitment for a day gone by was taken")
	}
	s.raises(t)
}

// REQ-E1.19: each change of a request is shown, one like an earlier one too.
func TestALikeChangeIsShownAgain(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	r := s.types(t, "mc", "Send the list.")
	last := s.clock.Now().Add(24 * time.Hour)
	for i := range 2 {
		id := []string{"c-1", "c-2"}[i]
		if err := s.Commit(ctx, Commitment{ID: id, Program: "alpha", Request: r.ID, Text: "Soon.", Due: s.clock.Now().Add(time.Hour)}); err != nil {
			t.Fatal(err)
		}
		fake(s).Advance(2 * time.Hour)
		s.raises(t)
		if err := s.SetDue(ctx, rt, r.ID, "mc", last); err != nil {
			t.Fatal(err)
		}
	}
	for i := range 3 {
		if err := s.CloseNothing(ctx, rt, r.ID, "mc", "taken back"); err != nil {
			t.Fatal(err)
		}
		if err := s.Reopen(ctx, rt, r.ID, "mc", "It was not."); err != nil {
			t.Fatal(err)
		}
		if i == 1 {
			// What retention does with the first, once it is read.
			if err := s.exec(ctx, "DELETE FROM inbox_items WHERE id=?", "reopened:"+r.ID+":1"); err != nil {
				t.Fatal(err)
			}
		}
	}
}

// control-plane REQ-J1.3: a message kept aside is no message lost, its session
// ended or never given a row by the time it comes in.
func TestAMessageKeptAsideOutlivesItsSession(t *testing.T) {
	s, ctx := desk(t), t.Context()
	if err := s.Collect(ctx, "w"); err != nil {
		t.Fatal(err)
	}
	for session, owner := range map[string]string{"w": "role:alpha", "never": Operator} {
		a := Arrival{Session: session, Sender: Operator, Kind: FromOperator, Words: "Rename it."}
		if _, err := s.Capture(ctx, routing("hub"), ledgerOf, a); err == nil {
			t.Errorf("%s: a session with no live row received a message now", session)
		}
		a.ID, a.At = "req-9"+session, s.clock.Now()
		if session == "never" {
			if _, err := s.Capture(ctx, routing("hub"), ledgerOf, a); err == nil {
				t.Error("taken from a session that may still register")
			}
			fake(s).Advance(ledgerOf.Overdue)
		}
		r, err := s.Capture(ctx, routing("hub"), ledgerOf, a)
		if err != nil || r.Owner != owner || s.request(t, a.ID).Owner != owner {
			t.Errorf("%s: taken in as %+v, %v; want it with %s", session, r, err, owner)
		}
	}
}

// refilled is the store another's exports fill, with a mission control of its
// own and none of the sessions that were there.
func (s *Store) refilled(t *testing.T) *Store {
	t.Helper()
	next := openFresh(t, options(t))
	if err := next.Restore(t.Context(), s.opts.Dir); err != nil {
		t.Fatal(err)
	}
	p := people{t, next}
	p.attended("mc2", "mission-control")
	p.mc("hubmc", "hub")
	return next
}

// REQ-E1.14: a request whose session the store does not know goes to its own
// program's mission control.
func TestARestoredRequestStaysInItsProgram(t *testing.T) {
	s := desk(t)
	r := s.types(t, "w", "Rename it.")
	next := s.refilled(t)
	next.raises(t)
	if got := next.request(t, r.ID); got.Owner != "role:alpha" {
		t.Errorf("it is with %s", got.Owner)
	}
}

// REQ-E1.19: an outcome or an answer that waited for the operator is not
// restored, so what it was for is open again, its evidence withdrawn.
func TestARestoredRequestCanClose(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	ask, question := s.types(t, "mc", "Show the total."), s.types(t, "mc", "Which port is it?")
	s.sorted(t)
	if err := errors.Join(s.closes(t, done(ask.ID, "mc")), s.CloseQuestion(ctx, rt, question.ID, "mc"),
		s.EndTurn(ctx, rt, ledgerOf, "mc", 10, "transcript:1")); err != nil {
		t.Fatal(err)
	}
	next := s.refilled(t)
	if n := next.one(t, "SELECT count(*) FROM evidence WHERE withdrawn IS NULL"); n != "0" {
		t.Errorf("%s evidence rows still stand for an outcome nobody was shown", n)
	}
	if err := next.closes(t, done(ask.ID, "mc2")); err != nil {
		t.Error(err)
	}
	if err := next.CloseQuestion(ctx, rt, question.ID, "mc2"); err != nil {
		t.Error(err)
	}
}

// REQ-E1.19: a message a trial kept refuses nothing once the ledger is live.
func TestATrialsMessageHoldsNoClose(t *testing.T) {
	s := desk(t)
	r := s.types(t, "mc", "Show the total.")
	trial := ledgerOf
	trial.Mode = LedgerTrial
	if _, err := s.Capture(t.Context(), routing("hub"), trial, Arrival{Session: "mc", Sender: Operator, Kind: FromOperator, Words: "Thanks."}); err != nil {
		t.Fatal(err)
	}
	if err := s.closes(t, done(r.ID, "mc")); err != nil {
		t.Error(err)
	}
}

// REQ-E1.19: a request's whole thread is one, whichever of its messages a
// session was launched for or a later one was attached to.
func TestAThreadIsWhole(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	attach := func(r Row, to string) {
		t.Helper()
		if err := s.Attach(ctx, rt, r.ID, to, "mc"); err != nil {
			t.Fatal(err)
		}
	}
	root := s.types(t, "mc", "Move the card.")
	second := s.types(t, "mc", "The blue one.")
	third := s.types(t, "mc", "By Friday.")
	attach(third, second.ID)
	attach(second, root.ID)
	s.served(t, "s-1", second.ID)
	s.served(t, "s-2", second.ID)
	s.types(t, "s-1", "To the left.")
	whole, err := s.SetWords(ctx, "alpha", "See "+root.ID)
	for _, want := range []string{"Move the card.", "The blue one.", "By Friday.", "To the left."} {
		if err != nil || !strings.Contains(whole, want) {
			t.Errorf("the thread lacks %q: %v", want, err)
		}
	}
	if it, err := s.Item(ctx, "thread:req-4:s-2"); err != nil || !strings.Contains(it.Body, "To the left.") {
		t.Errorf("the other session on it was given %q, %v", it.Body, err)
	}
}

// control-plane REQ-J1.5: an answer is one to the message's sender, sent to it
// by its session or by the name it holds.
func TestAnAnswerMayGoToTheNameItsSenderHolds(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	people{t, s}.mc("hubmc", "hub")
	r, err := s.Capture(ctx, rt, ledgerOf, Arrival{Session: "w", Sender: "mc", Kind: FromSession, Words: "Is it done?"})
	if err != nil {
		t.Fatal(err)
	}
	for _, to := range []string{"hub", "alpha"} {
		if _, err := s.Send(ctx, "to-"+to, "w", RoleOwner(to), "It is."); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.CloseAnswered(ctx, rt, r.ID, "w", "to-hub"); err == nil {
		t.Error("closed on a message to another")
	}
	if err := s.CloseAnswered(ctx, rt, r.ID, "w", "to-alpha"); err != nil {
		t.Error(err)
	}
}

// workNow is the work each open request of alpha is listed with.
func (s *Store) workNow(t *testing.T) map[string]string {
	t.Helper()
	open, err := s.OpenRequests(t.Context(), "alpha")
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, o := range open {
		out[o.ID] = o.Work
	}
	return out
}

// REQ-E1.19: a message counts the work that names it or its thread's first
// one, and of the rest of the thread only a live session that has run a turn.
func TestAMessageCountsOnlySomeOfItsThreadsWork(t *testing.T) {
	const root, second, third = "req-1", "req-2", "req-3"
	runs := func(t *testing.T, s *Store, id, request string) {
		t.Helper()
		s.served(t, id, request)
		if err := s.EndTurn(t.Context(), routing("hub"), ledgerOf, id, 1, "x"); err != nil {
			t.Fatal(err)
		}
	}
	relays := func(t *testing.T, s *Store, request string) {
		t.Helper()
		fake(s).Advance(time.Second)
		if _, err := s.Relay(t.Context(), "relay-1", "mc", "w", "please look at "+request); err != nil {
			t.Fatal(err)
		}
	}
	for name, c := range map[string]struct {
		work   func(t *testing.T, s *Store)
		want   map[string]string
		raised []string
	}{
		"a finished worker for another message": {
			func(t *testing.T, s *Store) {
				t.Helper()
				runs(t, s, "s-1", second)
				if err := s.Collect(t.Context(), "s-1"); err != nil {
					t.Fatal(err)
				}
			},
			map[string]string{root: WorkNone, second: WorkRunning, third: WorkNone},
			[]string{root, third},
		},
		"a worker for another message, its first turn not run": {
			func(t *testing.T, s *Store) { t.Helper(); s.served(t, "s-1", second) },
			map[string]string{root: WorkNone, second: WorkLaunched, third: WorkNone},
			[]string{root, second, third},
		},
		"a relay of another message while the first one's worker runs": {
			func(t *testing.T, s *Store) { t.Helper(); runs(t, s, "s-1", root); relays(t, s, second) },
			map[string]string{root: WorkRunning, second: WorkRelayed, third: WorkRunning},
			[]string{second},
		},
		"a relay of the first one": {
			func(t *testing.T, s *Store) { t.Helper(); relays(t, s, root) },
			map[string]string{root: WorkRelayed, second: WorkRelayed, third: WorkRelayed},
			[]string{root, second, third},
		},
		"a finished worker for the first one": {
			func(t *testing.T, s *Store) {
				t.Helper()
				runs(t, s, "s-1", root)
				if err := s.Collect(t.Context(), "s-1"); err != nil {
					t.Fatal(err)
				}
			},
			map[string]string{root: WorkRunning, second: WorkRunning, third: WorkRunning},
			nil,
		},
		"a running worker for another message, with a pull request": {
			func(t *testing.T, s *Store) {
				t.Helper()
				runs(t, s, "s-1", second)
				if err := s.exec(t.Context(), "UPDATE sessions SET pr='acme/widgets#7' WHERE id='s-1'"); err != nil {
					t.Fatal(err)
				}
			},
			map[string]string{root: WorkPull, second: WorkPull, third: WorkPull},
			nil,
		},
	} {
		t.Run(name, func(t *testing.T) {
			s, ctx, rt := desk(t), t.Context(), routing("hub")
			for _, words := range []string{"Move the card.", "The blue one.", "By Friday."} {
				s.types(t, "mc", words)
			}
			if err := s.Attach(ctx, rt, second, root, "mc"); err != nil {
				t.Fatal(err)
			}
			c.work(t, s)
			if err := s.Attach(ctx, rt, third, root, "mc"); err != nil {
				t.Fatal(err)
			}
			if got := s.workNow(t); !maps.Equal(got, c.want) {
				t.Errorf("work %q, want %q", got, c.want)
			}
			fake(s).Advance(timer)
			s.raises(t)
			raised, err := texts(ctx, s.db, "SELECT refers FROM inbox_items WHERE id='request:'||refers ORDER BY refers")
			if err != nil || !slices.Equal(raised, c.raised) {
				t.Errorf("raised %q, want %q: %v", raised, c.raised, err)
			}
		})
	}
}

// REQ-E1.19: a session at work on one message of a thread is at work on what
// is typed into it, and on each of the others.
func TestAThreadsWorkIsEachMessages(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	root, second := s.types(t, "mc", "Move the card."), s.types(t, "mc", "The blue one.")
	if err := s.Attach(ctx, rt, second.ID, root.ID, "mc"); err != nil {
		t.Fatal(err)
	}
	s.served(t, "s-1", second.ID)
	if err := s.EndTurn(ctx, rt, ledgerOf, "s-1", 1, "x"); err != nil {
		t.Fatal(err)
	}
	s.types(t, "s-1", "To the left.")
	open, err := s.OpenRequests(ctx, "alpha")
	if err != nil || len(open) != 3 {
		t.Fatalf("%d open, %v", len(open), err)
	}
	for _, o := range open {
		if o.Work != WorkRunning {
			t.Errorf("%s: work %q", o.ID, o.Work)
		}
	}
}

// REQ-E1.19: a thread that joins another is given to the sessions on that
// one, and nothing of its own again to those already on it.
func TestAJoinedThreadIsGivenOnce(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	root, second, third := s.types(t, "mc", "Move the card."), s.types(t, "mc", "The blue one."), s.types(t, "mc", "By Friday.")
	if err := s.Attach(ctx, rt, third.ID, second.ID, "mc"); err != nil {
		t.Fatal(err)
	}
	s.served(t, "s-root", root.ID)
	s.served(t, "s-second", second.ID)
	if err := s.Attach(ctx, rt, second.ID, root.ID, "mc"); err != nil {
		t.Fatal(err)
	}
	got, err := texts(ctx, s.db, "SELECT id FROM inbox_items WHERE kind='thread' ORDER BY id")
	if want := []string{"thread:" + second.ID + ":s-root", "thread:" + third.ID + ":s-root"}; err != nil || !slices.Equal(got, want) {
		t.Errorf("given %q, %v; want %q", got, err, want)
	}
}

// REQ-E1.14: a message a mission control received goes to whoever holds its
// program's name now, not to the one that launched it.
func TestALateMessageFollowsTheProgramsName(t *testing.T) {
	s, ctx := desk(t), t.Context()
	p := people{t, s}
	p.mc("hubmc", "hub")
	if err := errors.Join(s.LaunchSession(ctx, Session{ID: "mc2", Type: missionControl, Program: "alpha"}, Launch{Launcher: "hubmc"}),
		s.Handover(ctx, "mc", "mc2")); err != nil {
		t.Fatal(err)
	}
	p.attended("mc3", missionControl)
	if err := s.Handover(ctx, "mc2", "mc3"); err != nil {
		t.Fatal(err)
	}
	r, err := s.Capture(ctx, routing("hub"), ledgerOf, Arrival{ID: "req-99", At: s.clock.Now(), Session: "mc2", Sender: Operator, Kind: FromOperator, Words: "Rename it."})
	if err != nil || r.Owner != RoleOwner("alpha") {
		t.Errorf("it is with %q, %v", r.Owner, err)
	}
}

// REQ-E1.14: a request typed into a mission control that never took its
// program's name waits for whoever takes it next, the hub's there or not.
func TestARequestWaitsForTheNextOnItsProgramsName(t *testing.T) {
	for _, launcher := range []string{"mc", "hubmc", "a person"} {
		t.Run(launcher, func(t *testing.T) {
			s, ctx := desk(t), t.Context()
			p := people{t, s}
			p.mc("hubmc", "hub")
			if launcher == "a person" {
				p.attended("mc2", missionControl)
			} else if err := s.LaunchSession(ctx, Session{ID: "mc2", Type: missionControl, Program: "alpha"}, Launch{Launcher: launcher}); err != nil {
				t.Fatal(err)
			}
			r := s.types(t, "mc2", "Rename it.")
			if err := errors.Join(s.Collect(ctx, "mc"), s.Collect(ctx, "mc2")); err != nil {
				t.Fatal(err)
			}
			s.raises(t)
			p.attended("mc3", missionControl)
			if err := s.CloseNothing(ctx, routing("hub"), r.ID, "mc3", "done already"); err != nil {
				t.Errorf("it is with %q: %v", s.request(t, r.ID).Owner, err)
			}
		})
	}
}

// REQ-E1.14: the item that raised a request to a mission control now ended
// waits with the request, and reaches the next one to take the program's name.
func TestWhatRaisedARequestWaitsWithIt(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	p := people{t, s}
	p.mc("hubmc", "hub")
	if err := s.LaunchSession(ctx, Session{ID: "mc2", Type: missionControl, Program: "alpha"}, Launch{Launcher: "hubmc"}); err != nil {
		t.Fatal(err)
	}
	raised := "request:" + s.types(t, "mc2", "Rename it.").ID
	fake(s).Advance(timer)
	s.raises(t)
	reaches := func(session string) {
		t.Helper()
		fake(s).Advance(redeliver)
		if to := s.delivered(t, rt)[raised]; to != session {
			t.Errorf("what raised the request goes to %q, not %q", to, session)
		}
	}
	reaches("mc2")
	if err := errors.Join(s.Collect(ctx, "mc"), s.Collect(ctx, "mc2")); err != nil {
		t.Fatal(err)
	}
	reaches("")
	p.attended("mc3", missionControl)
	reaches("mc3")
}

// REQ-E1.14: so does the item that raised it to a worker first, where the
// request then passed to a mission control now ended. The operator's own stays
// with them.
func TestWhatRaisedAWorkersRequestWaitsWithIt(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	p := people{t, s}
	p.mc("hubmc", "hub")
	if err := s.LaunchSession(ctx, Session{ID: "mc2", Type: missionControl, Program: "alpha"}, Launch{Launcher: "hubmc"}); err != nil {
		t.Fatal(err)
	}
	p.worker("w2", "alpha", "mc2")
	raised := "request:" + s.types(t, "w2", "Rename it.").ID
	fake(s).Advance(ledgerOf.Overdue)
	s.raises(t)
	if err := errors.Join(s.Collect(ctx, "w2"), s.Collect(ctx, "mc"), s.Collect(ctx, "mc2")); err != nil {
		t.Fatal(err)
	}
	if to := s.delivered(t, rt)[raised]; to != "" {
		t.Errorf("with nobody on the name it goes to %q", to)
	}
	p.attended("mc3", missionControl)
	fake(s).Advance(redeliver)
	if to := s.delivered(t, rt)[raised]; to != "mc3" {
		t.Errorf("the next on the name is not given it: %q", to)
	}
	if owner := s.one(t, "SELECT owner FROM inbox_items WHERE id LIKE 'overdue:%'"); owner != Operator {
		t.Errorf("the overdue item is with %q", owner)
	}
}

// REQ-E1.14: what an ended mission control held of another program is with that
// program's name, held or not, whichever program the mission control was of.
func TestAnEndedMissionControlLeavesEachProgramItsOwn(t *testing.T) {
	for _, program := range []string{"alpha", ""} {
		for _, held := range []bool{true, false} {
			t.Run(fmt.Sprintf("of %q, held %t", program, held), func(t *testing.T) {
				s, ctx := desk(t), t.Context()
				p := people{t, s}
				p.mc("hubmc", "hub")
				if held {
					p.mc("betamc", "beta")
				}
				if err := s.LaunchSession(ctx, Session{ID: "mc2", Type: missionControl, Program: program}, Launch{Launcher: "hubmc"}); err != nil {
					t.Fatal(err)
				}
				p.attended("bw", "headless-worker")
				if err := s.exec(ctx, "UPDATE sessions SET program='beta', owner='mc2' WHERE id='bw'"); err != nil {
					t.Fatal(err)
				}
				r := s.types(t, "bw", "Rename it.")
				if err := errors.Join(s.Collect(ctx, "bw"), s.Collect(ctx, "mc2")); err != nil {
					t.Fatal(err)
				}
				s.raises(t)
				if owner := s.one(t, "SELECT owner FROM inbox_items WHERE id=?", "left:"+r.ID); owner != RoleOwner("beta") {
					t.Errorf("the item it left is with %q", owner)
				}
				if !held {
					p.mc("betamc", "beta")
				}
				if err := s.CloseNothing(ctx, routing("hub"), r.ID, "mc", "done already"); !errors.Is(err, ErrNotHolder) {
					t.Errorf("another program's mission control closed it: %v", err)
				}
				if err := s.CloseNothing(ctx, routing("hub"), r.ID, "betamc", "done already"); err != nil {
					t.Errorf("it is with %q: %v", s.request(t, r.ID).Owner, err)
				}
			})
		}
	}
}

// REQ-E1.14: a request of no program, held by a mission control of none that
// ended, goes to the name its launch answers to.
func TestARequestOfNoProgramFollowsTheLaunch(t *testing.T) {
	s, ctx := desk(t), t.Context()
	people{t, s}.mc("hubmc", "hub")
	if err := s.LaunchSession(ctx, Session{ID: "mc2", Type: missionControl}, Launch{Launcher: "hubmc"}); err != nil {
		t.Fatal(err)
	}
	r := s.types(t, "mc2", "Rename it.")
	fake(s).Advance(timer)
	s.raises(t)
	if err := s.Collect(ctx, "mc2"); err != nil {
		t.Fatal(err)
	}
	if got := s.request(t, r.ID).Owner; got != RoleOwner("hub") {
		t.Errorf("it is with %q", got)
	}
	if to := s.delivered(t, routing("hub"))["request:"+r.ID]; to != "hubmc" {
		t.Errorf("what raised it goes to %q", to)
	}
	if err := s.CloseNothing(ctx, routing("hub"), r.ID, "hubmc", "done already"); err != nil {
		t.Error(err)
	}
}

// REQ-E1.19: an answer outlives a worker the shell's registry retired, as it
// does any other.
func TestAQuestionOutlivesARetiredRegistryRow(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	people{t, s}.registered("rw", process(100, "a"))
	q := s.types(t, "rw", "Which port is it?")
	if err := errors.Join(s.CloseQuestion(ctx, rt, q.ID, "rw"), s.EndTurn(ctx, rt, ledgerOf, "rw", 10, "transcript:7"),
		s.Mirror(ctx, table{}, Mirrored{ID: "rw", Closed: true})); err != nil {
		t.Fatal(err)
	}
	if got := s.shows(t, "mc"); len(got) != 1 || !strings.Contains(got[0], "transcript:7") {
		t.Errorf("shown %q", got)
	}
	s.types(t, "mc", "thanks")
	if got := s.request(t, q.ID); got.State != "closed" {
		t.Error("its answer was seen and it is open")
	}
}

// REQ-E1.19: a worker the shell's registry retired leaves its open requests, and
// the items that carry them, with its owner at once, as any other that ends. A
// copy of its row the core does not act on leaves nothing.
func TestARetiredRegistryRowLeavesItsRequests(t *testing.T) {
	s, ctx := desk(t), t.Context()
	people{t, s}.registered("rw", process(100, "a"))
	r := s.types(t, "rw", "Rename it.")
	left := "SELECT count(*) FROM inbox_items WHERE id='left:" + r.ID + "' AND kind='request' AND owner='role:alpha'"
	for _, state := range []string{ShadowState, LiveState} {
		if err := errors.Join(s.exec(ctx, "UPDATE sessions SET state=? WHERE id='rw'", state),
			s.Mirror(ctx, table{}, Mirrored{ID: "rw", Closed: true})); err != nil {
			t.Fatal(err)
		}
		want, owner := "0", SessionOwner("rw")
		if state == LiveState {
			want, owner = "1", RoleOwner("alpha")
		}
		if n, got := s.one(t, left), s.request(t, r.ID).Owner; n != want || got != owner {
			t.Errorf("a %s row retired: %s items left, the request with %q; want %s, %q", state, n, got, want, owner)
		}
	}
}

// control-plane REQ-J1.5: an answer its asker was given closes the message,
// whoever holds the asker's name by then.
func TestAnAnswerCountsAfterItsAskerHandsOver(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	p := people{t, s}
	p.mc("hubmc", "hub")
	r, err := s.Capture(ctx, rt, ledgerOf, Arrival{Session: "w", Sender: "hubmc", Kind: FromSession, Words: "Is it done?"})
	if err != nil {
		t.Fatal(err)
	}
	p.worker("other", "alpha", "mc")
	for id, to := range map[string]string{"m-1": RoleOwner("hub"), "m-2": "other"} {
		if _, err := s.Send(ctx, id, "w", to, "It is."); err != nil {
			t.Fatal(err)
		}
	}
	s.delivers(t)
	p.attended("next", missionControl)
	if err := s.Handover(ctx, "hubmc", "next"); err != nil {
		t.Fatal(err)
	}
	if err := s.CloseAnswered(ctx, rt, r.ID, "w", "m-2"); err == nil {
		t.Error("closed on a message another session was given")
	}
	if err := s.CloseAnswered(ctx, rt, r.ID, "w", "m-1"); err != nil {
		t.Error(err)
	}
}

// REQ-E1.19: a message kept aside says nothing of what was shown after it was
// typed.
func TestAMessageKeptAsideSawOnlyWhatCameBefore(t *testing.T) {
	s, ctx, rt := desk(t), t.Context(), routing("hub")
	ask, question := s.types(t, "mc", "Show the total."), s.types(t, "mc", "Which port is it?")
	s.sorted(t)
	late := Arrival{ID: "req-99", At: s.clock.Now(), Session: "mc", Sender: Operator, Kind: FromOperator, Words: "And the date."}
	fake(s).Advance(time.Minute)
	if err := errors.Join(s.closes(t, done(ask.ID, "mc")), s.CloseQuestion(ctx, rt, question.ID, "mc"),
		s.EndTurn(ctx, rt, ledgerOf, "mc", 10, "transcript:1")); err != nil {
		t.Fatal(err)
	}
	s.shows(t, "mc")
	open := func(want string) {
		t.Helper()
		for _, id := range []string{ask.ID, question.ID} {
			if got := s.request(t, id); got.State != want {
				t.Errorf("%s is %s, want %s", id, got.State, want)
			}
		}
	}
	if _, err := s.Capture(ctx, rt, ledgerOf, late); err != nil {
		t.Fatal(err)
	}
	open("open")
	fake(s).Advance(time.Minute)
	late.ID, late.At = "req-98", s.clock.Now()
	fake(s).Advance(time.Minute)
	if _, err := s.Capture(ctx, rt, ledgerOf, late); err != nil {
		t.Fatal(err)
	}
	open("closed")
}
