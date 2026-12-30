// Package supervisor runs one worker: the installed claude in stream-json
// mode, leading a session of its own, its standard input written by one
// writer. What ends each turn, and each permission prompt, is stored as an
// item for the worker's owner.
package supervisor

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/store"
)

// Items is where the worker's items are stored.
type Items interface {
	Raise(ctx context.Context, rt store.Routing, id string, kind store.Kind, source, body string) (store.Item, error)
}

// Options are one worker's launch.
type Options struct {
	// Claude is the installed claude's absolute path.
	Claude string
	Args   []string
	Dir    string
	Env    []string
	// Session is the worker's session id, the source of its items.
	Session string
	Items   Items
	Routing store.Routing
	// Grace is how long stop waits, on Clock, after the polite signal before
	// it kills the group.
	Grace time.Duration
	Clock clock.Clock
	// Scope, when set, is the worker's cgroup scope: it holds every process
	// the worker starts, one that left the worker's group included.
	Scope Scope
	// OnItem and OnFrame, when set, see each item stored and each line the
	// worker writes.
	OnItem  func(store.Item)
	OnFrame func([]byte)
	Stderr  io.Writer
}

// Scope holds a worker's processes. Wrap gives the command that starts the
// worker inside it, in the same process, and Kill ends every process left in
// it, reporting none for a scope already empty.
type Scope interface {
	Wrap(name string, args []string) (string, []string)
	Kill() error
}

// Worker is one running worker.
type Worker struct {
	o    Options
	pid  int
	wait func() error
	// write is the one writer's lock: a frame goes out whole before the next.
	write sync.Mutex
	in    *os.File
	out   *os.File

	// run tells this run's turn items from an earlier run's under the same
	// session: an item id already stored is not stored again.
	run string
	mu  sync.Mutex
	// rest is the part of a line read before a handover; handing is set while
	// one is asked for, and handed once the reader has stopped for it.
	rest    []byte
	handing bool
	handed  bool

	open int
	turn int
	errs []error

	done    chan struct{}
	stopped sync.Once
	stopErr error
}

// Start launches the worker.
func Start(ctx context.Context, o Options) (*Worker, error) {
	switch {
	case !filepath.IsAbs(o.Claude):
		return nil, fmt.Errorf("supervisor: claude must be named by its absolute path, not %q", o.Claude)
	case o.Session == "" || o.Items == nil || o.Clock == nil:
		return nil, errors.New("supervisor: a worker needs its session id, a store for its items and a clock")
	}
	// The worker outlives the call that starts it: Stop ends it, and ends its
	// whole group, which a cancelled context would not.
	name, args := o.Claude, o.Args
	if o.Scope != nil {
		name, args = o.Scope.Wrap(name, args)
	}
	//nolint:gosec // the installed claude, named by its absolute path
	cmd := exec.CommandContext(context.WithoutCancel(ctx), name, args...)
	cmd.Dir, cmd.Env, cmd.Stderr = o.Dir, o.Env, o.Stderr
	// The leader of a new session leads a new group too, so the worker's process
	// id names both, and the group holds processes of that session alone.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	in, inOK := stdin.(*os.File)
	out, outOK := stdout.(*os.File)
	if !inOK || !outOK {
		return nil, errors.New("supervisor: the worker's pipes are not files, so they could not be handed over")
	}
	run := make([]byte, 8)
	if _, err := rand.Read(run); err != nil {
		return nil, err
	}
	if err := cmd.Start(); err != nil {
		return nil, fmt.Errorf("supervisor: starting the worker: %w", err)
	}
	w := &Worker{o: o, pid: cmd.Process.Pid, wait: cmd.Wait, in: in, out: out, run: hex.EncodeToString(run), done: make(chan struct{})}
	go w.read(context.WithoutCancel(ctx), nil)
	return w, nil
}

// Session is the worker's session id.
func (w *Worker) Session() string { return w.o.Session }

