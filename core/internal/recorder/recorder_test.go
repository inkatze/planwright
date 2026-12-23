package recorder

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/store"
)

const day = 24 * time.Hour

// The fake clock starts well before any host's, since the retained body
// refuses a start later than its own clock, and off a whole minute.
var epoch = time.Date(2026, 1, 5, 12, 0, 7, 0, time.UTC)

// fixture is a recorder over a store on a fake clock, a worktree with one
// commit, and the mechanism that turns the machine's switch.
type fixture struct {
	t    *testing.T
	clk  *clock.Fake
	rec  *Recorder
	st   *store.Store
	mech *liveswitch.Mechanism
	wt   string
	env  []string
}

// repoRoot is the planwright root this package sits in, whose scripts/ holds
// the retained bodies.
func repoRoot(t *testing.T) string {
	t.Helper()
	dir, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	for ; dir != filepath.Dir(dir); dir = filepath.Dir(dir) {
		if _, err := os.Stat(filepath.Join(dir, "scripts", "step-record-shell.sh")); err == nil {
			return dir
		}
	}
	t.Fatal("no planwright root above the package")
	return ""
}

func build(t *testing.T, root string) *fixture {
	t.Helper()
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	f := &fixture{t: t, clk: clock.NewFake(epoch), wt: filepath.Join(base, "wt")}
	home := filepath.Join(base, "home")
	for _, d := range []string{f.wt, home} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	f.env = []string{
		"PATH=" + os.Getenv("PATH"), "HOME=" + home, "TMPDIR=" + home, "LC_ALL=C", "GIT_CONFIG_NOSYSTEM=1",
		"GIT_AUTHOR_NAME=t", "GIT_AUTHOR_EMAIL=t@example.invalid", "GIT_COMMITTER_NAME=t", "GIT_COMMITTER_EMAIL=t@example.invalid",
		// Two fixtures' worktrees then hold the same commits.
		"GIT_AUTHOR_DATE=2026-01-05T12:00:00Z", "GIT_COMMITTER_DATE=2026-01-05T12:00:00Z",
	}
	f.git("init", "-q", "-b", "work")
	f.commit("first")
	open := func(ctx context.Context) (*store.Store, error) {
		return store.Open(ctx, store.Options{Dir: filepath.Join(base, "core"), BusyTimeout: time.Second, Snapshots: 1, Clock: f.clk})
	}
	if f.st, err = open(context.Background()); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.st.Close() })
	mech := func(st *store.Store) (*liveswitch.Mechanism, error) {
		// The slice records no version of its check yet, and none goes live
		// without one, so the fixture gives it a digest and records it.
		coded := Slices()
		for i := range coded {
			coded[i].Code = "sha256:c"
		}
		return liveswitch.New(st, liveswitch.Options{
			Slices:      coded,
			Window:      func(context.Context, string) (time.Duration, error) { return day, nil },
			EarlyGoLive: func(context.Context) (string, error) { return liveswitch.EarlyByRecord, nil },
			MustAllow:   func() (string, error) { return "", nil },
			Rules:       liveswitch.NoRules,
		})
	}
	if f.mech, err = mech(f.st); err != nil {
		t.Fatal(err)
	}
	if err := f.mech.Rebase(t.Context(), steps.Slice.Name, ""); err != nil {
		t.Fatal(err)
	}
	f.rec = &Recorder{Clock: f.clk, BodyClock: f.clk, Root: root, Dir: f.wt, Env: f.env, In: strings.NewReader(""), Store: open, Switch: mech}
	return f
}

func (f *fixture) git(args ...string) string {
	f.t.Helper()
	cmd := exec.CommandContext(f.t.Context(), "git", args...)
	cmd.Dir, cmd.Env = f.wt, f.env
	out, err := cmd.CombinedOutput()
	if err != nil {
		f.t.Fatalf("git %v: %v: %s", args, err, out)
	}
	return strings.TrimSpace(string(out))
}

// commit moves the worktree's head and returns it.
func (f *fixture) commit(text string) string {
	f.t.Helper()
	if err := os.WriteFile(filepath.Join(f.wt, "file"), []byte(text), 0o644); err != nil {
		f.t.Fatal(err)
	}
	f.git("add", "file")
	f.git("commit", "-q", "-m", text)
	return f.git("rev-parse", "HEAD")
}

// run calls a script through the recorder.
func (f *fixture) run(script string, args ...string) (rc int, stdout, stderr string) {
	f.t.Helper()
	var out, errw bytes.Buffer
	f.rec.Out, f.rec.Err = &out, &errw
	rc = f.rec.Run(f.t.Context(), script, args)
	return rc, out.String(), errw.String()
}

// must is run for a call that has to succeed; it returns what the call printed.
func (f *fixture) must(script string, args ...string) string {
	f.t.Helper()
	rc, out, errw := f.run(script, args...)
	if rc != 0 {
		f.t.Fatalf("%s %v: exit %d: %s", script, args, rc, errw)
	}
	return strings.TrimSpace(out)
}

