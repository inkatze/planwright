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
)

// brokerSetup is a git work tree, a scratch holding the spool, and the
// store a test build keeps.
type brokerSetup struct {
	base, wt, scratch, spool string
}

func newBroker(t *testing.T) brokerSetup {
	t.Helper()
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	b := brokerSetup{base: base, wt: filepath.Join(base, "wt"), scratch: filepath.Join(base, "scratch")}
	b.spool = filepath.Join(b.scratch, "records")
	if out, err := exec.CommandContext(t.Context(), "git", "init", "-q", b.wt).CombinedOutput(); err != nil {
		t.Fatalf("git init: %v: %s", err, out)
	}
	if err := os.MkdirAll(b.spool, 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PLANWRIGHT_ROOT", repo(t))
	t.Setenv(storeOverride, filepath.Join(base, "core"))
	t.Chdir(b.wt)
	replace := replaceProcess
	replaceProcess = nil
	t.Cleanup(func() { replaceProcess = replace })
	return b
}

// serve runs the broker over a session that lasts until done is closed, and
// returns its exit.
func (b brokerSetup) serve(t *testing.T, session ...string) (done func(), exit <-chan int) {
	t.Helper()
	stop := filepath.Join(b.base, "stop")
	if len(session) == 0 {
		session = []string{"/bin/sh", "-c", `while [ ! -e "$1" ]; do sleep 0.02; done`, "sh", stop}
	}
	rc := make(chan int, 1)
	go func() {
		var out, errw bytes.Buffer
		rc <- run(t.Context(), append([]string{"record-broker", "--spool", b.spool, "--worktree", b.wt, "--scratch", b.scratch, "--"}, session...),
			clock.NewFake(time.Date(2026, 1, 5, 12, 0, 7, 0, time.UTC)), &out, &errw)
	}()
	return func() {
		if err := os.WriteFile(stop, nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}, rc
}

// Task 7.1's must-allow need: a sandboxed session's step-record call writes
// nothing itself. With the spool named it hands the call to the broker
// beside its session, which records in the session's worktree outside the
// sandbox and passes back what the call printed.
func TestAStepRecordCallGoesThroughTheBroker(t *testing.T) {
	b := newBroker(t)
	done, exit := b.serve(t)
	t.Setenv(recordSpool, b.spool)
	clk := clock.NewFake(time.Date(2026, 1, 5, 12, 0, 7, 0, time.UTC))
	var out, errw bytes.Buffer
	if rc := run(t.Context(), []string{"step-record", "new-run"}, clk, &out, &errw); rc != exitOK || out.String() != "000001\n" {
		t.Errorf("step-record new-run through the broker: exit %d, %q, %q", rc, out.String(), errw.String())
	}
	if _, err := os.Stat(filepath.Join(b.wt, ".claude", "steps", "000001")); err != nil {
		t.Errorf("the broker did not record in the session's worktree: %v", err)
	}
	out.Reset()
	errw.Reset()
	if rc := run(t.Context(), []string{"step-record", "status", "--point", "pre-ready-flip", "--repo", "o/r"}, clk, &out, &errw); rc != 3 ||
		!strings.Contains(errw.String(), "forge") {
		t.Errorf("the forge status verb through the broker: exit %d, %q", rc, errw.String())
	}
	done()
	if rc := <-exit; rc != exitOK {
		t.Errorf("the broker exited %d with its session's 0", rc)
	}
}

// The broker lives as long as its session and exits as it did.
func TestTheBrokerExitsWithItsSession(t *testing.T) {
	b := newBroker(t)
	_, exit := b.serve(t, "/bin/sh", "-c", "exit 7")
	if rc := <-exit; rc != 7 {
		t.Errorf("the broker exited %d, want its session's 7", rc)
	}
}

// What the broker will not start on: a spool outside the session's scratch,
// a worktree that is not one, or no session to run.
func TestTheBrokerRefusesItsOwnMisuse(t *testing.T) {
	b := newBroker(t)
	for name, args := range map[string][]string{
		"a spool outside scratch": {"--spool", b.wt, "--worktree", b.wt, "--scratch", b.scratch, "--", "/bin/true"},
		"no session":              {"--spool", b.spool, "--worktree", b.wt, "--scratch", b.scratch, "--"},
		"a missing worktree":      {"--spool", b.spool, "--worktree", filepath.Join(b.base, "nope"), "--scratch", b.scratch, "--", "/bin/true"},
	} {
		var out, errw bytes.Buffer
		if rc := run(t.Context(), append([]string{"record-broker"}, args...), fixed, &out, &errw); rc == exitOK || errw.Len() == 0 {
			t.Errorf("%s: exit %d, %q", name, rc, errw.String())
		}
	}
}

// With the spool named and no broker beside the session, the call fails
// saying so rather than writing anything itself.
func TestAStepRecordCallWithNoBrokerFails(t *testing.T) {
	b := newBroker(t)
	t.Setenv(recordSpool, b.spool)
	old := requestLimit
	requestLimit = 50 * time.Millisecond
	t.Cleanup(func() { requestLimit = old })
	var out, errw bytes.Buffer
	if rc := run(t.Context(), []string{"step-record", "new-run"}, fixed, &out, &errw); rc != exitFailed || !strings.Contains(errw.String(), "broker") {
		t.Errorf("exit %d, %q", rc, errw.String())
	}
	if _, err := os.Stat(filepath.Join(b.wt, ".claude", "steps")); err == nil {
		t.Error("the call wrote the record cache itself")
	}
}
