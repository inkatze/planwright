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

// lineLost is why a finished worker is left whose line cannot be taken in. The
// looks at one are counted under its id after lineLooks, apart from the others:
// no worker's id holds a space.
const (
	lineLost  = "its line of the registry is missing or cannot be taken in"
	lineLooks = "line "
)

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
	// Live is the session path's switch. Off, a pass touches no worker and tells
	// no owner. It takes the registry in, keeps its log, counts no look, and
	// records when it saw a worker's process run.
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
			if stop := c.thrown(ctx); stop != nil {
				return errors.Join(err, stop)
			}
			one := errUnread
			if slices.Contains(unread, w.ID) {
				one = errors.Join(one, c.lost(ctx, w))
			} else if one = c.Store.ForgetCandidate(ctx, lineLooks+w.ID); one == nil {
				one = c.consider(ctx, w, seen)
			}
			if one != nil {
				err = errors.Join(err, fmt.Errorf("sessions: %s: %w", w.ID, one))
			}
		}
	}
	return err
}

// lost logs a worker whose line of the registry is not taken in and whose
// recorded process has exited, and reports it to its owner after every
// RaiseAfter looks: a registry just being written is read again by then. Its
// line may name a process that runs, so nothing is ended or removed.
func (c *Collector) lost(ctx context.Context, w store.Worker) error {
	if state, err := c.process(ctx, w); err != nil || state != proc.Exited {
		return err
	}
	if err := c.Store.LogCollection(ctx, w.ID, store.LeftAlone, lineLost); err != nil || !c.Live {
		return err
	}
	n, err := c.Store.CountCandidate(ctx, lineLooks+w.ID, lineLost)
	if err != nil || n%max(1, c.RaiseAfter) != 0 {
		return err
	}
	return c.report(ctx, w, lineLost)
}

