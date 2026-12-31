package supervisor

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"golang.org/x/sys/unix"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

const fixtureEnv = "PLANWRIGHT_SUPERVISOR_FIXTURE"

// TestMain runs this test binary as the fixture worker when the environment
// names a mode, standing in for the installed claude.
func TestMain(m *testing.M) {
	if mode := os.Getenv(fixtureEnv); mode != "" {
		os.Exit(fixture(mode))
	}
	os.Exit(m.Run())
}

type frame struct {
	Type      string          `json:"type"`
	Subtype   string          `json:"subtype,omitempty"`
	IsError   bool            `json:"is_error,omitempty"`
	Result    string          `json:"result,omitempty"`
	Errors    []string        `json:"errors,omitempty"`
	RequestID string          `json:"request_id,omitempty"`
	Request   json.RawMessage `json:"request,omitempty"`
	Response  json.RawMessage `json:"response,omitempty"`
	Message   *struct {
		Content string `json:"content"`
	} `json:"message,omitempty"`
	PIDs []int `json:"pids,omitempty"`
}

func emit(f frame) {
	b, err := json.Marshal(f)
	if err != nil {
		panic(err)
	}
	if _, err := os.Stdout.Write(append(b, '\n')); err != nil {
		panic(err)
	}
}

// fixture is the worker each mode plays: it reads stream-json frames on its
// standard input and answers on its standard output, and gives the status
// it exits with.
func fixture(mode string) int {
	in := bufio.NewReader(os.Stdin)
	next := func() (frame, bool) {
		line, err := in.ReadBytes('\n')
		if err != nil {
			return frame{}, false
		}
		var f frame
		if json.Unmarshal(line, &f) != nil {
			emit(frame{Type: "result", Result: "broken: a frame that is not one JSON line"})
			return frame{}, true
		}
		return f, true
	}
	switch mode {
	case "echo":
		for {
			f, ok := next()
			if !ok {
				return 0
			}
			if f.Message == nil || f.Message.Content == "" {
				continue
			}
			c := f.Message.Content
			verdict := "intact"
			if strings.Trim(c, c[:1]) != "" {
				verdict = "broken"
			}
			emit(frame{Type: "result", Subtype: "success", Result: fmt.Sprintf("%s %s %d", verdict, c[:1], len(c))})
		}
	case "long":
		next()
		emit(frame{Type: "result", Subtype: "success", Result: strings.Repeat("x", 300<<10) + " ghp_" + strings.Repeat("A", 36) + " end"})
		next()
	case "error":
		next()
		emit(frame{Type: "result", Subtype: "error_during_execution", IsError: true, Errors: []string{"the model refused the request"}})
		next()
	case "die":
		next()
		return 3
	case "queued":
		next()
		next()
		emit(frame{Type: "result", Subtype: "success", Result: "the first turn"})
		return 3
	case "ask":
		next()
		emit(frame{Type: "control_request", RequestID: "req-1", Request: json.RawMessage(`{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"make deploy"}}`)})
		f, _ := next()
		var r struct {
			RequestID string `json:"request_id"`
			Response  struct {
				Behavior string `json:"behavior"`
			} `json:"response"`
		}
		if json.Unmarshal(f.Response, &r) != nil {
			return 6
		}
		emit(frame{Type: "result", Subtype: "success", Result: "answered " + r.RequestID + " " + r.Response.Behavior})
		next()
	case "part":
		next()
		emit(frame{Type: "system", Subtype: "fixture"})
		if _, err := os.Stdout.WriteString(`{"type":"result","subtype":"success","result":"one line`); err != nil {
			return 5
		}
		next()
		if _, err := os.Stdout.WriteString(" in two parts\"}\n"); err != nil {
			return 5
		}
		next()
	case "group":
		signal.Ignore(syscall.SIGTERM)
		self, err := os.Executable()
		if err != nil {
			return 4
		}
		child := exec.CommandContext(context.Background(), self)
		child.Env = append(os.Environ(), fixtureEnv+"=sleep")
		if child.Start() != nil {
			return 4
		}
		emit(frame{Type: "system", Subtype: "fixture", PIDs: []int{os.Getpid(), child.Process.Pid}})
		hang()
	case "mute":
		emit(frame{Type: "system", Subtype: "fixture"})
		if os.Stdout.Close() != nil {
			return 5
		}
		next()
	case "sleep":
		signal.Ignore(syscall.SIGTERM)
		hang()
	case "escape":
		self, err := os.Executable()
		if err != nil {
			return 4
		}
		child := exec.CommandContext(context.Background(), self)
		child.Env = append(os.Environ(), fixtureEnv+"=sleep")
		child.Stdout = os.Stdout
		child.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
		if child.Start() != nil {
			return 4
		}
		emit(frame{Type: "system", Subtype: "fixture", PIDs: []int{child.Process.Pid}})
		hang()
	case "reach":
		f, _ := next()
		if f.Message == nil {
			return 6
		}
		answer := "refused"
		if err := join(context.Background(), f.Message.Content); err != nil {
			answer = err.Error()
		}
		emit(frame{Type: "result", Subtype: "success", Result: answer})
		next()
	case "join":
		group, err := strconv.Atoi(os.Args[1])
		// A process that may lead a group of its own leads no session, which
		// would be refused any other group.
		if err != nil || syscall.Setpgid(0, 0) != nil {
			return 4
		}
		if !errors.Is(syscall.Setpgid(0, group), syscall.EPERM) {
			return 3
		}
	}
	return 0
}

