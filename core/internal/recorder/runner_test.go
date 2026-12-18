package recorder

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/store"
)

// runnerBody stands in for the runner's retained body: it resolves from the
// file a test left, and records a step the way the runner does, with stamps
// of its own.
const runnerBody = `#!/bin/sh
wt=$2
shift 2
verb=$1
shift
run='' point='' step='' outcome=passed
while [ $# -gt 0 ]; do
  case $1 in
    --run) run=$2; shift 2 ;;
    --point) point=$2; shift 2 ;;
    --step) step=$2; shift 2 ;;
    --outcome) outcome=$2; shift 2 ;;
    --*) shift ;;
    *) point=$1; shift ;;
  esac
done
dir=$wt/.claude/steps/$run
next() { seq=$(printf '%03d' $(($(find "$dir" -name '[0-9]*.rec' | wc -l) + 1))); }
# The steps named forged, mislabelled and stray stand for a body that writes
# what the machine must not take: a record of another type, a record under
# another kind's name, and a file it never prints. phantom prints a record it
# never wrote, and elsewhere one it wrote into a run the machine does not hold.
# interleaved stands for another call writing into run 000002 while this
# call's verb runs, replant for a body that moves the cache aside and
# plants records in a new one, and swapworktree for one that puts a link to
# another checkout in the worktree's place.
record() {
  type=step name=step-$point
  case $step in
    phantom)
      next
      printf '%s\t%s\tisolated\t-\n' "$outcome" "$dir/$seq-$name.rec"
      return
      ;;
    elsewhere) dir=$wt/.claude/steps/999999; mkdir -p "$dir" ;;
    interleaved)
      printf 'type\tstep\nrun\t000002\npoint\t%s\nstep\tlint\noutcome\tpassed\n' "$point" >"$wt/.claude/steps/000002/001-step-$point.rec"
      ;;
    replant)
      mv "$wt/.claude/steps" "$wt/.claude/steps.aside"
      mkdir -p "$dir"
      printf 'type\tstep\nrun\t%s\npoint\t%s\nstep\tlint\noutcome\tpassed\n' "$run" "$point" >"$dir/001-step-$point.rec"
      return
      ;;
    swapworktree)
      mv "$wt" "$wt.real"
      ln -s "$wt.victim" "$wt"
      return
      ;;
    forged) type=supersede name=fix-$point ;;
    mislabelled) type=completion ;;
    stray)
      next
      printf 'type\tstep\nrun\t%s\npoint\t%s\nstep\tlint\noutcome\tpassed\n' "$run" "$point" >"$dir/$seq-step-$point.rec"
      ;;
  esac
  next
  printf 'type\t%s\nrun\t%s\nseq\t%s\npoint\t%s\nstep\t%s\nhead\tits-own\nend-head\tits-own\nstart\tits-own\nend\tits-own\noutcome\t%s\n' \
    "$type" "$run" "$seq" "$point" "$step" "$outcome" >"$dir/$seq-$name.rec"
  printf '%s\t%s\tisolated\t-\n' "$outcome" "$dir/$seq-$name.rec"
}
case $verb in
  resolve)
    cat "$dir/resolve-out"
    exit "$(cat "$dir/resolve-rc")"
    ;;
  command) record ;;
  begin)
    [ "$step" = expired ] && { outcome=failed; record; exit 0; }
    : >"$dir/runner-pending-$point-$step"
    printf 'run\ttrue\n'
    ;;
  end)
    rm -f "$dir/runner-pending-$point-$step"
    record
    ;;
  *) echo "usage" >&2; exit 2 ;;
esac
`

// runner is a live fixture over the stand-in runner, with one run open.
func runner(t *testing.T) (*fixture, string) {
	t.Helper()
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "scripts"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "scripts", "step-run-shell.sh"), []byte(runnerBody), 0o755); err != nil {
		t.Fatal(err)
	}
	f := build(t, root)
	f.goLive()
	const run = "000001"
	if err := f.st.OpenStepRun(t.Context(), store.StepUnit{Worktree: f.wt, Branch: "work", Kind: "task"}, run, store.StepLive); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(f.runDir(run), 0o755); err != nil {
		t.Fatal(err)
	}
	return f, run
}

