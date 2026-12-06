//go:build !planwright_allowall

package engine

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
)

type fake struct {
	name  TierName
	v     *Verdict
	delay time.Duration
}

func (f fake) Name() TierName { return f.name }
func (f fake) Judge(*call.Session, call.Call) *Verdict {
	time.Sleep(f.delay)
	return f.v
}

func says(n TierName, o Outcome) fake {
	return fake{name: n, v: &Verdict{Outcome: o, Reason: string(n)}}
}

var (
	row = &call.Session{ID: "s", Type: call.HeadlessWorker, Owner: "mc"}
	ls  = call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":"ls"}`)}
)

// REQ-D1.2: where two tiers disagree, the earlier one decides, whatever order
// they were registered in.
func TestTierOrder(t *testing.T) {
	order := []TierName{TierFloor, TierVerb, TierSandbox, TierParser}
	for i, first := range order {
		for _, second := range order[i+1:] {
			d := New(says(second, Allow), says(first, Deny)).Decide(row, ls)
			if d.Outcome != Deny || d.Tier != first {
				t.Errorf("%s over %s: %+v", first, second, d)
			}
			d = New(fake{name: first}, says(second, Deny)).Decide(row, ls)
			if d.Outcome != Deny || d.Tier != second {
				t.Errorf("%s passing to %s: %+v", first, second, d)
			}
		}
	}
	if d := New(says(TierFloor, Allow), says(TierVerb, Allow)).Decide(row, ls); d.Outcome != Ask {
		t.Errorf("a floor verdict allowed: %+v", d)
	}
}

