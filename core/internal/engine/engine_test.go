//go:build !planwright_allowall

package engine

import (
	"context"
	"encoding/json"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/floor"
)

// fake judges once hold is closed; a nil hold judges at once.
type fake struct {
	name TierName
	v    *Verdict
	hold <-chan struct{}
}

func (f fake) Name() TierName { return f.name }
func (f fake) Judge(*call.Session, call.Call) *Verdict {
	if f.hold != nil {
		<-f.hold
	}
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
	synctest.Test(t, func(t *testing.T) {
		clk := clock.NewFake(time.Time{})
		hold := make(chan struct{})
		defer close(hold)
		slow := fake{TierParser, &Verdict{Outcome: Allow}, hold}
		got := make(chan Decision, 1)
		go func() { got <- New(slow).DecideWithin(t.Context(), clk, 20*time.Millisecond, row, ls) }()
		synctest.Wait()
		clk.Advance(20 * time.Millisecond)
		if d := <-got; d.Outcome != Ask || d.Class != "time-limit" {
			t.Errorf("past the limit: %+v", d)
		}
		// The clock never moves, so only the floor's deny can end this
		// decision; a second floor call would hang it.
		floorThenHang := &lateFloor{hang: hold}
		if d := New(floorThenHang).DecideWithin(t.Context(), clk, 500*time.Millisecond, row, ls); d.Outcome != Deny || d.Tier != TierFloor {
			t.Errorf("a floor act within the limit: %+v", d)
		}
		if d := New(says(TierParser, Allow)).DecideWithin(t.Context(), clk, 0, row, ls); d.Outcome == Allow {
			t.Errorf("no time at all: %+v", d)
		}
		if d := New(says(TierParser, Allow)).DecideWithin(t.Context(), clk, 5*time.Second, row, ls); d.Outcome != Allow {
			t.Errorf("within the limit: %+v", d)
		}
	})
}

// lateFloor denies at once, then hangs: the decision is known but not returned.
type lateFloor struct {
	calls int
	hang  <-chan struct{}
}

func (*lateFloor) Name() TierName { return TierFloor }
func (l *lateFloor) Judge(*call.Session, call.Call) *Verdict {
	l.calls++
	if l.calls > 1 {
		<-l.hang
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
	// The fake clock never moves, so a decision that hung would block for
	// good; the bubble reports that as a deadlock instead.
	synctest.Test(t, func(t *testing.T) {
		f := &countingFloor{}
		if d := New(f).DecideWithin(t.Context(), clock.NewFake(time.Time{}), 5*time.Second, row, ls); d.Outcome != Deny || f.calls != 1 {
			t.Errorf("%+v after %d floor calls", d, f.calls)
		}
	})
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
	synctest.Test(t, func(t *testing.T) {
		s := signalingTier{make(chan struct{}, 1)}
		if d := New(s).DecideWithin(t.Context(), clock.NewFake(time.Time{}), 0, row, ls); d.Outcome != Ask || d.Class != "time-limit" {
			t.Errorf("%+v", d)
		}
		// Every goroutine the decision started has run as far as it can.
		synctest.Wait()
		select {
		case <-s.judged:
			t.Error("a decision with no time started judging")
		default:
		}
	})
}

// A decision with no clock asks at once and judges nothing: it cannot bound
// the time, and a panicking hook would let the call through.
func TestNoClockAsks(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s := signalingTier{make(chan struct{}, 1)}
		if d := New(s).DecideWithin(t.Context(), nil, 5*time.Second, row, ls); d.Outcome != Ask || d.Class != "time-limit" {
			t.Errorf("%+v", d)
		}
		synctest.Wait()
		select {
		case <-s.judged:
			t.Error("a decision with no clock started judging")
		default:
		}
	})
}

// panickingClock panics when asked to wait.
type panickingClock struct{ clock.Clock }

func (panickingClock) After(time.Duration) <-chan time.Time { panic("no wait") }

// deafClock hands back a wait that can never end.
type deafClock struct{ clock.Clock }

func (deafClock) After(time.Duration) <-chan time.Time { return nil }

// ownClock is a clock held by pointer, as the fake is.
type ownClock struct{ at time.Time }

func (o *ownClock) Now() time.Time { return o.at }
func (o *ownClock) After(time.Duration) <-chan time.Time {
	c := make(chan time.Time, 1)
	c <- o.at
	return c
}

