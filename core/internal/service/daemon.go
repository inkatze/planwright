package service

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"os"
	"slices"
	"sync"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/supervisor"
)

// Install is a planwright install: its root and its version.
type Install struct {
	Root    string
	Version string
}

// Settings are what the daemon reads from the settings layers.
type Settings struct {
	// Bound is how long an item may wait for its delivery.
	Bound time.Duration
	// Duty is how often the store's upkeep runs, and Update how often the
	// daemon looks for a new install.
	Duty    time.Duration
	Update  time.Duration
	Routing store.Routing
	// Snapshot is how often the store is copied, and Retention what each
	// table keeps.
	Snapshot  time.Duration
	Retention map[string]store.Limit
}

// Options are what a daemon runs with. Each is required but Scope, Brief, Waits
// and Claude; with no Claude the daemon launches no worker.
type Options struct {
	Store *store.Store
	Clock clock.Clock
	// Install is the one this daemon runs from.
	Install  Install
	Settings func(ctx context.Context) (Settings, error)
	// Allowed reports whether the operator's yes stands, and Live whether
	// service mode's live switch is on, or why neither can be told.
	Allowed func(ctx context.Context) (bool, error)
	Live    func(ctx context.Context) (bool, error)
	// Judge decides a hook payload as direct mode does, writing nothing.
	Judge  func(ctx context.Context, payload []byte) (Decision, error)
	Notify Notify
	// Installed reads the install new sessions get, and Verify proves that
	// one can go on as this daemon.
	Installed func(ctx context.Context) (Install, error)
	Verify    func(ctx context.Context, i Install) error
	// Checkout is a daemon run from a checkout: no session is stale for being
	// on an install instead.
	Checkout bool
	// Brief gives a launch's prompt as its worker is to read it, or refuses
	// the launch; nil gives every prompt as it is.
	Brief func(ctx context.Context, l Launch) (string, error)
	// Waits ends the workers that wait, and starts those that go on; nil does neither.
	Waits *Waits
	// Claude is the installed claude's absolute path.
	Claude string
	// Scope is the control group scope a session's worker runs in; nil on a
	// host that has none.
	Scope func(session string) supervisor.Scope
	// Grace is how long a worker has to end once told to.
	Grace time.Duration
	// Log takes one line about something that went wrong.
	Log func(line string)
}

// End is why Run returned with no error.
type End int

const (
	// Stopped is a daemon told to stop.
	Stopped End = iota
	// Disallowed is a daemon whose operator's yes no longer stands.
	Disallowed
	// Moved is a daemon that found a new install to go on from.
	Moved
)

// Daemon is one running daemon.
type Daemon struct {
	o     Options
	since time.Time

	mu      sync.Mutex
	workers map[string]*owned
	failing map[string]string
	// ran are the sessions of every worker the daemon has run, whose items it
	// carries with the switch off.
	ran map[string]bool
	// unretired are workers that ended with their rows not yet retired.
	unretired map[string]bool
	// set is nil until the settings have been read once.
	set *Settings
	// installed is the install the last look found, and next the one to move
	// to.
	installed Install
	next      Install
	running   map[string]bool
	live      bool
	checks    sync.WaitGroup

	// gate is held to launch a worker, and closed while the workers are given
	// up or stopped, so none starts in no one's hands.
	gate   sync.RWMutex
	closed bool

	duty, read, update time.Time
}

// New makes a daemon; a missing option is an error.
func New(o Options) (*Daemon, error) {
	if o.Store == nil || o.Clock == nil || o.Settings == nil || o.Allowed == nil || o.Live == nil || o.Judge == nil ||
		o.Notify == nil || o.Installed == nil || o.Verify == nil || o.Log == nil || o.Install.Root == "" || o.Grace <= 0 {
		return nil, errors.New("service: a daemon needs its store, clock, install, settings, switch, engine, notification seam and grace")
	}
	return &Daemon{o: o, since: o.Clock.Now(), workers: map[string]*owned{}, failing: map[string]string{},
		ran: map[string]bool{}, unretired: map[string]bool{}, running: map[string]bool{}}, nil
}

