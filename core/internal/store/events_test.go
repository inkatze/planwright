package store

import (
	"errors"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"
)

func deliver(EventPrior) Verdict { return Verdict{} }

func drop(reason string) func(EventPrior) Verdict {
	return func(EventPrior) Verdict { return Verdict{Drop: reason} }
}

func prEvent(session, version string, seq int64) Event {
	return Event{Session: session, Kind: "ci", Subject: "pr:12", Version: version, Seq: seq, Class: "routine", Body: "checks changed"}
}

func (s *Store) gate(t *testing.T, ev Event, judge func(EventPrior) Verdict) EventPrior {
	t.Helper()
	var prior EventPrior
	_, err := s.GateEvent(t.Context(), ev, func(p EventPrior) Verdict { prior = p; return judge(p) })
	if err != nil {
		t.Fatal(err)
	}
	return prior
}

// control-plane REQ-D1.1: every event is keyed by its kind, its subject and
// the subject's version, with the subject's sequence, and judged against
// what the store last applied for them.
func TestAnEventIsJudgedAgainstItsSubjectsLast(t *testing.T) {
	s := open(t, options(t))
	if prior := s.gate(t, prEvent("w", "aaa", 1), deliver); prior.Known {
		t.Errorf("a first event has a prior: %+v", prior)
	}
	fake(s).Advance(time.Minute)
	prior := s.gate(t, prEvent("w", "bbb", 2), deliver)
	if !prior.Known || prior.Version != "aaa" || prior.Seq != 1 || prior.Since != time.Minute {
		t.Errorf("the prior is %+v", prior)
	}
	// Another kind or another subject has a sequence of its own.
	other := prEvent("w", "bbb", 1)
	other.Subject = "pr:13"
	if prior := s.gate(t, other, deliver); prior.Known {
		t.Errorf("another subject shares a prior: %+v", prior)
	}
	// A dropped event moves nothing its subject is judged by.
	s.gate(t, prEvent("w", "ccc", 9), drop("stale"))
	if prior := s.gate(t, prEvent("w", "ddd", 3), deliver); prior.Version != "bbb" || prior.Seq != 2 {
		t.Errorf("a drop moved the subject to %+v", prior)
	}
	if got := s.one(t, "SELECT count(*) FROM events"); got != "4" {
		t.Errorf("%s events stored, want the 4 delivered", got)
	}
}

