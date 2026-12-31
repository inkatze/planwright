package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/admission"
	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/store"
)

const launchName = "mc-alpha-worker-0123456789"

// launchDesk is an install whose scripts answer from files, a fleet home
// with a registry, a program of one repository, and a store only this test
// names.
type launchDesk struct {
	t                       *testing.T
	root, fleet, repo, said string
	storeDir                string
	clk                     *clock.Fake
	pulls                   *launchForge
}

// launchForge is a forge holding open pull requests, each with one check.
type launchForge struct {
	pullFixture
	open []forge.OpenPull
	fail bool
	// short is why a pull request's state is not whole, if it is not.
	short string
}

func (f *launchForge) State(ctx context.Context, repo, n string) (forge.State, error) {
	st, err := f.pullFixture.State(ctx, repo, n)
	if f.short != "" {
		st.Whole, st.Why = false, f.short
	}
	return st, err
}

func (f *launchForge) OpenPulls(context.Context, string) ([]forge.OpenPull, error) {
	if f.fail {
		return nil, errors.New("the forge is down")
	}
	return f.open, nil
}

func (d *launchDesk) write(path, text string) {
	d.t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		d.t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
		d.t.Fatal(err)
	}
}

func (d *launchDesk) script(name, body string) {
	d.t.Helper()
	d.write(filepath.Join(d.root, "scripts", name), body+"\n")
}

func (d *launchDesk) setting(key, v string) {
	d.t.Helper()
	d.write(filepath.Join(d.root, "settings", key), v+"\n")
}

func (d *launchDesk) session(name string, fields ...string) {
	d.t.Helper()
	d.write(filepath.Join(d.fleet, "mission-control", "sessions", name), strings.Join(fields, "\n")+"\n")
}

// deskDay is when a desk's clock starts.
var deskDay = time.Date(2026, 12, 24, 12, 0, 0, 0, time.UTC)

func newLaunchDesk(t *testing.T) *launchDesk {
	t.Helper()
	base := t.TempDir()
	d := &launchDesk{t: t, root: filepath.Join(base, "root"), fleet: filepath.Join(base, "fleet"), repo: filepath.Join(base, "alpha"),
		said: filepath.Join(base, "events"), storeDir: filepath.Join(base, "core"),
		clk: clock.NewFake(deskDay), pulls: &launchForge{}}
	freshStore(t, d.storeDir, d.clk, 1)
	for _, args := range [][]string{{"init", "-q", d.repo}, {"-C", d.repo, "remote", "add", "origin", "git@github.com:acme/widgets.git"}} {
		if out, err := exec.CommandContext(t.Context(), "git", args...).CombinedOutput(); err != nil {
			t.Fatalf("git %q: %v: %s", args, err, out)
		}
	}
	d.script("mc-usage.sh", "echo clear; exit 1")
	d.script("mc-program.sh", `[ "$*" = "get alpha repositories" ] || exit 3; printf '%s\n' "`+d.repo+`"`)
	d.script("mc-event.sh", `printf '%s\n' "$*" >>"`+d.said+`"`)
	d.script("resolve-config-knob.sh", `while [ "$1" != --key ]; do shift; done; cat "`+d.root+`/settings/$2"`)
	d.setting(admission.BoundKey, "2")
	d.setting(admission.LandingKey, "1")
	d.setting("operator_facing_paths", "")
	d.setting("hosted_review_checks", "")
	d.setting("ready_base_state_checks", "")
	if err := os.MkdirAll(filepath.Join(d.fleet, "mission-control", "sessions"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PLANWRIGHT_ROOT", d.root)
	t.Setenv(storeOverride, d.storeDir)
	noSettingsVars(t)
	was := launchForgeOf
	launchForgeOf = func() landingForge { return d.pulls }
	t.Cleanup(func() { launchForgeOf = was })
	return d
}

func (d *launchDesk) run(args ...string) (rc int, stdout, stderr string) {
	d.t.Helper()
	var out, errw bytes.Buffer
	args = append(append([]string{"launch-check"}, args...), "--program", "alpha", "--fleet", d.fleet)
	rc = run(d.t.Context(), args, d.clk, &out, &errw)
	return rc, out.String(), errw.String()
}

func (d *launchDesk) launch(verb string, more ...string) (rc int, stdout, stderr string) {
	d.t.Helper()
	return d.run(append([]string{verb, "--name", launchName, "--kind", "worker", "--launched", "100", "--seq", "5"}, more...)...)
}

func (d *launchDesk) events() string {
	d.t.Helper()
	b, err := os.ReadFile(d.said)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		d.t.Fatal(err)
	}
	return string(b)
}

func (d *launchDesk) withStore(do func(*store.Store) error) {
	d.t.Helper()
	st, err := store.Open(d.t.Context(), store.Options{Dir: d.storeDir, BusyTimeout: time.Second, Snapshots: 1, Clock: d.clk})
	if err != nil {
		d.t.Fatal(err)
	}
	defer st.Close()
	if err := do(st); err != nil {
		d.t.Fatal(err)
	}
}

func (d *launchDesk) turn(state string) {
	d.t.Helper()
	d.withStore(func(st *store.Store) error {
		return st.UpdateSwitch(d.t.Context(), admission.Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
			return &store.SwitchWrite{State: state, Version: "code " + admission.Code}, nil
		})
	})
}

func (d *launchDesk) shadow() (seen int, differs string) {
	d.t.Helper()
	var said []string
	d.withStore(func(st *store.Store) error {
		return st.UpdateSwitch(d.t.Context(), admission.Slice.Name, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
			if sw.Window != nil {
				for _, tl := range sw.Window.Tallies {
					seen += int(tl.Seen)
					said = append(said, tl.Differs)
				}
			}
			return nil, nil
		})
	})
	return seen, strings.Join(said, "")
}

