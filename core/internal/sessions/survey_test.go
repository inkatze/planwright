package sessions

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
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
	// fades is a pid that is read once, and is unclear from then on.
	fades int
	faded bool
}

func (h *tally) Read(pid int) (proc.Info, error) {
	h.reads++
	if pid == h.fades {
		if h.faded {
			return proc.Info{}, proc.ErrUnclear
		}
		h.faded = true
	}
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
	for apart, searches := range map[time.Duration]int{time.Second: 2, 0: 1} {
		r := newRepo(t)
		y := newYard(t, &r)
		y.c.Live = false
		h := y.counted()
		y.worker("boss", "mc", "", nil)
		h.unclear[y.clock.Now()] = apart != 0
		y.worker("exited", "boss", r.worktree, gone(0))
		y.clock.Advance(apart)
		y.worker("ownerless", "boss", r.worktree, nil)
		y.must(y.s.Retire(t.Context(), "boss"))
		got := y.pass()
		if len(got) != 2 {
			t.Errorf("registered %v apart: logged %+v", apart, got)
		}
		for _, l := range got {
			if l.Outcome != store.WouldCollect {
				t.Errorf("registered %v apart: logged %+v", apart, l)
			}
		}
		if y.trees.looks != 1 || h.holdings != searches {
			t.Errorf("registered %v apart: %d looks, %d searches", apart, y.trees.looks, h.holdings)
		}
	}
}

// A worktree found free for one worker is not free for another it is unclear
// for. The second is a shadow row, known by its state directory alone.
func TestAWorktreeFreeForOneWorkerMayBeUnclearForAnother(t *testing.T) {
	r := newRepo(t)
	y := newYard(t, &r)
	y.c.Live = false
	h := y.counted()
	state := t.TempDir()
	y.must(os.WriteFile(filepath.Join(state, "cwd"), []byte(r.worktree+"\n"), 0o600))
	y.worker("boss", "mc", "", nil)
	h.unclear[y.clock.Now()] = true
	y.must(y.s.Mirror(t.Context(), y.host, store.Mirrored{ID: "old", Owner: "boss", Scope: "alpha:task-1", StateDir: state}))
	y.clock.Advance(time.Second)
	y.worker("exited", "mc", r.worktree, gone(0))
	y.must(y.s.Retire(t.Context(), "boss"))
	got := y.pass()
	if len(got) != 2 || got[0].Session != "exited" || got[0].Outcome != store.WouldCollect ||
		got[1].Session != "old" || got[1].Outcome != store.LeftAlone || !strings.Contains(got[1].Reason, "holds its worktree open is unclear") {
		t.Errorf("logged %+v", got)
	}
	if y.trees.looks != 1 {
		t.Errorf("%d looks", y.trees.looks)
	}
}

// Who holds a worktree is asked for a worker by how its process reads when it
// is judged, though it read as exited when the worktree was looked at.
func TestAWorkerThatReadAsExitedIsAskedForOnceUnclear(t *testing.T) {
	r := newRepo(t)
	y := newYard(t, &r)
	y.c.Live = false
	h := y.counted()
	y.worker("boss", "mc", "", nil)
	y.worker("exited", "mc", r.worktree, gone(0))
	y.clock.Advance(time.Second)
	h.unclear[y.clock.Now()] = true
	fading := gone(1)
	h.fades = fading.record.PID
	y.worker("fading", "boss", r.worktree, fading)
	y.must(y.s.Retire(t.Context(), "boss"))
	got := y.pass()
	if len(got) != 2 || got[0].Session != "exited" || got[0].Outcome != store.WouldCollect ||
		got[1].Session != "fading" || got[1].Outcome != store.LeftAlone || !strings.Contains(got[1].Reason, "holds its worktree open is unclear") {
		t.Errorf("logged %+v", got)
	}
	if y.trees.looks != 1 || h.holdings != 2 {
		t.Errorf("%d looks, %d searches", y.trees.looks, h.holdings)
	}
}