// control-plane REQ-D1.4: a drop is counted by its reason and subject kind
// with the key and no payload.
func TestADropIsCountedWithItsKeyAndNoPayload(t *testing.T) {
	s := open(t, options(t))
	ev := prEvent("w", "aaa", 1)
	ev.Body = "a payload nobody should read here"
	s.gate(t, ev, drop("repeat"))
	s.gate(t, ev, drop("repeat"))
	s.gate(t, prEvent("w", "aaa", 0), drop("off-order"))
	drops, err := s.Drops(t.Context(), epoch.Add(-time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	want := []DropCount{{Reason: "off-order", SubjectKind: "pr", Class: "routine", Count: 1}, {Reason: "repeat", SubjectKind: "pr", Class: "routine", Count: 2}}
	if !slices.Equal(drops, want) {
		t.Errorf("counted %+v, want %+v", drops, want)
	}
	rows := s.one(t, "SELECT group_concat(reason||kind||subject||version||seq) FROM event_drops")
	if !strings.Contains(rows, "repeatcipr:12aaa1") || strings.Contains(rows, "payload") {
		t.Errorf("the ledger holds %q", rows)
	}
	if got := s.one(t, "SELECT count(*) FROM events"); got != "0" {
		t.Errorf("a dropped event was stored: %s", got)
	}
}

// control-plane REQ-D1.6: the gate is told which of the requests an event
// carries the ledger still holds open.
func TestAnEventsRequestsAreReadFromTheLedger(t *testing.T) {
	s := open(t, options(t))
	for _, id := range []string{"r1", "r2"} {
		if err := s.OpenProduct(t.Context(), WorkProduct{Kind: Request, ID: id, Program: "alpha", Text: "look at the build"}); err != nil {
			t.Fatal(err)
		}
	}
	ev := prEvent("w", "aaa", 1)
	ev.Requests = []string{"r1", "r2", "r9"}
	if prior := s.gate(t, ev, deliver); !slices.Equal(prior.OpenRequests, []string{"r1", "r2", "r9"}) {
		t.Errorf("open: %v; a request the ledger does not hold is not shown closed", prior.OpenRequests)
	}
	if err := s.CloseProduct(t.Context(), Request, "r1", ""); err == nil {
		t.Error("a request closed with no evidence")
	}
	if err := s.CloseProduct(t.Context(), Request, "r1", "merged as abc"); err != nil {
		t.Fatal(err)
	}
	ev.Requests = []string{"r1"}
	if prior := s.gate(t, ev, deliver); len(prior.OpenRequests) != 0 {
		t.Errorf("a closed request is open: %v", prior.OpenRequests)
	}
	if err := s.CloseProduct(t.Context(), Request, "none", "x"); err == nil {
		t.Error("closed a request the ledger does not hold")
	}
}

// control-plane REQ-D1.5, REQ-D1.6: routine events inside one window wake a
// session once, with every request they carry, and are counted as coalesced,
// not dropped; a session with nothing waiting is not woken.
func TestRoutineEventsCoalesceIntoOneWake(t *testing.T) {
	s := open(t, options(t))
	const window = 5 * time.Minute
	wake := func(session string) *Wake {
		t.Helper()
		w, err := s.Wake(t.Context(), session, window)
		if err != nil {
			t.Fatal(err)
		}
		return w
	}
	if w := wake("w"); w != nil {
		t.Errorf("a session with nothing waiting was woken: %+v", w)
	}
	s.gate(t, prEvent("w", "v0", 1), deliver)
	if w := wake("w"); w == nil || len(w.Events) != 1 {
		t.Fatalf("the first routine event's wake: %+v", w)
	}
	for i, req := range []string{"r1", "r2"} {
		ev := prEvent("w", req, int64(i+2))
		ev.Requests = []string{req}
		s.gate(t, ev, deliver)
	}
	s.gate(t, prEvent("other", "x", 9), deliver)
	if w := wake("w"); w != nil {
		t.Errorf("woken twice inside one window: %+v", w)
	}
	fake(s).Advance(window)
	w := wake("w")
	if w == nil || len(w.Events) != 2 || !slices.Equal(w.Requests, []string{"r1", "r2"}) || w.Coalesced != 1 {
		t.Fatalf("the next window's wake: %+v", w)
	}
	fake(s).Advance(window)
	if w := wake("w"); w != nil {
		t.Errorf("woken again by the clock alone: %+v", w)
	}
	// An event that is not routine wakes its session at once.
	urgent := prEvent("w", "fail", 10)
	urgent.Class = "failure"
	s.gate(t, prEvent("w", "again", 9), deliver)
	wake("w")
	s.gate(t, urgent, deliver)
	if w := wake("w"); w == nil || len(w.Events) != 1 {
		t.Errorf("a failure waited for the window: %+v", w)
	}
	if got := s.one(t, "SELECT count(*) FROM event_drops"); got != "0" {
		t.Errorf("coalescing counted %s drops", got)
	}
}

// An event with no kind, subject or class is refused, not stored unkeyed.
func TestAnUnkeyedEventIsRefused(t *testing.T) {
	s := open(t, options(t))
	for _, spoil := range []func(*Event){
		func(e *Event) { e.Kind = "" }, func(e *Event) { e.Subject = "" }, func(e *Event) { e.Class = "" },
		func(e *Event) { e.Subject = "twelve" },
	} {
		ev := prEvent("w", "aaa", 1)
		spoil(&ev)
		if _, err := s.GateEvent(t.Context(), ev, deliver); err == nil {
			t.Errorf("stored %+v", ev)
		}
	}
	if _, err := s.GateEvent(t.Context(), prEvent("w", "aaa", 1), nil); err == nil || errors.Is(err, ErrBusy) {
		t.Errorf("an event passed no gate: %v", err)
	}
}

// Control-plane REQ-D1.6: a gate that drops more than its share of a class
// says so, once for the span, and a few events are no share of anything.
func TestAnOverKeenGateSaysSo(t *testing.T) {
	s := open(t, options(t))
	since := s.clock.Now()
	gate := func(n int, drop string) {
		t.Helper()
		_, err := s.GateEvent(t.Context(), Event{Session: "w", Kind: "ci", Subject: "pr:" + drop + strconv.Itoa(n), Version: "a", Seq: int64(n),
			Class: RoutineEvent, Body: "x"}, func(EventPrior) Verdict { return Verdict{Drop: drop} })
		if err != nil {
			t.Fatal(err)
		}
	}
	report := func(share int) bool {
		t.Helper()
		said, err := s.ReportOverKeen(t.Context(), "mc", RoutineEvent, since, share, 4)
		if err != nil {
			t.Fatal(err)
		}
		return said
	}
	gate(1, "stale")
	gate(2, "stale")
	gate(3, "stale")
	if report(50) {
		t.Error("three events were enough to report")
	}
	gate(4, "")
	if report(75) {
		t.Error("a share that was only reached was reported")
	}
	if !report(74) || report(74) {
		t.Error("a passed share is reported once")
	}
	w, err := s.Wake(t.Context(), "mc", time.Hour)
	if err != nil || w == nil || len(w.Events) != 1 || w.Events[0].Kind != KindEventGate {
		t.Errorf("woke on %+v, %v", w, err)
	}
}
