package main

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/reviewloop"
	"github.com/inkatze/planwright/core/internal/store"
)

// loopFixture is a work tree on a branch off main, a store, a gate that
// counts its runs and fails while its marker exists, and the core's clock.
type loopFixture struct {
	t      *testing.T
	wt     string
	gate   string
	log    string
	fail   string
	clk    *clock.Fake
	live   bool
	config reviewloop.Config
}

func newLoopFixture(t *testing.T, live bool) *loopFixture {
	t.Helper()
	t.Setenv("HOME", t.TempDir())
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	t.Setenv("GIT_CONFIG_GLOBAL", filepath.Join(t.TempDir(), "absent"))
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	f := &loopFixture{
		t: t, wt: filepath.Join(base, "wt"), log: filepath.Join(base, "gate.log"), fail: filepath.Join(base, "fail"),
		clk: clock.NewFake(time.Date(2026, 12, 18, 9, 0, 0, 0, time.UTC)), live: live,
		config: reviewloop.Config{Cap: 10, Budget: time.Hour},
	}
	copied(t, "review-loop-wt", f.wt, func(at string) {
		first := &loopFixture{t: t, wt: at}
		gitT(t, filepath.Dir(at), "init", "-q", "-b", "main", at)
		first.commit("base.go", "base")
		gitT(t, at, "checkout", "-q", "-b", "task")
		first.commit("a.go", "one")
		first.commit("guide.md", "one")
	})
	// The index knows the copied files by the ones they were copied from.
	gitT(t, f.wt, "update-index", "-q", "--refresh")
	freshStore(t, filepath.Join(base, "core"), f.clk, storeSnapshots)
	f.gate = filepath.Join(base, "gate.sh")
	writeFile(t, f.gate, "echo run >> '"+f.log+"'\ntest ! -e '"+f.fail+"'\n")
	t.Setenv("PLANWRIGHT_ROOT", repo(t))
	t.Setenv(storeOverride, filepath.Join(base, "core"))
	t.Chdir(f.wt)
	cfg, sw := loopConfig, loopLive
	t.Cleanup(func() { loopConfig, loopLive = cfg, sw })
	loopConfig = func(context.Context, string) (reviewloop.Config, error) { return f.config, nil }
	loopLive = func(context.Context, *liveswitch.Mechanism) bool { return f.live }
	return f
}

func writeFile(t *testing.T, path, body string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}

func (f *loopFixture) commit(file, body string) {
	f.t.Helper()
	p := filepath.Join(f.wt, file)
	old, _ := os.ReadFile(p)
	writeFile(f.t, p, string(old)+body+"\n")
	gitT(f.t, f.wt, "add", file)
	gitT(f.t, f.wt, "commit", "-q", "-m", "change "+file)
}

// loop runs one review-loop verb and returns its exit and its output lines.
func (f *loopFixture) loop(args ...string) (int, []string) {
	f.t.Helper()
	var out, errw bytes.Buffer
	rc := run(context.Background(), append([]string{"review-loop"}, args...), f.clk, &out, &errw)
	f.t.Logf("review-loop %s: exit %d, out %q, err %q", strings.Join(args, " "), rc, out.String(), errw.String())
	return rc, strings.Split(strings.TrimSuffix(out.String(), "\n"), "\n")
}

func (f *loopFixture) gateRuns() int {
	f.t.Helper()
	b, err := os.ReadFile(f.log)
	if os.IsNotExist(err) {
		return 0
	}
	if err != nil {
		f.t.Fatal(err)
	}
	return strings.Count(string(b), "run\n")
}

func (f *loopFixture) start() string {
	f.t.Helper()
	rc, lines := f.loop("start", "--base", "main", "--gate-file", f.gate)
	if rc != exitOK || len(lines) != 2 || !strings.HasPrefix(lines[0], "loop ") {
		f.t.Fatalf("start: exit %d, %q", rc, lines)
	}
	want := "rule replaced"
	if f.live {
		want = "rule live"
	}
	if lines[1] != want {
		f.t.Fatalf("start printed %q, want %q", lines[1], want)
	}
	return strings.TrimPrefix(lines[0], "loop ")
}

// stored is the loop the store holds under id.
func (f *loopFixture) stored(id string) reviewloop.Loop {
	f.t.Helper()
	st, err := openRecorderStore(f.t.Context(), f.clk)
	if err != nil {
		f.t.Fatal(err)
	}
	defer st.Close()
	n, err := strconv.ParseInt(id, 10, 64)
	if err != nil {
		f.t.Fatal(err)
	}
	var l reviewloop.Loop
	if err := st.UpdateReviewLoop(f.t.Context(), n, f.wt, func(body string) (string, error) {
		return body, json.Unmarshal([]byte(body), &l)
	}); err != nil {
		f.t.Fatal(err)
	}
	return l
}

// REQ-H1.14: the head the core reads at a loop's start is kept with the loop,
// whichever rule decides it, and a later commit does not move it.
func TestTheReviewLoopKeepsTheHeadItStartedOn(t *testing.T) {
	for _, live := range []bool{false, true} {
		f := newLoopFixture(t, live)
		head := strings.TrimSpace(gitT(t, f.wt, "rev-parse", "HEAD"))
		id := f.start()
		f.commit("a.go", "after the start")
		f.loop("begin", "--loop", id)
		if got := f.stored(id).StartHead; got != head || got == "" {
			t.Errorf("live %v: the loop keeps the start head %q, want %q", live, got, head)
		}
	}
}

