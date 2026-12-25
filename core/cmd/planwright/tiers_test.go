package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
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
		clk: clock.NewFake(time.Date(2026, 12, 24, 12, 0, 0, 0, time.UTC))}
	if out, err := exec.CommandContext(t.Context(), "git", "init", "-q", d.dir).CombinedOutput(); err != nil {
		t.Fatalf("git init: %v: %s", err, out)
	}
	t.Setenv("PLANWRIGHT_ROOT", repo(t))
	t.Setenv(storeOverride, d.storeDir)
	noSettingsVars(t)
	t.Chdir(d.dir)
	return d
}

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
	for _, tc := range []struct{ name, exit, out, differs string }{
		{"the same", "0", unitTier, ""},
		{"another effort", "0", "opus\tlow\texecute-task", "effort"},
		{"a refusal", "4", "", "model"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newTierDesk(t)
			if rc, out, errw := d.run("judge", "--shell-exit", tc.exit, "--shell-out", tc.out, "--", "select", "execution"); rc != exitOK || out != "switch\toff\n" {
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
	// A key only the script knows is one: the core's refusal is an answer.
	d = newTierDesk(t)
	d.run("judge", "--shell-exit", "0", "--shell-out", unitTier, "--", "select", "new_key")
	if seen, differs := d.sw(nil); seen != 1 || differs != "model" {
		t.Errorf("only the core refuses: saw %d, differing on %q", seen, differs)
	}
	// Nor is a broken install both sides meet.
	d = newTierDesk(t)
	root := t.TempDir()
	if err := os.Mkdir(filepath.Join(root, "scripts"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "scripts", "resolve-config-knob.sh"), []byte("exit 5\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PLANWRIGHT_ROOT", root)
	d.run("judge", "--shell-exit", "5", "--shell-out", "", "--", "select", "execution")
	if seen, differs := d.sw(nil); seen != 1 || differs != "" {
		t.Errorf("both broken: saw %d, differing on %q", seen, differs)
	}
}

// A script that died, or that ended well and named no whole tier, gave no
// answer: off, nothing is compared, and live, the core's answer still decides.
func TestAScriptWithNoAnswerIsNotCompared(t *testing.T) {
	for _, tc := range []struct{ name, exit, out string }{
		{"killed", "137", ""},
		{"failed", "1", ""},
		{"its shell could not run it", "2", ""},
		{"nothing printed", "0", ""},
		{"a column empty", "0", "opus\t\texecute-task"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newTierDesk(t)
			judge := []string{"judge", "--shell-exit", tc.exit, "--shell-out", tc.out, "--", "select", "execution"}
			if rc, out, errw := d.run(judge...); rc != exitOK || out != "switch\toff\n" {
				t.Errorf("off: exit %d, %q, %q", rc, out, errw)
			}
			if seen, differs := d.sw(live()); seen != 0 || differs != "" {
				t.Errorf("the trial counted %d, differing on %q", seen, differs)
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

// A settings resolver that died, or that ended on the exit of something it ran
// that died, gives the core no answer, so the script's stands.
func TestAResolverThatDiedIsNoAnswer(t *testing.T) {
	for _, tc := range []struct{ name, resolver, says string }{
		{"killed", "kill -9 $$\n", "killed"},
		{"its reader killed", "exit 137\n", "exit status 137"},
		{"its shell could not run it", "exit 2\n", "exit status 2"},
		{"it named no value", "exit 0\n", "no answer"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := newTierDesk(t)
			root := t.TempDir()
			if err := os.Mkdir(filepath.Join(root, "scripts"), 0o700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(root, "scripts", "resolve-config-knob.sh"), []byte(tc.resolver), 0o600); err != nil {
				t.Fatal(err)
			}
			t.Setenv("PLANWRIGHT_ROOT", root)
			for _, what := range []string{"off", "live"} {
				if what == "live" {
					d.sw(live())
				}
				if rc, out, errw := d.run("judge", "--shell-exit", "0", "--shell-out", unitTier, "--", "select", "execution"); rc != exitFailed || out != "" || !strings.Contains(errw, tc.says) {
					t.Errorf("%s: exit %d, %q, %q", what, rc, out, errw)
				}
				if seen, differs := d.sw(nil); seen != 0 || differs != "" {
					t.Errorf("%s: the trial counted %d, differing on %q", what, seen, differs)
				}
			}
		})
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
			judge := []string{"judge", "--shell-exit", "0", "--shell-out", shell, "--", "select", "execution"}
			if shell != "" {
				d.run(judge...)
			}
			d.clk.Advance(100 * 24 * time.Hour)
			d.sw(nil)
			if rc, out, errw := liveSwitch(t.Context(), t, d.clk, "evaluate", tiers.Slice.Name, "--store", d.storeDir, "--root", os.Getenv("PLANWRIGHT_ROOT")); !strings.Contains(out, tiers.Slice.Name+": no change") {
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
