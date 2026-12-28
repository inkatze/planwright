package sessions

import (
	"cmp"
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// collection names the pass and the lease one collector holds while it makes
// it.
const collection = "collection"

// Worktrees reads the evidence of a worktree and removes it.
type Worktrees interface {
	Look(ctx context.Context, dir string, since time.Time) (*Tree, error)
	// Free answers again for another since what Look says of who holds dir.
	Free(ctx context.Context, dir string, since time.Time) Fact
	Remove(ctx context.Context, dir, home string) (kept string, err error)
}

var errUnread = errors.New("its line of the registry cannot be taken in, so nothing is judged of it")

// Collector retires the workers whose work is proven dead, on an interval.
type Collector struct {
	Store   *store.Store
	Host    proc.Host
	Trees   Worktrees
	Ender   *Ender
	Clock   clock.Clock
	Routing store.Routing
	// Interval is how often a pass is made, and RaiseAfter how many of them
	// pass before a worker still left running is reported again.
	Interval   time.Duration
	RaiseAfter int
	// Idle is how long a worker is unheard of before it is reported. It is
	// never evidence.
	Idle time.Duration
	// Live is the session path's switch. Off, a pass only logs.
	Live bool
	// Home gives a program's home, which keeps the files of a removed
	// worktree. A worker of no program is asked for with "".
	Home func(ctx context.Context, program string) (string, error)
	// Sync takes the shell registry's lines into the store: the ones named, or
	// all. It names the workers whose line it could not take in.
	Sync func(ctx context.Context, only ...string) (unread []string, err error)
	// Close writes a retired worker's line of the shell registry.
	Close func(ctx context.Context, id string) error
}

// Pass makes one pass over the workers, when one is due and no other caller
// is making it. A worker that could not be judged or collected does not keep
// the pass from the others.
func (c *Collector) Pass(ctx context.Context) (err error) {
	due, err := c.Store.TakePass(ctx, collection, c.Interval)
	if err != nil || !due {
		return err
	}
	self, err := c.Host.Read(os.Getpid())
	if err != nil {
		return err
	}
	lease := store.Lease{ID: self.ID, Name: collection, Token: rand.Text(), Holder: collection}
	if err := c.Store.TakeLease(ctx, c.Host, lease); err != nil {
		if errors.Is(err, store.ErrHeld) {
			return nil
		}
		return err
	}
	defer func() { err = errors.Join(err, c.Store.ReleaseLease(ctx, lease.Name, lease.Token)) }()
	// A registry that cannot be read may name a process this store does not.
	unread, err := c.Sync(ctx)
	if err != nil {
		return err
	}
	states := []string{store.LiveState}
	if !c.Live {
		states = append(states, store.ShadowState)
	}
	seen := &survey{}
	for _, state := range states {
		workers, listed := c.Store.Workers(ctx, state)
		err = errors.Join(err, listed)
		for _, w := range workers {
			if thrown, asked := c.Store.KillSwitchThrown(ctx); asked != nil {
				return errors.Join(err, asked)
			} else if thrown {
				return errors.Join(err, errThrown)
			}
			one := errUnread
			if !slices.Contains(unread, w.ID) {
				one = c.consider(ctx, w, seen)
			}
			if one != nil {
				err = errors.Join(err, fmt.Errorf("sessions: %s: %w", w.ID, one))
			}
		}
	}
	return err
}

// consider judges one worker and does what the judgement calls for.
func (c *Collector) consider(ctx context.Context, w store.Worker, seen *survey) error {
	found, err := c.judge(ctx, w, seen)
	if err != nil {
		return err
	}
	if found.verdict.Verdict == Dead {
		if !c.Live {
			return c.Store.LogCollection(ctx, w.ID, store.WouldCollect, found.verdict.Reason)
		}
		// What is ended and removed may have held any worktree.
		*seen = survey{}
		return c.collect(ctx, w.ID)
	}
	if !found.candidate {
		return c.Store.ForgetCandidate(ctx, w.ID)
	}
	return c.leave(ctx, w, found.verdict.Reason)
}

// finding is what is known of a worker now.
type finding struct {
	evidence Evidence
	verdict  Judgement
	dir      string
	// candidate is a worker something speaks against, if nothing proves it.
	candidate bool
}

func (c *Collector) judge(ctx context.Context, w store.Worker, seen *survey) (finding, error) {
	f := finding{dir: worktreeOf(w)}
	var err error
	if f.evidence.Process, err = c.process(ctx, w); err != nil {
		return f, err
	}
	if f.evidence.Owner, err = c.owner(ctx, w); err != nil {
		return f, err
	}
	// Nothing about the worktree of a worker that runs for a live owner could
	// make it dead, so its remote is not asked.
	if f.dir != "" && (f.evidence.Process == proc.Exited || f.evidence.Owner == OwnerGone) {
		if f.evidence.Tree, err = c.tree(ctx, w, f.dir, f.evidence.Process, seen); err != nil {
			return f, err
		}
	}
	f.verdict = Judge(f.evidence)
	// A mission control waits by design.
	heard := heardOf(w)
	idle := w.Type != "mission-control" && c.Clock.Now().Sub(heard) >= c.Idle
	f.candidate = f.evidence.Process == proc.Exited || f.evidence.Owner == OwnerGone || w.Completed || idle ||
		(f.evidence.Process == proc.Unclear && len(w.Processes) > 0 && !namesNone(w))
	if idle && f.verdict.Verdict == Left {
		f.verdict.Reason += ", and it was last heard of at " + heard.Format(time.RFC3339)
	}
	return f, nil
}

// heardOf is when the worker's row last changed or, if later, a file of its
// state directory did.
func heardOf(w store.Worker) time.Time {
	heard := w.Heard
	files, _ := os.ReadDir(w.StateDir)
	for _, f := range files {
		if in, err := f.Info(); err == nil && in.ModTime().After(heard) {
			heard = in.ModTime().UTC()
		}
	}
	return heard
}

// process says whether the worker's own process runs. A worker no process was
// ever recorded for is unclear.
func (c *Collector) process(ctx context.Context, w store.Worker) (proc.State, error) {
	state := proc.Unclear
	for _, p := range w.Processes {
		if p.Kind != store.ProcessSession {
			continue
		}
		if p.State == store.ProcessEnded {
			state = proc.Exited
			continue
		}
		if state = proc.Check(c.Host, p.ID); state != proc.Exited {
			if state == proc.Alive && c.Live {
				return state, c.Store.SeenProcess(ctx, p.Number)
			}
			return state, nil
		}
	}
	// Its registration may name a process nobody could tell for its own, or
	// none, and be later than every process on record.
	if pid := (&Row{Death: w.Death}).PID(); (pid != 0 && !records(&w, pid)) || namesNone(w) {
		return proc.Unclear, nil
	}
	return state, nil
}

// namesNone says whether the worker's registration names no process and is
// later than every one on record, which are then those of an earlier life.
func namesNone(w store.Worker) bool {
	return (&Row{Death: w.Death}).PID() == 0 && !slices.ContainsFunc(w.Processes, func(p store.Process) bool {
		return p.Kind == store.ProcessSession && !p.At.Before(w.Registered)
	})
}

// owner says whether the worker's owner is there. A program's mission control
// is a role another session can take, so it is never gone.
func (c *Collector) owner(ctx context.Context, w store.Worker) (Owner, error) {
	if w.OwnerRole != "" {
		holder, err := c.Store.Holder(ctx, w.OwnerRole)
		if err != nil || holder == "" {
			return OwnerUnclear, err
		}
		return OwnerLive, nil
	}
	if w.Owner == "" {
		return OwnerUnclear, nil
	}
	by, err := c.Store.Worker(ctx, w.Owner)
	if err != nil || by == nil {
		return OwnerUnclear, err
	}
	if by.State == store.RetiredState {
		return OwnerGone, nil
	}
	switch state, err := c.process(ctx, *by); state {
	case proc.Exited:
		return OwnerGone, err
	case proc.Alive:
		return OwnerLive, err
	default:
		return OwnerUnclear, err
	}
}

// survey is what a pass has read of the workers' worktrees, so that one look
// at each serves every worker that names it, with its unclear answers. A look
// that failed is not kept. Judging a worker, and reporting one left alone, go
// by it. Ending a worker and removing its worktree read their evidence again,
// and leave the survey empty.
type survey struct {
	// places are the workers by the directory each works in, nil until read.
	places map[string][]store.Worker
	sights map[string]sight
}

// sight is what a look at a worktree found, for a worker registered at since,
// with the workers in it that are not known to have exited.
type sight struct {
	tree  *Tree
	since time.Time
	in    []string
}

// tree gives the worktree's evidence, from the survey when it has it. One that
// another worker not known to have exited also works in is held by it. runs is
// the state of its process the worker is judged by.
func (c *Collector) tree(ctx context.Context, w store.Worker, dir string, runs proc.State, seen *survey) (*Tree, error) {
	s, known := seen.sights[dir]
	if !known {
		var err error
		if s, err = c.see(ctx, w, dir, seen); err != nil {
			return nil, err
		}
		if seen.sights == nil {
			seen.sights = map[string]sight{}
		}
		seen.sights[dir] = s
	}
	if s.tree == nil || s.tree.Gone {
		return s.tree, nil
	}
	t := *s.tree
	if slices.ContainsFunc(s.in, func(id string) bool { return id != w.ID }) {
		t.Free = No
		return &t, nil
	}
	// Which processes are unclear depends on when the worker was registered.
	// Judge reads who holds a worktree only where nothing in it would be lost
	// and the worker has not exited. How the worker was judged decides, not the
	// look's own reading of it, which may be another.
	if runs != proc.Exited && !w.Created.Equal(s.since) && t.loses() == "" {
		t.Free = c.Trees.Free(ctx, dir, w.Created)
	}
	return &t, nil
}

// see looks at a worktree and at who works in it.
func (c *Collector) see(ctx context.Context, w store.Worker, dir string, seen *survey) (sight, error) {
	s := sight{since: w.Created}
	var err error
	if s.tree, err = c.Trees.Look(ctx, dir, w.Created); err != nil || s.tree == nil || s.tree.Gone {
		return s, err
	}
	if seen.places == nil {
		if seen.places, err = c.places(ctx); err != nil {
			return s, err
		}
	}
	for _, o := range seen.places[dir] {
		if runs, err := c.process(ctx, o); err != nil {
			return s, err
		} else if runs != proc.Exited {
			s.in = append(s.in, o.ID)
		}
	}
	return s, nil
}

// places lists the workers by the directory each works in.
func (c *Collector) places(ctx context.Context) (map[string][]store.Worker, error) {
	at := map[string][]store.Worker{}
	for _, state := range []string{store.LiveState, store.ShadowState} {
		workers, err := c.Store.Workers(ctx, state)
		if err != nil {
			return nil, err
		}
		for _, w := range workers {
			if dir := worktreeOf(w); dir != "" {
				at[dir] = append(at[dir], w)
			}
		}
	}
	return at, nil
}

// worktreeOf is the directory the worker works in, "" for one not known: the
// one its row names, or the one its launch wrote into its state directory.
func worktreeOf(w store.Worker) string {
	dir := w.Worktree
	if dir == "" && w.StateDir != "" {
		dir = launchedIn(w.StateDir)
	}
	if !filepath.IsAbs(dir) {
		return ""
	}
	if at, err := filepath.EvalSymlinks(dir); err == nil {
		return at
	}
	return filepath.Clean(dir)
}

// longestPath bounds what is read as a directory's name.
const longestPath = 4096

// launchedIn is the directory a launch wrote into a state directory. The
// worker can write there too, so only a plain file is read, and no further
// than a path goes: a pipe there would hold the pass for ever.
func launchedIn(stateDir string) string {
	f, err := os.OpenFile(filepath.Join(stateDir, "cwd"), os.O_RDONLY|syscall.O_NONBLOCK|syscall.O_NOFOLLOW, 0) //nolint:gosec // G304: a launch record in the state directory of a worker of this registry, read only as a plain file
	if err != nil {
		return ""
	}
	defer f.Close()
	if in, err := f.Stat(); err != nil || !in.Mode().IsRegular() || in.Size() > longestPath {
		return ""
	}
	b, err := io.ReadAll(io.LimitReader(f, longestPath))
	if err != nil {
		return ""
	}
	return strings.TrimSuffix(string(b), "\n")
}

// collect ends a worker proven dead, with all it started, removes its
// worktree and retires its row, last: a pass that stopped anywhere before
// that is taken up by the next one. The evidence is read again before each
// step.
func (c *Collector) collect(ctx context.Context, id string) error {
	unread, err := c.Sync(ctx, id)
	if err != nil {
		return err
	}
	if len(unread) > 0 {
		return errUnread
	}
	w, err := c.Store.Worker(ctx, id)
	if err != nil || w == nil || w.State != store.LiveState {
		return err
	}
	f, err := c.judge(ctx, *w, &survey{})
	if err != nil {
		return err
	}
	if f.verdict.Verdict != Dead {
		return c.leave(ctx, *w, f.verdict.Reason)
	}
	why := f.verdict.Reason
	// The remote was asked meanwhile, and that can take a while.
	if moved, err := c.moved(ctx, *w); err != nil {
		return err
	} else if moved != "" {
		return c.leave(ctx, *w, moved)
	}
	left, err := c.Ender.End(ctx, w.ID, w.Processes)
	if errors.Is(err, ErrOwnProcess) {
		return c.leave(ctx, *w, why+", but this pass runs under it")
	}
	if err != nil {
		return err
	}
	if len(left) > 0 {
		return c.stuck(ctx, *w, left)
	}
	for _, p := range w.Processes {
		if err := c.Store.EndProcess(ctx, p.Number, store.ProcessEnded); err != nil {
			return err
		}
	}
	kept, against, err := c.clear(ctx, *w, f)
	// Whatever comes now, the pass's time running out included, the log says
	// where the files of a removed worktree are.
	logs := context.WithoutCancel(ctx)
	if against != "" {
		return errors.Join(err, c.leave(logs, *w, "it has ended, but "+against))
	}
	if err != nil {
		return err
	}
	where := ""
	if kept != "" {
		where = "; the files git did not track are in " + kept
	}
	if moved, err := c.moved(ctx, *w); err != nil {
		err = fmt.Errorf("%w%s", err, where)
		if where == "" {
			return err
		}
		return errors.Join(err, c.Store.LogCollection(logs, id, store.LeftAlone, "it has ended and its worktree is removed, but "+err.Error()))
	} else if moved != "" {
		return c.leave(logs, *w, moved+where)
	}
	if err := c.Store.CollectProven(ctx, id, func(now store.Worker) error { return c.stillDead(*w, now) }); err != nil {
		return errors.Join(fmt.Errorf("%w%s", err, where), c.leave(logs, *w, err.Error()+where))
	}
	err = c.Store.LogCollection(logs, id, store.Collected, why+where)
	if err != nil {
		err = fmt.Errorf("%w%s", err, where)
	}
	return errors.Join(err, c.Store.ForgetCandidate(ctx, id), c.Close(ctx, id))
}

// clear removes the worktree of a worker that was just ended, on evidence read
// once more, and gives the folder that keeps its files, or what stands
// against removing it.
func (c *Collector) clear(ctx context.Context, w store.Worker, f finding) (kept, against string, err error) {
	if f.evidence.Tree == nil || f.evidence.Tree.Gone {
		return "", "", nil
	}
	t, err := c.tree(ctx, w, f.dir, f.evidence.Process, &survey{})
	if err != nil {
		return "", "", err
	}
	if t == nil {
		return "", "its worktree is one no longer", nil
	}
	if t.Gone {
		return "", "", nil
	}
	if against := cmp.Or(t.loses(), t.held()); against != "" {
		return "", against, nil
	}
	home, err := c.Home(ctx, w.Program)
	if err != nil {
		return "", "", err
	}
	if moved, err := c.moved(ctx, w); err != nil || moved != "" {
		return "", moved, err
	}
	if kept, err = c.Trees.Remove(ctx, f.dir, home); err != nil {
		return "", "its worktree was not removed: " + err.Error(), err
	}
	return kept, "", nil
}

// moved takes the worker's line of the registry in again, and says why the
// worker is no longer the one that was judged, "" when it is. A kill switch
// thrown since the pass began ends it here.
func (c *Collector) moved(ctx context.Context, was store.Worker) (string, error) {
	if thrown, err := c.Store.KillSwitchThrown(ctx); err != nil {
		return "", err
	} else if thrown {
		return "", errThrown
	}
	unread, err := c.Sync(ctx, was.ID)
	if err != nil {
		return "", err
	}
	if len(unread) > 0 {
		return "", errUnread
	}
	now, err := c.Store.Worker(ctx, was.ID)
	if err != nil {
		return "", err
	}
	switch {
	case now != nil && now.State == store.RetiredState:
		return "another call retired it while it was collected", nil
	case now == nil || !sameLife(was, *now):
		return errBack.Error(), nil
	}
	return "", nil
}

var (
	errThrown = errors.New("the kill switch was thrown")
	errBack   = errors.New("it was brought back while it was collected")
)

// stillDead refuses a retire of a worker that is not the one just ended: one
// brought back or launched again meanwhile.
func (c *Collector) stillDead(was, now store.Worker) error {
	if now.State != store.LiveState || !sameLife(was, now) {
		return errBack
	}
	for _, p := range now.Processes {
		if proc.Check(c.Host, p.ID) != proc.Exited {
			return fmt.Errorf("its pid %d is not shown to have exited", p.PID)
		}
	}
	return nil
}

// stuck records and reports what of a dead worker could not be ended.
func (c *Collector) stuck(ctx context.Context, w store.Worker, left []proc.Info) error {
	for _, p := range left {
		for _, r := range w.Processes {
			if r.ID == p.ID {
				if err := c.Store.EndProcess(ctx, r.Number, store.ProcessStuck); err != nil {
					return err
				}
			}
		}
	}
	return c.leave(ctx, w, "its work is dead, but these processes could not be ended or are not known to be its own: "+list(left))
}

// list names processes for a report.
func list(ps []proc.Info) string {
	named := make([]string, 0, len(ps))
	for _, p := range ps {
		named = append(named, fmt.Sprintf("pid %d (group %d, started %s)", p.PID, p.PGID, p.Started.UTC().Format(time.RFC3339)))
	}
	return strings.Join(named, ", ")
}

// leave logs a candidate left running, and reports it to its owner in its
// first interval and then every RaiseAfter intervals.
func (c *Collector) leave(ctx context.Context, w store.Worker, reason string) error {
	if err := c.Store.LogCollection(ctx, w.ID, store.LeftAlone, reason); err != nil || !c.Live {
		return err
	}
	n, err := c.Store.CountCandidate(ctx, w.ID, reason)
	if err != nil || (n-1)%max(1, c.RaiseAfter) != 0 {
		return err
	}
	_, err = c.Store.RaiseAbout(ctx, c.Routing, collection+":"+w.ID+":"+rand.Text(), w.ID,
		fmt.Sprintf("The worker %s was left alone by the collection of dead work: %s.", w.ID, reason))
	return err
}