// leftOut is what a slice's open window left uncounted, each reason with its
// count.
func leftOut(t *testing.T, storeDir string, clk clock.Clock, slice string) string {
	t.Helper()
	st, err := store.Open(t.Context(), store.Options{Dir: storeDir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	var said []string
	var unchanged *store.SwitchWrite
	err = st.UpdateSwitch(t.Context(), slice, nil, func(sw store.Switch, _ time.Time) (*store.SwitchWrite, error) {
		if sw.Window != nil {
			for _, tl := range sw.Window.Tallies {
				if tl.Uncounted != "" {
					said = append(said, fmt.Sprintf("%s: %d", tl.Uncounted, tl.Seen))
				}
			}
		}
		return unchanged, nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return strings.Join(said, ", ")
}

func openUnit() forge.OpenPull {
	return forge.OpenPull{Number: "7", Open: true, Head: branch12, HeadRepo: "acme/widgets", BaseRepo: "acme/widgets"}
}

func (d *launchDesk) busy() {
	d.session("mc-alpha-a", "format\t1", "program\talpha", "kind\tworker", "launched\t90", "seq\t1")
	d.session("mc-beta-b", "format\t1", "program\tbeta", "kind\tworker", "launched\t90", "seq\t2")
}

func TestALaunchCheckCallIsChecked(t *testing.T) {
	d := newLaunchDesk(t)
	for _, args := range [][]string{
		{"launch-check"},
		{"launch-check", "start", "--program", "alpha", "--fleet", d.fleet},
		{"launch-check", "deciding", "--program", "Alpha/..", "--fleet", d.fleet},
		{"launch-check", "deciding", "--program", "alpha", "--fleet", ""},
		{"launch-check", "admit", "--program", "alpha", "--fleet", d.fleet, "--kind", "worker"},
		{"launch-check", "admit", "--program", "alpha", "--fleet", d.fleet, "--kind", "worker", "--name", "x y"},
		{"launch-check", "admit", "--program", "alpha", "--fleet", d.fleet, "--kind", "helper", "--name", launchName},
		{"launch-check", "admit", "--program", "alpha", "--fleet", d.fleet, "--kind", "worker", "--name", launchName, "--pr", "07"},
		{"launch-check", "observe", "--program", "alpha", "--fleet", d.fleet, "--kind", "worker", "--name", launchName, "--reading", "landing=held"},
		{"launch-check", "observe", "--program", "alpha", "--fleet", d.fleet, "--kind", "worker", "--name", launchName, "--reading", "usage=fine"},
	} {
		var out, errw bytes.Buffer
		if rc := run(t.Context(), args, d.clk, &out, &errw); rc != exitUsage || !strings.Contains(errw.String(), "usage") {
			t.Errorf("%q: exit %d, %q", args, rc, errw.String())
		}
	}
}

// core-rewrite REQ-G1.16: held by the bound and by landing, one refusal.
func TestALaunchHeldTwiceIsRefusedOnce(t *testing.T) {
	d := newLaunchDesk(t)
	d.busy()
	d.pulls.open = []forge.OpenPull{openUnit()}
	rc, out, errw := d.launch("admit")
	if rc != exitHeld || strings.Count(out, "\n") != 1 || !strings.HasPrefix(out, "refused\t") {
		t.Fatalf("exit %d, %q, %q", rc, out, errw)
	}
	for _, want := range []string{"host-wide bound of 2", "acme/widgets#7", "landing hold of 1"} {
		if !strings.Contains(out, want) {
			t.Errorf("no %q in %q", want, out)
		}
	}
	if d.events() != "" {
		t.Errorf("events for a launch only held: %s", d.events())
	}
	if rc, out, _ := d.launch("admit", "--pr", "7"); rc != exitHeld || strings.Contains(out, "landing") {
		t.Errorf("onto the pull request: exit %d, %q", rc, out)
	}
	d.setting(admission.BoundKey, "off")
	for _, onto := range [][]string{{"--pr", "7"}, {"--branch", branch12, "--dir", d.repo}} {
		if rc, out, errw := d.launch("admit", onto...); rc != exitOK || out != "admitted\n" {
			t.Errorf("onto the pull request by %q: exit %d, %q, %q", onto, rc, out, errw)
		}
	}
}

func TestAnOperatorAskedLaunchIsRecordedFirst(t *testing.T) {
	d := newLaunchDesk(t)
	d.busy()
	d.pulls.open = []forge.OpenPull{openUnit()}
	d.script("mc-usage.sh", `printf 'held\tweekly\t95\t1790000000\n'`)
	rc, out, errw := d.launch("admit", "--operator-asked")
	if rc != exitOK || out != "admitted\n" {
		t.Fatalf("exit %d, %q, %q", rc, out, errw)
	}
	for i, line := range strings.Split(strings.TrimSpace(d.events()), "\n") {
		want := "emit --program alpha -- " + []string{"usage-bypass", "host-cap-bypass", "landing-bypass"}[i] + " " + launchName + " "
		if !strings.HasPrefix(line, want) {
			t.Errorf("event %d is %q, want %q", i, line, want)
		}
	}
	d.script("mc-event.sh", "exit 1")
	if rc, out, _ := d.launch("admit", "--operator-asked"); rc != exitHeld || !strings.Contains(out, "could not be recorded") {
		t.Errorf("a pass that cannot be recorded: exit %d, %q", rc, out)
	}
}

// core-rewrite REQ-A1.3.
func TestAnUnreadableInputHoldsTheLaunchAndIsRaised(t *testing.T) {
	for what, tc := range map[string]struct {
		input string
		spoil func(*launchDesk)
	}{
		"the usage hold":      {"usage", func(d *launchDesk) { d.script("mc-usage.sh", "exit 1") }},
		"the bound's setting": {"bound", func(d *launchDesk) { d.setting(admission.BoundKey, "many") }},
		"a session":           {"bound", func(d *launchDesk) { d.session("mc-beta-torn", "") }},
		"the forge":           {"landing", func(d *launchDesk) { d.pulls.fail = true }},
		"the program":         {"landing", func(d *launchDesk) { d.script("mc-program.sh", "exit 1") }},
		"the store":           {"landing", func(*launchDesk) { t.Setenv(storeOverride, "") }},
		"a remote elsewhere": {"landing", func(d *launchDesk) {
			if err := exec.CommandContext(t.Context(), "git", "-C", d.repo, "remote", "set-url", "origin", "https://example.com/a/b").Run(); err != nil {
				t.Fatal(err)
			}
		}},
		"a repository that lost its git directory": {"landing", func(d *launchDesk) {
			if err := os.RemoveAll(filepath.Join(d.repo, ".git")); err != nil {
				t.Fatal(err)
			}
		}},
	} {
		for _, asked := range []string{"--operator-asked=false", "--operator-asked"} {
			d := newLaunchDesk(t)
			d.pulls.open = []forge.OpenPull{openUnit()}
			tc.spoil(d)
			rc, out, _ := d.launch("admit", asked)
			if rc != exitHeld || !strings.Contains(out, tc.input+" could not be read") {
				t.Errorf("%s, %s: exit %d, %q", what, asked, rc, out)
			}
			if want := "emit --program alpha -- launch-input-unreadable " + launchName + " " + tc.input; !strings.Contains(d.events(), want) {
				t.Errorf("%s, %s: raised %q", what, asked, d.events())
			}
		}
	}
}

// A launch onto its own pull request opens no new one, whichever of the
// program's repositories cannot be named.
func TestALaunchOntoItsOwnPullPassesAnUnnamedRepository(t *testing.T) {
	d := newLaunchDesk(t)
	d.pulls.open = []forge.OpenPull{openUnit()}
	gone := filepath.Join(d.root, "gone")
	for _, dirs := range []string{d.repo + `" "` + gone, gone + `" "` + d.repo} {
		d.script("mc-program.sh", `printf '%s\n' "`+dirs+`"`)
		if rc, out, errw := d.launch("admit", "--branch", branch12, "--dir", d.repo); rc != exitOK || out != "admitted\n" {
			t.Errorf("onto its own: exit %d, %q, %q", rc, out, errw)
		}
		if rc, out, _ := d.launch("admit"); rc != exitHeld || !strings.Contains(out, "landing could not be read") {
			t.Errorf("onto none: exit %d, %q", rc, out)
		}
	}
}

// A program repository with no origin has no pull requests to count.
func TestARepositoryWithNoRemoteHoldsNothing(t *testing.T) {
	d := newLaunchDesk(t)
	d.pulls.fail = true
	if err := exec.CommandContext(t.Context(), "git", "-C", d.repo, "remote", "remove", "origin").Run(); err != nil {
		t.Fatal(err)
	}
	if rc, out, errw := d.launch("admit"); rc != exitOK {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
}

// REQ-C1.6: the landing hold asks the one readiness computation, over a state
// the forge gave whole.
func TestTheLandingHoldCountsNoReadyPullRequest(t *testing.T) {
	d := newLaunchDesk(t)
	d.pulls.open = []forge.OpenPull{openUnit()}
	d.withStore(func(st *store.Store) error {
		if err := st.PutSession(t.Context(), call.Session{ID: "w", Type: call.HeadlessWorker, Program: "alpha", Worktree: d.repo, Repo: "acme/widgets", Branch: branch12}); err != nil {
			return err
		}
		if err := st.OpenStepRun(t.Context(), store.StepUnit{Worktree: d.repo, Branch: branch12, Kind: "task"}, "000001", store.StepLive); err != nil {
			return err
		}
		return st.UpdateStepRun(t.Context(), d.repo, "000001", func(r *store.StepRun) error {
			r.Records = []store.StepRecord{{Seq: 1, Name: "001-done-convergence.rec", Point: "convergence",
				Body: []byte("type\tcompletion\npoint\tconvergence\nhead\t" + readyHead + "\n")}}
			return nil
		})
	})
	if rc, out, errw := d.launch("admit"); rc != exitOK || out != "admitted\n" {
		t.Errorf("a ready pull request: exit %d, %q, %q", rc, out, errw)
	}
	d.pulls.red = true
	if rc, out, _ := d.launch("admit"); rc != exitHeld || !strings.Contains(out, "landing hold of 1") {
		t.Errorf("one with a failing check: exit %d, %q", rc, out)
	}
	d.pulls.red, d.pulls.short = false, "its checks go on past the page"
	if rc, out, _ := d.launch("admit"); rc != exitHeld || !strings.Contains(out, "landing could not be read") || !strings.Contains(out, d.pulls.short) {
		t.Errorf("one whose state is not whole: exit %d, %q", rc, out)
	}
}

func TestTheLandingHoldFollowsTheParallelUnits(t *testing.T) {
	d := newLaunchDesk(t)
	d.pulls.open = []forge.OpenPull{openUnit()}
	d.setting(admission.LandingKey, admission.ParallelKey)
	d.setting(admission.ParallelKey, "2")
	if rc, out, _ := d.launch("admit"); rc != exitOK {
		t.Errorf("one below it: exit %d, %q", rc, out)
	}
	d.setting(admission.ParallelKey, "1")
	if rc, out, _ := d.launch("admit"); rc != exitHeld || !strings.Contains(out, "landing hold of 1") {
		t.Errorf("at it: exit %d, %q", rc, out)
	}
	d.setting(admission.ParallelKey, "off")
	if rc, out, _ := d.launch("admit"); rc != exitHeld || !strings.Contains(out, "could not be read") {
		t.Errorf("a number of units that is none: exit %d, %q", rc, out)
	}
}

func TestTheLandingHoldShipsAsTheParallelUnits(t *testing.T) {
	t.Parallel()
	b, err := os.ReadFile(filepath.Join(repo(t), "config", "defaults.yml"))
	if err != nil {
		t.Fatal(err)
	}
	if want := "\n" + admission.LandingKey + ": " + admission.ParallelKey + "\n"; !strings.Contains(string(b), want) {
		t.Errorf("config/defaults.yml does not state %q", strings.TrimSpace(want))
	}
}

func TestTheReadingsArePrinted(t *testing.T) {
	d := newLaunchDesk(t)
	d.pulls.fail = true
	if rc, out, _ := d.launch("holds"); rc != exitOK || out != "usage\tclear\t\nbound\tclear\t\n" {
		t.Errorf("exit %d, %q", rc, out)
	}
	d.busy()
	if rc, out, _ := d.launch("holds"); rc != exitHeld || !strings.HasPrefix(out, "usage\tclear\t\nbound\theld\tthis host already runs 2") {
		t.Errorf("exit %d, %q", rc, out)
	}
	d.setting(admission.BoundKey, "many")
	if rc, out, errw := d.launch("holds"); rc != exitHeld || out != "usage\tclear\t\nbound\tunreadable\t\n" ||
		!strings.Contains(errw, "bound could not be read") || !strings.Contains(errw, "many") {
		t.Errorf("unreadable: exit %d, %q, %q", rc, out, errw)
	}
}

// core-rewrite REQ-H1.5.
func TestTheSwitchDecidesWhoseHoldsAreRead(t *testing.T) {
	d := newLaunchDesk(t)
	mark := filepath.Join(d.fleet, launchMark)
	if rc, out, _ := d.run("deciding"); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("off: exit %d, %q", rc, out)
	}
	if _, err := os.Lstat(mark); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("off left the mark: %v", err)
	}
	d.turn(store.SwitchOn)
	if rc, out, _ := d.run("deciding"); rc != exitOK || out != "switch\tlive\n" {
		t.Errorf("on: exit %d, %q", rc, out)
	}
	if _, err := os.Lstat(mark); err != nil {
		t.Errorf("live left no mark: %v", err)
	}
	t.Setenv(storeOverride, "")
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\tlive\n" || errw == "" {
		t.Errorf("unreadable once live: exit %d, %q, %q", rc, out, errw)
	}
	t.Setenv(storeOverride, d.storeDir)
	d.turn(store.SwitchOff)
	if rc, out, _ := d.run("deciding"); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("turned back off: exit %d, %q", rc, out)
	}
	if err := os.Remove(mark); err != nil {
		t.Fatal(err)
	}
	t.Setenv(storeOverride, "")
	if rc, out, _ := d.run("deciding"); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("unreadable and never live: exit %d, %q", rc, out)
	}
}

