package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"golang.org/x/sys/unix"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/sessions"
	"github.com/inkatze/planwright/core/internal/store"
)

// fleetHost is a fixture host: a store, a fleet home and an install whose scripts
// are this repository's but the few that would reach past the fixture.
type fleetHost struct {
	t                *testing.T
	root, dir, fleet string
	// pushed is where the notification seam writes what it is given.
	pushed string
	clock  still
	// worker is the handle of the last worker made by exited, pid the number of
	// its process, and found what there was of it when the last call began.
	worker string
	pid    int
	found  string
}

// still is a clock only the test moves, which it never does while a call runs.
// A call that waits for a process to end, in steps no longer than step, fails
// the test there; the bounds a call sets are longer, and never pass.
type still struct {
	*clock.Fake
	// fail does not return.
	fail func()
}

// step is no shorter than the sessions package's poll: a longer poll would hang
// a test here instead of failing it.
const step = 100 * time.Millisecond

func (s still) After(d time.Duration) <-chan time.Time {
	if d <= step {
		s.fail()
	}
	return s.Fake.After(d)
}

// look notes the processes in the group of the worker made by exited or with
// its handle. A call signals them before it waits, so they are read before it.
func (h *fleetHost) look() {
	h.t.Helper()
	if h.worker == "" {
		return
	}
	all, err := proc.System{}.List()
	h.must(err)
	h.found = fmt.Sprintf("%+v", slices.DeleteFunc(all, func(p proc.Info) bool {
		marker, _ := proc.System{}.Env(p.PID, sessions.HandleVar)
		return p.PGID != h.pid && marker != h.worker
	}))
}

// waits is what a call that waits fails with.
func (h *fleetHost) waits() string {
	return fmt.Sprintf("a call waits for a process to end; of the worker %q (pid %d) it began with %s", h.worker, h.pid, h.found)
}