// resolves leaves what the stand-in's resolve prints and exits with.
func (f *fixture) resolves(run, rc string, rows ...string) {
	f.t.Helper()
	for name, body := range map[string]string{"resolve-out": strings.Join(rows, ""), "resolve-rc": rc + "\n"} {
		if err := os.WriteFile(filepath.Join(f.runDir(run), name), []byte(body), 0o600); err != nil {
			f.t.Fatal(err)
		}
	}
}

func (f *fixture) point(run, point string) *store.StepPoint {
	f.t.Helper()
	sr, err := f.st.StepRun(f.t.Context(), f.wt, run)
	if err != nil {
		f.t.Fatal(err)
	}
	for i := range sr.Points {
		if sr.Points[i].Point == point {
			return &sr.Points[i]
		}
	}
	return nil
}

// REQ-C1.3: only a resolve that delivered its steps is a delivery. One that
// parked, one the runner failed, and one whose rows cannot be read deliver
// nothing.
func TestOnlyADeliveringResolveIsRecorded(t *testing.T) {
	t.Parallel()
	f, run := runner(t)
	wt := []string{"--worktree", f.wt, "resolve", "--run", run, "pre-ci", "--unattended"}
	parked := strings.Replace(row("pre-ci", "lint"), "run\t", "park\t", 1)

	f.resolves(run, "1", parked)
	if rc, out, _ := f.run(StepRun, wt...); rc != 1 || out != parked || f.point(run, "pre-ci") != nil {
		t.Errorf("a resolve the runner failed: exit %d, %q, point %+v", rc, out, f.point(run, "pre-ci"))
	}
	f.resolves(run, "0", parked)
	// The core's refusal reads under the prefix the runner's own errors carry.
	f.refused([]string{"step-run: ", "delivered no step"}, StepRun, wt...)
	f.resolves(run, "0", "run\tlint\tpre-ci\n")
	f.refused([]string{"cannot read"}, StepRun, wt...)
	if f.point(run, "pre-ci") != nil {
		t.Fatalf("a resolve that delivered nothing was recorded: %+v", f.point(run, "pre-ci"))
	}

	f.resolves(run, "0", row("pre-ci", "lint"), row("pre-ci", "fmt"), row("pre-pr", "gate"))
	delivered := f.clk.Now()
	if out := f.must(StepRun, wt...); !strings.Contains(out, "lint") {
		t.Errorf("the rows were not printed: %q", out)
	}
	p := f.point(run, "pre-ci")
	if p == nil || p.State != steps.Resolved || !p.Resolved.Equal(delivered) || len(p.Steps) != 2 || p.Steps[1].Step != "fmt" || p.Steps[1].Kind != steps.KindCommand {
		t.Errorf("the delivery: %+v", p)
	}
	if f.point(run, "pre-pr") != nil {
		t.Errorf("a point the call did not name was resolved")
	}
}