// REQ-G1.10, REQ-G1.1: in a pass that applies three fixes the gates run
// once, after the third; a gate that fails there runs again after its fix,
// before the pass ends; the next pass reviews only what this one changed, and
// the loop stops on the first pass that applies nothing.
func TestTheReviewLoopRunsItsGatesOncePerPass(t *testing.T) {
	f := newLoopFixture(t, true)
	id := f.start()
	rc, lines := f.loop("begin", "--loop", id)
	if rc != exitOK || !slices.Equal(lines, []string{"pass 1", "class code", "class spec", "file a.go", "file guide.md"}) {
		t.Fatalf("the first pass: exit %d, %q", rc, lines)
	}
	f.commit("a.go", "fix one")
	f.commit("a.go", "fix two")
	f.commit("a.go", "fix three")
	if f.gateRuns() != 0 {
		t.Fatal("a gate ran while the fixes landed")
	}
	writeFile(t, f.fail, "")
	if rc, lines := f.loop("end", "--loop", id); rc != exitFailed || lines[0] != "gate failed 1" {
		t.Fatalf("an end over a failing gate: exit %d, %q", rc, lines)
	}
	if f.gateRuns() != 1 {
		t.Fatalf("after the third fix the gate ran %d times, want once", f.gateRuns())
	}
	if rc, _ := f.loop("end", "--loop", id); rc != exitRefused || f.gateRuns() != 1 {
		t.Fatalf("an end on the head its gate failed at: exit %d, %d gate runs", rc, f.gateRuns())
	}
	if err := os.Remove(f.fail); err != nil {
		t.Fatal(err)
	}
	f.commit("a.go", "the gate's fix")
	if rc, lines := f.loop("end", "--loop", id); rc != exitOK || lines[0] != "ended 1 applied" {
		t.Fatalf("an end after the gate's fix: exit %d, %q", rc, lines)
	}
	if f.gateRuns() != 2 {
		t.Fatalf("the gate ran %d times over the pass, want twice", f.gateRuns())
	}
	rc, lines = f.loop("begin", "--loop", id)
	if rc != exitOK || !slices.Equal(lines, []string{"pass 2", "class code", "file a.go"}) {
		t.Fatalf("the second pass: exit %d, %q", rc, lines)
	}
	if rc, lines := f.loop("end", "--loop", id); rc != exitOK || lines[0] != "ended 2 unchanged" || f.gateRuns() != 2 {
		t.Fatalf("a pass that applied nothing: exit %d, %q, %d gate runs", rc, lines, f.gateRuns())
	}
	if rc, lines := f.loop("begin", "--loop", id); rc != exitOK || !slices.Equal(lines, []string{"stop converged"}) {
		t.Fatalf("after a pass that applied nothing: exit %d, %q", rc, lines)
	}
	if rc, _ := f.loop("begin", "--loop", id); rc != exitRefused {
		t.Errorf("a pass after the loop ended: exit %d", rc)
	}
}

// REQ-G1.1, REQ-G1.10: a commit made between passes is reviewed and gated by
// the next pass rather than converged over, and a pass begun over one under
// way is refused, not a fault.
func TestTheReviewLoopTakesACommitBetweenPasses(t *testing.T) {
	f := newLoopFixture(t, true)
	id := f.start()
	f.loop("begin", "--loop", id)
	if rc, lines := f.loop("end", "--loop", id); rc != exitOK || lines[0] != "ended 1 unchanged" {
		t.Fatalf("a pass that applied nothing: exit %d, %q", rc, lines)
	}
	f.commit("b.go", "between passes")
	rc, lines := f.loop("begin", "--loop", id)
	if rc != exitOK || !slices.Equal(lines, []string{"pass 2", "class code", "file b.go"}) {
		t.Fatalf("after a commit between passes: exit %d, %q", rc, lines)
	}
	if rc, _ := f.loop("begin", "--loop", id); rc != exitRefused {
		t.Errorf("a pass begun over one under way: exit %d", rc)
	}
	if rc, lines := f.loop("end", "--loop", id); rc != exitOK || lines[0] != "ended 2 applied" || f.gateRuns() != 1 {
		t.Fatalf("ending over the commit between passes: exit %d, %q, %d gate runs", rc, lines, f.gateRuns())
	}
}

// REQ-G1.1, REQ-H1.14: a pass that ends with uncommitted changes applied
// something, an untracked file the repository's settings hide included: the
// loop goes on over those files and converges only once a pass ends clean.
func TestTheReviewLoopGoesOnOverUncommittedChanges(t *testing.T) {
	f := newLoopFixture(t, true)
	gitT(t, f.wt, "config", "status.showUntrackedFiles", "no")
	id := f.start()
	f.loop("begin", "--loop", id)
	writeFile(t, filepath.Join(f.wt, "a.go"), "a fix left uncommitted\n")
	writeFile(t, filepath.Join(f.wt, "new file.md"), "untracked\n")
	if rc, lines := f.loop("end", "--loop", id); rc != exitOK || lines[0] != "ended 1 applied" || f.gateRuns() != 0 {
		t.Fatalf("a pass ending with uncommitted changes: exit %d, %q, %d gate runs", rc, lines, f.gateRuns())
	}
	rc, lines := f.loop("begin", "--loop", id)
	if rc != exitOK || !slices.Equal(lines, []string{"pass 2", "class code", "class spec", "file a.go", "file new file.md"}) {
		t.Fatalf("the pass after it: exit %d, %q", rc, lines)
	}
	if err := os.Remove(filepath.Join(f.wt, "new file.md")); err != nil {
		t.Fatal(err)
	}
	gitT(t, f.wt, "checkout", "-q", "--", "a.go")
	if rc, lines := f.loop("end", "--loop", id); rc != exitOK || lines[0] != "ended 2 unchanged" {
		t.Fatalf("a clean pass: exit %d, %q", rc, lines)
	}
	if rc, lines := f.loop("begin", "--loop", id); rc != exitOK || !slices.Equal(lines, []string{"stop converged"}) {
		t.Fatalf("after a clean pass that applied nothing: exit %d, %q", rc, lines)
	}
}

