package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
)

// The operations the socket takes. Every one but OpStatus acts for the
// session the harness names, or the worker the daemon itself started.
const (
	// OpHook decides a hook's call, writing nothing.
	OpHook = "hook"
	// OpAnswer answers a prompt the session owns.
	OpAnswer = "answer"
	// OpRead acknowledges an item the session owns.
	OpRead = "read"
	// OpStatus says how the daemon is.
	OpStatus = "status"
)

const (
	// MaxAnswer is the longest answer the daemon carries whole to a worker.
	MaxAnswer = 16 << 20
	// MaxRequest leaves room for such an answer however its bytes are
	// escaped, beside the hook payload.
	MaxRequest = 6*MaxAnswer + 4<<20
	// maxResponse bounds what a client reads.
	maxResponse = 4 << 20
	// requestLimit bounds one connection, so a caller that never finishes
	// its request does not hold it.
	requestLimit = 30 * time.Second
	// maxCalls is how many connections are answered at once.
	maxCalls = 32
	// acceptWait is how long the daemon waits after a call the host could not
	// take, and maxRefusals how many in a row say that it never will.
	acceptWait  = time.Second
	maxRefusals = 60
)

const (
	socketName = "daemon.sock"
	lockName   = "daemon.lock"
	// maxSocketPath is what every supported platform's socket address holds.
	maxSocketPath = 103
)

var (
	// ErrNoDaemon is a call with no daemon serving the store.
	ErrNoDaemon = errors.New("service: no daemon serves this store")
	// ErrServed is a second daemon started for one store.
	ErrServed = errors.New("service: a daemon already serves this store")
	// ErrTooLong is a request longer than the socket carries whole.
	ErrTooLong = errors.New("service: the request is longer than the socket carries whole, so nothing was sent")
	// ErrRefused is an operation the daemon refused.
	ErrRefused = errors.New("service: the daemon refused")
)

// Request is one call on the socket. Hook is the payload the harness gave the
// caller's hook: the session it names is the caller. No other field names a
// caller, and one sent anyway is not read.
type Request struct {
	Op   string `json:"op"`
	Hook []byte `json:"hook,omitempty"`
	Item string `json:"item,omitempty"`
	Text string `json:"text,omitempty"`
}

// Response is the daemon's answer; Error is set when it refused.
type Response struct {
	Error    string    `json:"error,omitempty"`
	Decision *Decision `json:"decision,omitempty"`
	Status   *Status   `json:"status,omitempty"`
}

// Status is how a daemon says it is.
type Status struct {
	PID     int       `json:"pid"`
	Root    string    `json:"root"`
	Version string    `json:"version"`
	Live    bool      `json:"live"`
	Since   time.Time `json:"since"`
	Workers []string  `json:"workers,omitempty"`
	// Failing is each duty whose last run failed, and why.
	Failing map[string]string `json:"failing,omitempty"`
}

// Listener is a daemon's hold on a store: its socket, and the lock that
// keeps a second daemon off it.
type Listener struct {
	net.Listener
	lock *os.File
}

// Listen takes the store at dir for this process. The store's directory is
// its user's alone, so no other user reaches the socket in it, and the socket
// itself is the user's alone too.
func Listen(ctx context.Context, dir string) (*Listener, error) {
	path := filepath.Join(dir, socketName)
	if len(path) > maxSocketPath {
		return nil, fmt.Errorf("service: the socket path %s is longer than the %d bytes a socket address holds", path, maxSocketPath)
	}
	fi, err := os.Lstat(dir)
	if err != nil {
		return nil, err
	}
	if !fi.IsDir() || fi.Mode().Perm()&0o077 != 0 {
		return nil, fmt.Errorf("service: %s must be a directory its user alone can reach", dir)
	}
	//nolint:gosec // G304: a fixed name in the store's own directory, checked just above.
	lock, err := os.OpenFile(filepath.Join(dir, lockName), os.O_CREATE|os.O_RDWR|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return nil, err
	}
	// The lock goes with the process, and with an exec, so a daemon that
	// died never keeps the next one out.
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		if errors.Is(err, syscall.EWOULDBLOCK) {
			err = ErrServed
		}
		return nil, errors.Join(err, lock.Close())
	}
	// Only the lock's holder serves, so a socket still here is a dead
	// daemon's.
	if err := os.Remove(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return nil, errors.Join(err, lock.Close())
	}
	ln, err := (&net.ListenConfig{}).Listen(ctx, "unix", path)
	if err != nil {
		return nil, errors.Join(err, lock.Close())
	}
	if err := os.Chmod(path, 0o600); err != nil {
		return nil, errors.Join(err, ln.Close(), lock.Close())
	}
	return &Listener{Listener: ln, lock: lock}, nil
}

// Close gives the store up.
func (l *Listener) Close() error { return errors.Join(l.Listener.Close(), l.lock.Close()) }

func socketAt(dir string) (string, error) {
	path := filepath.Join(dir, socketName)
	fi, err := os.Lstat(path) //nolint:gosec // G703: a fixed name in the store's own directory.
	if err != nil || fi.Mode().Type() != fs.ModeSocket {
		return "", ErrNoDaemon
	}
	return path, nil
}

// dial connects to the daemon serving the store at dir.
func dial(ctx context.Context, dir string) (*net.UnixConn, error) {
	path, err := socketAt(dir)
	if err != nil {
		return nil, err
	}
	c, err := (&net.Dialer{}).DialContext(ctx, "unix", path)
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrNoDaemon, err)
	}
	u, ok := c.(*net.UnixConn)
	if !ok {
		return nil, errors.Join(ErrNoDaemon, c.Close())
	}
	if err := ownUser(u); err != nil {
		return nil, errors.Join(err, u.Close())
	}
	return u, nil
}

