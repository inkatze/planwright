package main

import (
	"context"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/store"
)

// A turn cut short after its settings are read, as its store write begins,
// says it was stopped and leaves the switch as it was.
func TestATurnStoppedAtItsWriteSaysSo(t *testing.T) {
	clk := newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, question.Slice, "v1", liveswitch.Observation{})
	clk.Advance(time.Hour)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	old := mustAllowCheck
	mustAllowCheck = func(string, *policy.Policy) (string, error) { cancel(); return "", nil }
	t.Cleanup(func() { mustAllowCheck = old })
	rc, _, errw := liveSwitch(ctx, t, clk, "evaluate", "--store", dir, "--root", switchRoot(t))
	if rc != exitFailed || !strings.Contains(errw, "planwright: live-switch: stopped before it finished") {
		t.Errorf("exit %d, stderr %q; want the stop named", rc, errw)
	}
	if got := switchState(t, dir); got != store.SwitchOff {
		t.Errorf("a stopped turn left the switch %s", got)
	}
}

// A window length that cannot be read judges no slice keyed on it: each is
// said not judged, and the setting named on stderr.
func TestAnUnreadableWindowLengthJudgesNothing(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, question.Slice, "v1", liveswitch.Observation{})
	clk.Advance(time.Hour)
	root := switchRootWith(t, "*core_shadow_window*) exit 1 ;;\n")
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", "--store", dir, "--root", root)
	if rc != exitFailed || !strings.Contains(out, question.Slice+": not judged this turn") || !strings.Contains(errw, "setting core_shadow_window") {
		t.Errorf("exit %d, stdout %q, stderr %q; want the slice not judged and the setting named", rc, out, errw)
	}
	if got := switchState(t, dir); got != store.SwitchOff {
		t.Errorf("the switch is %s", got)
	}
}

// An early go-live refused before any record is read, here by its setting,
// says why and never sends the operator after a record.
func TestAnEarlyGoLiveRefusedByItsSettingNamesNoRecord(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, question.Slice, "v1", liveswitch.Observation{})
	root := switchRootWith(t, "*core_early_go_live*) echo off ;;\n")
	rc, out, errw := liveSwitch(t.Context(), t, clk, "on", question.Slice, "--approval", "on-1", "--store", dir, "--root", root)
	if rc != exitFailed || out != "" || !strings.Contains(errw, "core_early_go_live") || strings.Contains(errw, "an approval record for this act") {
		t.Errorf("exit %d, stdout %q, stderr %q; want the setting's refusal and no record hint", rc, out, errw)
	}
	if got := switchState(t, dir); got != store.SwitchOff {
		t.Errorf("the switch is %s after a refused act", got)
	}
}

// Each usage error says what was wrong as well as the usage.
func TestEachUsageErrorSaysWhy(t *testing.T) {
	dir, _ := switchStore(t, newClock())
	for _, c := range []struct {
		args []string
		why  string
	}{
		{[]string{"flip"}, "is not evaluate, on, off or trial"},
		{[]string{"evaluate", question.Slice, question.Slice}, "name one slice at most"},
		{[]string{"on", "--approval", "a-1"}, "name the slice to act on"},
		{[]string{"on", question.Slice}, "an act names the operator's approval record"},
		{[]string{"evaluate", "--approval", "a-1"}, "--approval goes with on, off or trial"},
		{[]string{"evaluate", "no-such-slice"}, `no slice "no-such-slice" is registered`},
		{[]string{"evaluate", "--bogus"}, "flag provided but not defined"},
	} {
		rc, _, errw := liveSwitch(t.Context(), t, newClock(), append(c.args, "--store", dir, "--root", switchRoot(t))...)
		if rc != exitUsage || !strings.Contains(errw, c.why) {
			t.Errorf("%q: exit %d, stderr %q; want the usage saying %q", c.args, rc, errw, c.why)
		}
	}
}

// A two-step switch's first step is said to be on for its one program only.
func TestAFirstStepIsSaidToBeForItsProgramOnly(t *testing.T) {
	passing(t, nil)
	profile := liveswitch.Slice{Name: "sandbox-profile", GoLive: "7.1", Kind: liveswitch.NoPath, Program: "planwright", Code: "c"}
	registering(t, profile)
	clk := newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, profile.Name, "v1", liveswitch.Observation{})
	clk.Advance(time.Hour)
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", "--store", dir, "--root", switchRoot(t))
	if rc != exitOK || !strings.Contains(out, profile.Name+": turned on for program planwright only: ") {
		t.Errorf("exit %d, stdout %q, stderr %q; want the program-only step", rc, out, errw)
	}
}

