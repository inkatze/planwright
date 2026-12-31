package main

import (
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/readiness"
	"github.com/inkatze/planwright/core/internal/store"
)

const (
	readyHead = "c000000000000000000000000000000000000000"
	branch12  = "planwright/core-rewrite/task-12"
	parkHead  = "d000000000000000000000000000000000000000"
	flight12  = "planwright/flight/fix-x"
)

// pullFixture is the forge: red fails its check, slow answers only once the
// deadline has passed, closing cue when its read begins, and killed, with
// slow, fails as a killed child would, with an error that does not wrap the
// deadline. A parked one is a flight's, with a park after readyHead.
type pullFixture struct {
	red, slow, killed, parked bool
	cue                       chan struct{}
}

func (p *pullFixture) State(ctx context.Context, _, _ string) (forge.State, error) {
	if p.slow {
		if p.cue != nil {
			close(p.cue)
		}
		<-ctx.Done()
		if p.killed {
			return forge.State{}, errors.New("signal: killed")
		}
		return forge.State{}, ctx.Err()
	}
	state := forge.CheckSuccess
	if p.red {
		state = "FAILURE"
	}
	st := forge.State{
		Number: "7", Open: true, Draft: true, Head: branch12, HeadSHA: readyHead,
		HeadRepo: "acme/widgets",
		Paths:    []string{"core/x.go"},
		Commits:  []forge.CommitState{{SHA: readyHead, Checks: []forge.CheckRun{{Name: "test", Workflow: "ci", State: state}}}},
		Whole:    true,
	}
	if p.parked {
		st.Head, st.HeadSHA = flight12, parkHead
		st.Commits = append(st.Commits, forge.CommitState{SHA: parkHead, Checks: st.Commits[0].Checks})
	}
	return st, nil
}

func (*pullFixture) CommitPaths(context.Context, string, string) ([]string, error) {
	return []string{"specs/demo/tasks.md"}, nil
}

// File is a ledger each commit holds with another Awaiting-input section.
func (*pullFixture) File(_ context.Context, _, _, ref string) ([]byte, error) {
	return []byte("## Awaiting input\n" + ref + "\n"), nil
}

func (*pullFixture) DefaultBranch(context.Context, string) (string, error) { return "main", nil }

func (*pullFixture) BranchHead(context.Context, string, string) (string, error) {
	return "e000000000000000000000000000000000000000", nil
}

func (*pullFixture) SettingsLayer(context.Context, string, string) ([]byte, error) { return nil, nil }