func newHost(t *testing.T) *fleetHost {
	t.Helper()
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	h := &fleetHost{t: t, root: filepath.Join(base, "install"), dir: filepath.Join(base, "store"), fleet: filepath.Join(base, "fleet"),
		pushed: filepath.Join(base, "pushed")}
	h.clock = still{clock.NewFake(fixed.Now()), func() { t.Fatal(h.waits()) }}
	for _, d := range []string{filepath.Join(h.root, "scripts"), h.fleet} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	scripts, err := os.ReadDir(filepath.Join(repo(t), "scripts"))
	if err != nil {
		t.Fatal(err)
	}
	stubs := map[string]string{
		"resolve-config-knob.sh": `case "$*" in
*core_collection_interval*) echo 15m ;; *core_collection_raise_after*) echo 16 ;; *core_collection_idle*) echo 1d ;;
*request_*hold*|*request_handover_refusal*) echo shadow ;; *core_redelivery_interval*) echo 5m ;; *escalation_window*) echo 15m ;; *escalation_hub*) echo none ;; *duration*) echo 5s ;; *) echo 7 ;; esac`,
		"mc-program.sh":              `case "$1" in list) printf 'alpha\nbeta\n' ;; get) echo '` + base + `/home' ;; esac`,
		"resolve-installed-roots.sh": `echo "$2"`,
		"fleet-attention.sh":         `[ ! -e '` + h.pushed + `.refuse' ] || exit 1; printf '%s\n' "$*" >>'` + h.pushed + `'`,
	}
	for _, f := range scripts {
		if _, stub := stubs[f.Name()]; !stub {
			if err := os.Symlink(filepath.Join(repo(t), "scripts", f.Name()), filepath.Join(h.root, "scripts", f.Name())); err != nil {
				t.Fatal(err)
			}
		}
	}
	for name, body := range stubs {
		if err := os.WriteFile(filepath.Join(h.root, "scripts", name), []byte("#!/bin/sh\n"+body+"\n"), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink(filepath.Join(repo(t), "config"), filepath.Join(h.root, "config")); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PLANWRIGHT_FLEET_STATE_DIR", h.fleet)
	return h
}

func (h *fleetHost) open() *store.Store {
	h.t.Helper()
	freshStore(h.t, h.dir, h.clock, storeSnapshots)
	s, _, err := openSessions(h.t.Context(), h.clock, h.dir)
	h.must(err)
	h.t.Cleanup(func() { h.must(s.Close()) })
	return s
}

func (h *fleetHost) must(err error) {
	h.t.Helper()
	if err != nil {
		h.t.Fatal(err)
	}
}

// turnOn turns the fixture's session path on, writing the store itself.
func (h *fleetHost) turnOn() {
	h.t.Helper()
	h.open()
	_, err := storeDB(h.t, h.dir).ExecContext(h.t.Context(), "INSERT INTO live_switches (slice, state, at, version) VALUES (?,'on',0,?)",
		sessions.Slice.Name, "code "+sessions.Code)
	h.must(err)
}

func (h *fleetHost) run(clk clock.Clock, args ...string) (rc int, out, errw string) {
	h.t.Helper()
	h.look()
	var o, e bytes.Buffer
	rc = run(h.t.Context(), append(args, "--store", h.dir, "--root", h.root), clk, &o, &e)
	return rc, o.String(), e.String()
}

// want runs a command that must succeed and gives what it printed.
func (h *fleetHost) want(clk clock.Clock, args ...string) string {
	h.t.Helper()
	rc, out, errw := h.run(clk, args...)
	if rc != exitOK {
		h.t.Fatalf("%v: exit %d: %s", args, rc, errw)
	}
	return out
}

// turns stands in for the starting of a turn: each is made in this process,
// at once, and counted.
func (h *fleetHost) turns() *int {
	h.t.Helper()
	n, was := new(int), startTurn
	startTurn = func(root, dir string) error {
		*n++
		if root != h.root || dir != h.dir {
			h.t.Errorf("a turn was started for %s over %s", root, dir)
		}
		h.want(h.clock, "sessions", "turn")
		return nil
	}
	h.t.Cleanup(func() { startTurn = was })
	return n
}

// call makes a tool call in a session of program beta and gives what the hook
// said.
func (h *fleetHost) call() (out, errw string) {
	h.t.Helper()
	var rc int
	feed(strings.NewReader(payload("Read", `{"file_path":"/w/unit/a"}`)), func() {
		rc, out, errw = h.run(h.clock, "hook", "pretooluse")
	})
	if rc != exitOK {
		h.t.Fatalf("the hook exited %d: %s", rc, errw)
	}
	return out, errw
}

func (h *fleetHost) pushes() []string {
	h.t.Helper()
	b, err := os.ReadFile(h.pushed)
	if os.IsNotExist(err) {
		return nil
	}
	h.must(err)
	return strings.Split(strings.TrimSpace(string(b)), "\n")
}

// exited registers a worker whose process was the test's own and has exited,
// and gives its handle. A collection ends processes of this user by the handle
// they carry, whoever started them, so it is one no other process has, those of
// another package's tests included.
func (h *fleetHost) exited() string {
	h.t.Helper()
	id := "w-" + rand.Text()
	l := startLoop(h.t)
	h.worker, h.pid = id, l.pid
	register := exec.CommandContext(h.t.Context(), filepath.Join(h.root, "scripts", "fleet-state-shell.sh"),
		"register", id, "alpha", "--backend", "stream-json", "--death-handle", "process "+strconv.Itoa(l.pid))
	if out, err := register.CombinedOutput(); err != nil {
		h.t.Fatalf("%v: %s", err, out)
	}
	h.must((proc.System{}).Signal(identity(h.t, l.pid), syscall.SIGKILL))
	<-l.ended
	return id
}

// closed says whether the registry's last line is a closed one.
func (h *fleetHost) closed() bool {
	h.t.Helper()
	b, err := os.ReadFile(filepath.Join(h.fleet, "registry"))
	h.must(err)
	return strings.HasSuffix(strings.TrimSpace(string(b)), "closed")
}

// ask makes a prompt of a worker of alpha wait, beside a session of beta.
func (h *fleetHost) ask() {
	h.t.Helper()
	s := h.open()
	h.must(s.PutSession(h.t.Context(), store.Session{ID: workerID, Type: "headless-worker", Program: "beta"}))
	h.must(s.LaunchSession(h.t.Context(), store.Session{ID: "mc", Type: "mission-control", Program: "alpha"}, store.Launch{}))
	h.must(s.LaunchSession(h.t.Context(), store.Session{ID: "asker", Type: "headless-worker", Program: "alpha"}, store.Launch{Launcher: "mc"}))
	_, err := s.Raise(h.t.Context(), store.Routing{Timer: 15 * time.Minute}, "p", store.KindPrompt, "asker", "the question's own words")
	h.must(err)
}

// REQ-F1.7, REQ-E1.15: a program's due escalation fires at a core call of
// another program's session, which is shown nothing of it, and one the
// notification seam refused is made at the next turn.
func TestADueTimerFiresAtAnotherProgramsCall(t *testing.T) {
	h := newHost(t)
	h.turnOn()
	h.ask()
	turns := h.turns()
	silent := func(when string, made, pushed int) {
		t.Helper()
		if out, errw := h.call(); out != "" || errw != "" {
			t.Errorf("%s: the call was shown %q and %q", when, out, errw)
		}
		if *turns != made || len(h.pushes()) != pushed {
			t.Errorf("%s: %d turns and pushes %q, want %d and %d", when, *turns, h.pushes(), made, pushed)
		}
	}
	silent("before the timer", 1, 0)
	silent("before the timer, again", 1, 0)
	h.clock.Advance(15 * time.Minute)
	h.must(os.WriteFile(h.pushed+".refuse", nil, 0o600))
	was := startTurn
	startTurn = func(string, string) error {
		*turns++
		if rc, _, errw := h.run(h.clock, "sessions", "turn"); rc != exitFailed || !strings.Contains(errw, "pushing p to the operator") {
			t.Errorf("a turn whose push was refused exited %d: %s", rc, errw)
		}
		return nil
	}
	silent("at the timer, the seam refusing", 2, 0)
	startTurn = was
	h.must(os.Remove(h.pushed + ".refuse"))
	h.clock.Advance(5*time.Minute - time.Second)
	silent("before it may be tried again", 2, 0)
	h.clock.Advance(time.Second)
	silent("when it may", 3, 1)
	h.clock.Advance(15 * time.Minute)
	silent("later", 4, 1)
	got := h.pushes()[0]
	if !strings.Contains(got, "asker") || !strings.Contains(got, "alpha") || strings.Contains(got, "own words") {
		t.Errorf("the operator was pushed %q", got)
	}
}

// REQ-F1.7: with service mode on as well, a push the core's turn made is not
// made again by service mode's own.
func TestAPushIsMadeOnceUnderBothSwitches(t *testing.T) {
	h := newHost(t)
	h.turnOn()
	h.ask()
	h.turns()
	h.clock.Advance(15 * time.Minute)
	h.call()
	if got := h.pushes(); len(got) != 1 {
		t.Fatalf("the turn pushed %q, want one", got)
	}
	s, rt := h.open(), store.Routing{Timer: 15 * time.Minute, Redeliver: 5 * time.Minute}
	for range 2 {
		h.must(service.Pass(h.t.Context(), s, rt, nil))
		h.must(service.Push(h.t.Context(), s, rt, func(_ context.Context, _, text string) error {
			t.Errorf("service mode pushed %q again", text)
			return nil
		}))
		h.clock.Advance(5 * time.Minute)
	}
}

// REQ-F1.7: nor is one service mode made made again by the turn, and one that
// failed there waits for its interval whoever tries it next.
func TestATurnPushesWhatServiceModeDidNot(t *testing.T) {
	for _, taken := range []bool{true, false} {
		h := newHost(t)
		h.turnOn()
		h.ask()
		h.turns()
		h.clock.Advance(15 * time.Minute)
		s, rt := h.open(), store.Routing{Timer: 15 * time.Minute, Redeliver: 5 * time.Minute}
		h.must(service.Pass(t.Context(), s, rt, nil))
		err := service.Push(t.Context(), s, rt, func(context.Context, string, string) error {
			if taken {
				return nil
			}
			return os.ErrPermission
		})
		if (err == nil) != taken {
			t.Fatalf("taken %t: service mode's push gave %v", taken, err)
		}
		h.call()
		if got := h.pushes(); got != nil {
			t.Errorf("taken %t: the turn pushed %q at once", taken, got)
		}
		h.clock.Advance(5 * time.Minute)
		h.call()
		if got := h.pushes(); (len(got) == 1) == taken || len(got) > 1 {
			t.Errorf("taken %t: an interval later the turn had pushed %q", taken, got)
		}
	}
}

// What the collection and the event gate log is trimmed with the events.
func TestTheLogsOfTheSessionPathAreTrimmed(t *testing.T) {
	h := newHost(t)
	set, err := readService(t.Context(), h.clock, h.root, h.dir)
	h.must(err)
	for _, table := range []string{"collections", "event_drops"} {
		if got := set.Retention[table]; got != set.Retention["events"] || got.MaxRows < 1 || got.MaxAge <= 0 {
			t.Errorf("%s is kept by %+v", table, got)
		}
	}
}

// REQ-H1.5, REQ-H1.7: in the session path's trial a call sets off a look that
// logs what it would collect and acts on nothing, an overdue escalation
// included, and with the kill switch thrown no call sets one off.
func TestATrialsCallSetsOffALookThatOnlyLogs(t *testing.T) {
	h := newHost(t)
	id := h.exited()
	h.ask()
	s := h.open()
	turns := h.turns()
	look := func(when string, made, logged int) {
		t.Helper()
		if out, errw := h.call(); out != "" || errw != "" {
			t.Errorf("%s: the call was shown %q and %q", when, out, errw)
		}
		all, err := s.Collections(t.Context(), time.Unix(0, 0))
		h.must(err)
		n := 0
		for _, c := range all {
			if c.Outcome == store.Collected {
				t.Errorf("%s: logged %+v", when, c)
			}
			if c.Session == id && c.Outcome == store.WouldCollect {
				n++
			}
		}
		if *turns != made || n != logged {
			t.Errorf("%s: %d turns and %d looks logged, want %d and %d", when, *turns, n, made, logged)
		}
		if h.closed() || h.pushes() != nil {
			t.Errorf("%s: the trial closed the line (%t) or pushed %q", when, h.closed(), h.pushes())
		}
	}
	h.clock.Advance(48 * time.Hour)
	look("at the first call", 1, 1)
	look("at the next call", 1, 1)
	h.clock.Advance(15 * time.Minute)
	look("an interval later", 2, 2)
	_, err := storeDB(t, h.dir).ExecContext(t.Context(), "INSERT INTO kill_switch (id,thrown,approval,at) VALUES (1,1,'rec',0)")
	h.must(err)
	h.clock.Advance(48 * time.Hour)
	look("with the kill switch thrown", 2, 2)
	h.turnOn()
	look("with the kill switch thrown over a switch turned on", 2, 2)
}

// A turn that cannot be started is said on the hook's stderr and fails
// nothing: the call's answer stands.
func TestATurnThatCannotStartFailsNoCall(t *testing.T) {
	h := newHost(t)
	h.turnOn()
	was := startTurn
	t.Cleanup(func() { startTurn = was })
	startTurn = func(string, string) error { return os.ErrPermission }
	if out, errw := h.call(); out != "" || !strings.Contains(errw, "the core's turn") {
		t.Errorf("the call was shown %q and %q", out, errw)
	}
}

// The turn a call starts leads a session of its own, names the store and root
// it serves and carries no worker's handle.
func TestAStartedTurnIsNobodys(t *testing.T) {
	dir := t.TempDir()
	fifo := filepath.Join(dir, "said")
	if err := syscall.Mkfifo(fifo, 0o600); err != nil {
		t.Fatal(err)
	}
	exe := filepath.Join(dir, "planwright")
	hold := filepath.Join(dir, "hold")
	if err := syscall.Mkfifo(hold, 0o600); err != nil {
		t.Fatal(err)
	}
	// Held open and written to however the test ends, so the stub ends too.
	release, err := os.OpenFile(hold, os.O_RDWR, 0)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := release.WriteString("go\n"); err != nil {
			t.Error(err)
		}
	})
	body := "#!/bin/sh\necho \"$$ ${" + sessions.HandleVar + "-unset} $*\" >'" + fifo + "'\nread -r _ <'" + hold + "'\n"
	if err := os.WriteFile(exe, []byte(body), 0o700); err != nil {
		t.Fatal(err)
	}
	was := executablePath
	t.Cleanup(func() { executablePath = was })
	executablePath = func() (string, error) { return exe, nil }
	t.Setenv(sessions.HandleVar, "w1")
	if err := detachTurn("/install", dir); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(fifo)
	if err != nil {
		t.Fatal(err)
	}
	pid, rest, _ := strings.Cut(strings.TrimSpace(string(b)), " ")
	if want := "unset sessions turn --root /install --store " + dir; rest != want {
		t.Errorf("started as %q, want %q", rest, want)
	}
	n, err := strconv.Atoi(pid)
	if err != nil || n == os.Getpid() {
		t.Fatalf("the turn's pid reads as %q", pid)
	}
	if led, err := unix.Getsid(n); err != nil || led != n {
		t.Errorf("the turn is in session %d, %v, not one of its own", led, err)
	}
}

