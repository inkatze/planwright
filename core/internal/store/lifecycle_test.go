package store

import (
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/proc"
)

// table is a process table a test sets: the start time each live pid has. It
// answers one pid at a time and has no way to be scanned.
type table map[int]string

func (p table) Read(pid int) (proc.Info, error) {
	start, ok := p[pid]
	switch {
	case !ok:
		return proc.Info{}, proc.ErrGone
	case start == "?":
		return proc.Info{}, proc.ErrUnclear
	}
	return proc.Info{PID: pid, Start: start}, nil
}

func process(pid int, start string) Process {
	return Process{Kind: ProcessSession, Root: "/plugin/1", PID: pid, Start: start, PGID: pid}
}

func (p people) registered(id, program, launcher string, pr Process) {
	p.t.Helper()
	err := p.s.Register(p.t.Context(), Session{ID: id, Type: "headless-worker", Program: program}, Launch{Launcher: launcher},
		Registration{Scope: "alpha:task-1", Backend: "stream-json"}, &pr)
	if err != nil {
		p.t.Fatal(err)
	}
}

func (s *Store) processes(t *testing.T, session string) []Process {
	t.Helper()
	ps, err := s.Processes(t.Context(), ProcessQuery{Session: session})
	if err != nil {
		t.Fatal(err)
	}
	return ps
}

// REQ-F1.1: a recovered and a relaunched worker keep the owner recorded at
// launch, and one row.
func TestRecoverAndRelaunchKeepTheOwner(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.mc("mc", "alpha")
	p.registered("w", "alpha", "mc", process(100, "a"))
	host := table{100: "a"}

	next := process(200, "b")
	if err := s.Relaunch(t.Context(), host, "w", next); !errors.Is(err, ErrStillRuns) {
		t.Fatalf("a worker whose process runs was relaunched: %v", err)
	}
	if err := s.Relaunch(t.Context(), table{100: "?"}, "w", next); !errors.Is(err, ErrStillRuns) {
		t.Fatalf("a worker whose process is unclear was relaunched: %v", err)
	}
	delete(host, 100)
	if err := s.Relaunch(t.Context(), host, "w", next); err != nil {
		t.Fatal(err)
	}
	host[200] = "b"
	if err := s.Retire(t.Context(), "w"); err != nil {
		t.Fatal(err)
	}
	if err := s.Recover(t.Context(), "w"); err != nil {
		t.Fatal(err)
	}
	if got := s.one(t, "SELECT owner_role||'/'||launcher||'/'||state||'/'||count(*) FROM sessions WHERE id='w'"); got != "alpha/mc/live/1" {
		t.Errorf("after a relaunch, a retire and a recover: %s", got)
	}
	var running []int
	for _, pr := range s.processes(t, "w") {
		if pr.State == ProcessRunning {
			running = append(running, pr.PID)
		}
	}
	if !slices.Equal(running, []int{200}) {
		t.Errorf("the recorded process is %v, want the relaunched one alone", running)
	}
	for _, id := range []string{"none", ""} {
		if s.Recover(t.Context(), id) == nil || s.Relaunch(t.Context(), host, id, next) == nil {
			t.Errorf("a session %q with no row was recovered or relaunched", id)
		}
	}
}

// REQ-F1.1: a registration is later than the one it follows, whatever the clock
// says, so no two lives of a worker share a time.
func TestARegistrationIsLaterThanTheOneBefore(t *testing.T) {
	s := open(t, options(t))
	row := Mirrored{ID: "w", Live: true, Scope: "alpha"}
	gone := row
	gone.Closed = true
	mirror := func(m Mirrored) time.Time {
		t.Helper()
		if err := s.Mirror(t.Context(), table{}, m); err != nil {
			t.Fatal(err)
		}
		w, err := s.Worker(t.Context(), "w")
		if err != nil {
			t.Fatal(err)
		}
		return w.Registered
	}
	before := mirror(row)
	for _, later := range []time.Duration{0, -time.Hour, time.Hour, time.Minute} {
		mirror(gone)
		fake(s).Advance(later)
		after := mirror(row)
		if !after.After(before) {
			t.Errorf("registered again %v later, at %v, after %v", later, after, before)
		}
		before = after
	}
	if !before.Equal(fake(s).Now()) {
		t.Errorf("with the clock past it, the time is %v, want %v", before, fake(s).Now())
	}
}

// REQ-F1.1: a transition that fails part way leaves the row, the process and
// the registration as they were.
func TestACrashMidTransitionLeavesThePriorState(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.mc("mc", "alpha")
	p.registered("w", "alpha", "mc", process(100, "a"))
	state := func() string {
		return s.one(t, `SELECT group_concat(id||state||coalesce(scope,'')||updated, ',') FROM (SELECT * FROM sessions ORDER BY id)`) +
			"|" + s.one(t, "SELECT group_concat(session||pid||state, ',') FROM processes")
	}
	before := state()
	fake(s).Advance(time.Minute)
	// The process write is each transition's last statement.
	if err := s.exec(t.Context(), `CREATE TRIGGER crash BEFORE INSERT ON processes BEGIN SELECT RAISE(ABORT, 'crash'); END`); err != nil {
		t.Fatal(err)
	}
	next := process(200, "b")
	if err := s.Relaunch(t.Context(), table{}, "w", next); err == nil {
		t.Error("a relaunch outlived its crash")
	}
	if err := s.Register(t.Context(), Session{ID: "v", Type: "headless-worker"}, Launch{Launcher: "mc"}, Registration{}, &next); err == nil {
		t.Error("a registration outlived its crash")
	}
	if got := state(); got != before {
		t.Errorf("after two crashes:\n%s\nwant\n%s", got, before)
	}
}

