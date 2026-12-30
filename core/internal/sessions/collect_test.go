package sessions

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// looked is Trees with a step of the test's own after each look.
type looked struct {
	*Trees
	then  func(n int, t *Tree)
	looks int
}

func (l *looked) Look(ctx context.Context, dir string, since time.Time) (*Tree, error) {
	t, err := l.Trees.Look(ctx, dir, since)
	l.looks++
	if l.then != nil {
		l.then(l.looks, t)
	}
	return t, err
}

// yard is a fixture host: a store, a collector over it and the workers the
// test started.
type yard struct {
	t      *testing.T
	s      *store.Store
	c      *Collector
	host   *watched
	trees  *looked
	clock  *clock.Fake
	home   string
	dir    string
	closed []string
}

func newYard(t *testing.T, r *repo, ws ...*started) *yard {
	t.Helper()
	at, dir := clock.NewFake(epoch), filepath.Join(t.TempDir(), "store")
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: 5 * time.Second, Snapshots: 1, Clock: at})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := s.Close(); err != nil {
			t.Error(err)
		}
	})
	e, w := ender(ws...)
	e.Kept, e.Sessions = Kept(s), Recorded(s)
	y := &yard{t: t, s: s, host: w, clock: at, home: t.TempDir(), dir: dir}
	y.trees = &looked{Trees: &Trees{Host: w, Clock: at, Limit: time.Minute}}
	if r != nil {
		y.trees.Env = r.env
	}
	y.c = &Collector{Store: s, Host: w, Trees: y.trees, Ender: e, Clock: at, Routing: store.Routing{Timer: time.Hour, Redeliver: time.Minute},
		Interval: time.Hour, RaiseAfter: 3, Idle: 24 * time.Hour, Live: true,
		Sync:  func(context.Context, ...string) ([]string, error) { return nil, nil },
		Home:  func(context.Context, string) (string, error) { return y.home, nil },
		Close: func(_ context.Context, id string) error { y.closed = append(y.closed, id); return nil }}
	y.must(s.LaunchSession(t.Context(), store.Session{ID: "mc", Type: "mission-control", Program: "alpha"}, store.Launch{}))
	return y
}

func (y *yard) must(err error) {
	y.t.Helper()
	if err != nil {
		y.t.Fatal(err)
	}
}

// worker registers a worker with the process given, nil for one with none.
func (y *yard) worker(id, launcher, dir string, s *started) {
	y.t.Helper()
	var p *store.Process
	if s != nil {
		p = &s.record
	}
	y.must(y.s.Register(y.t.Context(), store.Session{ID: id, Type: "headless-worker", Program: "alpha", Worktree: dir},
		store.Launch{Launcher: launcher}, store.Registration{Scope: "alpha:task-1"}, p))
}

// pass makes the next interval's pass and gives what it logged.
func (y *yard) pass() []store.Collection {
	y.t.Helper()
	y.clock.Advance(y.c.Interval)
	y.must(y.c.Pass(y.t.Context()))
	got, err := y.s.Collections(y.t.Context(), y.clock.Now())
	y.must(err)
	return got
}

func (y *yard) one(outcome, why string) {
	y.t.Helper()
	got := y.pass()
	if len(got) != 1 || got[0].Outcome != outcome || !strings.Contains(got[0].Reason, why) {
		y.t.Errorf("logged %+v, want one %s (%s)", got, outcome, why)
	}
}

func (y *yard) state(id string) string {
	y.t.Helper()
	w, err := y.s.Worker(y.t.Context(), id)
	y.must(err)
	return w.State
}

func (y *yard) processes(id string) []store.Process {
	y.t.Helper()
	w, err := y.s.Worker(y.t.Context(), id)
	y.must(err)
	return w.Processes
}

func (y *yard) reports() []store.Listed {
	y.t.Helper()
	all, err := y.s.Listing(y.t.Context(), y.c.Routing, "mc")
	y.must(err)
	return all
}

func (s *started) exit(t *testing.T) {
	t.Helper()
	if err := s.cmd.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	ended(s.ids[0])
}

func present(dir string) bool { _, err := os.Lstat(dir); return !errors.Is(err, os.ErrNotExist) }

// REQ-F1.5: a worker whose process exited and whose branch is pushed is
// collected at the next interval, with what it started, its worktree's loose
// files kept. An unread item does not hold it, and stays (REQ-F1.6).
func TestAnExitedWorkerIsCollected(t *testing.T) {
	r := newRepo(t)
	r.write("notes.md", "mine")
	s := start(t, r.worktree, "w", "group stray")
	y := newYard(t, &r, s)
	y.worker("w", "mc", r.worktree, s)
	it, err := y.s.Raise(t.Context(), y.c.Routing, "w:turn:1", store.KindResult, "w", "done")
	y.must(err)
	if got := y.pass(); len(got) != 0 {
		t.Errorf("a worker that runs was logged: %+v", got)
	}
	s.exit(t)
	y.one(store.Collected, "exited")
	if y.state("w") != store.RetiredState || present(r.worktree) || len(y.closed) != 1 {
		t.Errorf("the row is %s, the worktree there: %t, closed %v", y.state("w"), present(r.worktree), y.closed)
	}
	for _, id := range s.ids {
		if alive(id) {
			t.Errorf("%d outlived its worker", id.PID)
		}
	}
	if b, err := os.ReadFile(filepath.Join(y.home, "reclaimed", "widgets", branch, "notes.md")); err != nil || string(b) != "mine" {
		t.Errorf("the reclaim folder has %q, %v", b, err)
	}
	if kept, err := y.s.Item(t.Context(), it.ID); err != nil || kept.State != "queued" {
		t.Errorf("the unread item is %+v, %v", kept, err)
	}
	if got := y.pass(); len(got) != 0 {
		t.Errorf("collected twice: %+v", got)
	}
}

// REQ-F1.5: a worker whose owner is gone is collected only once nothing holds
// its clean, pushed worktree open.
func TestAnOwnerlessWorkerIsCollectedOnceLetGo(t *testing.T) {
	r := newRepo(t)
	inside, outside := start(t, r.worktree, "x", alone), start(t, t.TempDir(), "w", "group")
	y := newYard(t, &r, inside, outside)
	y.worker("boss", "mc", "", nil)
	y.worker("w", "boss", r.worktree, outside)
	if got := y.pass(); len(got) != 0 {
		t.Errorf("a worker with an owner was logged: %+v", got)
	}
	y.must(y.s.Retire(t.Context(), "boss"))
	y.one(store.LeftAlone, "holds its worktree")
	if !alive(outside.ids[0]) || !present(r.worktree) {
		t.Fatal("a held worktree's worker was touched")
	}
	inside.exit(t)
	y.one(store.Collected, "owner is gone")
	if alive(outside.ids[0]) || alive(outside.ids[1]) || present(r.worktree) || y.state("w") != store.RetiredState {
		t.Error("the worker or its worktree is still there")
	}
}

