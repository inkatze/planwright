package store

import (
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"testing"
	"time"
)

// succession is a desk whose mission control launched its successor, with one
// open request and one commitment.
func succession(t *testing.T) *Store {
	t.Helper()
	s := desk(t)
	s.types(t, "mc", "Rename the page.")
	if err := s.Commit(t.Context(), Commitment{ID: "c-1", Program: "alpha", Text: "A summary each Friday."}); err != nil {
		t.Fatal(err)
	}
	if err := s.LaunchSession(t.Context(), Session{ID: "next", Type: missionControl, Program: "alpha"}, Launch{Launcher: "mc"}); err != nil {
		t.Fatal(err)
	}
	return s
}

func (s *Store) takes(t *testing.T, mode string) (Taken, error) {
	t.Helper()
	return s.TakeOver(t.Context(), "alpha", "next", mode)
}

// REQ-C1.10, control-plane REQ-J1.7: a take is refused, naming each, while an
// open request or commitment is not acknowledged by the successor, one that
// arrived after its brief among them; the name stays where it was.
func TestATakeWaitsForEachRecordToBeAcknowledged(t *testing.T) {
	s, ctx := succession(t), t.Context()
	taken, err := s.takes(t, TakeEnforce)
	if !errors.Is(err, ErrUnacknowledged) || !slices.Equal(taken.Left, []string{"request:req-1", "commitment:c-1"}) {
		t.Fatalf("taken with nothing acknowledged: %+v, %v", taken, err)
	}
	if err := s.Acknowledge(ctx, "alpha", "next", []string{"request:req-1", "commitment:c-1"}); err != nil {
		t.Fatal(err)
	}
	late := s.types(t, "mc", "And one more.")
	if taken, err = s.takes(t, TakeEnforce); !errors.Is(err, ErrUnacknowledged) || !slices.Equal(taken.Left, []string{"request:" + late.ID}) {
		t.Fatalf("taken over a later request: %+v, %v", taken, err)
	}
	if h, _ := s.Holder(ctx, "alpha"); h != "mc" {
		t.Fatalf("a refused take moved the name to %q", h)
	}
	if err := s.Acknowledge(ctx, "alpha", "next", []string{"request:" + late.ID}); err != nil {
		t.Fatal(err)
	}
	if taken, err = s.takes(t, TakeEnforce); err != nil || taken.Predecessor != "mc" || !taken.Moved || len(taken.Left) != 0 {
		t.Fatalf("not taken with each acknowledged: %+v, %v", taken, err)
	}
	if h, _ := s.Holder(ctx, "alpha"); h != "next" {
		t.Errorf("the name is with %q", h)
	}
	if taken, err = s.takes(t, TakeEnforce); err != nil || taken.Moved {
		t.Errorf("a second take: %+v, %v", taken, err)
	}
}