// refused is run for a call the recorder has to refuse, naming each word.
func (f *fixture) refused(words []string, script string, args ...string) {
	f.t.Helper()
	rc, out, errw := f.run(script, args...)
	if rc != exitRefused {
		f.t.Fatalf("%s %v: exit %d, want a refusal: %s%s", script, args, rc, out, errw)
	}
	for _, w := range words {
		if !strings.Contains(errw, w) {
			f.t.Errorf("%s %v: the refusal %q does not name %q", script, args, errw, w)
		}
	}
}

// body calls the retained body directly, as a copied recorder would.
func (f *fixture) body(args ...string) (int, string) {
	f.t.Helper()
	cmd := exec.CommandContext(f.t.Context(), filepath.Join(f.rec.Root, "scripts", "step-record-shell.sh"), args...)
	cmd.Dir, cmd.Env = f.wt, f.env
	out, err := cmd.CombinedOutput()
	return status(err), string(out)
}

// goLive closes a clean window and has the core turn the switch on.
func (f *fixture) goLive() {
	f.t.Helper()
	ctx := f.t.Context()
	if err := f.mech.Observe(ctx, steps.Slice.Name, liveswitch.Observation{}); err != nil {
		f.t.Fatal(err)
	}
	f.clk.Advance(day + time.Hour)
	if out, err := f.mech.Evaluate(ctx, steps.Slice.Name); err != nil || len(out.Flips) != 1 {
		f.t.Fatalf("the switch did not turn on: %+v, %v", out, err)
	}
}

// resolve records a point's delivery as the runner's resolve would.
func (f *fixture) resolve(run, point string, rows ...steps.Row) {
	f.t.Helper()
	err := f.st.UpdateStepRun(f.t.Context(), f.wt, run, func(sr *store.StepRun) error {
		return steps.ResolvePoint(sr, point, rows, f.clk.Now())
	})
	if err != nil {
		f.t.Fatal(err)
	}
	f.clk.Advance(time.Second)
}

func command(id string) steps.Row {
	return steps.Row{Step: id, Kind: steps.KindCommand, Posture: steps.PostureHalt}
}

// write is the arguments of a command step's write that names no stamp.
func write(run, point, step, outcome string, more ...string) []string {
	return append([]string{
		"write", "--run", run, "--point", point, "--step", step, "--kind", "command", "--target", "true",
		"--hosting", "in-session", "--backend", "in-session", "--outcome", outcome,
	}, more...)
}

// fields reads a record file's lines by key.
func (f *fixture) fields(path string) map[string]string {
	f.t.Helper()
	body, err := os.ReadFile(path)
	if err != nil {
		f.t.Fatal(err)
	}
	got := map[string]string{}
	for line := range strings.Lines(string(body)) {
		k, v, _ := strings.Cut(strings.TrimSuffix(line, "\n"), "\t")
		got[k] = v
	}
	return got
}

func (f *fixture) runDir(run string) string { return filepath.Join(f.wt, ".claude", "steps", run) }

// REQ-H1.5: with the switch off the recorder is the retained body: the same
// exit code and the same bytes on both streams, and no run in the store.
func TestTheSwitchOffChangesNoOutcome(t *testing.T) {
	t.Parallel()
	root := repoRoot(t)
	shim, direct := build(t, root), build(t, root)
	calls := [][]string{
		{"new-run"},
		{"list"},
		{"write"},
		{"write", "--completion", "--run", "000001", "--point", "pre-ci"},
		{"write", "--completion", "--run", "000001", "--point", "pre-ci"},
		{"render", "--run", "000001"},
		{"begin"},
		{"no-such-verb"},
	}
	for _, args := range calls {
		rc, out, errw := shim.run(StepRecord, args...)
		wantRC, want := direct.body(args...)
		got := strings.ReplaceAll(out+errw, shim.wt, direct.wt)
		if args[0] == "begin" {
			// The one verb the body never had: off, it is refused as a usage error.
			if rc != exitRefused {
				t.Errorf("begin with the switch off: exit %d", rc)
			}
			continue
		}
		if rc != wantRC || got != want {
			t.Errorf("%v: exit %d, %q; the body alone: exit %d, %q", args, rc, got, wantRC, want)
		}
	}
	if _, runs, err := shim.st.StepCache(t.Context(), shim.wt); err != nil || len(runs) != 0 {
		t.Errorf("the store holds %d run(s) with the switch off, %v", len(runs), err)
	}
	var argv []string
	shim.rec.Replace = func(path string, a, _ []string) error {
		argv = append([]string{path}, a...)
		return errors.New("no such body")
	}
	if rc, _, errw := shim.run(StepRecord, "list"); rc != exitFailed || !strings.Contains(errw, "no such body") ||
		len(argv) != 3 || argv[0] != argv[1] || !strings.HasSuffix(argv[0], "step-record-shell.sh") || argv[2] != "list" {
		t.Errorf("a call handed to the body: exit %d, %q, argv %v", rc, errw, argv)
	}
}