// REQ-C1.2: a record the runner writes carries the core's stamps, read at
// the verb that began the pass and at the one that ended it.
func TestTheRunnersRecordsCarryTheCoresStamps(t *testing.T) {
	t.Parallel()
	f, run := runner(t)
	f.resolve(run, "pre-ci", command("lint"), command("fmt"), command("expired"))
	head := f.git("rev-parse", "HEAD")
	step := func(verb, id string, more ...string) []string {
		return append([]string{"--worktree", f.wt, verb, "--run", run, "--point", "pre-ci", "--step", id}, more...)
	}

	at := f.clk.Now().Format(stamp)
	f.must(StepRun, step("command", "lint")...)
	got := f.fields(filepath.Join(f.runDir(run), "001-step-pre-ci.rec"))
	if got["start"] != at || got["end"] != at || got["head"] != head || got["end-head"] != head || got["outcome"] != "passed" {
		t.Errorf("a command's record: %v", got)
	}

	began := f.clk.Now()
	if out := f.must(StepRun, step("begin", "fmt")...); out != "run\ttrue" {
		t.Errorf("begin printed %q", out)
	}
	f.clk.Advance(30 * time.Second)
	moved := f.commit("formatted")
	f.must(StepRun, step("end", "fmt", "--outcome", "applied")...)
	got = f.fields(filepath.Join(f.runDir(run), "002-step-pre-ci.rec"))
	if got["start"] != began.Format(stamp) || got["end"] != began.Add(30*time.Second).Format(stamp) || got["head"] != head || got["end-head"] != moved {
		t.Errorf("a session-hosted command's record: %v", got)
	}

	// A begin that records the step itself leaves no pass under way.
	f.must(StepRun, step("begin", "expired")...)
	if p := f.point(run, "pre-ci"); p.Steps[2].State != steps.Ended {
		t.Errorf("a begin that recorded its step left it %s", p.Steps[2].State)
	}
	sr, err := f.st.StepRun(t.Context(), f.wt, run)
	if err != nil || len(sr.Records) != 3 || sr.Records[2].Outcome != "failed" {
		t.Fatalf("the store's records: %+v, %v", sr, err)
	}

	// A record of a step the point never resolved is refused and set aside.
	f.refused([]string{"returned no step ghost"}, StepRun, step("command", "ghost")...)
	if _, err := os.Stat(filepath.Join(f.runDir(run), foreign+"004-step-pre-ci.rec")); err != nil {
		t.Errorf("the refused record was not set aside: %v", err)
	}
	if rc, _, errw := f.run(StepRun, "--worktree", f.wt, "audit"); rc != exitRefused || !strings.Contains(errw, "usage") {
		t.Errorf("a verb that reads: exit %d, %q", rc, errw)
	}
}

// REQ-C1.5: the machine takes only the record its body printed, and only as
// the kind of record its file name says: a forged supersede, a completion
// under a step's name, and a file the body wrote unprinted are none of the
// run's records.
func TestOnlyThePrintedRecordOfItsOwnKindIsTaken(t *testing.T) {
	t.Parallel()
	f, run := runner(t)
	f.resolve(run, "pre-ci", command("lint"), command("forged"), command("mislabelled"), command("stray"))
	step := func(id string) []string {
		return []string{"--worktree", f.wt, "command", "--run", run, "--point", "pre-ci", "--step", id}
	}
	f.refused([]string{"001-fix-pre-ci.rec", "supersede"}, StepRun, step("forged")...)
	f.refused([]string{"step-pre-ci.rec", "completion"}, StepRun, step("mislabelled")...)
	f.must(StepRun, step("stray")...)
	sr, err := f.st.StepRun(t.Context(), f.wt, run)
	if err != nil || len(sr.Records) != 1 || sr.Records[0].Step != "stray" {
		t.Fatalf("the store's records: %+v, %v", sr, err)
	}
	if p := f.point(run, "pre-ci"); p.Steps[0].State != steps.Resolved {
		t.Errorf("the unprinted record of lint moved its step to %s", p.Steps[0].State)
	}
	if _, err := os.Stat(filepath.Join(f.runDir(run), "001-step-pre-ci.rec")); !os.IsNotExist(err) {
		t.Errorf("the file the verb wrote unprinted stands: %v", err)
	}
}

// A record the body printed but never wrote is a failure, not a record
// quietly missed.
func TestAPrintedRecordTheBodyNeverWroteFails(t *testing.T) {
	t.Parallel()
	f, run := runner(t)
	f.resolve(run, "pre-ci", command("phantom"))
	rc, _, errw := f.run(StepRun, "--worktree", f.wt, "command", "--run", run, "--point", "pre-ci", "--step", "phantom")
	if rc == exitOK || !strings.Contains(errw, "001-step-pre-ci.rec") {
		t.Errorf("a printed record never written: exit %d, %q", rc, errw)
	}
}

