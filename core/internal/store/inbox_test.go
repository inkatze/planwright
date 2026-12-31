package store

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"
)

const (
	timer     = 15 * time.Minute
	redeliver = time.Minute
)

func routing(hub string) Routing { return Routing{Hub: hub, Timer: timer, Redeliver: redeliver} }

// people builds the sessions a fixture's items move between: a program's
// mission control is launched holding the program's name.
type people struct {
	t *testing.T
	s *Store
}

func (p people) mc(id, program string) {
	p.t.Helper()
	if err := p.s.LaunchSession(p.t.Context(), Session{ID: id, Type: "mission-control", Program: program}, Launch{}); err != nil {
		p.t.Fatal(err)
	}
}

func (p people) worker(id, program, launcher string) {
	p.t.Helper()
	if err := p.s.LaunchSession(p.t.Context(), Session{ID: id, Type: "headless-worker", Program: program}, Launch{Launcher: launcher}); err != nil {
		p.t.Fatal(err)
	}
}

func (p people) attended(id, typ string) {
	p.t.Helper()
	if err := p.s.RegisterSelf(p.t.Context(), Session{ID: id, Type: typ, Program: "alpha"}); err != nil {
		p.t.Fatal(err)
	}
}

func (s *Store) raise(t *testing.T, rt Routing, id string, kind Kind, source, body string) Item {
	t.Helper()
	it, err := s.Raise(t.Context(), rt, id, kind, source, body)
	if err != nil {
		t.Fatal(err)
	}
	return it
}

func (s *Store) delivered(t *testing.T, rt Routing) map[string]string {
	t.Helper()
	ds, err := s.Deliveries(t.Context(), rt)
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]string{}
	for _, d := range ds {
		got[d.Item.ID] = d.To
	}
	return got
}

// REQ-E1.14: a prompt longer than any display cap is stored whole, reaches its
// owner, and is delivered again until the owner acknowledges it.
func TestAPromptIsStoredWholeAndRedeliveredUntilRead(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.attended("lead", "tower")
	p.worker("w", "alpha", "lead")
	body := strings.Repeat("a long question line, past any display cap; ", 2000)
	rt := routing("")
	s.raise(t, rt, "p1", KindPrompt, "w", body)

	ds, err := s.Deliveries(t.Context(), rt)
	if err != nil || len(ds) != 1 || ds[0].To != "lead" || ds[0].Item.Body != body || ds[0].Item.State != "delivered" {
		t.Fatalf("first delivery: %d deliveries, %v", len(ds), err)
	}
	if got := s.delivered(t, rt); len(got) != 0 {
		t.Errorf("delivered again before the redelivery interval: %v", got)
	}
	fake(s).Advance(redeliver)
	if got := s.delivered(t, rt); got["p1"] != "lead" {
		t.Errorf("not redelivered after the interval: %v", got)
	}
	if it, _ := s.Item(t.Context(), "p1"); it.Attempts != 2 {
		t.Errorf("attempts %d, want 2", it.Attempts)
	}
	if err := s.MarkRead(t.Context(), "p1", "lead"); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(10 * redeliver)
	if got := s.delivered(t, rt); len(got) != 0 {
		t.Errorf("delivered after it was read: %v", got)
	}
	if it, _ := s.Item(t.Context(), "p1"); it.Body != body || it.State != "read" {
		t.Errorf("the stored prompt is not whole, or not read: state %s, %d bytes of %d", it.State, len(it.Body), len(body))
	}
	if _, err := s.Raise(t.Context(), rt, "p1", KindPrompt, "w", "again"); err != nil {
		t.Errorf("a prompt raised again by its id: %v", err)
	}
	if it, _ := s.Item(t.Context(), "p1"); it.Body != body || it.State != "read" {
		t.Error("raising a prompt again by its id changed it")
	}
}