// consider judges one worker and does what the judgement calls for.
func (c *Collector) consider(ctx context.Context, w store.Worker, seen *survey) error {
	found, err := c.judge(ctx, w, seen)
	if err != nil {
		return err
	}
	if found.verdict.Verdict == Dead {
		if !c.Live {
			// The judgement recorded when it saw the worker's process run, and
			// the collection counts from that. It says nothing of a worker that
			// is no longer the one read before it.
			now, err := c.Store.Worker(ctx, w.ID)
			if err != nil || now == nil || !sameLife(w, *now) {
				return err
			}
			return c.Store.LogCollection(ctx, w.ID, store.WouldCollect, found.verdict.Reason+c.wouldLeave(ctx, *now))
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

// wouldLeave says for the log what the collection would leave of a worker, and
// so leave the worker for: "" when nothing. It ends nothing.
func (c *Collector) wouldLeave(ctx context.Context, w store.Worker) string {
	left, why, err := c.Ender.Would(ctx, w.ID, w.Processes)
	switch {
	case errors.Is(err, ErrOwnProcess):
		return "; it would be left, as this pass runs under it or under a process that would be left"
	case err != nil:
		return "; what would be left of it is not known: " + err.Error()
	case len(left) == 0:
		return ""
	}
	named := make([]string, 0, len(left))
	for _, p := range left {
		named = append(named, list([]proc.Info{p})+": "+why[p.PID])
	}
	return "; it would be left with these processes: " + strings.Join(named, "; ")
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
	// Processes on record that say nothing of the worker speak against it,
	// unless its registration names none and they are an earlier life's.
	unclear := f.evidence.Process == proc.Unclear &&
		slices.ContainsFunc(w.Processes, func(p store.Process) bool { return p.Kind != store.ProcessTold })
	excused := unclear && namesNone(w)
	// A mission control waits by design, but nothing else would ever report one
	// that is excused.
	heard := c.heardOf(w)
	idle := (w.Type != "mission-control" || excused) && c.Clock.Now().Sub(heard) >= c.Idle
	f.candidate = f.evidence.Process == proc.Exited || f.evidence.Owner == OwnerGone || w.Completed || idle || (unclear && !excused)
	if idle && f.verdict.Verdict == Left {
		f.verdict.Reason += ", and it was last heard of at " + heard.Format(time.RFC3339)
	}
	return f, nil
}

// heardOf is when the worker's row last changed or, if later, a file of its
// state directory did. A file dated later than now does not say when.
func (c *Collector) heardOf(w store.Worker) time.Time {
	heard := w.Heard
	files, _ := os.ReadDir(w.StateDir)
	for _, f := range files {
		// Now is read after the file's time: one written meanwhile counts.
		if in, err := f.Info(); err == nil && in.ModTime().After(heard) && !in.ModTime().After(c.Clock.Now()) {
			heard = in.ModTime().UTC()
		}
	}
	return heard
}

// process says whether the worker's own process runs, and records when it was
// seen to, in the trial too: what started later is told apart by that. A worker
// no process was ever recorded for is unclear.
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
			if state == proc.Alive {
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
	state, err := c.ownerOnRecord(ctx, w.Owner)
	if err != nil || state != OwnerGone {
		return state, err
	}
	// Its line may say otherwise than its row, or nothing that can be read.
	if unread, err := c.Sync(ctx, w.Owner); err != nil || len(unread) > 0 {
		return OwnerUnclear, err
	}
	return c.ownerOnRecord(ctx, w.Owner)
}

// ownerOnRecord is what the store alone says of an owner.
func (c *Collector) ownerOnRecord(ctx context.Context, id string) (Owner, error) {
	by, err := c.Store.Worker(ctx, id)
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
	// exited has an answer for each worker asked for on behalf of another in
	// its worktree.
	exited map[string]bool
}

// sight is what a look at a worktree found, for a worker registered at since.
type sight struct {
	tree  *Tree
	since time.Time
}

// tree gives the worktree's evidence, from the survey when it has it. One that
// another worker not known to have exited also works in is held by it. runs is
// the state of its process the worker is judged by.
func (c *Collector) tree(ctx context.Context, w store.Worker, dir string, runs proc.State, seen *survey) (*Tree, error) {
	s, known := seen.sights[dir]
	if !known {
		var err error
		if s.tree, err = c.Trees.Look(ctx, dir, w.Created); err != nil {
			return nil, err
		}
		s.since = w.Created
		if seen.sights == nil {
			seen.sights = map[string]sight{}
		}
		seen.sights[dir] = s
	}
	if s.tree == nil || s.tree.Gone {
		return s.tree, nil
	}
	t := *s.tree
	if shared, err := c.shared(ctx, w, dir, seen); err != nil {
		return nil, err
	} else if shared {
		t.Free = No
		return &t, nil
	}
	// Which processes are unclear depends on when the worker was registered.
	// Judge reads who holds a worktree only where nothing in it would be lost
	// and the worker has not exited. How the worker was judged decides, not how
	// it read when it was asked for on behalf of another.
	if runs != proc.Exited && !w.Created.Equal(s.since) && t.loses() == "" {
		t.Free = c.Trees.Free(ctx, dir, w.Created)
	}
	return &t, nil
}

// shared says whether another worker not known to have exited works in w's
// worktree. w itself is not asked for: its own line is taken in by who acts on
// it. All the others are, also once one is found to hold it: where one cannot be
// asked for, nothing is judged of w.
func (c *Collector) shared(ctx context.Context, w store.Worker, dir string, seen *survey) (bool, error) {
	if seen.places == nil {
		var err error
		if seen.places, err = c.places(ctx); err != nil {
			return false, err
		}
	}
	held := false
	for _, o := range seen.places[dir] {
		if o.ID == w.ID {
			continue
		}
		gone, asked := seen.exited[o.ID]
		if !asked {
			var err error
			if gone, err = c.exited(ctx, o); err != nil {
				return false, err
			}
			if seen.exited == nil {
				seen.exited = map[string]bool{}
			}
			seen.exited[o.ID] = gone
		}
		held = held || !gone
	}
	return held, nil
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

// exited says whether a worker is shown to have exited, by its row as its line
// of the registry now leaves it.
func (c *Collector) exited(ctx context.Context, w store.Worker) (bool, error) {
	if state, err := c.process(ctx, w); err != nil || state != proc.Exited {
		return false, err
	}
	if unread, err := c.Sync(ctx, w.ID); err != nil || len(unread) > 0 {
		return false, err
	}
	now, err := c.Store.Worker(ctx, w.ID)
	if err != nil || now == nil {
		return false, err
	}
	state, err := c.process(ctx, *now)
	return state == proc.Exited, err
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
	// Read before the evidence is, so whatever starts from here on is known for
	// later than the judgement, by no clock.
	all, err := c.Host.List()
	if err != nil {
		return err
	}
	judged := make(map[proc.ID]bool, len(all))
	for _, p := range all {
		judged[p.ID] = true
	}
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
	if f.evidence.Process != proc.Exited {
		if owner, err := c.owner(ctx, *w); err != nil {
			return err
		} else if owner != OwnerGone {
			return c.leave(ctx, *w, "its owner is no longer shown to be gone")
		}
	}
	moved := ""
	var unknown error
	ender := *c.Ender
	ender.Judged = judged
	ender.Stopped = func(ctx context.Context) (bool, error) {
		// An error here would end the ender's work before it says what still runs.
		if moved, unknown = c.moved(ctx, *w); moved != "" {
			return true, nil
		}
		return false, unknown
	}
	ender.Told = func(ctx context.Context, running []proc.Info) error { return c.told(ctx, *w, running) }
	left, err := ender.End(ctx, w.ID, w.Processes)
	// Once a worker is found retired, the line that says so is written also when
	// the pass's time has run out. So is the one that says where the files of a
	// removed worktree are.
	logs := context.WithoutCancel(ctx)
	if moved != "" {
		// No later pass looks at a retired worker.
		if moved == retiredMeanwhile && len(left) > 0 {
			moved += "; these processes still run, and are its own or not known to be: " + list(left)
		}
		return errors.Join(err, c.leaveFor(logs, *w, moved, unknown))
	}
	if errors.Is(err, ErrOwnProcess) {
		return c.leave(ctx, *w, why+", but this pass runs under it or under a process that is left")
	}
	if len(left) > 0 {
		return errors.Join(err, c.stuck(ctx, *w, left))
	}
	if err != nil {
		return err
	}
	for _, p := range w.Processes {
		if err := c.Store.EndProcess(ctx, p.Number, store.ProcessEnded); err != nil {
			return err
		}
	}
	kept, against, err := c.clear(ctx, *w, f)
	if against != "" {
		return c.leaveFor(logs, *w, "it has ended, but "+against, err)
	}
	if err != nil {
		return err
	}
	where := ""
	if kept != "" {
		where = "; the files git did not track are in " + kept
	}
	if moved, err := c.moved(ctx, *w); moved != "" {
		return c.leaveFor(logs, *w, moved+where, err)
	} else if err != nil {
		err = fmt.Errorf("%w%s", err, where)
		if where == "" {
			return err
		}
		return errors.Join(err, c.Store.LogCollection(logs, id, store.LeftAlone, "it has ended and its worktree is removed, but "+err.Error()))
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
	// Asking for the home runs a script, which can take a while, so it comes
	// before the evidence is read.
	home, err := c.Home(ctx, w.Program)
	if err != nil {
		return "", "", err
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
	if moved, err := c.moved(ctx, w); err != nil || moved != "" {
		return "", moved, err
	}
	if kept, err = c.Trees.Remove(ctx, f.dir, home); err != nil {
		return "", "its worktree was not removed: " + err.Error(), err
	}
	return kept, "", nil
}

// thrown is an error once the kill switch is thrown, or cannot be read.
func (c *Collector) thrown(ctx context.Context) error {
	thrown, err := c.Store.KillSwitchThrown(ctx)
	if err == nil && thrown {
		err = errThrown
	}
	return err
}

// takenIn takes a worker's line of the registry in again. It is an error when
// that cannot be done, or once the kill switch is thrown.
func (c *Collector) takenIn(ctx context.Context, id string) error {
	if err := c.thrown(ctx); err != nil {
		return err
	}
	unread, err := c.Sync(ctx, id)
	if err == nil && len(unread) > 0 {
		err = errUnread
	}
	return err
}

// moved takes the worker's line of the registry in again, and says why the
// worker is no longer the one that was judged, "" when it is. A kill switch
// thrown since the pass began ends it here. A worker on record as retired is
// said to be, whatever else fails but the store's own answer: no later pass
// looks at it. What failed comes with that.
func (c *Collector) moved(ctx context.Context, was store.Worker) (string, error) {
	unknown := c.takenIn(ctx, was.ID)
	now, err := c.Store.Worker(ctx, was.ID)
	switch {
	case err != nil:
		return "", errors.Join(unknown, err)
	case now != nil && now.State == store.RetiredState:
		return retiredMeanwhile, unknown
	case unknown != nil:
		return "", unknown
	case now == nil || !sameLife(was, *now):
		return errBack.Error(), nil
	}
	return "", nil
}

// retiredMeanwhile is why a worker is left that another call retired.
const retiredMeanwhile = "another call retired it while it was collected"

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

// told records what of the worker was told to end and still runs, so that the
// next pass knows it for the worker's.
func (c *Collector) told(ctx context.Context, w store.Worker, running []proc.Info) error {
	root := "/"
	if len(w.Processes) > 0 {
		root = w.Processes[0].Root
	}
	ps := make([]store.Process, 0, len(running))
	for _, p := range running {
		ps = append(ps, store.Process{ID: p.ID, PGID: p.PGID, Root: root})
	}
	return c.Store.RecordTold(ctx, w.ID, ps)
}

// stuck records and reports what of a dead worker could not be ended.
func (c *Collector) stuck(ctx context.Context, w store.Worker, left []proc.Info) error {
	var err error
	for _, p := range left {
		for _, r := range w.Processes {
			if r.ID == p.ID {
				err = errors.Join(err, c.Store.EndProcess(ctx, r.Number, store.ProcessStuck))
			}
		}
	}
	return errors.Join(err, c.leave(ctx, w, "its work is dead, but these processes could not be ended or are not known to be its own: "+list(left)))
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
	return c.report(ctx, w, reason)
}

// leaveFor leaves a worker after something failed, nil when nothing did, and
// gives that too. When that is the error of a thrown kill switch it only logs.
func (c *Collector) leaveFor(ctx context.Context, w store.Worker, reason string, failed error) error {
	if errors.Is(failed, errThrown) {
		return errors.Join(failed, c.Store.LogCollection(ctx, w.ID, store.LeftAlone, reason))
	}
	return errors.Join(failed, c.leave(ctx, w, reason))
}

// report tells a worker's owner why it was left.
func (c *Collector) report(ctx context.Context, w store.Worker, reason string) error {
	_, err := c.Store.RaiseAbout(ctx, c.Routing, collection+":"+w.ID+":"+rand.Text(), w.ID,
		fmt.Sprintf("The worker %s was left alone by the collection of dead work: %s.", w.ID, reason))
	return err
}
