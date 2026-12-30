// Package proc reads and signals processes by identity: a pid with the start
// time the kernel gives it, so a reused pid is another process.
package proc

import (
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

// ID names one process. Start is the kernel's start time in a form that
// repeats on no later boot; two IDs are one process only when both match.
type ID struct {
	PID   int
	Start string
}

// Info is what the process table says of one process.
type Info struct {
	ID
	PPID, PGID, UID int
	// Zombie is a process that has exited and waits for its parent to reap it.
	Zombie bool
	// Started is Start as a time, for comparing with other times.
	Started time.Time
}

// State is whether a recorded process still runs.
type State string

// The states of a recorded process. Unclear is an answer the process table
// could not give, and is proof of nothing.
const (
	Alive   State = "alive"
	Exited  State = "exited"
	Unclear State = "unclear"
)

var (
	// ErrGone is a pid no process has.
	ErrGone = errors.New("proc: no such process")
	// ErrProtected is a pid no caller may name: init's, a group's or none.
	ErrProtected = errors.New("proc: a pid of 1 or below is never read or signalled")
	// ErrUnclear is a question the process table could not answer whole.
	ErrUnclear = errors.New("proc: the process table did not answer whole")
)

// Reader reads one process by its pid, never the table.
type Reader interface {
	Read(pid int) (Info, error)
}

// Host is the machine's processes.
type Host interface {
	Reader
	// List reads this user's processes. Only ending a session's processes, or
	// saying what of them would be left, asks for it; liveness never does.
	List() ([]Info, error)
	// Env reads one variable from a process's starting environment. known is
	// false when the system does not show it.
	Env(pid int, name string) (value string, known bool)
	// Holding lists the processes of this user with their working directory
	// or an open file inside dir. A process that shows neither makes the
	// answer ErrUnclear, unless it started before since.
	Holding(ctx context.Context, dir string, since time.Time) ([]int, error)
	// Signal signals the process id names, or gives ErrGone once another has
	// its pid.
	Signal(id ID, sig syscall.Signal) error
}

// Check says whether the recorded process still runs, by reading its pid
// alone.
func Check(r Reader, id ID) State {
	if id.PID <= 1 || id.Start == "" {
		return Unclear
	}
	switch now, err := r.Read(id.PID); {
	case errors.Is(err, ErrGone):
		return Exited
	case err != nil:
		return Unclear
	case now.Start != id.Start || now.Zombie:
		return Exited
	}
	return Alive
}

// System is the machine this executable runs on.
type System struct{}

// Read reads the process with the pid.
func (System) Read(pid int) (Info, error) {
	if pid <= 1 {
		return Info{}, fmt.Errorf("%w: %d", ErrProtected, pid)
	}
	return read(pid)
}

// List reads this user's processes.
func (System) List() ([]Info, error) { return list() }

// Env reads one variable from a process's starting environment.
func (System) Env(pid int, name string) (string, bool) {
	if pid <= 1 {
		return "", false
	}
	vars, ok := environ(pid)
	if !ok {
		return "", false
	}
	for _, v := range vars {
		if value, found := strings.CutPrefix(v, name+"="); found {
			return value, true
		}
	}
	return "", true
}

// Holding lists this user's processes with dir open.
func (System) Holding(ctx context.Context, dir string, since time.Time) ([]int, error) {
	resolved, err := filepath.EvalSymlinks(dir)
	if err != nil {
		return nil, err
	}
	return holding(ctx, resolved, since)
}

// Signal signals the process id names.
func (System) Signal(id ID, sig syscall.Signal) error {
	if id.PID <= 1 {
		return fmt.Errorf("%w: %d", ErrProtected, id.PID)
	}
	return send(id, sig)
}

// inside reports whether p is dir or under it.
func inside(p, dir string) bool {
	return p == dir || strings.HasPrefix(p, strings.TrimSuffix(dir, "/")+"/")
}

// checked signals through kill after reading the pid again, so a pid reused
// since the record was made is not signalled.
func checked(id ID, sig syscall.Signal, kill func(int, syscall.Signal) error) error {
	now, err := read(id.PID)
	if err != nil {
		return err
	}
	if now.Start != id.Start {
		return fmt.Errorf("%w: pid %d is another process now", ErrGone, id.PID)
	}
	err = kill(id.PID, sig)
	if errors.Is(err, syscall.ESRCH) {
		return fmt.Errorf("%w: %d", ErrGone, id.PID)
	}
	return err
}