// legacy writes a step record the way a caller does today, stamps and all.
func (f *fixture) legacy(run, point, step string) {
	f.t.Helper()
	f.must(StepRecord, write(run, point, step, "passed", "--start", "2026-01-05T11:00:13Z")...)
}

func (f *fixture) rows(run, point string, lines ...string) {
	f.t.Helper()
	if err := os.WriteFile(filepath.Join(f.runDir(run), "runner-rows-"+point), []byte(strings.Join(lines, "")), 0o600); err != nil {
		f.t.Fatal(err)
	}
}

func row(point, step string) string {
	return "run\t" + step + "\t" + point + "\tcore\tcore\ttrue\tin-session\tcommand\t-\thalt\t-\t-\t-\t-\t-\t-\n"
}

// REQ-H1.5: off, the machine runs in shadow beside the body. A run it agrees
// with closes a clean window and the core turns the switch on; a completion
// the body took and the machine would refuse leaves the window unclean, and
// the switch refuses to turn on.
func TestTheSwitchTurnsOnOnlyAfterACleanClosedWindow(t *testing.T) {
	t.Parallel()
	root := repoRoot(t)
	for _, tc := range []struct {
		name     string
		recorded bool
		wait     time.Duration
		on       bool
	}{
		{"a window still open", true, time.Hour, false},
		{"a clean closed window", true, day + time.Hour, true},
		{"a completion the machine refuses", false, day + time.Hour, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			f := build(t, root)
			run := f.must(StepRecord, "new-run")
			f.rows(run, "pre-ci", row("pre-ci", "lint"))
			if tc.recorded {
				f.legacy(run, "pre-ci", "lint")
			}
			f.must(StepRecord, "write", "--completion", "--run", run, "--point", "pre-ci")
			f.clk.Advance(tc.wait)
			out, err := f.mech.Evaluate(t.Context(), steps.Slice.Name)
			if err != nil || (len(out.Flips) == 1) != tc.on || f.mech.Live(t.Context(), steps.Slice.Name, "") != tc.on {
				t.Errorf("the switch: %+v, %v, want on %v", out, err, tc.on)
			}
		})
	}
	// A run with a supersede is one the machine would not have kept, since it
	// never rewrites a record: it differs, so its window is unclean.
	sup := build(t, root)
	srun := sup.must(StepRecord, "new-run")
	sup.rows(srun, "pre-ci", row("pre-ci", "lint"))
	sup.legacy(srun, "pre-ci", "lint")
	fix := "type\tsupersede\nrun\t" + srun + "\nseq\t002\npoint\tpre-ci\ntarget\t001\nstart\t2026-01-05T11:00:10Z\nsource\tevent-line:1\n"
	if err := os.WriteFile(filepath.Join(sup.runDir(srun), "002-fix-pre-ci.rec"), []byte(fix), 0o600); err != nil {
		t.Fatal(err)
	}
	sup.must(StepRecord, "write", "--completion", "--run", srun, "--point", "pre-ci")
	cache, err := os.OpenRoot(filepath.Dir(sup.runDir(srun)))
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = cache.Close() }()
	if differs, judged := replay(cache, srun); differs != steps.Verdict || !judged {
		t.Errorf("a run with a supersede replays as %q, judged %v", differs, judged)
	}
	sup.clk.Advance(day + time.Hour)
	if out, err := sup.mech.Evaluate(t.Context(), steps.Slice.Name); err != nil || len(out.Flips) != 0 || sup.mech.Live(t.Context(), steps.Slice.Name, "") {
		t.Errorf("a run with a supersede turned the switch on: %+v, %v", out, err)
	}
	// A run whose resolve the runner did not keep is not judged at all.
	f := build(t, root)
	run := f.must(StepRecord, "new-run")
	f.must(StepRecord, "write", "--completion", "--run", run, "--point", "pre-ci")
	f.clk.Advance(3 * day)
	if out, err := f.mech.Evaluate(t.Context(), steps.Slice.Name); err != nil || len(out.Flips) != 0 || len(out.Raised) != 0 {
		t.Errorf("an unjudged run opened a window: %+v, %v", out, err)
	}
}

// live is a fixture whose switch is on, with a run opened under it.
func live(t *testing.T) (*fixture, string) {
	t.Helper()
	f := build(t, repoRoot(t))
	f.goLive()
	run := f.must(StepRecord, "new-run")
	return f, run
}

