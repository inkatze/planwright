package store

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
)

const panelBusy = time.Second

func readPanel(t *testing.T, o Options) *PanelRecords {
	t.Helper()
	r, err := ReadPanel(t.Context(), o.Dir, panelBusy, "alpha")
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func launched(t *testing.T, s *Store, r Session, l Launch) {
	t.Helper()
	if err := s.LaunchSession(t.Context(), r, l); err != nil {
		t.Fatal(err)
	}
}

func sessionsOf(r *PanelRecords) []string {
	var ids []string
	for _, w := range r.Workers {
		ids = append(ids, w.ID)
	}
	return ids
}

func TestThePanelReadsTheProgramsOwnOpenWorkers(t *testing.T) {
	t.Parallel()
	ctx, o := t.Context(), options(t)
	s := open(t, o)
	launched(t, s, Session{ID: "mc", Type: call.MissionControl, Program: "alpha"}, Launch{})
	launched(t, s, Session{ID: "mc-beta", Type: call.MissionControl, Program: "beta"}, Launch{})
	launched(t, s, Session{ID: "a", Type: call.HeadlessWorker, Unit: "u", Branch: "b", Worktree: "/w"}, Launch{Launcher: "mc"})
	launched(t, s, Session{ID: "other", Type: call.HeadlessWorker, Program: "beta"}, Launch{})
	launched(t, s, Session{ID: "lent", Type: call.HeadlessWorker, Program: "beta"}, Launch{Launcher: "mc"})
	launched(t, s, Session{ID: "lent-on", Type: call.HeadlessWorker, Program: "beta"}, Launch{Launcher: "a"})
	launched(t, s, Session{ID: "gone", Type: call.HeadlessWorker, Program: "alpha"}, Launch{})
	launched(t, s, Session{ID: "finished", Type: call.HeadlessWorker, Program: "alpha"}, Launch{})
	if err := errors.Join(
		s.Retire(ctx, "gone"), s.Complete(ctx, "finished"),
		s.RegisterSelf(ctx, Session{ID: "person", Type: call.TmuxSession, Program: "alpha"}),
		s.Mirror(ctx, nil, Mirrored{ID: "shadow", OwnerRole: "alpha"}),
		s.Mirror(ctx, nil, Mirrored{ID: "role", OwnerRole: "alpha", Scope: "flight:docs", Live: true}),
		s.Mirror(ctx, nil, Mirrored{ID: "child", Owner: "a", Live: true}),
		s.Mirror(ctx, nil, Mirrored{ID: "grandchild", Owner: "child", Live: true}),
		s.Mirror(ctx, nil, Mirrored{ID: "under-role", Owner: "role", Live: true}),
		s.Mirror(ctx, nil, Mirrored{ID: "others", Owner: "other", Live: true}),
		s.Mirror(ctx, nil, Mirrored{ID: "unowned", Live: true}),
		s.Mirror(ctx, nil, Mirrored{ID: "stray", Owner: "nobody", Live: true}),
	); err != nil {
		t.Fatal(err)
	}
	got := readPanel(t, o)
	ids := sessionsOf(got)
	slices.Sort(ids)
	if want := []string{"a", "child", "finished", "grandchild", "role", "stray", "under-role", "unowned"}; !slices.Equal(ids, want) {
		t.Fatalf("the workers read are %q, want %q", ids, want)
	}
	for _, w := range got.Workers {
		if w.ID == "a" && (w.Unit != "u" || w.Branch != "b" || w.Worktree != "/w") {
			t.Errorf("the worker reads %+v", w)
		}
		if w.ID == "role" && w.Scope != "flight:docs" {
			t.Errorf("the registered worker's scope reads %q", w.Scope)
		}
		if want := w.ID == "unowned" || w.ID == "stray"; w.Unplaced != want {
			t.Errorf("%s: a program unknown reads as %v", w.ID, w.Unplaced)
		}
		if want := w.ID == "finished"; w.Completed != want {
			t.Errorf("%s: marked done reads as %v", w.ID, w.Completed)
		}
		if want := w.ID == "a" || w.ID == "finished"; w.Launched != want {
			t.Errorf("%s: launched by the core reads as %v", w.ID, w.Launched)
		}
	}
	if !slices.Contains(got.Names, "gone") || !slices.Contains(got.Names, "other") {
		t.Errorf("the sessions' names are %q", got.Names)
	}
}

func TestThePanelReadsWorkersOldestFirst(t *testing.T) {
	t.Parallel()
	o := options(t)
	s := open(t, o)
	for _, id := range []string{"c", "a", "b"} {
		launched(t, s, Session{ID: id, Type: call.HeadlessWorker, Program: "alpha"}, Launch{})
		fake(s).Advance(time.Minute)
	}
	if ids := sessionsOf(readPanel(t, o)); !slices.Equal(ids, []string{"c", "a", "b"}) {
		t.Errorf("the workers read are %q", ids)
	}
}

func openRun(t *testing.T, s *Store, worktree, branch, run, point string) {
	t.Helper()
	fake(s).Advance(time.Minute)
	if err := s.OpenStepRun(t.Context(), StepUnit{Worktree: worktree, Branch: branch, Kind: "flight"}, run, StepLive); err != nil {
		t.Fatal(err)
	}
	if err := s.UpdateStepRun(t.Context(), worktree, run, func(sr *StepRun) error {
		sr.Points = []StepPoint{{Point: point, State: "resolved", Resolved: s.clock.Now(),
			Steps: []StepState{{Step: "polish", Kind: "skill", Posture: "halt", State: "begun", Started: s.clock.Now()}}}}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}

func TestThePanelReadsAWorkersNewestRun(t *testing.T) {
	t.Parallel()
	o := options(t)
	s := open(t, o)
	launched(t, s, Session{ID: "a", Type: call.HeadlessWorker, Program: "alpha", Branch: "b", Worktree: "/w"}, Launch{})
	launched(t, s, Session{ID: "none", Type: call.HeadlessWorker, Program: "alpha"}, Launch{})
	openRun(t, s, "/w", "b", "r1", "pre-implementation")
	openRun(t, s, "/w", "b", "r2", "convergence")
	openRun(t, s, "/w2", "b", "r3", "pre-pr")
	workers := readPanel(t, o).Workers
	if len(workers) != 2 {
		t.Fatalf("the workers read are %+v", workers)
	}
	for _, w := range workers {
		switch w.ID {
		case "a":
			if len(w.Points) != 1 || w.Points[0].Point != "convergence" || len(w.Points[0].Steps) != 1 {
				t.Errorf("the newest run of the worker's own branch reads %+v", w.Points)
			}
		case "none":
			if w.Points != nil {
				t.Errorf("a worker with no worktree has the points %+v", w.Points)
			}
		}
	}
	openRun(t, s, "/w", "elsewhere", "r4", "post-pr")
	if w := readPanel(t, o).Workers[0]; w.ID != "a" || w.Points != nil {
		t.Errorf("once its worktree is on another branch the worker reads %+v", w)
	}
}

func TestARunFromBeforeASessionIsNotItsOwn(t *testing.T) {
	t.Parallel()
	o := options(t)
	s := open(t, o)
	openRun(t, s, "/w", "b", "r1", "convergence")
	fake(s).Advance(48 * time.Hour)
	launched(t, s, Session{ID: "a", Type: call.HeadlessWorker, Program: "alpha", Branch: "b", Worktree: "/w"}, Launch{})
	if w := readPanel(t, o).Workers; len(w) != 1 || w[0].Points != nil {
		t.Errorf("the successor reads %+v", w)
	}
	openRun(t, s, "/w", "b", "r2", "pre-pr")
	if w := readPanel(t, o).Workers; len(w[0].Points) != 1 || w[0].Points[0].Point != "pre-pr" {
		t.Errorf("the successor's own run reads %+v", w[0].Points)
	}
}

func TestThePanelReadsWhatWaitsOnTheOperator(t *testing.T) {
	t.Parallel()
	ctx, o := t.Context(), options(t)
	s := open(t, o)
	record := func(id string, kind Kind, owner, program, refers string) {
		t.Helper()
		if _, err := s.Record(ctx, id, kind, owner, "", program, "text of "+id, refers); err != nil {
			t.Fatal(err)
		}
	}
	record("asked", KindQuestion, Operator, "alpha", "")
	record("read", KindQuestion, Operator, "alpha", "")
	record("role", KindQuestion, RoleOwner("alpha"), "alpha", "")
	record("unheld", KindFailure, RoleOwner("gamma"), "alpha", "")
	record("left", KindQuestion, SessionOwner("nobody"), "alpha", "")
	record("kept", KindQuestion, SessionOwner("a"), "alpha", "")
	record("beta", KindQuestion, Operator, "beta", "")
	record("nowhere", KindFailure, Operator, "", "")
	record("ready", KindReadiness, RoleOwner("alpha"), "alpha", "acme/widgets#7")
	record("readynowhere", KindReadiness, Operator, "", "acme/widgets#9")
	record("readyread", KindReadiness, Operator, "alpha", "acme/widgets#10")
	record("readyclosed", KindReadiness, Operator, "alpha", "acme/widgets#11")
	record("betaready", KindReadiness, Operator, "beta", "acme/widgets#8")
	if err := errors.Join(s.MarkRead(ctx, "read", Operator), s.MarkRead(ctx, "readyread", Operator),
		s.exec(ctx, "UPDATE inbox_items SET state='answered' WHERE id='readyclosed'")); err != nil {
		t.Fatal(err)
	}
	launched(t, s, Session{ID: "mc", Type: call.MissionControl, Program: "alpha"}, Launch{})
	launched(t, s, Session{ID: "a", Type: call.HeadlessWorker}, Launch{Launcher: "mc"})
	rt := Routing{Timer: time.Minute}
	if _, err := s.Raise(ctx, rt, "pushed", KindPrompt, "a", "{}"); err != nil {
		t.Fatal(err)
	}
	if got := itemsOf(readPanel(t, o).Waiting); !slices.Equal(got, []string{"asked", "left", "nowhere", "unheld"}) {
		t.Errorf("before its push the operator's items are %q", got)
	}
	fake(s).Advance(time.Hour)
	if _, err := s.Escalate(ctx, rt); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Deliveries(ctx, rt); err != nil {
		t.Fatal(err)
	}
	record("late", KindQuestion, Operator, "alpha", "")
	got := readPanel(t, o)
	// The delivery passed "left" on to the program's own mission control.
	if ids := itemsOf(got.Waiting); !slices.Equal(ids, []string{"asked", "late", "nowhere", "pushed", "unheld"}) {
		t.Errorf("the operator's items are %q", ids)
	}
	if err := s.Retire(ctx, "mc"); err != nil {
		t.Fatal(err)
	}
	if ids := itemsOf(readPanel(t, o).Waiting); !slices.Contains(ids, "role") {
		t.Errorf("with no session holding the role the items are %q", ids)
	}
	if ids := itemsOf(got.Ready); !slices.Equal(ids, []string{"ready", "readyclosed", "readynowhere", "readyread"}) || got.Ready[0].Refers != "acme/widgets#7" {
		t.Errorf("the ready items are %+v", got.Ready)
	}
}

// REQ-C1.9 over REQ-E1.19: a request gone overdue waits on the operator until
// it closes, and an outcome does once the core owes them a push for it.
func TestThePanelReadsWhatTheLedgerOwesTheOperator(t *testing.T) {
	t.Parallel()
	ctx, o := t.Context(), options(t)
	s := open(t, o)
	people{t, s}.attended("mc", "mission-control")
	late := s.types(t, "mc", "over the weekend")
	fake(s).Advance(ledgerOf.Overdue)
	s.raises(t)
	overdue := fmt.Sprintf("overdue:%s:%d", late.ID, late.At.Unix())
	r := readPanel(t, o)
	if got := itemsOf(r.Waiting); !slices.Equal(got, []string{overdue}) {
		t.Errorf("with a request overdue the operator's items are %q", got)
	}
	if len(r.Held) != 1 || r.Held[0].ID != "request:"+late.ID || r.Held[0].Holder.ID != "mc" {
		t.Errorf("the request's holder holds %+v", r.Held)
	}
	if err := s.closes(t, done(late.ID, "mc")); err != nil {
		t.Fatal(err)
	}
	outcome := "outcome:" + late.ID + ":1"
	if r := readPanel(t, o); slices.Contains(itemsOf(r.Waiting), outcome) || len(r.Held) != 1 {
		t.Errorf("an outcome its session is still to show is read as %+v and %+v", r.Waiting, r.Held)
	}
	fake(s).Advance(timer)
	if _, err := s.Escalate(ctx, routing("")); err != nil {
		t.Fatal(err)
	}
	if got := itemsOf(readPanel(t, o).Waiting); !slices.Contains(got, outcome) {
		t.Errorf("with an outcome nobody saw the operator's items are %q", got)
	}
	if len(s.shows(t, "mc")) != 1 {
		t.Fatal("the outcome is not shown")
	}
	s.types(t, "mc", "good")
	if r := readPanel(t, o); len(r.Waiting) != 0 || len(r.Held) != 0 {
		t.Errorf("once the outcome is seen %+v and %+v are left", r.Waiting, r.Held)
	}
}

func TestReadinessIsReadInTheOrderItWasRecorded(t *testing.T) {
	t.Parallel()
	o := options(t)
	s := open(t, o)
	for _, id := range []string{"z", "a", "m"} {
		if _, err := s.Record(t.Context(), id, KindReadiness, Operator, "", "alpha", "", "acme/widgets#7"); err != nil {
			t.Fatal(err)
		}
	}
	got := readPanel(t, o).Ready
	if len(got) != 3 || got[0].ID != "z" || got[1].ID != "a" || got[2].ID != "m" {
		t.Errorf("records of one second are read as %+v", got)
	}
}

func TestAnItemNoLiveSessionCanActOnIsTheOperators(t *testing.T) {
	t.Parallel()
	ctx, o := t.Context(), options(t)
	s := open(t, o)
	launched(t, s, Session{ID: "mc", Type: call.MissionControl, Program: "alpha"}, Launch{})
	launched(t, s, Session{ID: "next", Type: call.MissionControl, Program: "alpha"}, Launch{Launcher: "mc"})
	launched(t, s, Session{ID: "lead", Type: call.HeadlessWorker, Program: "alpha"}, Launch{})
	if _, err := s.Record(ctx, "left", KindFailure, SessionOwner("lead"), "", "alpha", "x", ""); err != nil {
		t.Fatal(err)
	}
	if got := itemsOf(readPanel(t, o).Waiting); got != nil {
		t.Errorf("while its owner lives the items are %q", got)
	}
	if err := errors.Join(s.Retire(ctx, "lead"), s.Handover(ctx, "mc", "next")); err != nil {
		t.Fatal(err)
	}
	for _, kind := range []Kind{KindPrompt, KindResult} {
		if it, err := s.Raise(ctx, Routing{}, string(kind), kind, "next", "{}"); err != nil || it.Owner != RoleOwner("alpha") {
			t.Fatalf("raised %+v, %v", it, err)
		}
	}
	if got := itemsOf(readPanel(t, o).Waiting); !slices.Equal(got, []string{"left", "prompt"}) {
		t.Errorf("the items of an ended owner and of the holder itself are %q", got)
	}
}

func itemsOf(items []Item) []string {
	var ids []string
	for _, it := range items {
		ids = append(ids, it.ID)
	}
	slices.Sort(ids)
	return ids
}

// A registered worker's own row can name no program; its owner's does.
func TestAPromptIsReadForItsWorkersProgramWhileTheWorkerIsThere(t *testing.T) {
	t.Parallel()
	ctx, o := t.Context(), options(t)
	s := open(t, o)
	launched(t, s, Session{ID: "lead", Type: call.HeadlessWorker, Program: "alpha"}, Launch{})
	launched(t, s, Session{ID: "lead-beta", Type: call.HeadlessWorker, Program: "beta"}, Launch{})
	for id, owner := range map[string]string{"ours": "lead", "gone": "lead", "theirs": "lead-beta", "stray": ""} {
		if err := s.Mirror(ctx, nil, Mirrored{ID: id, Owner: owner, Live: true}); err != nil {
			t.Fatal(err)
		}
		for _, kind := range []Kind{KindPrompt, KindResult} {
			if _, err := s.Raise(ctx, Routing{}, id+" "+string(kind), kind, id, "{}"); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := s.exec(ctx, "UPDATE inbox_items SET pushed=1"); err != nil {
		t.Fatal(err)
	}
	if err := errors.Join(s.Mirror(ctx, nil, Mirrored{ID: "gone", Closed: true, Live: true}), s.MarkRead(ctx, "ours prompt", Operator)); err != nil {
		t.Fatal(err)
	}
	want := []string{"gone result", "ours prompt", "ours result", "stray prompt", "stray result"}
	if got := itemsOf(readPanel(t, o).Waiting); !slices.Equal(got, want) {
		t.Errorf("the operator's items are %q, want %q", got, want)
	}
	if err := s.Answer(ctx, "ours prompt", Operator, "yes", 10); err != nil {
		t.Fatal(err)
	}
	if got := itemsOf(readPanel(t, o).Waiting); slices.Contains(got, "ours prompt") {
		t.Error("an answered prompt still waits")
	}
}

func selector(question string) string {
	return fmt.Sprintf(`{"question":%q,"header":"H","multiSelect":false,"options":[{"label":"Yes","description":"d"},{"label":"No","description":"d"}]}`, question)
}

func questionsOf(r *PanelRecords) []string {
	var out []string
	for _, q := range r.Questions {
		out = append(out, q.Session+": "+q.Text)
	}
	return out
}

func TestThePanelReadsTheOpenQuestions(t *testing.T) {
	t.Parallel()
	ctx, o := t.Context(), options(t)
	s := open(t, o)
	p := people{t, s}
	p.attended("desk", call.TmuxSession)
	p.worker("w", "alpha", "desk")
	p.worker("left", "alpha", "desk")
	p.mc("mc-beta", "beta")
	p.worker("theirs", "beta", "mc-beta")
	for _, a := range []struct{ id, session string }{{"1", "w"}, {"2", "w"}, {"3", "left"}, {"4", "theirs"}, {"5", "left"}} {
		s.ask(t, Ask{ID: a.id, Session: a.session, Question: json.RawMessage(selector("Question " + a.id + "?"))})
	}
	s.show(t, "desk", "use-1", selector("Question 2?"), selector("Question 5?"))
	if err := s.Collect(ctx, "left"); err != nil {
		t.Fatal(err)
	}
	r := readPanel(t, o)
	if got, want := questionsOf(r), []string{"w: Question 1?", "w: Question 2?", "left: Question 3?", "left: Question 5?"}; !slices.Equal(got, want) {
		t.Fatalf("the open questions are %q, want %q", got, want)
	}
	if r.Questions[1].Ended || !r.Questions[2].Ended {
		t.Errorf("whose asker has ended reads %+v", r.Questions)
	}
	s.give(t, "Question 2?", "Yes")
	if got, want := questionsOf(readPanel(t, o)), []string{"w: Question 1?", "left: Question 3?", "left: Question 5?"}; !slices.Equal(got, want) {
		t.Errorf("after one answer the open questions are %q, want %q", got, want)
	}
}

func TestAQuestionASessionShowedItselfWaitsWhileItIsOnTheScreen(t *testing.T) {
	t.Parallel()
	o := options(t)
	s := open(t, o)
	people{t, s}.attended("desk", call.TmuxSession)
	s.show(t, "desk", "use-1", selector("The first?"))
	if got := questionsOf(readPanel(t, o)); !slices.Equal(got, []string{"desk: The first?"}) {
		t.Errorf("the open questions are %q", got)
	}
	s.show(t, "desk", "use-2", selector("The second?"), selector("The third?"))
	if got := questionsOf(readPanel(t, o)); !slices.Equal(got, []string{"desk: The second?", "desk: The third?"}) {
		t.Errorf("past a dismissed selector the open questions are %q", got)
	}
	if err := s.Collect(t.Context(), "desk"); err != nil {
		t.Fatal(err)
	}
	if got := questionsOf(readPanel(t, o)); got != nil {
		t.Errorf("once the session ended the open questions are %q", got)
	}
}

func TestAPromptsQuestionsAreReadOnce(t *testing.T) {
	t.Parallel()
	ctx, o := t.Context(), options(t)
	s := open(t, o)
	s.records(t, SwitchOn)
	p := people{t, s}
	p.attended("desk", call.TmuxSession)
	p.mc("mc", "alpha")
	p.worker("w", "alpha", "mc")
	rt := Routing{Timer: time.Minute}
	s.raise(t, rt, "p", KindPrompt, "w", `{"request":{"tool_name":"AskUserQuestion","input":{"questions":[`+selector("One?")+","+selector("Two?")+`]}}}`)
	if r := readPanel(t, o); r.Questions != nil || r.Waiting != nil {
		t.Errorf("a prompt its owner still holds reads %+v", r)
	}
	s.show(t, "desk", "use-1", selector("One?"))
	r := readPanel(t, o)
	if got := questionsOf(r); !slices.Equal(got, []string{"w: One?"}) {
		t.Errorf("the question on a screen reads %q", got)
	}
	if len(r.Held) != 1 || r.Held[0].Holder.ID != "mc" || len(r.Held[0].Questions) != 1 || r.Held[0].Questions[0].Text != "Two?" {
		t.Errorf("the question its owner still holds reads %+v", r.Held)
	}
	fake(s).Advance(time.Hour)
	if _, err := s.Escalate(ctx, rt); err != nil {
		t.Fatal(err)
	}
	r = readPanel(t, o)
	if got := questionsOf(r); !slices.Equal(got, []string{"w: One?", "w: Two?"}) || len(r.Waiting) > 0 {
		t.Errorf("a pushed prompt reads the questions %q beside the items %+v", got, r.Waiting)
	}
	s.give(t, "One?", "Yes")
	if got := questionsOf(readPanel(t, o)); !slices.Equal(got, []string{"w: Two?"}) {
		t.Errorf("after one answer the questions are %q", got)
	}
}

func TestThePanelReadsWhichSwitchesAreOn(t *testing.T) {
	t.Parallel()
	o := options(t)
	s := open(t, o)
	if err := s.exec(t.Context(), `INSERT INTO live_switches (slice,state,version,at) VALUES
		('a','on','v1',7), ('b','off','v2',0), ('c','program','v3',0)`); err != nil {
		t.Fatal(err)
	}
	if got := readPanel(t, o).Live; len(got) != 1 || got["a"] != (PanelSwitch{Version: "v1", At: time.Unix(7, 0)}) {
		t.Errorf("the switches on everywhere read %v", got)
	}
	for thrown, want := range map[int]int{1: 0, 0: 1} {
		if err := s.exec(t.Context(), "INSERT INTO kill_switch (id,thrown,approval,at) VALUES (1,?1,'yes',0) ON CONFLICT (id) DO UPDATE SET thrown=?1", thrown); err != nil {
			t.Fatal(err)
		}
		if got := readPanel(t, o).Live; len(got) != want {
			t.Errorf("with the kill switch at %d the switches on read %v", thrown, got)
		}
	}
}

func TestASwitchIsReadAsOnSinceTheKillSwitchWasReleased(t *testing.T) {
	t.Parallel()
	o := options(t)
	clk := clock.NewFake(time.Unix(1000, 0))
	o.Clock = clk
	s := open(t, o)
	turnOn := func(slice string) {
		t.Helper()
		if err := s.UpdateSwitch(t.Context(), slice, nil, func(Switch, time.Time) (*SwitchWrite, error) {
			return &SwitchWrite{State: SwitchOn, Version: "v1"}, nil
		}); err != nil {
			t.Fatal(err)
		}
	}
	since := func(slice string, want int64) {
		t.Helper()
		if got := readPanel(t, o).Live[slice].At; !got.Equal(time.Unix(want, 0)) {
			t.Errorf("the switch %s reads as on since %d, want %d", slice, got.Unix(), want)
		}
	}
	turnOn("early")
	since("early", 1000)
	clk.Set(time.Unix(2000, 0))
	s.approval(t, "rec-throw", ActKillSwitch, KillSwitchTarget, commitA)
	if err := s.ThrowKillSwitch(t.Context(), "rec-throw", commitA); err != nil {
		t.Fatal(err)
	}
	clk.Set(time.Unix(3000, 0))
	s.approval(t, "rec-reset", ActKillSwitchReset, KillSwitchTarget, commitA)
	if err := s.ResetKillSwitch(t.Context(), "rec-reset", commitA); err != nil {
		t.Fatal(err)
	}
	since("early", 3000)
	clk.Set(time.Unix(4000, 0))
	turnOn("late")
	since("late", 4000)
}

func TestASwitchKeepsItsTimeUntilItsStateOrCheckChanges(t *testing.T) {
	t.Parallel()
	o := options(t)
	clk := clock.NewFake(time.Unix(1000, 0))
	o.Clock = clk
	s := open(t, o)
	for i, c := range []struct {
		name  string
		write SwitchWrite
		moves bool
	}{
		{"turned on with no check recorded", SwitchWrite{State: SwitchOn}, true},
		{"still no check recorded", SwitchWrite{State: SwitchOn}, false},
		{"its first check", SwitchWrite{State: SwitchOn, Version: "v1"}, true},
		{"another trial", SwitchWrite{State: SwitchOn, Version: "v1", Judging: "a trial"}, false},
		{"no check named", SwitchWrite{State: SwitchOn}, false},
		{"another check", SwitchWrite{State: SwitchOn, Version: "v2"}, true},
		{"turned off", SwitchWrite{State: SwitchOff}, true},
		{"turned on again", SwitchWrite{State: SwitchOn}, true},
	} {
		before := s.one(t, "SELECT coalesce(max(at),0) FROM live_switches")
		now := time.Unix(int64(2000+i), 0)
		clk.Set(now)
		if err := s.UpdateSwitch(t.Context(), "a", nil, func(Switch, time.Time) (*SwitchWrite, error) { return &c.write, nil }); err != nil {
			t.Fatal(err)
		}
		want := before
		if c.moves {
			want = strconv.FormatInt(now.Unix(), 10)
		}
		if got := s.one(t, "SELECT at FROM live_switches"); got != want {
			t.Errorf("%s: the switch's time is %s, want %s", c.name, got, want)
		}
	}
}

func TestThePanelReadsBesideAWriter(t *testing.T) {
	t.Parallel()
	o := options(t)
	holder := open(t, o)
	conn, err := holder.db.Conn(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if _, err := conn.ExecContext(t.Context(), "BEGIN IMMEDIATE"); err != nil {
		t.Fatal(err)
	}
	defer func() {
		if _, err := conn.ExecContext(context.WithoutCancel(t.Context()), "ROLLBACK"); err != nil {
			t.Error(err)
		}
	}()
	readPanel(t, o)
}

func TestThePanelCannotWriteThroughItsRead(t *testing.T) {
	t.Parallel()
	o := options(t)
	if err := open(t, o).Close(); err != nil {
		t.Fatal(err)
	}
	db, err := openPanel(t.Context(), o.Dir, panelBusy)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.ExecContext(t.Context(), "INSERT INTO rules (id,text,at) VALUES ('r','t',1)"); err == nil {
		t.Error("the panel's connection wrote a row")
	}
}

func TestThePanelMakesAndMigratesNoStore(t *testing.T) {
	t.Parallel()
	missing := filepath.Join(t.TempDir(), "core")
	if _, err := ReadPanel(t.Context(), missing, panelBusy, "alpha"); !errors.Is(err, fs.ErrNotExist) {
		t.Errorf("a missing store reads as %v", err)
	}
	if _, err := os.Lstat(missing); !errors.Is(err, fs.ErrNotExist) {
		t.Errorf("the read left something at the missing store: %v", err)
	}

	older := options(t)
	s, err := openWith(t.Context(), older, migrations[:len(migrations)-1])
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if _, err := ReadPanel(t.Context(), older.Dir, panelBusy, "alpha"); !errors.Is(err, ErrOlderStore) {
		t.Errorf("an older store reads as %v", err)
	}
	if have, _, err := s.applied(t.Context()); err != nil || have != len(migrations)-1 {
		t.Errorf("the read took the store to schema %d, %v", have, err)
	}

	newer := options(t)
	n, err := openWith(t.Context(), newer, append(slices.Clone(migrations), "CREATE TABLE later (id INTEGER) STRICT;"))
	if err != nil {
		t.Fatal(err)
	}
	defer n.Close()
	if _, err := ReadPanel(t.Context(), newer.Dir, panelBusy, "alpha"); !errors.Is(err, ErrNewerStore) {
		t.Errorf("a newer store reads as %v", err)
	}
}

func TestThePanelReadsNoStoreMigratedAfterItWasOpened(t *testing.T) {
	t.Parallel()
	o := options(t)
	s := open(t, o)
	db, err := openPanel(t.Context(), o.Dir, panelBusy)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if err := s.exec(t.Context(), fmt.Sprintf("PRAGMA user_version = %d", len(migrations)+1)); err != nil {
		t.Fatal(err)
	}
	if _, err := readRecords(t.Context(), db, "alpha"); !errors.Is(err, ErrNewerStore) {
		t.Errorf("a store migrated since it was opened reads as %v", err)
	}
}

func TestThePanelReadsNoStoreOfOtherMigrations(t *testing.T) {
	t.Parallel()
	o := options(t)
	s := open(t, o)
	if err := s.exec(t.Context(), "UPDATE applied_migrations SET digest='another' WHERE position=?", len(migrations)); err != nil {
		t.Fatal(err)
	}
	if _, err := ReadPanel(t.Context(), o.Dir, panelBusy, "alpha"); !errors.Is(err, ErrMigrationDiffers) {
		t.Errorf("a store of another migration reads as %v", err)
	}
}

func TestThePanelReadsNoStoreOthersCanReach(t *testing.T) {
	t.Parallel()
	o := options(t)
	open(t, o)
	if err := os.Chmod(o.Dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if _, err := ReadPanel(t.Context(), o.Dir, panelBusy, "alpha"); !errors.Is(err, ErrPermissions) {
		t.Errorf("a store others can reach reads as %v", err)
	}
}

func TestAnItemThatNamesNoProgramIsItsOwnerSessionsProgram(t *testing.T) {
	t.Parallel()
	ctx, o := t.Context(), options(t)
	s := open(t, o)
	launched(t, s, Session{ID: "lead-beta", Type: call.HeadlessWorker, Program: "beta"}, Launch{})
	launched(t, s, Session{ID: "operator", Type: call.HeadlessWorker, Program: "beta"}, Launch{})
	launched(t, s, Session{ID: "lead", Type: call.HeadlessWorker, Program: "alpha"}, Launch{})
	for id, owner := range map[string]string{
		"role beta": RoleOwner("beta"), "session beta": SessionOwner("lead-beta"),
		"role alpha": RoleOwner("alpha"), "session alpha": SessionOwner("lead"),
		"operator": Operator, "stray": SessionOwner("nobody"),
	} {
		for _, kind := range []Kind{KindFailure, KindReadiness} {
			if _, err := s.Record(ctx, id+" "+string(kind), kind, owner, "", "", "x", ""); err != nil {
				t.Fatal(err)
			}
		}
	}
	for id, r := range map[string][2]string{"named alpha": {"lead-beta", "alpha"}, "named beta": {"lead", "beta"}} {
		if _, err := s.Record(ctx, id, KindFailure, SessionOwner(r[0]), "", r[1], "x", ""); err != nil {
			t.Fatal(err)
		}
	}
	if err := errors.Join(s.Retire(ctx, "lead"), s.Retire(ctx, "lead-beta")); err != nil {
		t.Fatal(err)
	}
	r := readPanel(t, o)
	if got, want := itemsOf(r.Waiting), []string{"named alpha", "operator failure", "role alpha failure", "role beta failure", "session alpha failure", "stray failure"}; !slices.Equal(got, want) {
		t.Errorf("the operator's items are %q, want %q", got, want)
	}
	if got, want := itemsOf(r.Ready), []string{"operator readiness", "role alpha readiness", "role beta readiness", "session alpha readiness", "stray readiness"}; !slices.Equal(got, want) {
		t.Errorf("the ready items are %q, want %q", got, want)
	}
}

func TestAClosedReadinessRecordIsReadWhateverItsProgram(t *testing.T) {
	t.Parallel()
	ctx, o := t.Context(), options(t)
	s := open(t, o)
	launched(t, s, Session{ID: "lead-beta", Type: call.HeadlessWorker, Program: "beta"}, Launch{})
	put := func(id, owner, program, refers string) {
		t.Helper()
		if _, err := s.Record(ctx, id, KindReadiness, owner, "", program, "x", refers); err != nil {
			t.Fatal(err)
		}
	}
	put("open", Operator, "alpha", "acme/widgets#7@"+commitA)
	put("closed", SessionOwner("lead-beta"), "", "Acme/widgets#7")
	if err := s.exec(ctx, "UPDATE inbox_items SET state='answered' WHERE id='closed'"); err != nil {
		t.Fatal(err)
	}
	put("another pull request's", Operator, "beta", "acme/widgets#8")
	if got, want := itemsOf(readPanel(t, o).Ready), []string{"closed", "open"}; !slices.Equal(got, want) {
		t.Errorf("the ready items are %q, want %q", got, want)
	}
	put("open again", Operator, "beta", "acme/widgets#7")
	if got, want := itemsOf(readPanel(t, o).Ready), []string{"open"}; !slices.Equal(got, want) {
		t.Errorf("once ready again for another program the ready items are %q, want %q", got, want)
	}
}

func TestAPromptOfASessionNamedAsTheCoreIsOfItsOwnProgram(t *testing.T) {
	t.Parallel()
	ctx, o := t.Context(), options(t)
	s := open(t, o)
	launched(t, s, Session{ID: "lead-beta", Type: call.HeadlessWorker, Program: "beta"}, Launch{})
	if err := errors.Join(s.Mirror(ctx, nil, Mirrored{ID: CoreSource, Owner: "lead-beta", Live: true}), s.Retire(ctx, "lead-beta")); err != nil {
		t.Fatal(err)
	}
	for id, kind := range map[string]Kind{"p": KindPrompt, "r": KindResult} {
		if _, err := s.Raise(ctx, Routing{}, id, kind, CoreSource, "{}"); err != nil {
			t.Fatal(err)
		}
	}
	if got := itemsOf(readPanel(t, o).Waiting); len(got) != 0 {
		t.Errorf("another program's items are read: %q", got)
	}
}

func TestARecordOfTheCoresOwnIsNotOfASessionNamedAsItsSource(t *testing.T) {
	t.Parallel()
	ctx, o := t.Context(), options(t)
	s := open(t, o)
	launched(t, s, Session{ID: CoreSource, Type: call.HeadlessWorker, Program: "beta"}, Launch{})
	if _, err := s.Record(ctx, "of the core", KindFailure, Operator, CoreSource, "", "x", ""); err != nil {
		t.Fatal(err)
	}
	if got, want := itemsOf(readPanel(t, o).Waiting), []string{"of the core"}; !slices.Equal(got, want) {
		t.Errorf("the operator's items are %q, want %q", got, want)
	}
}

func TestThePanelReadsASessionThatHasShownManyQuestions(t *testing.T) {
	t.Parallel()
	o := options(t)
	s := open(t, o)
	people{t, s}.attended("desk", call.TmuxSession)
	s.show(t, "desk", "use-first", selector("The first?"))
	// So many that a read which looks the last one up for each row does not end
	// within the test run's own time limit.
	if err := s.exec(t.Context(), `WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<100000)
		INSERT INTO asks_shown (session,tool_use,text_sha,ask,at) SELECT 'desk', 'past-'||i, 'sha', (SELECT id FROM asks), 0 FROM n`); err != nil {
		t.Fatal(err)
	}
	s.show(t, "desk", "use-last", selector("The second?"), selector("The third?"))
	if got := questionsOf(readPanel(t, o)); !slices.Equal(got, []string{"desk: The second?", "desk: The third?"}) {
		t.Errorf("the open questions are %q", got)
	}
}

func TestThePanelReadsNoStoreThroughALinkHoweverItIsWritten(t *testing.T) {
	t.Parallel()
	o := options(t)
	open(t, o)
	link := filepath.Join(t.TempDir(), "link")
	if err := os.Symlink(o.Dir, link); err != nil {
		t.Fatal(err)
	}
	for _, dir := range []string{link, link + "/"} {
		if _, err := ReadPanel(t.Context(), dir, panelBusy, "alpha"); !errors.Is(err, ErrPermissions) {
			t.Errorf("the store at %q reads as %v", dir, err)
		}
	}
}

func TestAPromptWhoseQuestionsAreAllOnAScreenIsNotReadAsHeldToo(t *testing.T) {
	t.Parallel()
	o := options(t)
	s := open(t, o)
	s.records(t, SwitchOn)
	p := people{t, s}
	p.attended("desk", call.TmuxSession)
	p.mc("mc", "alpha")
	p.worker("w", "alpha", "mc")
	s.raise(t, Routing{Timer: time.Minute}, "p", KindPrompt, "w", `{"request":{"tool_name":"AskUserQuestion","input":{"questions":[`+selector("One?")+","+selector("Two?")+`]}}}`)
	s.show(t, "desk", "use-1", selector("One?"), selector("Two?"))
	r := readPanel(t, o)
	if got := questionsOf(r); !slices.Equal(got, []string{"w: One?", "w: Two?"}) || len(r.Held)+len(r.Waiting) > 0 {
		t.Errorf("the questions read %q beside the held %+v and the items %+v", got, r.Held, r.Waiting)
	}
}

func TestAWorkerWithNoBranchOnRecordKeepsItsRun(t *testing.T) {
	t.Parallel()
	o := options(t)
	s := open(t, o)
	launched(t, s, Session{ID: "a", Type: call.HeadlessWorker, Program: "alpha", Worktree: "/w"}, Launch{})
	openRun(t, s, "/w", "b", "r1", "convergence")
	if w := readPanel(t, o).Workers; len(w) != 1 || len(w[0].Points) != 1 {
		t.Errorf("the worker reads %+v", w)
	}
}
