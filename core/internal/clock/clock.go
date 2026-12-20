// Package clock is the core's time source. Code takes a Clock rather than
// reading the real one, so a test sets the time it runs at; Real is the one
// place the real clock is read.
package clock

import (
	"context"
	"sync"
	"time"
)

// Within returns ctx cancelled once limit has passed on c, at once when no
// time is left. The core takes its time from a Clock alone, so the bound is
// kept there and not by a context deadline.
func Within(ctx context.Context, c Clock, limit time.Duration) (context.Context, context.CancelFunc) {
	bounded, cancel := context.WithCancel(ctx)
	if limit <= 0 {
		cancel()
		return bounded, cancel
	}
	expired := c.After(limit)
	go func() {
		select {
		case <-expired:
			cancel()
		case <-bounded.Done():
		}
	}()
	return bounded, cancel
}

// Clock is the time source the core's code takes.
type Clock interface {
	Now() time.Time
	// After sends the clock's reading once d has passed on it.
	After(d time.Duration) <-chan time.Time
}

// Real reads the machine's clock.
type Real struct{}

// Now reads the machine's clock.
func (Real) Now() time.Time { return time.Now() }

// After sends the machine's reading once d has passed.
func (Real) After(d time.Duration) <-chan time.Time { return time.After(d) }

// Fake is a settable clock. It moves only when set or advanced, forward or
// back; a wait ends when the clock reaches its deadline.
type Fake struct {
	mu    sync.Mutex
	now   time.Time
	waits []wait
}

type wait struct {
	due time.Time
	c   chan time.Time
}

// NewFake returns a fake clock reading at.
func NewFake(at time.Time) *Fake { return &Fake{now: at} }

// Now reads the fake's time.
func (f *Fake) Now() time.Time {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.now
}

// After sends the fake's reading once it has been moved d past now; a d
// not positive sends at once.
func (f *Fake) After(d time.Duration) <-chan time.Time {
	f.mu.Lock()
	defer f.mu.Unlock()
	c := make(chan time.Time, 1)
	if d <= 0 {
		c <- f.now
		return c
	}
	f.waits = append(f.waits, wait{due: f.now.Add(d), c: c})
	return c
}

// Set moves the clock to at, ending every wait now due.
func (f *Fake) Set(at time.Time) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.setLocked(at)
}

// Advance moves the clock by d, which may be negative.
func (f *Fake) Advance(d time.Duration) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.setLocked(f.now.Add(d))
}

func (f *Fake) setLocked(at time.Time) {
	f.now = at
	kept := f.waits[:0]
	for _, w := range f.waits {
		if at.Before(w.due) {
			kept = append(kept, w)
			continue
		}
		w.c <- at
	}
	clear(f.waits[len(kept):])
	f.waits = kept
}