// core-rewrite REQ-H1.6, REQ-H1.13: a switch turned for another build's check
// goes back to its trial, and every comparison is of the check as built.
func TestAChangedCheckIsBackInItsTrial(t *testing.T) {
	d := newLaunchDesk(t)
	d.withStore(func(st *store.Store) error {
		return st.UpdateSwitch(t.Context(), admission.Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
			return &store.SwitchWrite{State: store.SwitchOn, Version: "code of another build"}, nil
		})
	})
	if rc, out, _ := d.run("deciding"); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("exit %d, %q", rc, out)
	}
	d = newLaunchDesk(t)
	d.launch("observe", "--reading", "usage=clear")
	d.withStore(func(st *store.Store) error {
		v, err := st.SwitchVersion(t.Context(), admission.Slice.Name)
		if v != "code "+admission.Code {
			t.Errorf("the comparison was recorded for %q", v)
		}
		return err
	})
}

// core-rewrite REQ-H1.5: no window, and one that saw a difference, turn
// nothing on.
func TestTheSwitchStaysOffWithoutACleanWindow(t *testing.T) {
	for what, readings := range map[string][]string{"no window": nil, "a difference": {"--reading", "bound=clear"}} {
		d := newLaunchDesk(t)
		if readings != nil {
			d.busy()
			d.script("launch-holds.sh", `printf 'usage\tclear\t\nbound\tclear\t\n'`)
			d.launch("observe", readings...)
		}
		d.clk.Advance(100 * 24 * time.Hour)
		old := mustAllowCheck
		mustAllowCheck = func(_ string, routine *policy.Policy) (string, error) { return routine.Digest, nil }
		d.shadow()
		if rc, out, errw := liveSwitch(t.Context(), t, d.clk, "evaluate", admission.Slice.Name, "--store", d.storeDir, "--root", repo(t)); !strings.Contains(out, admission.Slice.Name+": no change") {
			t.Errorf("%s: evaluated: exit %d, %q, %q", what, rc, out, errw)
		}
		mustAllowCheck = old
		if rc, out, _ := d.run("deciding"); rc != exitOK || out != "switch\toff\n" {
			t.Errorf("%s: exit %d, %q", what, rc, out)
		}
	}
}