// loop is a long-lived process of the test's own, which ends when told to.
type loop struct {
	pid   int
	ended chan struct{}
}

func startLoop(t *testing.T) *loop {
	t.Helper()
	return lead(t, exec.CommandContext(t.Context(), "/bin/sh", "-c", "echo up; read -r _"))
}

// lingerFixture is the variable that makes this test binary linger.
const lingerFixture = "PLANWRIGHT_CMD_FIXTURE_LINGER"

// linger is a process that ends with its input.
func linger() {
	fmt.Println("up")
	_, _ = io.Copy(io.Discard, os.Stdin)
}

// lead starts a command that says when it is up and ends with its input, in a
// process group of its own.
func lead(t *testing.T, c *exec.Cmd) *loop {
	t.Helper()
	c.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	in, err := c.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := c.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	if _, err := bufio.NewReader(out).ReadString('\n'); err != nil {
		t.Fatal(err)
	}
	l := &loop{pid: c.Process.Pid, ended: make(chan struct{})}
	go func() {
		_ = c.Wait()
		close(l.ended)
	}()
	t.Cleanup(func() {
		_ = in.Close()
		<-l.ended
	})
	return l
}

// until is a clock whose waits pass once the loop has ended.
type until struct {
	*clock.Fake
	l *loop
}