// REQ-H1.14: with the switch off the work tree is only kept with the pass:
// uncommitted changes, and a tree git cannot read, leave every line on standard
// output and every exit as they were.
func TestTheReviewLoopWithTheSwitchOffOnlyKeepsTheWorkTree(t *testing.T) {
	for _, tc := range []struct {
		name string
		do   func(f *loopFixture)
		want reviewloop.Tree
	}{
		{"clean", func(*loopFixture) {}, reviewloop.Tree{Clean: true}},
		{"uncommitted", func(f *loopFixture) { writeFile(f.t, filepath.Join(f.wt, "b.go"), "x\n") }, reviewloop.Tree{Uncommitted: []string{"b.go"}}},
		{"unread", func(f *loopFixture) { writeFile(f.t, filepath.Join(f.wt, ".git", "index"), "no index") }, reviewloop.Tree{}},
	} {
		f := newLoopFixture(t, false)
		id := f.start()
		f.loop("begin", "--loop", id)
		tc.do(f)
		if rc, lines := f.loop("end", "--loop", id, "--new", "0"); rc != exitOK || !slices.Equal(lines, []string{"ended 1 unchanged"}) {
			t.Errorf("%s: the pass's end: exit %d, %q", tc.name, rc, lines)
		}
		if got := f.stored(id).Passes[0].Tree; got.Clean != tc.want.Clean || !slices.Equal(got.Uncommitted, tc.want.Uncommitted) {
			t.Errorf("%s: the pass keeps %+v, want %+v", tc.name, got, tc.want)
		}
		if rc, lines := f.loop("begin", "--loop", id); rc != exitOK || !slices.Equal(lines, []string{"stop converged"}) {
			t.Errorf("%s: after a pass with no new disposition: exit %d, %q", tc.name, rc, lines)
		}
	}
}

// A pass the skill stops keeps the work tree it leaves too.
func TestAStoppedPassKeepsItsWorkTree(t *testing.T) {
	f := newLoopFixture(t, false)
	id := f.start()
	f.loop("begin", "--loop", id)
	writeFile(t, filepath.Join(f.wt, "b.go"), "x\n")
	f.loop("finish", "--loop", id, "--outcome", "loop-detection")
	if got := f.stored(id).Passes[0].Tree; got.Clean || !slices.Equal(got.Uncommitted, []string{"b.go"}) {
		t.Errorf("the stopped pass keeps %+v", got)
	}
}

// A stop reads the work tree before it holds the store, so another session's
// write lands while git is still reading.
func TestAStoppedPassReadsItsWorkTreeOutsideTheStore(t *testing.T) {
	f := newLoopFixture(t, false)
	id := f.start()
	f.loop("begin", "--loop", id)
	st, err := openRecorderStore(t.Context(), f.clk)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()

	// A git that says when it reads the tree, then waits to be let go.
	gitPath, err := exec.LookPath("git")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	reading, release := filepath.Join(dir, "reading"), filepath.Join(dir, "release")
	for _, p := range []string{reading, release} {
		if err := syscall.Mkfifo(p, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	stub := "#!/bin/sh\ncase \" $* \" in *' status '*) echo >'" + reading + "'; read -r _ <'" + release + "' ;; esac\nexec '" + gitPath + "' \"$@\"\n"
	if err := os.WriteFile(filepath.Join(dir, "git"), []byte(stub), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))

	done := make(chan int, 1)
	go func() {
		rc, _ := f.loop("finish", "--loop", id, "--outcome", "loop-detection")
		done <- rc
	}()
	began := make(chan error, 1)
	go func() {
		_, err := os.ReadFile(reading)
		began <- err
	}()
	select {
	case err := <-began:
		if err != nil {
			t.Fatal(err)
		}
	case rc := <-done:
		t.Fatalf("the stop read no work tree: exit %d", rc)
	}
	if _, err := st.NewReviewLoop(t.Context(), f.wt, "{}"); err != nil {
		t.Errorf("a write while git reads the work tree: %v", err)
	}
	writeFile(t, release, "\n")
	if rc := <-done; rc != exitOK {
		t.Errorf("the stop: exit %d", rc)
	}
}

// A work tree that could not be read is said once, of the pass a call ends. A
// stop between passes ends none, so it keeps no reading and says nothing.
func TestAnUnreadWorkTreeIsSaidOfThePassItEnds(t *testing.T) {
	for _, tc := range []struct {
		name  string
		under bool
		args  []string
		want  int
	}{
		{"end", true, []string{"end", "--new", "0"}, 1},
		{"a stop with a pass under way", true, []string{"finish", "--outcome", "loop-detection"}, 1},
		{"a stop between passes", false, []string{"finish", "--outcome", "loop-detection"}, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := newLoopFixture(t, false)
			id := f.start()
			if tc.under {
				f.loop("begin", "--loop", id)
			} else {
				f.pass(id, "1")
			}
			writeFile(t, filepath.Join(f.wt, ".git", "index"), "no index")
			var out, errw bytes.Buffer
			rc := run(t.Context(), append([]string{"review-loop", tc.args[0], "--loop", id}, tc.args[1:]...), f.clk, &out, &errw)
			if got := strings.Count(errw.String(), "the work tree could not be read"); rc != exitOK || got != tc.want {
				t.Errorf("exit %d, said %d times, want %d: %q", rc, got, tc.want, errw.String())
			}
		})
	}
}