// Run serves calls on ln and takes a turn often enough to keep the delivery
// bound, until ctx ends, the operator's yes is withdrawn or a new install is
// found. It closes ln, and leaves the workers running.
func (d *Daemon) Run(ctx context.Context, ln *Listener) (End, Install, error) {
	set, err := d.settings(ctx)
	if err != nil {
		return Stopped, Install{}, errors.Join(err, ln.Close())
	}
	if d.read.IsZero() {
		d.read = d.o.Clock.Now()
	}
	served := make(chan error, 1)
	// What a turn leaves running beside the loop ends with it.
	calls, stop := context.WithCancel(ctx)
	go func() { served <- d.serve(calls, ln) }()
	end := func(why End, to Install, err error) (End, Install, error) {
		err = errors.Join(err, ln.Close())
		stop()
		err = errors.Join(err, <-served)
		d.checks.Wait()
		return why, to, err
	}
	for {
		why, to, over := d.turn(calls, set)
		if over {
			return end(why, to, nil)
		}
		if set, err = d.settings(ctx); err != nil {
			return end(Stopped, Install{}, err)
		}
		select {
		case <-ctx.Done():
			return end(Stopped, Install{}, nil)
		case err := <-served:
			served <- nil
			return end(Stopped, Install{}, fmt.Errorf("service: the socket stopped taking calls: %w", err))
		case <-d.o.Clock.After(set.Bound / 2):
		}
	}
}

// settings are the last ones read, read now when none have been.
func (d *Daemon) settings(ctx context.Context) (Settings, error) {
	d.mu.Lock()
	set := d.set
	d.mu.Unlock()
	if set != nil {
		return *set, nil
	}
	return d.reread(ctx)
}

// reread reads the settings again; when they cannot be read the last ones
// stay in force.
func (d *Daemon) reread(ctx context.Context) (Settings, error) {
	set, err := d.o.Settings(ctx)
	d.note(ctx, "settings", err)
	d.mu.Lock()
	defer d.mu.Unlock()
	if err == nil {
		d.set = &set
	} else if d.set != nil {
		return *d.set, nil
	}
	return set, err
}

// turn is one round of the daemon's work, and says whether it is its last.
// One part failing keeps no other from running.
func (d *Daemon) turn(ctx context.Context, set Settings) (End, Install, bool) {
	allowed, err := d.o.Allowed(ctx)
	d.report("capability", err)
	if err == nil && !allowed {
		return Disallowed, Install{}, true
	}
	live, err := d.o.Live(ctx)
	d.report("live-switch", err)
	d.mu.Lock()
	d.live = live
	next, installed := d.next, d.installed.Root
	d.next = Install{}
	d.mu.Unlock()
	if next.Root != "" {
		return Moved, next, true
	}
	now := d.o.Clock.Now()
	if !now.Before(d.update) {
		d.update = now.Add(set.Update)
		d.look(ctx)
	}
	d.retire(ctx)
	switch {
	case live && !now.Before(d.duty.Add(set.Duty)):
		if d.beside("duties", func() { d.duties(ctx) }) {
			d.duty, d.read = now, now
		}
	case !now.Before(d.read.Add(set.Duty)):
		if d.beside("settings", func() { _, _ = d.reread(ctx) }) {
			d.read = now
		}
	}
	// Off, it acts for the workers it runs and those it ran alone: no one else
	// carries what they raised.
	rt := set.Routing
	if !live {
		if rt.Sources = d.sessions(); len(rt.Sources) == 0 {
			return 0, Install{}, false
		}
	}
	d.report("inbox", Pass(ctx, d.o.Store, rt, d.deliver))
	d.beside("pushes", func() { d.note(ctx, "pushes", Push(ctx, d.o.Store, rt, d.o.Notify)) })
	d.answerWorkers()
	d.waits(ctx)
	if live && installed != "" && !d.o.Checkout {
		_, err := d.o.Store.RaiseStaleRoots(ctx, rt, installed)
		d.report("stale-roots", err)
	}
	return 0, Install{}, false
}