func TestAThrownKillSwitchGivesTheHoldsBack(t *testing.T) {
	d := newLaunchDesk(t)
	d.turn(store.SwitchOn)
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\tlive\n" {
		t.Errorf("live: exit %d, %q, %q", rc, out, errw)
	}
	approve(t, d.storeDir, "rec-1", store.ActKillSwitch)
	if rc, out, errw := killSwitch(t, "throw", "--store", d.storeDir, "--root", repo(t), "--approval", "rec-1", "--commit", "c0ffee"); rc != exitOK {
		t.Fatalf("throwing it: exit %d, %q, %q", rc, out, errw)
	}
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("thrown: exit %d, %q, %q", rc, out, errw)
	}
}

// A kill switch that cannot be read is said, and changes nobody's part: with
// the check's own switch on, the script's holds decide where the check never
// has, and the check goes on deciding where it has.
func TestAnUnreadableKillSwitchLeavesTheHoldsWhereTheyWere(t *testing.T) {
	d := newLaunchDesk(t)
	d.turn(store.SwitchOn)
	was := launchKilled
	t.Cleanup(func() { launchKilled = was })
	unread := func(context.Context, *store.Store) (bool, error) { return false, errors.New("no reading of it") }
	launchKilled = unread
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\toff\n" || !strings.Contains(errw, "no reading of it") {
		t.Errorf("never live: exit %d, %q, %q", rc, out, errw)
	}
	if _, err := os.Lstat(filepath.Join(d.fleet, launchMark)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("an unread switch left the mark: %v", err)
	}
	launchKilled = was
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\tlive\n" {
		t.Errorf("read again: exit %d, %q, %q", rc, out, errw)
	}
	launchKilled = unread
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\tlive\n" || !strings.Contains(errw, "no reading of it") {
		t.Errorf("once live: exit %d, %q, %q", rc, out, errw)
	}
}