// What a pass left is every file with a change no commit holds, by its own
// name: not an ignored file, nor what lies inside a submodule. Reading it
// leaves the index as it was.
func TestTheWorkTreeAPassLeaves(t *testing.T) {
	f := newLoopFixture(t, false)
	c := &loopCall{wt: f.wt}
	left := func(name string, want ...string) {
		t.Helper()
		got, err := c.tree()
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		slices.Sort(got.Uncommitted)
		if got.Clean != (len(want) == 0) || !slices.Equal(got.Uncommitted, want) {
			t.Errorf("%s: %+v, want %q", name, got, want)
		}
	}
	f.commit(".gitignore", "out/")
	write(t, f.wt, "out/built.go", "x\n")
	left("an ignored file")

	write(t, f.wt, "sub/x.md", "x\n")
	left("an untracked file in a new folder", "sub/x.md")
	if err := os.RemoveAll(filepath.Join(f.wt, "sub")); err != nil {
		t.Fatal(err)
	}

	gitT(t, f.wt, "mv", "a.go", "moved.go")
	left("a rename", "a.go", "moved.go")
	gitT(t, f.wt, "reset", "-q", "--hard")

	old := time.Date(2020, 1, 1, 0, 0, 0, 0, time.UTC)
	if err := os.Chtimes(filepath.Join(f.wt, "a.go"), old, old); err != nil {
		t.Fatal(err)
	}
	index := filepath.Join(f.wt, ".git", "index")
	before, err := os.ReadFile(index)
	if err != nil {
		t.Fatal(err)
	}
	left("a file only touched")
	if after, err := os.ReadFile(index); err != nil || !bytes.Equal(before, after) {
		t.Errorf("the reading rewrote the index (%v)", err)
	}

	dep := filepath.Join(f.wt, "dep")
	gitT(t, f.wt, "init", "-q", "-b", "main", dep)
	write(t, dep, "x.go", "one\n")
	gitT(t, dep, "add", "x.go")
	gitT(t, dep, "commit", "-q", "-m", "one")
	gitT(t, f.wt, "add", "dep")
	gitT(t, f.wt, "commit", "-q", "-m", "a submodule")
	write(t, dep, "x.go", "two\n")
	left("an edit inside a submodule")
	gitT(t, dep, "commit", "-q", "-a", "-m", "two")
	left("a submodule on another commit", "dep")
}

// What a gate leaves in the work tree is part of what its pass left, and a
// live pass whose tree git cannot read is not reported as unchanged.
func TestALivePassReadsItsWorkTreeAfterItsGate(t *testing.T) {
	f := newLoopFixture(t, true)
	writeFile(t, f.gate, "echo x > gen.go\n")
	id := f.start()
	f.loop("begin", "--loop", id)
	f.commit("a.go", "fix")
	if rc, lines := f.loop("end", "--loop", id); rc != exitOK || lines[0] != "ended 1 applied" {
		t.Fatalf("the gated pass: exit %d, %q", rc, lines)
	}
	if got := f.stored(id).Passes[0].Uncommitted; !slices.Equal(got, []string{"gen.go"}) {
		t.Errorf("the pass keeps %q", got)
	}
	f.loop("begin", "--loop", id)
	writeFile(t, filepath.Join(f.wt, ".git", "index"), "no index")
	if rc, lines := f.loop("end", "--loop", id); rc != exitOK || lines[0] != "ended 2 applied" {
		t.Errorf("a pass whose tree is unread: exit %d, %q", rc, lines)
	}
}

// A gate file is a regular file holding a bounded command: anything else is
// refused, a FIFO at once rather than waiting on a writer.
func TestTheReviewLoopRefusesABadGateFile(t *testing.T) {
	f := newLoopFixture(t, true)
	dir := t.TempDir()
	fifo := filepath.Join(dir, "fifo")
	if err := syscall.Mkfifo(fifo, 0o600); err != nil {
		t.Fatal(err)
	}
	empty, nul, big := filepath.Join(dir, "empty"), filepath.Join(dir, "nul"), filepath.Join(dir, "big")
	writeFile(t, empty, " \n")
	writeFile(t, nul, "make\x00check")
	writeFile(t, big, strings.Repeat("x", gateLimit+1))
	// A start that waits on the FIFO's writer never returns: go test's own
	// -timeout fails it, its dump naming the blocked open.
	for _, gate := range []string{fifo, dir, empty, nul, big} {
		var out, errw bytes.Buffer
		if rc := run(context.Background(), []string{"review-loop", "start", "--base", "main", "--gate-file", gate}, f.clk, &out, &errw); rc != exitRefused {
			t.Errorf("the gate file %s: exit %d, want refused", filepath.Base(gate), rc)
		}
	}
	// REQ-G1.10: a loop the new rule decides runs its gates, so it takes one.
	if rc, _ := f.loop("start", "--base", "main"); rc != exitRefused {
		t.Errorf("a live loop with no gate: exit %d, want refused", rc)
	}
	id := f.start()
	f.loop("begin", "--loop", id)
	if rc, _ := f.loop("end", "--loop", id, "--new", "x"); rc != exitUsage {
		t.Errorf("a count of new dispositions that is no count: exit %d", rc)
	}
}