// REQ-C1.2: the record verbs take no time and no head, and a record's times
// are the core's readings at the step's begin and at its write.
func TestTheCoreStampsEveryRecord(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	f.resolve(run, "pre-ci", command("lint"))
	for _, stamp := range [][]string{
		{"--start", "2026-01-05T11:00:13Z"}, {"--end", "2026-01-05T11:00:13Z"},
		{"--head", f.git("rev-parse", "HEAD")}, {"--end-head", f.git("rev-parse", "HEAD")}, {"--start-source", "check:1"},
	} {
		f.refused([]string{stamp[0], "the core stamps"}, StepRecord, write(run, "pre-ci", "lint", "passed", stamp...)...)
	}
	f.refused([]string{"--head"}, StepRecord, "write", "--completion", "--run", run, "--point", "pre-ci", "--head", f.git("rev-parse", "HEAD"))
	f.refused([]string{"usage"}, StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint", "--start", "2026-01-05T11:00:13Z")
	f.refused([]string{"never rewritten"}, StepRecord, "supersede", "--record", run+":pre-ci:001")
	// A write with no begin has no pass to end.
	f.refused([]string{"no such move"}, StepRecord, write(run, "pre-ci", "lint", "passed")...)

	began := f.clk.Now()
	head := f.git("rev-parse", "HEAD")
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	f.clk.Advance(90 * time.Second)
	moved := f.commit("second")
	path := f.must(StepRecord, write(run, "pre-ci", "lint", "applied")...)
	got := f.fields(path)
	want := map[string]string{
		"start": began.Format(stamp), "end": began.Add(90 * time.Second).Format(stamp), "head": head, "end-head": moved,
		"outcome": "applied", "step": "lint", "start-source": "",
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("the record's %s is %q, want %q", k, got[k], v)
		}
	}
	sr, err := f.st.StepRun(t.Context(), f.wt, run)
	if err != nil || len(sr.Records) != 1 || sr.Records[0].Name != filepath.Base(path) || sr.Records[0].Outcome != "applied" {
		t.Fatalf("the store's records: %+v, %v", sr, err)
	}
	if file, _ := os.ReadFile(path); !bytes.Equal(file, sr.Records[0].Body) {
		t.Errorf("the record file is not the store's export:\n%s\n%s", file, sr.Records[0].Body)
	}
	// A kind the step did not resolve as is refused before anything is written.
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	args := write(run, "pre-ci", "lint", "passed")
	args[8] = "prompt"
	f.refused([]string{"resolved as a command step"}, StepRecord, args...)
}

// A full-suite record is the suite runner's, with its own times: the core
// stamps none of it, and takes it as written.
func TestAFullSuiteRecordIsTakenAsWritten(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	path := f.must(StepRecord, "write", "--full-suite", "--run", run, "--pool", "gate", "--wait", "0",
		"--wait-outcome", "taken", "--start", "2026-01-05T11:00:13Z", "--end", "2026-01-05T11:00:43Z")
	if got := f.fields(path); got["type"] != "full-suite" || got["start"] != "2026-01-05T11:00:13Z" {
		t.Errorf("the full-suite record: %v", got)
	}
	sr, err := f.st.StepRun(t.Context(), f.wt, run)
	if err != nil || len(sr.Records) != 1 || sr.Records[0].Name != filepath.Base(path) {
		t.Fatalf("the store's records: %+v, %v", sr, err)
	}
}

// REQ-C1.3: a prompt-kind step is recordable only after its point's resolve
// delivered it, and only with a start after that delivery.
func TestAPromptStepIsRecordedOnlyAfterItsDelivery(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	f.refused([]string{"has not resolved"}, StepRecord, "begin", "--run", run, "--point", "post-pr", "--step", "ask")
	err := f.st.UpdateStepRun(t.Context(), f.wt, run, func(sr *store.StepRun) error {
		return steps.ResolvePoint(sr, "post-pr", []steps.Row{{Step: "ask", Kind: steps.KindPrompt, Posture: steps.PostureHalt}}, f.clk.Now())
	})
	if err != nil {
		t.Fatal(err)
	}
	f.refused([]string{"only after its delivery"}, StepRecord, "begin", "--run", run, "--point", "post-pr", "--step", "ask")
	f.refused([]string{"only after its delivery"}, StepRecord,
		"write", "--run", run, "--point", "post-pr", "--step", "ask", "--kind", "prompt", "--target", "ask", "--hosting", "in-session",
		"--backend", "in-session", "--outcome", "skipped", "--skip-code", "not-applicable", "--skip-reason", "nothing to ask")
	f.clk.Advance(time.Second)
	f.must(StepRecord, "begin", "--run", run, "--point", "post-pr", "--step", "ask")
	f.refused([]string{"returned no step"}, StepRecord, "begin", "--run", run, "--point", "post-pr", "--step", "other")
	f.refused([]string{"holds no such run"}, StepRecord, "begin", "--run", "000042", "--point", "post-pr", "--step", "ask")
}

// REQ-C1.4: a point completes only once every resolved step has a record, a
// recorded skip counting as one.
func TestACompletionNeedsARecordOfEveryResolvedStep(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	f.resolve(run, "pre-ci", command("lint"), command("fmt"))
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	f.must(StepRecord, write(run, "pre-ci", "lint", "passed")...)
	f.refused([]string{"fmt", "no record"}, StepRecord, "write", "--completion", "--run", run, "--point", "pre-ci")
	skip := f.must(StepRecord, write(run, "pre-ci", "fmt", "skipped", "--skip-code", "not-applicable", "--skip-reason", "no formatter here")...)
	now := f.clk.Now().Format(stamp)
	if got := f.fields(skip); got["start"] != now || got["end"] != now || got["head"] != f.git("rev-parse", "HEAD") {
		t.Errorf("the skip's stamps: %v", got)
	}
	done := f.must(StepRecord, "write", "--completion", "--run", run, "--point", "pre-ci", "--warning", "one step skipped")
	if got := f.fields(done); got["head"] != f.git("rev-parse", "HEAD") || got["warning"] != "one step skipped" {
		t.Errorf("the completion record: %v", got)
	}
	f.refused([]string{"no such move"}, StepRecord, "write", "--completion", "--run", run, "--point", "pre-ci")
	if out := f.must(StepRecord, "list", "--run", run); strings.Count(out, "\n") < 2 {
		t.Errorf("list reads the export short: %q", out)
	}
}

