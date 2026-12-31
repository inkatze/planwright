package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/store"
)

// A handover is taken once, by the process and the exec it was left for.
func TestAHandoverIsForOneExecAlone(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	at := filepath.Join(dir, handoverName)
	gone := func(when string) {
		t.Helper()
		if _, err := os.Lstat(at); !errors.Is(err, os.ErrNotExist) {
			t.Errorf("%s the handover is still there: %v", when, err)
		}
	}
	workers := []service.Handover{{Session: "w1", PID: 7, In: 70, Out: 71, Queue: []string{"later"}}}
	nonce, err := leaveHandover(dir, workers)
	if err != nil {
		t.Fatal(err)
	}
	if st, err := os.Stat(at); err != nil || st.Mode().Perm() != 0o600 {
		t.Errorf("the handover's mode is %v, %v", st.Mode(), err)
	}
	if got, err := takeHandover(dir, nonce); err != nil || !reflect.DeepEqual(got, workers) {
		t.Errorf("took %+v, %v, want %+v", got, err, workers)
	}
	gone("once taken")
	if _, err := takeHandover(dir, nonce); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("taken twice: %v", err)
	}

	left := func(h handover) string {
		b, err := json.Marshal(h)
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	for name, body := range map[string]string{
		"another exec's":    left(handover{PID: os.Getpid(), Nonce: "other", Workers: workers}),
		"another process's": left(handover{PID: os.Getpid() + 1, Nonce: "mine", Workers: workers}),
		"a cut-off":         `{"pid":`,
	} {
		writeFile(t, at, body)
		if got, err := takeHandover(dir, "mine"); err == nil || got != nil {
			t.Errorf("%s handover was taken: %+v", name, got)
		}
		gone(name + " file refused,")
	}

	elsewhere := filepath.Join(t.TempDir(), "elsewhere")
	writeFile(t, elsewhere, left(handover{PID: os.Getpid(), Nonce: "mine", Workers: workers}))
	if err := os.Symlink(elsewhere, at); err != nil {
		t.Fatal(err)
	}
	if got, err := takeHandover(dir, "mine"); err == nil {
		t.Errorf("a link was followed to %+v", got)
	}
	if _, err := leaveHandover(dir, workers); err != nil {
		t.Errorf("a handover was not left in a link's place: %v", err)
	}
	if b, err := os.ReadFile(elsewhere); err != nil || !strings.Contains(string(b), `"nonce":"mine"`) {
		t.Errorf("the link's target was written: %s, %v", b, err)
	}
}

// An install is moved to once its own launcher runs the version its manifest
// names.
func TestAnInstallIsProvedByItsLauncher(t *testing.T) {
	root := t.TempDir()
	if v, err := manifestVersion(root); err == nil {
		t.Errorf("no manifest reads as version %q", v)
	}
	writeFile(t, filepath.Join(root, "plugin.json"), `{"version":"2.0.0"}`)
	if v, err := manifestVersion(root); err != nil || v != "2.0.0" {
		t.Errorf("a writer-mode install is version %q, %v", v, err)
	}
	mkdir(t, filepath.Join(root, ".claude-plugin"))
	writeFile(t, filepath.Join(root, ".claude-plugin", "plugin.json"), `{"name":"planwright"}`)
	if v, err := manifestVersion(root); err == nil {
		t.Errorf("a manifest with no version reads as %q", v)
	}

	at := service.Install{Root: root, Version: "2.0.0"}
	if err := verifyInstall(t.Context(), fixed, at, ""); err == nil {
		t.Error("an install with no launcher was proved")
	}
	mkdir(t, filepath.Join(root, "libexec"))
	for said, want := range map[string]bool{
		"echo planwright 2.0.0":         true,
		"echo planwright 1.0.0":         false,
		"echo planwright 2.0.0; exit 1": false,
		// One that runs, and could not serve the store.
		`echo planwright 2.0.0; [ "$1" = --version ]`: false,
	} {
		script(t, launcherOf(root), "#!/bin/sh\n"+said+"\n")
		if err := verifyInstall(t.Context(), fixed, at, ""); (err == nil) != want {
			t.Errorf("a launcher that runs %q: %v", said, err)
		}
	}
}