// PID is the worker's process, which leads its group.
func (w *Worker) PID() int { return w.pid }

// Say writes a user message and opens a turn. A message sent while a turn is
// open queues a turn of its own, ended by its own result.
func (w *Worker) Say(text string) error {
	b, err := json.Marshal(map[string]any{"type": "user", "message": map[string]string{"role": "user", "content": text}})
	if err != nil {
		return err
	}
	// Opened before the write, so a result read straight after it never
	// closes a turn not yet counted.
	w.mu.Lock()
	w.open++
	w.mu.Unlock()
	if err := w.frame(b); err != nil {
		w.mu.Lock()
		w.open = max(0, w.open-1)
		w.mu.Unlock()
		return err
	}
	return nil
}

// Respond answers a permission prompt by its request id, whole.
func (w *Worker) Respond(requestID string, response json.RawMessage) error {
	if !json.Valid(response) {
		return errors.New("supervisor: the answer is not one JSON value")
	}
	b, err := json.Marshal(map[string]any{"type": "control_response",
		"response": map[string]any{"subtype": "success", "request_id": requestID, "response": response}})
	if err != nil {
		return err
	}
	return w.frame(b)
}

// frame writes one frame and its newline in one write, under the one
// writer's lock.
func (w *Worker) frame(b []byte) error {
	var compact bytes.Buffer
	if err := json.Compact(&compact, b); err != nil {
		return err
	}
	compact.WriteByte('\n')
	w.write.Lock()
	defer w.write.Unlock()
	_, err := w.in.Write(compact.Bytes())
	return err
}

// read takes the worker's frames until its output ends, then waits for the
// process and stores what ended an open turn.
// Asked to hand the worker over, it stops there instead and keeps the part
// line it holds. rest is what the supervisor before this one held.
func (w *Worker) read(ctx context.Context, rest []byte) {
	defer close(w.done)
	r := bufio.NewReader(w.out)
	for {
		line, err := r.ReadBytes('\n')
		if len(rest) > 0 {
			line, rest = append(rest, line...), nil
		}
		if errors.Is(err, os.ErrDeadlineExceeded) {
			if w.handOff(line) {
				return
			}
			// The handover was given up; its deadline goes with it.
			rest = line
			continue
		}
		if len(bytes.TrimSpace(line)) > 0 {
			w.line(ctx, bytes.TrimSpace(line))
		}
		if err != nil {
			break
		}
	}
	exit := w.wait()
	w.mu.Lock()
	open := w.open
	w.mu.Unlock()
	if open > 0 {
		status := "it exited cleanly"
		if exit != nil {
			status = exit.Error()
		}
		w.endTurn(ctx, workerEnded+status+") before its turn ended, with no result")
	}
}

type outFrame struct {
	Type      string          `json:"type"`
	Subtype   string          `json:"subtype"`
	IsError   bool            `json:"is_error"`
	Result    string          `json:"result"`
	Errors    []string        `json:"errors"`
	RequestID string          `json:"request_id"`
	Request   json.RawMessage `json:"request"`
}

func (w *Worker) line(ctx context.Context, line []byte) {
	if w.o.OnFrame != nil {
		w.o.OnFrame(line)
	}
	var f outFrame
	if json.Unmarshal(line, &f) != nil {
		return
	}
	switch f.Type {
	case "result":
		body := f.Result
		if f.IsError {
			why := strings.Join(f.Errors, "; ")
			if why == "" {
				why = f.Result
			}
			body = fmt.Sprintf("%s%s): %s", turnFailed, f.Subtype, why)
		}
		w.endTurn(ctx, body)
	case "control_request":
		var req struct {
			Subtype string `json:"subtype"`
		}
		if json.Unmarshal(f.Request, &req) == nil && req.Subtype == "can_use_tool" && f.RequestID != "" {
			w.raise(ctx, w.o.Session+":"+f.RequestID, store.KindPrompt, string(line))
		}
	}
}