// REQ-F1.5: old, idle, completed or unclear is not dead. Such a worker is
// reported to its owner, left running, and reported again only after the
// configured number of intervals.
func TestAnUnprovenWorkerIsReportedAndLeft(t *testing.T) {
	s := start(t, t.TempDir(), "w", alone)
	y := newYard(t, nil, s)
	y.worker("w", "mc", "", s)
	y.clock.Advance(365 * 24 * time.Hour)
	for i, want := range []int{1, 1, 1, 2} {
		y.one(store.LeftAlone, "last heard of")
		if got := y.reports(); len(got) != want {
			t.Errorf("after %d intervals there are %d reports, want %d", i+1, len(got), want)
		}
	}
	if !alive(s.ids[0]) || len(y.host.sent) != 0 || y.state("w") != store.LiveState {
		t.Error("an idle worker was touched")
	}
	y.worker("fresh", "mc", "", nil)
	y.must(y.s.Complete(t.Context(), "fresh"))
	found := false
	for _, l := range y.pass() {
		found = found || (l.Session == "fresh" && l.Outcome == store.LeftAlone && strings.Contains(l.Reason, "unclear"))
	}
	if !found || y.state("fresh") != store.LiveState {
		t.Error("a completed worker with no process recorded was not left and logged")
	}
}

// REQ-F1.5: a process with the worker's pid and another start time is not the
// worker, which has exited, and is never signalled.
func TestAReusedPidIsNotTheWorker(t *testing.T) {
	s := start(t, t.TempDir(), "", alone)
	y := newYard(t, nil, s)
	was := *s
	was.record.Start += "0"
	y.worker("w", "mc", "", &was)
	y.one(store.Collected, "exited")
	if !alive(s.ids[0]) || len(y.host.sent) != 0 {
		t.Error("the process that took the pid was signalled")
	}
}

// REQ-F1.5: evidence that changes between the check and the act stops the
// collection.
func TestEvidenceThatChangesStopsTheCollection(t *testing.T) {
	for name, c := range map[string]struct {
		at     int
		change func(*yard, *started, *Tree)
	}{
		"launched again before the act": {1, func(y *yard, next *started, _ *Tree) {
			y.must(y.s.Relaunch(y.t.Context(), y.host, "w", next.record))
		}},
		"launched again while the remote was asked": {2, func(y *yard, next *started, _ *Tree) {
			y.must(y.s.Relaunch(y.t.Context(), y.host, "w", next.record))
		}},
		"launched again after it was ended": {3, func(y *yard, next *started, _ *Tree) {
			y.must(y.s.Relaunch(y.t.Context(), y.host, "w", next.record))
		}},
		"a commit before the act":     {2, func(_ *yard, _ *started, seen *Tree) { seen.Pushed = No }},
		"a commit after it was ended": {3, func(_ *yard, _ *started, seen *Tree) { seen.Pushed = No }},
		"opened after it was ended":   {3, func(_ *yard, _ *started, seen *Tree) { seen.Free = No }},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRepo(t)
			s, next := start(t, t.TempDir(), "w", alone), start(t, t.TempDir(), "w", alone)
			y := newYard(t, &r, s, next)
			y.worker("w", "mc", r.worktree, s)
			s.exit(t)
			again := strings.HasPrefix(name, "launched again")
			if !again {
				next.exit(t)
			}
			y.trees.then = func(n int, seen *Tree) {
				if n == c.at {
					c.change(y, next, seen)
				}
			}
			for _, l := range y.pass() {
				if l.Outcome != store.LeftAlone {
					t.Errorf("logged %+v", l)
				}
			}
			if !present(r.worktree) || y.state("w") != store.LiveState {
				t.Error("collected on evidence that had changed")
			}
			if again && c.at != 3 && !alive(next.ids[0]) {
				t.Error("the worker launched again was ended")
			}
		})
	}
}

// REQ-F1.5: a pass that fails once the worktree is removed still logs where
// the files are kept, and so does one whose time is up.
func TestAPassThatFailsLateLogsWhereTheFilesAre(t *testing.T) {
	refuse := errors.New("the registry cannot be read")
	for _, late := range []bool{false, true} {
		r := newRepo(t)
		r.write("notes.md", "mine")
		s := start(t, t.TempDir(), "w", alone)
		y := newYard(t, &r, s)
		y.worker("w", "mc", r.worktree, s)
		s.exit(t)
		ctx, stop := context.WithCancel(t.Context())
		y.c.Sync = func(context.Context, ...string) ([]string, error) {
			if present(r.worktree) {
				return nil, nil
			}
			if late {
				stop()
				return nil, nil
			}
			return nil, refuse
		}
		y.clock.Advance(y.c.Interval)
		if err := y.c.Pass(ctx); err == nil {
			t.Errorf("late %t: the pass said nothing", late)
		}
		stop()
		got, err := y.s.Collections(t.Context(), y.clock.Now())
		y.must(err)
		if len(got) != 1 || !strings.Contains(got[0].Reason, filepath.Join("reclaimed", "widgets", branch)) {
			t.Errorf("late %t: logged %+v, want where the files are", late, got)
		}
	}
}

// REQ-H1.3: the kill switch thrown while a pass runs stops what it has not
// yet done.
func TestTheKillSwitchStopsARunningPass(t *testing.T) {
	r := newRepo(t)
	s := start(t, t.TempDir(), "w", "stray")
	y := newYard(t, &r, s)
	y.worker("w", "mc", r.worktree, s)
	y.worker("x", "mc", "", nil)
	y.must(y.s.Complete(t.Context(), "x"))
	s.exit(t)
	y.trees.then = func(n int, _ *Tree) {
		if n == 2 {
			(&booth{t: t, dir: y.dir}).throwKillSwitch()
		}
	}
	y.clock.Advance(y.c.Interval)
	if err := y.c.Pass(t.Context()); !errors.Is(err, errThrown) {
		t.Errorf("the pass ended with %v", err)
	}
	if !present(r.worktree) || len(y.host.sent) != 0 || y.state("w") != store.LiveState || len(y.reports()) != 0 {
		t.Error("the pass went on with the kill switch thrown")
	}
}

// told is a host with a step of the test's own after its first signal.
type told struct {
	*watched
	then func()
}

func (h *told) Signal(id proc.ID, sig syscall.Signal) error {
	err := h.watched.Signal(id, sig)
	if h.then != nil {
		h.then()
		h.then = nil
	}
	return err
}

// REQ-H1.3: nor is a process told to end killed once the switch is thrown.
func TestTheKillSwitchSparesWhatWasOnlyToldToEnd(t *testing.T) {
	s := start(t, t.TempDir(), "w", "stray")
	y := newYard(t, nil, s)
	// Last seen after all of these started.
	s.record.Seen = epoch.AddDate(100, 0, 0)
	y.worker("w", "mc", "", s)
	s.exit(t)
	y.c.Ender.Host = &told{y.host, func() { (&booth{t: t, dir: y.dir}).throwKillSwitch() }}
	y.clock.Advance(y.c.Interval)
	if err := y.c.Pass(t.Context()); !errors.Is(err, errThrown) {
		t.Errorf("the pass ended with %v", err)
	}
	if got := y.host.sent[s.ids[1]]; !slices.Equal(got, []syscall.Signal{syscall.SIGTERM}) || !alive(s.ids[1]) || y.state("w") != store.LiveState {
		t.Errorf("the process was sent %v", got)
	}
}