// REQ-E1.14: the owner order: the asking session's owner, else its program's
// mission control, else the escalation hub's, else the operator.
func TestTheOwnerOrder(t *testing.T) {
	for _, c := range []struct {
		name  string
		setup func(people)
		hub   string
		want  string
	}{
		{"the session that launched it", func(p people) {
			p.attended("lead", "tower")
			p.mc("mc-alpha", "alpha")
			p.worker("w", "alpha", "lead")
		}, "hub", SessionOwner("lead")},
		{"the launcher's mission-control name", func(p people) {
			p.mc("mc-alpha", "alpha")
			p.worker("w", "alpha", "mc-alpha")
		}, "hub", RoleOwner("alpha")},
		{"its program's mission control", func(p people) {
			p.mc("mc-alpha", "alpha")
			p.worker("w", "alpha", "")
		}, "hub", RoleOwner("alpha")},
		{"the escalation hub's mission control", func(p people) {
			p.mc("mc-hub", "hub")
			p.worker("w", "alpha", "")
		}, "hub", RoleOwner("hub")},
		{"the operator when the hub's is not live", func(p people) {
			p.mc("mc-hub", "hub")
			if err := p.s.CollectProven(p.t.Context(), "mc-hub", proven); err != nil {
				p.t.Fatal(err)
			}
			p.worker("w", "alpha", "")
		}, "hub", Operator},
		{"the operator when the setting names none", func(p people) {
			p.mc("mc-hub", "hub")
			p.worker("w", "alpha", "")
		}, "", Operator},
		{"the operator when the program is the hub", func(p people) {
			p.worker("w", "hub", "")
		}, "hub", Operator},
		{"never the asking mission control itself", func(p people) {
			p.mc("mc-alpha", "alpha")
		}, "", Operator},
	} {
		t.Run(c.name, func(t *testing.T) {
			s := open(t, options(t))
			c.setup(people{t, s})
			source := "w"
			if c.name == "never the asking mission control itself" {
				source = "mc-alpha"
			}
			if it := s.raise(t, routing(c.hub), "p", KindPrompt, source, "may I?"); it.Owner != c.want {
				t.Errorf("owner %q, want %q", it.Owner, c.want)
			}
		})
	}
}

// REQ-E1.15: at its timer a prompt is raised to the escalation hub's mission
// control, and pushed at twice the timer; with no hub, or with the hub's
// mission control as its owner, it is pushed at the timer.
func TestEscalationThroughTheHub(t *testing.T) {
	pushedAt := func(t *testing.T, s *Store, rt Routing, id string) (raised bool, at time.Duration) {
		t.Helper()
		start := fake(s).Now()
		for step := time.Duration(0); step <= 3*timer; step += time.Minute {
			fake(s).Set(start.Add(step))
			ps, err := s.Escalate(t.Context(), rt)
			if err != nil {
				t.Fatal(err)
			}
			if it, _ := s.Item(t.Context(), id); it.RaisedTo != "" {
				raised = true
			}
			for _, p := range ps {
				if p.Item.ID == id {
					if strings.Contains(p.Text, "secret question") {
						t.Errorf("the push carries the prompt's text: %q", p.Text)
					}
					return raised, step
				}
			}
		}
		return raised, -1
	}
	t.Run("through the hub", func(t *testing.T) {
		s := open(t, options(t))
		p := people{t, s}
		p.mc("mc-alpha", "alpha")
		p.mc("mc-hub", "hub")
		p.worker("w", "alpha", "")
		rt := routing("hub")
		s.raise(t, rt, "p", KindPrompt, "w", "secret question")
		fake(s).Advance(timer - time.Second)
		if _, err := s.Escalate(t.Context(), rt); err != nil {
			t.Fatal(err)
		}
		if it, _ := s.Item(t.Context(), "p"); it.RaisedTo != "" {
			t.Fatal("raised before its timer")
		}
		fake(s).Advance(-(timer - time.Second))
		raised, at := pushedAt(t, s, rt, "p")
		if !raised || at != 2*timer {
			t.Errorf("raised %v, pushed at %v; want raised and pushed at %v", raised, at, 2*timer)
		}
		hubs, err := s.Listing(t.Context(), rt, "mc-hub")
		if err != nil {
			t.Fatal(err)
		}
		var raisedRow *Listed
		for i := range hubs {
			if hubs[i].Item.ID == "p" {
				raisedRow = &hubs[i]
			}
		}
		if raisedRow == nil || !raisedRow.Raised || raisedRow.Item.Body != "" || raisedRow.Item.Program != "alpha" ||
			raisedRow.Item.Source != "w" || raisedRow.Wait <= 0 {
			t.Errorf("the hub's listing of the raised prompt: %+v", raisedRow)
		}
		ds := s.delivered(t, rt)
		var escalation bool
		for id, to := range ds {
			if it, _ := s.Item(t.Context(), id); it.Kind == KindEscalation && to == "mc-hub" && !strings.Contains(it.Body, "secret question") {
				escalation = true
			}
		}
		if !escalation {
			t.Errorf("no escalation delivered to the hub's mission control: %v", ds)
		}
	})
	t.Run("no hub", func(t *testing.T) {
		s := open(t, options(t))
		p := people{t, s}
		p.mc("mc-alpha", "alpha")
		p.worker("w", "alpha", "")
		s.raise(t, routing(""), "p", KindPrompt, "w", "secret question")
		if raised, at := pushedAt(t, s, routing(""), "p"); raised || at != timer {
			t.Errorf("raised %v, pushed at %v; want not raised and pushed at %v", raised, at, timer)
		}
	})
	t.Run("the hub's mission control owns it", func(t *testing.T) {
		s := open(t, options(t))
		p := people{t, s}
		p.mc("mc-hub", "hub")
		p.worker("w", "alpha", "")
		s.raise(t, routing("hub"), "p", KindPrompt, "w", "secret question")
		if raised, at := pushedAt(t, s, routing("hub"), "p"); raised || at != timer {
			t.Errorf("raised %v, pushed at %v; want not raised and pushed at %v", raised, at, timer)
		}
	})
	t.Run("answered in time", func(t *testing.T) {
		s := open(t, options(t))
		p := people{t, s}
		p.mc("mc-alpha", "alpha")
		p.worker("w", "alpha", "")
		s.raise(t, routing(""), "p", KindPrompt, "w", "secret question")
		if err := s.Answer(t.Context(), "p", "mc-alpha", "yes", 1<<20); err != nil {
			t.Fatal(err)
		}
		if _, at := pushedAt(t, s, routing(""), "p"); at >= 0 {
			t.Errorf("an answered prompt was pushed at %v", at)
		}
	})
}