func TestTheShadowComparesTheReadings(t *testing.T) {
	observed := func(d *launchDesk, readings ...string) (int, string) {
		t.Helper()
		var args []string
		for _, r := range readings {
			args = append(args, "--reading", r)
		}
		rc, out, errw := d.launch("observe", args...)
		if rc != exitOK || out != "" {
			t.Errorf("%q: exit %d, %q, %q", readings, rc, out, errw)
		}
		return d.shadow()
	}
	d := newLaunchDesk(t)
	if seen, differs := observed(d, "usage=clear", "bound=clear"); seen != 1 || differs != "" {
		t.Errorf("the same readings: saw %d, differing on %q", seen, differs)
	}
	// The script's holds, read again, still say what the caller said.
	d = newLaunchDesk(t)
	d.busy()
	d.script("launch-holds.sh", `printf 'usage\tclear\t\nbound\tclear\t\n'`)
	if seen, differs := observed(d, "usage=clear", "bound=clear"); seen != 1 || differs != "bound" {
		t.Errorf("a lasting difference: saw %d, differing on %q", seen, differs)
	}
	// Read again they agree: a session came between the two readings.
	d = newLaunchDesk(t)
	d.busy()
	d.script("launch-holds.sh", `printf 'usage\tclear\t\nbound\theld\tx\n'; exit 4`)
	if seen, differs := observed(d, "usage=clear", "bound=clear"); seen != 1 || differs != "" {
		t.Errorf("a passing difference: saw %d, differing on %q", seen, differs)
	}
}

// REQ-H1.14: a launch that could not be compared is tallied apart with the
// reason, and is no agreement.
func TestALaunchThatCouldNotBeComparedIsCountedApart(t *testing.T) {
	was := shadowDeadline
	t.Cleanup(func() { shadowDeadline = was })
	for what, tc := range map[string]struct {
		said, again string
		deadline    time.Duration
		why         string
	}{
		"a script that cannot be read again": {"clear", "exit 2", was, admission.NoReading},
		"a script that prints nothing":       {"clear", "exit 0", was, admission.NoReading},
		"a script that prints one hold":      {"clear", `printf 'usage\tclear\t\n'`, was, admission.NoReading},
		"holds that moved":                   {"clear", `printf 'usage\tclear\t\nbound\toff\t\n'`, was, admission.HoldsMoved},
		"another hold that differs now":      {"clear", `printf 'usage\theld\tx\nbound\tclear\t\n'; exit 4`, was, admission.HoldsMoved},
		"a comparison that took too long":    {"clear", `printf 'usage\tclear\t\nbound\tclear\t\n'`, 0, timeUp},
		// The core reads nothing in no time, which the script's reading matches.
		"an agreement out of time": {"unreadable", "exit 2", 0, timeUp},
	} {
		d := newLaunchDesk(t)
		d.busy()
		d.script("launch-holds.sh", tc.again)
		shadowDeadline = tc.deadline
		if rc, out, _ := d.launch("observe", "--reading", "usage="+tc.said, "--reading", "bound="+tc.said); rc != exitOK || out != "" {
			t.Errorf("%s: exit %d, %q", what, rc, out)
		}
		shadowDeadline = was
		seen, differs := d.shadow()
		if got := leftOut(t, d.storeDir, d.clk, admission.Slice.Name); seen != 1 || differs != "" || got != "not compared, "+tc.why+": 1" {
			t.Errorf("%s: saw %d, differing on %q, left out %q", what, seen, differs, got)
		}
	}
}