// REQ-F1.5: a worker started again under its handle while what is left of it is
// ended gets no signal. Once it is registered, or that cannot be told, nothing
// else does either.
func TestAWorkerStartedAgainWhileItIsEndedRuns(t *testing.T) {
	for name, c := range map[string]struct {
		then func(y *yard, next *started)
		// stops is that what was told to end before is not killed.
		stops bool
		why   string
	}{
		"registered": {func(y *yard, next *started) {
			y.must(y.s.Relaunch(y.t.Context(), y.host, "w", next.record))
		}, true, errBack.Error()},
		"its line unread": {func(y *yard, _ *started) {
			y.c.Sync = func(_ context.Context, only ...string) ([]string, error) { return only, nil }
		}, true, ""},
		"not registered yet": {func(*yard, *started) {}, false, "not known to be its own: pid "},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRepo(t)
			s := start(t, t.TempDir(), "w", "stray")
			y := newYard(t, &r, s)
			// Last seen after all of these started.
			s.record.Seen = epoch.AddDate(100, 0, 0)
			y.worker("w", "mc", r.worktree, s)
			s.exit(t)
			var next *started
			y.c.Ender.Host = &told{y.host, func() {
				next = start(t, t.TempDir(), "w", alone)
				y.host.allow = append(y.host.allow, next.ids...)
				c.then(y, next)
			}}
			y.clock.Advance(y.c.Interval)
			if err := y.c.Pass(t.Context()); (c.why == "") != errors.Is(err, errUnread) || (c.why != "" && err != nil) {
				t.Errorf("the pass ended with %v", err)
			}
			if !alive(next.ids[0]) || len(y.host.sent[next.ids[0]]) != 0 {
				t.Errorf("the worker started again was sent %v", y.host.sent[next.ids[0]])
			}
			if got := alive(s.ids[1]); got != c.stops {
				t.Errorf("what was told to end before runs on: %t, want %t", got, c.stops)
			}
			if !present(r.worktree) || y.state("w") != store.LiveState {
				t.Error("the worker was collected")
			}
			got, err := y.s.Collections(t.Context(), y.clock.Now())
			y.must(err)
			if c.why == "" {
				if len(got) != 0 {
					t.Errorf("logged %+v", got)
				}
			} else if len(got) != 1 || got[0].Outcome != store.LeftAlone || !strings.Contains(got[0].Reason, c.why) {
				t.Errorf("logged %+v, want %q", got, c.why)
			}
		})
	}
}

// REQ-H1.3, REQ-F1.5: what a pass told to end and left running is the next
// pass's to end, though nothing but the pass before shows it to be the worker's.
func TestWhatWasToldToEndIsEndedByTheNextPass(t *testing.T) {
	r := newRepo(t)
	s := start(t, t.TempDir(), "", "stray")
	y := newYard(t, &r, s)
	y.worker("boss", "mc", "", nil)
	y.worker("w", "boss", r.worktree, s)
	y.must(y.s.Retire(t.Context(), "boss"))
	ctx, stop := context.WithCancel(t.Context())
	defer stop()
	// The worker's own process goes at the first signal; its child stays.
	y.c.Ender.Host = &told{y.host, func() { ended(s.ids[0]); stop() }}
	y.clock.Advance(y.c.Interval)
	if err := y.c.Pass(ctx); !errors.Is(err, context.Canceled) {
		t.Fatalf("the pass ended with %v", err)
	}
	if alive(s.ids[0]) || !alive(s.ids[1]) {
		t.Fatal("the pass did not leave the child alone behind")
	}
	if kept, err := Kept(y.s)(t.Context()); err != nil || len(kept) != 0 {
		t.Errorf("counted as long-lived processes: %+v, %v", kept, err)
	}
	// The lease of a pass goes with its process, which here is the test's own.
	y.must(y.s.BreakLease(t.Context(), collection))
	y.c.Ender.Host = y.host
	y.one(store.Collected, "exited")
	if alive(s.ids[1]) || y.state("w") != store.RetiredState {
		t.Error("the child outlived the worker's collection")
	}
	for _, p := range y.processes("w") {
		if p.State != store.ProcessEnded {
			t.Errorf("recorded as %+v", p)
		}
	}
}

// A worker another call retired meanwhile is not said to be back.
func TestAWorkerRetiredMeanwhileIsNotSaidToBeBack(t *testing.T) {
	r := newRepo(t)
	s := start(t, t.TempDir(), "w", alone)
	y := newYard(t, &r, s)
	y.worker("w", "mc", r.worktree, s)
	s.exit(t)
	y.trees.then = func(n int, _ *Tree) {
		if n == 2 {
			y.must(y.s.Retire(t.Context(), "w"))
		}
	}
	y.one(store.LeftAlone, "another call retired it")
}

// REQ-F1.5: a worker another call retires while what is left of it is told to
// end gets no more signals, and what still runs is named: no later pass looks at
// it.
func TestWhatStillRunsOfAWorkerRetiredMeanwhileIsNamed(t *testing.T) {
	s, server := start(t, t.TempDir(), "w", "stray"), start(t, t.TempDir(), "w", "stray")
	y := newYard(t, nil, s, server)
	// Last seen after all of these started.
	s.record.Seen = epoch.AddDate(100, 0, 0)
	y.worker("w", "mc", "", s)
	s.exit(t)
	y.c.Ender.Host = &told{y.host, func() { y.must(y.s.Retire(t.Context(), "w")) }}
	got := y.pass()
	if len(got) != 1 || got[0].Outcome != store.LeftAlone || !strings.Contains(got[0].Reason, "another call retired it") {
		t.Fatalf("logged %+v", got)
	}
	if sent := y.host.sent[s.ids[1]]; !alive(s.ids[1]) || !slices.Equal(sent, []syscall.Signal{syscall.SIGTERM}) || !alive(server.ids[0]) || len(y.host.sent) != 1 {
		t.Errorf("sent %v", y.host.sent)
	}
	for pid, want := range map[int]bool{s.pids[0]: false, s.pids[1]: true, server.pids[0]: true} {
		if strings.Contains(got[0].Reason, "pid "+strconv.Itoa(pid)+" ") != want {
			t.Errorf("pid %d is named: %t, want %t: %s", pid, !want, want, got[0].Reason)
		}
	}
}