// How the item of a turn that did not finish its work begins.
const (
	workerEnded = "the worker's process ended ("
	turnFailed  = "the turn ended with an error ("
)

// CutShort reports whether a result item's body says that its turn ended with
// the process or with an error, rather than with a report.
func CutShort(body string) bool {
	return strings.HasPrefix(body, workerEnded) || strings.HasPrefix(body, turnFailed)
}

func (w *Worker) endTurn(ctx context.Context, body string) {
	w.mu.Lock()
	w.open = max(0, w.open-1)
	w.turn++
	n := w.turn
	w.mu.Unlock()
	w.raise(ctx, fmt.Sprintf("%s:turn:%s:%d", w.o.Session, w.run, n), store.KindResult, body)
}

func (w *Worker) raise(ctx context.Context, id string, kind store.Kind, body string) {
	it, err := w.o.Items.Raise(ctx, w.o.Routing, id, kind, w.o.Session, body)
	if err != nil {
		w.mu.Lock()
		w.errs = append(w.errs, fmt.Errorf("supervisor: storing %s: %w", id, err))
		w.mu.Unlock()
		return
	}
	if w.o.OnItem != nil {
		w.o.OnItem(it)
	}
}

// Done is closed once the worker's process has ended and its last item is
// stored.
func (w *Worker) Done() <-chan struct{} { return w.done }

// killGroup signals every process of a group. A signal refused because they
// have all ended is given as ESRCH. A test stands in for it.
var killGroup = func(pgid int, sig syscall.Signal) error {
	err := syscall.Kill(-pgid, sig)
	if errors.Is(err, syscall.EPERM) && groupEnded(pgid) {
		return syscall.ESRCH
	}
	return err
}

// Stop ends every process of the worker's group: the polite signal, then,
// past the grace or once the leader has ended, the kill, so a member that
// ignores the first or outlives the leader still ends. It returns any item
// the worker could not store. The exception is a worker already done when
// stop is called: nothing is signalled, and a member of its group still
// running is left running, unless its scope holds it. A worker handed over is
// another supervisor's, so stop does nothing.
func (w *Worker) Stop() error {
	w.stopped.Do(func() {
		w.mu.Lock()
		handed := w.handed
		w.mu.Unlock()
		if handed {
			return
		}
		pgid := w.pid
		// A leader already reaped before stop frees its id: the group may be
		// gone and the id another process's, so it is signalled no more.
		ended := false
		select {
		case <-w.done:
			ended = true
		default:
		}
		signal := func(sig syscall.Signal) error {
			if ended {
				return nil
			}
			if err := killGroup(pgid, sig); err != nil && !errors.Is(err, syscall.ESRCH) {
				return err
			}
			return nil
		}
		errs := []error{signal(syscall.SIGTERM)}
		select {
		case <-w.done:
		case <-w.o.Clock.After(w.o.Grace):
		}
		errs = append(errs, signal(syscall.SIGKILL))
		if w.o.Scope != nil {
			errs = append(errs, w.o.Scope.Kill())
		}
		// A process that left the group can still hold the worker's output
		// open, so its end never reaches the reader: past the grace, the read
		// end is closed under it.
		select {
		case <-w.done:
		case <-w.o.Clock.After(w.o.Grace):
			if err := w.out.Close(); err != nil && !errors.Is(err, os.ErrClosed) {
				errs = append(errs, err)
			}
		}
		<-w.done
		w.write.Lock()
		// Waiting for the process closed it already.
		if err := w.in.Close(); err != nil && !errors.Is(err, os.ErrClosed) {
			errs = append(errs, err)
		}
		w.write.Unlock()
		w.mu.Lock()
		errs = append(errs, w.errs...)
		w.mu.Unlock()
		w.stopErr = errors.Join(errs...)
	})
	return w.stopErr
}
