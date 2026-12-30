package sessions

import (
	"context"
	"errors"
	"fmt"
	"os"
	"slices"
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
	// Kept lists the long-lived processes that are no session's. They outlive
	// the session that started them, whose handle they carry, so they are
	// ended only when asked for by name.
	Kept func(ctx context.Context) ([]store.Process, error)
	// Stopped is asked before each round of signals. One it stops, or that it
	// has no answer for, is not sent, and none after it. Nil never stops one.
	Stopped func(ctx context.Context) (bool, error)
	// Judged are the processes that ran when the worker was judged. One not
	// among them started later and may be the worker started again, so it is
	// left, and named. Nil leaves none for that.
	Judged map[proc.ID]bool
	// Told is given what was told to end and still runs, before End returns:
	// what showed it to be the worker's may be gone by the next time. Nil
	// keeps none of it.
	Told func(ctx context.Context, running []proc.Info) error
}

// End ends the recorded processes, their groups and everything they started,
// and gives what it could not end or could not show to be theirs. Each
// process is signalled by its own identity, never a group by its number.
// handle is the worker's own, "" for a process that is no session's. Stopped,
// it gives nothing of what is left.
func (e *Ender) End(ctx context.Context, handle string, recorded []store.Process) (left []proc.Info, err error) {
	known, keep := map[proc.ID]bool{}, map[proc.ID]bool{}
	if e.Kept != nil {
		kept, err := e.Kept(ctx)
		if err != nil {
			return nil, err
		}
		for _, p := range kept {
			keep[p.ID] = true
		}
		for _, p := range recorded {
			delete(keep, p.ID)
		}
	}
	var b belongings
	scan := func() (running []proc.Info, err error) {
		all, err := e.Host.List()
		if err != nil {
			return nil, err
		}
		b = belonging(e.Host, all, handle, recorded, known, keep, e.Judged)
		if b.own {
			return nil, fmt.Errorf("%w: pid %d", ErrOwnProcess, os.Getpid())
		}
		for _, p := range b.ours {
			known[p.ID] = true
		}
		return b.ours, nil
	}
	signalled := map[proc.ID]proc.Info{}
	defer func() { err = errors.Join(err, e.keep(ctx, signalled)) }()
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
			if stop, err := e.stopped(ctx); err != nil || stop {
				return nil, err
			}
			running, err := scan()
			if err != nil {
				return nil, err
			}
			if len(running) == 0 {
				return b.unsure, nil
			}
			for _, p := range running {
				told[p.ID], signalled[p.ID] = true, p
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

// keep hands on what of the processes told to end still runs, whatever became
// of the time End had.
func (e *Ender) keep(ctx context.Context, signalled map[proc.ID]proc.Info) error {
	if e.Told == nil {
		return nil
	}
	var running []proc.Info
	for id, p := range signalled {
		if proc.Check(e.Host, id) != proc.Exited {
			running = append(running, p)
		}
	}
	if len(running) == 0 {
		return nil
	}
	return e.Told(context.WithoutCancel(ctx), running)
}

func (e *Ender) stopped(ctx context.Context) (bool, error) {
	if e.Stopped == nil {
		return false, nil
	}
	return e.Stopped(ctx)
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
// that may be and are left. own says the caller, or a process it runs under, is
// among either.
type belongings struct {
	ours, unsure []proc.Info
	own          bool
}

// spared are the pids of the kept processes, their groups and all they
// started, short of a recorded process one of them started.
func spared(all []proc.Info, children map[int][]proc.Info, keep map[proc.ID]bool, recorded []store.Process) map[int]bool {
	kept, groups := map[int]bool{}, map[int]bool{}
	var spare func(p proc.Info)
	spare = func(p proc.Info) {
		if kept[p.PID] || slices.ContainsFunc(recorded, func(r store.Process) bool { return r.ID == p.ID }) {
			return
		}
		kept[p.PID] = true
		for _, c := range children[p.PID] {
			spare(c)
		}
	}
	for _, p := range all {
		if keep[p.ID] {
			groups[p.PID] = true
		}
	}
	for _, p := range all {
		if keep[p.ID] || groups[p.PGID] {
			spare(p)
		}
	}
	return kept
}

// What a pid is to a process others work under: that process, or one below it.
const (
	sharedItself = iota + 1
	sharedBelow
)

// shared finds the processes that carry the worker's handle and have another's
// under them, with all they started. A server many share, a terminal
// multiplexer say, carries the handle of the worker that happened to start it,
// and what others run in it may carry that handle too.
func shared(all []proc.Info, children map[int][]proc.Info, carries, anothers func(proc.Info) bool) map[int]int {
	out, asked := map[int]int{}, map[int]bool{}
	var holds func(p proc.Info) bool
	holds = func(p proc.Info) bool {
		if asked[p.PID] {
			return false
		}
		asked[p.PID] = true
		defer delete(asked, p.PID)
		return slices.ContainsFunc(children[p.PID], func(c proc.Info) bool { return anothers(c) || holds(c) })
	}
	var below func(p proc.Info)
	below = func(p proc.Info) {
		for _, c := range children[p.PID] {
			if out[c.PID] == 0 && carries(c) {
				out[c.PID] = sharedBelow
				below(c)
			}
		}
	}
	for _, p := range all {
		if carries(p) && holds(p) {
			out[p.PID] = sharedItself
		}
	}
	for _, p := range all {
		if out[p.PID] == sharedItself {
			below(p)
		}
	}
	return out
}

// handlesOf are the handles the worker's processes carry. A process that is no
// session's carries the handle of whichever session started it, and so does
// what it started.
func handlesOf(host proc.Host, byPID map[int]proc.Info, handle string, recorded []store.Process) []string {
	handles := []string{"", handle}
	for _, r := range recorded {
		if p, there := byPID[r.PID]; there && p.Start == r.Start {
			marker, _ := host.Env(p.PID, HandleVar)
			handles = append(handles, marker)
		}
	}
	return handles
}

// mayBeShared says whether a process of the worker's is left once another's
// runs under it: one that carries the worker's handle, or was told to end, and
// is not a recorded process the worker is known by.
func mayBeShared(host proc.Host, p proc.Info, handle string, recorded []store.Process) bool {
	if i := slices.IndexFunc(recorded, func(r store.Process) bool { return r.ID == p.ID }); i >= 0 {
		return recorded[i].Kind == store.ProcessTold
	}
	marker, _ := host.Env(p.PID, HandleVar)
	return handle != "" && marker == handle
}

// runsUnder says whether a process, or one it runs under, is in one of the sets.
func runsUnder(pid int, byPID map[int]proc.Info, sets ...map[int]bool) bool {
	for ; pid > 1; pid = byPID[pid].PPID {
		if slices.ContainsFunc(sets, func(in map[int]bool) bool { return in[pid] }) {
			return true
		}
	}
	return false
}

// belonging sorts out whose each process is. A worker's are the recorded
// ones, the ones in a group a recorded one leads, the ones carrying the
// worker's handle, the ones already known as its, and whatever any of these
// started. One carrying another worker's handle is that worker's, with all it
// started, unless it is the recorded process itself, one of keep is nobody's,
// with its group and all it started, and one that another's runs under is left
// with all it started. So is one that is not among judged, when that is given.
func belonging(host proc.Host, all []proc.Info, handle string, recorded []store.Process, known, keep, judged map[proc.ID]bool) belongings {
	byPID, children := map[int]proc.Info{}, map[int][]proc.Info{}
	for _, p := range all {
		byPID[p.PID] = p
		children[p.PPID] = append(children[p.PPID], p)
	}
	var b belongings
	handles := handlesOf(host, byPID, handle, recorded)
	kept := spared(all, children, keep, recorded)
	anothers := func(p proc.Info) bool {
		marker, _ := host.Env(p.PID, HandleVar)
		return kept[p.PID] || !slices.Contains(handles, marker)
	}
	left := shared(all, children, func(p proc.Info) bool {
		return !kept[p.PID] && mayBeShared(host, p, handle, recorded)
	}, func(p proc.Info) bool {
		marker, _ := host.Env(p.PID, HandleVar)
		return !slices.Contains(handles, marker)
	})
	named := map[int]bool{}
	leave := func(p proc.Info) {
		if !named[p.PID] && !p.Zombie {
			b.unsure = append(b.unsure, p)
		}
		named[p.PID] = true
	}
	for _, p := range all {
		if left[p.PID] == sharedItself {
			leave(p)
		}
	}
	taken := map[int]bool{}
	var take func(p proc.Info, recorded bool)
	take = func(p proc.Info, recorded bool) {
		if taken[p.PID] || p.PID <= 1 || (!recorded && (anothers(p) || left[p.PID] != 0)) {
			return
		}
		if judged != nil && !judged[p.ID] {
			leave(p)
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
		// One only told to end may have another's under it by now.
		if head, led := byPID[r.PID]; led && head.Start == r.Start {
			take(head, r.Kind != store.ProcessTold)
		}
	}
	for _, r := range recorded {
		head, led := byPID[r.PID]
		// A group another process leads holds more than the recorded one's.
		if r.PGID != r.PID {
			continue
		}
		for _, p := range all {
			switch {
			case p.PGID != r.PGID || taken[p.PID] || p.Zombie || anothers(p) || left[p.PID] != 0:
			case led && head.Start != r.Start:
				// The number leads another's group now.
			case r.Kind == store.ProcessTold:
				// It says nothing of what else was in its group.
				leave(p)
			case led:
				take(p, false)
			// The group was the recorded process's own when that was last
			// seen, so whatever ran then and is in it now was in it then.
			case p.Started.Before(r.Seen):
				take(p, false)
			default:
				leave(p)
			}
		}
	}
	b.own = runsUnder(os.Getpid(), byPID, taken, named)
	return b
}
