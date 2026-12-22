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

// Options are what a daemon runs with. Each is required but Scope and Turn.
type Options struct {
	Store *store.Store
	Clock clock.Clock
	// Install is the one this daemon runs from.
	Install  Install
	Settings func(ctx context.Context) (Settings, error)
	// Allowed reports whether the operator's yes stands, and Live whether
	// service mode's live switch is on.
	Allowed func(ctx context.Context) (bool, error)
	Live    func(ctx context.Context) bool
	// Judge decides a hook payload as direct mode does, writing nothing.
	Judge  func(ctx context.Context, payload []byte) (Decision, error)
	Notify Notify
	// Installed reads the install new sessions get, and Verify proves that
	// one's executable runs.
	Installed func(ctx context.Context) (Install, error)
	Verify    func(ctx context.Context, i Install) error
	// Turn is the core's own turn over the live switches.
	Turn func(ctx context.Context) error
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
	set     Settings
	// installed is the install the last look found, and next the one to move
	// to.
	installed Install
	next      Install
	checking  bool
	live      bool
	checks    sync.WaitGroup

	duty, update time.Time
}

// New makes a daemon; a missing option is an error.
func New(o Options) (*Daemon, error) {
	if o.Store == nil || o.Clock == nil || o.Settings == nil || o.Allowed == nil || o.Live == nil || o.Judge == nil ||
		o.Notify == nil || o.Installed == nil || o.Verify == nil || o.Log == nil || o.Install.Root == "" {
		return nil, errors.New("service: a daemon needs its store, clock, install, settings, switch, engine and notification seam")
	}
	return &Daemon{o: o, since: o.Clock.Now(), workers: map[string]*owned{}, failing: map[string]string{}}, nil
}

// Run serves calls on ln and takes a turn often enough to keep the delivery
// bound, until ctx ends, the operator's yes is withdrawn or a new install is
// found. It closes ln, and leaves the workers running.
func (d *Daemon) Run(ctx context.Context, ln *Listener) (End, Install, error) {
	set, err := d.o.Settings(ctx)
	if err != nil {
		return Stopped, Install{}, errors.Join(err, ln.Close())
	}
	d.mu.Lock()
	d.set = set
	d.mu.Unlock()
	served := make(chan error, 1)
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
		why, to, over := d.turn(ctx)
		if over {
			return end(why, to, nil)
		}
		select {
		case <-ctx.Done():
			return end(Stopped, Install{}, nil)
		case err := <-served:
			served <- nil
			return end(Stopped, Install{}, fmt.Errorf("service: the socket stopped taking calls: %w", err))
		case <-d.o.Clock.After(d.settings().Bound / 2):
		}
	}
}

func (d *Daemon) settings() Settings {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.set
}

// turn is one round of the daemon's work, and says whether it is its last.
// One part failing keeps no other from running.
func (d *Daemon) turn(ctx context.Context) (End, Install, bool) {
	allowed, err := d.o.Allowed(ctx)
	d.report("capability", err)
	if err == nil && !allowed {
		return Disallowed, Install{}, true
	}
	live := d.o.Live(ctx)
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
		d.update = now.Add(d.settings().Update)
		d.look(ctx)
	}
	if !d.active(ctx) {
		return 0, Install{}, false
	}
	set := d.settings()
	d.report("inbox", Pass(ctx, d.o.Store, set.Routing, d.o.Notify, d.deliver))
	d.answerWorkers()
	if live && installed != "" {
		_, err := d.o.Store.RaiseStaleRoots(ctx, set.Routing, installed)
		d.report("stale-roots", err)
	}
	if live && !now.Before(d.duty.Add(set.Duty)) {
		d.duty = now
		d.duties(ctx)
	}
	return 0, Install{}, false
}

// active reports whether the daemon acts for sessions: while its live switch
// is on, and for as long as it owns a worker, whose prompts and answers no
// one else carries.
func (d *Daemon) active(ctx context.Context) bool {
	return len(d.owned()) > 0 || d.o.Live(ctx)
}

// duties is the store's upkeep and the core's turn over its live switches.
func (d *Daemon) duties(ctx context.Context) {
	set, err := d.o.Settings(ctx)
	d.report("settings", err)
	if err == nil {
		d.mu.Lock()
		d.set = set
		d.mu.Unlock()
	} else {
		set = d.settings()
	}
	_, err = d.o.Store.SnapshotIfDue(ctx, set.Snapshot)
	d.report("snapshot", err)
	for _, table := range slices.Sorted(maps.Keys(set.Retention)) {
		_, err := d.o.Store.Prune(ctx, table, set.Retention[table])
		d.report("retention of "+table, err)
	}
	if d.o.Turn != nil {
		d.report("live-switches", d.o.Turn(ctx))
	}
}

// look checks for a new install beside the loop: proving one can fetch its
// executable, and nothing waits on that. The next turn finds what it found.
func (d *Daemon) look(ctx context.Context) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.checking {
		return
	}
	d.checking = true
	d.checks.Go(func() {
		at, err := d.o.Installed(ctx)
		// The same root under another version is an install whose executable
		// arrived after this daemon started on the last verified one.
		moved := err == nil && at.Root != "" && at != d.o.Install
		if moved {
			err = d.o.Verify(ctx, at)
		}
		if err != nil && ctx.Err() == nil {
			err = fmt.Errorf("staying on %s: %w", d.o.Install.Root, err)
		}
		d.report("update", err)
		d.mu.Lock()
		defer d.mu.Unlock()
		d.checking = false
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
	defer d.mu.Unlock()
	if err == nil {
		delete(d.failing, duty)
		return
	}
	if d.failing[duty] != err.Error() {
		d.failing[duty] = err.Error()
		d.o.Log(duty + ": " + err.Error())
	}
}

// Status is how the daemon is now.
func (d *Daemon) Status() Status {
	d.mu.Lock()
	defer d.mu.Unlock()
	return Status{PID: os.Getpid(), Root: d.o.Install.Root, Version: d.o.Install.Version, Live: d.live, Since: d.since,
		Workers: slices.Sorted(maps.Keys(d.workers)), Failing: maps.Clone(d.failing)}
}
