package sessions

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// REQ-F1.1: a completed worker is never collected while its process lives.
func TestACompletedWorkerThatRunsIsLeft(t *testing.T) {
	s := start(t, t.TempDir(), "w", alone)
	y := newYard(t, nil, s)
	y.worker("w", "mc", "", s)
	y.must(y.s.Complete(t.Context(), "w"))
	y.one(store.LeftAlone, "runs")
	if !alive(s.ids[0]) || y.state("w") != store.LiveState {
		t.Error("a completed worker was collected while it ran")
	}
}

// A state directory's note of where the worker was launched is read only from
// a plain file no longer than a path.
func TestWhereAWorkerWasLaunched(t *testing.T) {
	for name, c := range map[string]struct {
		make func(path string) error
		want string
	}{
		"a file":      {func(p string) error { return os.WriteFile(p, []byte("/work\n"), 0o600) }, "/work"},
		"a pipe":      {func(p string) error { return syscall.Mkfifo(p, 0o600) }, ""},
		"a link":      {func(p string) error { return os.Symlink("/etc/hostname", p) }, ""},
		"a long file": {func(p string) error { return os.WriteFile(p, make([]byte, longestPath+1), 0o600) }, ""},
		"nothing":     {func(string) error { return nil }, ""},
	} {
		dir := t.TempDir()
		if err := c.make(filepath.Join(dir, "cwd")); err != nil {
			t.Fatal(err)
		}
		if got := launchedIn(dir); got != c.want {
			t.Errorf("%s: %q, want %q", name, got, c.want)
		}
	}
}

// REQ-F1.5: a worker registered with the switch on runs from that moment, its
// line of the registry written or not.
func TestALiveRegisterRecordsTheProcessThatRuns(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	// A headless worker's runner carries no handle.
	s := start(t, t.TempDir(), "", alone)
	d := &desk{Shim: b.shim, script: FleetState, st: b.st, live: true}
	want := Decide(nil, verbRegister, []string{"w", "alpha", "--death-handle", process(s.pids[0])})
	if err := d.mirror(t.Context(), want.Row); err != nil {
		t.Fatal(err)
	}
	if w := b.worker("w"); len(w.Processes) != 1 || w.Processes[0].ID != s.ids[0] {
		t.Errorf("recorded %+v", w.Processes)
	}
	// The look that writes the first line has not read it yet.
	b.sync("w")
	if r := b.line(); r == nil || r.PID() != s.pids[0] {
		t.Errorf("a first line still due was not written: %+v", r)
	}
	b.sync()
}

// REQ-F1.1: a retire closes the worker its caller judged, and not one
// registered again since.
func TestARetireSparesAWorkerRegisteredSince(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha", "--backend", "tmux")
	held := *b.worker("w")
	b.want(0, "register", "w", "alpha", "--backend", "stream-json")
	err := b.st.RetireIf(t.Context(), "w", unmoved(&held))
	if !errors.Is(err, errMoved) || b.worker("w").State != store.LiveState {
		t.Errorf("retired with %v", err)
	}
	b.want(3, "retire", "w", "alpha", "--backend", "tmux")
	b.want(0, "retire", "w", "alpha", "--backend", "stream-json")
}

// REQ-F1.1: a worker keeps its first owner in the store, and is retired by the
// line that names a later one.
func TestARetireByALaterOwnerCloses(t *testing.T) {
	b := newBooth(t)
	b.want(0, "register", "w", "alpha", "--owner", "one")
	b.want(0, "register", "w", "alpha", "--owner", "two")
	b.turnOn()
	b.want(0, "retire", "w", "alpha", "--owner", "two")
	if w := b.worker("w"); w.State != store.RetiredState || w.Owner != "one" || !b.line().Closed {
		t.Errorf("the row is %+v", w)
	}
}

// REQ-F1.5: a worker the pass itself ended is retired by that pass, though its
// line of the registry, read again, now names a pid that is gone.
func TestAnEndedWorkerIsNotBroughtBackByItsLine(t *testing.T) {
	r := newRepo(t)
	r.write("notes.md", "mine")
	s := start(t, t.TempDir(), "w", alone)
	y, b := newYard(t, &r, s), newBooth(t)
	b.want(0, "register", "w", "alpha", "--owner", "boss", "--death-handle", process(s.pids[0]))
	y.worker("boss", "mc", "", nil)
	y.must(y.s.Register(t.Context(), store.Session{ID: "w", Type: "headless-worker", Program: "alpha", Worktree: r.worktree},
		store.Launch{Launcher: "boss"}, store.Registration{Scope: "alpha", Death: process(s.pids[0])}, &s.record))
	y.c.Sync = func(ctx context.Context, only ...string) ([]string, error) {
		return b.shim.Sync(ctx, y.s, true, only...)
	}
	y.must(y.s.Retire(t.Context(), "boss"))
	y.one(store.Collected, "reclaimed")
	if alive(s.ids[0]) || y.state("w") != store.RetiredState || present(r.worktree) {
		t.Error("the worker was not collected whole")
	}
}

