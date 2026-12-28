package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	corehook "github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/store"
)

// launchSetup is one launch's places: a worktree holding a .git directory,
// a scratch, a base settings profile and the store.
type launchSetup struct {
	root, worktree, scratch, base, out, store string
}

func newLaunch(t *testing.T) launchSetup {
	t.Helper()
	tmp, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	l := launchSetup{
		root: settingsRoot(t), worktree: filepath.Join(tmp, "repo"), scratch: filepath.Join(tmp, "scratch"),
		base: filepath.Join(tmp, "worker-settings.json"), out: filepath.Join(tmp, "state", "sandbox-settings.json"),
		store: filepath.Join(tmp, "data", "core", "store"),
	}
	for _, d := range []string{filepath.Join(l.worktree, ".git"), l.scratch, filepath.Dir(l.out)} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	base := `{"permissions":{"defaultMode":"auto","allow":["Bash(ls)"],"deny":["Edit(//**/x)"]},"env":{"A":"1"}}`
	if err := os.WriteFile(l.base, []byte(base), 0o600); err != nil {
		t.Fatal(err)
	}
	host(t, sandbox.Host{SandboxCapable: true}, true)
	return l
}

// host stands in for the host's capability row and its sandbox's start.
func host(t *testing.T, h sandbox.Host, starts bool) {
	t.Helper()
	oldHost, oldProbe := sandboxHost, sandboxProbe
	sandboxHost = func() sandbox.Host { return h }
	sandboxProbe = func(context.Context) error {
		if starts {
			return nil
		}
		return errors.New("bwrap: setting up uid map: Permission denied")
	}
	t.Cleanup(func() { sandboxHost, sandboxProbe = oldHost, oldProbe })
}

// setSwitch puts the profile's switch at state in the launch's store.
func setSwitch(t *testing.T, l launchSetup, state string) {
	t.Helper()
	freshStore(t, l.store, fixed, 1)
	s, err := store.Open(t.Context(), store.Options{Dir: l.store, BusyTimeout: time.Second, Snapshots: 1, Clock: fixed})
	if err != nil {
		t.Fatal(err)
	}
	err = s.UpdateSwitch(t.Context(), sandbox.Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
		return &store.SwitchWrite{State: state}, nil
	})
	if err = errors.Join(err, s.Close()); err != nil {
		t.Fatal(err)
	}
}

func (l launchSetup) run(t *testing.T, kind, program string) (rc int, out, errw string) {
	t.Helper()
	args := []string{"sandbox", "profile", "--kind", kind, "--program", program, "--worktree", l.worktree,
		"--scratch", l.scratch, "--settings", l.base, "--out", l.out, "--store", l.store, "--root", l.root}
	var o, e bytes.Buffer
	rc = run(t.Context(), args, fixed, &o, &e)
	return rc, o.String(), e.String()
}

func launchEntries(t *testing.T, dir string) []store.DecisionEntry {
	t.Helper()
	var out []store.DecisionEntry
	for _, l := range allLogLines(t, dir) {
		var e store.DecisionEntry
		if err := json.Unmarshal([]byte(l), &e); err != nil {
			t.Fatal(err)
		}
		if e.Event == sandboxLaunchEvent {
			out = append(out, e)
		}
	}
	return out
}

// As merged the switch is off: a launch gets no profile, so it keeps the
// settings it ran with before, and nothing is written.
func TestALaunchGetsNoProfileWhileTheSwitchIsOff(t *testing.T) {
	l := newLaunch(t)
	rc, out, errw := l.run(t, "worker", "planwright")
	if rc != exitOff || out != "" || errw != "" {
		t.Fatalf("exit %d, stdout %q, stderr %q; want exit %d and silence", rc, out, errw, exitOff)
	}
	if _, err := os.Lstat(l.out); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("a profile was written with the switch off: %v", err)
	}
	// A launch the profile would refuse is not judged while the switch
	// leaves it off: it runs as before.
	sub := filepath.Join(l.worktree, "sub")
	if err := os.Mkdir(sub, 0o700); err != nil {
		t.Fatal(err)
	}
	l.worktree = sub
	if rc, _, errw := l.run(t, "worker", "planwright"); rc != exitOff {
		t.Errorf("a launch from below its worktree with the switch off: exit %d, %q; want %d", rc, errw, exitOff)
	}
}