// REQ-E1.15: a program lists only its own sessions' prompts; the hub lists a
// prompt it owns with its text, one raised to it with only its program,
// asking session and wait, and no other program's prompt.
func TestPromptVisibility(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.mc("mc-alpha", "alpha")
	p.mc("mc-beta", "beta")
	p.mc("mc-hub", "hub")
	p.worker("wa", "alpha", "")
	p.worker("wb", "beta", "")
	p.worker("wg", "gamma", "")
	rt := routing("hub")
	s.raise(t, rt, "pa", KindPrompt, "wa", "alpha's question")
	s.raise(t, rt, "pb", KindPrompt, "wb", "beta's question")
	s.raise(t, rt, "pg", KindPrompt, "wg", "gamma's question")
	if err := s.MarkRead(t.Context(), "pb", "mc-beta"); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(timer)
	if _, err := s.Escalate(t.Context(), rt); err != nil {
		t.Fatal(err)
	}
	list := func(viewer string) map[string]Listed {
		t.Helper()
		ls, err := s.Listing(t.Context(), rt, viewer)
		if err != nil {
			t.Fatal(err)
		}
		got := map[string]Listed{}
		for _, l := range ls {
			if l.Item.Kind == KindPrompt {
				got[l.Item.ID] = l
			}
		}
		return got
	}
	alpha := list("mc-alpha")
	if _, ok := alpha["pb"]; ok || alpha["pa"].Item.Body != "alpha's question" || len(alpha) != 1 {
		t.Errorf("alpha's listing: %+v", alpha)
	}
	hub := list("mc-hub")
	if got := hub["pg"]; got.Raised || got.Item.Body != "gamma's question" {
		t.Errorf("the hub's own prompt: %+v", got)
	}
	if got := hub["pa"]; !got.Raised || got.Item.Body != "" || got.Item.Program != "alpha" || got.Item.Source != "wa" || got.Wait != timer {
		t.Errorf("a prompt raised to the hub: %+v", got)
	}
	if _, ok := hub["pb"]; ok {
		t.Error("the hub lists another program's prompt that was never raised to it")
	}
}

