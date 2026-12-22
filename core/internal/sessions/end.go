package sessions

import (
	"context"
	"errors"
	"fmt"
	"os"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// HandleVar is the variable a launch gives a worker, and so everything the
// worker starts, its own handle in.
const HandleVar = "PLANWRIGHT_WORKER_HANDLE"

// ErrOwnProcess is a request to end processes the caller is one of.
var ErrOwnProcess = errors.New("sessions: the processes to end include the caller's own")

// poll is how often processes told to end are read again.
const poll = 100 * time.Millisecond

// Ender ends processes planwright started.
type Ender struct {
	Host  proc.Host
	Clock clock.Clock
	// Grace is how long a process told to end politely has, and then how long
	// one killed has to go.
	Grace time.Duration
}

// End ends the recorded processes, their groups and everything they started,
// and gives what it could not end or could not show to be theirs. Each
// process is signalled by its own identity, never a group by its number.
// handle is the worker's own, "" for a process that is no session's.
func (e *Ender) End(ctx context.Context, handle string, recorded []store.Process) ([]proc.Info, error) {
	known := map[proc.ID]bool{}
	var b belongings
	scan := func() (running []proc.Info, err error) {
		all, err := e.Host.List()
		if err != nil {
			return nil, err
		}
		b = belonging(e.Host, all, handle, recorded, known)
		if b.own {
			return nil, fmt.Errorf("%w: pid %d", ErrOwnProcess, os.Getpid())
		}
		for _, p := range b.ours {
			known[p.ID] = true
		}
		return b.ours, nil
	}
	for _, sig := range []syscall.Signal{syscall.SIGTERM, syscall.SIGKILL} {
		told := map[proc.ID]bool{}
		for range max(1, e.Grace/poll) {
			// The whole table is read again only once the ones told are gone:
			// what one of them started meanwhile is ended too.
			if e.anyLeft(told) {
				if err := e.wait(ctx); err != nil {
					return nil, err
				}
				continue
			}
			running, err := scan()
			if err != nil {
				return nil, err
			}
			if len(running) == 0 {
				return b.unsure, nil
			}
			for _, p := range running {
				told[p.ID] = true
				// One that cannot be signalled is still running at the end,
				// and named then.
				_ = e.Host.Signal(p.ID, sig)
			}
			if err := e.wait(ctx); err != nil {
				return nil, err
			}
		}
	}
	if _, err := scan(); err != nil {
		return nil, err
	}
	return append(b.ours, b.unsure...), nil
}

func (e *Ender) anyLeft(told map[proc.ID]bool) bool {
	for id := range told {
		if proc.Check(e.Host, id) != proc.Exited {
			return true
		}
	}
	return false
}

func (e *Ender) wait(ctx context.Context) error {
	select {
	case <-e.Clock.After(poll):
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

// belongings are the running processes shown to be a worker's, and the ones
// in its group that cannot be shown to be. own says the caller, or a process
// it runs under, is among the first.
type belongings struct {
	ours, unsure []proc.Info
	own          bool
}

// belonging sorts out whose each process is. A worker's are the recorded
// ones, the ones in a recorded one's group, the ones carrying the worker's
// handle, the ones already known as its, and whatever any of these started.
// One carrying another worker's handle is that worker's, with all it started,
// unless it is the recorded process itself.
func belonging(host proc.Host, all []proc.Info, handle string, recorded []store.Process, known map[proc.ID]bool) belongings {
	byPID, children := map[int]proc.Info{}, map[int][]proc.Info{}
	for _, p := range all {
		byPID[p.PID] = p
		children[p.PPID] = append(children[p.PPID], p)
	}
	var b belongings
	taken := map[int]bool{}
	var take func(p proc.Info, recorded bool)
	take = func(p proc.Info, recorded bool) {
		if taken[p.PID] || p.PID <= 1 || (!recorded && anothers(host, p, handle)) {
			return
		}
		taken[p.PID] = true
		if !p.Zombie {
			b.ours = append(b.ours, p)
		}
		for _, c := range children[p.PID] {
			take(c, false)
		}
	}
	for _, p := range all {
		marker, _ := host.Env(p.PID, HandleVar)
		if known[p.ID] || (handle != "" && marker == handle) {
			take(p, known[p.ID])
		}
	}
	for _, r := range recorded {
		leader, there := byPID[r.PID]
		if there && leader.Start == r.Start {
			take(leader, true)
		}
		if r.PGID <= 1 {
			continue
		}
		head, led := byPID[r.PGID]
		for _, p := range all {
			switch {
			case p.PGID != r.PGID || taken[p.PID] || p.Zombie || anothers(host, p, handle):
			case led && head.Start == r.Start:
				take(p, false)
			case led:
				// The number leads another's group now.
			// The group was the recorded process's own when that was last
			// seen, so whatever ran then and is in it now was in it then.
			case p.Started.Before(r.Seen):
				take(p, false)
			default:
				b.unsure = append(b.unsure, p)
			}
		}
	}
	for pid := os.Getpid(); pid > 1 && !b.own; pid = byPID[pid].PPID {
		b.own = taken[pid]
	}
	return b
}

// anothers says whether a process carries the handle of another worker.
func anothers(host proc.Host, p proc.Info, handle string) bool {
	marker, known := host.Env(p.PID, HandleVar)
	return known && marker != "" && marker != handle
}
