package supervisor

import (
	"context"
	"errors"
	"fmt"
	"os"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
)

// ErrEnded is a handover asked of a worker whose process has ended.
var ErrEnded = errors.New("supervisor: the worker has ended, so there is nothing to hand over")

// State is a running worker as one supervisor hands it to the next in the
// same process, across an exec: its process, its pipes as open descriptors
// that survive the exec, and where its turns stand.
type State struct {
	Session string   `json:"session"`
	PID     int      `json:"pid"`
	In      int      `json:"in"`
	Out     int      `json:"out"`
	Run     string   `json:"run"`
	Open    int      `json:"open"`
	Turn    int      `json:"turn"`
	Rest    []byte   `json:"rest,omitempty"`
	Errs    []string `json:"errs,omitempty"`
}

// Suspend stops reading the worker and gives what Adopt needs to go on with
// it. The worker keeps running, its output waiting in its pipe. The caller
// starts no process between the two: the descriptors would leak into it. One
// that cannot be handed over stays this supervisor's, as it was.
func (w *Worker) Suspend() (State, error) {
	st, err := w.suspend()
	if err != nil {
		return State{}, err
	}
	// The copies are the next supervisor's; these are done with, whatever
	// closing them says.
	_, _ = w.in.Close(), w.out.Close()
	return st, nil
}

func (w *Worker) suspend() (st State, err error) {
	select {
	case <-w.done:
		// Waiting for the process closed the pipes already.
		return State{}, ErrEnded
	default:
	}
	// Copied while the reader still runs, so a host with no descriptor left
	// costs the worker nothing.
	if st.In, err = inheritable(w.in); err != nil {
		return State{}, w.unlessEnded(err)
	}
	defer func() {
		if err != nil {
			err = errors.Join(err, syscall.Close(st.In))
		}
	}()
	if st.Out, err = inheritable(w.out); err != nil {
		return st, w.unlessEnded(err)
	}
	defer func() {
		if err != nil {
			err = errors.Join(err, syscall.Close(st.Out))
		}
	}()
	if err := w.stopReading(); err != nil {
		return st, err
	}
	w.write.Lock()
	defer w.write.Unlock()
	w.mu.Lock()
	defer w.mu.Unlock()
	st.Session, st.PID, st.Run, st.Open, st.Turn, st.Rest = w.o.Session, w.pid, w.run, w.open, w.turn, w.rest
	for _, e := range w.errs {
		st.Errs = append(st.Errs, e.Error())
	}
	return st, nil
}

// unlessEnded is err, or ErrEnded for a worker whose end closed the pipe under
// the call that failed. The library names that no way a caller can test, so it
// is told by what it is not: the system's own refusal.
func (w *Worker) unlessEnded(err error) error {
	var refusal syscall.Errno
	if errors.As(err, &refusal) || errors.Is(err, os.ErrNoDeadline) {
		return err
	}
	select {
	case <-w.done:
		return ErrEnded
	case <-w.o.Clock.After(w.o.Grace):
		return err
	}
}

