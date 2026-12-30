package sessions

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"os"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// HandleVar is the variable a launch gives a worker, and so everything the
// worker starts, its own handle in.
const HandleVar = "PLANWRIGHT_WORKER_HANDLE"

// ErrOwnProcess is a request to end processes the caller is one of, or runs
// under one that would be ended or left.
var ErrOwnProcess = errors.New("sessions: the processes to end or to leave include the caller's own")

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
	// Sessions lists the recorded processes of every session. Another session's
	// own may carry the handle of the worker that launched it, and is left.
	Sessions func(ctx context.Context) ([]store.Process, error)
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
// it sends no more and gives what still runs. One left with all below it stands
// for that.
func (e *Ender) End(ctx context.Context, handle string, recorded []store.Process) (left []proc.Info, err error) {
	sort, err := e.sorter(ctx, handle, recorded)
	if err != nil {
		return nil, err
	}
	var b belongings
	scan := func() (running []proc.Info, err error) {
		all, err := e.Host.List()
		if err != nil {
			return nil, err
		}
		if b = sort(all); b.own {
			return nil, fmt.Errorf("%w: pid %d", ErrOwnProcess, os.Getpid())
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
			if stop, err := e.stopped(ctx); err != nil {
				return nil, err
			} else if stop {
				return still(scan, &b)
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

// sorter gives what sorts out whose the processes of one table are, by what
// the tables before it showed too.
func (e *Ender) sorter(ctx context.Context, handle string, recorded []store.Process) (func([]proc.Info) belongings, error) {
	keep, err := but(ctx, e.Kept, recorded)
	if err != nil {
		return nil, err
	}
	others, err := but(ctx, e.Sessions, recorded)
	if err != nil {
		return nil, err
	}
	known := map[proc.ID]bool{}
	return func(all []proc.Info) belongings {
		b := belonging(e.Host, all, handle, recorded, known, keep, others, e.Judged)
		for _, p := range b.ours {
			known[p.ID] = known[p.ID] || b.line[p.PID]
		}
		return b
	}, nil
}

// Would gives what End would leave of what runs now, each with why by its pid,
// were every process it signals to end. It signals none.
func (e *Ender) Would(ctx context.Context, handle string, recorded []store.Process) (left []proc.Info, why map[int]string, err error) {
	sort, err := e.sorter(ctx, handle, recorded)
	if err != nil {
		return nil, nil, err
	}
	all, err := e.Host.List()
	if err != nil {
		return nil, nil, err
	}
	for {
		b := sort(all)
		if b.own {
			return nil, nil, fmt.Errorf("%w: pid %d", ErrOwnProcess, os.Getpid())
		}
		if len(b.ours) == 0 {
			return b.unsure, b.why, nil
		}
		all = without(all, b.ours)
	}
}

// without is a table once the processes gone have ended.
func without(all, gone []proc.Info) []proc.Info {
	ended := map[int]bool{}
	for _, p := range gone {
		ended[p.PID] = true
	}
	var out []proc.Info
	for _, p := range all {
		if ended[p.PID] {
			continue
		}
		if ended[p.PPID] {
			p.PPID = 1
		}
		out = append(out, p)
	}
	return out
}

// still gives what one more scan finds, only to be named, so the caller may be
// among it.
func still(scan func() ([]proc.Info, error), b *belongings) ([]proc.Info, error) {
	if _, err := scan(); err != nil && !b.own {
		return nil, err
	}
	return append(b.ours, b.unsure...), nil
}

// but are the processes listed, less the recorded ones.
func but(ctx context.Context, listed func(context.Context) ([]store.Process, error), recorded []store.Process) (map[proc.ID]bool, error) {
	out := map[proc.ID]bool{}
	if listed == nil {
		return out, nil
	}
	ps, err := listed(ctx)
	for _, p := range ps {
		out[p.ID] = true
	}
	for _, p := range recorded {
		delete(out, p.ID)
	}
	return out, err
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
// among either. line are the pids lineage gives, and why says of each pid in
// unsure what it is left for where no judgement came before.
type belongings struct {
	ours, unsure []proc.Info
	why          map[int]string
	own          bool
	line         map[int]bool
}

// family gives the processes by their pid, and those each one started.
func family(all []proc.Info) (byPID map[int]proc.Info, children map[int][]proc.Info) {
	byPID, children = map[int]proc.Info{}, map[int][]proc.Info{}
	for _, p := range all {
		byPID[p.PID] = p
		children[p.PPID] = append(children[p.PPID], p)
	}
	return byPID, children
}

// among are the processes of a table whose pids are in a set.
func among[V any](all []proc.Info, set map[int]V) []proc.Info {
	return slices.DeleteFunc(slices.Clone(all), func(p proc.Info) bool {
		_, in := set[p.PID]
		return !in
	})
}

// lineage are the pids shown to be the worker's by where they come from: the
// recorded processes it is known by, the groups they lead or led, the known ones
// shown so before, and all that any of these started.
func lineage(all []proc.Info, byPID map[int]proc.Info, children map[int][]proc.Info, recorded []store.Process, known map[proc.ID]bool) map[int]bool {
	line := map[int]bool{}
	var add func(p proc.Info)
	add = func(p proc.Info) {
		if line[p.PID] {
			return
		}
		line[p.PID] = true
		for _, c := range children[p.PID] {
			add(c)
		}
	}
	for _, r := range recorded {
		head, led := byPID[r.PID]
		if r.Kind == store.ProcessTold || (led && head.Start != r.Start) {
			continue
		}
		if led {
			add(head)
		}
		for _, p := range all {
			if r.PGID == r.PID && p.PGID == r.PGID && (led || p.Started.Before(r.Seen)) {
				add(p)
			}
		}
	}
	for _, p := range all {
		if known[p.ID] {
			add(p)
		}
	}
	return line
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

// shared are the pids of the processes that may be shared and have one under
// them that is foreign there, with what foreign says of it, or one that is held
// itself. A server many share, a terminal multiplexer say, carries the handle of
// the worker that happened to start it, and what others run in it may carry that
// handle too.
func shared(all []proc.Info, children map[int][]proc.Info, may func(proc.Info) bool, foreign func(under, p proc.Info) string) map[int]string {
	out, asked := map[int]string{}, map[int]bool{}
	var holds func(top, p proc.Info) string
	holds = func(top, p proc.Info) string {
		if asked[p.PID] {
			return ""
		}
		asked[p.PID] = true
		defer delete(asked, p.PID)
		for _, c := range children[p.PID] {
			if why := foreign(top, c); why != "" {
				return fmt.Sprintf("pid %d under it %s", c.PID, why)
			}
			if why := holds(top, c); why != "" {
				return why
			}
		}
		return ""
	}
	for _, p := range all {
		if !may(p) {
			continue
		}
		if why := holds(p, p); why != "" {
			out[p.PID] = why
		}
	}
	for _, p := range all {
		if out[p.PID] != "" || !may(p) {
			continue
		}
		under := within(all, children, nil, func(q proc.Info) bool { return q.PID == p.PID })
		if i := slices.IndexFunc(all, func(q proc.Info) bool { return under[q.PID] && out[q.PID] != "" }); i >= 0 {
			out[p.PID] = fmt.Sprintf("pid %d under it has something under it that is not known to be the worker's alone", all[i].PID)
		}
	}
	return out
}

// within are the pids of the processes from is true of and of all they started,
// whatever that carries, short of a recorded process the worker is known by: it
// may run in a server others share.
func within(all []proc.Info, children map[int][]proc.Info, recorded []store.Process, from func(proc.Info) bool) map[int]bool {
	out := map[int]bool{}
	var add func(p proc.Info)
	add = func(p proc.Info) {
		if out[p.PID] {
			return
		}
		out[p.PID] = true
		for _, c := range children[p.PID] {
			if !slices.ContainsFunc(recorded, func(r store.Process) bool { return r.ID == c.ID && r.Kind != store.ProcessTold }) {
				add(c)
			}
		}
	}
	for _, p := range all {
		if from(p) {
			add(p)
		}
	}
	return out
}

// belowExited gives the topmost running processes that are left below one of
// holding that has exited, each with what that one was left for: otherwise most
// would be named by nothing.
func belowExited(all []proc.Info, byPID map[int]proc.Info, holding map[int]string, left map[int]bool) map[int]string {
	out := map[int]string{}
	for _, p := range all {
		if p.Zombie || !left[p.PID] {
			continue
		}
		up := byPID[p.PPID]
		for range all {
			if !up.Zombie {
				break
			}
			if why := holding[up.PID]; why != "" {
				out[p.PID] = fmt.Sprintf("it runs under pid %d, which has exited, and %s", up.PID, why)
				break
			}
			up = byPID[up.PPID]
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

// shown are the pids that, below one only the handle speaks for, are shown to be
// the worker's: the ones lineage gives, the recorded and the known ones and the
// ones that carry its handle, less the kept and each that leads a group of its
// own. A server gives its handle to every session opened in it, and such a
// session leads one. One that was told to end is the worker's all the same.
func shown(host proc.Host, all []proc.Info, handle string, recorded []store.Process, known map[proc.ID]bool, line, kept map[int]bool) map[int]bool {
	out := map[int]bool{}
	for _, p := range all {
		_, was := known[p.ID]
		marker, _ := host.Env(p.PID, HandleVar)
		at := slices.IndexFunc(recorded, func(r store.Process) bool { return r.ID == p.ID })
		told := at >= 0 && recorded[at].Kind == store.ProcessTold
		out[p.PID] = !kept[p.PID] && (told || (p.PGID != p.PID && (at >= 0 || was || marker == handle || line[p.PID])))
	}
	return out
}

// foreign says what is against ending under, which may be a server, because of p
// below it, "" for nothing. parent started p, handles are the ones the worker's
// carry, and its says that something shows p to be the worker's, or that p has
// exited. A session opened in a server leads a group, so where under carries the
// worker's handle, what cannot be read and is in its parent's group is taken for
// a part of that one.
func foreign(host proc.Host, under, parent, p proc.Info, handle string, handles []string, others map[proc.ID]bool, kept map[int]bool, its bool) string {
	leads := "leads a process group of its own"
	marker, read := host.Env(p.PID, HandleVar)
	top, _ := host.Env(under.PID, HandleVar)
	switch {
	case !slices.Contains(handles, marker):
		return "carries another worker's handle"
	case others[p.ID]:
		return "is on record as another session's"
	case its:
		return ""
	case kept[p.PID]:
		return "is a program's runner or loop, or belongs to one"
	case !read && p.PGID == p.PID:
		return "cannot be read and " + leads
	case !read && p.PGID == parent.PGID && handle != "" && top == handle:
		return ""
	case !read:
		return "cannot be read"
	case marker != handle:
		return "does not carry the worker's handle"
	}
	return leads
}

// lastSeen is when a process the worker is known by was last recorded as
// running, zero or the Unix epoch for never.
func lastSeen(recorded []store.Process) time.Time {
	var seen time.Time
	for _, r := range recorded {
		if r.Kind != store.ProcessTold && r.Seen.After(seen) {
			seen = r.Seen
		}
	}
	return seen
}

// late gives the processes only the worker's handle speaks for that started
// after a recorded process of it was last seen, less startSlack, or all of them
// when it has none, and adds them to left with all they started. While one of servers is left these may
// be what someone left running from a session in it, which carries its handle.
// One left with all below it stands for that. shown are the pids more speaks for.
func late(host proc.Host, all []proc.Info, children map[int][]proc.Info, handle string, recorded []store.Process, servers []proc.Info, left map[int]bool, shown ...map[int]bool) []proc.Info {
	if len(servers) == 0 {
		return nil
	}
	from := lastSeen(recorded).Add(-startSlack)
	since := within(all, children, recorded, func(p proc.Info) bool {
		marker, _ := host.Env(p.PID, HandleVar)
		return handle != "" && marker == handle && !p.Started.Before(from) && !left[p.PID] &&
			!slices.ContainsFunc(shown, func(in map[int]bool) bool { return in[p.PID] })
	})
	maps.Copy(left, since)
	return slices.DeleteFunc(among(all, since), func(p proc.Info) bool { return since[p.PPID] })
}

// after says that a process did not start before who was last seen, less slack.
func after(seen time.Time, slack time.Duration, who string) string {
	if seen.Unix() <= 0 {
		return "no time is on record at which " + who + " ran"
	}
	last := ", the last time on record at which " + who + " ran"
	if slack > 0 {
		last = ", which is " + slack.String() + " before" + strings.TrimPrefix(last, ",")
	}
	return "it started at or after " + seen.Add(-slack).UTC().Format(time.RFC3339) + last
}

// apart says whether a process is left whatever it carries, with all it
// started: another session's recorded one, or one that is not among judged,
// when that is given.
func apart(id proc.ID, others, judged map[proc.ID]bool) bool {
	return others[id] || (judged != nil && !judged[id])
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

// exitedUnknown says whether a process has exited and is none of the recorded.
func exitedUnknown(p proc.Info, recorded []store.Process) bool {
	return p.Zombie && !slices.ContainsFunc(recorded, func(r store.Process) bool { return r.ID == p.ID })
}

// belonging sorts out whose each process is. A worker's are the recorded
// ones, the ones in a group a recorded one leads, the ones carrying the
// worker's handle, the ones already known as its, and whatever any of these
// started. One carrying another worker's handle is that worker's, with all it
// started, unless it is the recorded process itself, one of keep is nobody's,
// with its group and all it started, and one that another's runs under is left
// with all it started. So is one of others, one that is not among judged, when
// that is given, and one the handle alone speaks for while foreign has something
// against anything under it. While one is left for what runs under it, so are
// the late ones. known has true for the ones lineage gave.
func belonging(host proc.Host, all []proc.Info, handle string, recorded []store.Process, known, keep, others, judged map[proc.ID]bool) belongings {
	byPID, children := family(all)
	b := belongings{line: lineage(all, byPID, children, recorded, known), why: map[int]string{}}
	handles := handlesOf(host, byPID, handle, recorded)
	kept := spared(all, children, keep, recorded)
	anothers := func(p proc.Info) bool {
		marker, _ := host.Env(p.PID, HandleVar)
		return kept[p.PID] || !slices.Contains(handles, marker)
	}
	its := shown(host, all, handle, recorded, known, b.line, kept)
	holding := shared(all, children, func(p proc.Info) bool {
		return !kept[p.PID] && mayBeShared(host, p, handle, recorded)
	}, func(under, p proc.Info) string {
		return foreign(host, under, byPID[p.PPID], p, handle, handles, others, kept, b.line[under.PID] || p.Zombie || its[p.PID])
	})
	left := within(all, children, recorded, func(p proc.Info) bool { return holding[p.PID] != "" })
	maps.Copy(holding, belowExited(all, byPID, holding, left))
	aside := within(all, children, recorded, func(p proc.Info) bool { return apart(p.ID, others, judged) })
	named := map[int]bool{}
	leave := func(p proc.Info, why string) {
		if !named[p.PID] && !p.Zombie {
			b.unsure = append(b.unsure, p)
			b.why[p.PID] = why
		}
		named[p.PID] = true
	}
	for _, p := range among(all, holding) {
		leave(p, holding[p.PID])
	}
	for _, p := range late(host, all, children, handle, recorded, b.unsure, left, b.line, kept) {
		leave(p, after(lastSeen(recorded), startSlack, "the worker")+", and it may come from a session in a server that is left")
	}
	taken := map[int]bool{}
	var take func(p proc.Info, recorded bool)
	take = func(p proc.Info, recorded bool) {
		_, was := known[p.ID]
		if taken[p.PID] || p.PID <= 1 || (!recorded && ((!was && anothers(p)) || left[p.PID])) {
			return
		}
		if aside[p.PID] {
			leave(p, "it is on record as another session's, or runs under one that is")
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
		if _, was := known[p.ID]; was || (handle != "" && marker == handle) {
			take(p, false)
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
			case p.PGID != r.PGID || taken[p.PID] || p.Zombie || anothers(p) || left[p.PID]:
			case led && head.Start != r.Start && !exitedUnknown(head, recorded):
				// The number leads another's group now.
			case led && head.Start != r.Start:
				// Nothing else would name what runs in it.
				leave(p, fmt.Sprintf("only its process group speaks for it, and pid %d, which leads that, has exited and is not the one on record", head.PID))
			case r.Kind == store.ProcessTold:
				// It says nothing of what else was in its group.
				leave(p, "only its process group speaks for it, that of one told to end")
			case led:
				take(p, false)
			// The group was the recorded process's own when that was last
			// seen, so whatever ran then and is in it now was in it then.
			case p.Started.Before(r.Seen):
				take(p, false)
			default:
				leave(p, "only its process group speaks for it, and "+after(r.Seen, 0, "the process that led it"))
			}
		}
	}
	b.own = runsUnder(os.Getpid(), byPID, taken, named)
	return b
}