// REQ-H1.14: a difference that lasts counts, whichever row cannot be read when.
// What the core reads by the rest of the rows is what moves.
func TestALaunchWhoseCoreReadingMovedIsNotCompared(t *testing.T) {
	const (
		torn  = `echo x >"$SESSIONS/mc-beta-torn"; `
		first = `echo x >"$SESSIONS/mc-aaa"; `
		goes  = `rm "$SESSIONS/mc-beta-torn"; `
		fewer = `rm "$SESSIONS/mc-alpha-a"; `
	)
	for what, tc := range map[string]struct {
		torn    bool
		between string
		moved   bool
	}{
		"the row that could not be read goes":     {true, goes, false},
		"a row that cannot be read comes":         {false, torn, false},
		"another such row sorts first":            {true, first, false},
		"a session ends beside such a row":        {true, fewer, true},
		"a session ends and such a row comes":     {false, torn + fewer, true},
		"the rest holds as before, the row stays": {true, "", false},
	} {
		d := newLaunchDesk(t)
		d.busy()
		if tc.torn {
			d.session("mc-beta-torn", "format\t2")
		}
		d.script("launch-holds.sh", `SESSIONS='`+filepath.Join(d.fleet, "mission-control", "sessions")+`'; `+tc.between+
			`printf 'usage\tclear\t\nbound\tclear\t\n'`)
		if rc, out, errw := d.launch("observe", "--reading", "usage=clear", "--reading", "bound=clear"); rc != exitOK || out != "" || errw != "" {
			t.Errorf("%s: exit %d, %q, %q", what, rc, out, errw)
		}
		differs, left := "bound", ""
		if tc.moved {
			differs, left = "", "not compared, "+admission.HoldsMoved+": 1"
		}
		if _, got := d.shadow(); got != differs {
			t.Errorf("%s: differs on %q, want %q", what, got, differs)
		}
		if got := leftOut(t, d.storeDir, d.clk, admission.Slice.Name); got != left {
			t.Errorf("%s: left out %q, want %q", what, got, left)
		}
	}
}

// A comparison that was made is recorded in a time of its own.
func TestALaunchComparedAtTheLastMomentIsRecorded(t *testing.T) {
	d := newLaunchDesk(t)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	c := &launchCall{root: d.root, clk: d.clk}
	if err := c.record(ctx, liveswitch.Observation{Differs: admission.Bound}); err != nil {
		t.Error(err)
	}
	if seen, differs := d.shadow(); seen != 1 || differs != "bound" {
		t.Errorf("saw %d, differing on %q", seen, differs)
	}
}

// REQ-H1.14: a launch whose bound the core cannot read for one session row is
// tallied under its entry, the row named in the report; a registry that cannot
// be listed counts as a difference.
func TestTheShadowExcusesASessionRowItCannotRead(t *testing.T) {
	d := newLaunchDesk(t)
	d.session("mc-beta-torn", "format\t2")
	d.script("launch-holds.sh", `printf 'usage\tclear\t\nbound\tclear\t\n'`)
	if rc, out, errw := d.launch("observe", "--reading", "usage=clear", "--reading", "bound=clear"); rc != exitOK || out != "" || errw != "" {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if seen, differs := d.shadow(); seen != 1 || differs != "" {
		t.Errorf("saw %d, differing on %q", seen, differs)
	}
	rc, out, errw := liveSwitch(t.Context(), t, d.clk, "report", admission.Slice.Name, "--store", d.storeDir, "--root", repo(t))
	if rc != exitOK || !strings.Contains(out, "uncounted (intended session-row 1)") || !strings.Contains(out, "mc-beta-torn") {
		t.Errorf("reported: exit %d, %q, %q", rc, out, errw)
	}

	d = newLaunchDesk(t)
	registry := filepath.Join(d.fleet, "mission-control", "sessions")
	if err := os.RemoveAll(registry); err != nil {
		t.Fatal(err)
	}
	d.write(registry, "")
	d.script("launch-holds.sh", `printf 'usage\tclear\t\nbound\tclear\t\n'`)
	if rc, out, errw := d.launch("observe", "--reading", "usage=clear", "--reading", "bound=clear"); rc != exitOK || out != "" || errw != "" {
		t.Errorf("no registry: exit %d, %q, %q", rc, out, errw)
	}
	if seen, differs := d.shadow(); seen != 1 || differs != "bound" {
		t.Errorf("no registry: saw %d, differing on %q", seen, differs)
	}
}

// The caller's environment names neither the repository nor the forge's host.
func TestTheLandingReadIsOfTheProgramsOwnRepository(t *testing.T) {
	d := newLaunchDesk(t)
	d.pulls.open = []forge.OpenPull{openUnit()}
	other := filepath.Join(t.TempDir(), "other")
	if err := exec.CommandContext(t.Context(), "git", "init", "-q", other).Run(); err != nil {
		t.Fatal(err)
	}
	for name, value := range map[string]string{"GIT_DIR": filepath.Join(other, ".git"), "GIT_CONFIG": filepath.Join(other, ".git", "config")} {
		t.Run(name, func(t *testing.T) {
			t.Setenv(name, value)
			if rc, out, errw := d.launch("admit"); rc != exitHeld || !strings.Contains(out, "acme/widgets#7") {
				t.Errorf("exit %d, %q, %q", rc, out, errw)
			}
		})
	}
}

func TestTheLandingReadIsOnTheForgesHost(t *testing.T) {
	bin := t.TempDir()
	asked := filepath.Join(bin, "asked")
	if err := os.WriteFile(filepath.Join(bin, "gh"), []byte("#!/bin/sh\necho \"$*\" >'"+asked+"'\necho '[]'\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("GH_HOST", "forge.example")
	if _, err := launchForgeOf().OpenPulls(t.Context(), "acme/widgets"); err != nil {
		t.Fatal(err)
	}
	if b, err := os.ReadFile(asked); err != nil || !strings.Contains(string(b), "--hostname "+forgeHost+" ") {
		t.Errorf("asked %q, %v", b, err)
	}
}

// Once live here, a store that holds nothing of the switch was lost or
// replaced: the launch is not given back to holds nobody meant to decide.
func TestALostSwitchRecordIsNotASwitchTurnedOff(t *testing.T) {
	d := newLaunchDesk(t)
	d.turn(store.SwitchOn)
	d.run("deciding")
	if err := os.RemoveAll(d.storeDir); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\tlive\n" || !strings.Contains(errw, "no record") {
			t.Errorf("exit %d, %q, %q", rc, out, errw)
		}
	}
	d.withStore(func(st *store.Store) error {
		return st.UpdateSwitch(t.Context(), admission.Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
			return &store.SwitchWrite{State: store.SwitchOff, Held: true}, nil
		})
	})
	if rc, out, _ := d.run("deciding"); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("turned off by the operator: exit %d, %q", rc, out)
	}
}