// join has a child of this process try to put itself into a group, and gives
// no error when it was refused.
func join(ctx context.Context, group string) error {
	self, err := os.Executable()
	if err != nil {
		return err
	}
	child := exec.CommandContext(ctx, self, group)
	child.Env = append(os.Environ(), fixtureEnv+"=join")
	return child.Run()
}

// hang blocks until a signal ends the process. A bare select {} would not:
// with no other goroutine the runtime aborts it as a deadlock, so the process
// ends with no signal sent. Waiting on a notified signal keeps the runtime's
// signal goroutine alive, and SIGUSR1 is one nothing sends.
func hang() {
	c := make(chan os.Signal, 1)
	signal.Notify(c, syscall.SIGUSR1)
	<-c
}

// launched is a store holding program alpha's mission control and a worker,
// w1, it launched, whose items go to the mission-control role.
func launched(t *testing.T) *store.Store {
	t.Helper()
	s, err := store.Open(t.Context(), store.Options{Dir: filepath.Join(t.TempDir(), "store"), BusyTimeout: time.Second, Snapshots: 1,
		Clock: clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC))})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	if err := s.RegisterSelf(t.Context(), store.Session{ID: "mc", Type: call.MissionControl, Program: "alpha"}); err != nil {
		t.Fatal(err)
	}
	if err := s.LaunchSession(t.Context(), store.Session{ID: "w1", Type: call.HeadlessWorker, Program: "alpha"}, store.Launch{Launcher: "mc"}); err != nil {
		t.Fatal(err)
	}
	return s
}

// spent is a clock on which every wait has already passed, so stop kills the
// group straight after its polite signal.
type spent struct{ *clock.Fake }

func (s spent) After(time.Duration) <-chan time.Time {
	c := make(chan time.Time, 1)
	c <- s.Now()
	return c
}

// patient gives a handover all the time it takes: its clock never moves.
func patient(o *Options) { o.Clock = clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)) }

// start runs the fixture in mode as w1, its items announced on the channel.
func start(t *testing.T, s *store.Store, mode string, frames func([]byte)) (*Worker, <-chan store.Item) {
	t.Helper()
	return startWith(t, s, mode, func(o *Options) { o.OnFrame = frames })
}