// REQ-E1.9: an answer is stored and delivered whole; one the channel cannot
// carry is refused, its sender told, and nothing is cut.
func TestAnswersTravelWholeOrAreRefused(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.mc("mc-alpha", "alpha")
	p.worker("w", "alpha", "")
	rt := routing("")
	s.raise(t, rt, "p", KindPrompt, "w", "which one?")
	whole := strings.Repeat("an answer longer than any display or frame cap. ", 5000)
	capacity := 1 << 20
	if err := s.Answer(t.Context(), "p", "w", "self", capacity); err == nil {
		t.Error("the asking session answered its own prompt")
	}
	tooLong := strings.Repeat("x", capacity+1)
	if err := s.Answer(t.Context(), "p", "mc-alpha", tooLong, capacity); !errors.Is(err, ErrTooLarge) {
		t.Errorf("an answer the channel cannot carry: %v", err)
	}
	if it, _ := s.Item(t.Context(), "p"); it.State == "answered" || it.Answer != "" {
		t.Errorf("a refused answer was stored: %+v", it.State)
	}
	if err := s.Answer(t.Context(), "p", "mc-alpha", whole, capacity); err != nil {
		t.Fatal(err)
	}
	if err := s.Answer(t.Context(), "p", "mc-alpha", "another", capacity); !errors.Is(err, ErrAnswered) {
		t.Errorf("a second answer: %v", err)
	}
	as, err := s.Answers(t.Context(), "w")
	if err != nil || len(as) != 1 || as[0].Answer != whole {
		t.Fatalf("the asking session's answers: %d, %v", len(as), err)
	}
	if err := s.AnswerSent(t.Context(), "p"); err != nil {
		t.Fatal(err)
	}
	if as, _ := s.Answers(t.Context(), "w"); len(as) != 0 {
		t.Errorf("an answer sent is offered again: %d", len(as))
	}
}

// REQ-E1.17: an attended session is one a person started, or the successor
// taking its place; the mark comes from the launch records, never an argument.
func TestTheAttendedMark(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	ctx := t.Context()
	p.attended("operator-pane", "mission-control")
	p.worker("w", "alpha", "operator-pane")
	if err := s.RegisterSelf(ctx, Session{ID: "w", Type: "headless-worker", Program: "alpha"}); err != nil {
		t.Fatal(err)
	}
	p.attended("next", "mission-control")
	p.mc("launched-mc", "beta")
	if err := s.LaunchSession(ctx, Session{ID: "successor", Type: "mission-control", Program: "alpha"}, Launch{Launcher: "operator-pane"}); err != nil {
		t.Fatal(err)
	}
	for id, want := range map[string]bool{"operator-pane": true, "w": false, "launched-mc": false, "successor": false} {
		if got, err := s.Attended(ctx, id); err != nil || got != want {
			t.Errorf("%s attended %v (%v), want %v", id, got, err, want)
		}
	}
	if err := s.Handover(ctx, "operator-pane", "successor"); err != nil {
		t.Fatal(err)
	}
	if got, _ := s.Attended(ctx, "successor"); !got {
		t.Error("the successor of an attended session is not attended")
	}
	if holder, _ := s.Holder(ctx, "alpha"); holder != "successor" {
		t.Errorf("alpha's name is held by %q after the handover", holder)
	}
	if row, _ := s.Session(ctx, "operator-pane"); row != nil {
		t.Error("the predecessor is still live after the handover")
	}
}

// REQ-E1.17: into an attended session only what comes from a record; a peer
// message is stored, starts no turn and is listed when asked for.
func TestOnlyRecordsReachAnAttendedSession(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	ctx := t.Context()
	rt := routing("")
	p.attended("pane", "mission-control")
	p.attended("other", "tower")
	p.worker("w", "alpha", "pane")
	p.worker("v", "alpha", "other")
	if _, err := s.Send(ctx, "m1", "w", "pane", "a peer's relay"); err != nil {
		t.Fatal(err)
	}
	s.raise(t, rt, "foreign", KindPrompt, "v", "owned by another session")
	s.raise(t, rt, "own-prompt", KindPrompt, "w", "owned by the pane")
	s.raise(t, rt, "own-result", KindResult, "w", "the worker's result")
	for id, kind := range map[string]Kind{
		"question": KindQuestion, "answer": KindAnswer, "escalation": KindEscalation,
		"failure": KindFailure, "ready": KindReadiness, "merged": KindReadiness,
	} {
		if _, err := s.Record(ctx, id, kind, SessionOwner("pane"), "core", "alpha", "a "+string(kind)+" record", ""); err != nil {
			t.Fatal(err)
		}
	}
	got := s.delivered(t, rt)
	for _, id := range []string{"own-prompt", "own-result", "question", "answer", "escalation", "failure", "ready", "merged"} {
		if got[id] != "pane" {
			t.Errorf("%s not delivered to the attended session: %v", id, got)
		}
	}
	if to, ok := got["m1"]; ok {
		t.Errorf("a peer message was delivered to %s", to)
	}
	if got["foreign"] == "pane" {
		t.Error("a prompt another session owns reached the attended session")
	}
	ls, err := s.Listing(ctx, rt, "pane")
	if err != nil {
		t.Fatal(err)
	}
	if !slices.ContainsFunc(ls, func(l Listed) bool { return l.Item.ID == "m1" && l.Item.Body == "a peer's relay" }) {
		t.Error("the stored peer message is not listed when the attended session asks")
	}
	if !slices.ContainsFunc(ls, func(l Listed) bool { return l.Item.ID == "foreign" }) {
		t.Error("the prompt another session owns is not listed when the attended session asks")
	}
	if _, err := s.Send(ctx, "m2", "w", Operator, "tell the operator"); err != nil {
		t.Fatal(err)
	}
	if to, ok := s.delivered(t, rt)["m2"]; ok {
		t.Errorf("a session's message reached the operator as %s", to)
	}
	if _, err := s.Send(ctx, "m3", "w", "nobody", "lost"); !errors.Is(err, ErrUnplaceable) {
		t.Errorf("a message the core cannot place: %v", err)
	}
	if _, err := s.Send(ctx, "m4", "w", "v", "a steer for a worker"); err != nil {
		t.Fatal(err)
	}
	if to := s.delivered(t, rt)["m4"]; to != "v" {
		t.Errorf("a message to a launched session is delivered to %q", to)
	}
}