func (u until) After(time.Duration) <-chan time.Time {
	c := make(chan time.Time, 1)
	go func() {
		<-u.l.ended
		c <- u.Now()
	}()
	return c
}

func (l *loop) runs() bool {
	select {
	case <-l.ended:
		return false
	default:
		return true
	}
}

// REQ-F1.7: a move ends the recorded loop of the old install and prints it,
// only once the session path decides, and the doctor prints each program's
// recorded processes with their roots, or that it has none.
func TestALoopIsRecordedPrintedAndMoved(t *testing.T) {
	h := newHost(t)
	l := startLoop(t)
	pid := strconv.Itoa(l.pid)
	old := t.TempDir()
	var errs bytes.Buffer
	if rc := run(t.Context(), []string{"sessions", "record", "--program", "alpha", "--kind", "loop", "--name", "ci", "--pid", pid,
		"--store", h.dir, "--root", old}, h.clock, io.Discard, &errs); rc != exitOK {
		t.Fatalf("the record exited %d: %s", rc, errs.String())
	}
	at, err := filepath.EvalSymlinks(old)
	h.must(err)
	want := "process\talpha\tloop\tci\t" + pid + "\talive\t" + at + "\nprocesses\tbeta\tnone\n"
	if got := h.want(h.clock, "doctor", "processes"); got != want {
		t.Errorf("the doctor printed %q, want %q", got, want)
	}
	clk := until{h.clock.Fake, l}
	if out := h.want(clk, "sessions", "move", "--program", "alpha"); out != "" || !l.runs() {
		t.Fatalf("with the switch off the move printed %q; the loop runs: %t", out, l.runs())
	}
	h.turnOn()
	if out := h.want(clk, "sessions", "move", "--program", "beta"); out != "" || !l.runs() {
		t.Fatalf("another program's move printed %q; the loop runs: %t", out, l.runs())
	}
	if got, want := h.want(clk, "sessions", "move", "--program", "alpha"), "ended\tloop\tci\t"+pid+"\n"; got != want || l.runs() {
		t.Errorf("the move printed %q, want %q; the loop runs: %t", got, want, l.runs())
	}
	if got, want := h.want(h.clock, "doctor", "processes"), "processes\talpha\tnone\nprocesses\tbeta\tnone\n"; got != want {
		t.Errorf("the doctor then printed %q, want %q", got, want)
	}
}

