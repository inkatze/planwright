package sessions

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

const fixtureEnv = "PLANWRIGHT_SESSIONS_FIXTURE"

// alone is the mode of a fixture worker that starts nothing.
const alone = "alone"

var epoch = time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)

// TestMain runs this test binary as a fixture process: a worker that starts
// the children its mode lists, prints their pids and its own, and waits for
// a signal nothing sends.
func TestMain(m *testing.M) {
	mode := os.Getenv(fixtureEnv)
	if mode == "" {
		os.Exit(m.Run())
	}
	if err := fixture(mode); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(4)
	}
}

func fixture(mode string) error {
	if strings.Contains(mode, "deaf") {
		signal.Ignore(syscall.SIGTERM)
	}
	self, err := os.Executable()
	if err != nil {
		return err
	}
	pids := []string{strconv.Itoa(os.Getpid())}
	for child := range strings.FieldsSeq(strings.TrimPrefix(mode, "deaf")) {
		if child == alone {
			break
		}
		// stray leaves the group, other is a worker of its own, bare carries
		// no handle, and system is a program of the system's, which says
		// nothing.
		if child == "system" {
			c := exec.CommandContext(context.Background(), "/bin/sleep", "600")
			if err := c.Start(); err != nil {
				return err
			}
			pids = append(pids, strconv.Itoa(c.Process.Pid))
			continue
		}
		c := exec.CommandContext(context.Background(), self)
		c.Env = append(os.Environ(), fixtureEnv+"=deaf")
		if child == "bare" {
			c.Env = slices.DeleteFunc(c.Env, func(v string) bool { return strings.HasPrefix(v, HandleVar+"=") })
		}
		if child == "stray" {
			c.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
		}
		if child == "other" {
			c.Env = append(c.Env, HandleVar+"=another")
		}
		out, err := c.StdoutPipe()
		if err != nil {
			return err
		}
		if err := c.Start(); err != nil {
			return err
		}
		if _, err := bufio.NewReader(out).ReadString('\n'); err != nil {
			return err
		}
		pids = append(pids, strconv.Itoa(c.Process.Pid))
	}
	c := make(chan os.Signal, 1)
	signal.Notify(c, syscall.SIGUSR1)
	if _, err := fmt.Println(strings.Join(pids, " ")); err != nil {
		return err
	}
	<-c
	return nil
}

// started is a fixture worker the test started in a group of its own, and the
// processes it started.
type started struct {
	cmd    *exec.Cmd
	record store.Process
	pids   []int
	// ids are the same processes by identity, which is all a test signals by.
	ids []proc.ID
	dir string
}

// start starts a fixture worker in dir and reads what it started. Whatever is
// left of it at the test's end is killed by its identity: a child's number may
// be another process's by then.
func start(t *testing.T, dir, handle, mode string) *started {
	t.Helper()
	if mode == "" {
		t.Fatal("a fixture with no mode would run the tests again")
	}
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	c := exec.CommandContext(context.Background(), self)
	c.Dir, c.Env = dir, append(os.Environ(), fixtureEnv+"="+mode, HandleVar+"="+handle)
	c.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	out, err := c.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	s := &started{cmd: c, dir: dir}
	t.Cleanup(func() {
		for _, id := range s.ids {
			if (proc.System{}).Signal(id, syscall.SIGKILL) == nil {
				ended(id)
			}
		}
		_ = c.Process.Kill()
		_ = c.Wait()
	})
	line, err := bufio.NewReader(out).ReadString('\n')
	if err != nil {
		t.Fatalf("the fixture worker said %q: %v", line, err)
	}
	for f := range strings.FieldsSeq(line) {
		pid, err := strconv.Atoi(f)
		if err != nil || pid <= 1 {
			t.Fatalf("the fixture worker gave the pid %q", f)
		}
		// Its parent is still waiting, so a child that ended keeps its number.
		child, err := proc.System{}.Read(pid)
		if err != nil {
			t.Fatal(err)
		}
		s.pids, s.ids = append(s.pids, pid), append(s.ids, child.ID)
	}
	in, err := proc.System{}.Read(c.Process.Pid)
	if err != nil {
		t.Fatal(err)
	}
	s.record = store.Process{ID: in.ID, PGID: in.PGID, Kind: store.ProcessSession, Session: handle, Root: "/plugin/1", Seen: epoch}
	return s
}

// ended waits for a process the test signalled to end.
func ended(id proc.ID) {
	for proc.Check(proc.System{}, id) == proc.Alive {
		runtime.Gosched()
	}
}

// watched is the machine's processes, noting each signal sent, and never
// sending one a test did not start the target of.
type watched struct {
	proc.System
	mu     sync.Mutex
	allow  []proc.ID
	sent   map[proc.ID][]syscall.Signal
	refuse map[int]bool
	foul   []int
}

// Holding answers from the processes it can see into: what else runs on the
// host as the same user is no part of a test.
func (w *watched) Holding(ctx context.Context, dir string, _ time.Time) ([]int, error) {
	return w.System.Holding(ctx, dir, epoch.AddDate(100, 0, 0))
}