// REQ-F1.5, REQ-H1.3: also when its line cannot be taken in by then, or the kill
// switch was thrown after the retire. The pass ends with that, and once the
// switch is thrown its owner is told nothing.
func TestAWorkerRetiredMeanwhileIsNamedWhateverElseFails(t *testing.T) {
	noRegistry := errors.New("no registry")
	for name, c := range map[string]struct {
		then  func(y *yard)
		ends  error
		tells int
	}{
		"its line unread": {func(y *yard) {
			y.c.Sync = func(_ context.Context, only ...string) ([]string, error) { return only, nil }
		}, errUnread, 1},
		"the registry unread": {func(y *yard) {
			y.c.Sync = func(context.Context, ...string) ([]string, error) { return nil, noRegistry }
		}, noRegistry, 1},
		"the kill switch thrown": {func(y *yard) { (&booth{t: t, dir: y.dir}).throwKillSwitch() }, errThrown, 0},
	} {
		t.Run(name, func(t *testing.T) {
			s := start(t, t.TempDir(), "w", "stray")
			y := newYard(t, nil, s)
			// Last seen after all of these started.
			s.record.Seen = epoch.AddDate(100, 0, 0)
			y.worker("w", "mc", "", s)
			s.exit(t)
			y.c.Ender.Host = &told{y.host, func() {
				y.must(y.s.Retire(t.Context(), "w"))
				c.then(y)
			}}
			y.clock.Advance(y.c.Interval)
			if err := y.c.Pass(t.Context()); !errors.Is(err, c.ends) {
				t.Errorf("the pass ended with %v, want %v", err, c.ends)
			}
			got, err := y.s.Collections(t.Context(), y.clock.Now())
			if err != nil || len(got) != 1 || got[0].Outcome != store.LeftAlone || !strings.Contains(got[0].Reason, retiredMeanwhile) ||
				!strings.Contains(got[0].Reason, "pid "+strconv.Itoa(s.pids[1])+" ") {
				t.Errorf("logged %+v, %v", got, err)
			}
			if sent := y.host.sent[s.ids[1]]; !alive(s.ids[1]) || !slices.Equal(sent, []syscall.Signal{syscall.SIGTERM}) {
				t.Errorf("sent %v", sent)
			}
			if told := y.reports(); len(told) != c.tells {
				t.Errorf("its owner was told %+v, want %d", told, c.tells)
			}
		})
	}
}

// REQ-F1.5, REQ-H1.3: so it is before the worktree is removed, and before the
// row is retired.
func TestAWorkerRetiredBeforeALaterStepLosesNoError(t *testing.T) {
	for name, c := range map[string]struct {
		tree, thrown bool
		at           int
		ends         error
		tells        int
	}{
		"its worktree still there":              {tree: true, at: 3, ends: errUnread, tells: 1},
		"the same, with the kill switch thrown": {tree: true, thrown: true, ends: errThrown},
		"its row alone left":                    {at: 3, ends: errUnread, tells: 1},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRepo(t)
			s := start(t, t.TempDir(), "w", alone)
			y := newYard(t, &r, s)
			dir := ""
			if c.tree {
				dir = r.worktree
			}
			y.worker("w", "mc", dir, s)
			s.exit(t)
			n := 0
			y.c.Sync = func(ctx context.Context, only ...string) ([]string, error) {
				if len(only) > 0 {
					n++
				}
				if len(only) == 0 || n != c.at {
					return nil, nil
				}
				y.must(y.s.Retire(ctx, "w"))
				return only, nil
			}
			y.trees.then = func(n int, _ *Tree) {
				if c.thrown && n == 3 {
					y.must(y.s.Retire(t.Context(), "w"))
					(&booth{t: t, dir: y.dir}).throwKillSwitch()
				}
			}
			y.clock.Advance(y.c.Interval)
			if err := y.c.Pass(t.Context()); !errors.Is(err, c.ends) {
				t.Errorf("the pass ended with %v, want %v", err, c.ends)
			}
			got, err := y.s.Collections(t.Context(), y.clock.Now())
			if err != nil || len(got) != 1 || got[0].Outcome != store.LeftAlone || !strings.Contains(got[0].Reason, retiredMeanwhile) {
				t.Errorf("logged %+v, %v", got, err)
			}
			if told := y.reports(); len(told) != c.tells || !present(r.worktree) || len(y.closed) != 0 {
				t.Errorf("its owner was told %+v, want %d; closed %v", told, c.tells, y.closed)
			}
		})
	}
}

// lastLook is a host on which the pass's time runs out at the first reading of
// the process table after a signal.
type lastLook struct {
	*told
	out func()
}

func (h *lastLook) List() ([]proc.Info, error) {
	if h.then == nil {
		h.out()
	}
	return h.told.List()
}

// REQ-F1.5: nor does the pass's time running out lose the line that names it.
func TestAWorkerRetiredMeanwhileIsNamedAsTheTimeRunsOut(t *testing.T) {
	s := start(t, t.TempDir(), "w", "stray")
	y := newYard(t, nil, s)
	// Last seen after all of these started.
	s.record.Seen = epoch.AddDate(100, 0, 0)
	y.worker("w", "mc", "", s)
	s.exit(t)
	ctx, out := context.WithCancel(t.Context())
	defer out()
	y.c.Ender.Host = &lastLook{&told{y.host, func() { y.must(y.s.Retire(t.Context(), "w")) }}, out}
	y.clock.Advance(y.c.Interval)
	_ = y.c.Pass(ctx)
	got, err := y.s.Collections(t.Context(), y.clock.Now())
	if ctx.Err() == nil || err != nil || len(got) != 1 || !strings.Contains(got[0].Reason, "pid "+strconv.Itoa(s.pids[1])+" ") {
		t.Errorf("logged %+v, %v", got, err)
	}
}

// REQ-F1.5: what could not be stopped is named, and its worker stays.
func TestAWorkerThatWillNotEndIsNamedAndKept(t *testing.T) {
	s := start(t, t.TempDir(), "w", "stray")
	y := newYard(t, nil, s)
	y.worker("w", "mc", "", s)
	s.exit(t)
	y.host.refuse[s.pids[1]] = true
	name := "pid " + strconv.Itoa(s.pids[1])
	y.one(store.LeftAlone, name)
	if got := y.reports(); len(got) != 1 || !strings.Contains(got[0].Item.Body, name) || y.state("w") != store.LiveState {
		t.Errorf("reported %+v", got)
	}
	y.host.refuse[s.pids[1]] = false
	y.one(store.Collected, "exited")
}

// REQ-F1.5: what carries a finished worker's handle and is not shown to be its
// alone is named and left: a server that sessions with its handle or with none
// run in, and another session's own process, which carries the handle of the
// worker that launched it.
func TestWhatIsNotTheWorkersAloneIsLeft(t *testing.T) {
	r := newRepo(t)
	s, runner := start(t, t.TempDir(), "w", alone), start(t, t.TempDir(), "w", alone)
	server, full := start(t, t.TempDir(), "w", "bare"), start(t, t.TempDir(), "w", "stray")
	y := newYard(t, &r, s, server, full, runner)
	// Last seen after all of these started.
	s.record.Seen = epoch.AddDate(100, 0, 0)
	y.worker("w", "mc", r.worktree, s)
	y.worker("v", "mc", "", runner)
	s.exit(t)
	got := y.pass()
	if len(got) != 1 || got[0].Outcome != store.LeftAlone {
		t.Fatalf("logged %+v", got)
	}
	for _, id := range slices.Concat(server.ids, full.ids, runner.ids) {
		if !alive(id) || len(y.host.sent[id]) != 0 {
			t.Errorf("pid %d was sent %v", id.PID, y.host.sent[id])
		}
	}
	for _, pid := range []int{server.pids[0], full.pids[0], runner.pids[0]} {
		if !strings.Contains(got[0].Reason, "pid "+strconv.Itoa(pid)+" ") {
			t.Errorf("pid %d is not named: %s", pid, got[0].Reason)
		}
	}
	if !present(r.worktree) || y.state("w") != store.LiveState || y.state("v") != store.LiveState {
		t.Error("the worker was collected")
	}
}