// REQ-F1.5, REQ-H1.5: a turn takes the registry in and collects the worker
// whose process exited, closing its line; in its trial it logs that alone.
func TestATurnCollectsAWorkerWhoseProcessExited(t *testing.T) {
	h := newHost(t)
	id := h.exited()
	s := h.open()
	logged := func(want string) {
		t.Helper()
		h.want(h.clock, "sessions", "turn")
		got, err := s.Collections(t.Context(), h.clock.Now())
		h.must(err)
		if len(got) != 1 || got[0].Session != id || got[0].Outcome != want {
			t.Errorf("logged %+v, want %s %s", got, id, want)
		}
		h.clock.Advance(15 * time.Minute)
	}
	logged(store.WouldCollect)
	if h.closed() {
		t.Error("a trial closed the worker's line")
	}
	h.turnOn()
	logged(store.Collected)
	if !h.closed() {
		t.Error("the collected worker's line is still open")
	}
}

// A turn that finds a process of the worker's still running waits for its end,
// which fails the test with that process named.
func TestATurnThatWaitsForAProcessNamesIt(t *testing.T) {
	h := newHost(t)
	h.turnOn()
	id := h.exited()
	self, err := os.Executable()
	h.must(err)
	// Not startLoop's shell: macOS does not show the environment of its own.
	c := exec.CommandContext(t.Context(), self)
	c.Env = append(os.Environ(), lingerFixture+"=1", sessions.HandleVar+"="+id)
	l := lead(t, c)
	said := make(chan string, 1)
	h.clock.fail = func() { said <- h.waits(); runtime.Goexit() }
	go func() {
		defer close(said)
		h.run(h.clock, "sessions", "turn")
	}()
	why := <-said
	if !strings.Contains(why, fmt.Sprintf("{PID:%d ", l.pid)) {
		t.Errorf("the wait was said to be %q, want pid %d", why, l.pid)
	}
	// Closed once the turn has let go of the store.
	<-said
}