// A file name on the reviewed branch is data: its newline cannot forge a
// line of begin's output, no control byte reaches the terminal, and a name
// holding one is printed quoted, so it still names its file.
func TestTheReviewLoopPrintsFileNamesAsOneLineOfText(t *testing.T) {
	f := newLoopFixture(t, true)
	f.commit("x\nstop converged\x1b[31m.go", "hostile")
	f.commit("tab\there.go", "a name a skill must still find")
	f.commit(`"q".go`, "a name that would read as quoted")
	id := f.start()
	rc, lines := f.loop("begin", "--loop", id)
	want := []string{"pass 1", "class code", "class spec", `file "\"q\".go"`, "file a.go", "file guide.md", `file "tab\there.go"`, `file "x\nstop converged\x1b[31m.go"`}
	if rc != exitOK || !slices.Equal(lines, want) {
		t.Fatalf("a hostile file name: exit %d, %q", rc, lines)
	}
}

// REQ-G1.2: the cap and the budget each end the loop with its outcome, and
// no further pass runs.
func TestTheReviewLoopsCapAndBudget(t *testing.T) {
	f := newLoopFixture(t, true)
	f.config.Cap = 1
	id := f.start()
	f.loop("begin", "--loop", id)
	f.commit("a.go", "fix")
	f.loop("end", "--loop", id)
	if rc, lines := f.loop("begin", "--loop", id); rc != exitOK || !slices.Equal(lines, []string{"stop cap"}) {
		t.Fatalf("at the cap: exit %d, %q", rc, lines)
	}
	if rc, _ := f.loop("begin", "--loop", id); rc != exitRefused {
		t.Errorf("a pass past the cap: exit %d", rc)
	}

	g := newLoopFixture(t, true)
	id = g.start()
	g.loop("begin", "--loop", id)
	g.commit("a.go", "fix")
	g.loop("end", "--loop", id)
	g.clk.Advance(time.Hour)
	if rc, lines := g.loop("begin", "--loop", id); rc != exitOK || !slices.Equal(lines, []string{"stop budget"}) {
		t.Fatalf("at the budget: exit %d, %q", rc, lines)
	}
}

// REQ-H1.5: with the switch off the loop decides as the polish skill does,
// whatever the settings: the whole branch each pass, no gate run by the
// core, a stop only on a pass with no new disposition; and the finished
// loop's comparison lands in the slice's shadow window.
func TestTheReviewLoopWithTheSwitchOff(t *testing.T) {
	f := newLoopFixture(t, false)
	f.config.Cap = 1
	id := f.start()
	for pass, found := range []string{"2", "1", "0"} {
		rc, lines := f.loop("begin", "--loop", id)
		want := []string{"pass " + string(rune('1'+pass)), "class code", "class spec", "file a.go", "file guide.md"}
		if rc != exitOK || !slices.Equal(lines, want) {
			t.Fatalf("pass %d: exit %d, %q", pass+1, rc, lines)
		}
		switch pass {
		case 0:
			f.commit("a.go", "fix")
		case 1:
			// Kept with the pass; the next pass's lines do not show it.
			writeFile(t, filepath.Join(f.wt, "left.md"), "uncommitted\n")
		}
		if rc, _ := f.loop("end", "--loop", id); rc != exitUsage {
			t.Errorf("an end with no count of new dispositions: exit %d", rc)
		}
		if rc, _ := f.loop("end", "--loop", id, "--new", found); rc != exitOK {
			t.Fatalf("pass %d's end: exit %d", pass+1, rc)
		}
	}
	if f.gateRuns() != 0 {
		t.Errorf("the core ran %d gates with the switch off", f.gateRuns())
	}
	if rc, lines := f.loop("begin", "--loop", id); rc != exitOK || !slices.Equal(lines, []string{"stop converged"}) {
		t.Fatalf("after a pass with no new disposition: exit %d, %q", rc, lines)
	}

	// The loop's clean comparison opened the window; once it has run its
	// length the core may turn the switch on, and not before.
	st, err := openRecorderStore(t.Context(), f.clk)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	m := fixedSwitch(t, st)
	if out, err := m.Evaluate(t.Context(), reviewloop.Slice.Name); err != nil || len(out.Flips) != 0 {
		t.Fatalf("an open window: %+v, %v", out, err)
	}
	f.clk.Advance(24 * time.Hour)
	if out, err := m.Evaluate(t.Context(), reviewloop.Slice.Name); err != nil || len(out.Flips) != 1 || out.Flips[0].Slice != reviewloop.Slice.Name {
		t.Fatalf("a clean closed window: %+v, %v", out, err)
	}
}