// REQ-F1.5: also when the store takes no record of it.
func TestWhatIsLeftIsNamedWithNoRecordOfIt(t *testing.T) {
	for name, c := range map[string]struct {
		on       string
		recorded bool
	}{
		"told to end": {"INSERT ON processes WHEN NEW.kind='told'", false},
		"stuck":       {"UPDATE ON processes WHEN NEW.state='stuck'", true},
	} {
		t.Run(name, func(t *testing.T) {
			s := start(t, t.TempDir(), "w", "stray")
			y := newYard(t, nil, s)
			y.worker("w", "mc", "", s)
			s.exit(t)
			y.host.refuse[s.pids[1]] = true
			if c.recorded {
				y.must(y.s.RecordTold(t.Context(), "w", []store.Process{{ID: s.ids[1], PGID: s.pids[1], Root: "/"}}))
			}
			db, err := sql.Open("sqlite", filepath.Join(y.dir, "core.db"))
			y.must(err)
			_, err = db.ExecContext(t.Context(), "CREATE TRIGGER full BEFORE "+c.on+" BEGIN SELECT RAISE(ABORT,'no room'); END")
			y.must(errors.Join(err, db.Close()))
			y.clock.Advance(y.c.Interval)
			if err := y.c.Pass(t.Context()); err == nil || !strings.Contains(err.Error(), "no room") {
				t.Errorf("the pass ended with %v", err)
			}
			if got := y.reports(); len(got) != 1 || !strings.Contains(got[0].Item.Body, "pid "+strconv.Itoa(s.pids[1])) {
				t.Errorf("reported %+v", got)
			}
		})
	}
}

// What was told to end says nothing of whether the worker itself runs.
func TestWhatWasToldToEndSpeaksForNoWorker(t *testing.T) {
	y := newYard(t, nil)
	y.must(y.s.Register(t.Context(), store.Session{ID: "w", Type: "headless-worker", Program: "alpha"}, store.Launch{Launcher: "mc"},
		store.Registration{Scope: "alpha:task-1", Death: "process 4194305"}, nil))
	y.must(y.s.RecordTold(t.Context(), "w", []store.Process{{PID: 4194306, Start: "a", PGID: 4194306, Root: "/"}}))
	if got := y.pass(); len(got) != 0 {
		t.Errorf("logged %+v", got)
	}
}

// Two workers in one worktree: the one that runs keeps it.
func TestAWorktreeAnotherWorkerUsesStays(t *testing.T) {
	r := newRepo(t)
	s, other := start(t, t.TempDir(), "w", alone), start(t, t.TempDir(), "v", alone)
	y := newYard(t, &r, s, other)
	y.worker("w", "mc", r.worktree, s)
	y.worker("v", "mc", r.worktree, other)
	s.exit(t)
	y.one(store.LeftAlone, "holds its worktree")
	if !present(r.worktree) || !alive(other.ids[0]) {
		t.Error("another worker's worktree was removed")
	}
}

// REQ-F1.5: so does the one registered while the program's home was asked for.
func TestAWorktreeTakenWhileTheHomeIsReadStays(t *testing.T) {
	r := newRepo(t)
	s, other := start(t, t.TempDir(), "w", alone), start(t, t.TempDir(), "v", alone)
	y := newYard(t, &r, s, other)
	y.worker("w", "mc", r.worktree, s)
	s.exit(t)
	y.c.Home = func(ctx context.Context, _ string) (string, error) {
		return y.home, y.s.Register(ctx, store.Session{ID: "v", Type: "headless-worker", Program: "alpha", Worktree: r.worktree},
			store.Launch{Launcher: "mc"}, store.Registration{Scope: "alpha:task-1"}, &other.record)
	}
	y.one(store.LeftAlone, "holds its worktree")
	if !present(r.worktree) || y.state("w") != store.LiveState {
		t.Error("another worker's worktree was removed")
	}
}

// REQ-H1.7: with the switch off a pass logs what it would do, and does
// nothing.
func TestAPassWithTheSwitchOffOnlyLogs(t *testing.T) {
	r := newRepo(t)
	s := start(t, r.worktree, "w", "group")
	y := newYard(t, &r, s)
	y.c.Live = false
	y.worker("w", "mc", r.worktree, s)
	y.worker("idle", "mc", "", nil)
	y.must(y.s.Complete(t.Context(), "idle"))
	s.exit(t)
	got := map[string]string{}
	for _, l := range y.pass() {
		got[l.Session] = l.Outcome
	}
	if len(got) != 2 || got["w"] != store.WouldCollect || got["idle"] != store.LeftAlone {
		t.Errorf("logged %v", got)
	}
	if !present(r.worktree) || !alive(s.ids[1]) || len(y.host.sent) != 0 || y.state("w") != store.LiveState || len(y.reports()) != 0 {
		t.Error("a pass with the switch off acted")
	}
}

// REQ-H1.7: with the switch off a pass also logs what the collection would
// leave of a worker, and why, in the line that says it would collect it.
func TestAPassWithTheSwitchOffNamesWhatWouldBeLeft(t *testing.T) {
	s, server := start(t, t.TempDir(), "v", "group stray"), start(t, t.TempDir(), "v", "stray")
	y := newYard(t, nil, s, server)
	y.c.Live = false
	// Last seen after all of these started.
	s.record.Seen = epoch.AddDate(100, 0, 0)
	y.worker("v", "mc", "", s)
	s.exit(t)
	was := y.processes("v")
	got := y.pass()
	if len(got) != 1 || got[0].Outcome != store.WouldCollect || !strings.Contains(got[0].Reason, "exited") {
		t.Fatalf("logged %+v", got)
	}
	for _, pid := range slices.Concat(s.pids, server.pids) {
		if named := strings.Contains(got[0].Reason, "pid "+strconv.Itoa(pid)+" (group"); named != (pid == server.pids[0]) {
			t.Errorf("pid %d is named as left: %t: %s", pid, named, got[0].Reason)
		}
	}
	if why := "pid " + strconv.Itoa(server.pids[1]) + " under it leads a process group of its own"; !strings.Contains(got[0].Reason, why) {
		t.Errorf("logged %q, want %q", got[0].Reason, why)
	}
	if len(y.host.sent)+len(y.host.foul)+len(y.reports()) != 0 || y.state("v") != store.LiveState || !slices.Equal(y.processes("v"), was) {
		t.Errorf("a pass with the switch off acted: sent %v, reports %v, processes %+v", y.host.sent, y.reports(), y.processes("v"))
	}
	server.exit(t)
	if got = y.pass(); len(got) != 1 || strings.Contains(got[0].Reason, "pid ") {
		t.Errorf("with no server left it logged %+v", got)
	}
	self, err := proc.System{}.Read(os.Getpid())
	y.must(err)
	if own := y.c.wouldLeave(t.Context(), store.Worker{ID: "v", Processes: []store.Process{{ID: self.ID, PGID: self.PGID}}}); !strings.Contains(own, "this pass runs under it") {
		t.Errorf("of the worker this pass runs under it says %q", own)
	}
}