// REQ-F1.7: a turn raises a recorded process that runs from a root other than
// the installed one, and a collection setting that cannot be read stops only
// the collection.
func TestATurnRaisesAStray(t *testing.T) {
	h := newHost(t)
	h.turnOn()
	l := startLoop(t)
	var errs bytes.Buffer
	if rc := run(t.Context(), []string{"sessions", "record", "--program", "alpha", "--kind", "loop", "--name", "ci", "--pid", strconv.Itoa(l.pid),
		"--store", h.dir, "--root", t.TempDir()}, h.clock, io.Discard, &errs); rc != exitOK {
		t.Fatalf("the record exited %d: %s", rc, errs.String())
	}
	knob := filepath.Join(h.root, "scripts", "resolve-config-knob.sh")
	b, err := os.ReadFile(knob)
	h.must(err)
	h.must(os.WriteFile(knob, []byte(strings.Replace(string(b), "echo 1d", "echo soon", 1)), 0o755))
	if rc, _, errw := h.run(h.clock, "sessions", "turn"); rc != exitFailed || !strings.Contains(errw, "core_collection_idle") {
		t.Errorf("the turn exited %d: %s", rc, errw)
	}
	it, err := h.open().Item(t.Context(), "process:stray:1")
	h.must(err)
	if !strings.Contains(it.Body, "ci") || !l.runs() {
		t.Errorf("raised %+v; the loop runs: %t", it, l.runs())
	}
}