// A process is recorded whole or not at all: never a pid of 1 or below, and
// never without the start time and the root that tell it apart.
func TestAProcessIsRecordedWholeOrRefused(t *testing.T) {
	s := open(t, options(t))
	for name, spoil := range map[string]func(*Process){
		"init":           func(p *Process) { p.PID = 1 },
		"a group":        func(p *Process) { p.PID = -100 },
		"init's group":   func(p *Process) { p.PGID = 1 },
		"no start":       func(p *Process) { p.Start = "" },
		"no root":        func(p *Process) { p.Root = "" },
		"a relative one": func(p *Process) { p.Root = "plugin" },
		"no kind":        func(p *Process) { p.Kind = "" },
	} {
		pr := process(100, "a")
		spoil(&pr)
		if _, err := s.RecordProcess(t.Context(), pr); err == nil {
			t.Errorf("recorded a process with %s", name)
		}
	}
	if len(s.processes(t, "")) != 0 {
		t.Error("a refused process left a row")
	}
}

// One that is refused is named, and keeps no other from being recorded.
func TestWhatWasToldToEndIsRecordedOneByOne(t *testing.T) {
	s := open(t, options(t))
	if err := s.LaunchSession(t.Context(), Session{ID: "w", Type: "headless-worker"}, Launch{}); err != nil {
		t.Fatal(err)
	}
	bad, good := process(100, "a"), process(101, "b")
	bad.PGID = 1
	if err := s.RecordTold(t.Context(), "w", []Process{bad, good}); !errors.Is(err, proc.ErrProtected) {
		t.Errorf("the refused one gave %v", err)
	}
	if got := s.processes(t, "w"); len(got) != 1 || got[0].PID != 101 || got[0].Kind != ProcessTold {
		t.Errorf("recorded %+v", got)
	}
}

// REQ-F1.7: a long-lived process is recorded under its program with its root.
func TestAProgramsProcessesCarryTheirRoots(t *testing.T) {
	s := open(t, options(t))
	loop := process(300, "c")
	loop.Kind, loop.Name, loop.Program = ProcessLoop, "ci watch", "alpha"
	id, err := s.RecordProcess(t.Context(), loop)
	if err != nil {
		t.Fatal(err)
	}
	other := loop
	other.PID, other.Program = 301, "beta"
	if _, err := s.RecordProcess(t.Context(), other); err != nil {
		t.Fatal(err)
	}
	if again, err := s.RecordProcess(t.Context(), loop); err != nil || again != id {
		t.Errorf("recorded again it is number %d, want %d, %v", again, id, err)
	}
	read := func(q ProcessQuery) []Process {
		t.Helper()
		ps, err := s.Processes(t.Context(), q)
		if err != nil {
			t.Fatal(err)
		}
		return ps
	}
	got := read(ProcessQuery{Program: "alpha", Running: true})
	if len(got) != 1 || got[0].PID != 300 || got[0].Root != "/plugin/1" || got[0].Name != "ci watch" || got[0].Number != id {
		t.Errorf("alpha's processes: %+v", got)
	}
	if err := s.EndProcess(t.Context(), id, ProcessEnded); err != nil {
		t.Fatal(err)
	}
	if got := read(ProcessQuery{Program: "alpha", Running: true}); len(got) != 0 {
		t.Errorf("an ended process is still running: %+v", got)
	}
	if err := s.EndProcess(t.Context(), id, "gone"); err == nil {
		t.Error("a process took a state the store does not know")
	}
}

// REQ-F1.1: a row is collected only when the evidence, read inside the
// transaction that retires it, still proves it dead.
func TestCollectionReadsItsEvidenceInTheTransaction(t *testing.T) {
	s := open(t, options(t))
	p := people{t, s}
	p.mc("mc", "alpha")
	p.registered("w", "alpha", "mc", process(100, "a"))
	if err := s.Complete(t.Context(), "w"); err != nil {
		t.Fatal(err)
	}
	changed := errors.New("the process runs")
	if err := s.CollectProven(t.Context(), "w", func(Worker) error { return changed }); !errors.Is(err, changed) {
		t.Errorf("collected on refused evidence: %v", err)
	}
	if got := s.one(t, "SELECT state FROM sessions WHERE id='w'"); got != "live" {
		t.Errorf("a completed row whose process lives is %s", got)
	}
	var seen Worker
	if err := s.CollectProven(t.Context(), "w", func(w Worker) error { seen = w; return nil }); err != nil {
		t.Fatal(err)
	}
	if seen.ID != "w" || !seen.Completed || len(seen.Processes) != 1 || seen.Processes[0].PID != 100 || seen.Scope != "alpha:task-1" {
		t.Errorf("the evidence was asked of %+v", seen)
	}
	if got := s.one(t, "SELECT state FROM sessions WHERE id='w'"); got != "retired" {
		t.Errorf("a collected row is %s", got)
	}
	if err := s.CollectProven(t.Context(), "w", nil); err == nil || !strings.Contains(err.Error(), "evidence") {
		t.Errorf("collected with no evidence asked for: %v", err)
	}
}
