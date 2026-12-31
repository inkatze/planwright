package proc

import (
	"bufio"
	"context"
	"errors"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"slices"
	"syscall"
	"testing"
	"time"
)

const fixtureEnv = "PLANWRIGHT_PROC_FIXTURE"

// later is after any process of the host started, so none that shows nothing
// makes an answer unclear.
var later = time.Date(9999, 1, 1, 0, 0, 0, 0, time.UTC)

// TestMain runs this test binary as a fixture process, which says it is up
// and then waits for a signal nothing sends.
func TestMain(m *testing.M) {
	if os.Getenv(fixtureEnv) == "" {
		os.Exit(m.Run())
	}
	c := make(chan os.Signal, 1)
	signal.Notify(c, syscall.SIGUSR1)
	if _, err := os.Stdout.WriteString("up\n"); err != nil {
		os.Exit(1)
	}
	<-c
}

// child starts a fixture process in dir and waits until it is up.
func child(t *testing.T, dir string) *exec.Cmd {
	t.Helper()
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	c := exec.CommandContext(context.Background(), self)
	c.Dir, c.Env = dir, append(os.Environ(), fixtureEnv+"=child")
	out, err := c.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		// Both fail for a process the test already ended.
		_ = c.Process.Kill()
		_ = c.Wait()
	})
	if line, err := bufio.NewReader(out).ReadString('\n'); err != nil || line != "up\n" {
		t.Fatalf("the fixture process said %q: %v", line, err)
	}
	return c
}

func info(t *testing.T, pid int) Info {
	t.Helper()
	in, err := System{}.Read(pid)
	if err != nil {
		t.Fatal(err)
	}
	return in
}

// REQ-F1.3, REQ-F1.5: a process is its pid and its start time together.
func TestAProcessIsItsPidAndItsStart(t *testing.T) {
	c := child(t, t.TempDir())
	in := info(t, c.Process.Pid)
	if in.PID != c.Process.Pid || in.PPID != os.Getpid() || in.UID != os.Getuid() || in.Start == "" || in.Zombie {
		t.Errorf("read %+v", in)
	}
	if s := Check(System{}, in.ID); s != Alive {
		t.Errorf("a running process is %s", s)
	}
	reused := ID{PID: in.PID, Start: in.Start + "0"}
	if s := Check(System{}, reused); s != Exited {
		t.Errorf("another start time under the same pid is %s", s)
	}
	if err := (System{}).Signal(reused, syscall.SIGKILL); !errors.Is(err, ErrGone) {
		t.Errorf("signalling a reused pid: %v", err)
	}
	if s := Check(System{}, in.ID); s != Alive {
		t.Errorf("a refused signal reached the process: %s", s)
	}
	if err := (System{}).Signal(in.ID, syscall.SIGKILL); err != nil {
		t.Fatal(err)
	}
	if err := c.Wait(); err == nil {
		t.Error("the process ended on its own")
	}
	if s := Check(System{}, in.ID); s != Exited {
		t.Errorf("an ended process is %s", s)
	}
	if err := (System{}).Signal(in.ID, syscall.SIGKILL); !errors.Is(err, ErrGone) {
		t.Errorf("signalling an ended process: %v", err)
	}
}

// A process that exited and is not yet reaped has exited.
func TestAnUnreapedProcessHasExited(t *testing.T) {
	c := child(t, t.TempDir())
	in := info(t, c.Process.Pid)
	if err := c.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	for !info(t, in.PID).Zombie {
		runtime.Gosched()
	}
	if s := Check(System{}, in.ID); s != Exited {
		t.Errorf("an unreaped process is %s", s)
	}
}

// A pid of 1 or below is never read, and never signalled.
func TestProtectedPidsAreRefused(t *testing.T) {
	for _, pid := range []int{1, 0, -1, -os.Getpid()} {
		if _, err := (System{}).Read(pid); !errors.Is(err, ErrProtected) {
			t.Errorf("read %d: %v", pid, err)
		}
		if err := (System{}).Signal(ID{PID: pid, Start: "x"}, syscall.Signal(0)); !errors.Is(err, ErrProtected) {
			t.Errorf("signal %d: %v", pid, err)
		}
		if s := Check(System{}, ID{PID: pid, Start: "x"}); s != Unclear {
			t.Errorf("pid %d is %s", pid, s)
		}
		if _, known := (System{}).Env(pid, "HOME"); known {
			t.Errorf("read the environment of %d", pid)
		}
	}
	if s := Check(System{}, ID{PID: os.Getpid()}); s != Unclear {
		t.Errorf("a record with no start time is %s", s)
	}
}

// failing is a process table that cannot answer.
type failing struct{}

func (failing) Read(int) (Info, error) { return Info{}, errors.New("no answer") }

func TestAnUnreadableProcessIsUnclear(t *testing.T) {
	if s := Check(failing{}, ID{PID: 4242, Start: "x"}); s != Unclear {
		t.Errorf("an unreadable process is %s", s)
	}
}

// What holds a directory open is a working directory or an open file in it. A
// process in a directory whose name only begins the same does not.
func TestWhatHoldsADirectoryOpen(t *testing.T) {
	root := t.TempDir()
	dir, beside := filepath.Join(root, "work"), filepath.Join(root, "work-two")
	for _, d := range []string{filepath.Join(dir, "sub"), beside} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	in, out := child(t, filepath.Join(dir, "sub")).Process.Pid, child(t, beside).Process.Pid
	held, err := System{}.Holding(t.Context(), dir, later)
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(held, []int{in}) {
		t.Errorf("held by %v, want %d and not %d", held, in, out)
	}
	f, err := os.Create(filepath.Join(dir, "open"))
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if held, err = (System{}).Holding(t.Context(), dir, later); err != nil || !slices.Contains(held, os.Getpid()) {
		t.Errorf("an open file: held by %v, %v", held, err)
	}
	if _, err := (System{}).Holding(t.Context(), filepath.Join(root, "none"), later); err == nil {
		t.Error("a directory that is not there is held by nothing")
	}
}

// The list holds this user's processes, and a process's marker is read from
// the environment it started with.
func TestTheListAndTheMarker(t *testing.T) {
	pid := child(t, t.TempDir()).Process.Pid
	all, err := System{}.List()
	if err != nil {
		t.Fatal(err)
	}
	if !slices.ContainsFunc(all, func(in Info) bool { return in.PID == pid && in.PGID == syscall.Getpgrp() }) {
		t.Errorf("the list leaves out %d", pid)
	}
	if v, known := (System{}).Env(pid, fixtureEnv); !known || v != "child" {
		t.Errorf("the marker reads %q, %t", v, known)
	}
	if v, known := (System{}).Env(pid, "PLANWRIGHT_PROC_ABSENT"); !known || v != "" {
		t.Errorf("an absent variable reads %q, %t", v, known)
	}
}