// stopReading has the reader stop for a handover. A worker that closed its
// output and still runs has no reader to stop, only one waiting for its end:
// past the grace it is kept.
func (w *Worker) stopReading() error {
	w.mu.Lock()
	w.handing = true
	w.mu.Unlock()
	// Any time in the past ends a read under way at once.
	err := w.out.SetReadDeadline(time.Unix(1, 0))
	if err != nil {
		err = w.unlessEnded(err)
	} else {
		select {
		case <-w.done:
		case <-w.o.Clock.After(w.o.Grace):
			err = fmt.Errorf("supervisor: worker %s closed its output and has not ended", w.o.Session)
		}
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.handed {
		return nil
	}
	w.handing = false
	select {
	case <-w.done:
		return ErrEnded
	default:
	}
	if err != nil {
		// Its reader, if it still has one, goes on.
		_ = w.out.SetReadDeadline(time.Time{})
	}
	return err
}

// handOff stops the reader for a handover still asked for, keeping the part
// line it holds.
func (w *Worker) handOff(line []byte) bool {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.handing {
		w.rest, w.handed = line, true
	}
	return w.handing
}

// End ends the processes of a handed-over worker that no one will adopt: the
// polite signal to its group, then, once it has ended or past the grace, the
// kill, and what is left in its scope. Its pipes end with this process.
func End(st State, grace time.Duration, clk clock.Clock, scope Scope) error {
	if st.PID <= 1 {
		return fmt.Errorf("supervisor: the handed-over worker %s names no process", st.Session)
	}
	signal := func(sig syscall.Signal) error {
		if err := killGroup(st.PID, sig); err != nil && !errors.Is(err, syscall.ESRCH) {
			return err
		}
		return nil
	}
	errs := []error{signal(syscall.SIGTERM)}
	over := make(chan struct{})
	go func() {
		defer close(over)
		if p, err := os.FindProcess(st.PID); err == nil {
			_, _ = p.Wait()
		}
	}()
	select {
	case <-over:
	case <-clk.After(grace):
	}
	errs = append(errs, signal(syscall.SIGKILL))
	if scope != nil {
		errs = append(errs, scope.Kill())
	}
	return errors.Join(errs...)
}

// lowestHanded is the lowest descriptor a handover uses. The program between
// the two supervisors is a shell script, which opens low descriptors of its
// own by number and would close a pipe it found there.
const lowestHanded = 64

// dup copies a descriptor; a test stands in for a host with none left.
var dup = syscall.Dup

// inheritable duplicates a file's descriptor to one no lower than
// lowestHanded; the copy survives an exec.
func inheritable(f *os.File) (int, error) {
	raw, err := f.SyscallConn()
	if err != nil {
		return 0, err
	}
	var fd int
	var dupErr error
	if err := raw.Control(func(from uintptr) { fd, dupErr = dupHigh(int(from)) }); err != nil {
		return 0, err
	}
	return fd, dupErr
}

// dupHigh duplicates until the lowest free descriptor is high enough, then
// closes the copies it passed. The standard library has no call that asks for
// a lowest descriptor on every platform.
func dupHigh(from int) (fd int, err error) {
	var passed []int
	defer func() {
		for _, p := range passed {
			err = errors.Join(err, syscall.Close(p))
		}
	}()
	for {
		if fd, err = dup(from); err != nil || fd >= lowestHanded {
			return fd, err
		}
		passed = append(passed, fd)
	}
}

// Adopt goes on supervising a worker Suspend handed over. The worker is a
// child of this process, which an exec leaves as it was. The session is the
// state's own; of the options, those that launch a worker are not read.
func Adopt(ctx context.Context, o Options, st State) (*Worker, error) {
	if st.Session == "" || st.PID <= 1 || o.Items == nil || o.Clock == nil {
		return nil, errors.New("supervisor: a handed-over worker needs its session, its process, a store for its items and a clock")
	}
	syscall.CloseOnExec(st.In)
	syscall.CloseOnExec(st.Out)
	in, out := os.NewFile(uintptr(st.In), "worker-stdin"), os.NewFile(uintptr(st.Out), "worker-stdout")
	if in == nil || out == nil {
		return nil, fmt.Errorf("supervisor: the pipes of worker %s were not handed over", st.Session)
	}
	proc, err := os.FindProcess(st.PID)
	if err != nil {
		return nil, errors.Join(err, in.Close(), out.Close())
	}
	o.Session = st.Session
	w := &Worker{o: o, pid: st.PID, in: in, out: out, run: st.Run, open: st.Open, turn: st.Turn, done: make(chan struct{}),
		wait: func() error {
			ps, err := proc.Wait()
			if err == nil && !ps.Success() {
				err = errors.New(ps.String())
			}
			// Waiting closes the pipes of a worker started here, so it does
			// for one adopted.
			return errors.Join(err, in.Close(), out.Close())
		}}
	for _, e := range st.Errs {
		w.errs = append(w.errs, errors.New(e))
	}
	go w.read(context.WithoutCancel(ctx), st.Rest)
	return w, nil
}