// beside runs one part of a turn beside the loop, which delivers within its
// bound however long that part takes. A part still running is not run twice.
func (d *Daemon) beside(part string, f func()) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.running[part] {
		return false
	}
	d.running[part] = true
	d.checks.Go(func() {
		defer func() {
			d.mu.Lock()
			defer d.mu.Unlock()
			delete(d.running, part)
		}()
		f()
	})
	return true
}

// duties is the store's upkeep. No turn over a live switch is among them: a
// turn names its slice, and waits for the fixes that slice's go-live lists,
// which no timer can tell.
func (d *Daemon) duties(ctx context.Context) {
	set, err := d.reread(ctx)
	if err != nil {
		return
	}
	_, err = d.o.Store.SnapshotIfDue(ctx, set.Snapshot)
	d.note(ctx, "snapshot", err)
	for _, table := range slices.Sorted(maps.Keys(set.Retention)) {
		_, err := d.o.Store.Prune(ctx, table, set.Retention[table])
		d.note(ctx, "retention of "+table, err)
	}
}

// look checks for a new install beside the loop, since proving one can be
// slow. The next turn finds what it found.
func (d *Daemon) look(ctx context.Context) {
	d.beside("update", func() {
		at, err := d.o.Installed(ctx)
		// The same root under another version is an install whose executable
		// arrived after this daemon started on the last verified one.
		moved := err == nil && at.Root != "" && at != d.o.Install
		if moved {
			err = d.o.Verify(ctx, at)
		}
		if err != nil {
			err = d.staying(err)
		} else if !moved {
			d.report(moveDuty, nil)
		}
		d.note(ctx, "update", err)
		d.mu.Lock()
		defer d.mu.Unlock()
		if at.Root != "" {
			// What new sessions start on, whether or not its executable is
			// one the daemon can move to yet.
			d.installed = at
		}
		if moved && err == nil {
			d.next = at
		}
	})
}

// install is the one new sessions start on: the installed one, or the
// daemon's own until it has looked.
func (d *Daemon) install() Install {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.installed.Root == "" {
		return d.o.Install
	}
	return d.installed
}

// report keeps each duty's last failure for the doctor and logs it once, not
// at every turn it lasts.
func (d *Daemon) report(duty string, err error) {
	d.mu.Lock()
	last := d.failing[duty]
	if err == nil {
		delete(d.failing, duty)
	} else {
		d.failing[duty] = err.Error()
	}
	d.mu.Unlock()
	if err != nil && last != err.Error() {
		d.o.Log(duty + ": " + err.Error())
	}
}

// note is report for a part run beside the loop: one the daemon's own end cut
// short did not fail.
func (d *Daemon) note(ctx context.Context, duty string, err error) {
	if err == nil || ctx.Err() == nil {
		d.report(duty, err)
	}
}

// moveDuty names a move onto a new install among the failing duties.
const moveDuty = "move"

func (d *Daemon) staying(err error) error {
	return fmt.Errorf("staying on %s: %w", d.o.Install.Root, err)
}

// Stayed keeps why a move onto a new install could not be made, until one is
// or none is called for.
func (d *Daemon) Stayed(err error) { d.report(moveDuty, d.staying(err)) }

// Status is how the daemon is now.
func (d *Daemon) Status() Status {
	d.mu.Lock()
	defer d.mu.Unlock()
	return Status{PID: os.Getpid(), Root: d.o.Install.Root, Version: d.o.Install.Version, Live: d.live, Since: d.since,
		Workers: slices.Sorted(maps.Keys(d.workers)), Failing: maps.Clone(d.failing)}
}