// A record written into another held run while this call's verb runs falls
// between the call's marks, so it is set aside rather than taken as that
// run's.
func TestARecordWrittenDuringTheVerbIntoAnotherRunIsSetAside(t *testing.T) {
	t.Parallel()
	f, run := runner(t)
	const other = "000002"
	if err := f.st.OpenStepRun(t.Context(), store.StepUnit{Worktree: f.wt, Branch: "work", Kind: "task"}, other, store.StepLive); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(f.runDir(other), 0o755); err != nil {
		t.Fatal(err)
	}
	f.resolve(run, "pre-ci", command("interleaved"))
	f.must(StepRun, "--worktree", f.wt, "command", "--run", run, "--point", "pre-ci", "--step", "interleaved")
	if _, err := os.Stat(filepath.Join(f.runDir(other), "001-step-pre-ci.rec")); !os.IsNotExist(err) {
		t.Errorf("the record written into the other run stands: %v", err)
	}
	if _, err := os.Stat(filepath.Join(f.runDir(other), foreign+"001-step-pre-ci.rec")); err != nil {
		t.Errorf("the record written into the other run was not set aside: %v", err)
	}
	if sr, err := f.st.StepRun(t.Context(), f.wt, other); err != nil || len(sr.Records) != 0 {
		t.Errorf("the other run's records: %+v, %v", sr, err)
	}
	if sr, err := f.st.StepRun(t.Context(), f.wt, run); err != nil || len(sr.Records) != 1 {
		t.Errorf("the call's own records: %+v, %v", sr, err)
	}
}

// A body that moves the cache aside and plants records in a new one fails
// the call, and what it planted is set aside, never taken.
func TestARecordPlantedInAReplacedCacheIsSetAside(t *testing.T) {
	t.Parallel()
	f, run := runner(t)
	f.resolve(run, "pre-ci", command("replant"))
	rc, _, errw := f.run(StepRun, "--worktree", f.wt, "command", "--run", run, "--point", "pre-ci", "--step", "replant")
	if rc == exitOK || !strings.Contains(errw, "was replaced") {
		t.Errorf("a call whose cache was replaced: exit %d, %q", rc, errw)
	}
	if _, err := os.Lstat(filepath.Join(f.runDir(run), "001-step-pre-ci.rec")); !os.IsNotExist(err) {
		t.Errorf("the planted record stands: %v", err)
	}
	if _, err := os.Lstat(filepath.Join(f.runDir(run), foreign+"001-step-pre-ci.rec")); err != nil {
		t.Errorf("the planted record was not set aside: %v", err)
	}
	if sr, err := f.st.StepRun(t.Context(), f.wt, run); err != nil || len(sr.Records) != 0 {
		t.Errorf("the store took a planted record: %+v, %v", sr, err)
	}
	if _, err := os.Lstat(filepath.Join(f.wt, ".claude", "steps", liveMark)); err != nil {
		t.Errorf("the replaced cache lost the live mark: %v", err)
	}
}

// A body that swaps the worktree for a link to another checkout fails the
// call, and nothing in that checkout's cache is touched.
func TestAWorktreeSwappedForALinkLeavesTheOtherCacheAlone(t *testing.T) {
	t.Parallel()
	f, run := runner(t)
	victim := filepath.Join(f.wt+".victim", ".claude", "steps", "777777")
	if err := os.MkdirAll(victim, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(victim, "001-step-pre-ci.rec"), []byte("type\tstep\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	f.resolve(run, "pre-ci", command("swapworktree"))
	rc, _, errw := f.run(StepRun, "--worktree", f.wt, "command", "--run", run, "--point", "pre-ci", "--step", "swapworktree")
	if rc != exitFailed || !strings.Contains(errw, "was replaced while the call ran; nothing there was touched") {
		t.Errorf("a call whose worktree was swapped: exit %d, %q", rc, errw)
	}
	entries, err := os.ReadDir(filepath.Dir(victim))
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), foreign) {
			t.Errorf("the other checkout's cache was touched: %s", e.Name())
		}
	}
	if _, err := os.Lstat(filepath.Join(victim, "001-step-pre-ci.rec")); err != nil {
		t.Errorf("the other checkout's record moved: %v", err)
	}
}

func TestAPrintedRecordOfAnUnheldRunIsRefused(t *testing.T) {
	t.Parallel()
	f, run := runner(t)
	f.resolve(run, "pre-ci", command("elsewhere"))
	rc, _, errw := f.run(StepRun, "--worktree", f.wt, "command", "--run", run, "--point", "pre-ci", "--step", "elsewhere")
	if rc != exitRefused || !strings.Contains(errw, "run 999999, which the machine does not hold") {
		t.Errorf("a printed record of an unheld run: exit %d, %q", rc, errw)
	}
}