// readinessFixture is a git checkout with a session row and a run converged
// on the fixture pull request's head, in a store only this test names.
func readinessFixture(t *testing.T) (dir, storeDir string, pull *pullFixture, clk *clock.Fake) {
	t.Helper()
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	dir = filepath.Join(base, "wt")
	if out, err := exec.CommandContext(t.Context(), "git", "init", "-q", dir).CombinedOutput(); err != nil {
		t.Fatalf("git init: %v: %s", err, out)
	}
	storeDir = filepath.Join(base, "core")
	clk = clock.NewFake(time.Date(2026, 12, 18, 12, 0, 0, 0, time.UTC))
	freshStore(t, storeDir, clk, 1)
	st, err := store.Open(t.Context(), store.Options{Dir: storeDir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	if err := st.PutSession(t.Context(), call.Session{ID: "w", Type: call.HeadlessWorker, Program: "planwright", Worktree: dir, Repo: "acme/widgets", Branch: branch12}); err != nil {
		t.Fatal(err)
	}
	if err := st.OpenStepRun(t.Context(), store.StepUnit{Worktree: dir, Branch: branch12, Kind: "task"}, "000001", store.StepLive); err != nil {
		t.Fatal(err)
	}
	err = st.UpdateStepRun(t.Context(), dir, "000001", func(r *store.StepRun) error {
		r.Records = []store.StepRecord{{Seq: 1, Name: "001-done-convergence.rec", Point: "convergence",
			Body: []byte("type\tcompletion\npoint\tconvergence\nhead\t" + readyHead + "\n")}}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("PLANWRIGHT_ROOT", repo(t))
	t.Setenv(storeOverride, storeDir)
	t.Chdir(dir)
	pull = &pullFixture{}
	was := readinessForge
	readinessForge = func() readiness.Reader { return pull }
	t.Cleanup(func() { readinessForge = was })
	return dir, storeDir, pull, clk
}

func readinessRun(t *testing.T, clk clock.Clock, args ...string) (rc int, stdout, stderr string) {
	t.Helper()
	var out, errw bytes.Buffer
	rc = run(t.Context(), append([]string{"readiness"}, args...), clk, &out, &errw)
	return rc, out.String(), errw.String()
}

func TestTheReadinessCallsAreChecked(t *testing.T) {
	_, _, _, clk := readinessFixture(t)
	for _, args := range [][]string{
		nil,
		{"flip"},
		{"verdict"},
		{"verdict", "--repo", "acme", "--pr", "7"},
		{"verdict", "--repo", "acme/widgets", "--pr", "07"},
		{"verdict", "--repo", "acme/widgets", "--pr", "7", "extra"},
		{"verdict", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=pass"},
		{"judge", "--repo", "acme/widgets", "--pr", "7", "--field", "verdict=pass"},
		{"judge", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=green"},
		{"judge", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=moved@" + readyHead + ".." + parkHead},
		{"judge", "--repo", "acme/widgets", "--pr", "7", "--field", "cadence=moved"},
		{"judge", "--repo", "acme/widgets", "--pr", "7", "--field", "cadence=moved@" + readyHead + "..main"},
		{"judge", "--repo", "acme/widgets", "--pr", "7", "--field", "cadence=moved@main.." + parkHead},
		{"judge", "--repo", "acme/widgets", "--pr", "7", "--field", "cadence=moved@" + readyHead},
		{"judge", "--repo", "acme/widgets", "--pr", "7", "--field", "cadence=fail", "--field", "cadence=moved@" + readyHead + ".." + parkHead},
		{"verdict", "--repo", "acme/widgets", "--pr", "7", "--reread"},
		{"judge", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=pass", "--field", "ci=fail"},
	} {
		if rc, _, errw := readinessRun(t, clk, args...); rc != exitUsage || !strings.Contains(errw, "usage") {
			t.Errorf("%q: exit %d, %q", args, rc, errw)
		}
	}
}

// The verdict is computed whatever the switch says, with the settings of the
// session the checkout's row names.
func TestTheVerdictIsPrinted(t *testing.T) {
	_, _, pull, clk := readinessFixture(t)
	rc, out, errw := readinessRun(t, clk, "verdict", "--repo", "acme/widgets", "--pr", "7")
	if rc != exitOK || !strings.HasPrefix(out, "verdict\tready\tspec-task\t"+readyHead+"\n") || !strings.Contains(out, "cond\tcadence\tpass\t") {
		t.Errorf("ready: exit %d, %q, %q", rc, out, errw)
	}
	pull.red = true
	if rc, out, _ := readinessRun(t, clk, "verdict", "--repo", "acme/widgets", "--pr", "7"); rc != exitNotReady || !strings.Contains(out, "cond\tci\tfail\tchecks failing: test") {
		t.Errorf("red: exit %d, %q", rc, out)
	}
	t.Chdir(t.TempDir())
	if rc, _, errw := readinessRun(t, clk, "verdict", "--repo", "acme/widgets", "--pr", "7"); rc != exitFailed || !strings.Contains(errw, "git checkout") {
		t.Errorf("outside a checkout: exit %d, %q", rc, errw)
	}
}

func shadowSeen(t *testing.T, storeDir string, clk clock.Clock) (seen int, differs []string) {
	t.Helper()
	st, err := store.Open(t.Context(), store.Options{Dir: storeDir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	err = st.UpdateSwitch(t.Context(), readiness.Slice.Name, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		if sw.Window != nil {
			for _, tl := range sw.Window.Tallies {
				seen += int(tl.Seen)
				if tl.Differs != "" {
					differs = append(differs, tl.Differs)
				}
			}
		}
		return nil, nil //nolint:nilnil // no write leaves the switch as it is
	})
	if err != nil {
		t.Fatal(err)
	}
	return seen, differs
}

// core-rewrite REQ-H1.5: with the switch off a judgement changes nothing the
// caller sees; it only feeds the slice's shadow window.
func TestOffAJudgementOnlyFeedsTheShadow(t *testing.T) {
	_, storeDir, _, clk := readinessFixture(t)
	for _, f := range []string{"cadence=pass", "cadence=fail"} {
		rc, out, errw := readinessRun(t, clk, "judge", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=pass", "--field", f)
		if rc != exitOK || out != "switch\toff\n" || errw != "" {
			t.Errorf("%s: exit %d, %q, %q", f, rc, out, errw)
		}
	}
	if seen, differs := shadowSeen(t, storeDir, clk); seen != 2 || len(differs) != 1 || differs[0] != "cadence" {
		t.Errorf("the shadow window saw %d, differing on %q", seen, differs)
	}
	t.Setenv(storeOverride, "")
	if rc, out, _ := readinessRun(t, clk, "judge", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=pass"); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("no store: exit %d, %q", rc, out)
	}
}

// core-rewrite REQ-H1.14: a caller that offers to read its checks again is
// told to when they differ, and only its second call is counted.
func TestTheChecksAreReadAgainOnceBeforeADifferenceCounts(t *testing.T) {
	_, storeDir, _, clk := readinessFixture(t)
	judge := func(args ...string) string {
		t.Helper()
		rc, out, errw := readinessRun(t, clk, append([]string{"judge", "--repo", "acme/widgets", "--pr", "7"}, args...)...)
		if rc != exitOK || errw != "" {
			t.Errorf("%q: exit %d, %q", args, rc, errw)
		}
		return out
	}
	if out := judge("--reread", "--field", "ci=fail"); out != "switch\toff\nagain\tci\n" {
		t.Errorf("a first difference: %q", out)
	}
	if seen, _ := shadowSeen(t, storeDir, clk); seen != 0 {
		t.Errorf("the first reading was counted: %d", seen)
	}
	if out := judge("--field", "ci=pass"); out != "switch\toff\n" {
		t.Errorf("a second reading that agrees: %q", out)
	}
	if out := judge("--reread", "--field", "cadence=fail"); out != "switch\toff\n" {
		t.Errorf("a difference on cadence: %q", out)
	}
	if out := judge("--field", "ci=fail"); out != "switch\toff\n" {
		t.Errorf("a second reading that differs: %q", out)
	}
	if seen, differs := shadowSeen(t, storeDir, clk); seen != 3 || len(differs) != 2 {
		t.Errorf("the shadow window saw %d, differing on %q", seen, differs)
	}
	switchOn(t, storeDir, clk)
	if out := judge("--reread", "--field", "ci=fail"); !strings.HasPrefix(out, "switch\tlive\nverdict\tready\t") || strings.Contains(out, "again") {
		t.Errorf("live: %q", out)
	}
}

// core-rewrite REQ-H1.14, REQ-C1.6: a flight parked after its review, which
// the shell fails for that commit alone, is no difference; one the shell fails
// for another reason is.
func TestAParkedFlightIsNoDifference(t *testing.T) {
	dir, storeDir, pull, clk := readinessFixture(t)
	pull.parked = true
	st, err := store.Open(t.Context(), store.Options{Dir: storeDir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	err = errors.Join(
		st.PutSession(t.Context(), call.Session{ID: "w", Type: call.HeadlessWorker, Program: "planwright", Worktree: dir, Repo: "acme/widgets", Branch: flight12}),
		st.OpenStepRun(t.Context(), store.StepUnit{Worktree: dir, Branch: flight12, Kind: "flight"}, "000002", store.StepLive),
		st.Close())
	if err != nil {
		t.Fatal(err)
	}
	for i, c := range []struct {
		field   string
		differs int
	}{{"cadence=moved@" + readyHead + ".." + parkHead, 0}, {"cadence=fail", 1}} {
		rc, out, errw := readinessRun(t, clk, "judge", "--repo", "acme/widgets", "--pr", "7", "--field", c.field)
		seen, differs := shadowSeen(t, storeDir, clk)
		if rc != exitOK || out != "switch\toff\n" || seen != i+1 || len(differs) != c.differs {
			t.Errorf("%s: exit %d, %q, %q; the window saw %d, differing on %q", c.field, rc, out, errw, seen, differs)
		}
	}
}

// Live, the core's verdict decides; once it has decided in a checkout, a core
// that cannot answer there is read as not ready, never as off.
func TestLiveTheVerdictDecidesAndAFailureIsNotReady(t *testing.T) {
	dir, storeDir, pull, clk := readinessFixture(t)
	st, err := store.Open(t.Context(), store.Options{Dir: storeDir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	err = st.UpdateSwitch(t.Context(), readiness.Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
		return &store.SwitchWrite{State: store.SwitchOn}, nil
	})
	st.Close()
	if err != nil {
		t.Fatal(err)
	}
	rc, out, errw := readinessRun(t, clk, "judge", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=fail")
	if rc != exitOK || !strings.HasPrefix(out, "switch\tlive\nverdict\tready\t") {
		t.Errorf("live: exit %d, %q, %q", rc, out, errw)
	}
	pull.red = true
	if rc, out, _ := readinessRun(t, clk, "judge", "--repo", "acme/widgets", "--pr", "7"); rc != exitOK || !strings.HasPrefix(out, "switch\tlive\nverdict\tnot-ready\t") {
		t.Errorf("live and red: exit %d, %q", rc, out)
	}
	if _, err := os.Stat(filepath.Join(dir, ".git", liveMark)); err != nil {
		t.Errorf("no mark was left: %v", err)
	}
	t.Setenv(storeOverride, "")
	rc, out, errw = readinessRun(t, clk, "judge", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=pass")
	if rc != exitOK || !strings.HasPrefix(out, "switch\tlive\nverdict\tnot-ready\t") || !strings.Contains(out, "cond\tcore\tfail\t") || errw == "" {
		t.Errorf("a store that cannot be read after a live judgement: exit %d, %q, %q", rc, out, errw)
	}
}

// The mark answers only for a switch whose state is unknown: a switch read as
// off is off, whatever else failed, so a switch turned back off is honoured.
func TestTheMarkAnswersOnlyForAnUnknownSwitch(t *testing.T) {
	t.Parallel()
	common := t.TempDir()
	mark := filepath.Join(common, liveMark)
	if err := os.MkdirAll(filepath.Dir(mark), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(mark, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	var out, errw bytes.Buffer
	if rc := judged(&out, &errw, common, readiness.SwitchOff, readiness.Verdict{}, errors.New("the forge is down")); rc != exitOK || out.String() != "switch\toff\n" {
		t.Errorf("off with the mark: exit %d, %q", rc, out.String())
	}
	out.Reset()
	if rc := judged(&out, &errw, common, readiness.SwitchUnknown, readiness.Verdict{}, errors.New("the store is locked")); rc != exitOK ||
		!strings.HasPrefix(out.String(), "switch\tlive\nverdict\tnot-ready\t") {
		t.Errorf("unknown with the mark: exit %d, %q", rc, out.String())
	}
	if err := os.Remove(mark); err != nil {
		t.Fatal(err)
	}
	out.Reset()
	if rc := judged(&out, &errw, common, readiness.SwitchUnknown, readiness.Verdict{}, errors.New("the store is locked")); rc != exitOK || out.String() != "switch\toff\n" {
		t.Errorf("unknown with no mark: exit %d, %q", rc, out.String())
	}
	notDir := t.TempDir()
	if err := os.WriteFile(filepath.Join(notDir, "planwright-core"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	out.Reset()
	if rc := judged(&out, &errw, notDir, readiness.SwitchUnknown, readiness.Verdict{}, errors.New("the store is locked")); rc != exitOK || out.String() != "switch\toff\n" {
		t.Errorf("no mark directory, a file in its place: exit %d, %q", rc, out.String())
	}
	if os.Geteuid() == 0 {
		return
	}
	if err := os.Chmod(filepath.Dir(mark), 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(filepath.Dir(mark), 0o700) })
	out.Reset()
	if rc := judged(&out, &errw, common, readiness.SwitchUnknown, readiness.Verdict{}, errors.New("the store is locked")); rc != exitOK ||
		!strings.HasPrefix(out.String(), "switch\tlive\nverdict\tnot-ready\t") {
		t.Errorf("a mark directory that cannot be searched: exit %d, %q", rc, out.String())
	}
}

// switchOn turns the readiness slice on in the fixture's store.
func switchOn(t *testing.T, storeDir string, clk clock.Clock) {
	t.Helper()
	st, err := store.Open(t.Context(), store.Options{Dir: storeDir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	err = st.UpdateSwitch(t.Context(), readiness.Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
		return &store.SwitchWrite{State: store.SwitchOn}, nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

// cueClock is the fixture's clock, except that every wait on it ends once
// cue is closed: the deadline passes only while the forge read hangs.
type cueClock struct {
	clock.Clock
	cue   chan struct{}
	asked chan time.Duration
}

func (c cueClock) After(d time.Duration) <-chan time.Time {
	select {
	case c.asked <- d:
	default:
	}
	ch := make(chan time.Time, 1)
	go func() {
		<-c.cue
		ch <- c.Now()
	}()
	return ch
}

// A judgement is bounded: past its deadline it is a computation that could
// not run, `switch off` while the switch is off and not ready once it is live.
// The deadline is kept on the core's clock, from the checkout lookup on.
func TestAJudgementIsBoundedByItsDeadline(t *testing.T) {
	_, storeDir, pull, clk := readinessFixture(t)
	pull.slow = true
	// A deadline no wall clock reaches in the test's time: only the core's
	// clock, cued, can end these judgements.
	was := judgeDeadline
	judgeDeadline = time.Hour
	t.Cleanup(func() { judgeDeadline = was })
	var asked chan time.Duration
	cued := func() clock.Clock {
		pull.cue = make(chan struct{})
		asked = make(chan time.Duration, 16)
		return cueClock{Clock: clk, cue: pull.cue, asked: asked}
	}
	onItsClock := func(what string) {
		t.Helper()
		for {
			select {
			case d := <-asked:
				if d == judgeDeadline {
					return
				}
			default:
				t.Errorf("%s: the deadline was not kept on the core's clock", what)
				return
			}
		}
	}
	rc, out, _ := readinessRun(t, cued(), "judge", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=pass")
	if rc != exitOK || out != "switch\toff\n" {
		t.Errorf("off: exit %d, %q", rc, out)
	}
	onItsClock("off")
	switchOn(t, storeDir, clk)
	rc, out, _ = readinessRun(t, cued(), "judge", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=pass")
	if rc != exitOK || !strings.HasPrefix(out, "switch\tlive\nverdict\tnot-ready\t") || !strings.Contains(out, "deadline") {
		t.Errorf("live: exit %d, %q", rc, out)
	}
	onItsClock("live")
	pull.killed = true
	rc, out, _ = readinessRun(t, cued(), "judge", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=pass")
	if rc != exitOK || !strings.HasPrefix(out, "switch\tlive\nverdict\tnot-ready\t") || !strings.Contains(out, "its deadline passed: signal: killed") {
		t.Errorf("a read killed at the deadline names it: exit %d, %q", rc, out)
	}
	onItsClock("killed")
	judgeDeadline = 0
	stub := t.TempDir()
	ran := filepath.Join(stub, "ran")
	if err := os.WriteFile(filepath.Join(stub, "git"), []byte("#!/bin/sh\n: >'"+ran+"'\nexec sleep 1\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", stub+string(os.PathListSeparator)+os.Getenv("PATH"))
	if rc, _, _ := readinessRun(t, clk, "judge", "--repo", "acme/widgets", "--pr", "7", "--field", "ci=pass"); rc == exitOK {
		t.Errorf("a checkout lookup past the deadline: exit %d", rc)
	}
	if _, err := os.Stat(ran); err == nil {
		t.Error("the checkout lookup ran past the deadline")
	}
}

// The mark is left without following a link planted at its path, a mark that
// cannot be left is warned of, and any entry at the path, a dangling link
// included, is the mark, as the shell callers read it.
func TestTheMarkIsLeftSafelyAndReadAsTheCallersReadIt(t *testing.T) {
	live := readiness.Verdict{Ready: true, Kind: readiness.Flight, Head: readyHead}
	common := t.TempDir()
	mark := filepath.Join(common, liveMark)
	if err := os.MkdirAll(filepath.Dir(mark), 0o700); err != nil {
		t.Fatal(err)
	}
	elsewhere := filepath.Join(t.TempDir(), "planted")
	if err := os.Symlink(elsewhere, mark); err != nil {
		t.Fatal(err)
	}
	var out, errw bytes.Buffer
	if rc := judged(&out, &errw, common, readiness.SwitchLive, live, nil); rc != exitOK || errw.String() != "" {
		t.Errorf("live over a planted link, which already reads as the mark: exit %d, %q", rc, errw.String())
	}
	if _, err := os.Lstat(elsewhere); err == nil {
		t.Error("the mark was written through the planted link")
	}
	out.Reset()
	if rc := judged(&out, &errw, common, readiness.SwitchUnknown, readiness.Verdict{}, errors.New("the store is locked")); rc != exitOK ||
		!strings.HasPrefix(out.String(), "switch\tlive\nverdict\tnot-ready\t") {
		t.Errorf("a dangling link at the mark is no mark: exit %d, %q", rc, out.String())
	}
	blocked := t.TempDir()
	if err := os.WriteFile(filepath.Join(blocked, "planwright-core"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	out.Reset()
	errw.Reset()
	if rc := judged(&out, &errw, blocked, readiness.SwitchLive, live, nil); rc != exitOK || !strings.Contains(errw.String(), "mark") {
		t.Errorf("a mark that cannot be left: exit %d, %q", rc, errw.String())
	}
	linked := t.TempDir()
	target := t.TempDir()
	if err := os.Symlink(target, filepath.Join(linked, "planwright-core")); err != nil {
		t.Fatal(err)
	}
	out.Reset()
	errw.Reset()
	if rc := judged(&out, &errw, linked, readiness.SwitchLive, live, nil); rc != exitOK || !strings.Contains(errw.String(), "mark") {
		t.Errorf("a linked mark directory: exit %d, %q", rc, errw.String())
	}
	if entries, err := os.ReadDir(target); err != nil || len(entries) != 0 {
		t.Errorf("the mark was left through a linked directory: %v, %v", entries, err)
	}
	swapped := t.TempDir()
	swapDir := filepath.Join(swapped, "planwright-core")
	if err := os.Mkdir(swapDir, 0o700); err != nil {
		t.Fatal(err)
	}
	was := afterMarkDirCheck
	t.Cleanup(func() { afterMarkDirCheck = was })
	afterMarkDirCheck = func() {
		if err := os.Rename(swapDir, swapDir+".away"); err != nil {
			t.Error(err)
		}
		if err := os.Symlink(target, swapDir); err != nil {
			t.Error(err)
		}
	}
	out.Reset()
	errw.Reset()
	if rc := judged(&out, &errw, swapped, readiness.SwitchLive, live, nil); rc != exitOK || !strings.Contains(errw.String(), "mark") {
		t.Errorf("a mark directory swapped for a link after its check: exit %d, %q", rc, errw.String())
	}
	if entries, err := os.ReadDir(target); err != nil || len(entries) != 0 {
		t.Errorf("the mark was left through a directory swapped for a link: %v, %v", entries, err)
	}
}
