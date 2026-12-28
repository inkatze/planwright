package sessions

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// tally counts what a pass asks of the host.
type tally struct {
	*watched
	reads, holdings int
	// unclear are the times it cannot tell who holds a directory for.
	unclear map[time.Time]bool
}

func (h *tally) Read(pid int) (proc.Info, error) {
	h.reads++
	return h.watched.Read(pid)
}

func (h *tally) Holding(ctx context.Context, dir string, since time.Time) ([]int, error) {
	h.holdings++
	if h.unclear[since] {
		return nil, proc.ErrUnclear
	}
	return h.watched.Holding(ctx, dir, since)
}

func (y *yard) counted() *tally {
	h := &tally{watched: y.host, unclear: map[time.Time]bool{}}
	y.c.Host, y.trees.Host = h, h
	return h
}

// countGit has every git command from here on write a line, and gives how many
// did.
func countGit(t *testing.T) func() int {
	t.Helper()
	git, err := exec.LookPath("git")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	lines := filepath.Join(dir, "lines")
	if err := os.WriteFile(filepath.Join(dir, "git"), []byte("#!/bin/sh\necho x >>'"+lines+"'\nexec '"+git+"' \"$@\"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	return func() int {
		b, err := os.ReadFile(lines)
		if err != nil {
			t.Fatal(err)
		}
		return strings.Count(string(b), "\n")
	}
}

// gone is a worker whose recorded process has exited: no host gives out a pid
// that high.
func gone(n int) *started {
	pid := 5_000_000 + n
	return &started{record: store.Process{ID: proc.ID{PID: pid, Start: "gone"}, PGID: pid, Root: "/plugin/1"}}
}

// A pass judges every worker by one look at each worktree, however many
// workers name it: where all have exited, the git commands and the searches of
// the process table do not grow with them, and the process of each is read
// twice at most.
func TestAPassLooksAtAWorktreeOnce(t *testing.T) {
	asked := map[int]int{}
	for _, workers := range []int{1, 8} {
		r := newRepo(t)
		y := newYard(t, &r)
		y.c.Live = false
		for i := range workers {
			y.worker("w"+strconv.Itoa(i), "mc", r.worktree, gone(i))
			y.clock.Advance(time.Second)
		}
		h, git := y.counted(), countGit(t)
		got := y.pass()
		if len(got) != workers {
			t.Errorf("%d workers: logged %+v", workers, got)
		}
		for _, l := range got {
			if l.Outcome != store.WouldCollect {
				t.Errorf("%d workers: logged %+v", workers, l)
			}
		}
		// The one read more is the pass's own process, for its lease.
		if asked[workers] = git(); h.holdings != 1 || y.trees.looks != 1 || h.reads > 2*workers+1 {
			t.Errorf("%d workers: %d looks, %d searches, %d processes read", workers, y.trees.looks, h.holdings, h.reads)
		}
	}
	if asked[1] == 0 || asked[8] != asked[1] {
		t.Errorf("git commands by the number of workers: %v", asked)
	}
}

// Who holds a worktree is asked again for a worker registered at another time,
// where that decides.
func TestWhoHoldsAWorktreeIsAskedForTheWorker(t *testing.T) {
	r := newRepo(t)
	y := newYard(t, &r)
	y.c.Live = false
	h := y.counted()
	y.worker("boss", "mc", "", nil)
	h.unclear[y.clock.Now()] = true
	y.worker("exited", "boss", r.worktree, gone(0))
	y.clock.Advance(time.Second)
	y.worker("ownerless", "boss", r.worktree, nil)
	y.must(y.s.Retire(t.Context(), "boss"))
	for _, l := range y.pass() {
		if l.Outcome != store.WouldCollect {
			t.Errorf("logged %+v", l)
		}
	}
	if y.trees.looks != 1 || h.holdings != 2 {
		t.Errorf("%d looks, %d searches", y.trees.looks, h.holdings)
	}
}

// A pass lists the workers once to judge by, and an act lists them again.
func TestTheWorkersAreListedOnceToJudgeBy(t *testing.T) {
	r := newRepo(t)
	other := filepath.Join(filepath.Dir(r.worktree), "task-2")
	r.git(r.main, "worktree", "add", "-q", "-b", "two", other)
	r.git(other, "push", "-q", "-u", "origin", "two")
	y := newYard(t, &r)
	y.worker("w", "mc", r.worktree, gone(0))
	free := func(dir string, seen *survey) Fact {
		t.Helper()
		w, err := y.s.Worker(t.Context(), "w")
		y.must(err)
		tree, err := y.c.tree(t.Context(), *w, dir, seen)
		y.must(err)
		return tree.Free
	}
	seen := &survey{}
	if got := free(r.worktree, seen); got != Yes {
		t.Fatalf("a worktree nobody holds is %v", got)
	}
	y.worker("late", "mc", other, nil)
	if got := free(other, seen); got != Yes {
		t.Errorf("by the same survey it is %v: the workers were listed again", got)
	}
	if got := free(other, &survey{}); got != No {
		t.Errorf("by a new survey it is %v, though a worker is in it", got)
	}
}

// A worker that comes into a worktree once it was judged keeps it: the workers
// are listed again before it is removed.
func TestAnActListsTheWorkersAgain(t *testing.T) {
	// The second look is the act's first, and the third is made before the
	// worktree is removed.
	for _, look := range []int{2, 3} {
		r := newRepo(t)
		y := newYard(t, &r)
		y.worker("w", "mc", r.worktree, gone(0))
		y.trees.then = func(n int, _ *Tree) {
			if n == look {
				y.worker("late", "mc", r.worktree, nil)
			}
		}
		got := y.pass()
		if len(got) == 0 || got[0].Session != "w" || got[0].Outcome != store.LeftAlone || !strings.Contains(got[0].Reason, "holds its worktree") || !present(r.worktree) {
			t.Errorf("a worker came at look %d: logged %+v; the worktree is there: %t", look, got, present(r.worktree))
		}
	}
}

// In a pass that acts, what is ended and removed for one worker is seen when
// the next one of the same worktree is judged.
func TestAPassThatActsLooksAgain(t *testing.T) {
	r := newRepo(t)
	y := newYard(t, &r)
	for i := range 3 {
		y.worker("w"+strconv.Itoa(i), "mc", r.worktree, gone(i))
	}
	var found []bool
	y.trees.then = func(_ int, seen *Tree) { found = append(found, seen.Gone) }
	got := y.pass()
	for _, l := range got {
		if l.Outcome != store.Collected {
			t.Errorf("logged %+v", l)
		}
	}
	// The first is looked at to judge it, to act on it and to remove its
	// worktree; the others to judge and to act.
	want := []bool{false, false, false, true, true, true, true}
	if len(got) != 3 || present(r.worktree) || len(found) != len(want) {
		t.Fatalf("logged %+v; the looks found it gone: %v", got, found)
	}
	for i := range want {
		if found[i] != want[i] {
			t.Errorf("look %d found it gone: %t", i+1, found[i])
		}
	}
}
