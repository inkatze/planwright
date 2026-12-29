package service

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"sync"

	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/supervisor"
)

// Waiter answers for the workers that wait.
type Waiter interface {
	// Waiting are the waits of the workers whose program has them on.
	Waiting(ctx context.Context) ([]store.Wait, error)
	// Brief is what the worker started after a wait is told, with the items
	// it gives.
	Brief(ctx context.Context, w store.Wait) (text string, given []string, err error)
}

// Started is how a worker was started, for the one that goes on after it. It
// stays in memory and in the handover between two daemons, never in the
// store: an environment may hold what no record may.
type Started struct {
	Scratch string   `json:"scratch,omitempty"`
	Dir     string   `json:"dir,omitempty"`
	Args    []string `json:"args,omitempty"`
	Env     []string `json:"env,omitempty"`
}

// Waits ends the workers that wait and starts the ones that go on after them.
// A nil one does neither.
type Waits struct {
	from Waiter

	mu      sync.Mutex
	started map[string]Started
	// parked are the workers with no process, waiting.
	parked map[string]bool
}

// NewWaits is the waits from answers for.
func NewWaits(from Waiter) *Waits {
	return &Waits{from: from, started: map[string]Started{}, parked: map[string]bool{}}
}

func (w *Waits) keep(session string, how Started) {
	if w == nil {
		return
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	w.started[session] = how
}

func (w *Waits) how(session string) (Started, bool) {
	if w == nil {
		return Started{}, false
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	how, ok := w.started[session]
	return how, ok
}

func (w *Waits) park(session string, parked bool) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if parked {
		w.parked[session] = true
	} else {
		delete(w.parked, session)
	}
}

func (w *Waits) isParked(session string) bool {
	if w == nil {
		return false
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.parked[session]
}

func (w *Waits) forget(session string) {
	if w == nil {
		return
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	delete(w.started, session)
	delete(w.parked, session)
}

func (w *Waits) allParked() []string {
	if w == nil {
		return nil
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	var out []string
	for session := range w.parked {
		out = append(out, session)
	}
	slices.Sort(out)
	return out
}

// waits is the daemon's turn over the workers that wait, beside its loop:
// ending one takes as long as the worker does.
func (d *Daemon) waits(ctx context.Context) {
	if d.o.Waits == nil {
		return
	}
	d.beside("waits", func() { d.note(ctx, "waits", d.turnWaits(ctx)) })
}

func (d *Daemon) turnWaits(ctx context.Context) error {
	live, err := d.o.Live(ctx)
	if err != nil {
		return err
	}
	var ws []store.Wait
	if live {
		if ws, err = d.o.Waits.from.Waiting(ctx); err != nil {
			return err
		}
	}
	var errs []error
	for _, session := range d.o.Waits.allParked() {
		if !slices.ContainsFunc(ws, func(w store.Wait) bool { return w.Session == session }) {
			errs = append(errs, d.giveUp(ctx, session, "what would start it is off"))
		}
	}
	for _, w := range ws {
		errs = append(errs, d.turnWait(ctx, w))
	}
	return errors.Join(errs...)
}

// turnWait takes one wait as far as it can go now. The gate is held
// throughout, so no worker is ended or started while the daemon moves.
func (d *Daemon) turnWait(ctx context.Context, w store.Wait) error {
	d.gate.RLock()
	defer d.gate.RUnlock()
	if d.closed {
		return nil
	}
	d.mu.Lock()
	o := d.workers[w.Session]
	d.mu.Unlock()
	how, known := d.o.Waits.how(w.Session)
	switch {
	case d.o.Waits.isParked(w.Session) && o == nil:
		if w.Over == "" {
			return nil
		}
		return d.goOn(ctx, w, how)
	case !w.TurnEnded:
		at, err := d.o.Store.Place(ctx, w.Session)
		if err == nil && at == "" {
			err = d.o.Store.DropWait(ctx, w.Session)
		}
		return err
	case o == nil || !known:
		return d.unstarted(ctx, w.Session, w.Reason, "this daemon does not know how it was started")
	}
	d.o.Waits.park(w.Session, true)
	if err := o.w.Stop(); err != nil {
		select {
		case <-o.w.Done():
		default:
			d.o.Waits.park(w.Session, false)
			return err
		}
	}
	<-o.idle
	return nil
}

// goOn starts the worker that goes on after a wait, in the place of the one
// that waited.
func (d *Daemon) goOn(ctx context.Context, w store.Wait, how Started) error {
	text, given, err := d.o.Waits.from.Brief(ctx, w)
	if err != nil {
		return fmt.Errorf("the brief after %s: %w", w.Session, err)
	}
	next, root := newSession(), d.install().Root
	if err := d.o.Store.TakePlace(ctx, w.Session, next, store.Launch{Scratch: how.Scratch, Root: root}, given); err != nil {
		return err
	}
	d.o.Waits.forget(w.Session)
	if err := d.startWorker(ctx, next, root, how, text); err != nil {
		ctx := context.WithoutCancel(ctx)
		return errors.Join(err, d.o.Store.Unbriefed(ctx, next, given), d.unstarted(ctx, next, w.Reason, err.Error()), d.o.Store.Collect(ctx, next))
	}
	return nil
}

// startWorker starts the worker whose row is written, and takes it in.
func (d *Daemon) startWorker(ctx context.Context, session, root string, how Started, prompt string) error {
	o := d.supervised(session)
	o.Claude = d.o.Claude
	o.Args = append(append(slices.Clone(protocol), "--session-id", session), how.Args...)
	o.Dir, o.Env = how.Dir, onRoot(how.Env, root)
	w, err := supervisor.Start(ctx, o)
	if err != nil {
		return err
	}
	var first []string
	if prompt != "" {
		first = []string{prompt}
	}
	d.o.Waits.keep(session, how)
	d.own(ctx, w, first, nil)
	return nil
}

// unstarted tells a worker's owner that its wait ends with no new worker, and
// forgets the wait.
func (d *Daemon) unstarted(ctx context.Context, session, reason, why string) error {
	set, err := d.settings(ctx)
	if err != nil {
		return err
	}
	id := fmt.Sprintf("wait-lost:%s:%d", session, d.o.Clock.Now().Unix())
	body := fmt.Sprintf("Session %s waited (%s) and is not started again: %s. Its work is yours to start.", session, reason, why)
	if _, err := d.o.Store.RaiseAbout(ctx, set.Routing, id, session, body); err != nil {
		return err
	}
	return d.o.Store.DropWait(ctx, session)
}

// giveUp ends a waiting worker's place for good.
func (d *Daemon) giveUp(ctx context.Context, session, why string) error {
	at, err := d.o.Store.Place(ctx, session)
	if err != nil {
		return err
	}
	if at != "" {
		reason := "its wait is no longer recorded"
		ws, err := d.o.Store.Waits(ctx)
		if err != nil {
			return err
		}
		for _, w := range ws {
			if w.Session == session {
				reason = w.Reason
			}
		}
		if err := d.unstarted(ctx, session, reason, why); err != nil {
			return err
		}
		if err := d.o.Store.Collect(ctx, session); err != nil {
			return err
		}
	}
	d.o.Waits.forget(session)
	return nil
}

// giveUpAll ends the place of every waiting worker of a daemon that stops.
func (d *Daemon) giveUpAll(ctx context.Context) error {
	var errs []error
	for _, session := range d.o.Waits.allParked() {
		errs = append(errs, d.giveUp(ctx, session, "the daemon stopped"))
	}
	return errors.Join(errs...)
}

// waiting are the waiting workers as this daemon gives them to the next. The
// descriptors name nothing, since there is no process to talk to.
func (w *Waits) waiting() []Handover {
	var out []Handover
	for _, session := range w.allParked() {
		how, _ := w.how(session)
		h := Handover{Started: &how, Waiting: true}
		h.Session, h.In, h.Out = session, -1, -1
		out = append(out, h)
	}
	return out
}

// takeBack takes a worker's start over from the daemon before, and reports
// whether the worker waits with no process.
func (w *Waits) takeBack(h Handover) bool {
	if w != nil && h.Started != nil {
		w.keep(h.Session, *h.Started)
		if h.Waiting {
			w.park(h.Session, true)
		}
	}
	return h.Waiting
}