// REQ-C1.4: convergence completes only after a last pass that applied
// nothing.
func TestAConvergenceCompletionWaitsForACleanPass(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	f.resolve(run, steps.Convergence, command("review"))
	f.must(StepRecord, "begin", "--run", run, "--point", steps.Convergence, "--step", "review")
	f.commit("a fix")
	f.must(StepRecord, write(run, steps.Convergence, "review", "applied")...)
	f.refused([]string{"applied a change"}, StepRecord, "write", "--completion", "--run", run, "--point", steps.Convergence)
	f.must(StepRecord, "begin", "--run", run, "--point", steps.Convergence, "--step", "review")
	f.must(StepRecord, write(run, steps.Convergence, "review", "passed")...)
	f.must(StepRecord, "write", "--completion", "--run", run, "--point", steps.Convergence)
}

// REQ-A1.3: a record input that cannot be read is refused, and nothing of it
// is recorded.
func TestAnUnreadableRecordInputIsRefused(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	f.resolve(run, "pre-ci", command("lint"))
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	f.refused([]string{"--excerpt-file"}, StepRecord, write(run, "pre-ci", "lint", "passed", "--excerpt-file", filepath.Join(f.wt, "missing"))...)
	f.refused([]string{"missing its value"}, StepRecord, write(run, "pre-ci", "lint", "passed", "--excerpt-file")...)
	if sr, err := f.st.StepRun(t.Context(), f.wt, run); err != nil || len(sr.Records) != 0 {
		t.Fatalf("a refused write was recorded: %+v, %v", sr, err)
	}
	f.must(StepRecord, write(run, "pre-ci", "lint", "passed")...)

	for name, body := range map[string]string{
		"001-step-pre-ci.rec": "type\tstep\nno tab here\n",
		"002-step-pre-ci.rec": "type\tstep\npoint\tpre-ci",
		"003-step-pre-ci.rec": "point\tpre-ci\n",
		"notes.txt":           "type\tstep\n",
	} {
		if _, err := parseRecord(name, []byte(body)); !errors.Is(err, steps.ErrUnreadable) {
			t.Errorf("record %s read: %v", name, err)
		}
	}
}