// One store serves every fleet home of the install. Asking who decides leaves no
// record in it, and nor does a comparison, from whichever home.
func TestALostSwitchRecordIsNotReplaced(t *testing.T) {
	d := newLaunchDesk(t)
	d.turn(store.SwitchOn)
	d.run("deciding")
	if err := os.RemoveAll(d.storeDir); err != nil {
		t.Fatal(err)
	}
	compare := func(home string) {
		if rc, out, errw := d.launch("observe", "--reading", "usage=clear"); rc != exitOK || out != "" || !strings.Contains(errw, "no record") {
			t.Errorf("a comparison in a home %s: exit %d, %q, %q", home, rc, out, errw)
		}
	}
	compare("once live")
	marked := d.fleet
	d.fleet = filepath.Join(t.TempDir(), "fleet")
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\toff\n" {
		t.Errorf("a home never live: exit %d, %q, %q", rc, out, errw)
	}
	compare("never live")
	d.fleet = marked
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\tlive\n" || !strings.Contains(errw, "no record") {
		t.Errorf("a home once live: exit %d, %q, %q", rc, out, errw)
	}
}

// The program's repositories are read from the settings the core reads.
func TestTheCallersSettingsDoNotChooseTheProgramsRepositories(t *testing.T) {
	d := newLaunchDesk(t)
	d.pulls.open = []forge.OpenPull{openUnit()}
	d.script("mc-program.sh", `[ -n "${PLANWRIGHT_LOCAL_CONFIG:-}" ] || printf '%s\n' "`+d.repo+`"`)
	t.Setenv("PLANWRIGHT_LOCAL_CONFIG", filepath.Join(d.root, "mine.yml"))
	if rc, out, errw := d.launch("admit"); rc != exitHeld || !strings.Contains(out, "acme/widgets#7") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
}

// core-rewrite REQ-A1.3.
func TestALaunchHeldAtItsDeadlineIsRaised(t *testing.T) {
	d := newLaunchDesk(t)
	was := launchDeadline
	launchDeadline = 0
	t.Cleanup(func() { launchDeadline = was })
	if rc, out, errw := d.launch("admit", "--operator-asked"); rc != exitHeld || !strings.Contains(out, "could not be read") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	for _, input := range []string{"usage", "bound", "landing"} {
		if want := "launch-input-unreadable " + launchName + " " + input; !strings.Contains(d.events(), want) {
			t.Errorf("no %q in %q", want, d.events())
		}
	}
}

// With no mark, a later failure here would read as a switch that is off.
func TestALaunchIsRefusedWhereTheLiveMarkCannotBeLeft(t *testing.T) {
	d := newLaunchDesk(t)
	home := filepath.Join(d.fleet, "mission-control")
	was := afterMarkDirCheck
	t.Cleanup(func() { afterMarkDirCheck = was })
	afterMarkDirCheck = func() {
		afterMarkDirCheck = was
		if err := os.Rename(home, home+".was"); err != nil {
			t.Error(err)
		}
		if err := os.Mkdir(home, 0o700); err != nil {
			t.Error(err)
		}
	}
	if rc, out, errw := d.launch("admit", "--operator-asked"); rc != exitHeld || !strings.Contains(out, "live mark could not be left") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	afterMarkDirCheck = was
	if rc, out, errw := d.launch("admit"); rc != exitOK {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if _, err := os.Lstat(filepath.Join(d.fleet, launchMark)); err != nil {
		t.Errorf("an admission left no mark: %v", err)
	}
}

func TestTheStoresMarkIsLeftWhereTheHomesCannotBe(t *testing.T) {
	d := newLaunchDesk(t)
	d.turn(store.SwitchOn)
	home := filepath.Join(d.fleet, "mission-control")
	if err := os.RemoveAll(home); err != nil {
		t.Fatal(err)
	}
	d.write(home, "")
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\tlive\n" || !strings.Contains(errw, home+" is not a directory") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if _, err := os.Lstat(filepath.Join(filepath.Dir(d.storeDir), filepath.Base(launchMark))); err != nil {
		t.Errorf("the store has no mark: %v", err)
	}
}

// A home that cannot be read is judged as live, which says nothing of the store
// the other homes share.
func TestAnUnreadableHomeLeavesTheStoreUnmarked(t *testing.T) {
	d := newLaunchDesk(t)
	home := filepath.Join(d.fleet, "mission-control")
	if err := os.RemoveAll(home); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(home, home); err != nil {
		t.Fatal(err)
	}
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\tlive\n" || !strings.Contains(errw, home+" is not a directory") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if _, err := os.Lstat(filepath.Join(filepath.Dir(d.storeDir), filepath.Base(launchMark))); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the store's mark: %v", err)
	}
	if err := os.Remove(home); err != nil {
		t.Fatal(err)
	}
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\toff\n" || errw != "" {
		t.Errorf("once it can be read: exit %d, %q, %q", rc, out, errw)
	}
}

// A home whose mark is there has decided, also where that mark could not be left
// again, and says so to a store that holds nothing of it.
func TestAMarkThatIsThereMarksTheStore(t *testing.T) {
	d := newLaunchDesk(t)
	home := filepath.Join(d.fleet, "mission-control")
	d.write(filepath.Join(home+".kept", filepath.Base(launchMark)), "")
	if err := errors.Join(os.RemoveAll(home), os.Symlink(home+".kept", home)); err != nil {
		t.Fatal(err)
	}
	if rc, out, errw := d.run("deciding"); rc != exitOK || out != "switch\tlive\n" || !strings.Contains(errw, home+" is not a directory") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if _, err := os.Lstat(filepath.Join(filepath.Dir(d.storeDir), filepath.Base(launchMark))); err != nil {
		t.Errorf("the store has no mark: %v", err)
	}
	d.fleet = filepath.Join(t.TempDir(), "fleet")
	if _, _, errw := d.launch("observe", "--reading", "usage=clear"); !strings.Contains(errw, "the store holds no record") {
		t.Errorf("another home's comparison: %q", errw)
	}
}

