package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/tiers"
)

// tierDesk is a repository with its own settings, and a store only this test
// names; the settings resolve by this tree's own scripts.
type tierDesk struct {
	t             *testing.T
	dir, storeDir string
	clk           *clock.Fake
}

func newTierDesk(t *testing.T) *tierDesk {
	t.Helper()
	base := t.TempDir()
	d := &tierDesk{t: t, dir: filepath.Join(base, "repo"), storeDir: filepath.Join(base, "core"),
		clk: clock.NewFake(deskDay)}
	freshStore(t, d.storeDir, d.clk, 1)
	if out, err := exec.CommandContext(t.Context(), "git", "init", "-q", d.dir).CombinedOutput(); err != nil {
		t.Fatalf("git init: %v: %s", err, out)
	}
	t.Setenv("PLANWRIGHT_ROOT", repo(t))
	t.Setenv(storeOverride, d.storeDir)
	noSettingsVars(t)
	t.Chdir(d.dir)
	return d
}

// resolvedBy gives the desk an install whose settings resolver is text.
func (d *tierDesk) resolvedBy(text string) {
	d.t.Helper()
	scripts := filepath.Join(d.t.TempDir(), "scripts")
	if err := os.Mkdir(scripts, 0o700); err != nil {
		d.t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(scripts, "resolve-config-knob.sh"), []byte(text), 0o600); err != nil {
		d.t.Fatal(err)
	}
	d.t.Setenv("PLANWRIGHT_ROOT", filepath.Dir(scripts))
}

// unitResolver answers as the shipped settings do for unitTier's columns, in
// one short shell.
const unitResolver = "case \"$*\" in *allocation_model_*) echo opus ;; *allocation_effort_*) echo high ;; *allocation_command_*) echo execute-task ;; *) exit 5 ;; esac\n"

func (d *tierDesk) setting(file, text string) {
	d.t.Helper()
	if err := os.MkdirAll(filepath.Join(d.dir, ".claude"), 0o700); err != nil {
		d.t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(d.dir, ".claude", file), []byte(text), 0o600); err != nil {
		d.t.Fatal(err)
	}
}

func (d *tierDesk) run(args ...string) (rc int, stdout, stderr string) {
	d.t.Helper()
	var out, errw bytes.Buffer
	rc = run(d.t.Context(), append([]string{"tiers"}, args...), d.clk, &out, &errw)
	return rc, out.String(), errw.String()
}

func (d *tierDesk) sw(write *store.SwitchWrite) (seen int, differs string) {
	d.t.Helper()
	var said []string
	st, err := store.Open(d.t.Context(), store.Options{Dir: d.storeDir, BusyTimeout: time.Second, Snapshots: 1, Clock: d.clk})
	if err != nil {
		d.t.Fatal(err)
	}
	defer st.Close()
	err = st.UpdateSwitch(d.t.Context(), tiers.Slice.Name, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		if sw.Window != nil {
			for _, tl := range sw.Window.Tallies {
				seen += int(tl.Seen)
				said = append(said, tl.Differs)
			}
		}
		return write, nil
	})
	if err != nil {
		d.t.Fatal(err)
	}
	return seen, strings.Join(said, "")
}

func live() *store.SwitchWrite {
	return &store.SwitchWrite{State: store.SwitchOn, Version: "code " + tiers.Code}
}

const unitTier = "opus\thigh\texecute-task"

