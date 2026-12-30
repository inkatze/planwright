package service

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/store"
)

const (
	fixtureEnv  = "PLANWRIGHT_SERVICE_FIXTURE"
	lifelineEnv = "PLANWRIGHT_SERVICE_LIFELINE"
	bound       = 4 * time.Second
	timer       = 15 * time.Minute
	redeliver   = 10 * time.Minute
)

// TestMain runs this test binary as the fixture worker when the environment
// names a mode, standing in for the installed claude.
func TestMain(m *testing.M) {
	switch mode := os.Getenv(fixtureEnv); mode {
	case "":
		cut := lifeline()
		rc := m.Run()
		cut()
		// Every worker a test started was waited for, or it is still a child.
		if pid, err := syscall.Wait4(-1, nil, syscall.WNOHANG, nil); !errors.Is(err, syscall.ECHILD) {
			fmt.Fprintf(os.Stderr, "a test left a process of its own: %d ended and was not waited for, 0 is one still running (%v)\n", pid, err)
			rc = 1
		}
		os.Exit(rc)
	case "parent":
		tied(os.Exit)
		cut := lifeline()
		parent()
		cut()
	default:
		tied(os.Exit)
		fixture(mode)
	}
	os.Exit(0)
}

// tied ends this process with the one whose lifeline it was started on.
func tied(exit func(int)) {
	// Opened without waiting for a writer, which may be gone, and read as a
	// descriptor: macOS tells Go's poller nothing of a pipe that closed.
	line, err := syscall.Open(os.Getenv(lifelineEnv), syscall.O_RDONLY|syscall.O_NONBLOCK|syscall.O_CLOEXEC, 0)
	if err := errors.Join(err, syscall.SetNonblock(line, false)); err != nil {
		panic(err)
	}
	go func() {
		for {
			if _, err := syscall.Read(line, make([]byte, 1)); !errors.Is(err, syscall.EINTR) {
				exit(1)
			}
		}
	}()
}

// lifeline is a pipe this process alone holds open to write, and every worker
// it starts reads: it closes when this process ends, however it ends, and a
// worker waiting for anything else ends with it. The caller keeps cut, or the
// pipe is collected and closes early.
func lifeline() (cut func()) {
	dir, err := os.MkdirTemp("", "pw-line-")
	if err != nil {
		panic(err)
	}
	at := filepath.Join(dir, "line")
	if err := errors.Join(syscall.Mkfifo(at, 0o600), os.Setenv(lifelineEnv, at)); err != nil {
		panic(err)
	}
	// Opened to read too, which waits for no reader.
	held, err := os.OpenFile(at, os.O_RDWR, 0)
	if err != nil {
		panic(err)
	}
	return func() { _, _ = held.Close(), os.RemoveAll(dir) }
}

// parent stands in for a test run that is killed: it starts the worker
// FIXTURE_WORKER names, says its process, speaks to it and waits for ever.
func parent() {
	worker := exec.CommandContext(context.Background(), os.Args[0])
	worker.Env = append(os.Environ(), fixtureEnv+"="+os.Getenv("FIXTURE_WORKER"))
	worker.Stdout, worker.Stderr = os.Stdout, os.Stderr
	in, err := worker.StdinPipe()
	if err != nil {
		panic(err)
	}
	if err := worker.Start(); err != nil {
		panic(err)
	}
	fmt.Println(worker.Process.Pid)
	if _, err := fmt.Fprintln(in, `{"type":"user","message":{"content":"go"}}`); err != nil {
		panic(err)
	}
	_ = worker.Wait()
}

// A stand-in worker ends with the run that started it, however that ends and
// whatever the worker is waiting for.
func TestNoStandInWorkerOutlivesItsRun(t *testing.T) {
	for _, mode := range []string{"tell", "stall"} {
		ready := filepath.Join(t.TempDir(), "ready")
		if err := syscall.Mkfifo(ready, 0o600); err != nil {
			t.Fatal(err)
		}
		run := exec.CommandContext(t.Context(), os.Args[0])
		run.Env = append(os.Environ(), fixtureEnv+"=parent", "FIXTURE_WORKER="+mode, "FIXTURE_READY="+ready, "TMPDIR="+t.TempDir())
		out, w, err := os.Pipe()
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { out.Close() })
		run.Stdout, run.Stderr = w, os.Stderr
		if err := errors.Join(run.Start(), w.Close()); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _, _ = run.Process.Kill(), run.Wait() })
		said := bufio.NewReader(out)
		var pid int
		if _, err := fmt.Fscanln(said, &pid); err != nil {
			t.Fatal(err)
		}
		if _, err := said.ReadString('\n'); err != nil {
			t.Fatal(err)
		}
		if err := run.Process.Kill(); err != nil {
			t.Fatal(err)
		}
		_ = run.Wait()
		// The worker holds the pipe's other end for as long as it lives.
		gone := make(chan struct{})
		go func() {
			defer close(gone)
			_, _ = io.Copy(io.Discard, said)
		}()
		if !within(gone) {
			t.Errorf("%s: worker %d outlived its run", mode, pid)
			_ = syscall.Kill(pid, syscall.SIGKILL)
			<-gone
		}
	}
}