// REQ-H1.12, REQ-F1.5: a pass with the switch off records of a worker that runs
// when that was seen, and nothing else. What it later says of the worker counts
// from then, and so does the first pass with the switch on.
func TestAPassWithTheSwitchOffCountsFromWhenTheWorkerWasSeen(t *testing.T) {
	s, server := start(t, t.TempDir(), "w", "stray"), start(t, t.TempDir(), "w", "stray")
	y := newYard(t, nil, s, server)
	y.c.Live = false
	m := store.Mirrored{ID: "w", Owner: "mc", Scope: "alpha", Death: "process " + strconv.Itoa(s.pids[0]), Process: &s.record}
	y.must(y.s.Mirror(t.Context(), y.host, m))
	worker := func() store.Worker {
		w, err := y.s.Worker(t.Context(), "w")
		y.must(err)
		return *w
	}
	// These processes started after the time on record, and before the pass.
	want := worker()
	y.clock.Advance(100 * 365 * 24 * time.Hour)
	y.pass()
	want.Processes[0].Seen = y.clock.Now().UTC()
	if got := worker(); got.State != store.ShadowState || !reflect.DeepEqual(got, want) {
		t.Errorf("after a pass the row is %+v, want %+v", got, want)
	}
	s.exit(t)
	got := y.pass()
	if len(got) != 1 || got[0].Outcome != store.WouldCollect {
		t.Fatalf("logged %+v", got)
	}
	named := func(pid int) bool { return strings.Contains(got[0].Reason, "pid "+strconv.Itoa(pid)+" (group") }
	if !named(server.pids[0]) || named(s.pids[1]) {
		t.Errorf("logged %q, want pid %d alone named as left", got[0].Reason, server.pids[0])
	}
	if now := worker(); !reflect.DeepEqual(now, want) || len(y.host.sent)+len(y.host.foul)+len(y.reports()) != 0 {
		t.Errorf("a pass with the switch off acted: the row is %+v, sent %v, reports %v", now, y.host.sent, y.reports())
	}
	y.c.Live, m.Live, m.Process = true, true, nil
	y.must(y.s.Mirror(t.Context(), y.host, m))
	if got = y.pass(); len(got) != 1 || got[0].Outcome != store.LeftAlone || !named(server.pids[0]) || named(s.pids[1]) {
		t.Errorf("with the switch on it logged %+v", got)
	}
	if alive(s.ids[1]) || !alive(server.ids[0]) || !alive(server.ids[1]) || len(y.host.foul) != 0 {
		t.Errorf("with the switch on it sent %v and %v", y.host.sent, y.host.foul)
	}
}

// REQ-H1.7, REQ-F1.5: of a worker that runs and whose owner is gone the trial
// names what the collection leaves in that pass, counted from that pass too.
func TestAPassWithTheSwitchOffCountsFromItsOwnLookAtAWorkerThatRuns(t *testing.T) {
	r := newRepo(t)
	s, server, later := start(t, t.TempDir(), "w", "group"), start(t, t.TempDir(), "w", "stray"), start(t, t.TempDir(), "w", alone)
	y := newYard(t, &r, s, server, later)
	y.c.Live = false
	y.worker("boss", "mc", "", nil)
	y.worker("w", "boss", r.worktree, s)
	y.must(y.s.Retire(t.Context(), "boss"))
	// All of these started after the time on record, and before the pass.
	y.clock.Advance(100 * 365 * 24 * time.Hour)
	for _, outcome := range []string{store.WouldCollect, store.LeftAlone} {
		got := y.pass()
		if len(got) != 1 || got[0].Outcome != outcome {
			t.Fatalf("logged %+v, want one %s", got, outcome)
		}
		for _, pid := range slices.Concat(s.pids, server.pids, later.pids) {
			if named := strings.Contains(got[0].Reason, "pid "+strconv.Itoa(pid)+" (group"); named != (pid == server.pids[0]) {
				t.Errorf("%s: pid %d is named as left: %t: %s", outcome, pid, named, got[0].Reason)
			}
		}
		if on := y.c.Live; alive(later.ids[0]) == on || alive(s.ids[0]) == on || !alive(server.ids[0]) {
			t.Errorf("with the switch on: %t, it sent %v", on, y.host.sent)
		}
		y.c.Live = true
	}
}

// REQ-H1.7: of a worker retired or registered again while it was judged dead the
// trial logs no would-collect line: the judgement was of the one before.
func TestAPassWithTheSwitchOffLogsNoWorkerThatMovedMeanwhile(t *testing.T) {
	for name, then := range map[string]func(y *yard, next *started){
		"retired":          func(y *yard, _ *started) { y.must(y.s.Retire(t.Context(), "w")) },
		"registered again": func(y *yard, next *started) { y.must(y.s.Relaunch(y.t.Context(), y.host, "w", next.record)) },
	} {
		t.Run(name, func(t *testing.T) {
			r := newRepo(t)
			s, next := start(t, t.TempDir(), "w", alone), start(t, t.TempDir(), "w", alone)
			y := newYard(t, &r, s, next)
			y.c.Live = false
			y.worker("w", "mc", r.worktree, s)
			s.exit(t)
			asked := 0
			y.trees.then = func(n int, _ *Tree) {
				if asked = n; n == 1 {
					then(y, next)
				}
			}
			if got := y.pass(); len(got) != 0 || asked != 1 {
				t.Errorf("asked %d times, logged %+v", asked, got)
			}
		})
	}
}

// One pass is made at a time, and only when it is due. A lease lost while
// the pass ran is an error of the pass.
func TestOnePassAtATime(t *testing.T) {
	r := newRepo(t)
	s := start(t, t.TempDir(), "w", alone)
	y := newYard(t, &r, s)
	y.worker("w", "mc", r.worktree, s)
	s.exit(t)
	self, err := proc.System{}.Read(os.Getpid())
	y.must(err)
	other := store.Lease{ID: self.ID, Name: collection, Token: "theirs", Holder: "another pass"}
	y.must(y.s.TakeLease(t.Context(), y.host, other))
	if got := y.pass(); len(got) != 0 {
		t.Errorf("two passes at once: %+v", got)
	}
	y.must(y.s.ReleaseLease(t.Context(), collection, "theirs"))
	y.must(y.c.Pass(t.Context()))
	if y.state("w") != store.LiveState {
		t.Error("a pass was made before it was due")
	}
	y.trees.then = func(n int, _ *Tree) {
		if n == 1 {
			y.must(y.s.BreakLease(t.Context(), collection))
			y.must(y.s.TakeLease(t.Context(), y.host, other))
		}
	}
	y.clock.Advance(y.c.Interval)
	if err := y.c.Pass(t.Context()); !errors.Is(err, store.ErrHeld) {
		t.Errorf("the lost lease was not reported: %v", err)
	}
}