// REQ-F1.4: a move that cannot be made leaves the daemon serving as it was,
// with no handover behind it.
func TestAFailedMoveLeavesTheDaemonServing(t *testing.T) {
	h := newService(t)
	h.allow(t)
	next := resolved(t, t.TempDir())
	mkdir(t, filepath.Join(next, "libexec"))
	writeFile(t, filepath.Join(next, "plugin.json"), `{"version":"2.0.0"}`)
	script(t, launcherOf(next), "#!/bin/sh\necho planwright 2.0.0\n")
	writeFile(t, filepath.Join(h.root, "scripts", "resolve-installed-roots.sh"), "echo '"+next+"'\n")

	type attempt struct{ argv, env []string }
	tried := make(chan attempt, 1)
	old := execInto
	execInto = func(_ string, argv, env []string) error {
		tried <- attempt{argv, env}
		return errors.New("a fixture refuses to exec")
	}
	t.Setenv("PLANWRIGHT_ROOT", h.root)

	ctx, cancel := context.WithCancel(context.WithoutCancel(t.Context()))
	r, w := io.Pipe()
	lines, over := make(chan string, 8), make(chan int, 1)
	var errw strings.Builder
	go func() {
		rc := run(ctx, []string{"service", "run", "--store", h.store, "--root", h.root}, h.clk, w, &errw)
		w.Close()
		over <- rc
	}()
	go func() {
		defer close(lines)
		for s := bufio.NewScanner(r); s.Scan(); {
			lines <- s.Text()
		}
	}()
	t.Cleanup(func() { cancel(); execInto = old })

	want := "serving\t" + version + "\t" + h.root
	if got := <-lines; got != want {
		t.Fatalf("the daemon said %q, want %q", got, want)
	}
	status := func() (service.Status, error) {
		res, err := service.Ask(t.Context(), fixed, h.store, time.Minute, service.Request{Op: service.OpStatus})
		if err != nil {
			return service.Status{}, err
		}
		return *res.Status, nil
	}
	// The clock moves slowly, so the bound on proving an install is not
	// what ends it.
	for calls, waiting := 0, true; waiting; calls++ {
		select {
		case got, open := <-lines:
			if !open || got != want {
				t.Fatalf("after the failed move the daemon said %q, want %q", got, want)
			}
			waiting = false
		default:
			_, _ = status()
			if calls%50 == 0 {
				h.clk.Advance(3 * time.Second)
			}
		}
	}
	got := <-tried
	if len(got.argv) != 7 || got.argv[0] != launcherOf(next) || got.argv[4] == "" ||
		!slices.Equal(slices.Delete(slices.Clone(got.argv), 4, 5)[1:], []string{"service", "run", "--handover", "--store", h.store}) {
		t.Errorf("the daemon would become %q", got.argv)
	}
	if slices.ContainsFunc(got.env, func(v string) bool { return strings.HasPrefix(v, "PLANWRIGHT_ROOT=") }) {
		t.Error("the old install's root is passed to the new one")
	}
	if st, err := status(); err != nil || st.Root != h.root {
		t.Errorf("after the failed move the daemon is %+v, %v", st, err)
	}
	if rc, out, errw := h.run(t, "doctor", "host"); rc != exitOK || !strings.Contains(out, "failing\tmove\tstaying on "+h.root) {
		t.Errorf("the doctor does not say why the daemon stays: exit %d, %q, %q", rc, out, errw)
	}
	if _, err := os.Lstat(filepath.Join(h.store, handoverName)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the handover was left behind: %v", err)
	}
	cancel()
	if rc := <-over; rc != exitOK || !strings.Contains(errw.String(), "staying on "+h.root) {
		t.Errorf("the daemon ended with exit %d, %q", rc, errw.String())
	}
	h.linked(t, "after a stop with the yes standing")
}