func TestATierIsPrintedFromTheSettingsInForce(t *testing.T) {
	d := newTierDesk(t)
	if rc, out, _ := d.run("select", "execution"); rc != exitOK || out != unitTier+"\n" {
		t.Errorf("as shipped: exit %d, %q", rc, out)
	}
	if rc, out, _ := d.run("kind", "worker", "polish"); rc != exitOK || out != "sonnet\thigh\n" {
		t.Errorf("a worker's polish: exit %d, %q", rc, out)
	}
	d.setting("planwright.local.yml", "allocation_effort_execution: extreme\n")
	if rc, out, errw := d.run("select", "execution"); rc != exitOK || out != unitTier+"\n" || !strings.Contains(errw, "allocation_effort_execution") {
		t.Errorf("a malformed personal value: exit %d, %q, %q", rc, out, errw)
	}
	d.setting("planwright.local.yml", "")
	d.setting("planwright.yml", "allocation_effort_execution: extreme\n")
	if rc, out, errw := d.run("select", "execution"); rc != 4 || out != "" || !strings.Contains(errw, "allocation_effort_execution") {
		t.Errorf("a malformed tracked value: exit %d, %q, %q", rc, out, errw)
	}
	for _, args := range [][]string{{}, {"choose"}, {"judge"}, {"judge", "--", "kind", "worker"}, {"judge", "--shell-exit", "x", "--", "list"}} {
		if rc, _, errw := d.run(args...); rc != exitUsage || !strings.Contains(errw, "usage") {
			t.Errorf("%q: exit %d, %q", args, rc, errw)
		}
	}
}

// core-rewrite REQ-H1.5: off, the script's answer stands and is compared.
func TestOffTheScriptsTierIsOnlyCompared(t *testing.T) {
	for _, tc := range []struct{ name, key, exit, out, differs string }{
		{"the same", "execution", "0", unitTier, ""},
		{"another effort", "execution", "0", "opus\tlow\texecute-task", "effort"},
		{"a refusal", "execution", "4", "", "model"},
		{"a key only the script knows", "new_key", "0", unitTier, "model"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newTierDesk(t)
			if tc.name != "the same" {
				d.resolvedBy(unitResolver)
			}
			if rc, out, errw := d.run("judge", "--shell-exit", tc.exit, "--shell-out", tc.out, "--", "select", tc.key); rc != exitOK || out != "switch\toff\n" {
				t.Errorf("exit %d, %q, %q", rc, out, errw)
			}
			if seen, differs := d.sw(nil); seen != 1 || differs != tc.differs {
				t.Errorf("saw %d, differing on %q", seen, differs)
			}
		})
	}
	// Both sides refusing alike is no difference.
	d := newTierDesk(t)
	d.setting("planwright.yml", "allocation_effort_execution: extreme\n")
	d.run("judge", "--shell-exit", "4", "--shell-out", "", "--", "select", "execution")
	if seen, differs := d.sw(nil); seen != 1 || differs != "" {
		t.Errorf("both refuse: saw %d, differing on %q", seen, differs)
	}
	// Nor is a broken install both sides meet.
	d = newTierDesk(t)
	d.resolvedBy("exit 5\n")
	d.run("judge", "--shell-exit", "5", "--shell-out", "", "--", "select", "execution")
	if seen, differs := d.sw(nil); seen != 1 || differs != "" {
		t.Errorf("both broken: saw %d, differing on %q", seen, differs)
	}
}

// A script that died, or that ended well and named no whole tier, gave no
// answer: off, it is counted apart, and live, the core's answer still decides.
func TestAScriptWithNoAnswerIsNotCompared(t *testing.T) {
	for _, tc := range []struct{ name, exit, out string }{
		{"killed", "137", ""},
		{"failed", "1", ""},
		{"its shell could not run it", "2", ""},
		{"nothing printed", "0", ""},
		{"a column empty", "0", "opus\t\texecute-task"},
		{"a later line's column empty", "0", unitTier + "\nsonnet\t\torchestrate"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newTierDesk(t)
			d.resolvedBy(unitResolver)
			judge := []string{"judge", "--shell-exit", tc.exit, "--shell-out", tc.out, "--", "select", "execution"}
			if rc, out, errw := d.run(judge...); rc != exitOK || out != "switch\toff\n" {
				t.Errorf("off: exit %d, %q, %q", rc, out, errw)
			}
			if got := leftOut(t, d.storeDir, d.clk, tiers.Slice.Name); got != "not compared, "+scriptSilent+": 1" {
				t.Errorf("the trial left out %q", got)
			}
			if seen, differs := d.sw(live()); seen != 1 || differs != "" {
				t.Errorf("the trial saw %d, differing on %q", seen, differs)
			}
			if rc, out, errw := d.run(judge...); rc != exitOK || out != "switch\tlive\nout\t"+unitTier+"\nexit\t0\n" {
				t.Errorf("live: exit %d, %q, %q", rc, out, errw)
			}
		})
	}
}