// Env gives no value for a process this host was not given: what else runs on
// the machine, another run of these tests included, may carry the same handles.
func (w *watched) Env(pid int, name string) (string, bool) {
	v, known := w.System.Env(pid, name)
	if !slices.ContainsFunc(w.allow, func(id proc.ID) bool { return id.PID == pid }) {
		return "", known
	}
	return v, known
}

func (w *watched) Signal(id proc.ID, sig syscall.Signal) error {
	w.mu.Lock()
	defer w.mu.Unlock()
	if !slices.Contains(w.allow, id) {
		w.foul = append(w.foul, id.PID)
		return errors.New("not a process of this test")
	}
	if w.refuse[id.PID] {
		return syscall.EPERM
	}
	if w.sent == nil {
		w.sent = map[proc.ID][]syscall.Signal{}
	}
	w.sent[id] = append(w.sent[id], sig)
	return w.System.Signal(id, sig)
}

// due is a clock on which a wait passes at once, but never before a process
// killed so far has ended.
type due struct {
	*clock.Fake
	w *watched
}

func (d due) After(time.Duration) <-chan time.Time {
	d.w.mu.Lock()
	for id, sent := range d.w.sent {
		if slices.Contains(sent, syscall.SIGKILL) {
			ended(id)
		}
	}
	d.w.mu.Unlock()
	c := make(chan time.Time, 1)
	c <- d.Now()
	return c
}

func ender(ws ...*started) (*Ender, *watched) {
	w := &watched{refuse: map[int]bool{}}
	for _, s := range ws {
		w.allow = append(w.allow, s.ids...)
	}
	return &Ender{Host: w, Clock: due{clock.NewFake(epoch), w}, Grace: time.Second}, w
}

func alive(id proc.ID) bool { return proc.Check(proc.System{}, id) == proc.Alive }

// REQ-F1.5: ending a worker ends its process, its group and what it started
// outside the group, and leaves another worker it launched alone.
func TestEndingAWorkerEndsEverythingItStarted(t *testing.T) {
	s := start(t, t.TempDir(), "w1", "group stray other")
	bystander := start(t, t.TempDir(), "w2", "group")
	e, w := ender(s, bystander)
	left, err := e.End(t.Context(), "w1", []store.Process{s.record})
	if err != nil || len(left) != 0 {
		t.Fatalf("left %v, %v", left, err)
	}
	for i, id := range s.ids {
		if want := i == 3; alive(id) != want {
			t.Errorf("process %d of the worker: alive is %t", i, !want)
		}
	}
	for _, id := range bystander.ids {
		if !alive(id) {
			t.Error("another worker's process was ended")
		}
	}
	if len(w.foul) != 0 {
		t.Errorf("signalled processes the test did not start: %v", w.foul)
	}
}

// REQ-F1.5: what a worker started is found after the worker itself exited.
func TestWhatADeadWorkerStartedIsEnded(t *testing.T) {
	s := start(t, t.TempDir(), "w1", "group stray")
	if err := s.cmd.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	ended(s.ids[0])
	e, _ := ender(s)
	if left, err := e.End(t.Context(), "w1", []store.Process{s.record}); err != nil || len(left) != 0 {
		t.Fatalf("left %v, %v", left, err)
	}
	for _, id := range s.ids[1:] {
		if alive(id) {
			t.Errorf("%d outlived the collection", id.PID)
		}
	}
}

// REQ-F1.5: what a dead worker left running is ended with the system's own
// program below it. macOS does not show that one's environment, so there it may
// be another worker's, and the leftover is named and runs on.
func TestALeftoverIsEndedWithTheSystemProgramItRuns(t *testing.T) {
	s, over := start(t, t.TempDir(), "w1", alone), start(t, t.TempDir(), "w1", "system")
	s.exit(t)
	e, w := ender(s, over)
	var want []int
	if runtime.GOOS == "darwin" {
		want = over.pids[:1]
	}
	left, err := e.End(t.Context(), "w1", []store.Process{s.record})
	if err != nil || !slices.Equal(pidsOf(left), want) || len(w.foul) != 0 {
		t.Errorf("left %v, want %v, signalled %v too, %v", pidsOf(left), want, w.foul, err)
	}
	for _, id := range over.ids {
		if alive(id) != (want != nil) {
			t.Errorf("%d runs: %t, want %t", id.PID, alive(id), want != nil)
		}
	}
}

// REQ-F1.5: a process that could not be stopped is named.
func TestAProcessThatWillNotEndIsNamed(t *testing.T) {
	s := start(t, t.TempDir(), "w1", "stray")
	e, w := ender(s)
	w.refuse[s.pids[1]] = true
	left, err := e.End(t.Context(), "w1", []store.Process{s.record})
	if err != nil {
		t.Fatal(err)
	}
	if len(left) != 1 || left[0].PID != s.pids[1] || alive(s.ids[0]) {
		t.Errorf("left %+v, want pid %d alone", left, s.pids[1])
	}
}