// Of two workers in one worktree, each holds it for the other, whichever of
// them it was looked at for.
func TestTwoWorkersHoldAWorktreeForEachOther(t *testing.T) {
	r := newRepo(t)
	y := newYard(t, &r)
	y.c.Live = false
	y.worker("boss", "mc", "", nil)
	y.worker("a", "boss", r.worktree, nil)
	y.worker("b", "boss", r.worktree, nil)
	y.must(y.s.Retire(t.Context(), "boss"))
	got := y.pass()
	if len(got) != 2 || y.trees.looks != 1 {
		t.Errorf("%d looks, logged %+v", y.trees.looks, got)
	}
	for _, l := range got {
		if l.Outcome != store.LeftAlone || !strings.Contains(l.Reason, "a process holds its worktree") {
			t.Errorf("logged %+v", l)
		}
	}
}

// A look that failed is made again for the next worker. That a directory is no
// worktree is an answer, and serves them all.
func TestAFailedLookIsNotKept(t *testing.T) {
	r := newRepo(t)
	dangling := filepath.Join(t.TempDir(), "link")
	if err := os.Symlink(dangling+".none", dangling); err != nil {
		t.Fatal(err)
	}
	for dir, looks := range map[string]int{dangling: 2, t.TempDir(): 1} {
		y := newYard(t, &r)
		y.c.Live = false
		y.worker("w0", "mc", dir, gone(0))
		y.worker("w1", "mc", dir, gone(1))
		y.clock.Advance(y.c.Interval)
		failed := y.c.Pass(t.Context())
		got, err := y.s.Collections(t.Context(), y.clock.Now())
		y.must(err)
		if fails := looks == 2; (failed != nil) != fails || (len(got) == 0) != fails || y.trees.looks != looks {
			t.Errorf("%s: %d looks, logged %+v, %v", dir, y.trees.looks, got, failed)
		}
		for _, l := range got {
			if l.Outcome != store.WouldCollect {
				t.Errorf("%s: logged %+v", dir, l)
			}
		}
	}
}

// One survey lists the workers once to judge by, and a new one, as an act
// takes, lists them again.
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
		tree, err := y.c.tree(t.Context(), *w, dir, proc.Exited, seen)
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

// A worker that runs is not ended once another came into its worktree, though
// it was judged dead before that.
func TestARunningWorkerIsNotEndedByAnOldListing(t *testing.T) {
	r := newRepo(t)
	s := start(t, t.TempDir(), "w", alone)
	y := newYard(t, &r, s)
	y.worker("boss", "mc", "", nil)
	y.worker("w", "boss", r.worktree, s)
	y.must(y.s.Retire(t.Context(), "boss"))
	y.trees.then = func(n int, _ *Tree) {
		if n == 2 {
			y.worker("late", "mc", r.worktree, nil)
		}
	}
	y.one(store.LeftAlone, "a process holds its worktree")
	if y.trees.looks != 2 || !alive(s.ids[0]) || len(y.host.sent) != 0 || !present(r.worktree) {
		t.Errorf("%d looks; the worker runs: %t; the worktree is there: %t", y.trees.looks, alive(s.ids[0]), present(r.worktree))
	}
}

// An act that fails part way leaves nothing seen before it to judge by.
func TestAnActThatFailsLeavesNoLookBehind(t *testing.T) {
	r := newRepo(t)
	y := newYard(t, &r)
	y.worker("w0", "mc", r.worktree, gone(0))
	y.worker("w1", "mc", r.worktree, gone(1))
	refuse := errors.New("the registry cannot be written")
	y.c.Close = func(_ context.Context, id string) error {
		if id == "w0" {
			return refuse
		}
		return nil
	}
	var found []bool
	y.trees.then = func(_ int, seen *Tree) { found = append(found, seen.Gone) }
	y.clock.Advance(y.c.Interval)
	if err := y.c.Pass(t.Context()); !errors.Is(err, refuse) {
		t.Errorf("the pass ended with %v", err)
	}
	if want := []bool{false, false, false, true, true}; !slices.Equal(found, want) {
		t.Errorf("the looks found it gone: %v, want %v", found, want)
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