func TestLiveTheCoresTierIsTheAnswer(t *testing.T) {
	d := newTierDesk(t)
	d.sw(live())
	judge := []string{"judge", "--shell-exit", "0", "--shell-out", "haiku\tlow\tdrain", "--", "select", "execution"}
	if rc, out, _ := d.run(judge...); rc != exitOK || out != "switch\tlive\nout\t"+unitTier+"\nexit\t0\n" {
		t.Errorf("exit %d, %q", rc, out)
	}
	d.setting("planwright.yml", "allocation_effort_execution: extreme\n")
	if rc, out, _ := d.run(judge...); rc != exitOK || !strings.HasPrefix(out, "switch\tlive\nerr\t") || !strings.HasSuffix(out, "\nexit\t4\n") || strings.Contains(out, "out\t") {
		t.Errorf("a refusal: exit %d, %q", rc, out)
	}
	d.sw(&store.SwitchWrite{State: store.SwitchOn, Version: "code of another build"})
	if rc, out, _ := d.run(judge...); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("turned for another build: exit %d, %q", rc, out)
	}
	t.Setenv(storeOverride, "")
	if rc, out, errw := d.run(judge...); rc != exitFailed || out != "" || errw == "" {
		t.Errorf("no store: exit %d, %q, %q", rc, out, errw)
	}
}

func TestAThrownKillSwitchGivesTheTierBack(t *testing.T) {
	d := newTierDesk(t)
	shipped := os.Getenv("PLANWRIGHT_ROOT")
	d.resolvedBy(unitResolver)
	d.sw(live())
	judge := []string{"judge", "--shell-exit", "0", "--shell-out", "haiku\tlow\texecute-task", "--", "select", "execution"}
	if rc, out, errw := d.run(judge...); rc != exitOK || out != "switch\tlive\nout\t"+unitTier+"\nexit\t0\n" {
		t.Errorf("live: exit %d, %q, %q", rc, out, errw)
	}
	approve(t, d.storeDir, "rec-1", store.ActKillSwitch)
	if rc, out, errw := killSwitch(t, "throw", "--store", d.storeDir, "--root", shipped, "--approval", "rec-1", "--commit", "c0ffee"); rc != exitOK {
		t.Fatalf("throwing it: exit %d, %q, %q", rc, out, errw)
	}
	if rc, out, errw := d.run(judge...); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("thrown: exit %d, %q, %q", rc, out, errw)
	}
}

// A settings resolver that died, or that ended on the exit of something it ran
// that died, gives the core no answer, so the script's stands.
func TestAResolverThatDiedIsNoAnswer(t *testing.T) {
	for _, tc := range []struct{ name, resolver, says string }{
		{"killed", "kill -9 $$\n", "killed"},
		{"its reader killed", "exit 137\n", "exit status 137"},
		{"its shell could not run it", "exit 2\n", "exit status 2"},
		{"it named no value", "exit 0\n", "a column is empty"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newTierDesk(t)
			d.resolvedBy(tc.resolver)
			if rc, out, errw := d.run("select", "execution"); rc == exitOK || out != "" || !strings.Contains(errw, tc.says) {
				t.Errorf("asked for the tier itself: exit %d, %q, %q", rc, out, errw)
			}
			for _, what := range []string{"off", "live"} {
				prints := "switch\toff\n"
				if what == "live" {
					d.sw(live())
					prints = ""
				}
				if rc, out, errw := d.run("judge", "--shell-exit", "0", "--shell-out", unitTier, "--", "select", "execution"); rc != exitFailed || out != prints || !strings.Contains(errw, tc.says) {
					t.Errorf("%s: exit %d, %q, %q", what, rc, out, errw)
				}
				if got := leftOut(t, d.storeDir, d.clk, tiers.Slice.Name); got != "not compared, "+coreSilent+": 1" {
					t.Errorf("%s: the trial left out %q", what, got)
				}
				if seen, differs := d.sw(nil); seen != 1 || differs != "" {
					t.Errorf("%s: the trial saw %d, differing on %q", what, seen, differs)
				}
			}
		})
	}
}