// REQ-F1.5: a process under the recorded pid with another start time, and
// the group it leads, are another's.
func TestAReusedPidIsNeverEnded(t *testing.T) {
	s := start(t, t.TempDir(), "", "group")
	e, w := ender(s)
	was := s.record
	was.Start += "0"
	left, err := e.End(t.Context(), "w1", []store.Process{was})
	if err != nil || len(left) != 0 || len(w.sent) != 0 || len(w.foul) != 0 {
		t.Errorf("left %v, signalled %v and %v, %v", left, w.sent, w.foul, err)
	}
}

// A worker of another run of these tests, under the same handle, is no part of
// this one.
func TestAnotherRunsWorkerIsNoPartOfATest(t *testing.T) {
	s, other := start(t, t.TempDir(), "w1", alone), start(t, t.TempDir(), "w1", alone)
	e, w := ender(s)
	left, err := e.End(t.Context(), "w1", []store.Process{s.record})
	if err != nil || len(left) != 0 || len(w.foul) != 0 || !alive(other.ids[0]) {
		t.Errorf("left %v, signalled %v, %v; the other runs: %t", left, w.foul, err, alive(other.ids[0]))
	}
}

// A caller the worker started, or runs inside, is never ended, and says so.
func TestTheCallerIsNeverEnded(t *testing.T) {
	in, err := proc.System{}.Read(os.Getpid())
	if err != nil {
		t.Fatal(err)
	}
	e, w := ender()
	_, err = e.End(t.Context(), "w1", []store.Process{{ID: in.ID, PGID: in.PGID}})
	if !errors.Is(err, ErrOwnProcess) || len(w.sent)+len(w.foul) != 0 {
		t.Errorf("ending the caller: %v, signalled %v and %v", err, w.sent, w.foul)
	}
}

// Stopped before the first signal, what still runs is given with the caller in it.
func TestACallerIsNamedOnceStopped(t *testing.T) {
	in, err := proc.System{}.Read(os.Getpid())
	if err != nil {
		t.Fatal(err)
	}
	e, w := ender()
	e.Stopped = func(context.Context) (bool, error) { return true, nil }
	left, err := e.End(t.Context(), "w1", []store.Process{{ID: in.ID, PGID: in.PGID}})
	if err != nil || !slices.Contains(pidsOf(left), in.PID) || len(w.sent)+len(w.foul) != 0 {
		t.Errorf("left %v, %v, signalled %v and %v", pidsOf(left), err, w.sent, w.foul)
	}
}

func pidsOf(ps []proc.Info) []int {
	var out []int
	for _, p := range ps {
		out = append(out, p.PID)
	}
	return out
}

// scripted is a process table a test writes.
type scripted struct {
	proc.Host
	all     []proc.Info
	markers map[int]string
}

func (s scripted) List() ([]proc.Info, error) { return s.all, nil }

func (s scripted) Env(pid int, name string) (string, bool) {
	v, ok := s.markers[pid]
	if name != HandleVar {
		return "", ok
	}
	return v, ok
}

// staged is a written process table that no signal changes but by then.
type staged struct {
	scripted
	sent []string
	then func(h *staged, id proc.ID)
}

func (h *staged) List() ([]proc.Info, error) { return slices.Clone(h.all), nil }

func (h *staged) Read(pid int) (proc.Info, error) {
	if i := slices.IndexFunc(h.all, func(p proc.Info) bool { return p.PID == pid }); i >= 0 {
		return h.all[i], nil
	}
	return proc.Info{}, proc.ErrGone
}

func (h *staged) Signal(id proc.ID, sig syscall.Signal) error {
	h.sent = append(h.sent, fmt.Sprintf("%d %v", id.PID, sig))
	h.then(h, id)
	return nil
}

func (h *staged) ends(id proc.ID) {
	h.all = slices.DeleteFunc(h.all, func(p proc.Info) bool { return p.ID == id })
}

// REQ-F1.5: whether to go on is asked before each round of signals, one for
// what an ended process left behind included. Stopped, what still runs is given.
func TestEachRoundOfSignalsIsAskedFor(t *testing.T) {
	for name, c := range map[string]struct {
		stop bool
		err  error
		left []int
	}{"stopped": {stop: true, left: []int{101}}, "no answer": {err: errors.New("not known")}} {
		h := &staged{}
		h.all, h.markers = []proc.Info{{PID: 100, Start: "a", PPID: 1, PGID: 100}}, map[int]string{101: "w1"}
		h.then = func(h *staged, id proc.ID) {
			h.ends(id)
			h.all = append(h.all, proc.Info{PID: 101, Start: "a", PPID: 1, PGID: 101})
		}
		asked := 0
		e := &Ender{Host: h, Clock: at0{clock.NewFake(epoch)}, Grace: time.Second, Stopped: func(context.Context) (bool, error) {
			asked++
			if asked == 1 {
				return false, nil
			}
			return c.stop, c.err
		}}
		left, err := e.End(t.Context(), "w1", []store.Process{{PID: 100, Start: "a", PGID: 100}})
		if !errors.Is(err, c.err) || !slices.Equal(pidsOf(left), c.left) || !slices.Equal(h.sent, []string{"100 terminated"}) {
			t.Errorf("%s: sent %v, left %v, want %v, %v", name, h.sent, pidsOf(left), c.left, err)
		}
	}
}