func startWith(t *testing.T, s *store.Store, mode string, set func(*Options)) (*Worker, <-chan store.Item) {
	t.Helper()
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	items := make(chan store.Item, 64)
	o := Options{
		Claude: self, Env: append(os.Environ(), fixtureEnv+"="+mode), Session: "w1",
		Items: s, Routing: store.Routing{Hub: "hub", Timer: time.Hour, Redeliver: time.Minute},
		Grace: time.Second, Clock: spent{clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC))}, OnItem: func(it store.Item) { items <- it },
	}
	set(&o)
	w, err := Start(t.Context(), o)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := w.Stop(); err != nil {
			t.Error(err)
		}
	})
	return w, items
}

// REQ-C1.6: frames written at once from many callers reach the worker
// whole, one per line, a large one never interleaved with another.
func TestALargeFrameWriteDoesNotInterleave(t *testing.T) {
	w, items := start(t, launched(t), "echo", nil)
	letters := "abcdefgh"
	var wg sync.WaitGroup
	for _, l := range letters {
		wg.Go(func() {
			if err := w.Say(strings.Repeat(string(l), 1<<20)); err != nil {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	seen := map[string]bool{}
	for range letters {
		it := <-items
		var verdict, letter string
		var n int
		if _, err := fmt.Sscanf(it.Body, "%s %s %d", &verdict, &letter, &n); err != nil || verdict != "intact" || n != 1<<20 {
			t.Fatalf("the worker read %q", it.Body)
		}
		seen[letter] = true
	}
	if len(seen) != len(letters) {
		t.Errorf("frames reached the worker as %v", seen)
	}
}

// A worker leads a session and a group of its own, both named by its process.
func TestAWorkerLeadsItsOwnSession(t *testing.T) {
	w, _ := start(t, launched(t), "echo", nil)
	session, err := unix.Getsid(w.PID())
	if err != nil {
		t.Fatal(err)
	}
	group, err := syscall.Getpgid(w.PID())
	if err != nil {
		t.Fatal(err)
	}
	if session != w.PID() || group != w.PID() {
		t.Errorf("worker %d is in session %d and group %d", w.PID(), session, group)
	}
}

// A worker's group holds its own processes alone: neither another process of
// its user nor one of another worker can join it.
func TestNoOtherProcessJoinsAWorkersGroup(t *testing.T) {
	w, answers := start(t, launched(t), "echo", nil)
	group := strconv.Itoa(w.PID())
	if err := join(t.Context(), group); err != nil {
		t.Errorf("a process of no worker was not refused: %v", err)
	}
	other, items := start(t, launched(t), "reach", nil)
	if err := other.Say(group); err != nil {
		t.Fatal(err)
	}
	if it := <-items; it.Body != "refused" {
		t.Errorf("another worker's process was not refused: %s", it.Body)
	}
	// A group that is gone refuses too, so its leader is shown to run still.
	if err := w.Say("aa"); err != nil {
		t.Fatal(err)
	}
	if it := <-answers; it.Body != "intact a 2" {
		t.Errorf("the worker no longer ran: %s", it.Body)
	}
}

// REQ-C1.6: stop ends every process of the worker's group, a grandchild
// that ignores the polite signal included.
func TestStopEndsTheWholeGroup(t *testing.T) {
	pids := make(chan []int, 1)
	w, _ := start(t, launched(t), "group", func(line []byte) {
		var f frame
		if json.Unmarshal(line, &f) == nil && len(f.PIDs) > 0 {
			pids <- f.PIDs
		}
	})
	got := <-pids
	if err := w.Stop(); err != nil {
		t.Fatal(err)
	}
	for _, pid := range got {
		gone(pid)
	}
}

// A process that left the worker's group, still holding its output open,
// does not keep stop from returning once the group is killed. A stop that
// never returns hangs the test, as gone does.
func TestStopReturnsPastAnEscapedHolderOfTheOutput(t *testing.T) {
	if err := startEscaped(t).Stop(); err != nil {
		t.Fatal(err)
	}
}

// A leader that has ended stays unreaped while a process that left its group
// holds the output open. Stop has nothing to signal in that group, which is no
// error.
func TestStopPassesAGroupWhoseLeaderIsUnreaped(t *testing.T) {
	w := startEscaped(t)
	if err := syscall.Kill(w.PID(), syscall.SIGKILL); err != nil {
		t.Fatal(err)
	}
	unreaped(t, w.PID())
	if err := w.Stop(); err != nil {
		t.Fatal(err)
	}
}

// unreaped waits until pid, a child nothing reaps meanwhile, has ended. One the
// process table does not show is between running and unreaped, so it is asked
// again.
func unreaped(t *testing.T, pid int) {
	t.Helper()
	for {
		in, err := proc.System{}.Read(pid)
		if err != nil && !errors.Is(err, proc.ErrGone) {
			t.Fatal(err)
		}
		if err == nil && in.Zombie {
			return
		}
		runtime.Gosched()
	}
}

// startEscaped starts a worker whose child has left its group and holds its
// output open; the child ends with the test.
func startEscaped(t *testing.T) *Worker {
	t.Helper()
	pids := make(chan []int, 1)
	w, _ := start(t, launched(t), "escape", func(line []byte) {
		var f frame
		if json.Unmarshal(line, &f) == nil && len(f.PIDs) > 0 {
			pids <- f.PIDs
		}
	})
	child := (<-pids)[0]
	t.Cleanup(func() {
		if err := syscall.Kill(child, syscall.SIGKILL); err != nil && !errors.Is(err, syscall.ESRCH) {
			t.Error(err)
		}
	})
	return w
}

// gone waits until pid has ended: no such process, or one only its parent's
// reaping is left to clear. A process that never ends hangs the test rather
// than fail it: a test bounds no wait on the real clock.
func gone(pid int) {
	for {
		if errors.Is(syscall.Kill(pid, 0), syscall.ESRCH) {
			return
		}
		if b, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid)); err == nil {
			s := string(b)
			if f := strings.Fields(s[strings.LastIndexByte(s, ')')+1:]); len(f) > 0 && f[0] == "Z" {
				return
			}
		}
		runtime.Gosched()
	}
}

// REQ-F1.6: what ended a worker's turn is an item for its owner, whole with
// a token-shaped value redacted.
func TestATurnsResultIsInItsOwnersInboxWhole(t *testing.T) {
	s := launched(t)
	w, items := start(t, s, "long", nil)
	if err := w.Say("go"); err != nil {
		t.Fatal(err)
	}
	it := <-items
	stored, err := s.Item(t.Context(), it.ID)
	if err != nil {
		t.Fatal(err)
	}
	if CutShort(stored.Body) {
		t.Error("a finished turn's report reads as one cut short")
	}
	if stored.Kind != store.KindResult || stored.Owner != store.RoleOwner("alpha") || stored.Source != "w1" {
		t.Errorf("the item: %+v", stored)
	}
	if len(stored.Body) < 300<<10 || !strings.HasSuffix(stored.Body, " end") || strings.Contains(stored.Body, "ghp_"+strings.Repeat("A", 36)) {
		t.Errorf("the result is not whole and redacted: %d bytes, ending %q", len(stored.Body), stored.Body[max(0, len(stored.Body)-80):])
	}
}

// REQ-F1.6: a turn ended by an error, or by the process ending, leaves an
// item saying so.
func TestATurnEndedByAnErrorOrTheProcessLeavesAnItem(t *testing.T) {
	for mode, want := range map[string]string{"error": "the model refused the request", "die": "exit status 3"} {
		w, items := start(t, launched(t), mode, nil)
		if err := w.Say("go"); err != nil {
			t.Fatal(err)
		}
		if it := <-items; it.Kind != store.KindResult || !strings.Contains(it.Body, want) || !CutShort(it.Body) {
			t.Errorf("%s: the item: %+v", mode, it)
		}
	}
}

// REQ-F1.6: a message sent while an earlier turn is still open opens a turn
// of its own, so a process ending after the earlier turn's result still
// leaves an item for the later one.
func TestAQueuedTurnCutShortLeavesAnItem(t *testing.T) {
	w, items := start(t, launched(t), "queued", nil)
	for _, text := range []string{"first", "second"} {
		if err := w.Say(text); err != nil {
			t.Fatal(err)
		}
	}
	if it := <-items; it.Body != "the first turn" {
		t.Fatalf("the first item: %+v", it)
	}
	<-w.Done()
	select {
	case it := <-items:
		if !strings.Contains(it.Body, "exit status 3") {
			t.Errorf("the second item: %+v", it)
		}
	default:
		t.Error("the second turn ended with the process and left no item")
	}
}

// REQ-F1.6: a worker supervised again under the same session stores its own
// turns' results, not the earlier run's under the same turn number.
func TestASecondRunStoresItsOwnResults(t *testing.T) {
	s := launched(t)
	for _, text := range []string{"aaa", "bb"} {
		w, items := start(t, s, "echo", nil)
		if err := w.Say(text); err != nil {
			t.Fatal(err)
		}
		want := fmt.Sprintf("intact %s %d", text[:1], len(text))
		if it := <-items; it.Body != want {
			t.Errorf("the run saying %q stored %q", text, it.Body)
		}
		if err := w.Stop(); err != nil {
			t.Fatal(err)
		}
	}
}

// REQ-E1.9: a permission prompt is stored with its full payload for the
// worker's owner, and its answer is written back whole as the control
// response.
func TestAPromptIsStoredAndItsAnswerWritten(t *testing.T) {
	var mu sync.Mutex
	var raw string
	w, items := start(t, launched(t), "ask", func(line []byte) {
		if strings.Contains(string(line), "control_request") {
			mu.Lock()
			raw = string(line)
			mu.Unlock()
		}
	})
	if err := w.Say("go"); err != nil {
		t.Fatal(err)
	}
	prompt := <-items
	mu.Lock()
	defer mu.Unlock()
	if prompt.Kind != store.KindPrompt || prompt.ID != "w1:req-1" || prompt.Body != strings.TrimSpace(raw) {
		t.Fatalf("the prompt: %+v", prompt)
	}
	if err := w.Respond("req-1", json.RawMessage(`{"behavior":"allow","updatedInput":{"command":"make deploy"}}`)); err != nil {
		t.Fatal(err)
	}
	if done := <-items; done.Body != "answered req-1 allow" {
		t.Errorf("the worker read the answer as %q", done.Body)
	}
}

// A worker whose process ended before stop is signalled no more: its group id
// may already name another process's group.
func TestStopSignalsNoGroupWhoseLeaderEndedFirst(t *testing.T) {
	w, _ := start(t, launched(t), "exit", nil)
	<-w.Done()
	var sent []syscall.Signal
	old := killGroup
	killGroup = func(_ int, sig syscall.Signal) error { sent = append(sent, sig); return nil }
	t.Cleanup(func() { killGroup = old })
	if err := w.Stop(); err != nil {
		t.Fatal(err)
	}
	if len(sent) != 0 {
		t.Errorf("stop signalled an ended worker's group: %v", sent)
	}
}

// fakeScope stands in for a cgroup scope: it starts the command through env,
// so the wrapping is seen to run, and ends the processes it was told of.
type fakeScope struct {
	mu    sync.Mutex
	kills []int
	ended int
}

func (f *fakeScope) Wrap(name string, args []string) (string, []string) {
	return "/usr/bin/env", append([]string{"PLANWRIGHT_FIXTURE_SCOPED=1", name}, args...)
}

func (f *fakeScope) Kill() error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.ended++
	for _, pid := range f.kills {
		if err := syscall.Kill(pid, syscall.SIGKILL); err != nil && !errors.Is(err, syscall.ESRCH) {
			return err
		}
	}
	return nil
}

// D-13: under a scope, stop ends a process that left the worker's group,
// which the group's signal does not reach.
func TestStopEndsTheWorkersScope(t *testing.T) {
	scope := &fakeScope{}
	pids := make(chan int, 1)
	w, _ := startWith(t, launched(t), "escape", func(o *Options) {
		o.Scope = scope
		o.OnFrame = func(line []byte) {
			var f frame
			if json.Unmarshal(line, &f) == nil && len(f.PIDs) > 0 {
				scope.mu.Lock()
				scope.kills = f.PIDs
				scope.mu.Unlock()
				pids <- f.PIDs[0]
			}
		}
	})
	escaped := <-pids
	if err := w.Stop(); err != nil {
		t.Fatal(err)
	}
	if scope.ended != 1 {
		t.Errorf("the scope was ended %d times, want once", scope.ended)
	}
	gone(escaped)
}

// REQ-F1.4: a worker handed from one supervisor to the next keeps its
// process, its pipes and its open turn: the answer written after the move
// reaches it, and what ends its turn is still stored.
func TestAWorkerIsHandedOverWithItsPipesAndTurn(t *testing.T) {
	s := launched(t)
	w, items := startWith(t, s, "ask", patient)
	if err := w.Say("go"); err != nil {
		t.Fatal(err)
	}
	prompt := <-items
	st, err := w.Suspend()
	if err != nil {
		t.Fatal(err)
	}
	// The launcher between the two is a shell script, which opens low
	// descriptors by number.
	if st.In < 64 || st.Out < 64 {
		t.Errorf("the pipes were handed over as descriptors %d and %d", st.In, st.Out)
	}
	b, err := json.Marshal(st)
	if err != nil {
		t.Fatal(err)
	}
	var moved State
	if err := json.Unmarshal(b, &moved); err != nil {
		t.Fatal(err)
	}
	after := make(chan store.Item, 8)
	a, err := Adopt(t.Context(), Options{Items: s, Routing: store.Routing{Timer: time.Hour, Redeliver: time.Minute}, Grace: time.Second,
		Clock: spent{clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC))}, OnItem: func(it store.Item) { after <- it }}, moved)
	if err != nil {
		t.Fatal(err)
	}
	if a.Session() != "w1" || a.PID() != w.PID() {
		t.Errorf("adopted %s as %d, want w1 as %d", a.Session(), a.PID(), w.PID())
	}
	_, id, _ := strings.Cut(prompt.ID, ":")
	if err := a.Respond(id, json.RawMessage(`{"behavior":"allow"}`)); err != nil {
		t.Fatal(err)
	}
	if done := <-after; done.Body != "answered req-1 allow" || !strings.HasSuffix(done.ID, ":1") {
		t.Errorf("the turn open at the move ended as %+v", done)
	}
	if err := a.Stop(); err != nil {
		t.Fatal(err)
	}
	gone(a.PID())
}