// REQ-C1.5: a recorder run around the core records nothing. Its file is set
// aside, no reader of the cache sees it, and the step still lacks its record.
func TestACopiedRecorderRecordsNothing(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	f.resolve(run, "pre-ci", command("lint"))
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	rc, out := f.body(write(run, "pre-ci", "lint", "passed", "--start", "2026-01-05T11:00:13Z")...)
	if rc != 0 {
		t.Fatalf("the body alone: exit %d: %s", rc, out)
	}
	if rc, out := f.body("new-run"); rc != 0 || strings.TrimSpace(out) != "000002" {
		t.Fatalf("the body's own run: exit %d: %s", rc, out)
	}
	rc, out = f.body(write("000002", "pre-ci", "lint", "passed", "--start", "2026-01-05T11:00:13Z")...)
	if rc != 0 {
		t.Fatalf("the body alone: exit %d: %s", rc, out)
	}
	if listed := f.must(StepRecord, "list"); strings.Contains(listed, "lint") {
		t.Errorf("a reader saw the copied recorder's record: %s", listed)
	}
	if _, err := os.Stat(filepath.Join(f.runDir(run), foreign+"001-step-pre-ci.rec")); err != nil {
		t.Errorf("the copied recorder's file was not set aside: %v", err)
	}
	if _, err := os.Stat(filepath.Join(f.wt, ".claude", "steps", foreign+"000002")); err != nil {
		t.Errorf("the copied recorder's run was not set aside: %v", err)
	}
	f.refused([]string{"lint", "pass under way"}, StepRecord, "write", "--completion", "--run", run, "--point", "pre-ci")
	// A stored record's file, edited or removed, is the store's again.
	path := f.must(StepRecord, write(run, "pre-ci", "lint", "passed")...)
	want, _ := os.ReadFile(path)
	if err := os.WriteFile(path, []byte("type\tstep\noutcome\tfailed\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	f.must(StepRecord, "list")
	if got, _ := os.ReadFile(path); !bytes.Equal(got, want) {
		t.Errorf("an edited record file stood: %s", got)
	}
}

// A record file or a run newer than the call is another call's, which may yet
// take it: reconcile leaves it, and sets aside only what was there before.
func TestReconcileLeavesWhatAnotherCallJustWrote(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	other := filepath.Join(f.wt, ".claude", "steps", "000007")
	if err := os.MkdirAll(other, 0o700); err != nil {
		t.Fatal(err)
	}
	files := map[string]time.Time{
		filepath.Join(f.runDir(run), "001-step-pre-ci.rec"): epoch.Add(-time.Hour),
		filepath.Join(f.runDir(run), "002-step-pre-ci.rec"): epoch.Add(time.Hour),
		filepath.Join(other, "001-step-pre-ci.rec"):         epoch.Add(time.Hour),
		other: epoch.Add(time.Hour),
		// Written in the tick the call began, on a coarse clock.
		filepath.Join(f.runDir(run), "003-step-pre-ci.rec"): epoch,
		// Dated past the reconcile itself: no call wrote it. A date past 2262
		// overflows the nanoseconds Chtimes sets and lands in the past.
		filepath.Join(f.runDir(run), "004-step-pre-ci.rec"): time.Date(2200, 1, 1, 0, 0, 0, 0, time.UTC),
	}
	for path, at := range files {
		if filepath.Ext(path) == ".rec" {
			if err := os.WriteFile(path, []byte("type\tstep\n"), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		if err := os.Chtimes(path, at, at); err != nil {
			t.Fatal(err)
		}
		if info, err := os.Lstat(path); err != nil || !info.ModTime().Equal(at) {
			t.Fatalf("%s is not dated %s: %v %v", path, at, info, err)
		}
	}
	c := &call{Recorder: f.rec, st: f.st, worktree: f.wt, since: epoch}
	if _, err := c.cacheRoot(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = c.dir.Close() }()
	if err := c.reconcile(t.Context()); err != nil {
		t.Fatal(err)
	}
	for path, kept := range map[string]bool{
		filepath.Join(f.runDir(run), foreign+"001-step-pre-ci.rec"): true,
		filepath.Join(f.runDir(run), "002-step-pre-ci.rec"):         true,
		filepath.Join(other, "001-step-pre-ci.rec"):                 true,
		filepath.Join(f.runDir(run), "003-step-pre-ci.rec"):         true,
		filepath.Join(f.runDir(run), foreign+"004-step-pre-ci.rec"): true,
	} {
		if _, err := os.Stat(path); (err == nil) != kept {
			t.Errorf("%s: %v", path, err)
		}
	}
}

// A run recorded before the machine decided keeps its records, and takes no
// more.
func TestTheMachineAdoptsTheCacheItFinds(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	run := f.must(StepRecord, "new-run")
	f.legacy(run, "pre-ci", "lint")
	path := filepath.Join(f.runDir(run), "001-step-pre-ci.rec")
	want, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	f.goLive()
	if listed := f.must(StepRecord, "list", "--run", run); !strings.Contains(listed, "lint") {
		t.Errorf("an adopted run's record is not listed: %s", listed)
	}
	if got, _ := os.ReadFile(path); !bytes.Equal(got, want) {
		t.Errorf("adoption changed a record")
	}
	if sr, err := f.st.StepRun(t.Context(), f.wt, run); err != nil || len(sr.Records) != 1 || !sr.Records[0].Unverified {
		t.Errorf("an adopted record is not marked unverified: %+v, %v", sr, err)
	}
	f.refused([]string{"before the machine decided"}, StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	f.refused([]string{"before the machine decided"}, StepRecord, "write", "--completion", "--run", run, "--point", "pre-ci")
	if next := f.must(StepRecord, "new-run"); next != "000002" {
		t.Errorf("the next run is %s", next)
	}
}

// Off, a caller may already leave its stamps to the core: a begin keeps the
// core's readings in the store, and the write that follows carries them.
func TestStampsLeftToTheCoreBeforeTheSwitchTurnsOn(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	run := f.must(StepRecord, "new-run")
	began, head := f.clk.Now(), f.git("rev-parse", "HEAD")
	f.refused([]string{"usage"}, StepRecord, "begin", "--run", run, "--point", "pre-ci")
	f.refused([]string{"no such run"}, StepRecord, "begin", "--run", "000009", "--point", "pre-ci", "--step", "lint")
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	f.clk.Advance(40 * time.Second)
	got := f.fields(f.must(StepRecord, write(run, "pre-ci", "lint", "passed")...))
	if got["start"] != began.Format(stamp) || got["end"] != began.Add(40*time.Second).Format(stamp) || got["head"] != head || got["end-head"] != head {
		t.Errorf("the record's stamps: %v", got)
	}
	// With no begin of the core's, the write is the body's own to refuse.
	if rc, _, errw := f.run(StepRecord, write(run, "pre-ci", "lint", "passed")...); rc != exitRefused || !strings.Contains(errw, "--start") {
		t.Errorf("a write with no begin: exit %d, %q", rc, errw)
	}
	skipped := f.fields(f.must(StepRecord, write(run, "pre-ci", "fmt", "skipped", "--skip-code", "not-applicable", "--skip-reason", "none here")...))
	if now := f.clk.Now().Format(stamp); skipped["start"] != now || skipped["end"] != now {
		t.Errorf("the skip's stamps: %v", skipped)
	}
	// The core keeps its begin reading in the store: a reading a caller leaves
	// beside the run is none, and the write is the body's own to refuse.
	if err := os.WriteFile(filepath.Join(f.runDir(run), "core-begin-pre-ci-vet"), fmt.Appendf(nil, "%d\t%s\n", epoch.UnixNano(), head), 0o600); err != nil {
		t.Fatal(err)
	}
	if rc, _, errw := f.run(StepRecord, write(run, "pre-ci", "vet", "passed")...); rc != exitRefused || !strings.Contains(errw, "--start") {
		t.Errorf("a write over a begin the caller left: exit %d, %q", rc, errw)
	}
	// With no store there is nowhere to keep a begin.
	f.rec.Store = func(context.Context) (*store.Store, error) { return nil, errors.New("no store") }
	if rc, _, errw := f.run(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "vet"); rc != exitFailed || !strings.Contains(errw, "no store it can read") {
		t.Errorf("a begin with no store: exit %d, %q", rc, errw)
	}
}

// A begin reading that cannot be cleared once the record is written costs
// a warning, not the record.
func TestABeginLeftUnclearedIsAWarning(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	run := f.must(StepRecord, "new-run")
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	f.rec.dropBegin = func(context.Context, string, string, string, string) error { return errors.New("store busy") }
	rc, _, errw := f.run(StepRecord, write(run, "pre-ci", "lint", "passed")...)
	if rc != exitOK || !strings.Contains(errw, "warning: the step's begin reading was not cleared: store busy") {
		t.Errorf("a begin left uncleared: exit %d, %q", rc, errw)
	}
	if _, err := os.Stat(filepath.Join(f.runDir(run), "001-step-pre-ci.rec")); err != nil {
		t.Errorf("the record was lost to the warning: %v", err)
	}
}

// A record the core cannot stamp after the body wrote it carries the start
// the body was handed, which is no reading: it is set aside, not left.
func TestARecordTheCoreCannotStampIsSetAside(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	run := f.must(StepRecord, "new-run")
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	f.rec.putFile = func(string, []byte) error { return errors.New("disk full") }
	if rc, _, errw := f.run(StepRecord, write(run, "pre-ci", "lint", "passed")...); rc != exitFailed || !strings.Contains(errw, "disk full") {
		t.Errorf("a write the core cannot stamp: exit %d, %q", rc, errw)
	}
	if _, err := os.Stat(filepath.Join(f.runDir(run), "001-step-pre-ci.rec")); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the unstamped record stands: %v", err)
	}
	if _, err := os.Stat(filepath.Join(f.runDir(run), foreign+"001-step-pre-ci.rec")); err != nil {
		t.Errorf("the unstamped record was not set aside: %v", err)
	}
}

// The body's check of a caller's start is passed by a start off its clock by
// more than its tolerance, off a whole minute both ways.
func TestTheStartHandedToTheBody(t *testing.T) {
	t.Parallel()
	for at, want := range map[string]string{"12:00:07": "11:58:30", "12:01:37": "11:59:56"} {
		now, err := time.Parse("2006-01-02 15:04:05", "2026-01-05 "+at)
		if err != nil {
			t.Fatal(err)
		}
		c := &call{Recorder: &Recorder{BodyClock: clock.NewFake(now)}}
		if got := c.passable(); got != "2026-01-05T"+want+"Z" {
			t.Errorf("at %s the body is handed %s, want %s", at, got, want)
		}
	}
}

// REQ-C1.2: the head the core stamps is the worktree's as git reads it there,
// whatever repository the caller's GIT_* variables point at.
func TestTheCoreReadsTheWorktreesOwnGit(t *testing.T) {
	t.Parallel()
	f, other := build(t, repoRoot(t)), build(t, repoRoot(t))
	other.commit("elsewhere")
	f.rec.Env = append(slices.Clone(f.env), "GIT_DIR="+filepath.Join(other.wt, ".git"), "GIT_WORK_TREE="+other.wt,
		"GIT_CONFIG_COUNT=1", "GIT_CONFIG_KEY_0=core.worktree", "GIT_CONFIG_VALUE_0="+other.wt)
	c := &call{Recorder: f.rec}
	if err := c.locate(t.Context()); err != nil || c.worktree != f.wt {
		t.Fatalf("located %q, %v; want %q", c.worktree, err, f.wt)
	}
	if head, err := c.head(t.Context()); err != nil || head != f.git("rev-parse", "HEAD") {
		t.Errorf("the core read head %q, %v; the worktree's is %q", head, err, f.git("rev-parse", "HEAD"))
	}
}

// A call works on the cache of the work tree it runs in, and on no cache
// reached through a link: --worktree may only name that work tree, and a
// linked .claude, steps or run directory is refused.
func TestACallWritesOnlyItsOwnWorktreesCache(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	other := build(t, repoRoot(t))
	f.refused([]string{"--worktree", "not the work tree"}, StepRecord, "--worktree", other.wt, "list")
	sub := filepath.Join(f.wt, "sub")
	if err := os.Mkdir(sub, 0o700); err != nil {
		t.Fatal(err)
	}
	f.rec.Dir = sub
	f.must(StepRecord, "--worktree", f.wt, "list")
	f.rec.Dir = f.wt

	away := filepath.Join(other.wt, "away")
	if err := os.MkdirAll(filepath.Join(away, "steps", run), 0o700); err != nil {
		t.Fatal(err)
	}
	cache := filepath.Join(f.wt, ".claude", "steps")
	for _, link := range []struct{ path, target string }{
		{filepath.Join(cache, run), filepath.Join(away, "steps", run)},
		{cache, filepath.Join(away, "steps")},
		{filepath.Join(f.wt, ".claude"), away},
	} {
		if err := os.RemoveAll(link.path); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(link.target, link.path); err != nil {
			t.Fatal(err)
		}
		rc, out, errw := f.run(StepRecord, "list", "--run", run)
		if rc == exitOK || !strings.Contains(errw, "link") {
			t.Errorf("a linked %s: exit %d, %q%q", link.path, rc, out, errw)
		}
	}
}

// Once the machine has decided in a worktree, a store or switch that cannot
// be read is a refusal there, never a fall back to the body: what the body
// wrote would be set aside at the next live call.
func TestAnUnreadableStoreAfterGoingLiveIsRefused(t *testing.T) {
	t.Parallel()
	f, _ := live(t)
	open := f.rec.Store
	f.rec.Store = func(context.Context) (*store.Store, error) { return nil, errors.New("no store") }
	if rc, out, errw := f.run(StepRecord, "new-run"); rc != exitFailed || out != "" || !strings.Contains(errw, "cannot be read") {
		t.Errorf("no store after going live: exit %d, %q, %q", rc, out, errw)
	}
	f.rec.Store = open
	f.rec.Switch = func(*store.Store) (*liveswitch.Mechanism, error) { return nil, errors.New("no mechanism") }
	if rc, out, errw := f.run(StepRecord, "new-run"); rc != exitFailed || out != "" || !strings.Contains(errw, "cannot be read") {
		t.Errorf("no switch after going live: exit %d, %q, %q", rc, out, errw)
	}
	// An executable that keeps no store at all is refused here too, and off
	// where the machine never decided.
	noStore := func(context.Context) (*store.Store, error) { return nil, fmt.Errorf("here: %w", ErrNoStore) }
	f.rec.Store = noStore
	if rc, out, errw := f.run(StepRecord, "new-run"); rc != exitFailed || out != "" || !strings.Contains(errw, "cannot be read") {
		t.Errorf("a build with no store after going live: exit %d, %q, %q", rc, out, errw)
	}
	// The mark is found from below the work tree's top.
	sub := filepath.Join(f.wt, "sub")
	if err := os.MkdirAll(sub, 0o700); err != nil {
		t.Fatal(err)
	}
	f.rec.Dir = sub
	if rc, out, errw := f.run(StepRecord, "new-run"); rc != exitFailed || out != "" || !strings.Contains(errw, "cannot be read") {
		t.Errorf("a build with no store, below the top: exit %d, %q, %q", rc, out, errw)
	}
	never := build(t, repoRoot(t))
	never.rec.Store = noStore
	if run := never.must(StepRecord, "new-run"); run == "" {
		t.Errorf("a build with no store did not hand the call to the body")
	}
}

func TestACallThatCannotBeAnswered(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	f.rec.Root = ""
	if rc, _, errw := f.run(StepRecord, "list"); rc != exitFailed || !strings.Contains(errw, "PLANWRIGHT_ROOT") {
		t.Errorf("no root: exit %d, %q", rc, errw)
	}
	f = build(t, repoRoot(t))
	f.goLive()
	f.rec.Dir = filepath.Dir(f.wt)
	f.refused([]string{"not inside a git work tree"}, StepRecord, "new-run")
	f.refused([]string{"not inside a git work tree"}, StepRecord, "--worktree", f.wt, "new-run")
	f.rec.Dir = f.wt
	f.refused([]string{"not a directory"}, StepRecord, "--worktree", filepath.Join(f.wt, "missing"), "new-run")
	// A store that cannot be opened leaves the switch unread: the body answers.
	f.rec.Store = func(context.Context) (*store.Store, error) { return nil, errors.New("no store") }
	if run := f.must(StepRecord, "new-run"); run != "000001" {
		t.Errorf("the body's run is %s", run)
	}
	f.rec.Store = func(ctx context.Context) (*store.Store, error) {
		return store.Open(ctx, store.Options{Dir: filepath.Join(filepath.Dir(f.wt), "other"), BusyTimeout: time.Second, Snapshots: 1, Clock: f.clk})
	}
	f.rec.Switch = func(*store.Store) (*liveswitch.Mechanism, error) { return nil, errors.New("no mechanism") }
	if run := f.must(StepRecord, "new-run"); run != "000002" {
		t.Errorf("the body's run is %s", run)
	}
}