// A clock that cannot keep the limit asks and judges nothing, saying the
// clock is why: a nil pointer of a clock type is not a nil clock, and the
// panic it raises would let the call through.
func TestABrokenClockAsks(t *testing.T) {
	onTime := New().DecideWithin(t.Context(), clock.NewFake(time.Time{}), 0, row, ls).Reason
	for name, clk := range map[string]clock.Clock{
		"no clock":               nil,
		"a nil fake":             (*clock.Fake)(nil),
		"a nil clock of its own": (*ownClock)(nil),
		"a clock that panics":    panickingClock{},
		"a wait never ending":    deafClock{},
	} {
		synctest.Test(t, func(t *testing.T) {
			s := signalingTier{make(chan struct{}, 1)}
			d := New(s).DecideWithin(t.Context(), clk, 5*time.Second, row, ls)
			if d.Outcome != Ask || d.Class != "time-limit" || d.Reason == onTime {
				t.Errorf("%s: %+v", name, d)
			}
			synctest.Wait()
			select {
			case <-s.judged:
				t.Errorf("%s: the decision started judging", name)
			default:
			}
		})
	}
}

// A decision cancelled says it was cancelled, not timed out, and judges
// nothing.
func TestACancelledDecisionAsks(t *testing.T) {
	for _, limit := range []time.Duration{5 * time.Second, 0} {
		synctest.Test(t, func(t *testing.T) {
			s := signalingTier{make(chan struct{}, 1)}
			ctx, cancel := context.WithCancel(t.Context())
			cancel()
			d := New(s).DecideWithin(ctx, clock.NewFake(time.Time{}), limit, row, ls)
			if d.Outcome != Ask || d.Class != "cancelled" || strings.Contains(d.Reason, "time limit") {
				t.Errorf("cancelled with a %v limit: %+v", limit, d)
			}
			synctest.Wait()
			select {
			case <-s.judged:
				t.Errorf("a cancelled decision with a %v limit started judging", limit)
			default:
			}
		})
	}
}

// A decision reached as the caller cancels never allows: the select that
// reads it can find the decision and the cancellation ready together and
// take either. A deny it reached stands.
func TestADecisionReachedAsItIsCancelledNeverAllows(t *testing.T) {
	for _, o := range []Outcome{Allow, Deny} {
		var gone atomic.Bool
		ctx := unnoticed{t.Context(), &gone}
		d := New(cancelling{&gone, o}).DecideWithin(ctx, clock.NewFake(time.Time{}), 5*time.Second, row, ls)
		if o == Allow && (d.Outcome != Ask || d.Class != "cancelled") {
			t.Errorf("an allow reached as the call was cancelled: %+v", d)
		}
		if o == Deny && d.Outcome != Deny {
			t.Errorf("a deny reached as the call was cancelled: %+v", d)
		}
	}
}

// unnoticed is cancelled once gone is set, but its Done never fires, so a
// select reading it always takes the decision: the tie, every time.
type unnoticed struct {
	context.Context
	gone *atomic.Bool
}

func (unnoticed) Done() <-chan struct{} { return nil }
func (u unnoticed) Err() error {
	if u.gone.Load() {
		return context.Canceled
	}
	return nil
}

// cancelling cancels its caller's decision as it judges, then says o.
type cancelling struct {
	gone *atomic.Bool
	o    Outcome
}

func (cancelling) Name() TierName { return TierParser }
func (c cancelling) Judge(*call.Session, call.Call) *Verdict {
	c.gone.Store(true)
	return &Verdict{Outcome: c.o, Reason: "cancelling"}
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
	synctest.Test(t, func(t *testing.T) {
		h := heldTier{make(chan struct{}), make(chan struct{})}
		defer close(h.release)
		ctx, cancel := context.WithCancel(t.Context())
		go func() {
			<-h.started
			cancel()
		}()
		if d := New(h).DecideWithin(ctx, clock.NewFake(time.Time{}), time.Minute, row, ls); d.Outcome != Ask || d.Class != "cancelled" {
			t.Errorf("%+v", d)
		}
	})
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

// A call the floor refuses for more than one reason gets the same one each
// time.
func TestOneCallKeepsOneReason(t *testing.T) {
	e := New(FloorTier(floor.New()))
	for command, want := range map[string]string{
		`gh api graphql -F x=@file -f query={viery'quewer{login}}'`: "a GraphQL field is read from a file",
		`gh api graphql -F x=@file -f query="$Q"`:                   "a GraphQL field is read from a file",
		`gh api graphql -f x=y -f query="$Q"`:                       "the GraphQL query is an expansion",
	} {
		input, err := json.Marshal(map[string]string{"command": command})
		if err != nil {
			t.Fatal(err)
		}
		for range 200 {
			d := e.Decide(row, call.Call{Tool: "Bash", Input: input, Cwd: "/w/unit"})
			if d.Outcome != Ask || !strings.HasPrefix(d.Reason, want+";") {
				t.Errorf("%s: %+v, want the reason %q", command, d, want)
				break
			}
		}
	}
}
