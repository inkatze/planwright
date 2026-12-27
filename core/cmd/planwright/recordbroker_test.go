package main

import (
	"bytes"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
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
	freshStore(t, filepath.Join(base, "core"), fixed, storeSnapshots)
	t.Setenv("PLANWRIGHT_ROOT", repo(t))
	t.Setenv(storeOverride, filepath.Join(base, "core"))
	t.Chdir(b.wt)
	replace := replaceProcess
	replaceProcess = nil
	t.Cleanup(func() { replaceProcess = replace })
	return b
}

// serve runs the broker as the child of a session that lives until done is
// called, and returns its exit.
func (b brokerSetup) serve(t *testing.T) (done func(), exit <-chan int) {
	t.Helper()
	var parent atomic.Int64
	parent.Store(4242)
	oldParent, oldWatch := sessionParent, brokerWatch
	sessionParent = func() int { return int(parent.Load()) }
	brokerWatch = 5 * time.Millisecond
	rc := make(chan int, 1)
	finished := make(chan struct{})
	t.Cleanup(func() {
		parent.Store(1)
		<-finished
		sessionParent, brokerWatch = oldParent, oldWatch
	})
	go func() {
		defer close(finished)
		var out, errw bytes.Buffer
		rc <- run(t.Context(), []string{"record-broker", "--spool", b.spool, "--worktree", b.wt, "--scratch", b.scratch, "--session", "4242"},
			clock.NewFake(time.Date(2026, 1, 5, 12, 0, 7, 0, time.UTC)), &out, &errw)
	}()
	return func() { parent.Store(1) }, rc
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
	if rc := run(t.Context(), []string{"step-record", "status", "--point", "pre-ready-flip", "--repo", "o/r"}, clk, &out, &errw); rc != 2 ||
		!strings.Contains(errw.String(), "forge") {
		t.Errorf("the forge status verb through the broker: exit %d, %q", rc, errw.String())
	}
	done()
	if rc := <-exit; rc != exitOK {
		t.Errorf("the broker exited %d when its session ended", rc)
	}
}

// The broker serves while the session that started it lives, and exits
// when it is gone, whoever the session's pid is recorded as.
func TestTheBrokerEndsWithItsSession(t *testing.T) {
	b := newBroker(t)
	done, exit := b.serve(t)
	// The ready mark comes once serving starts; a broker that never serves
	// runs into the test's own time limit.
	for {
		if _, err := os.Stat(filepath.Join(b.spool, brokerReady)); err == nil {
			break
		}
		select {
		case rc := <-exit:
			t.Fatalf("the broker exited %d while its session lived", rc)
		default:
		}
		runtime.Gosched()
	}
	done()
	if rc := <-exit; rc != exitOK {
		t.Errorf("the broker exited %d", rc)
	}
}

// What the broker will not start on: a spool outside the session's scratch,
// a worktree that is not one, a session it is not the child of, or a
// command to run.
func TestTheBrokerRefusesItsOwnMisuse(t *testing.T) {
	b := newBroker(t)
	parent := strconv.Itoa(os.Getppid())
	for name, args := range map[string][]string{
		"a spool outside scratch": {"--spool", b.wt, "--worktree", b.wt, "--scratch", b.scratch, "--session", parent},
		"no session":              {"--spool", b.spool, "--worktree", b.wt, "--scratch", b.scratch},
		"another's session":       {"--spool", b.spool, "--worktree", b.wt, "--scratch", b.scratch, "--session", "4242"},
		"a command":               {"--spool", b.spool, "--worktree", b.wt, "--scratch", b.scratch, "--session", parent, "--", "/bin/true"},
		"a missing worktree":      {"--spool", b.spool, "--worktree", filepath.Join(b.base, "nope"), "--scratch", b.scratch, "--session", parent},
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

// A signal the broker's launcher left ignored stays ignored. Go cannot take an
// Ignore back, and every child inherits it, so the test ignores the signal in a
// process of its own.
func TestTheBrokerKeepsAnIgnoredSignalIgnored(t *testing.T) {
	t.Parallel()
	const alone = "PLANWRIGHT_CMD_FIXTURE_IGNORED_SIGNAL"
	if os.Getenv(alone) != "" {
		signal.Ignore(syscall.SIGHUP)
		got := notIgnored(os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
		if slices.Contains(got, os.Signal(syscall.SIGHUP)) || !slices.Contains(got, os.Signal(syscall.SIGTERM)) {
			t.Errorf("the broker would handle %v", got)
		}
		return
	}
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	c := exec.CommandContext(t.Context(), self, "-test.v", "-test.run=^"+t.Name()+"$")
	c.Env = append(os.Environ(), alone+"=1")
	if out, err := c.CombinedOutput(); err != nil || !strings.Contains(string(out), "--- PASS: "+t.Name()) {
		t.Errorf("%v: %s", err, out)
	}
}

// The verbs that read no worktree run through the broker too: an excerpt of
// a file in the session's worktree comes back as the body prints it.
func TestABrokeredExcerptRuns(t *testing.T) {
	b := newBroker(t)
	b.serve(t)
	t.Setenv(recordSpool, b.spool)
	if err := os.WriteFile(filepath.Join(b.wt, "out.txt"), []byte("the test output\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"excerpt", "out.txt"}, {"args-digest", "a b"}} {
		var out, errw bytes.Buffer
		if rc := run(t.Context(), append([]string{"step-record"}, args...), fixed, &out, &errw); rc != exitOK || out.Len() == 0 {
			t.Errorf("brokered %s: exit %d, %q, %q", args[0], rc, out.String(), errw.String())
		}
	}
}