// REQ-H1.5: a commit made between two passes of a loop the replaced rule ran
// is one the new rule would have reviewed in the next pass, so a loop that
// converged after it goes into the window as agreeing.
func TestTheReviewLoopComparesACommitBetweenPasses(t *testing.T) {
	f := newLoopFixture(t, false)
	id := f.start()
	f.loop("begin", "--loop", id)
	f.loop("end", "--loop", id, "--new", "2")
	f.commit("obs.md", "between passes")
	f.loop("begin", "--loop", id)
	f.loop("end", "--loop", id, "--new", "0")
	if rc, lines := f.loop("begin", "--loop", id); rc != exitOK || !slices.Equal(lines, []string{"stop converged"}) {
		t.Fatalf("after a pass with no new disposition: exit %d, %q", rc, lines)
	}
	st, err := openRecorderStore(t.Context(), f.clk)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	if sw, err := st.ReadSwitch(t.Context(), reviewloop.Slice.Name); err != nil || !strings.Contains(sw.Version, reviewloop.Code) {
		t.Errorf("the comparison was recorded under the version %q (%v), want the loop's own code", sw.Version, err)
	}
	m := fixedSwitch(t, st)
	f.clk.Advance(24 * time.Hour)
	if out, err := m.Evaluate(t.Context(), reviewloop.Slice.Name); err != nil || len(out.Flips) != 1 {
		t.Fatalf("an agreeing loop with a commit between passes: %+v, %v", out, err)
	}
}

// REQ-H1.5: on the shipped settings and a fresh store the replaced rule
// decides (off when merged), and the limits read from the configuration
// let a finished loop's comparison into the window.
func TestTheReviewLoopOnItsShippedSettings(t *testing.T) {
	conf, live := loopConfig, loopLive
	f := newLoopFixture(t, false)
	loopConfig, loopLive = conf, live
	id := f.start()
	f.loop("begin", "--loop", id)
	f.commit("a.go", "fix")
	f.loop("end", "--loop", id, "--new", "1")
	f.loop("begin", "--loop", id)
	f.loop("end", "--loop", id, "--new", "0")
	if rc, lines := f.loop("begin", "--loop", id); rc != exitOK || !slices.Equal(lines, []string{"stop converged"}) {
		t.Fatalf("after a pass with no new disposition: exit %d, %q", rc, lines)
	}
	st, err := openRecorderStore(t.Context(), f.clk)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	if sw, err := st.ReadSwitch(t.Context(), reviewloop.Slice.Name); err != nil || !strings.Contains(sw.Version, reviewloop.Code) {
		t.Errorf("the comparison was recorded under the version %q (%v), want the loop's own code", sw.Version, err)
	}
	m := fixedSwitch(t, st)
	f.clk.Advance(24 * time.Hour)
	if out, err := m.Evaluate(t.Context(), reviewloop.Slice.Name); err != nil || len(out.Flips) != 1 {
		t.Fatalf("the loop's comparison did not open the window: %+v, %v", out, err)
	}
}

// fixedSwitch is the mechanism over st with the review-loop slice, its
// window one day and its must-allow check passing.
func fixedSwitch(t *testing.T, st *store.Store) *liveswitch.Mechanism {
	t.Helper()
	m, err := liveswitch.New(st, liveswitch.Options{
		Slices:      []liveswitch.Slice{reviewloop.Slice},
		Window:      func(context.Context, string) (time.Duration, error) { return 24 * time.Hour, nil },
		EarlyGoLive: func(context.Context) (string, error) { return liveswitch.EarlyByRecord, nil },
		MustAllow:   func() (string, error) { return "", nil },
		Rules:       liveswitch.NoRules,
	})
	if err == nil {
		err = m.Rebase(t.Context(), reviewloop.Slice.Name, "")
	}
	if err != nil {
		t.Fatal(err)
	}
	return m
}

// REQ-H1.5: a loop the replaced rule ran that the skill stops mid-pass is
// compared on the head that pass left, and a comparison that differs keeps the
// switch off once the window has run its length.
func TestTheReviewLoopComparesAPassTheSkillStopped(t *testing.T) {
	f := newLoopFixture(t, false)
	id := f.start()
	f.loop("begin", "--loop", id)
	f.commit("a.go", "fix")
	if rc, _ := f.loop("end", "--loop", id, "--new", "1"); rc != exitOK {
		t.Fatalf("the first pass's end: exit %d", rc)
	}
	f.pass(id, "1")
	f.loop("begin", "--loop", id)
	f.commit("a.go", "a fix after a pass that applied nothing")
	if rc, _ := f.loop("finish", "--loop", id, "--outcome", "loop-detection"); rc != exitOK {
		t.Fatalf("the skill's own stop: exit %d", rc)
	}
	if window, _ := f.report(); !strings.Contains(window, "unclean (end-head 1)") {
		t.Errorf("the stopped loop's comparison: %q", window)
	}
	st, err := openRecorderStore(t.Context(), f.clk)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	m := fixedSwitch(t, st)
	f.clk.Advance(48 * time.Hour)
	if out, err := m.Evaluate(t.Context(), reviewloop.Slice.Name); err != nil || len(out.Flips) != 0 {
		t.Fatalf("a window holding a differing comparison: %+v, %v", out, err)
	}
}