// REQ-F1.5: a worker whose registration names a process nobody could tell for
// its own is unclear, whatever became of the one before.
func TestAnUntoldProcessIsUnclear(t *testing.T) {
	s, next := start(t, t.TempDir(), "w", alone), start(t, t.TempDir(), "", alone)
	y := newYard(t, nil, s, next)
	y.must(y.s.Register(t.Context(), store.Session{ID: "w", Type: "headless-worker", Program: "alpha"},
		store.Launch{Launcher: "mc"}, store.Registration{Scope: "alpha", Death: process(next.pids[0])}, &s.record))
	s.exit(t)
	y.one(store.LeftAlone, "unclear")
	if !alive(next.ids[0]) || y.state("w") != store.LiveState {
		t.Error("the worker was collected")
	}
}

// REQ-F1.5: nor does the process of a worker's earlier life speak for one
// registered again with no process named.
func TestAnEarlierLifesProcessIsNoProof(t *testing.T) {
	for death, later := range map[string]time.Duration{"none": time.Minute, "tmux-window main @3": 0, "tmux-window main @4": -time.Hour} {
		b, s := newBooth(t), start(t, t.TempDir(), "w", alone)
		b.turnOn()
		b.want(0, "register", "w", "alpha", "--death-handle", process(s.pids[0]))
		s.exit(t)
		b.want(0, "retire", "w", "alpha", "--death-handle", process(s.pids[0]))
		y := newYard(t, nil, s)
		c := *y.c
		c.Store = b.st
		if got, err := c.process(t.Context(), *b.worker("w")); err != nil || got != proc.Exited {
			t.Fatalf("a worker whose process exited is %v, %v", got, err)
		}
		b.clock.Advance(later)
		b.want(0, "register", "w", "alpha", "--death-handle", death)
		if got, err := c.process(t.Context(), *b.worker("w")); err != nil || got != proc.Unclear {
			t.Errorf("registered again by %q, the worker is %v, %v", death, got, err)
		}
		if f, err := c.judge(t.Context(), *b.worker("w"), &survey{}); err != nil || f.candidate {
			t.Errorf("nothing speaks against it, yet it is a candidate (%q), %v", f.verdict.Reason, err)
		}
	}
}

// REQ-F1.5: a worker retired and registered again with the same line is not the
// one that was judged, whatever the clock says.
func TestAnotherRegistrationIsAnotherLife(t *testing.T) {
	for _, later := range []time.Duration{time.Minute, 0, -time.Hour} {
		b := newBooth(t)
		b.turnOn()
		b.want(0, "register", "w", "alpha", "--owner", "one", "--backend", "tmux")
		was := *b.worker("w")
		b.clock.Advance(later)
		b.want(0, "retire", "w", "alpha", "--owner", "one", "--backend", "tmux")
		b.clock.Advance(-later)
		b.want(0, "register", "w", "alpha", "--owner", "one", "--backend", "tmux")
		if now := *b.worker("w"); sameLife(was, now) || !now.Registered.After(was.Registered) {
			t.Errorf("retired %v later and registered again, it passes for the worker before", later)
		}
	}
}

// REQ-F1.5: each thing a life is told by tells it alone.
func TestALifeIsToldByEachOfItsMarks(t *testing.T) {
	life := func() store.Worker {
		return store.Worker{ID: "w", Owner: "one", OwnerRole: "alpha", State: store.LiveState, Scope: "alpha", Backend: "tmux",
			Registered: epoch, Processes: []store.Process{{PID: 100, Start: "a"}}}
	}
	if !sameLife(life(), life()) {
		t.Error("one life passes for two")
	}
	for name, change := range map[string]func(*store.Worker){
		"state":        func(w *store.Worker) { w.State = store.RetiredState },
		"registration": func(w *store.Worker) { w.Backend = "stream-json" },
		"time":         func(w *store.Worker) { w.Registered = epoch.Add(time.Second) },
		"owner":        func(w *store.Worker) { w.Owner = "two" },
		"owner's role": func(w *store.Worker) { w.OwnerRole = "beta" },
		"process":      func(w *store.Worker) { w.Processes[0].Start = "b" },
		"no process":   func(w *store.Worker) { w.Processes = nil },
	} {
		now := life()
		change(&now)
		if sameLife(life(), now) {
			t.Errorf("another %s passes for the same life", name)
		}
	}
}