// REQ-F1.5: a worker whose line of the registry cannot be taken in is judged
// by nothing, at the start of a pass or at the moment of acting, and a
// registry that cannot be read stops the pass.
func TestAWorkerTheRegistryHidesIsNotCollected(t *testing.T) {
	r := newRepo(t)
	s := start(t, t.TempDir(), "w1", alone)
	y := newYard(t, &r, s)
	y.worker("w1", "mc", r.worktree, s)
	s.exit(t)
	refuse := errors.New("the registry cannot be read")
	for name, sync := range map[string]func(only []string) ([]string, error){
		"unread at the start": func([]string) ([]string, error) { return []string{"w1"}, nil },
		"unread at the act":   func(only []string) ([]string, error) { return only, nil },
		"no registry at all":  func([]string) ([]string, error) { return nil, refuse },
	} {
		y.c.Sync = func(_ context.Context, only ...string) ([]string, error) { return sync(only) }
		y.clock.Advance(y.c.Interval)
		if err := y.c.Pass(t.Context()); err == nil {
			t.Errorf("%s: the pass said nothing", name)
		}
		if got := y.state("w1"); got != store.LiveState {
			t.Errorf("%s: the worker is %s", name, got)
		}
	}
	y.c.Sync = func(context.Context, ...string) ([]string, error) { return nil, nil }
	y.one(store.Collected, "")
}

// REQ-F1.5: a registered worker the registry has no line of is judged by
// nothing: what its line would name may run.
func TestAWorkerWithNoLineIsNotJudged(t *testing.T) {
	s, next := start(t, t.TempDir(), "w", alone), start(t, t.TempDir(), "w", alone)
	y, b := newYard(t, nil, s, next), newBooth(t)
	y.worker("w", "mc", "", s)
	// Its line was written, in a home that is not the one read here.
	y.must(y.s.RegistryWritten(t.Context(), "w", 0))
	y.must(y.s.LaunchSession(t.Context(), store.Session{ID: "bare", Type: "headless-worker"}, store.Launch{Launcher: "mc"}))
	s.exit(t)
	for _, live := range []bool{true, false} {
		y.c.Live = live
		y.c.Sync = func(ctx context.Context, only ...string) ([]string, error) {
			return b.shim.Sync(ctx, y.s, live, only...)
		}
		for _, only := range [][]string{nil, {"w"}, {"bare"}} {
			want := []string{"w"}
			if slices.Equal(only, []string{"bare"}) {
				want = nil
			}
			if got, err := y.c.Sync(t.Context(), only...); err != nil || !slices.Equal(got, want) {
				t.Errorf("live %t: a look for %v names %v as unread, %v, want %v", live, only, got, err, want)
			}
		}
		y.clock.Advance(y.c.Interval)
		if err := y.c.Pass(t.Context()); !errors.Is(err, errUnread) {
			t.Errorf("live %t: the pass ended with %v", live, err)
		}
		if got, err := y.s.Collections(t.Context(), y.clock.Now()); err != nil || len(got) != 1 || got[0].Outcome != store.LeftAlone || got[0].Reason != lineLost {
			t.Errorf("live %t: logged %+v, %v", live, got, err)
		}
	}
	if !alive(next.ids[0]) || len(y.host.sent) != 0 || y.state("w") != store.LiveState {
		t.Error("a worker with no line was collected")
	}
	y.must(y.s.Retire(t.Context(), "w"))
	if got, err := b.shim.Sync(t.Context(), y.s, true); err != nil || len(got) != 0 {
		t.Errorf("a retired worker with no line is unread: %v, %v", got, err)
	}
}

// REQ-F1.5: a finished worker whose line stays unread is reported to its owner
// after the configured number of looks, and again after as many, and is never
// ended. One that runs, or whose process is not known, is not. These looks are
// counted apart from those at a worker that is judged.
func TestAFinishedWorkerWhoseLineIsLostIsReported(t *testing.T) {
	r := newRepo(t)
	r.write("tracked", "changed")
	s, runs := start(t, r.worktree, "w", "stray"), start(t, t.TempDir(), "v", alone)
	y := newYard(t, &r, s, runs)
	y.worker("w", "mc", r.worktree, s)
	y.worker("v", "mc", "", runs)
	y.worker("bare", "mc", "", nil)
	s.exit(t)
	unread := true
	y.c.Sync = func(context.Context, ...string) ([]string, error) {
		if unread {
			return []string{"w", "v", "bare"}, nil
		}
		return nil, nil
	}
	told := 0
	look := func(want int, why string) {
		t.Helper()
		y.clock.Advance(y.c.Interval)
		if err := y.c.Pass(t.Context()); errors.Is(err, errUnread) != unread || (!unread && err != nil) {
			t.Errorf("the pass ended with %v", err)
		}
		if got, err := y.s.Collections(t.Context(), y.clock.Now()); err != nil || len(got) != 1 || got[0].Session != "w" ||
			got[0].Outcome != store.LeftAlone || !strings.Contains(got[0].Reason, why) {
			t.Errorf("logged %+v, %v, want %q", got, err, why)
		}
		got := y.reports()
		if len(got) != want || (want > told && !strings.Contains(got[want-1].Item.Body, why)) {
			t.Errorf("reported %+v, want %d, a new one of %q", got, want, why)
		}
		told = want
	}
	for _, want := range []int{0, 0, 1, 1, 1, 2, 2} {
		look(want, "its line of the registry is missing or cannot be taken in")
	}
	unread = false
	look(3, "uncommitted changes")
	unread = true
	for _, want := range []int{3, 3, 4} {
		look(want, "its line of the registry is missing or cannot be taken in")
	}
	if !alive(s.ids[1]) || !alive(runs.ids[0]) || len(y.host.sent) != 0 || !present(r.worktree) || y.state("w") != store.LiveState {
		t.Error("a worker whose line is lost was touched")
	}
}

// A worker of the trial with no line is unread too, when it is asked for by
// name: nobody else would say so.
func TestATrialWorkerWithNoLineIsUnreadByName(t *testing.T) {
	y, b := newYard(t, nil), newBooth(t)
	y.must(y.s.Mirror(t.Context(), y.host, store.Mirrored{ID: "x", Scope: "alpha", Death: "none"}))
	for _, live := range []bool{true, false} {
		if got, err := b.shim.Sync(t.Context(), y.s, live, "x"); err != nil || !slices.Equal(got, []string{"x"}) {
			t.Errorf("live %t: asked for by name, %v are unread, %v", live, got, err)
		}
	}
	if got, err := b.shim.Sync(t.Context(), y.s, true); err != nil || len(got) != 0 {
		t.Errorf("a look at every worker names %v as unread, %v", got, err)
	}
	y.must(y.s.Retire(t.Context(), "x"))
	if got, err := b.shim.Sync(t.Context(), y.s, true, "x", "nobody"); err != nil || len(got) != 0 {
		t.Errorf("retired or unknown, %v are unread, %v", got, err)
	}
}