// A line the worker was part way through writing when it was handed over is
// read whole after it.
func TestAPartLineSurvivesTheHandover(t *testing.T) {
	s := launched(t)
	parts := make(chan struct{})
	w, _ := startWith(t, s, "part", func(o *Options) {
		patient(o)
		o.OnFrame = func(line []byte) {
			if strings.Contains(string(line), "fixture") {
				close(parts)
			}
		}
	})
	if err := w.Say("go"); err != nil {
		t.Fatal(err)
	}
	<-parts
	st, err := w.Suspend()
	if err != nil {
		t.Fatal(err)
	}
	after := make(chan store.Item, 1)
	a, err := Adopt(t.Context(), Options{Items: s, Routing: store.Routing{Timer: time.Hour, Redeliver: time.Minute}, Grace: time.Second,
		Clock: spent{clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC))}, OnItem: func(it store.Item) { after <- it }}, st)
	if err != nil {
		t.Fatal(err)
	}
	if err := a.Say("rest"); err != nil {
		t.Fatal(err)
	}
	if it := <-after; it.Body != "one line in two parts" {
		t.Errorf("the split line was read as %+v", it)
	}
	if err := a.Stop(); err != nil {
		t.Fatal(err)
	}
}

// A worker that ended before it could be handed over is not: its last item is
// stored and there is nothing to adopt.
func TestAnEndedWorkerIsNotHandedOver(t *testing.T) {
	w, items := start(t, launched(t), "die", nil)
	if err := w.Say("go"); err != nil {
		t.Fatal(err)
	}
	<-items
	<-w.Done()
	if _, err := w.Suspend(); !errors.Is(err, ErrEnded) {
		t.Errorf("an ended worker was handed over: %v", err)
	}
}