// REQ-F1.6: what ended a worker's turn is an inbox item for its owner,
// redacted and otherwise whole, which outlives the worker's row and holds a
// session's retire until it is read.
func TestAWorkersResultIsKeptUntilItsOwnerReadsIt(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	ctx := t.Context()
	rt := routing("")
	p.attended("lead", "tower")
	p.worker("w", "alpha", "lead")
	token := "ghp_" + strings.Repeat("A1b2C3d4", 5)
	body := strings.Repeat("the worker's long result. ", 1000) + token
	it := s.raise(t, rt, "r1", KindResult, "w", body)
	if strings.Contains(it.Body, token) || !strings.HasPrefix(it.Body, strings.Repeat("the worker's long result. ", 1000)) {
		t.Errorf("the result is not redacted and otherwise whole: %d bytes", len(it.Body))
	}
	err := s.Retire(ctx, "w")
	if !errors.Is(err, ErrUnreadItem) || !strings.Contains(err.Error(), "r1") {
		t.Errorf("a retire with the result unread: %v", err)
	}
	if _, err := s.db.ExecContext(ctx, "UPDATE sessions SET state='completed' WHERE id='w'"); err != nil {
		t.Fatal(err)
	}
	if err := s.Retire(ctx, "w"); !errors.Is(err, ErrUnreadItem) {
		t.Errorf("a completed status let the retire pass: %v", err)
	}
	if _, err := s.db.ExecContext(ctx, "UPDATE sessions SET state='live' WHERE id='w'"); err != nil {
		t.Fatal(err)
	}
	if err := s.MarkRead(ctx, "r1", "lead"); err != nil {
		t.Fatal(err)
	}
	if err := s.Retire(ctx, "w"); err != nil {
		t.Errorf("the retire once the result is read: %v", err)
	}

	p.worker("dead", "alpha", "lead")
	s.raise(t, rt, "r2", KindResult, "dead", "the process ended with no result")
	if err := s.CollectProven(ctx, "dead", proven); err != nil {
		t.Errorf("the core's collection of a dead worker was held: %v", err)
	}
	if it, err := s.Item(ctx, "r2"); err != nil || it.State != "queued" {
		t.Errorf("the item did not outlive the worker's row: %+v, %v", it, err)
	}
	if got := s.delivered(t, rt); got["r2"] != "lead" {
		t.Errorf("the dead worker's item is not delivered: %v", got)
	}
}

// REQ-F1.6: a worker's result is redelivered until read and escalates at its
// timer, as a prompt does.
func TestAWorkersResultIsRedeliveredAndEscalates(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	ctx := t.Context()
	p.mc("mc-alpha", "alpha")
	p.mc("mc-hub", "hub")
	p.worker("w", "alpha", "")
	rt := routing("hub")
	s.raise(t, rt, "r", KindResult, "w", "the turn's result")
	if got := s.delivered(t, rt); got["r"] != "mc-alpha" {
		t.Fatalf("first delivery: %v", got)
	}
	fake(s).Advance(redeliver)
	if got := s.delivered(t, rt); got["r"] != "mc-alpha" {
		t.Errorf("not redelivered after the interval: %v", got)
	}
	fake(s).Advance(timer)
	if _, err := s.Escalate(ctx, rt); err != nil {
		t.Fatal(err)
	}
	if it, _ := s.Item(ctx, "r"); it.RaisedTo == "" {
		t.Error("the unread result was not raised at its timer")
	}
	if err := s.MarkRead(ctx, "r", "mc-alpha"); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(10 * redeliver)
	if got := s.delivered(t, rt); got["r"] != "" {
		t.Errorf("delivered after it was read: %v", got)
	}
}