// REQ-F1.5: a server told to end is not killed once a session was opened in it,
// with the server's own handle or none.
func TestAServerIsNotKilledForASessionOpenedMeanwhile(t *testing.T) {
	for _, handle := range []string{"", "w1"} {
		h := &staged{}
		h.all, h.markers = []proc.Info{{PID: 200, Start: "a", PPID: 1, PGID: 200}}, map[int]string{200: "w1", 201: handle}
		h.then = func(h *staged, _ proc.ID) {
			if len(h.sent) == 1 {
				h.all = append(h.all, proc.Info{PID: 201, Start: "a", PPID: 200, PGID: 201})
			}
		}
		e := &Ender{Host: h, Clock: at0{clock.NewFake(epoch)}, Grace: time.Second}
		left, err := e.End(t.Context(), "w1", nil)
		if err != nil || !slices.Equal(pidsOf(left), []int{200}) || !slices.Equal(h.sent, []string{"200 terminated"}) {
			t.Errorf("with the handle %q: sent %v, left %v, %v", handle, h.sent, pidsOf(left), err)
		}
	}
}

// REQ-F1.5: a server that only the worker's own process runs in is ended once
// that process is gone.
func TestAServerIsEndedAfterTheWorkerInIt(t *testing.T) {
	h := &staged{}
	h.all = []proc.Info{{PID: 300, Start: "a", PPID: 1, PGID: 300}, {PID: 100, Start: "a", PPID: 300, PGID: 100}, {PID: 101, Start: "a", PPID: 100, PGID: 101}}
	h.markers = map[int]string{100: "w1", 101: "w1", 300: "w1"}
	h.then = func(h *staged, id proc.ID) { h.ends(id) }
	e := &Ender{Host: h, Clock: at0{clock.NewFake(epoch)}, Grace: time.Second}
	left, err := e.End(t.Context(), "w1", []store.Process{{PID: 100, Start: "a", PGID: 100}})
	if err != nil || len(left) != 0 || !slices.Equal(h.sent, []string{"100 terminated", "101 terminated", "300 terminated"}) {
		t.Errorf("sent %v, left %v, %v", h.sent, pidsOf(left), err)
	}
}

// REQ-F1.5: what someone left running from a session in a server outlives that
// session for as long as the server is left, and is ended with it after.
func TestWhatASessionInAServerLeftRunningStays(t *testing.T) {
	const handle = "w1"
	at := func(pid, ppid int, age time.Duration) proc.Info {
		return proc.Info{PID: pid, Start: "a", PPID: ppid, PGID: pid, Started: epoch.Add(-age)}
	}
	h := &staged{}
	h.all = []proc.Info{at(300, 1, time.Hour), at(301, 300, -time.Minute), at(302, 1, -time.Minute)}
	h.markers = map[int]string{300: handle, 301: handle, 302: handle}
	h.then = func(h *staged, id proc.ID) { h.ends(id) }
	e := &Ender{Host: h, Clock: at0{clock.NewFake(epoch)}, Grace: time.Second}
	for since, recorded := range map[string][]store.Process{
		"it started at or after 2026-12-01T11:59:58Z, which is 2s before the last time": {{PID: 100, Start: "a", PGID: 100, Seen: epoch}},
		"no time is on record":          nil,
		"no time is on record at which": {{PID: 100, Start: "a", PGID: 100, Seen: time.Unix(0, 0)}},
	} {
		_, why, err := e.Would(t.Context(), handle, recorded)
		if err != nil || !strings.Contains(why[302], since) {
			t.Errorf("why it would be left: %q, want %q, %v", why[302], since, err)
		}
		left, err := e.End(t.Context(), handle, recorded)
		if err != nil || !slices.Equal(pidsOf(left), []int{300, 302}) || len(h.sent) != 0 {
			t.Errorf("%s: sent %v, left %v, %v", since, h.sent, pidsOf(left), err)
		}
	}
	h.ends(proc.ID{PID: 301, Start: "a"})
	left, err := e.End(t.Context(), handle, nil)
	if err != nil || len(left) != 0 || !slices.Equal(h.sent, []string{"300 terminated", "302 terminated"}) {
		t.Errorf("with the session closed: sent %v, left %v, %v", h.sent, pidsOf(left), err)
	}
}