// A worker that closed its output and still runs has no reader to stop: the
// handover is given up at the grace, and the worker is still this one's.
func TestAWorkerWithItsOutputClosedIsKept(t *testing.T) {
	s := launched(t)
	w, _ := start(t, s, "mute", nil)
	// Asked before its reader came to the output's end, it is handed over as
	// any other; the next supervisor's reader is then the one at the end.
	for range 1000 {
		st, err := w.Suspend()
		if err != nil {
			if errors.Is(err, ErrEnded) {
				t.Fatal("the worker ended")
			}
			if err := w.Say("go"); err != nil {
				t.Errorf("the kept worker cannot be written to: %v", err)
			}
			<-w.Done()
			return
		}
		if w, err = Adopt(t.Context(), w.o, st); err != nil {
			t.Fatal(err)
		}
	}
	t.Error("a worker with no output was handed over every time")
}

// A host with no descriptor left costs a worker nothing but the move.
func TestAWorkerThatCannotBeHandedOverGoesOn(t *testing.T) {
	w, items := startWith(t, launched(t), "echo", patient)
	old := dup
	t.Cleanup(func() { dup = old })
	for name, spare := range map[string]int{"either pipe": 0, "the second": 1} {
		copied := 0
		dup = func(from int) (int, error) {
			if copied > spare-1 {
				return -1, syscall.EMFILE
			}
			fd, err := old(from)
			if fd >= lowestHanded {
				copied++
			}
			return fd, err
		}
		if _, err := w.Suspend(); !errors.Is(err, syscall.EMFILE) {
			t.Errorf("with no descriptor for %s: %v", name, err)
		}
		if err := w.Say("aa"); err != nil {
			t.Fatal(err)
		}
		if it := <-items; it.Body != "intact a 2" {
			t.Errorf("after it, the worker answered %+v", it)
		}
	}
}

// A handed-over worker no one adopts is ended with its group and its scope.
func TestAHandedOverWorkerNoOneAdoptsIsEnded(t *testing.T) {
	pids := make(chan []int, 1)
	w, _ := startWith(t, launched(t), "group", func(o *Options) {
		patient(o)
		o.OnFrame = func(line []byte) {
			var f frame
			if json.Unmarshal(line, &f) == nil && len(f.PIDs) > 0 {
				pids <- f.PIDs
			}
		}
	})
	got := <-pids
	st, err := w.Suspend()
	if err != nil {
		t.Fatal(err)
	}
	scope := &fakeScope{}
	if err := End(st, time.Second, spent{clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC))}, scope); err != nil {
		t.Fatal(err)
	}
	for _, pid := range got {
		gone(pid)
	}
	if scope.ended != 1 {
		t.Errorf("its scope was ended %d times, want once", scope.ended)
	}
	for _, pid := range []int{-1, 0, 1} {
		if err := End(State{Session: "w1", PID: pid}, time.Second, spent{}, scope); err == nil {
			t.Errorf("a handover naming process %d was acted on", pid)
		}
	}
}