func identity(t *testing.T, pid int) proc.ID {
	t.Helper()
	in, err := proc.System{}.Read(pid)
	if err != nil {
		t.Fatal(err)
	}
	return in.ID
}

// A sessions call that is not whole is refused, and changes nothing.
func TestAMalformedSessionsCallIsRefused(t *testing.T) {
	h := newHost(t)
	for name, c := range map[string]struct {
		args []string
		rc   int
	}{
		"no verb":                   {nil, exitUsage},
		"an unknown verb":           {[]string{"end"}, exitUsage},
		"a stray argument":          {[]string{"turn", "now"}, exitUsage},
		"a flag of another verb":    {[]string{"turn", "--program", "alpha"}, exitUsage},
		"a move of no program":      {[]string{"move"}, exitUsage},
		"a record without its pid":  {[]string{"record", "--program", "alpha", "--kind", "loop", "--name", "ci"}, exitUsage},
		"a record of no known kind": {[]string{"record", "--program", "alpha", "--kind", "session", "--name", "ci", "--pid", strconv.Itoa(os.Getpid())}, exitFailed},
		"a record of init":          {[]string{"record", "--program", "alpha", "--kind", "loop", "--name", "ci", "--pid", "1"}, exitFailed},
	} {
		args := append([]string{"sessions"}, c.args...)
		var o, e bytes.Buffer
		if len(c.args) > 0 {
			args = append([]string{"sessions", c.args[0], "--store", h.dir, "--root", h.root}, c.args[1:]...)
		}
		if rc := run(t.Context(), args, h.clock, &o, &e); rc != c.rc || o.String() != "" || e.String() == "" {
			t.Errorf("%s: exit %d, want %d; printed %q and %q", name, rc, c.rc, o.String(), e.String())
		}
	}
	if got := h.want(h.clock, "doctor", "processes"); strings.Contains(got, "process\t") {
		t.Errorf("a refused call recorded %q", got)
	}
}

// REQ-B1.6: the rebuild takes in the exports of a lost store and the worker
// registry, and only into an empty store.
func TestTheRebuildVerbFillsAnEmptyStore(t *testing.T) {
	h := newHost(t)
	old := h.open()
	h.must(old.PutRule(t.Context(), "r-1", "a rule"))
	h.must(os.WriteFile(filepath.Join(h.fleet, "registry"), []byte("1\tw\talpha:task-1\tmission-control:alpha\tstream-json\t-\tnone\n"), 0o600))
	lost := h.dir
	h.dir = filepath.Join(t.TempDir(), "store")
	if rc, _, _ := h.run(h.clock, "sessions", "rebuild"); rc != exitUsage {
		t.Errorf("a rebuild from nowhere: exit %d", rc)
	}
	h.want(h.clock, "sessions", "rebuild", "--from", lost)
	w, err := h.open().Worker(t.Context(), "w")
	if err != nil || w == nil || w.Scope != "alpha:task-1" || w.OwnerRole != "alpha" || w.State != store.ShadowState {
		t.Errorf("the worker came back as %+v, %v", w, err)
	}
	if rc, _, errw := h.run(h.clock, "sessions", "rebuild", "--from", lost); rc != exitFailed || !strings.Contains(errw, "empty store") {
		t.Errorf("a second rebuild: exit %d, %s", rc, errw)
	}
}