// Whose a process is, where the table alone would mislead.
func TestWhoseAProcessIs(t *testing.T) {
	const me = 900
	info := func(pid, ppid, pgid int, age time.Duration) proc.Info {
		return proc.Info{PID: pid, Start: "s" + strconv.Itoa(pid), PPID: ppid, PGID: pgid, Started: epoch.Add(-age)}
	}
	record := store.Process{PID: 100, Start: "s100", PGID: 100, Seen: epoch}
	told := store.Process{PID: 200, Start: "s200", Kind: store.ProcessTold, PGID: 200, Seen: epoch}
	self := info(me, 1, me, time.Hour)
	for name, c := range map[string]struct {
		all          []proc.Info
		markers      map[int]string
		judged       map[proc.ID]bool
		ours, unsure []int
		// why holds a part of what is said of some of unsure.
		why map[int]string
	}{
		"one started since the worker was judged, and what it started": {
			all:     []proc.Info{info(100, 1, 100, time.Hour), info(101, 1, 101, time.Minute), info(102, 101, 101, time.Minute)},
			markers: map[int]string{101: "w1", 102: "w1"}, judged: map[proc.ID]bool{{PID: 100, Start: "s100"}: true}, ours: []int{100}, unsure: []int{101, 102},
		},
		"the same, where what it started leads a group": {
			all:     []proc.Info{info(100, 1, 100, time.Hour), info(101, 1, 101, time.Minute), info(102, 101, 102, time.Minute)},
			markers: map[int]string{101: "w1", 102: "w1"}, judged: map[proc.ID]bool{{PID: 100, Start: "s100"}: true}, ours: []int{100}, unsure: []int{101},
		},
		"the recorded process itself, started since": {
			all: []proc.Info{info(100, 1, 100, time.Hour), info(101, 100, 100, time.Minute)}, judged: map[proc.ID]bool{}, unsure: []int{100, 101},
		},
		"the group of a live leader": {
			all: []proc.Info{info(100, 1, 100, time.Hour), info(101, 1, 100, time.Minute)}, ours: []int{100, 101},
		},
		"a leaderless group from while the leader ran": {
			all: []proc.Info{info(101, 1, 100, time.Minute)}, ours: []int{101},
		},
		"a leaderless group from after, unmarked": {
			all: []proc.Info{info(101, 1, 100, -time.Minute)}, unsure: []int{101},
		},
		"a leaderless group from after, marked": {
			all: []proc.Info{info(101, 1, 100, -time.Minute)}, markers: map[int]string{101: "w1"}, ours: []int{101},
		},
		"a leaderless group another worker's": {
			all: []proc.Info{info(101, 1, 100, time.Minute)}, markers: map[int]string{101: "w2"},
		},
		"a group whose number is reused": {
			all: []proc.Info{{PID: 100, Start: "later", PPID: 1, PGID: 100, Started: epoch.Add(time.Minute)}, info(101, 100, 100, -2*time.Minute)},
		},
		"the same, where that leader has exited": {
			all: []proc.Info{{PID: 100, Start: "later", PPID: 1, PGID: 100, Zombie: true}, info(101, 1, 100, -time.Minute)}, unsure: []int{101},
			why: map[int]string{101: "pid 100, which leads that, has exited"},
		},
		"a grandchild that left the group": {
			all: []proc.Info{info(100, 1, 100, time.Hour), info(101, 100, 101, time.Minute), info(102, 101, 102, time.Minute)}, ours: []int{100, 101, 102},
		},
		"a worker it launched, and that one's child": {
			all:     []proc.Info{info(100, 1, 100, time.Hour), info(101, 100, 101, time.Minute), info(102, 101, 102, time.Minute)},
			markers: map[int]string{101: "w2"}, ours: []int{100},
		},
		"a long-lived process it started, and that one's child": {
			all:     []proc.Info{info(100, 1, 100, time.Hour), info(400, 100, 100, time.Minute), info(401, 400, 401, time.Minute)},
			markers: map[int]string{400: "w1"}, ours: []int{100},
		},
		"a worker a long-lived process started, and that one's child": {
			all:     []proc.Info{info(400, 1, 400, time.Hour), info(100, 400, 400, time.Minute), info(101, 100, 101, time.Minute), info(402, 400, 400, time.Minute)},
			markers: map[int]string{400: "w1", 402: "w1"}, ours: []int{100, 101},
		},
		"a server it started, that another's runs in": {
			all: []proc.Info{info(100, 1, 100, time.Hour), info(200, 1, 200, time.Minute), info(201, 200, 201, time.Minute), info(202, 200, 202, time.Minute),
				info(203, 200, 203, time.Minute), info(204, 1, 204, time.Minute)},
			markers: map[int]string{100: "w1", 200: "w1", 201: "w2", 202: "w1", 203: "w1", 204: "w1"}, ours: []int{100, 204}, unsure: []int{200},
		},
		"a server it started, that a session with no handle runs in": {
			all:     []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 301, time.Minute), info(302, 301, 302, time.Minute), info(303, 1, 303, time.Minute)},
			markers: map[int]string{300: "w1", 301: "w1", 302: "", 303: "w1"}, ours: []int{303}, unsure: []int{300, 301},
		},
		"a server it started, that one nobody can read runs in": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 301, time.Minute)}, markers: map[int]string{300: "w1"}, unsure: []int{300},
		},
		"what carries its handle in such a server, under one nobody can read": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 301, time.Minute), info(302, 301, 302, time.Minute)}, markers: map[int]string{300: "w1", 302: "w1"}, unsure: []int{300},
		},
		"one it started, with others in its group nobody can read, which may be another worker's": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 300, time.Minute), info(302, 301, 300, time.Minute)}, markers: map[int]string{300: "w1"}, unsure: []int{300},
		},
		"the same, and what started after the worker was last seen": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 300, time.Minute), info(303, 1, 303, -time.Minute)}, markers: map[int]string{300: "w1", 303: "w1"}, unsure: []int{300, 303},
		},
		"the same, where a session runs under one of them": {
			all:     []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 300, time.Minute), info(302, 301, 302, time.Minute)},
			markers: map[int]string{300: "w1", 302: "w1"}, unsure: []int{300},
		},
		"the same, where nobody can read that session": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 300, time.Minute), info(302, 301, 302, time.Minute)}, markers: map[int]string{300: "w1"}, unsure: []int{300},
		},
		"the same, where another worker's runs under it in that group": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 300, time.Minute), info(302, 301, 300, time.Minute)}, markers: map[int]string{300: "w1", 302: "w2"}, unsure: []int{300},
		},
		"the same, where one with no handle does": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 300, time.Minute), info(302, 301, 300, time.Minute)}, markers: map[int]string{300: "w1", 302: ""}, unsure: []int{300},
		},
		"one it started, with one nobody can read in the group of a leader that has exited": {
			all:     []proc.Info{info(300, 1, 300, time.Hour), {PID: 301, Start: "s301", PPID: 300, PGID: 301, Zombie: true}, info(302, 301, 301, time.Minute)},
			markers: map[int]string{300: "w1"}, unsure: []int{300},
		},
		"one it started, with one in a third group nobody can read": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 90, time.Minute)}, markers: map[int]string{300: "w1"}, unsure: []int{300},
		},
		"one it started, with a long-lived process in its group nobody can read": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(400, 300, 300, time.Minute)}, markers: map[int]string{300: "w1"}, unsure: []int{300},
		},
		"one it started, with another session's own in its group nobody can read": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(500, 300, 300, time.Minute)}, markers: map[int]string{300: "w1"}, unsure: []int{300},
		},
		"one it started, above one told to end with one in that one's group nobody can read": {
			all:     []proc.Info{info(300, 1, 300, time.Hour), info(200, 300, 200, time.Minute), info(201, 200, 200, time.Minute)},
			markers: map[int]string{200: "w1", 300: "w1"}, unsure: []int{200, 300},
		},
		"one it started, above one told to end that is left for one nobody can read": {
			all:     []proc.Info{info(300, 1, 300, time.Hour), info(200, 300, 200, time.Minute), info(201, 200, 200, time.Minute)},
			markers: map[int]string{200: "", 300: "w1"}, unsure: []int{200, 300},
			why: map[int]string{200: "pid 201 under it ", 300: "pid 201 under it "},
		},
		"the same, with one in its own group between them": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 300, time.Minute), info(200, 301, 200, time.Minute),
				info(201, 200, 200, time.Minute)},
			markers: map[int]string{200: "", 300: "w1"}, unsure: []int{200, 300},
			why: map[int]string{200: "pid 201 under it ", 300: "pid 301 under it "},
		},
		"one told to end that carries the handle, with one in its group nobody can read": {
			all: []proc.Info{info(200, 1, 200, time.Hour), info(201, 200, 200, time.Minute)}, markers: map[int]string{200: "w1"}, unsure: []int{200},
		},
		"the same, where it does not carry the handle": {
			all: []proc.Info{info(200, 1, 200, time.Hour), info(201, 200, 200, time.Minute)}, unsure: []int{200},
		},
		"the worker itself in such a server": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 301, time.Minute), info(302, 301, 302, time.Minute),
				info(100, 300, 100, time.Minute), info(101, 100, 101, time.Minute)},
			markers: map[int]string{100: "w1", 300: "w1", 302: "w1"}, ours: []int{100, 101}, unsure: []int{300},
		},
		"a server it started, that a long-lived process runs in": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(400, 300, 400, time.Minute)}, markers: map[int]string{300: "w1", 400: "w1"}, unsure: []int{300},
		},
		"another session's own process, by the worker's handle": {
			all: []proc.Info{info(100, 1, 100, time.Hour), info(500, 1, 500, time.Minute)}, markers: map[int]string{500: "w1"}, ours: []int{100}, unsure: []int{500},
		},
		"another session's own process, under one of the worker's": {
			all:     []proc.Info{info(100, 1, 100, time.Hour), info(500, 100, 500, time.Minute), info(501, 500, 501, time.Minute)},
			markers: map[int]string{501: ""}, ours: []int{100}, unsure: []int{500},
		},
		"what another session's own process started, by the handle or in the worker's group": {
			all:     []proc.Info{info(100, 1, 100, time.Hour), info(500, 1, 500, time.Minute), info(501, 500, 500, time.Minute), info(502, 500, 100, time.Minute)},
			markers: map[int]string{500: "w1", 501: "w1"}, ours: []int{100}, unsure: []int{500, 501, 502},
		},
		"the same, where one of them leads a group": {
			all:     []proc.Info{info(100, 1, 100, time.Hour), info(500, 1, 500, time.Minute), info(501, 500, 501, time.Minute), info(502, 500, 100, time.Minute)},
			markers: map[int]string{500: "w1", 501: "w1"}, ours: []int{100}, unsure: []int{500},
		},
		"the worker itself, started by another session's own process": {
			all:     []proc.Info{info(500, 1, 500, time.Hour), info(100, 500, 100, time.Minute), info(101, 100, 101, time.Minute)},
			markers: map[int]string{101: "w1"}, ours: []int{100, 101},
		},
		"one with only its own group below it, and one that has exited": {
			all:     []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 300, time.Minute), {PID: 302, Start: "s302", PPID: 300, PGID: 302, Zombie: true}},
			markers: map[int]string{300: "w1", 301: "w1"}, ours: []int{300, 301},
		},
		"a server it started, where all that runs carries its handle": {
			all:     []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 301, time.Minute), info(302, 301, 301, time.Minute), info(303, 1, 303, time.Minute)},
			markers: map[int]string{300: "w1", 301: "w1", 302: "w1", 303: "w1"}, ours: []int{303}, unsure: []int{300},
		},
		"such a server, and what it runs under": {
			all:     []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 300, time.Minute), info(302, 301, 302, time.Minute)},
			markers: map[int]string{300: "w1", 301: "w1", 302: "w1"}, unsure: []int{300, 301},
		},
		"while a server is left, what carries the handle and started after the worker was last seen": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 301, time.Minute), info(303, 1, 303, -time.Minute), info(304, 303, 303, -time.Minute),
				info(305, 1, 305, time.Minute), info(306, 305, 305, -time.Minute), info(307, 1, 307, 0)},
			markers: map[int]string{300: "w1", 301: "w1", 303: "w1", 304: "w1", 305: "w1", 306: "w1", 307: "w1"}, ours: []int{305}, unsure: []int{300, 303, 306, 307},
		},
		"the same, where the start reads a little earlier than it was": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 301, time.Minute), info(303, 1, 303, time.Second), info(304, 1, 304, 2*time.Second),
				info(305, 1, 305, 3*time.Second)},
			markers: map[int]string{300: "w1", 301: "w1", 303: "w1", 304: "w1", 305: "w1"}, ours: []int{305}, unsure: []int{300, 303, 304},
		},
		"the same with no server left": {
			all: []proc.Info{info(303, 1, 303, -time.Minute), info(304, 303, 303, -time.Minute),
				info(305, 1, 305, time.Minute), info(306, 305, 305, -time.Minute), info(307, 1, 307, 0)},
			markers: map[int]string{303: "w1", 304: "w1", 305: "w1", 306: "w1", 307: "w1"}, ours: []int{303, 304, 305, 306, 307},
		},
		"one told to end that has exited, read with a child it had": {
			all:     []proc.Info{{PID: 200, Start: "s200", PPID: 1, PGID: 200, Zombie: true}, info(201, 200, 201, -time.Minute), info(303, 1, 303, -time.Minute)},
			markers: map[int]string{201: "w1", 303: "w1"}, unsure: []int{201, 303},
			why: map[int]string{201: "it runs under pid 200, which has exited, and pid 201 under it "},
		},
		"the same, where what it started has exited too": {
			all: []proc.Info{{PID: 200, Start: "s200", PPID: 1, PGID: 200, Zombie: true}, {PID: 202, Start: "s202", PPID: 200, PGID: 200, Zombie: true},
				info(201, 202, 201, time.Minute), info(203, 201, 201, time.Minute)},
			markers: map[int]string{201: "w1", 203: "w1"}, unsure: []int{201},
			why: map[int]string{201: "it runs under pid 200, which has exited, and pid 201 under it "},
		},
		"while a server is left, what more than the handle speaks for": {
			all: []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 301, time.Minute), info(100, 1, 100, time.Hour), info(101, 100, 101, -time.Minute),
				info(102, 1, 100, -time.Minute), info(400, 1, 400, -time.Minute)},
			markers: map[int]string{300: "w1", 301: "w1", 101: "w1", 102: "w1", 400: "w1"}, ours: []int{100, 101, 102}, unsure: []int{300},
		},
		"while a server is left, one told to end and one in the worker's old group, from after": {
			all:     []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 301, time.Minute), info(200, 1, 200, -time.Minute), info(102, 1, 100, -time.Minute)},
			markers: map[int]string{300: "w1", 301: "w1", 200: "w1", 102: "w1"}, unsure: []int{102, 200, 300},
		},
		"while a server is left, one told to end from before": {
			all:     []proc.Info{info(300, 1, 300, time.Hour), info(301, 300, 301, time.Minute), info(200, 1, 200, time.Minute)},
			markers: map[int]string{300: "w1", 301: "w1", 200: "w1"}, ours: []int{200}, unsure: []int{300},
		},
		"what runs under the worker's own process, or in its group, with no handle": {
			all: []proc.Info{info(100, 1, 100, time.Hour), info(101, 100, 101, time.Minute), info(102, 101, 102, time.Minute),
				info(103, 1, 100, time.Minute), info(104, 103, 104, time.Minute)},
			markers: map[int]string{101: "w1", 103: "w1", 104: ""}, ours: []int{100, 101, 102, 103, 104},
		},
		"the same in the group of one that has exited": {
			all: []proc.Info{info(103, 1, 100, time.Minute), info(104, 103, 104, time.Minute)}, markers: map[int]string{103: "w1"}, ours: []int{103, 104},
		},
		"what was told to end, and its child": {
			all: []proc.Info{info(200, 1, 200, time.Hour), info(201, 200, 200, time.Minute)}, markers: map[int]string{201: "w1"}, ours: []int{200, 201},
		},
		"one told to end that leads a group, and what started it": {
			all: []proc.Info{info(101, 1, 90, time.Hour), info(200, 101, 200, time.Minute)}, markers: map[int]string{101: "w1", 200: "w1"}, ours: []int{101, 200},
		},
		"one told to end, that a session carrying the handle runs in since": {
			all: []proc.Info{info(200, 1, 200, time.Hour), info(201, 200, 201, time.Minute)}, markers: map[int]string{200: "w1", 201: "w1"}, unsure: []int{200},
		},
		"one told to end, that a session with no handle runs in since": {
			all: []proc.Info{info(200, 1, 200, time.Hour), info(201, 200, 201, time.Minute)}, markers: map[int]string{201: ""}, unsure: []int{200},
		},
		"a server told to end, that another's runs in since": {
			all:     []proc.Info{info(100, 1, 100, time.Hour), info(200, 1, 200, time.Minute), info(201, 200, 201, time.Minute), info(205, 1, 200, time.Minute)},
			markers: map[int]string{200: "w1", 201: "w2"}, ours: []int{100}, unsure: []int{200, 205},
		},
		"an unmarked one told to end, that another's runs in since": {
			all:     []proc.Info{info(200, 1, 200, time.Minute), info(201, 200, 201, time.Minute)},
			markers: map[int]string{201: "w2"}, unsure: []int{200},
		},
		"the group of one told to end that still runs": {
			all:     []proc.Info{info(200, 1, 200, time.Minute), info(201, 200, 200, time.Minute), info(205, 1, 200, time.Minute), info(206, 1, 200, time.Minute)},
			markers: map[int]string{201: "w1", 206: "w1"}, ours: []int{200, 201, 206}, unsure: []int{205},
		},
		"a group that was led by what was told to end": {
			all: []proc.Info{info(201, 1, 200, time.Minute)}, unsure: []int{201},
		},
		"a kept process's child, with the recorded one's old pid": {
			all: []proc.Info{info(400, 1, 400, time.Hour), {PID: 100, Start: "later", PPID: 400, PGID: 100, Started: epoch}}, markers: map[int]string{100: "w1", 400: "w1"},
		},
		"nothing of it left": {all: []proc.Info{info(300, 1, 300, time.Hour)}},
	} {
		got := belonging(scripted{markers: c.markers}, append(c.all, self), "w1", []store.Process{record, told}, nil, map[proc.ID]bool{{PID: 400, Start: "s400"}: true}, map[proc.ID]bool{{PID: 500, Start: "s500"}: true}, c.judged)
		for what, pair := range map[string][2][]int{"ours": {pidsOf(got.ours), c.ours}, "unsure": {pidsOf(got.unsure), c.unsure}} {
			slices.Sort(pair[0])
			if !slices.Equal(pair[0], pair[1]) {
				t.Errorf("%s: %s are %v, want %v", name, what, pair[0], pair[1])
			}
		}
		for _, p := range got.unsure {
			if got.why[p.PID] == "" {
				t.Errorf("%s: nothing says why pid %d is left", name, p.PID)
			}
		}
		for pid, want := range c.why {
			if !strings.Contains(got.why[pid], want) {
				t.Errorf("%s: of pid %d it says %q, want %q", name, pid, got.why[pid], want)
			}
		}
		// What Would says is left is what End leaves once all it signals ends.
		h := &staged{}
		h.all, h.markers = append(slices.Clone(c.all), self), c.markers
		h.then = func(h *staged, id proc.ID) {
			h.all = without(h.all, []proc.Info{{PID: id.PID, Start: id.Start}})
		}
		e := &Ender{Host: h, Clock: at0{clock.NewFake(epoch)}, Grace: time.Second, Judged: c.judged,
			Kept:     func(context.Context) ([]store.Process, error) { return []store.Process{{PID: 400, Start: "s400"}}, nil },
			Sessions: func(context.Context) ([]store.Process, error) { return []store.Process{{PID: 500, Start: "s500"}}, nil }}
		would, _, err := e.Would(t.Context(), "w1", []store.Process{record, told})
		if err != nil || len(h.sent) != 0 {
			t.Errorf("%s: asked what would be left: %v, sent %v", name, err, h.sent)
		}
		if left, err := e.End(t.Context(), "w1", []store.Process{record, told}); err != nil || !slices.Equal(pidsOf(would), pidsOf(left)) {
			t.Errorf("%s: %v would be left, and %v were, %v", name, pidsOf(would), pidsOf(left), err)
		}
	}
}