// The files the stopped pass's own commits touched are compared too.
func TestTheReviewLoopComparesTheFilesOfAStoppedPass(t *testing.T) {
	f := newLoopFixture(t, false)
	id := f.start()
	f.pass(id, "1", func() { f.commit("a.go", "fix") })
	f.loop("begin", "--loop", id)
	f.commit("guide.md", "a fix outside what the first pass changed")
	f.loop("finish", "--loop", id, "--outcome", "loop-detection")
	if window, details := f.report(); !strings.Contains(window, "clean, uncounted (intended scope 1)") || len(details) != 1 || !strings.HasSuffix(details[0], `: pass 2: "guide.md"`) {
		t.Errorf("the stopped pass's own fix: %q, %q", window, details)
	}
}

// REQ-H1.14: a pass whose work tree git could not read is not one that applied
// nothing, so the loop is compared as going on past it, never left out.
func TestTheReviewLoopComparesAnUnreadWorkTree(t *testing.T) {
	f := newLoopFixture(t, false)
	id := f.start()
	index := filepath.Join(f.wt, ".git", "index")
	kept, err := os.ReadFile(index)
	if err != nil {
		t.Fatal(err)
	}
	f.pass(id, "1", func() { writeFile(t, index, "no index") })
	writeFile(t, index, string(kept))
	f.pass(id, "1", func() { f.commit("a.go", "a fix a pass later") })
	f.pass(id, "0")
	window, details, _ := f.ended(id)
	if !strings.Contains(window, "1 input, clean, uncounted (intended scope 1)") || len(details) != 1 || !strings.HasSuffix(details[0], `: pass 2: "a.go"`) {
		t.Errorf("%q, %q", window, details)
	}
}

// pass runs one pass that does the work given, found new dispositions
// reported.
func (f *loopFixture) pass(id, found string, work ...func()) {
	f.t.Helper()
	if rc, lines := f.loop("begin", "--loop", id); rc != exitOK || !strings.HasPrefix(lines[0], "pass ") {
		f.t.Fatalf("begin: exit %d, %q", rc, lines)
	}
	for _, w := range work {
		w()
	}
	if rc, lines := f.loop("end", "--loop", id, "--new", found); rc != exitOK {
		f.t.Fatalf("end: exit %d, %q", rc, lines)
	}
}

// report is what the slice's report says of its window and of each excused
// difference.
func (f *loopFixture) report() (window string, details []string) {
	f.t.Helper()
	var out, errw bytes.Buffer
	args := []string{"live-switch", "report", reviewloop.Slice.Name, "--store", os.Getenv(storeOverride), "--root", os.Getenv("PLANWRIGHT_ROOT")}
	if rc := run(f.t.Context(), args, f.clk, &out, &errw); rc != exitOK {
		f.t.Fatalf("the report: exit %d, %q", rc, errw.String())
	}
	for l := range strings.Lines(out.String()) {
		switch l = strings.TrimSpace(l); {
		case strings.HasPrefix(l, "window: "):
			window = l
		case strings.HasPrefix(l, "intended "):
			details = append(details, l)
		}
	}
	return window, details
}

// ended ends a loop the replaced rule converged, and returns what the slice's
// report then says, and whether the turn a day later turns the switch on.
func (f *loopFixture) ended(id string) (window string, details []string, on bool) {
	f.t.Helper()
	if rc, lines := f.loop("begin", "--loop", id); rc != exitOK || !slices.Equal(lines, []string{"stop converged"}) {
		f.t.Fatalf("after a pass with no new disposition: exit %d, %q", rc, lines)
	}
	window, details = f.report()
	st, err := openRecorderStore(f.t.Context(), f.clk)
	if err != nil {
		f.t.Fatal(err)
	}
	defer st.Close()
	m := fixedSwitch(f.t, st)
	f.clk.Advance(24 * time.Hour)
	turn, err := m.Evaluate(f.t.Context(), reviewloop.Slice.Name)
	if err != nil {
		f.t.Fatal(err)
	}
	return window, details, len(turn.Flips) == 1
}

// REQ-H1.14, REQ-G1.1: a loop that differs only in later passes' fixes outside
// the narrowed review leaves the window clean and is shown in the report with
// their files, an uncommitted one a pass left included in what it would have
// looked at; one that also ends on another head spoils the window.
func TestTheReviewLoopExcusesAFixOutsideTheNarrowedReview(t *testing.T) {
	t.Run("differing only there", func(t *testing.T) {
		f := newLoopFixture(t, false)
		id := f.start()
		f.pass(id, "1", func() { f.commit("a.go", "fix") })
		f.pass(id, "1", func() { f.commit("a.go", "fix"); f.commit("guide.md", "fix") })
		f.pass(id, "1", func() { f.commit("b c.go", "fix") })
		f.pass(id, "0")
		window, details, on := f.ended(id)
		if !on || !strings.Contains(window, "1 input, clean, uncounted (intended scope 1)") {
			t.Errorf("on %v, %q", on, window)
		}
		if len(details) != 1 || !strings.HasSuffix(details[0], `: pass 2: "guide.md"; pass 3: "b c.go"`) {
			t.Errorf("the report shows %q", details)
		}
	})
	t.Run("committed a pass later", func(t *testing.T) {
		f := newLoopFixture(t, false)
		id := f.start()
		f.pass(id, "1", func() { writeFile(t, filepath.Join(f.wt, "new.go"), "left uncommitted\n") })
		f.pass(id, "1", func() { f.commit("new.go", "committed a pass later") })
		f.pass(id, "0")
		if window, details, on := f.ended(id); !on || strings.Contains(window, "uncounted") || details != nil {
			t.Errorf("a fix committed a pass later: on %v, %q, %q", on, window, details)
		}
	})
	t.Run("ending on another head too", func(t *testing.T) {
		f := newLoopFixture(t, false)
		id := f.start()
		f.pass(id, "1", func() { f.commit("a.go", "fix") })
		f.pass(id, "1", func() { f.commit("guide.md", "fix") })
		f.pass(id, "1")
		f.pass(id, "1", func() { f.commit("a.go", "fix") })
		f.pass(id, "0")
		if window, details, on := f.ended(id); on || !strings.Contains(window, "unclean (end-head 1)") || details != nil {
			t.Errorf("the same ending on another head: on %v, %q, %q", on, window, details)
		}
	})
}

