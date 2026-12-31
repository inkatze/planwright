package sessions

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// installs makes two install roots and gives them.
func installs(t *testing.T) (old, fresh string) {
	t.Helper()
	at := t.TempDir()
	old, fresh = filepath.Join(at, "1.0.0"), filepath.Join(at, "1.1.0")
	for _, dir := range []string{old, fresh} {
		if err := os.Mkdir(dir, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	return old, fresh
}

func (y *yard) loops() *Loops { return &Loops{Store: y.s, Host: y.host, Ender: y.c.Ender} }

func (y *yard) running(program string) []string {
	y.t.Helper()
	ps, err := y.s.Processes(y.t.Context(), store.ProcessQuery{Program: program, Running: true})
	y.must(err)
	var names []string
	for _, p := range ps {
		names = append(names, p.Name)
	}
	return names
}

func (y *yard) failures() []string {
	y.t.Helper()
	items, err := y.s.Listing(y.t.Context(), y.c.Routing, "mc")
	y.must(err)
	var out []string
	for _, it := range items {
		if it.Item.Kind == store.KindFailure && it.Item.Owner == store.Operator {
			out = append(out, it.Item.Body)
		}
	}
	return out
}

// REQ-F1.7: moving onto a new install ends every recorded loop of the program
// on another root, its child included, and leaves another program's and the
// one already on the new root.
func TestAMoveEndsTheLoopsOfTheOldInstall(t *testing.T) {
	old, fresh := installs(t)
	was := start(t, t.TempDir(), "mc", "child")
	stays := start(t, t.TempDir(), "mc", alone)
	others := start(t, t.TempDir(), "mc", alone)
	y := newYard(t, nil, was, stays, others)
	l := y.loops()
	y.must(l.Record(t.Context(), store.Process{Program: "alpha", Kind: store.ProcessLoop, Name: "was", Root: old, ID: was.ids[0]}))
	y.must(l.Record(t.Context(), store.Process{Program: "alpha", Kind: store.ProcessLoop, Name: "stays", Root: fresh, ID: stays.ids[0]}))
	y.must(l.Record(t.Context(), store.Process{Program: "beta", Kind: store.ProcessRunner, Name: "others", Root: old, ID: others.ids[0]}))
	moved, err := l.Move(t.Context(), "alpha", fresh)
	if err != nil || len(moved) != 1 || moved[0].Name != "was" || moved[0].State != store.ProcessEnded {
		t.Fatalf("moved %v, %v", moved, err)
	}
	for _, id := range was.ids {
		if alive(id) {
			t.Errorf("pid %d of the old install still runs", id.PID)
		}
	}
	if !alive(stays.ids[0]) || !alive(others.ids[0]) {
		t.Error("the move ended a loop it had no business with")
	}
	if got := y.running("alpha"); !slices.Equal(got, []string{"stays"}) {
		t.Errorf("recorded as running: %v", got)
	}
	if got := y.failures(); len(got) > 0 {
		t.Errorf("a clean move raised %v", got)
	}
}

// REQ-F1.7: a loop that will not end is raised as a failure, once.
func TestALoopThatWillNotEndIsAFailure(t *testing.T) {
	old, fresh := installs(t)
	was := start(t, t.TempDir(), "mc", alone)
	y := newYard(t, nil, was)
	y.host.refuse[was.ids[0].PID] = true
	l := y.loops()
	y.must(l.Record(t.Context(), store.Process{Program: "alpha", Kind: store.ProcessLoop, Name: "was", Root: old, ID: was.ids[0]}))
	for range 2 {
		moved, err := l.Move(t.Context(), "alpha", fresh)
		if err != nil || len(moved) != 1 || moved[0].Name != "was" || moved[0].State != store.ProcessStuck {
			t.Fatalf("moved %v, %v", moved, err)
		}
	}
	if got := y.failures(); len(got) != 1 || !strings.Contains(got[0], "was") || !strings.Contains(got[0], "could not be ended") {
		t.Errorf("raised %v", got)
	}
}

// REQ-F1.7: a recorded process on a root that is not the installed one is a
// failure, one that has ended is not, and neither is touched.
func TestALoopOffTheInstalledRootIsAFailure(t *testing.T) {
	old, fresh := installs(t)
	was, gone, good := start(t, t.TempDir(), "mc", alone), start(t, t.TempDir(), "mc", alone), start(t, t.TempDir(), "mc", alone)
	y := newYard(t, nil, was, gone, good)
	l := y.loops()
	for name, s := range map[string]*started{"was": was, "gone": gone} {
		y.must(l.Record(t.Context(), store.Process{Program: "alpha", Kind: store.ProcessLoop, Name: name, Root: old, ID: s.ids[0]}))
	}
	y.must(l.Record(t.Context(), store.Process{Program: "alpha", Kind: store.ProcessLoop, Name: "good", Root: fresh, ID: good.ids[0]}))
	gone.exit(t)
	link := filepath.Join(t.TempDir(), "current")
	y.must(os.Symlink(fresh, link))
	for range 2 {
		y.must(l.Strays(t.Context(), link))
	}
	if got := y.failures(); len(got) != 1 || !strings.Contains(got[0], "was") || !strings.Contains(got[0], old) {
		t.Errorf("raised %v", got)
	}
	if !alive(was.ids[0]) {
		t.Error("a stray was ended, not only raised")
	}
	if got := y.running("alpha"); !slices.Equal(got, []string{"good", "was"}) && !slices.Equal(got, []string{"was", "good"}) {
		t.Errorf("recorded as running: %v", got)
	}
}

// A process is recorded as the process table has it, and one that cannot be
// read, or is another start of its pid, is not recorded at all.
func TestALoopIsRecordedAsItRuns(t *testing.T) {
	root, _ := installs(t)
	s := start(t, t.TempDir(), "mc", alone)
	y := newYard(t, nil, s)
	l := y.loops()
	y.must(l.Record(t.Context(), store.Process{Program: "alpha", Kind: store.ProcessRunner, Name: "runner", Root: root, PID: s.ids[0].PID}))
	ps, err := y.s.Processes(t.Context(), store.ProcessQuery{Program: "alpha"})
	y.must(err)
	if len(ps) != 1 || ps[0].ID != s.ids[0] || ps[0].PGID != s.record.PGID {
		t.Errorf("recorded %+v", ps)
	}
	for name, id := range map[string]proc.ID{"another start": {PID: s.ids[0].PID, Start: "other"}, "init": {PID: 1}} {
		if err := l.Record(t.Context(), store.Process{Program: "alpha", Kind: store.ProcessRunner, Name: "runner", Root: root, ID: id}); err == nil {
			t.Errorf("%s was recorded", name)
		}
	}
	if err := l.Record(t.Context(), store.Process{Program: "alpha", Kind: store.ProcessSession, Name: "x", Root: root, ID: s.ids[0]}); err == nil {
		t.Error("a session was recorded as a loop")
	}
}

// REQ-F1.7: a program's loop outlives the session that started it, though it
// carries that session's handle: only the move ends it.
func TestCollectingASessionLeavesTheProgramsLoops(t *testing.T) {
	root, _ := installs(t)
	loop := start(t, t.TempDir(), "w1", "child")
	worker := start(t, t.TempDir(), "w1", alone)
	y := newYard(t, nil, loop, worker)
	y.must(y.loops().Record(t.Context(), store.Process{Program: "alpha", Kind: store.ProcessLoop, Name: "loop", Root: root, ID: loop.ids[0]}))
	left, err := y.c.Ender.End(t.Context(), "w1", []store.Process{worker.record})
	if err != nil || len(left) > 0 {
		t.Fatalf("left %v, %v", left, err)
	}
	if alive(worker.ids[0]) {
		t.Error("the worker still runs")
	}
	for _, id := range loop.ids {
		if !alive(id) {
			t.Error("the program's loop was ended with the session")
		}
	}
}