// The settings root comes from PLANWRIGHT_ROOT when --root is not given, and
// a turn with neither refuses.
func TestTheRootDefaultsToTheEnvironment(t *testing.T) {
	passing(t, nil)
	dir, _ := switchStore(t, newClock())
	t.Setenv("PLANWRIGHT_ROOT", switchRoot(t))
	if rc, out, errw := liveSwitch(t.Context(), t, newClock(), "evaluate", "--store", dir); rc != exitOK || !strings.Contains(out, question.Slice+": ") {
		t.Errorf("with PLANWRIGHT_ROOT: exit %d, stdout %q, stderr %q", rc, out, errw)
	}
	t.Setenv("PLANWRIGHT_ROOT", "")
	if rc, _, errw := liveSwitch(t.Context(), t, newClock(), "evaluate", "--store", dir); rc != exitFailed || !strings.Contains(errw, errNoRoot.Error()) {
		t.Errorf("with no root: exit %d, stderr %q", rc, errw)
	}
}

// A registration the mechanism refuses fails the command, naming why.
func TestABadRegistrationFails(t *testing.T) {
	dir, _ := switchStore(t, newClock())
	registering(t, liveswitch.Slice{Name: "broken"})
	rc, _, errw := liveSwitch(t.Context(), t, newClock(), "evaluate", "--store", dir, "--root", switchRoot(t))
	if rc != exitFailed || !strings.Contains(errw, `liveswitch: slice "broken"`) {
		t.Errorf("exit %d, stderr %q; want the registration's refusal", rc, errw)
	}
}

// With no --store the command uses the store beside the installed
// executable, and an executable anywhere else has none.
func TestTheSwitchesSitBesideTheInstalledExecutable(t *testing.T) {
	passing(t, nil)
	home := resolved(t, t.TempDir())
	s, err := store.Open(t.Context(), store.Options{Dir: filepath.Join(home, "store"), BusyTimeout: time.Second, Snapshots: 1, Clock: newClock()})
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	installAt(t, filepath.Join(home, "1.2.3", runtime.GOOS+"-"+runtime.GOARCH, "planwright"))
	if rc, out, errw := liveSwitch(t.Context(), t, newClock(), "evaluate", "--root", switchRoot(t)); rc != exitOK || !strings.Contains(out, question.Slice+": ") {
		t.Errorf("the installed executable: exit %d, stdout %q, stderr %q", rc, out, errw)
	}
	installAt(t, filepath.Join(home, "bin", "planwright"))
	if rc, _, errw := liveSwitch(t.Context(), t, newClock(), "evaluate", "--root", switchRoot(t)); rc != exitFailed || !strings.Contains(errw, "--store") {
		t.Errorf("an executable outside an install: exit %d, stderr %q; want a failure naming --store", rc, errw)
	}
}

// Judged slices come first, oldest window first and then by name, and the
// slices left unjudged follow in the order they are registered.
func TestATurnSaysEachSliceInItsOrder(t *testing.T) {
	passing(t, nil)
	slice := func(name string) liveswitch.Slice {
		return liveswitch.Slice{Name: name, GoLive: "9.1", Kind: liveswitch.NoPath, Code: "c"}
	}
	registering(t, slice("d-idle"), slice("b-check"), slice("c-idle"), slice("a-check"))
	clk := newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, "b-check", "v1", liveswitch.Observation{})
	shadowInput(t, m, "a-check", "v1", liveswitch.Observation{})
	clk.Advance(2 * time.Hour)
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", "--store", dir, "--root", switchRoot(t))
	lines := strings.Split(strings.TrimSpace(out), "\n")
	want := []string{"a-check: turned on", "b-check: turned on", "d-idle: no change", "c-idle: no change"}
	if rc != exitOK || len(lines) != len(want) {
		t.Fatalf("exit %d, stdout %q, stderr %q; want %d lines", rc, out, errw, len(want))
	}
	for i, w := range want {
		if !strings.HasPrefix(lines[i], w) {
			t.Errorf("line %d is %q, want it to start %q", i+1, lines[i], w)
		}
	}
}