// A register that repeats the row takes its name away, as the body's does.
func TestARepeatedRegisterClearsTheName(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha")
	b.want(0, "amend", "w", "--name", "one", "--inbox", "one.sock")
	b.want(0, "register", "w", "alpha")
	if r := b.line(); r.Name != absent || r.Inbox != absent || b.worker("w").Name != "" {
		t.Errorf("the line is %+v", r)
	}
}

// With the switch on, a registry that cannot be read is no leave to retire, and
// neither is a fleet home that cannot be named.
func TestARetireNeedsTheRegistryRead(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha")
	registry := filepath.Join(b.home, "registry")
	if err := errors.Join(os.Remove(registry), os.Mkdir(registry, 0o700)); err != nil {
		t.Fatal(err)
	}
	b.want(2, "retire", "w", "alpha")
	b.nameHome("")
	b.want(2, "retire", "w", "alpha")
	if b.replacement != nil {
		t.Errorf("the body was asked: %v", b.replacement)
	}
}

// With no store read either, a home the script gives no name for is no leave to
// retire: the same script may name one a moment later.
func TestARetireNeedsTheHomeNamed(t *testing.T) {
	b := newBooth(t)
	b.shim.Root = t.TempDir()
	if err := os.MkdirAll(filepath.Join(b.shim.Root, "scripts"), 0o700); err != nil {
		t.Fatal(err)
	}
	b.shim.Store = func(context.Context) (*store.Store, error) { return nil, errors.New("no store") }
	refused := func(when string) {
		t.Helper()
		b.want(2, "retire", "w", "alpha")
		if b.replacement != nil {
			t.Errorf("when %s, the body was asked: %v", when, b.replacement)
		}
	}
	refused("the script cannot run")
	if err := os.WriteFile(filepath.Join(b.shim.Root, "scripts", FleetState+"-shell.sh"), []byte("#!/bin/sh\nexit 2\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	refused("the script fails")
}

// at0 is a clock on which every wait is over at once.
type at0 struct{ clock.Clock }

func (c at0) After(time.Duration) <-chan time.Time {
	done := make(chan time.Time, 1)
	done <- c.Now()
	return done
}

// REQ-H1.7: with the switch off a caller does not wait for a busy store: the
// busy timeout here is one no test would see the end of.
func TestABusyStoreHoldsNoCallBack(t *testing.T) {
	b := newBooth(t)
	b.want(0, "register", "w", "alpha")
	db, err := sql.Open("sqlite", filepath.Join(b.dir, "core.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	held, err := db.Conn(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	if _, err := held.ExecContext(t.Context(), "BEGIN IMMEDIATE"); err != nil {
		t.Fatal(err)
	}
	b.shim.Clock = at0{b.shim.Clock}
	b.shim.Store = func(ctx context.Context) (*store.Store, error) {
		return store.Open(ctx, store.Options{Dir: b.dir, BusyTimeout: 24 * time.Hour, Snapshots: 1, Clock: b.shim.Clock})
	}
	b.want(0, "amend", "w", "--name", "one")
	if b.line().Name != "one" {
		t.Error("the body did not answer")
	}
	if err := errors.Join(held.Close()); err != nil {
		t.Fatal(err)
	}
}

// A call ended by a signal while the fleet home is asked for ends, and never
// goes on to the body.
func TestASignalEndsTheCall(t *testing.T) {
	b := newBooth(t)
	root := t.TempDir()
	b.shim.Root = root
	if err := os.MkdirAll(filepath.Join(root, "scripts"), 0o700); err != nil {
		t.Fatal(err)
	}
	body := "#!/bin/sh\n[ \"$1\" = root ] && kill -TERM $$\nexit 0\n"
	if err := os.WriteFile(filepath.Join(root, "scripts", FleetState+"-shell.sh"), []byte(body), 0o700); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"register", "w", "alpha"}, {"lock"}} {
		b.want(128+int(syscall.SIGTERM), args...)
		if b.replacement != nil {
			t.Errorf("%v went on to the body", args)
		}
	}
}