// A daemon that cannot go on after a move leaves no worker running with no one
// to read it.
func TestAWorkerHandedToNoDaemonIsEnded(t *testing.T) {
	for name, c := range map[string]struct {
		root    func(h serviceSetup) string
		rc      int
		retired bool
		// again is a new yes given once the daemon has found none, and linked
		// whether the unit's link is still there at the end.
		again, linked bool
	}{
		"with settings it cannot read": {func(serviceSetup) string { return t.TempDir() }, exitFailed, false, false, true},
		"with no root":                 {func(serviceSetup) string { return "" }, exitFailed, false, false, true},
		"with the yes withdrawn":       {func(h serviceSetup) string { return h.root }, exitOff, true, false, false},
		"with the yes given again":     {func(h serviceSetup) string { return h.root }, exitOff, true, true, true},
	} {
		h := newService(t)
		if c.again {
			h.meanwhile(t, func() { h.allow(t) })
		}
		h.open(t, func(s *store.Store) {
			if err := s.LaunchSession(t.Context(), store.Session{ID: "w1", Type: call.HeadlessWorker, Program: "alpha"}, store.Launch{}); err != nil {
				t.Fatal(err)
			}
		})
		worker := exec.CommandContext(t.Context(), "/bin/sh", "-c", "read -r line")
		worker.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
		in, err := worker.StdinPipe()
		if err != nil {
			t.Fatal(err)
		}
		out, err := worker.StdoutPipe()
		if err != nil {
			t.Fatal(err)
		}
		if err := worker.Start(); err != nil {
			t.Fatal(err)
		}
		given := service.Handover{}
		given.Session, given.PID = "w1", worker.Process.Pid
		for fd, end := range map[*int]any{&given.In: in, &given.Out: out} {
			f, ok := end.(*os.File)
			if !ok {
				t.Fatalf("the pipe is a %T", end)
			}
			if *fd, err = syscall.Dup(int(f.Fd())); err != nil {
				t.Fatal(err)
			}
		}
		nonce, err := leaveHandover(h.store, []service.Handover{given})
		if err != nil {
			t.Fatal(err)
		}
		t.Setenv("PLANWRIGHT_ROOT", "")
		h.link(t)
		var o, e strings.Builder
		rc := run(t.Context(), []string{"service", "run", "--handover", nonce, "--store", h.store, "--root", c.root(h)}, h.clk, &o, &e)
		if rc != c.rc {
			t.Errorf("%s: exit %d, %q", name, rc, e.String())
		}
		if err := syscall.Kill(worker.Process.Pid, 0); !errors.Is(err, syscall.ESRCH) {
			t.Errorf("%s: the worker still runs: %v", name, err)
			_ = worker.Process.Kill()
		}
		_ = errors.Join(in.Close(), out.Close(), worker.Wait())
		if c.linked {
			h.linked(t, name)
		} else {
			h.unlinked(t, name)
		}
		if c.retired {
			h.open(t, func(s *store.Store) {
				if at, err := s.Place(t.Context(), "w1"); err != nil || at != "" {
					t.Errorf("%s: the worker's row is still at %q, %v", name, at, err)
				}
			})
		}
	}
}

// REQ-F1.4: an install is asked whether it could serve the store before the
// daemon gives itself up to it.
func TestAnInstallSaysWhetherItCanServe(t *testing.T) {
	t.Parallel()
	h := newService(t)
	if rc, out, errw := h.run(t, "service", "check"); rc != exitOK || out != "fits\n" {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	broken := h
	broken.root = t.TempDir()
	empty := h
	empty.store = filepath.Join(t.TempDir(), "store")
	for name, h := range map[string]serviceSetup{"no settings": broken, "no store": empty} {
		if rc, _, errw := h.run(t, "service", "check"); rc != exitFailed || errw == "" {
			t.Errorf("%s: exit %d, %q", name, rc, errw)
		}
	}
	if _, err := os.Lstat(empty.store); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the check made a store: %v", err)
	}
}