// within waits for done while it starts a bounded number of processes, which a
// loaded host slows as it slows what is waited for.
func within(done <-chan struct{}) bool {
	for range 2000 {
		select {
		case <-done:
			return true
		default:
			_ = exec.CommandContext(context.Background(), "/bin/sh", "-c", "exit 0").Run()
		}
	}
	return false
}

// fixture is a worker that reads frames until its input ends. As "ask" it
// asks one permission prompt when first spoken to and reports the answer it
// read; as "stall" it asks the same but reads nothing more until the pipe
// FIXTURE_READY names is written and closed; as "forge" it calls the daemon under others'
// ids, to be judged and to acknowledge the item "p"; as "leave" it ends when spoken to; any mode reports each
// message it is told.
func fixture(mode string) {
	in := bufio.NewReader(os.Stdin)
	say := func(v map[string]any) {
		b, err := json.Marshal(v)
		if err != nil {
			panic(err)
		}
		if _, err := os.Stdout.Write(append(b, '\n')); err != nil {
			panic(err)
		}
	}
	result := func(text string) { say(map[string]any{"type": "result", "subtype": "success", "result": text}) }
	asked := false
	for {
		line, err := in.ReadBytes('\n')
		if err != nil {
			return
		}
		var f struct {
			Type     string `json:"type"`
			Response struct {
				Response json.RawMessage `json:"response"`
			} `json:"response"`
			Message struct {
				Content string `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(line, &f) != nil {
			result("an unreadable frame")
			continue
		}
		switch {
		case f.Type == "control_response":
			result("answered " + string(f.Response.Response))
		case mode == "forge":
			res, err := Ask(context.Background(), clock.NewFake(time.Unix(0, 0)), os.Getenv("FIXTURE_STORE"), time.Second,
				Request{Op: OpHook, Hook: []byte(`{"session_id":"mc","tool_name":"Bash","tool_input":{"command":"ls"}}`)})
			if err != nil {
				result("refused " + err.Error())
				continue
			}
			judged := []string{"judged as " + res.Decision.Session}
			for _, by := range []string{"mc", store.Operator} {
				if _, err := Ask(context.Background(), clock.NewFake(time.Unix(0, 0)), os.Getenv("FIXTURE_STORE"), time.Second,
					Request{Op: OpRead, Hook: as(by), Item: "p"}); err == nil || !strings.Contains(err.Error(), "not the owner") {
					judged = append(judged, fmt.Sprintf("acknowledging as %s: %v", by, err))
				}
			}
			result(strings.Join(judged, ", "))
		case mode == "leave":
			return
		case (mode == "ask" || mode == "stall") && !asked:
			asked = true
			say(map[string]any{"type": "control_request", "request_id": "req-1", "request": map[string]any{"subtype": "can_use_tool"}})
			if mode == "stall" {
				if _, err := os.ReadFile(os.Getenv("FIXTURE_READY")); err != nil {
					panic(err)
				}
			}
		case mode == "root":
			result(os.Getenv("PLANWRIGHT_ROOT") + " " + os.Getenv("CLAUDE_PLUGIN_ROOT"))
		default:
			result("told " + f.Message.Content)
		}
	}
}

// cue is a fake clock that says when the daemon's loop has begun a wait: its
// turn is over then, and the wait is on the clock. backoff says the same of
// the socket's wait after a call it could not take. The limit of one call never
// passes on it: a test moves it far faster than a worker's process gets to
// write, and the daemon would hang up on the worker.
type cue struct {
	*clock.Fake
	waiting, backoff chan struct{}
}

func (c cue) After(d time.Duration) <-chan time.Time {
	if d == requestLimit {
		return nil
	}
	w := c.Fake.After(d)
	if d == bound/2 {
		c.waiting <- struct{}{}
	}
	if d == acceptWait {
		select {
		case c.backoff <- struct{}{}:
		default:
		}
	}
	return w
}

type ending struct {
	why End
	to  Install
	err error
}

// rig is a daemon over a fixture store, with program alpha's mission control
// and the hub's, on a clock the test moves.
type rig struct {
	t      *testing.T
	dir    string
	s      *store.Store
	clk    cue
	o      Options
	d      *Daemon
	ended  chan ending
	live   atomic.Bool
	denied atomic.Bool
	mu     sync.Mutex
	at     Install
	verify error
	pushes []string
	logged []string
	hub    string
	// wrap, when set, stands between the daemon and its socket. unsettled is
	// a rig whose test holds up what the daemon runs beside its loop, which
	// each step otherwise waits for.
	wrap      func(net.Listener) net.Listener
	unsettled bool
	halt      func()
}

func newRig(t *testing.T) *rig {
	t.Helper()
	//nolint:usetesting // a socket's path must be short, which t.TempDir's is not on macOS
	dir, err := os.MkdirTemp("/tmp", "pw-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	r := &rig{t: t, dir: filepath.Join(dir, "s"), clk: cue{clock.NewFake(time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)), make(chan struct{}, 1), make(chan struct{}, 1)}, hub: "hub"}
	r.at = Install{Root: "/roots/1.0.0", Version: "1.0.0"}
	r.live.Store(true)
	if r.s, err = store.Open(t.Context(), store.Options{Dir: r.dir, BusyTimeout: 5 * time.Second, Snapshots: 2, Clock: r.clk}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { r.s.Close() })
	for id, program := range map[string]string{"mc": "alpha", "mc-hub": "hub"} {
		if err := r.s.LaunchSession(t.Context(), store.Session{ID: id, Type: call.MissionControl, Program: program}, store.Launch{Root: r.at.Root}); err != nil {
			t.Fatal(err)
		}
	}
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	r.o = Options{
		Store: r.s, Clock: r.clk, Install: r.at, Claude: self, Grace: time.Minute,
		Settings: func(context.Context) (Settings, error) {
			return Settings{Bound: bound, Duty: time.Hour, Update: time.Minute, Routing: r.routing(), Snapshot: 24 * time.Hour,
				Retention: map[string]store.Limit{"events": {MaxAge: time.Hour}}}, nil
		},
		Allowed: func(context.Context) (bool, error) { return !r.denied.Load(), nil },
		Live:    func(context.Context) (bool, error) { return r.live.Load(), nil },
		Judge: func(_ context.Context, payload []byte) (Decision, error) {
			id, err := store.SessionID(payload)
			return Decision{Session: id, Outcome: "ask", Check: "c"}, err
		},
		Notify: func(_ context.Context, key, text string) error {
			r.mu.Lock()
			defer r.mu.Unlock()
			r.pushes = append(r.pushes, key+" "+text)
			return nil
		},
		Installed: func(context.Context) (Install, error) {
			r.mu.Lock()
			defer r.mu.Unlock()
			return r.at, nil
		},
		Verify: func(context.Context, Install) error {
			r.mu.Lock()
			defer r.mu.Unlock()
			return r.verify
		},
		Log: func(line string) {
			r.mu.Lock()
			defer r.mu.Unlock()
			r.logged = append(r.logged, line)
		},
	}
	return r
}

func (r *rig) routing() store.Routing {
	return store.Routing{Hub: r.hub, Timer: timer, Redeliver: redeliver}
}

// start runs the daemon to the end of its first turn.
func (r *rig) start() {
	r.t.Helper()
	d, err := New(r.o)
	if err != nil {
		r.t.Fatal(err)
	}
	r.d = d
	r.run()
}

func (r *rig) run() {
	r.t.Helper()
	ln, err := Listen(r.t.Context(), r.dir)
	if err != nil {
		r.t.Fatal(err)
	}
	if r.wrap != nil {
		ln.Listener = r.wrap(ln.Listener)
	}
	ctx, stop := context.WithCancel(context.WithoutCancel(r.t.Context()))
	ended := make(chan ending, 1)
	r.ended = ended
	d := r.d
	over := make(chan struct{})
	go func() {
		defer close(over)
		why, to, err := d.Run(ctx, ln)
		ended <- ending{why, to, err}
	}()
	r.halt = func() {
		stop()
		// The loop may be at its cue, which no one waits for any more.
		for done := false; !done; {
			select {
			case <-r.clk.waiting:
			case <-over:
				done = true
			}
		}
	}
	halt := r.halt
	r.t.Cleanup(func() {
		halt()
		if err := d.StopWorkers(ctx); err != nil {
			r.t.Error(err)
		}
	})
	<-r.clk.waiting
	r.settle()
}

// settle waits for what the turn just over left running beside the loop.
func (r *rig) settle() {
	if !r.unsettled {
		r.d.checks.Wait()
	}
}

// step moves the clock and waits for the turn it starts to end.
func (r *rig) step(by time.Duration) {
	r.t.Helper()
	r.clk.Advance(by)
	select {
	case <-r.clk.waiting:
		r.settle()
	case e := <-r.ended:
		r.t.Fatalf("the daemon ended: %+v", e)
	}
}

// patience is how many turns until waits, far past what a loaded host needs:
// a clause that broke fails by name, not by the suite's timeout.
const patience = 100_000

// until moves the clock turn by turn until ok holds.
func (r *rig) until(ok func() bool) {
	r.t.Helper()
	for range patience {
		if ok() {
			return
		}
		r.step(bound / 2)
	}
	r.t.Fatal("what the test waits for never came")
}

func (r *rig) pushed() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	return slices.Clone(r.pushes)
}

func (r *rig) item(id string) store.Item {
	r.t.Helper()
	it, err := r.s.Item(r.t.Context(), id)
	if err != nil {
		r.t.Fatal(err)
	}
	return it
}

// raise has worker "w" ask the prompt "p".
func (r *rig) raise() {
	r.t.Helper()
	if _, err := r.s.Raise(r.t.Context(), r.routing(), "p", store.KindPrompt, "w", "secret text"); err != nil {
		r.t.Fatal(err)
	}
}

// worker records the row of a worker the daemon does not run.
func (r *rig) worker(id, program, launcher string) {
	r.t.Helper()
	if err := r.s.LaunchSession(r.t.Context(), store.Session{ID: id, Type: call.HeadlessWorker, Program: program}, store.Launch{Launcher: launcher, Root: r.at.Root}); err != nil {
		r.t.Fatal(err)
	}
}

func (r *rig) launch(mode string, env ...string) string {
	r.t.Helper()
	id, err := r.d.Launch(r.t.Context(), Launch{Row: store.Session{Type: call.HeadlessWorker, Program: "alpha"}, Launcher: "mc",
		Env: append(append(os.Environ(), fixtureEnv+"="+mode), env...), Prompt: "go"})
	if err != nil {
		r.t.Fatal(err)
	}
	return id
}

// asked waits until the worker's prompt has reached its owner.
func (r *rig) asked(worker string) {
	r.t.Helper()
	r.until(func() bool {
		it, err := r.s.Item(r.t.Context(), worker+":req-1")
		return err == nil && it.State == "delivered"
	})
}

// result is the text a worker's turn ended with, once it is in the inbox.
func (r *rig) result(worker, prefix string) store.Item {
	r.t.Helper()
	var found store.Item
	r.until(func() bool {
		ls, err := r.s.Listing(r.t.Context(), r.routing(), "mc")
		if err != nil {
			r.t.Fatal(err)
		}
		for _, l := range ls {
			if l.Item.Source == worker && l.Item.Kind == store.KindResult && strings.HasPrefix(l.Item.Body, prefix) {
				found = l.Item
				return true
			}
		}
		return false
	})
	return found
}

func (r *rig) ask(q Request) (Response, error) {
	r.t.Helper()
	return Ask(r.t.Context(), clock.NewFake(time.Unix(0, 0)), r.dir, time.Hour, q)
}

func as(session string) []byte { return []byte(`{"session_id":"` + session + `"}`) }

// REQ-E1.14: a prompt reaches its owner's inbox within the configured bound,
// raised at any moment of the daemon's round.
func TestAPromptReachesItsOwnerWithinTheBound(t *testing.T) {
	for _, late := range []time.Duration{0, time.Second, bound/2 - time.Millisecond} {
		r := newRig(t)
		r.start()
		r.worker("w", "alpha", "mc")
		r.clk.Advance(late)
		r.raise()
		r.step(bound - late)
		if it := r.item("p"); it.State != "delivered" || it.DeliveredTo != "mc" {
			t.Errorf("raised %s into a round, a bound later the prompt is %s, delivered to %q", late, it.State, it.DeliveredTo)
		}
	}
}

// REQ-E1.15: an unanswered prompt is raised to the escalation hub's mission
// control at its timer and pushed to the operator at twice it, and pushed at
// its timer with no hub configured, or with the hub's mission control as its
// owner.
func TestAnUnansweredPromptEscalatesOnTime(t *testing.T) {
	for name, c := range map[string]struct {
		hub, program, launcher string
		raised                 bool
	}{
		"through the hub":  {"hub", "alpha", "mc", true},
		"no hub":           {"", "alpha", "mc", false},
		"owned by the hub": {"hub", "orphan", "", false},
	} {
		r := newRig(t)
		r.hub = c.hub
		r.start()
		r.worker("w", c.program, c.launcher)
		r.raise()
		r.step(bound)
		r.step(timer - 2*bound)
		if got := r.pushed(); len(got) != 0 {
			t.Errorf("%s: pushed before the timer: %v", name, got)
		}
		r.step(bound)
		if !c.raised {
			if got := r.pushed(); len(got) != 1 {
				t.Errorf("%s: at the timer the pushes are %v, want one", name, got)
			}
			continue
		}
		esc := r.item("escalation:p")
		if esc.State != "delivered" || esc.DeliveredTo != "mc-hub" || strings.Contains(esc.Body, "secret") || len(r.pushed()) != 0 {
			t.Errorf("%s: at the timer: %+v, pushes %v", name, esc, r.pushed())
		}
		r.step(timer - bound)
		if len(r.pushed()) != 0 {
			t.Errorf("%s: pushed before twice the timer", name)
		}
		r.step(bound)
		if got := r.pushed(); len(got) != 1 || strings.Contains(got[0], "secret") {
			t.Errorf("%s: at twice the timer the pushes are %v, want one with no text of the prompt's", name, got)
		}
		r.step(timer)
		if got := r.pushed(); len(got) != 1 {
			t.Errorf("%s: pushed again: %v", name, got)
		}
	}
}

// REQ-H1.5: with the live switch off the daemon changes nothing: no delivery,
// no push, no session started or acted for. It still says how it would decide.
func TestWithTheSwitchOffTheDaemonActsForNoSession(t *testing.T) {
	r := newRig(t)
	r.live.Store(false)
	r.start()
	r.worker("w", "alpha", "mc")
	r.raise()
	r.step(3 * timer)
	if it := r.item("p"); it.State != "queued" || it.RaisedTo != "" || len(r.pushed()) != 0 {
		t.Errorf("the prompt is %+v with pushes %v, want it untouched", it, r.pushed())
	}
	if _, err := r.d.Launch(t.Context(), Launch{Row: store.Session{Type: call.HeadlessWorker}}); err == nil {
		t.Error("a session was launched")
	}
	for _, op := range []string{OpAnswer, OpRead} {
		if _, err := r.ask(Request{Op: op, Hook: as("mc"), Item: "p", Text: "{}"}); !errors.Is(err, ErrRefused) || !strings.Contains(err.Error(), "switch is off") {
			t.Errorf("%s: %v", op, err)
		}
	}
	if res, err := r.ask(Request{Op: OpHook, Hook: as("w")}); err != nil || res.Decision == nil || res.Decision.Session != "w" {
		t.Errorf("the shadow decision: %+v, %v", res, err)
	}
	if res, err := r.ask(Request{Op: OpStatus}); err != nil || res.Status.Live || res.Status.PID != os.Getpid() || res.Status.Root != r.at.Root {
		t.Errorf("the status: %+v, %v", res.Status, err)
	}
}

// REQ-E1.9: an answer longer than any frame cap reaches the worker whole
// through the daemon.
func TestALongAnswerReachesTheWorkerWhole(t *testing.T) {
	r := newRig(t)
	r.start()
	w := r.launch("ask")
	r.asked(w)
	text := `{"behavior":"deny","message":"` + strings.Repeat("no, and here is why; ", 200<<10) + `"}`
	if _, err := r.ask(Request{Op: OpAnswer, Hook: as("mc"), Item: w + ":req-1", Text: text}); err != nil {
		t.Fatal(err)
	}
	if got := r.result(w, "answered "); got.Body != "answered "+text {
		t.Errorf("the worker read %d bytes of the %d answered", len(got.Body)-len("answered "), len(text))
	}
}

// REQ-E1.9: an answer the channel cannot carry whole is refused with its
// sender told, and nothing of it is stored.
func TestAnAnswerTheChannelCannotCarryIsRefused(t *testing.T) {
	r := newRig(t)
	r.start()
	w := r.launch("ask")
	id := w + ":req-1"
	r.asked(w)
	for name, c := range map[string]struct{ by, text, want string }{
		"too long":        {"mc", `"` + strings.Repeat("a", MaxAnswer) + `"`, "longer than its channel carries whole"},
		"no JSON":         {"mc", "yes", "not delivered"},
		"two values":      {"mc", "{} {}", "not delivered"},
		"another session": {"mc-hub", "{}", "not the owner"},
		"the asker":       {w, "{}", "this daemon runs"},
	} {
		_, err := r.ask(Request{Op: OpAnswer, Hook: as(c.by), Item: id, Text: c.text})
		if !errors.Is(err, ErrRefused) || !strings.Contains(err.Error(), c.want) {
			t.Errorf("%s: %v, want the sender told %q", name, err, c.want)
		}
	}
	if err := r.d.takeAnswer(t.Context(), id, w, "{}"); err == nil || !strings.Contains(err.Error(), "cannot answer its own") {
		t.Errorf("the asker, from its own process: %v", err)
	}
	if _, err := r.ask(Request{Op: OpAnswer, Hook: as("mc"), Item: id, Text: strings.Repeat("a", MaxRequest)}); !errors.Is(err, ErrTooLong) {
		t.Errorf("a request past the socket's bound: %v", err)
	}
	if it := r.item(id); it.State != "delivered" || it.Answer != "" {
		t.Errorf("a refused answer left the prompt %s with %q", it.State, it.Answer)
	}
}

// REQ-B1.9: the caller is the session the harness names. Another session's id
// beside it, or inside the call, is not read.
func TestACallNamingAnotherSessionIsTheHarnesssSession(t *testing.T) {
	r := newRig(t)
	r.start()
	r.worker("w", "alpha", "mc")
	r.raise()
	r.step(bound)
	raw := func(op, item string) Response {
		t.Helper()
		c, err := dial(t.Context(), r.dir)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		payload, err := json.Marshal([]byte(`{"session_id":"w","tool_name":"Bash","tool_input":{"command":"ls","session_id":"mc"}}`))
		if err != nil {
			t.Fatal(err)
		}
		if _, err := fmt.Fprintf(c, `{"op":%q,"session":"mc","session_id":"mc","by":"mc","item":%q,"hook":%s}`, op, item, payload); err != nil {
			t.Fatal(err)
		}
		if err := c.CloseWrite(); err != nil {
			t.Fatal(err)
		}
		b, err := io.ReadAll(c)
		if err != nil {
			t.Fatal(err)
		}
		var res Response
		if err := json.Unmarshal(b, &res); err != nil {
			t.Fatal(err)
		}
		return res
	}
	if res := raw(OpHook, ""); res.Decision == nil || res.Decision.Session != "w" {
		t.Errorf("judged as %+v, want the harness's session", res)
	}
	if res := raw(OpRead, "p"); !strings.Contains(res.Error, "not the owner") {
		t.Errorf("an acknowledgement as another session: %+v", res)
	}
	if it := r.item("p"); it.State != "delivered" {
		t.Errorf("the prompt is %s", it.State)
	}
	if _, err := r.ask(Request{Op: OpRead, Hook: as("mc"), Item: "p"}); err != nil {
		t.Errorf("the owner's own acknowledgement: %v", err)
	}
}

// REQ-B1.9: a worker the daemon started is the session its spawn record names,
// even when the payload it sends names another.
func TestAnOwnedWorkerCannotNameAnotherSession(t *testing.T) {
	r := newRig(t)
	r.start()
	r.worker("w", "alpha", "mc")
	r.raise()
	w := r.launch("forge", "FIXTURE_STORE="+r.dir)
	if got := r.result(w, ""); got.Body != "judged as "+w {
		t.Errorf("the worker was %q, want its own session %s and no other's item", got.Body, w)
	}
	if it := r.item("p"); it.State == "read" {
		t.Error("the worker acknowledged its owner's item")
	}
}

// REQ-F1.4: an update moves the daemon and its workers onto the new root, new
// sessions start on it, and every session left on the old one is raised to its
// owner.
func TestAnUpdateMovesTheDaemonAndRaisesStaleSessions(t *testing.T) {
	r := newRig(t)
	r.start()
	w := r.launch("ask")
	r.worker("old", "alpha", "mc")
	r.asked(w)
	next := Install{Root: "/roots/2.0.0", Version: "2.0.0"}
	r.moves(next)
	given, err := r.d.Suspend(t.Context())
	if err != nil || len(given) != 1 {
		t.Fatalf("handed over %d workers, %v", len(given), err)
	}
	r.o.Install = next
	d, err := New(r.o)
	if err != nil {
		t.Fatal(err)
	}
	if err := d.Adopt(t.Context(), given); err != nil {
		t.Fatal(err)
	}
	r.d = d
	r.run()
	if _, err := r.ask(Request{Op: OpAnswer, Hook: as("mc"), Item: w + ":req-1", Text: `{"behavior":"allow"}`}); err != nil {
		t.Fatal(err)
	}
	r.result(w, `answered {"behavior":"allow"}`)
	fresh := r.launch("root")
	if got := r.result(fresh, ""); got.Body != next.Root+" "+next.Root {
		t.Errorf("a new session runs on %q, want %s", got.Body, next.Root)
	}
	r.until(func() bool {
		its, err := r.s.Listing(t.Context(), r.routing(), "mc")
		if err != nil {
			t.Fatal(err)
		}
		raised := map[string]bool{}
		for _, l := range its {
			if l.Item.Kind == store.KindFailure && l.Item.State == "delivered" {
				raised[l.Item.Source] = true
			}
		}
		if raised[fresh] {
			t.Fatal("the session on the new root was raised")
		}
		return raised[w] && raised["old"] && raised["mc"]
	})
}

// moves installs next and waits for the daemon to end on its way there.
func (r *rig) moves(next Install) {
	r.t.Helper()
	r.mu.Lock()
	r.at = next
	r.mu.Unlock()
	for {
		r.clk.Advance(time.Minute)
		select {
		case <-r.clk.waiting:
		case e := <-r.ended:
			if e.why != Moved || e.to != next || e.err != nil {
				r.t.Fatalf("the daemon ended as %+v, want it moved to %v", e, next)
			}
			return
		}
	}
}

// A daemon started on an older executable, the installed version's not yet
// there, moves once it is: the root is the same and the version is not.
func TestADaemonMovesOntoItsOwnRootsVersion(t *testing.T) {
	r := newRig(t)
	r.o.Install.Version = "0.9.0"
	r.start()
	r.moves(r.at)
}

// A new install whose executable does not run is not moved to: the daemon
// stays and says why.
func TestAnInstallThatDoesNotRunIsNotMovedTo(t *testing.T) {
	r := newRig(t)
	r.verify = errors.New("no verified copy")
	r.start()
	r.mu.Lock()
	r.at = Install{Root: "/roots/2.0.0", Version: "2.0.0"}
	r.mu.Unlock()
	r.until(func() bool { r.clk.Advance(time.Minute - bound/2); return r.d.Status().Failing["update"] != "" })
	r.step(time.Minute)
	st := r.d.Status()
	if st.Root != "/roots/1.0.0" || !strings.Contains(st.Failing["update"], "no verified copy") {
		t.Errorf("the status is %+v", st)
	}
	// A new session still starts on the installed root.
	if got := r.result(r.launch("root"), ""); got.Body != "/roots/2.0.0 /roots/2.0.0" {
		t.Errorf("a new session runs on %q", got.Body)
	}
}

// REQ-B1.4: a daemon whose operator's yes is withdrawn stops.
func TestADaemonStopsWhenTheYesIsWithdrawn(t *testing.T) {
	r := newRig(t)
	r.start()
	r.denied.Store(true)
	r.clk.Advance(bound)
	if e := <-r.ended; e.why != Disallowed || e.err != nil {
		t.Errorf("the daemon ended as %+v", e)
	}
	if Reachable(t.Context(), r.dir) {
		t.Error("a stopped daemon still takes calls")
	}
}

// One daemon serves a store, behind a socket and a directory no other user
// reaches, and a dead daemon's socket keeps no one out.
func TestOneDaemonServesAStore(t *testing.T) {
	r := newRig(t)
	if _, err := Ask(t.Context(), r.clk, r.dir, time.Hour, Request{Op: OpStatus}); !errors.Is(err, ErrNoDaemon) {
		t.Errorf("a call with no daemon: %v", err)
	}
	dead, err := (&net.ListenConfig{}).Listen(t.Context(), "unix", filepath.Join(r.dir, socketName))
	if err != nil {
		t.Fatal(err)
	}
	if u, ok := dead.(*net.UnixListener); ok {
		u.SetUnlinkOnClose(false)
	}
	dead.Close()
	if _, err := Ask(t.Context(), r.clk, r.dir, time.Hour, Request{Op: OpStatus}); !errors.Is(err, ErrNoDaemon) {
		t.Errorf("a call on a dead daemon's socket: %v", err)
	}
	ln, err := Listen(t.Context(), r.dir)
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	if fi, err := os.Lstat(filepath.Join(r.dir, socketName)); err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("the socket's mode: %v, %v", fi.Mode(), err)
	}
	if _, err := Listen(t.Context(), r.dir); !errors.Is(err, ErrServed) {
		t.Errorf("a second daemon: %v", err)
	}
	open := t.TempDir()
	if err := os.Chmod(open, 0o755); err != nil {
		t.Fatal(err)
	}
	if ln, err := Listen(t.Context(), open); err == nil {
		ln.Close()
		t.Error("a daemon listened in a directory others can reach")
	}
	if _, err := Listen(t.Context(), filepath.Join(r.dir, strings.Repeat("d", maxSocketPath))); err == nil || !strings.Contains(err.Error(), "longer than") {
		t.Errorf("a path past a socket's bound: %v", err)
	}
}

// The store's upkeep runs on its timer, and one part failing keeps no other
// from running.
func TestDutiesRunOnTheirTimer(t *testing.T) {
	r := newRig(t)
	// Each round of duties reads the settings again; the one more read is the
	// daemon's own, at its start.
	var reads atomic.Int32
	set := r.o.Settings
	r.o.Settings = func(ctx context.Context) (Settings, error) {
		reads.Add(1)
		s, err := set(ctx)
		s.Retention["no-such-table"] = store.Limit{MaxAge: time.Hour}
		return s, err
	}
	if err := r.s.AddEvent(t.Context(), "w", "fixture", "old"); err != nil {
		t.Fatal(err)
	}
	r.start()
	if n := reads.Load() - 1; n != 1 {
		t.Fatalf("%d rounds at the start", n)
	}
	r.step(time.Hour - bound)
	if reads.Load() != 2 {
		t.Error("the duties ran before their timer")
	}
	r.step(2 * bound)
	if reads.Load() != 3 {
		t.Error("the duties did not run at their timer")
	}
	if snaps, err := filepath.Glob(filepath.Join(r.dir, "snapshots", "*.db")); err != nil || len(snaps) == 0 {
		t.Errorf("no snapshot was taken: %v, %v", snaps, err)
	}
	if n, err := r.s.Prune(t.Context(), "events", store.Limit{MaxAge: time.Hour}); err != nil || n != 0 {
		t.Errorf("retention left %d old events: %v", n, err)
	}
	if st := r.d.Status(); !strings.Contains(st.Failing["retention of no-such-table"], "is not pruned") {
		t.Errorf("the failing duty is not in the status: %v", st.Failing)
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(r.logged) != 1 {
		t.Errorf("the lasting failure was logged as %v, want once", r.logged)
	}
}

// A message for a session the daemon runs is written to it.
func TestADeliveryIsWrittenToAnOwnedSession(t *testing.T) {
	r := newRig(t)
	r.start()
	lead := r.launch("tell")
	r.result(lead, "told go")
	r.worker("w", "alpha", lead)
	r.raise()
	if got := r.result(lead, "told planwright inbox"); !strings.Contains(got.Body, "item p:") || !strings.HasSuffix(got.Body, "secret text") {
		t.Errorf("the owner read %q", got.Body)
	}
}

// Two decisions are compared only when one check made both.
func TestCompare(t *testing.T) {
	a := Decision{Session: "s", Outcome: "allow", Tier: "parser", Digest: "d", Check: "c"}
	b := a
	b.Outcome = "ask"
	other := b
	other.Check = "another"
	for name, c := range map[string]struct {
		daemon  Decision
		differs string
		ok      bool
	}{"the same": {a, "", true}, "another outcome": {b, FieldDecision, true}, "another check": {other, "", false}} {
		if differs, ok := Compare(a, c.daemon); differs != c.differs || ok != c.ok {
			t.Errorf("%s: %q, %v", name, differs, ok)
		}
	}
	if _, ok := Compare(Decision{}, Decision{}); ok {
		t.Error("decisions naming no check were compared")
	}
}

// The scope's commands go to the user's own manager: a worker is wrapped by
// systemd-run, and what is left in an active scope is killed.
func TestTheSystemdScope(t *testing.T) {
	dir := t.TempDir()
	calls := filepath.Join(dir, "calls")
	state := filepath.Join(dir, "state")
	ctl := filepath.Join(dir, "systemctl")
	if err := os.WriteFile(ctl, []byte("#!/bin/sh\necho \"$*\" >>'"+calls+"'\ncase \"$*\" in *ActiveState*) cat '"+state+"' ;; esac\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	start := filepath.Join(dir, "systemd-run")
	s := Systemd{Clock: clock.NewFake(time.Unix(0, 0)), Run: start, Control: ctl}
	// One too old for the option every worker is started with gives no scope.
	for said, want := range map[string]bool{
		"systemd 254 (254.5-1)": true, "systemd 259 (259.9-0ubuntu0.1)\n+PAM -AUDIT": true, "systemd 1000~rc1": true,
		"systemd 253 (253.10-1)": false, "systemd 99": false, "systemd": false, "": false, "another 300": false,
	} {
		if err := os.WriteFile(start, []byte("#!/bin/sh\n[ \"$*\" = --version ] || exit 1\nprintf '%b\\n' '"+said+"'\n"), 0o700); err != nil {
			t.Fatal(err)
		}
		if err := s.Answers(); (err == nil) != want {
			t.Errorf("a launcher that says %q answers %v", said, err)
		}
	}
	sc := s.Scope("abc")
	name, args := sc.Wrap("/bin/claude", []string{"-p"})
	if got := name + " " + strings.Join(args, " "); got != start+" --user --scope --quiet --collect --expand-environment=no --unit=planwright-worker-abc -- /bin/claude -p" {
		t.Errorf("wrapped as %s", got)
	}
	for _, c := range []struct {
		state string
		kills int
	}{{"inactive", 0}, {"active", 1}} {
		if err := os.WriteFile(state, []byte(c.state+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		if err := sc.Kill(); err != nil {
			t.Fatal(err)
		}
		b, err := os.ReadFile(calls)
		if err != nil {
			t.Fatal(err)
		}
		if n := strings.Count(string(b), "--user kill --signal=SIGKILL planwright-worker-abc.scope"); n != c.kills {
			t.Errorf("an %s scope was killed %d times, want %d", c.state, n, c.kills)
		}
	}
	if err := (Systemd{Clock: s.Clock, Run: start, Control: filepath.Join(dir, "none")}).Answers(); err == nil {
		t.Error("a missing manager answered")
	}
}