// REQ-F1.6: a worker launched for a program with no mission control is its
// launcher's, listed under the launcher's program only; once the launcher is
// retired its next item goes by the owner order.
func TestAWorkerWithNoMissionControlBelongsToItsLauncher(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	ctx := t.Context()
	rt := routing("hub")
	p.attended("lead", "tower")
	p.mc("mc-hub", "hub")
	p.mc("mc-beta", "beta")
	if err := s.LaunchSession(ctx, Session{ID: "w", Type: "headless-worker", Program: "orphan"}, Launch{Launcher: "lead"}); err != nil {
		t.Fatal(err)
	}
	if it := s.raise(t, rt, "p1", KindPrompt, "w", "may I?"); it.Owner != SessionOwner("lead") || it.Program != "alpha" {
		t.Errorf("owner %q in program %q, want the launcher in its program", it.Owner, it.Program)
	}
	if it := s.raise(t, rt, "r1", KindResult, "w", "done"); it.Owner != SessionOwner("lead") {
		t.Errorf("the result's owner %q", it.Owner)
	}
	for viewer, want := range map[string]bool{"lead": true, "mc-beta": false} {
		ls, err := s.Listing(ctx, rt, viewer)
		if err != nil {
			t.Fatal(err)
		}
		if got := slices.ContainsFunc(ls, func(l Listed) bool { return l.Item.ID == "p1" }); got != want {
			t.Errorf("%s lists the worker's prompt: %v", viewer, got)
		}
	}
	if err := s.CollectProven(ctx, "lead", proven); err != nil {
		t.Fatal(err)
	}
	if it := s.raise(t, rt, "p2", KindPrompt, "w", "and now?"); it.Owner != RoleOwner("hub") {
		t.Errorf("with the launcher retired the next item's owner is %q", it.Owner)
	}
}

// REQ-F1.6: an item for a program's mission-control role goes to whoever holds
// the name when it is delivered; one delivered to the predecessor and unread
// is in the successor's brief, read once.
func TestAnItemForTheRoleFollowsTheName(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	ctx := t.Context()
	rt := routing("")
	p.mc("mc-1", "alpha")
	p.worker("w", "alpha", "mc-1")
	s.raise(t, rt, "seen", KindResult, "w", "delivered before the handover")
	if got := s.delivered(t, rt); got["seen"] != "mc-1" {
		t.Fatalf("delivered to %v", got)
	}
	s.raise(t, rt, "stored", KindResult, "w", "stored before the handover")
	if err := s.LaunchSession(ctx, Session{ID: "mc-2", Type: "mission-control", Program: "alpha"}, Launch{Launcher: "mc-1"}); err != nil {
		t.Fatal(err)
	}
	if err := s.exec(ctx, "UPDATE sessions SET registered=1 WHERE id='mc-1'"); err != nil {
		t.Fatal(err)
	}
	if err := s.Handover(ctx, "mc-1", "mc-2"); err != nil {
		t.Fatal(err)
	}
	if due, err := s.RegistryDue(ctx); err != nil || !slices.Contains(due, "mc-1") {
		t.Errorf("the predecessor's registry line is not owed: %v, %v", due, err)
	}
	if got := s.delivered(t, rt); got["stored"] != "mc-2" {
		t.Errorf("the item stored before the handover went to %v", got)
	}
	brief, err := s.TakeBrief(ctx, "mc-2")
	if err != nil || len(brief) != 1 || brief[0].ID != "seen" {
		t.Fatalf("the successor's brief: %+v, %v", brief, err)
	}
	if brief, _ := s.TakeBrief(ctx, "mc-2"); len(brief) != 0 {
		t.Errorf("the unread item is in the brief twice: %+v", brief)
	}
	fake(s).Advance(10 * redeliver)
	if got := s.delivered(t, rt); got["seen"] != "" {
		t.Errorf("an item read through the brief is delivered again to %s", got["seen"])
	}
}

