package clock

import (
	"context"
	"errors"
	"runtime"
	"testing"
	"time"
)

var start = time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)

// A bound is kept on the clock it is given, not by a context deadline.
func TestABoundRunsOnItsClock(t *testing.T) {
	clk := NewFake(start)
	bounded, stop := Within(t.Context(), clk, time.Second)
	defer stop()
	clk.Advance(time.Second / 2)
	// The bound's watcher runs apart; yielding gives one that wrongly ended
	// early the turns it needs to show it.
	for range 1000 {
		runtime.Gosched()
	}
	if bounded.Err() != nil {
		t.Fatal("the bound ended before its limit")
	}
	clk.Advance(2 * time.Second)
	<-bounded.Done()
	if !errors.Is(bounded.Err(), context.Canceled) {
		t.Errorf("past its limit the bound ended with %v", bounded.Err())
	}
	early, stop := Within(t.Context(), clk, time.Hour)
	stop()
	<-early.Done()
	spent, stop := Within(t.Context(), clk, 0)
	defer stop()
	if spent.Err() == nil {
		t.Error("a bound with no time left did not end at once")
	}
}

func fired(c <-chan time.Time) (time.Time, bool) {
	select {
	case at := <-c:
		return at, true
	default:
		return time.Time{}, false
	}
}

// REQ-A1.8: a test on the fake clock reads the time it is set to, forward
// and back.
func TestFakeSetForwardAndBack(t *testing.T) {
	f := NewFake(start)
	if got := f.Now(); !got.Equal(start) {
		t.Fatalf("now %s, want %s", got, start)
	}
	f.Set(start.Add(48 * time.Hour))
	if got := f.Now(); !got.Equal(start.Add(48 * time.Hour)) {
		t.Errorf("set forward: now %s", got)
	}
	f.Set(start.Add(-time.Hour))
	if got := f.Now(); !got.Equal(start.Add(-time.Hour)) {
		t.Errorf("set back: now %s", got)
	}
	f.Advance(90 * time.Minute)
	if got := f.Now(); !got.Equal(start.Add(30 * time.Minute)) {
		t.Errorf("advanced: now %s", got)
	}
}

// A wait ends when the clock reaches its deadline, never before, and a clock
// set back does not end it.
func TestFakeAfterFiresAtItsDeadline(t *testing.T) {
	f := NewFake(start)
	c := f.After(time.Minute)
	f.Advance(59 * time.Second)
	if _, ok := fired(c); ok {
		t.Fatal("fired a second early")
	}
	f.Set(start.Add(-time.Hour))
	if _, ok := fired(c); ok {
		t.Fatal("fired on a clock set back")
	}
	f.Set(start.Add(2 * time.Minute))
	at, ok := fired(c)
	if !ok || !at.Equal(start.Add(2*time.Minute)) {
		t.Errorf("at the deadline: fired %v at %s", ok, at)
	}
}

// A wait of no time ends at once, without the clock moving.
func TestFakeAfterNoTimeFiresAtOnce(t *testing.T) {
	f := NewFake(start)
	for _, d := range []time.Duration{0, -time.Second} {
		if at, ok := fired(f.After(d)); !ok || !at.Equal(start) {
			t.Errorf("%s: fired %v at %s", d, ok, at)
		}
	}
}

// Every wait due by the new time ends, each once; one not yet due keeps
// waiting.
func TestFakeSetEndsEveryDueWaitOnce(t *testing.T) {
	f := NewFake(start)
	a, b, later := f.After(time.Second), f.After(time.Minute), f.After(time.Hour)
	f.Advance(time.Minute)
	if _, ok := fired(a); !ok {
		t.Error("the first wait did not end")
	}
	if _, ok := fired(b); !ok {
		t.Error("the second wait did not end")
	}
	if _, ok := fired(later); ok {
		t.Error("a wait not yet due ended")
	}
	f.Advance(time.Minute)
	if _, ok := fired(a); ok {
		t.Error("a wait ended twice")
	}
}

// Both clocks serve as the core's time source.
var (
	_ Clock = (*Fake)(nil)
	_ Clock = Real{}
)