// A resolver still running at the comparison's deadline is ended, and the call
// counted apart.
func TestATierThatTookTooLongIsCountedApart(t *testing.T) {
	for _, tc := range []struct {
		name, slow string
		rc         int
	}{
		{"the settings", "resolve-config-knob.sh", exitFailed},
		{"the repository", "resolve-root.sh", exitOK},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newTierDesk(t)
			begun := filepath.Join(t.TempDir(), "begun")
			if err := syscall.Mkfifo(begun, 0o600); err != nil {
				t.Fatal(err)
			}
			d.resolvedBy(unitResolver)
			// It says that it runs, then waits on a pipe nobody writes to.
			waits := "echo x >'" + begun + "'\nread -r never <'" + begun + "'\n"
			if err := os.WriteFile(filepath.Join(os.Getenv("PLANWRIGHT_ROOT"), "scripts", tc.slow), []byte(waits), 0o600); err != nil {
				t.Fatal(err)
			}
			t.Setenv("PLANWRIGHT_REPO_ROOT", d.dir)
			told := make(chan error, 1)
			go func() {
				_, err := os.ReadFile(begun)
				d.clk.Advance(tiersDeadline)
				told <- err
			}()
			rc, out, errw := d.run("judge", "--shell-exit", "0", "--shell-out", unitTier, "--", "select", "execution")
			if rc != tc.rc || out != "switch\toff\n" || (errw == "") != (tc.rc == exitOK) {
				t.Errorf("exit %d, %q, %q", rc, out, errw)
			}
			if got := leftOut(t, d.storeDir, d.clk, tiers.Slice.Name); got != "not compared, "+timeUp+": 1" {
				t.Errorf("the trial left out %q", got)
			}
			// A resolver that never ran would leave this waiting for good.
			if t.Failed() {
				return
			}
			if err := <-told; err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestASilentSideIsNamedBeforeTheSettings(t *testing.T) {
	for _, tc := range []struct{ name, resolver, shell, why string }{
		{"the core", "exit 137\n", unitTier, coreSilent},
		{"the script", unitResolver, "", scriptSilent},
		{"neither", unitResolver, unitTier, settingsNamed},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newTierDesk(t)
			d.resolvedBy(tc.resolver)
			t.Setenv("PLANWRIGHT_ADOPTER_OVERLAY", t.TempDir())
			_, out, errw := d.run("judge", "--shell-exit", "0", "--shell-out", tc.shell, "--", "select", "execution")
			if got := leftOut(t, d.storeDir, d.clk, tiers.Slice.Name); out != "switch\toff\n" || got != "not compared, "+tc.why+": 1" {
				t.Errorf("%q, %q, the trial left out %q", out, errw, got)
			}
		})
	}
}

// closing is an output that says when it is closed.
type closing struct {
	bytes.Buffer
	closed func() error
}

func (c *closing) Close() error { return c.closed() }

// core-rewrite REQ-H1.5: the launch behind a call reads its output to the end,
// so that comes before the comparison.
func TestOffTheAnswerIsOverBeforeTheComparison(t *testing.T) {
	d := newTierDesk(t)
	d.resolvedBy(unitResolver)
	early := -1
	out := &closing{closed: func() error { early, _ = d.sw(nil); return nil }}
	var errw bytes.Buffer
	rc := run(t.Context(), []string{"tiers", "judge", "--shell-exit", "0", "--shell-out", unitTier, "--", "select", "execution"}, d.clk, out, &errw)
	if late, _ := d.sw(nil); rc != exitOK || out.String() != "switch\toff\n" || early != 0 || late != 1 {
		t.Errorf("exit %d, %q, %q, saw %d when closed and %d after", rc, out.String(), errw.String(), early, late)
	}
}