// A session holds one program's mission-control name, so a handover to a
// session holding another program's is refused, both names kept where they
// were.
func TestAHandoverBetweenTwoProgramsHoldersIsRefused(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	ctx := t.Context()
	p.mc("mc-a", "alpha")
	p.mc("mc-b", "beta")
	if err := s.Handover(ctx, "mc-a", "mc-b"); err == nil {
		t.Error("a handover between two programs' holders was accepted")
	}
	for program, want := range map[string]string{"alpha": "mc-a", "beta": "mc-b"} {
		if got, err := s.Holder(ctx, program); err != nil || got != want {
			t.Errorf("%s's name is held by %q (%v), want %q", program, got, err, want)
		}
	}
}

func TestInboxRefusesUnknownKindsAndSources(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	if _, err := s.Raise(ctx, routing(""), "x", KindPrompt, "no-such-session", "q"); err == nil {
		t.Error("a prompt from a session with no row was stored")
	}
	if _, err := s.Raise(ctx, routing(""), "x", Kind("gossip"), "w", "q"); err == nil {
		t.Error("an item of an unknown kind was stored")
	}
	if _, err := s.Record(ctx, "y", KindMessage, Operator, "core", "", "hello", ""); err == nil {
		t.Error("Record stored a message, which only Send places")
	}
}

// REQ-E1.17: the hook places a messaging call's addressee from the store.
func TestPlacingAnAddressee(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.attended("pane", "mission-control")
	p.worker("w", "alpha", "pane")
	p.mc("mc-beta", "beta")
	for name, want := range map[string]string{
		"pane": "attended", "w": "session", Operator: "operator", RoleOwner("alpha"): "attended",
		RoleOwner("beta"): "session", "nobody": "", RoleOwner("gamma"): "",
	} {
		if got, err := s.Place(t.Context(), name); err != nil || got != want {
			t.Errorf("%s placed as %q (%v), want %q", name, got, err, want)
		}
	}
}

// REQ-E1.15: a session in no program lists only the items it sent or owns,
// never another programless session's.
func TestASessionInNoProgramListsOnlyItsOwn(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.worker("wx", "", "")
	p.worker("wy", "", "")
	rt := routing("")
	s.raise(t, rt, "px", KindPrompt, "wx", "x's question")
	s.raise(t, rt, "py", KindPrompt, "wy", "y's question")
	if _, err := s.Send(t.Context(), "to-x", "wy", "wx", "for x"); err != nil {
		t.Fatal(err)
	}
	ls, err := s.Listing(t.Context(), rt, "wx")
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]bool{}
	for _, l := range ls {
		got[l.Item.ID] = true
	}
	if len(ls) != 2 || !got["px"] || !got["to-x"] {
		t.Errorf("wx lists %+v", ls)
	}
}

// A message to a mission control whose name no one holds for now stays
// queued, and reaches the session that takes the name next.
func TestAMessageToAnUnheldRoleWaitsForItsNextHolder(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	ctx := t.Context()
	rt := routing("")
	p.mc("mc-a", "alpha")
	p.worker("wa", "alpha", "")
	if _, err := s.Send(ctx, "m1", "wa", RoleOwner("alpha"), "for the hub"); err != nil {
		t.Fatal(err)
	}
	if err := s.CollectProven(ctx, "mc-a", proven); err != nil {
		t.Fatal(err)
	}
	if ds, err := s.Deliveries(ctx, rt); err != nil || len(ds) != 0 {
		t.Fatalf("delivered with no holder: %+v, %v", ds, err)
	}
	if it, err := s.Item(ctx, "m1"); err != nil || it.State != "queued" {
		t.Fatalf("with no holder the message is %+v, %v", it, err)
	}
	p.mc("mc-b", "alpha")
	if ds, err := s.Deliveries(ctx, rt); err != nil || len(ds) != 1 || ds[0].To != "mc-b" {
		t.Errorf("the next holder was given %+v, %v", ds, err)
	}
}

// A message to a session that ended before it was delivered is left
// undelivered, never passed on to another session.
func TestAMessageToARetiredSessionIsNotPassedOn(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	ctx := t.Context()
	rt := routing("")
	p.mc("mc-alpha", "alpha")
	p.worker("wa", "alpha", "")
	p.worker("wb", "alpha", "")
	if _, err := s.Send(ctx, "m1", "wa", "wb", "for wb alone"); err != nil {
		t.Fatal(err)
	}
	if err := s.CollectProven(ctx, "wb", proven); err != nil {
		t.Fatal(err)
	}
	ds, err := s.Deliveries(ctx, rt)
	if err != nil {
		t.Fatal(err)
	}
	if len(ds) != 0 {
		t.Errorf("the message was delivered: %+v", ds)
	}
	if it, err := s.Item(ctx, "m1"); err != nil || it.Owner != SessionOwner("wb") || it.DeliveredTo != "" {
		t.Errorf("the message is now %+v, %v", it, err)
	}
}