// REQ-A1.3, REQ-D1.1: unreadable, unknown and rowless calls ask, even under a
// tier that would allow them.
func TestUnreadableInputAsks(t *testing.T) {
	e := New(says(TierVerb, Allow), says(TierSandbox, Allow), says(TierParser, Allow))
	for name, c := range map[string]struct {
		row *call.Session
		c   call.Call
	}{
		"no row":               {nil, ls},
		"a row with no id":     {&call.Session{Type: call.Tower}, ls},
		"an unknown type":      {&call.Session{ID: "s", Type: "wizard"}, ls},
		"no type":              {&call.Session{ID: "s"}, ls},
		"no tool":              {row, call.Call{Input: ls.Input}},
		"no input":             {row, call.Call{Tool: "Bash"}},
		"input that is cut":    {row, call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":`)}},
		"input that is binary": {row, call.Call{Tool: "Bash", Input: json.RawMessage("\x00\xff")}},
	} {
		if d := e.Decide(c.row, c.c); d.Outcome != Ask || d.Reason == "" {
			t.Errorf("%s: %+v", name, d)
		}
	}
	odd := fake{name: TierVerb, v: &Verdict{Outcome: "sure"}}
	if d := New(odd, says(TierParser, Allow)).Decide(row, ls); d.Outcome != Ask {
		t.Errorf("an unknown verdict: %+v", d)
	}
	if d := New().Decide(row, ls); d.Outcome != Ask || d.Owner != "mc" {
		t.Errorf("no tier: %+v", d)
	}
}

// REQ-D1.1: every session type is decided, and the floor needs no row.
func TestEverySessionTypeIsDecided(t *testing.T) {
	e := New(says(TierParser, Allow))
	for _, k := range []string{call.HeadlessWorker, call.TmuxSession, call.Tower, call.MissionControl, call.Subagent} {
		if d := e.Decide(&call.Session{ID: "s", Type: k}, ls); d.Outcome != Allow {
			t.Errorf("%s: %+v", k, d)
		}
	}
	if d := New(says(TierFloor, Deny)).Decide(nil, ls); d.Outcome != Deny || d.Tier != TierFloor {
		t.Errorf("the floor without a row: %+v", d)
	}
}

func TestDigestCoversTheInputs(t *testing.T) {
	base := Digest(row, ls)
	if base != Digest(row, ls) {
		t.Error("the digest is not stable")
	}
	other := *row
	other.Branch = "b"
	policy := *row
	policy.Policy = map[string]string{"merge_policy": "human"}
	for name, d := range map[string]string{
		"row":    Digest(&other, ls),
		"policy": Digest(&policy, ls),
		"paths":  Digest(row, call.Call{Tool: "Bash", Input: ls.Input, Paths: map[string]string{"/a": "/b"}}),
		"tool":   Digest(row, call.Call{Tool: "Read", Input: ls.Input}),
		"input":  Digest(row, call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":"ls "}`)}),
		"cwd":    Digest(row, call.Call{Tool: "Bash", Input: ls.Input, Cwd: "/"}),
		"none":   Digest(nil, ls),
	} {
		if d == base {
			t.Errorf("the digest ignores the %s", name)
		}
	}
	if d := New().Decide(row, ls); d.Digest != base {
		t.Error("a decision carries another digest")
	}
}

// REQ-B1.9: a decision past its time limit asks and never allows.
func TestTimeLimitNeverAllows(t *testing.T) {
	slow := fake{TierParser, &Verdict{Outcome: Allow}, 300 * time.Millisecond}
	if d := New(slow).DecideContext(within(t, 20*time.Millisecond), row, ls); d.Outcome != Ask || d.Class != "time-limit" {
		t.Errorf("past the limit: %+v", d)
	}
	// The floor's deny is sent within microseconds of the call; the margin
	// against the limit is wide so a loaded machine cannot reorder them.
	floorThenSlow := &lateFloor{}
	if d := New(floorThenSlow).DecideContext(within(t, 500*time.Millisecond), row, ls); d.Outcome != Deny || d.Tier != TierFloor {
		t.Errorf("a floor act past the limit: %+v", d)
	}
	if d := New(says(TierParser, Allow)).DecideContext(within(t, 0), row, ls); d.Outcome == Allow {
		t.Errorf("no time at all: %+v", d)
	}
	if d := New(says(TierParser, Allow)).DecideContext(within(t, 5*time.Second), row, ls); d.Outcome != Allow {
		t.Errorf("within the limit: %+v", d)
	}
}

// lateFloor denies at once, then hangs: the decision is known but not returned.
type lateFloor struct{ calls int }

func (*lateFloor) Name() TierName { return TierFloor }
func (l *lateFloor) Judge(*call.Session, call.Call) *Verdict {
	l.calls++
	if l.calls > 1 {
		time.Sleep(3 * time.Second)
	}
	return &Verdict{Outcome: Deny, Class: "merge"}
}

// A tier list the engine cannot order is a programming error, refused at
// construction rather than decided around.
func TestNewRefusesTiersItCannotOrder(t *testing.T) {
	for name, tiers := range map[string][]Tier{
		"two of one name": {says(TierParser, Ask), says(TierParser, Deny)},
		"an unknown tier": {says("mystery", Ask)},
	} {
		func() {
			defer func() {
				if recover() == nil {
					t.Errorf("%s: New accepted it", name)
				}
			}()
			New(tiers...)
		}()
	}
}

// Only an ask leaves the call with an owner; a settled decision names none.
func TestOnlyAnAskHasAnOwner(t *testing.T) {
	for o, want := range map[Outcome]string{Ask: "mc", Deny: "", Allow: ""} {
		if d := New(says(TierParser, o)).Decide(row, ls); d.Owner != want {
			t.Errorf("%s: owner %q, want %q", o, d.Owner, want)
		}
	}
}

// countingFloor denies, and counts how often it is asked.
type countingFloor struct{ calls int }

func (*countingFloor) Name() TierName { return TierFloor }
func (c *countingFloor) Judge(*call.Session, call.Call) *Verdict {
	c.calls++
	return &Verdict{Outcome: Deny, Class: "merge"}
}

// A bounded decision judges each tier once: the floor is the first tier, and
// its deny ends the decision.
func TestABoundedDecisionRunsTheFloorOnce(t *testing.T) {
	f := &countingFloor{}
	if d := New(f).DecideContext(within(t, 5*time.Second), row, ls); d.Outcome != Deny || f.calls != 1 {
		t.Errorf("%+v after %d floor calls", d, f.calls)
	}
}

// signalingTier reports each judgement on a channel.
type signalingTier struct{ judged chan struct{} }

func (signalingTier) Name() TierName { return TierParser }
func (s signalingTier) Judge(*call.Session, call.Call) *Verdict {
	s.judged <- struct{}{}
	return &Verdict{Outcome: Allow}
}

// A decision with no time at all asks at once and judges nothing.
func TestNoTimeJudgesNothing(t *testing.T) {
	s := signalingTier{make(chan struct{}, 1)}
	if d := New(s).DecideContext(within(t, 0), row, ls); d.Outcome != Ask || d.Class != "time-limit" {
		t.Errorf("%+v", d)
	}
	select {
	case <-s.judged:
		t.Error("a decision with no time started judging")
	case <-time.After(200 * time.Millisecond):
	}
}

// A decision given no deadline asks at once rather than waiting unbounded,
// and one cancelled says it was cancelled, not timed out.
func TestAnUnboundedOrCancelledDecisionAsks(t *testing.T) {
	s := signalingTier{make(chan struct{}, 1)}
	if d := New(s).DecideContext(context.Background(), row, ls); d.Outcome != Ask || d.Class != "time-limit" {
		t.Errorf("no deadline: %+v", d)
	}
	select {
	case <-s.judged:
		t.Error("a decision with no deadline started judging")
	default:
	}
	ctx, cancel := context.WithCancel(within(t, 5*time.Second))
	cancel()
	d := New(says(TierParser, Allow)).DecideContext(ctx, row, ls)
	if d.Outcome != Ask || d.Class != "cancelled" || strings.Contains(d.Reason, "time limit") {
		t.Errorf("cancelled: %+v", d)
	}
	unbounded, stop := context.WithCancel(context.Background())
	stop()
	if d := New(says(TierParser, Allow)).DecideContext(unbounded, row, ls); d.Outcome != Ask || d.Class != "cancelled" {
		t.Errorf("cancelled with no deadline: %+v", d)
	}
}

// heldTier judges only once it is released, saying when it has started.
type heldTier struct{ started, release chan struct{} }

func (heldTier) Name() TierName { return TierParser }
func (h heldTier) Judge(*call.Session, call.Call) *Verdict {
	close(h.started)
	<-h.release
	return &Verdict{Outcome: Allow}
}

// A cancel that lands while a tier is judging is named a cancel, not a time
// limit.
func TestACancelWhileJudgingIsNamedACancel(t *testing.T) {
	h := heldTier{make(chan struct{}), make(chan struct{})}
	defer close(h.release)
	ctx, cancel := context.WithCancel(within(t, time.Minute))
	go func() {
		<-h.started
		cancel()
	}()
	if d := New(h).DecideContext(ctx, row, ls); d.Outcome != Ask || d.Class != "cancelled" {
		t.Errorf("%+v", d)
	}
}

// within is a context done after limit, or already done when limit is not
// positive.
func within(t *testing.T, limit time.Duration) context.Context {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), limit)
	t.Cleanup(cancel)
	return ctx
}

type verbTier struct{ verbs []string }

func (verbTier) Name() TierName                          { return TierVerb }
func (verbTier) Judge(*call.Session, call.Call) *Verdict { return nil }
func (v verbTier) Verbs() []string                       { return v.verbs }

// REQ-H1.6: the must-allow check asks the engine which typed verbs it has; a
// tier that offers none adds none.
func TestVerbsAreTheTiersOwn(t *testing.T) {
	if vs := New(says(TierFloor, Deny)).Verbs(); len(vs) != 0 {
		t.Errorf("an engine with no verb tier offers %v", vs)
	}
	vs := New(says(TierFloor, Deny), verbTier{[]string{"push", "message"}}).Verbs()
	if len(vs) != 2 || vs[0] != "message" || vs[1] != "push" {
		t.Errorf("verbs %v, want [message push]", vs)
	}
}