func TestATierIsAnsweredWithinItsTime(t *testing.T) {
	d := newTierDesk(t)
	d.sw(live())
	was := tiersDeadline
	tiersDeadline = 0
	t.Cleanup(func() { tiersDeadline = was })
	for _, args := range [][]string{{"select", "execution"}, {"judge", "--shell-exit", "0", "--shell-out", unitTier, "--", "select", "execution"}} {
		if rc, out, errw := d.run(args...); rc != exitFailed || out != "" || errw == "" {
			t.Errorf("%q: exit %d, %q, %q", args, rc, out, errw)
		}
	}
}

// core-rewrite REQ-H1.5: no window, and one that saw a difference, turn
// nothing on.
func TestTheTiersStayOffWithoutACleanWindow(t *testing.T) {
	old := mustAllowCheck
	mustAllowCheck = func(_ string, routine *policy.Policy) (string, error) { return routine.Digest, nil }
	t.Cleanup(func() { mustAllowCheck = old })
	for what, shell := range map[string]string{"no window": "", "a difference": "opus\tlow\texecute-task"} {
		t.Run(what, func(t *testing.T) {
			d := newTierDesk(t)
			shipped := os.Getenv("PLANWRIGHT_ROOT")
			d.resolvedBy(unitResolver)
			judge := []string{"judge", "--shell-exit", "0", "--shell-out", shell, "--", "select", "execution"}
			if shell != "" {
				d.run(judge...)
			}
			d.clk.Advance(100 * 24 * time.Hour)
			d.sw(nil)
			if rc, out, errw := liveSwitch(t.Context(), t, d.clk, "evaluate", tiers.Slice.Name, "--store", d.storeDir, "--root", shipped); !strings.Contains(out, tiers.Slice.Name+": no change") {
				t.Errorf("evaluated: exit %d, %q, %q", rc, out, errw)
			}
			if rc, out, _ := d.run(judge...); rc != exitOK || out != "switch\toff\n" {
				t.Errorf("exit %d, %q", rc, out)
			}
		})
	}
}

func TestATierWithSettingsFilesOfItsOwnIsNotCompared(t *testing.T) {
	d := newTierDesk(t)
	t.Setenv("PLANWRIGHT_ADOPTER_OVERLAY", t.TempDir())
	if rc, out, errw := d.run("judge", "--shell-exit", "0", "--shell-out", "haiku\tlow\texecute-task", "--", "select", "execution"); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if seen, differs := d.sw(nil); seen != 1 || differs != "" {
		t.Errorf("saw %d, differing on %q", seen, differs)
	}
	if rc, out, errw := liveSwitch(t.Context(), t, d.clk, "report", tiers.Slice.Name, "--store", d.storeDir, "--root", os.Getenv("PLANWRIGHT_ROOT")); rc != exitOK ||
		!strings.Contains(out, "uncounted (not compared, "+settingsNamed+" 1)") {
		t.Errorf("reported: exit %d, %q, %q", rc, out, errw)
	}
}

// A dispatch names the repository it is for. The core answers for the one it
// runs in, so only a call that names that one is compared.
func TestATierForAnotherRepositoryIsNotCompared(t *testing.T) {
	d := newTierDesk(t)
	other := filepath.Join(t.TempDir(), "other")
	if out, err := exec.CommandContext(t.Context(), "git", "init", "-q", other).CombinedOutput(); err != nil {
		t.Fatalf("git init: %v: %s", err, out)
	}
	judge := []string{"judge", "--shell-exit", "0", "--shell-out", "haiku\tlow\texecute-task", "--", "select", "execution"}
	t.Setenv("PLANWRIGHT_REPO_ROOT", other)
	if rc, out, errw := d.run(judge...); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if seen, differs := d.sw(nil); seen != 1 || differs != "" {
		t.Errorf("another repository: saw %d, differing on %q", seen, differs)
	}
	if got := leftOut(t, d.storeDir, d.clk, tiers.Slice.Name); got != "not compared, "+repositoryNamed+": 1" {
		t.Errorf("another repository: left out %q", got)
	}
	t.Setenv("PLANWRIGHT_REPO_ROOT", d.dir)
	d.run(judge...)
	if seen, differs := d.sw(nil); seen != 2 || differs != "model" {
		t.Errorf("its own repository: saw %d, differing on %q", seen, differs)
	}
}