// REQ-H1.14, REQ-G1.2: a loop recorded after its review was done leaves the
// window clean; one missing any single sign of it spoils the window.
func TestTheReviewLoopExcusesALateRecord(t *testing.T) {
	type signs struct {
		wait, took time.Duration
		moved      bool
		first      func(*loopFixture)
	}
	for _, tc := range []struct {
		name   string
		change func(*signs)
		on     bool
	}{
		{"every sign", func(*signs) {}, true},
		{"begun within the budget", func(s *signs) { s.wait = time.Hour - time.Second }, false},
		{"on the head it started on", func(s *signs) { s.moved = false }, false},
		{"a first pass a second over the limit", func(s *signs) { s.took = 6 * time.Second }, false},
		{"a first pass that committed", func(s *signs) { s.first = func(f *loopFixture) { f.commit("a.go", "fix") } }, false},
		{"a first pass that left an edit", func(s *signs) {
			s.first = func(f *loopFixture) { writeFile(f.t, filepath.Join(f.wt, "a.go"), "edit\n") }
		}, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := signs{wait: time.Hour + time.Second, took: 5 * time.Second, moved: true, first: func(*loopFixture) {}}
			tc.change(&s)
			f := newLoopFixture(t, false)
			id := f.start()
			if s.moved {
				f.commit("a.go", "the review's own fix")
			}
			f.clk.Advance(s.wait)
			f.pass(id, "1", func() { s.first(f); f.clk.Advance(s.took) })
			f.pass(id, "1", func() { f.commit("a.go", "a later fix") })
			f.pass(id, "0")
			window, _, on := f.ended(id)
			want := "unclean (end-head 1)"
			if tc.on {
				want = "clean, uncounted (intended late-record 1)"
			}
			if on != tc.on || !strings.Contains(window, want) {
				t.Errorf("on %v, %q; want %q", on, window, want)
			}
		})
	}
}

// The switch refuses to turn on with no window at all, and over a window a
// differing comparison made unclean.
func TestTheReviewLoopSwitchRefusesWithoutACleanWindow(t *testing.T) {
	f := newLoopFixture(t, false)
	st, err := openRecorderStore(t.Context(), f.clk)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	m := fixedSwitch(t, st)
	f.clk.Advance(48 * time.Hour)
	if out, err := m.Evaluate(t.Context(), reviewloop.Slice.Name); err != nil || len(out.Flips) != 0 {
		t.Fatalf("no window at all: %+v, %v", out, err)
	}
	if err := m.Observe(t.Context(), reviewloop.Slice.Name, liveswitch.Observation{Differs: reviewloop.FieldEndHead}); err != nil {
		t.Fatal(err)
	}
	f.clk.Advance(48 * time.Hour)
	if out, err := m.Evaluate(t.Context(), reviewloop.Slice.Name); err != nil || len(out.Flips) != 0 {
		t.Fatalf("an unclean window: %+v, %v", out, err)
	}
}

// A loop is worked only from the work tree it started in, and a verb's
// malformed call is refused before anything is read.
func TestTheReviewLoopRefusesStrayCalls(t *testing.T) {
	f := newLoopFixture(t, true)
	id := f.start()
	other := filepath.Join(filepath.Dir(f.wt), "other")
	gitT(t, f.wt, "worktree", "add", "-q", other, "main")
	t.Chdir(other)
	if rc, _ := f.loop("begin", "--loop", id); rc != exitRefused {
		t.Errorf("a loop begun from another work tree: exit %d", rc)
	}
	t.Chdir(f.wt)
	for _, args := range [][]string{
		{},
		{"begin"},
		{"begin", "--loop", "x1"},
		{"start", "--base", "-x"},
		{"start", "--base", "main", "--gate-file", filepath.Join(f.wt, "absent")},
		{"finish", "--loop", id, "--outcome", "converged"},
		{"no-such-verb"},
	} {
		if rc, _ := f.loop(args...); rc == exitOK {
			t.Errorf("review-loop %q was taken", args)
		}
	}
	if rc, _ := f.loop("finish", "--loop", id, "--outcome", "loop-detection"); rc != exitOK {
		t.Errorf("the skill's own stop: exit %d", rc)
	}
	if rc, _ := f.loop("begin", "--loop", id); rc != exitRefused {
		t.Errorf("a pass after the skill's stop: exit %d", rc)
	}
}