// A message no session takes (one for the operator, an attended session or a
// session since retired) is stored as undeliverable, so later scans pass it
// by, and its owner can still read it.
func TestAMessageNoSessionTakesIsStoredUndeliverable(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	ctx := t.Context()
	rt := routing("")
	p.attended("lead", "tower")
	p.worker("wa", "alpha", "")
	p.worker("wb", "alpha", "")
	for id, to := range map[string]string{"m-op": Operator, "m-lead": "lead", "m-wb": "wb"} {
		if _, err := s.Send(ctx, id, "wa", to, "hello"); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.CollectProven(ctx, "wb", proven); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Deliveries(ctx, rt); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"m-op", "m-lead", "m-wb"} {
		if it, err := s.Item(ctx, id); err != nil || it.State != "undeliverable" {
			t.Errorf("%s: %+v, %v", id, it, err)
		}
	}
	if err := s.MarkRead(ctx, "m-lead", "lead"); err != nil {
		t.Fatal(err)
	}
	if it, _ := s.Item(ctx, "m-lead"); it.State != "read" {
		t.Errorf("the attended session's read left %q", it.State)
	}
}

// Read items and answers sent to their asking session age out of the inbox
// under a retention limit; an open item and an answer not yet sent stay.
func TestReadInboxItemsArePruned(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	ctx := t.Context()
	rt := routing("")
	p.mc("mc-alpha", "alpha")
	p.worker("wa", "alpha", "")
	s.raise(t, rt, "read", KindResult, "wa", "done")
	s.raise(t, rt, "open", KindResult, "wa", "still open")
	s.raise(t, rt, "asked", KindPrompt, "wa", "may I?")
	if err := s.MarkRead(ctx, "read", "mc-alpha"); err != nil {
		t.Fatal(err)
	}
	if err := s.Answer(ctx, "asked", "mc-alpha", "yes", 100); err != nil {
		t.Fatal(err)
	}
	s.raise(t, rt, "told", KindPrompt, "wa", "and this?")
	if err := s.Answer(ctx, "told", "mc-alpha", "yes", 100); err != nil {
		t.Fatal(err)
	}
	if err := s.AnswerSent(ctx, "told"); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(48 * time.Hour)
	n, err := s.Prune(ctx, "inbox_items", Limit{MaxAge: 24 * time.Hour})
	if err != nil || n != 2 {
		t.Fatalf("pruned %d, %v", n, err)
	}
	for _, id := range []string{"read", "told"} {
		if _, err := s.Item(ctx, id); err == nil {
			t.Errorf("%s stayed", id)
		}
	}
	for _, id := range []string{"open", "asked"} {
		if _, err := s.Item(ctx, id); err != nil {
			t.Errorf("%s was pruned: %v", id, err)
		}
	}
}

// The inbox is indexed by its items' source and program, which listings and
// answers select by, and by when each was raised, for the listings that walk
// the whole inbox in that order and for trimming it to a number of rows.
func TestTheInboxIsIndexed(t *testing.T) {
	s := openFresh(t, options(t))
	for _, col := range []string{"source", "program", "at"} {
		var n int
		if err := s.db.QueryRowContext(t.Context(), `SELECT count(*) FROM sqlite_master m, pragma_index_info(m.name) i
			WHERE m.type='index' AND m.tbl_name='inbox_items' AND i.seqno=0 AND i.name=?`, col).Scan(&n); err != nil || n == 0 {
			t.Errorf("no index leads with %s: %d, %v", col, n, err)
		}
	}
}

// An item's two texts are its last columns, the body after the answer: a row
// holds its columns in order, so a scan that leaves bodies out but reads a
// column after one reads the body's pages all the same.
func TestTheInboxHoldsItsTextsLast(t *testing.T) {
	s := openFresh(t, options(t))
	rows, err := s.db.QueryContext(t.Context(), "SELECT name FROM pragma_table_info('inbox_items') ORDER BY cid")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var cols []string
	for rows.Next() {
		var c string
		if err := rows.Scan(&c); err != nil {
			t.Fatal(err)
		}
		cols = append(cols, c)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	if n := len(cols); n < 2 || cols[n-2] != "answer" || cols[n-1] != "body" {
		t.Errorf("the inbox's columns are %v, want answer and body last", cols)
	}
}

// proven is the evidence of a session the test takes for dead.
func proven(Worker) error { return nil }