// REQ-C1.10: another session's acknowledgement is none of the successor's, and
// only an open record of the program can be acknowledged.
func TestAnAcknowledgementIsTheSuccessorsOwn(t *testing.T) {
	s, ctx := succession(t), t.Context()
	if err := s.Acknowledge(ctx, "alpha", "mc", []string{"request:req-1", "commitment:c-1"}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.takes(t, TakeEnforce); !errors.Is(err, ErrUnacknowledged) {
		t.Errorf("taken on the predecessor's word: %v", err)
	}
	for _, name := range []string{"request:req-9", "commitment:c-9", "req-1", "rule:r-1"} {
		if err := s.Acknowledge(ctx, "alpha", "next", []string{name}); err == nil {
			t.Errorf("%s was acknowledged", name)
		}
	}
	if err := s.Acknowledge(ctx, "beta", "next", []string{"request:req-1"}); err == nil {
		t.Error("another program's request was acknowledged")
	}
	if err := s.Acknowledge(ctx, "alpha", "nobody", []string{"request:req-1"}); err == nil {
		t.Error("a session with no row acknowledged a request")
	}
}

// REQ-C1.10: an operator record waives one record, for one take.
func TestAnOperatorRecordWaivesAnAcknowledgement(t *testing.T) {
	s, ctx := succession(t), t.Context()
	if err := s.Acknowledge(ctx, "alpha", "next", []string{"request:req-1"}); err != nil {
		t.Fatal(err)
	}
	waive := func(id, target string) {
		t.Helper()
		if err := s.exec(ctx, "INSERT INTO approvals (id,act,target,commit_sha,words,source,at) VALUES (?,?,?,'','Go on without it.','answer',?)",
			id, ActWaive, target, s.clock.Now().Unix()); err != nil {
			t.Fatal(err)
		}
	}
	waive("other", "commitment:c-2")
	if _, err := s.takes(t, TakeEnforce); !errors.Is(err, ErrUnacknowledged) {
		t.Fatalf("taken on a record for another: %v", err)
	}
	waive("this", "commitment:c-1")
	if taken, err := s.takes(t, TakeEnforce); err != nil || !taken.Moved {
		t.Fatalf("not taken over a waiver: %+v, %v", taken, err)
	}
	if s.one(t, "SELECT used IS NOT NULL FROM approvals WHERE id='this'") != "1" || s.one(t, "SELECT used IS NOT NULL FROM approvals WHERE id='other'") != "0" {
		t.Error("the take did not use the one record it rested on")
	}
}

// control-plane REQ-J1.12: in shadow a take is recorded as one that would have
// been refused, once for what was left, and refuses nothing. REQ-J1.10: under
// the kill switch it is not even judged.
func TestATakeInShadowRecordsAndRefusesNothing(t *testing.T) {
	s := succession(t)
	if taken, err := s.CheckTake(t.Context(), "alpha", "next", TakeShadow); err != nil || taken.Moved || len(taken.Left) != 2 {
		t.Fatalf("the check: %+v, %v", taken, err)
	}
	if h, _ := s.Holder(t.Context(), "alpha"); h != "mc" {
		t.Fatalf("a check moved the name to %q", h)
	}
	if taken, err := s.takes(t, TakeShadow); err != nil || !taken.Moved || len(taken.Left) != 2 {
		t.Fatalf("the take: %+v, %v", taken, err)
	}
	if got := s.one(t, "SELECT group_concat(mode||' '||records) FROM takes_refused"); got != "shadow request:req-1 commitment:c-1" {
		t.Errorf("recorded %q", got)
	}
	s = succession(t)
	if taken, err := s.takes(t, TakeOff); err != nil || !taken.Moved || len(taken.Left) != 0 || s.one(t, "SELECT count(*) FROM takes_refused") != "0" {
		t.Errorf("under the kill switch: %+v, %v", taken, err)
	}
}

// REQ-F1.6, REQ-C1.10: the take hands over the results the predecessor never
// read, once.
func TestATakeHandsOverTheUnreadInbox(t *testing.T) {
	s := succession(t)
	s.raise(t, routing("hub"), "r1", KindResult, "w", "The branch is up.")
	if got := s.delivered(t, routing("hub")); got["r1"] != "mc" {
		t.Fatalf("delivered to %v", got)
	}
	taken, err := s.takes(t, TakeShadow)
	if err != nil || len(taken.Unread) != 1 || taken.Unread[0].Body != "The branch is up." {
		t.Fatalf("handed over %+v, %v", taken.Unread, err)
	}
}

// REQ-E1.10, REQ-C1.10: an answer that comes after the successor's brief and
// is still queued at its take reaches the successor, once; one the predecessor
// was given stays its own.
func TestAnAnswerBetweenBriefAndTakeReachesTheSuccessor(t *testing.T) {
	s, ctx, rt := succession(t), t.Context(), routing("hub")
	s.records(t, SwitchOn)
	people{t, s}.attended("front", "tower")
	answered := func(id, use, question string) string {
		t.Helper()
		a := mergeAsk(id)
		a.Session, a.Question = "mc", json.RawMessage(strings.Replace(approvalQuestion, "Merge the widget change?", question, 1))
		s.ask(t, a)
		s.show(t, "front", use, string(a.Question))
		got, err := s.GiveAnswers(t.Context(), Given{Session: "front", ToolUse: use, Answers: map[string]string{question: "Not now"}})
		if err != nil || len(got) != 1 {
			t.Fatalf("answers %+v, %v", got, err)
		}
		return got[0].ID
	}
	had := answered("ap-1", "use-1", "Merge the first change?")
	if got := s.delivered(t, rt); got[had] != "mc" {
		t.Fatalf("delivered to %v", got)
	}
	late := answered("ap-2", "use-2", "Merge the second change?")
	if taken, err := s.takes(t, TakeShadow); err != nil || !taken.Moved {
		t.Fatalf("not taken: %+v, %v", taken, err)
	}
	if got := s.delivered(t, rt); got[late] != "next" || got[had] != "" {
		t.Errorf("delivered to %v, want %s to next alone", got, late)
	}
	if p, err := s.PendingAnswers(ctx, "next"); err != nil || len(p) != 0 {
		t.Errorf("pending after its delivery: %+v, %v", p, err)
	}
	if it, err := s.Item(ctx, had); err != nil || it.Owner != SessionOwner("mc") {
		t.Errorf("the answer the predecessor had: %+v, %v", it, err)
	}
	if got := s.delivered(t, rt); got[late] != "" {
		t.Errorf("delivered again: %v", got)
	}
}

// REQ-C1.10: only a mission control of the program takes its name.
func TestAWorkerTakesNoName(t *testing.T) {
	s, ctx := succession(t), t.Context()
	people{t, s}.worker("w2", "alpha", "mc")
	if taken, err := s.TakeOver(ctx, "alpha", "w2", TakeOff); err == nil {
		t.Errorf("a worker took the name: %+v", taken)
	}
	if err := s.LaunchSession(ctx, Session{ID: "other", Type: missionControl, Program: "beta"}, Launch{}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.TakeOver(ctx, "alpha", "other", TakeOff); err == nil {
		t.Error("another program's mission control took the name")
	}
}

// REQ-C1.10: what a brief lists is read from the store: a unit until one of
// its sessions completed, commitments and duties while open, live sessions
// with their owners, and the unread inbox of whoever holds the name.
func TestABriefsRecordsAreReadFromTheStore(t *testing.T) {
	s, ctx := succession(t), t.Context()
	unit := func(id, unit, branch string) {
		t.Helper()
		if err := s.LaunchSession(ctx, Session{ID: id, Type: "headless-worker", Program: "alpha", Unit: unit, Branch: branch}, Launch{Launcher: "mc"}); err != nil {
			t.Fatal(err)
		}
	}
	unit("u1", "demo/1", "b1")
	unit("u2", "demo/2", "b2")
	if err := errors.Join(s.Complete(ctx, "u1"), s.Collect(ctx, "u2")); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(time.Second)
	unit("u3", "demo/2", "b3")
	units, err := s.OpenUnits(ctx, "alpha")
	if err != nil || len(units) != 1 || units[0].Unit != "demo/2" || units[0].Branch != "b3" {
		t.Errorf("open units %+v, %v", units, err)
	}
	if err := s.exec(ctx, "INSERT INTO duties (id,program,text,state,due,at) VALUES ('d1','alpha','Sweep.','open',60,1),('d2','alpha','Old.','done',NULL,1),('d3','beta','Not here.','open',NULL,1)"); err != nil {
		t.Fatal(err)
	}
	duties, err := s.Duties(ctx, "alpha")
	if err != nil || len(duties) != 1 || duties[0].ID != "d1" || !duties[0].Due.Equal(time.Unix(60, 0)) {
		t.Errorf("duties %+v, %v", duties, err)
	}
	if err := s.CloseCommitment(ctx, "alpha", "c-1", ""); err == nil {
		t.Error("a commitment closed on nothing")
	}
	if err := s.CloseCommitment(ctx, "beta", "c-1", "pull:acme/widgets#7"); err == nil {
		t.Error("another program closed the commitment")
	}
	if cs, err := s.Commitments(ctx, "alpha"); err != nil || len(cs) != 1 || cs[0].Text != "A summary each Friday." {
		t.Errorf("commitments %+v, %v", cs, err)
	}
	if err := s.CloseCommitment(ctx, "alpha", "c-1", "pull:acme/widgets#7"); err != nil {
		t.Fatal(err)
	}
	if cs, _ := s.Commitments(ctx, "alpha"); len(cs) != 0 {
		t.Errorf("still open: %+v", cs)
	}
	live, err := s.LiveSessions(ctx, "alpha")
	var got []string
	for _, l := range live {
		got = append(got, l.ID+"<"+l.Owner+l.OwnerRole)
	}
	if err != nil || strings.Join(got, " ") != "mc< next<alpha u1<alpha u3<alpha w<alpha" {
		t.Errorf("live sessions %q, %v", got, err)
	}
	s.raise(t, routing("hub"), "r1", KindResult, "w", "The branch is up.")
	in, err := s.UnreadFor(ctx, "alpha")
	if err != nil || len(in) != 1 || in[0].ID != "r1" {
		t.Errorf("unread %+v, %v", in, err)
	}
}

// REQ-C1.10: the brief before this one is kept to be compared with.
func TestABriefIsKeptForTheNext(t *testing.T) {
	s, ctx := desk(t), t.Context()
	if was, err := s.PutBrief(ctx, "program:alpha", "one"); err != nil || was != "" {
		t.Fatalf("a first brief follows %q, %v", was, err)
	}
	if was, err := s.PutBrief(ctx, "program:alpha", "two"); err != nil || was != "one" {
		t.Errorf("the second follows %q, %v", was, err)
	}
	if b, err := s.Brief(ctx, "program:alpha"); err != nil || b != "two" {
		t.Errorf("kept %q, %v", b, err)
	}
	if b, err := s.Brief(ctx, "program:beta"); err != nil || b != "" {
		t.Errorf("another program's %q, %v", b, err)
	}
}