// REQ-F1.5: whether the worker is still the one judged is asked last.
func TestAWorkerLaunchedAgainWhileItsOwnerIsReadRuns(t *testing.T) {
	r := newRepo(t)
	s, was, next := start(t, t.TempDir(), "w", alone), start(t, t.TempDir(), "x", alone), start(t, t.TempDir(), "w", alone)
	y := newYard(t, &r, s, was, next)
	y.worker("x", "mc", "", was)
	y.worker("w", "x", r.worktree, s)
	was.exit(t)
	again := false
	y.c.Sync = func(ctx context.Context, only ...string) ([]string, error) {
		if y.trees.looks == 2 && slices.Contains(only, "x") && !again {
			again = true
			s.exit(t)
			y.must(y.s.Relaunch(ctx, y.host, "w", next.record))
		}
		return nil, nil
	}
	y.pass()
	if !again || !alive(next.ids[0]) || y.state("w") != store.LiveState || !present(r.worktree) {
		t.Error("the worker launched again was ended or collected")
	}
}

// readAs has every look at the registry find the line of the worker x as line
// does from the given look at a worktree on, and as read before that.
func (y *yard) readAs(from int, line func() (unread bool)) {
	y.c.Sync = func(_ context.Context, only ...string) ([]string, error) {
		if y.trees.looks >= from && (len(only) == 0 || slices.Contains(only, "x")) && line() {
			return []string{"x"}, nil
		}
		return nil, nil
	}
}

func unreadLine() bool { return true }

// backAs is a line by which the worker runs again in the process given.
func (y *yard) backAs(id string, next *started) func() bool {
	back := false
	return func() bool {
		if !back {
			y.must(y.s.Relaunch(y.t.Context(), y.host, id, next.record))
		}
		back = true
		return false
	}
}

// REQ-F1.5: an owner whose line cannot be read is not known to be gone, at the
// first look or at any later one before its worker is ended.
func TestAnOwnerWhoseLineIsUnreadIsNotGone(t *testing.T) {
	for name, c := range map[string]struct {
		from int
		back bool
		ends bool
	}{
		"read, and gone":              {from: 100, ends: true},
		"unread at the look":          {from: 0},
		"unread at the act":           {from: 1},
		"unread once the act is near": {from: 2},
		"back by its line":            {from: 1, back: true},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRepo(t)
			s, was, next := start(t, t.TempDir(), "w", alone), start(t, t.TempDir(), "x", alone), start(t, t.TempDir(), "x", alone)
			y := newYard(t, &r, s, was, next)
			y.worker("x", "mc", "", was)
			y.worker("w", "x", r.worktree, s)
			was.exit(t)
			y.readAs(c.from, unreadLine)
			if c.back {
				y.readAs(c.from, y.backAs("x", next))
			}
			y.clock.Advance(y.c.Interval)
			if err := y.c.Pass(t.Context()); err != nil && !errors.Is(err, errUnread) {
				t.Fatal(err)
			}
			if ended := !alive(s.ids[0]) && y.state("w") == store.RetiredState && !present(r.worktree); ended != c.ends {
				t.Errorf("the worker was ended and collected: %t, want %t", ended, c.ends)
			}
			if !c.ends && (!alive(s.ids[0]) || !present(r.worktree) || len(y.host.sent) != 0) {
				t.Error("the worker or its worktree was touched")
			}
		})
	}
}

// REQ-F1.5: nor is one whose line cannot be read known to have let go of the
// worktree it shares.
func TestAWorktreeSharedWithAnUnreadWorkerStays(t *testing.T) {
	for name, c := range map[string]struct {
		from    int
		back    bool
		removed bool
	}{
		"read, and exited":      {from: 100, removed: true},
		"unread at the look":    {from: 0},
		"unread at the removal": {from: 3},
		"back by its line":      {from: 3, back: true},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRepo(t)
			s, other, next := start(t, t.TempDir(), "w", alone), start(t, t.TempDir(), "x", alone), start(t, t.TempDir(), "x", alone)
			y := newYard(t, &r, s, other, next)
			y.worker("w", "mc", r.worktree, s)
			y.worker("x", "mc", r.worktree, other)
			s.exit(t)
			other.exit(t)
			y.readAs(c.from, unreadLine)
			if c.back {
				y.readAs(c.from, y.backAs("x", next))
			}
			y.clock.Advance(y.c.Interval)
			if err := y.c.Pass(t.Context()); err != nil && !errors.Is(err, errUnread) {
				t.Fatal(err)
			}
			if gone := !present(r.worktree); gone != c.removed {
				t.Errorf("the worktree was removed: %t, want %t", gone, c.removed)
			}
			if got := y.state("w") == store.RetiredState; got != c.removed {
				t.Errorf("the worker was collected: %t, want %t", got, c.removed)
			}
		})
	}
}

// A worker that writes its state directory is not idle, however old its row. A
// file dated later than now tells nothing of when it was written.
func TestAWorkerIsHeardOfByItsStateDirectory(t *testing.T) {
	dir := t.TempDir()
	y := newYard(t, nil)
	w := store.Worker{StateDir: dir, Heard: epoch}
	if got := y.c.heardOf(w); !got.Equal(epoch) {
		t.Errorf("an empty directory was heard of at %v", got)
	}
	file := filepath.Join(dir, "events.jsonl")
	y.must(os.WriteFile(file, nil, 0o600))
	y.clock.Advance(2 * time.Hour)
	for at, want := range map[time.Time]time.Time{epoch.Add(time.Hour): epoch.Add(time.Hour), epoch.Add(-time.Hour): epoch,
		epoch.Add(2 * time.Hour): epoch.Add(2 * time.Hour), epoch.Add(3 * time.Hour): epoch} {
		y.must(os.Chtimes(file, at, at))
		if got := y.c.heardOf(w); !got.Equal(want) {
			t.Errorf("written at %v it was heard of at %v, want %v", at, got, want)
		}
	}
}

// A mission control waits by design. One registered again with no process
// named, whose processes on record are an earlier life's, is reported once it
// is unheard of for long enough: nothing else would ever speak against it.
func TestAMissionControlNoProcessSpeaksForIsReportedOnceIdle(t *testing.T) {
	s := start(t, t.TempDir(), "hub", alone)
	y := newYard(t, nil, s)
	y.must(y.s.Register(t.Context(), store.Session{ID: "hub", Type: "mission-control", Program: "beta"},
		store.Launch{Launcher: "mc"}, store.Registration{Scope: "beta"}, &s.record))
	y.clock.Advance(y.c.Idle)
	if got := y.pass(); len(got) != 0 {
		t.Errorf("a mission control that runs was logged: %+v", got)
	}
	s.exit(t)
	y.must(y.s.Mirror(t.Context(), y.host, store.Mirrored{ID: "hub", Live: true, Scope: "beta", Death: "none"}))
	if got := y.pass(); len(got) != 0 {
		t.Errorf("one just registered was logged: %+v", got)
	}
	y.clock.Advance(y.c.Idle)
	y.one(store.LeftAlone, "last heard of")
	if y.state("hub") != store.LiveState {
		t.Error("an idle mission control was collected")
	}
}