func TestALaunchIsRefusedWhereTheStoresMarkCannotBeLeft(t *testing.T) {
	d := newLaunchDesk(t)
	link := filepath.Join(t.TempDir(), "link")
	if err := os.Symlink(filepath.Dir(d.storeDir), link); err != nil {
		t.Fatal(err)
	}
	t.Setenv(storeOverride, filepath.Join(link, filepath.Base(d.storeDir)))
	if rc, out, errw := d.launch("admit"); rc != exitHeld || !strings.Contains(out, "live mark could not be left: "+link+" is not a directory") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	t.Setenv(storeOverride, d.storeDir)
	if rc, out, errw := d.launch("admit"); rc != exitOK {
		t.Errorf("once it can: exit %d, %q, %q", rc, out, errw)
	}
}

func TestTheWarningOfBothLiveMarksIsOneLine(t *testing.T) {
	d := newLaunchDesk(t)
	d.turn(store.SwitchOn)
	home := filepath.Join(d.fleet, "mission-control")
	if err := os.RemoveAll(home); err != nil {
		t.Fatal(err)
	}
	d.write(home, "")
	link := filepath.Join(t.TempDir(), "link")
	if err := os.Symlink(filepath.Dir(d.storeDir), link); err != nil {
		t.Fatal(err)
	}
	t.Setenv(storeOverride, filepath.Join(link, filepath.Base(d.storeDir)))
	rc, out, errw := d.run("deciding")
	if rc != exitOK || out != "switch\tlive\n" || strings.Count(errw, "\n") != 1 {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	for _, want := range []string{"live mark could not be left", home + " is not a directory", link + " is not a directory"} {
		if !strings.Contains(errw, want) {
			t.Errorf("no %q in %q", want, errw)
		}
	}
}

func TestAReadingIsPrintedWithoutControlCharacters(t *testing.T) {
	d := newLaunchDesk(t)
	d.setting(admission.BoundKey, "1")
	d.session("mc-beta-b", "format\t1", "program\tbe\x1b[2Jta", "kind\tworker", "launched\t90", "seq\t2")
	if _, out, errw := d.launch("holds"); !strings.Contains(out, "bound\theld\t") || strings.Contains(out+errw, "\x1b") {
		t.Errorf("%q, %q", out, errw)
	}
	d.setting(admission.BoundKey, "ma\x1b[2Jny")
	if _, out, errw := d.launch("holds"); !strings.Contains(errw, "could not be read") || strings.Contains(out+errw, "\x1b") {
		t.Errorf("unreadable: %q, %q", out, errw)
	}
}

// noSettingsVars takes this machine's own settings files, and a repository to
// read them from, out of the environment.
func noSettingsVars(t *testing.T) {
	t.Helper()
	for _, name := range []string{"PLANWRIGHT_LOCAL_CONFIG", "PLANWRIGHT_CONFIG_DEFAULTS", "PLANWRIGHT_ADOPTER_OVERLAY", "PLANWRIGHT_CONFIG_STRICT_OVERLAYS",
		"PLANWRIGHT_REPO_ROOT", "PLANWRIGHT_REPO_ROOT_CHECKED"} {
		t.Setenv(name, "")
		if err := os.Unsetenv(name); err != nil {
			t.Fatal(err)
		}
	}
}

// The core reads none of the settings files the caller's environment names, so
// a comparison would find a difference that is no fault of either side.
func TestALaunchWithSettingsFilesOfItsOwnIsNotCompared(t *testing.T) {
	d := newLaunchDesk(t)
	d.busy()
	d.script("launch-holds.sh", `printf 'usage\tclear\t\nbound\tclear\t\n'`)
	t.Setenv("PLANWRIGHT_LOCAL_CONFIG", filepath.Join(d.root, "mine.yml"))
	if rc, out, errw := d.launch("observe", "--reading", "usage=clear", "--reading", "bound=clear"); rc != exitOK || out != "" || errw != "" {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if seen, differs := d.shadow(); seen != 1 || differs != "" {
		t.Errorf("saw %d, differing on %q", seen, differs)
	}
	if rc, out, errw := liveSwitch(t.Context(), t, d.clk, "report", admission.Slice.Name, "--store", d.storeDir, "--root", repo(t)); rc != exitOK ||
		!strings.Contains(out, "uncounted (not compared, "+settingsNamed+" 1)") {
		t.Errorf("reported: exit %d, %q, %q", rc, out, errw)
	}
}

func TestALaunchFromAnotherRepositoryIsNotCompared(t *testing.T) {
	d := newLaunchDesk(t)
	d.busy()
	d.script("launch-holds.sh", `printf 'usage\tclear\t\nbound\tclear\t\n'`)
	d.script("resolve-root.sh", `echo "`+d.repo+`"`)
	t.Setenv("PLANWRIGHT_REPO_ROOT", d.root)
	if rc, out, errw := d.launch("observe", "--reading", "usage=clear", "--reading", "bound=clear"); rc != exitOK || out != "" || errw != "" {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	seen, differs := d.shadow()
	if got := leftOut(t, d.storeDir, d.clk, admission.Slice.Name); seen != 1 || differs != "" || got != "not compared, "+repositoryNamed+": 1" {
		t.Errorf("saw %d, differing on %q, left out %q", seen, differs, got)
	}
}
