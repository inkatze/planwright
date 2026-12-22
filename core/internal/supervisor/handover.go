package supervisor

import (
	"context"
	"errors"
	"fmt"
	"os"
	"syscall"
	"time"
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
// starts no process between the two: the descriptors would leak into it.
func (w *Worker) Suspend() (State, error) {
	w.handing.Store(true)
	// Any time in the past ends a read under way at once.
	if err := w.out.SetReadDeadline(time.Unix(1, 0)); err != nil {
		select {
		case <-w.done:
			// Waiting for the process closed the pipe already.
			return State{}, ErrEnded
		default:
			w.handing.Store(false)
			return State{}, err
		}
	}
	<-w.done
	if !w.handed.Load() {
		return State{}, ErrEnded
	}
	w.write.Lock()
	defer w.write.Unlock()
	w.mu.Lock()
	defer w.mu.Unlock()
	st := State{Session: w.o.Session, PID: w.pid, Run: w.run, Open: w.open, Turn: w.turn, Rest: w.rest}
	for _, e := range w.errs {
		st.Errs = append(st.Errs, e.Error())
	}
	var err error
	if st.In, err = inheritable(w.in); err != nil {
		return State{}, err
	}
	if st.Out, err = inheritable(w.out); err != nil {
		return State{}, errors.Join(err, syscall.Close(st.In))
	}
	return st, errors.Join(w.in.Close(), w.out.Close())
}

// lowestHanded is the lowest descriptor a handover uses. The program between
// the two supervisors is a shell script, which opens low descriptors of its
// own by number and would close a pipe it found there.
const lowestHanded = 64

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
		if fd, err = syscall.Dup(from); err != nil || fd >= lowestHanded {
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