// On for its first program, a launch of that program runs under the profile
// merged into its settings, and a launch of another program does not.
func TestAProgramStepLaunchGetsTheProfile(t *testing.T) {
	l := newLaunch(t)
	setSwitch(t, l, store.SwitchProgram)
	if rc, _, errw := l.run(t, "worker", "dotfiles"); rc != exitOff {
		t.Fatalf("another program's launch: exit %d: %s", rc, errw)
	}
	rc, out, errw := l.run(t, "worker", sandbox.Slice.Program)
	if rc != exitOK || errw != "" || !strings.HasPrefix(out, "admitted\tsandbox\t") {
		t.Fatalf("exit %d, stdout %q, stderr %q; want an admission under the sandbox", rc, out, errw)
	}
	b, err := os.ReadFile(l.out)
	if err != nil {
		t.Fatal(err)
	}
	fi, err := os.Stat(l.out)
	if err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("the merged profile's mode: %v %v", fi.Mode(), err)
	}
	var m struct {
		Sandbox     map[string]any `json:"sandbox"`
		Permissions struct {
			DefaultMode string   `json:"defaultMode"`
			Allow       []string `json:"allow"`
			Deny        []string `json:"deny"`
		} `json:"permissions"`
		Env map[string]string `json:"env"`
	}
	if err := json.Unmarshal(b, &m); err != nil {
		t.Fatal(err)
	}
	if m.Sandbox["enabled"] != true || m.Sandbox["failIfUnavailable"] != true || m.Permissions.DefaultMode != "auto" ||
		m.Env["A"] != "1" || len(m.Permissions.Allow) != 1 || m.Permissions.Deny[0] != "Edit(//**/x)" {
		t.Errorf("the merged profile %s", b)
	}
	for _, d := range []string{filepath.Join(l.worktree, ".claude", "steps"), filepath.Dir(l.store)} {
		if !strings.Contains(string(b), `"`+d+`"`) {
			t.Errorf("the profile does not deny writes to %s", d)
		}
	}
	es := launchEntries(t, l.store)
	if len(es) != 1 || es[0].Outcome != "allow" || es[0].Tier != corehook.TierSandbox || es[0].Program != sandbox.Slice.Program {
		t.Errorf("the launch logged %+v", es)
	}
}

// Everywhere on, any program's launch, and one with none, gets it.
func TestAnEverywhereLaunchGetsTheProfile(t *testing.T) {
	l := newLaunch(t)
	setSwitch(t, l, store.SwitchOn)
	if rc, _, errw := l.run(t, "mission-control", ""); rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	b, err := os.ReadFile(l.out)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(b), `"`+l.worktree+`"`) {
		t.Errorf("mission control's profile does not deny its repository: %s", b)
	}
}

// REQ-D1.5: on a host that can run the sandbox, a launch whose sandbox does
// not start is refused, logged, and given nothing to run under.
func TestALaunchWhoseSandboxDoesNotStartIsRefused(t *testing.T) {
	l := newLaunch(t)
	setSwitch(t, l, store.SwitchOn)
	host(t, sandbox.Host{SandboxCapable: true}, false)
	rc, out, errw := l.run(t, "worker", "")
	if rc != exitFailed || out != "" || !strings.Contains(errw, "refused") || !strings.Contains(errw, "Permission denied") {
		t.Fatalf("exit %d, stdout %q, stderr %q; want a refusal naming the probe", rc, out, errw)
	}
	if _, err := os.Lstat(l.out); !errors.Is(err, os.ErrNotExist) {
		t.Error("a refused launch was given a profile")
	}
	if es := launchEntries(t, l.store); len(es) != 1 || es[0].Outcome != "deny" {
		t.Errorf("the refusal logged %+v", es)
	}
}

// A host with no sandbox is admitted to the parser tier, and says so.
func TestAHostWithNoSandboxRunsTheParserTier(t *testing.T) {
	l := newLaunch(t)
	setSwitch(t, l, store.SwitchOn)
	host(t, sandbox.Host{}, false)
	rc, out, errw := l.run(t, "worker", "")
	if rc != exitOK || !strings.HasPrefix(out, "admitted\tparser\t") || !strings.Contains(out, "parser tier") {
		t.Fatalf("exit %d, stdout %q, stderr %q", rc, out, errw)
	}
	if es := launchEntries(t, l.store); len(es) != 1 || !strings.Contains(es[0].Reason, "parser tier") {
		t.Errorf("the admission logged %+v", es)
	}
}

// What the launch cannot judge refuses it: a worktree that is not the top
// of one, a base profile with a sandbox block of its own in any letter case,
// an existing out file, a scratch inside the core's data home; a tower's
// launch is a usage error.
func TestALaunchItCannotJudgeIsRefused(t *testing.T) {
	for name, f := range map[string]func(l *launchSetup){
		"a directory inside the worktree": func(l *launchSetup) {
			sub := filepath.Join(l.worktree, "sub")
			if err := os.Mkdir(sub, 0o700); err != nil {
				t.Fatal(err)
			}
			l.worktree = sub
		},
		"a base with a sandbox block": func(l *launchSetup) {
			if err := os.WriteFile(l.base, []byte(`{"sandbox":{"enabled":false}}`), 0o600); err != nil {
				t.Fatal(err)
			}
		},
		"a base with a sandbox block in another letter case": func(l *launchSetup) {
			if err := os.WriteFile(l.base, []byte(`{"Sandbox":{"enabled":false}}`), 0o600); err != nil {
				t.Fatal(err)
			}
		},
		"an existing out file": func(l *launchSetup) {
			if err := os.WriteFile(l.out, nil, 0o600); err != nil {
				t.Fatal(err)
			}
		},
		"a scratch inside the core's data home": func(l *launchSetup) {
			l.scratch = filepath.Join(filepath.Dir(l.store), "scratch")
			if err := os.MkdirAll(l.scratch, 0o700); err != nil {
				t.Fatal(err)
			}
		},
	} {
		t.Run(name, func(t *testing.T) {
			l := newLaunch(t)
			setSwitch(t, l, store.SwitchOn)
			f(&l)
			if rc, out, errw := l.run(t, "worker", ""); rc != exitFailed || out != "" || errw == "" {
				t.Errorf("exit %d, stdout %q, stderr %q; want a refusal", rc, out, errw)
			}
		})
	}
	l := newLaunch(t)
	if rc, _, _ := l.run(t, "tower", ""); rc != exitUsage {
		t.Errorf("a tower's launch: exit %d, want usage", rc)
	}
}
