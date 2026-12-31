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
	// fades is a pid that is read twice, as when its worker is asked for on
	// behalf of another, and is unclear from then on.
	fades, faded int
}

func (h *tally) Read(pid int) (proc.Info, error) {
	h.reads++
	if pid == h.fades {
		if h.faded == 2 {
			return proc.Info{}, proc.ErrUnclear
		}
		h.faded++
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

// second adds another worktree to the repository, clean and pushed as the first
// is.
func (r repo) second() string {
	r.t.Helper()
	dir := filepath.Join(filepath.Dir(r.worktree), "task-2")
	r.git(r.main, "worktree", "add", "-q", "-b", "two", dir)
	r.git(dir, "push", "-q", "-u", "origin", "two")
	return dir
}

// A pass judges every worker by one look at each worktree, however many
// workers name it: where all have exited, the git commands and the searches for
// who holds it do not grow with them, and the process of each is read three
// times at most: to judge it, and before and after its line of the registry is
// taken in again.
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
		if asked[workers] = git(); h.holdings != 1 || y.trees.looks != 1 || h.reads > 3*workers+1 {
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
	runs := start(t, t.TempDir(), "ownerless", alone)
	for _, c := range []struct {
		name     string
		apart    time.Duration
		worker   *started
		searches int
	}{
		{"unclear, at another time", time.Second, nil, 2},
		{"unclear, at the same time", 0, nil, 1},
		{"running, at another time", time.Second, runs, 2},
	} {
		r := newRepo(t)
		y := newYard(t, &r)
		y.c.Live = false
		h := y.counted()
		y.worker("boss", "mc", "", nil)
		h.unclear[y.clock.Now()] = c.apart != 0
		y.worker("exited", "boss", r.worktree, gone(0))
		y.clock.Advance(c.apart)
		y.worker("ownerless", "boss", r.worktree, c.worker)
		y.must(y.s.Retire(t.Context(), "boss"))
		got := y.pass()
		if len(got) != 2 {
			t.Errorf("%s: logged %+v", c.name, got)
		}
		for _, l := range got {
			if l.Outcome != store.WouldCollect {
				t.Errorf("%s: logged %+v", c.name, l)
			}
		}
		if y.trees.looks != 1 || h.holdings != c.searches {
			t.Errorf("%s: %d looks, %d searches", c.name, y.trees.looks, h.holdings)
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
// is judged, though it read as exited when another in the worktree was judged.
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
// them it was looked at for. That settles it, so no process is searched for
// again.
func TestTwoWorkersHoldAWorktreeForEachOther(t *testing.T) {
	r := newRepo(t)
	y := newYard(t, &r)
	y.c.Live = false
	h := y.counted()
	y.worker("boss", "mc", "", nil)
	y.worker("a", "boss", r.worktree, nil)
	y.clock.Advance(time.Second)
	y.worker("b", "boss", r.worktree, nil)
	y.must(y.s.Retire(t.Context(), "boss"))
	got := y.pass()
	if len(got) != 2 || y.trees.looks != 1 || h.holdings != 1 {
		t.Errorf("%d looks, %d searches, logged %+v", y.trees.looks, h.holdings, got)
	}
	for _, l := range got {
		if l.Outcome != store.LeftAlone || !strings.Contains(l.Reason, "but a process holds its worktree open") {
			t.Errorf("logged %+v", l)
		}
	}
}

// relisting is a host that does something once, before its processes are listed.
type relisting struct {
	proc.Host
	then func()
}

func (h *relisting) List() ([]proc.Info, error) {
	if then := h.then; then != nil {
		h.then = nil
		then()
	}
	return h.Host.List()
}

// In the trial too, a worker launched again after its worktree was looked at
// holds it for the next one judged: whether it has exited is asked when that
// first matters to another, not at the look.
func TestAWorkerLaunchedAgainHoldsItsWorktreeInTheTrial(t *testing.T) {
	r := newRepo(t)
	runs, next := start(t, t.TempDir(), "b", alone), start(t, t.TempDir(), "a", alone)
	y := newYard(t, &r, runs, next)
	y.c.Live = false
	y.worker("boss", "mc", "", nil)
	y.worker("a", "mc", r.worktree, gone(0))
	y.worker("b", "boss", r.worktree, runs)
	y.must(y.s.Retire(t.Context(), "boss"))
	// The trial lists the processes for a, once it has judged it.
	y.c.Ender.Host = &relisting{y.host, func() { y.must(y.s.Relaunch(t.Context(), y.host, "a", next.record)) }}
	got := y.pass()
	if len(got) != 2 || got[0].Session != "a" || got[0].Outcome != store.WouldCollect ||
		got[1].Session != "b" || got[1].Outcome != store.LeftAlone || !strings.Contains(got[1].Reason, "but a process holds its worktree open") {
		t.Errorf("logged %+v", got)
	}
	if y.trees.looks != 1 {
		t.Errorf("%d looks", y.trees.looks)
	}
}

// failsFor has every look at the registry for the worker given alone fail while
// again says so.
func (y *yard) failsFor(id string, failed error, again func() bool) {
	y.c.Sync = func(_ context.Context, only ...string) ([]string, error) {
		if slices.Equal(only, []string{id}) && again() {
			return nil, failed
		}
		return nil, nil
	}
}

// Where another worker of the worktree cannot be asked for, nothing is judged of
// the one it was asked for on behalf of. That is no answer: it is asked for
// again for the next one, by the same look.
func TestAWorkerThatCannotBeAskedForIsAskedForAgain(t *testing.T) {
	r := newRepo(t)
	runs, refuse := start(t, t.TempDir(), "c", alone), errors.New("refused once")
	y := newYard(t, &r, runs)
	y.c.Live = false
	y.worker("boss", "mc", "", nil)
	y.worker("a", "mc", r.worktree, gone(0))
	y.worker("b", "mc", r.worktree, gone(1))
	y.worker("c", "boss", r.worktree, runs)
	y.must(y.s.Retire(t.Context(), "boss"))
	asked := 0
	y.failsFor("b", refuse, func() bool { asked++; return asked == 1 })
	y.clock.Advance(y.c.Interval)
	if err := y.c.Pass(t.Context()); !errors.Is(err, refuse) || !strings.Contains(err.Error(), "sessions: a: ") {
		t.Errorf("the pass ended with %v", err)
	}
	got, err := y.s.Collections(t.Context(), y.clock.Now())
	y.must(err)
	if len(got) != 2 || got[0].Session != "b" || got[0].Outcome != store.WouldCollect || got[1].Session != "c" || got[1].Outcome != store.WouldCollect {
		t.Errorf("logged %+v", got)
	}
	if asked != 2 || y.trees.looks != 1 {
		t.Errorf("asked for %d times, by %d looks", asked, y.trees.looks)
	}
}

// Every other worker of a worktree is asked for, also once one is found to hold
// it: where one cannot be, nothing of the worker judged is ended.
func TestNothingIsEndedWhereAnotherWorkerCannotBeAskedFor(t *testing.T) {
	r := newRepo(t)
	s, refuse := start(t, t.TempDir(), "a", "stray"), errors.New("refused")
	y := newYard(t, &r, s)
	// Last seen after all of these started.
	s.record.Seen = epoch.AddDate(100, 0, 0)
	y.worker("a", "mc", r.worktree, s)
	y.worker("b", "mc", r.worktree, nil)
	y.worker("c", "mc", r.worktree, gone(0))
	s.exit(t)
	y.failsFor("c", refuse, func() bool { return true })
	y.clock.Advance(y.c.Interval)
	if err := y.c.Pass(t.Context()); !errors.Is(err, refuse) || !strings.Contains(err.Error(), "sessions: a: ") {
		t.Errorf("the pass ended with %v", err)
	}
	if !alive(s.ids[1]) || len(y.host.sent) != 0 || y.state("a") != store.LiveState || !present(r.worktree) {
		t.Errorf("what is left of it runs: %t; signals sent: %v; it is %s; the worktree is there: %t", alive(s.ids[1]), y.host.sent, y.state("a"), present(r.worktree))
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
		logged := 2
		if looks == 2 {
			logged = 0
		}
		if (failed != nil) != (logged == 0) || len(got) != logged || y.trees.looks != looks {
			t.Errorf("%s: %d looks, logged %+v, %v", dir, y.trees.looks, got, failed)
		}
		for _, l := range got {
			if l.Outcome != store.WouldCollect {
				t.Errorf("%s: logged %+v", dir, l)
			}
		}
	}
}

// Each worktree is judged by the look at it, not by a look at another.
func TestEachWorktreeIsJudgedByItsOwnLook(t *testing.T) {
	r := newRepo(t)
	changed := r.second()
	if err := os.WriteFile(filepath.Join(changed, ".gitignore"), []byte("changed\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	y := newYard(t, &r)
	y.c.Live = false
	y.worker("a", "mc", r.worktree, gone(0))
	y.worker("b", "mc", changed, gone(1))
	y.worker("c", "mc", r.worktree, gone(2))
	got := y.pass()
	if len(got) != 3 || y.trees.looks != 2 {
		t.Fatalf("%d looks, logged %+v", y.trees.looks, got)
	}
	for _, l := range got {
		if l.Session == "b" {
			if l.Outcome != store.LeftAlone || !strings.Contains(l.Reason, "but its worktree has uncommitted changes") {
				t.Errorf("logged %+v", l)
			}
		} else if l.Outcome != store.WouldCollect {
			t.Errorf("logged %+v", l)
		}
	}
}

// One survey lists the workers once to judge by, and a new one, as an act
// takes, lists them again.
func TestTheWorkersAreListedOnceToJudgeBy(t *testing.T) {
	r := newRepo(t)
	other := r.second()
	y := newYard(t, &r)
	y.worker("w", "mc", r.worktree, gone(0))
	looks := 0
	free := func(dir string, seen *survey) Fact {
		t.Helper()
		looks++
		w, err := y.s.Worker(t.Context(), "w")
		y.must(err)
		tree, err := y.c.tree(t.Context(), *w, dir, proc.Exited, seen)
		y.must(err)
		if y.trees.looks != looks {
			t.Errorf("%d looks, want %d", y.trees.looks, looks)
		}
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
		if len(got) == 0 || got[0].Session != "w" || got[0].Outcome != store.LeftAlone || !strings.Contains(got[0].Reason, "but a process holds its worktree open") || !present(r.worktree) {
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
	y.one(store.LeftAlone, "but a process holds its worktree open")
	if y.trees.looks != 2 || !alive(s.ids[0]) || len(y.host.sent) != 0 || !present(r.worktree) {
		t.Errorf("%d looks; the worker runs: %t; signals sent: %v; the worktree is there: %t", y.trees.looks, alive(s.ids[0]), y.host.sent, present(r.worktree))
	}
}

// An act that fails part way, before the worktree is removed or after, leaves
// nothing seen before it to judge by.
func TestAnActThatFailsLeavesNoLookBehind(t *testing.T) {
	refuse := errors.New("refused once")
	for _, c := range []struct {
		name string
		fail func(y *yard, once func() error)
		want []bool
	}{
		{"before the worktree is removed", func(y *yard, once func() error) {
			y.c.Home = func(context.Context, string) (string, error) { return y.home, once() }
		}, []bool{false, false, false, false, false}},
		{"after it is removed", func(y *yard, once func() error) {
			y.c.Close = func(context.Context, string) error { return once() }
		}, []bool{false, false, false, true, true}},
	} {
		r := newRepo(t)
		y := newYard(t, &r)
		y.worker("w0", "mc", r.worktree, gone(0))
		y.worker("w1", "mc", r.worktree, gone(1))
		refused := false
		c.fail(y, func() error {
			if refused {
				return nil
			}
			refused = true
			return refuse
		})
		var found []bool
		y.trees.then = func(_ int, seen *Tree) { found = append(found, seen != nil && seen.Gone) }
		y.clock.Advance(y.c.Interval)
		if err := y.c.Pass(t.Context()); !errors.Is(err, refuse) {
			t.Errorf("%s: the pass ended with %v", c.name, err)
		}
		if !slices.Equal(found, c.want) {
			t.Errorf("%s: the looks found it gone: %v, want %v", c.name, found, c.want)
		}
	}
}

// An act leaves nothing seen of any worktree to judge by, nor the listing of
// the workers, whether it is done or fails.
func TestAnActLeavesNoLookAtAnotherWorktree(t *testing.T) {
	refused := errors.New("refused")
	for _, c := range []struct {
		home  error
		acted []string
		looks int
	}{
		{nil, []string{"a " + store.LeftAlone, "b " + store.Collected, "c " + store.LeftAlone}, 5},
		{refused, []string{"a " + store.LeftAlone, "c " + store.LeftAlone}, 4},
	} {
		r := newRepo(t)
		other := r.second()
		write := func(s string) {
			t.Helper()
			if err := os.WriteFile(filepath.Join(other, ".gitignore"), []byte(s), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		write("changed\n")
		y := newYard(t, &r)
		y.c.Home = func(context.Context, string) (string, error) { return y.home, c.home }
		y.worker("boss", "mc", "", nil)
		y.worker("a", "mc", other, gone(0))
		y.worker("b", "mc", r.worktree, gone(1))
		y.worker("c", "boss", other, nil)
		y.must(y.s.Retire(t.Context(), "boss"))
		// The first two looks judge a and b, and the third is the act's on b.
		y.trees.then = func(n int, _ *Tree) {
			if n == 3 {
				write("cache/\n")
				y.worker("late", "mc", other, nil)
			}
		}
		y.clock.Advance(y.c.Interval)
		if err := y.c.Pass(t.Context()); !errors.Is(err, c.home) {
			t.Errorf("the pass ended with %v, want %v", err, c.home)
		}
		got, err := y.s.Collections(t.Context(), y.clock.Now())
		y.must(err)
		var acted []string
		for _, l := range got {
			acted = append(acted, l.Session+" "+l.Outcome)
		}
		if !slices.Equal(acted, c.acted) || !strings.Contains(got[len(got)-1].Reason, "but a process holds its worktree open") {
			t.Errorf("home %v: logged %+v", c.home, got)
		}
		// The act looks twice, or once when no home is given for the files, and
		// c is judged by a look of its own.
		if y.trees.looks != c.looks {
			t.Errorf("home %v: %d looks, want %d", c.home, y.trees.looks, c.looks)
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
	y.trees.then = func(_ int, seen *Tree) { found = append(found, seen != nil && seen.Gone) }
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