// Reachable reports whether a daemon takes calls for the store at dir.
func Reachable(ctx context.Context, dir string) bool {
	c, err := dial(ctx, dir)
	if err != nil {
		return false
	}
	return c.Close() == nil
}

// Ask makes one call on the daemon serving the store at dir and returns its
// answer; a refusal is ErrRefused with the daemon's own words.
func Ask(ctx context.Context, clk clock.Clock, dir string, limit time.Duration, r Request) (Response, error) {
	// Every hook asks, and most find no daemon.
	if _, err := socketAt(dir); err != nil {
		return Response{}, err
	}
	b, err := json.Marshal(r)
	if err != nil {
		return Response{}, err
	}
	if len(b) > MaxRequest {
		return Response{}, ErrTooLong
	}
	ctx, cancel := clock.Within(ctx, clk, limit)
	defer cancel()
	c, err := dial(ctx, dir)
	if err != nil {
		return Response{}, err
	}
	defer c.Close()
	kept := context.AfterFunc(ctx, func() { _ = c.Close() })
	defer kept()
	_, werr := c.Write(b)
	if werr == nil {
		werr = c.CloseWrite()
	}
	// A daemon that refused early may have answered before it had it all.
	var res Response
	raw, rerr := io.ReadAll(io.LimitReader(c, maxResponse))
	if err := json.Unmarshal(raw, &res); err != nil {
		if ctx.Err() != nil {
			return Response{}, fmt.Errorf("service: the daemon did not answer within %s", limit)
		}
		return Response{}, fmt.Errorf("service: the daemon gave no answer: %w", errors.Join(werr, rerr, err))
	}
	if res.Error != "" {
		return res, fmt.Errorf("%w: %s", ErrRefused, res.Error)
	}
	return res, nil
}

// serve answers calls until the listener closes, then waits for those under
// way.
func (d *Daemon) serve(ctx context.Context, ln net.Listener) error {
	var calls sync.WaitGroup
	defer calls.Wait()
	slots := make(chan struct{}, maxCalls)
	refused := 0
	for {
		c, err := ln.Accept()
		if errors.Is(err, net.ErrClosed) {
			return nil
		}
		d.report("taking calls", err)
		if err != nil {
			// A host out of descriptors has them again later, and ending here
			// would end the workers.
			refused++
			if refused == maxRefusals {
				return err
			}
			select {
			case <-ctx.Done():
			case <-d.o.Clock.After(acceptWait):
			}
			continue
		}
		refused = 0
		u, ok := c.(*net.UnixConn)
		if !ok {
			_ = c.Close()
			continue
		}
		slots <- struct{}{}
		calls.Go(func() {
			defer func() { <-slots }()
			if err := d.call(ctx, u); !hungUp(err) {
				d.report("socket", err)
			}
		})
	}
}

// hungUp reports a caller that left before its answer, or was cut off at the
// limit: its trouble, not the daemon's.
func hungUp(err error) bool {
	return errors.Is(err, net.ErrClosed) || errors.Is(err, syscall.EPIPE) || errors.Is(err, syscall.ECONNRESET)
}

// call answers one connection.
func (d *Daemon) call(ctx context.Context, c *net.UnixConn) error {
	ctx, cancel := clock.Within(ctx, d.o.Clock, requestLimit)
	defer cancel()
	defer c.Close()
	kept := context.AfterFunc(ctx, func() { _ = c.Close() })
	defer kept()
	if err := ownUser(c); err != nil {
		return err
	}
	raw, err := io.ReadAll(io.LimitReader(c, MaxRequest+1))
	if err != nil {
		return err
	}
	if len(raw) == 0 {
		// A caller that only asked whether a daemon is here.
		return nil
	}
	var res Response
	if err := d.answer(ctx, c, raw, &res); err != nil {
		res = Response{Error: err.Error()}
	}
	b, err := json.Marshal(res)
	if err != nil {
		return err
	}
	_, err = io.Copy(c, bytes.NewReader(b))
	return err
}

func (d *Daemon) answer(ctx context.Context, c *net.UnixConn, raw []byte, res *Response) error {
	if len(raw) > MaxRequest {
		return fmt.Errorf("the request is longer than the %d bytes the socket carries whole", MaxRequest)
	}
	var r Request
	if err := json.Unmarshal(raw, &r); err != nil {
		return errors.New("the request is not one JSON object")
	}
	if r.Op == OpStatus {
		st := d.Status()
		res.Status = &st
		return nil
	}
	worker, err := d.workerOf(c)
	if err != nil {
		return err
	}
	if worker == "" {
		if err := d.mayClaim(r.Hook); err != nil {
			return err
		}
	}
	switch r.Op {
	case OpHook:
		dec, err := d.o.Judge(ctx, asSession(r.Hook, worker))
		if err != nil {
			return err
		}
		res.Decision = &dec
		return nil
	case OpAnswer, OpRead:
		by, err := caller(r.Hook, worker)
		if err != nil {
			return err
		}
		live, err := d.o.Live(ctx)
		if err != nil {
			return err
		}
		ours, there, err := d.asker(ctx, r.Item)
		if err != nil {
			return err
		}
		if !live && !ours {
			return errors.New("service mode's live switch is off, so the daemon acts for no session but the workers it runs")
		}
		if r.Op == OpRead {
			return d.o.Store.MarkRead(ctx, r.Item, by)
		}
		if !there {
			return errors.New("the item's session is not a session this daemon runs, or it has ended, so no answer would reach it")
		}
		return d.takeAnswer(ctx, r.Item, by, r.Text)
	}
	return fmt.Errorf("%q is not an operation", r.Op)
}
