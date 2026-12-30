package sessions

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// The scripts this package stands behind. Each one's shell body is kept
// beside it, under its name with "-shell".
const (
	FleetState      = "fleet-state"
	OrchestrateLock = "orchestrate-lock"
)

// leftBehind is how long a finished body's streams are read on for.
const leftBehind = 100 * time.Millisecond

// spareTime bounds each thing the core writes for itself once a body has
// answered: the caller waits for it, and a busy store may lose it.
const spareTime = 200 * time.Millisecond

// liveMark is left in a fleet home before the core first decides there, so that
// a store that cannot be read later is not taken for a switch that is off.
const liveMark = ".core-live"

// Shim answers calls of the registry and lock scripts. While the live switch
// is off the shell body decides and the core watches. Once it is on the store
// decides, and the body then writes the registry line, which is its export.
type Shim struct {
	Host  proc.Host
	Clock clock.Clock
	// Root is the planwright root holding the bodies, Dir the working
	// directory and Env the environment of the call.
	Root, Dir string
	Env       []string
	In        io.Reader
	Out, Err  io.Writer
	Store     func(context.Context) (*store.Store, error)
	Switch    func(*store.Store) (*liveswitch.Mechanism, error)
	// Replace replaces this process with a body, as execve does.
	Replace func(path string, argv, env []string) error
}

// desk is one call with the store it opened.
type desk struct {
	*Shim
	script string
	st     *store.Store
	mech   *liveswitch.Mechanism
	live   bool
}

// Run answers one call of a script and gives its exit code.
func (s *Shim) Run(ctx context.Context, script string, args []string) int {
	if s.Root == "" {
		fmt.Fprintf(s.Err, "%s: PLANWRIGHT_ROOT names no planwright root, so the script's shell body cannot be found\n", script)
		return exitRefused
	}
	verb := ""
	if len(args) > 0 {
		verb = args[0]
	}
	handled := slices.Contains([]string{"acquire", "release", "break", "sweep"}, verb)
	if script == FleetState {
		handled = slices.Contains([]string{verbRegister, verbRetire, verbAmend, "lock", "unlock"}, verb)
	}
	if !handled {
		return s.replace(script, args)
	}
	d := &desk{Shim: s, script: script}
	if err := d.open(ctx); err != nil {
		return d.unread(ctx, verb, args)
	}
	defer func() { _ = d.st.Close() }()
	switch verb {
	case verbRegister, verbRetire, verbAmend:
		return d.registry(ctx, verb, args)
	}
	return d.lock(ctx, verb, args)
}

func (d *desk) open(ctx context.Context) error {
	st, err := d.Store(ctx)
	if err != nil {
		return err
	}
	mech, err := d.Switch(st)
	if err == nil {
		// A changed session path goes back to its trial before it is asked.
		err = mech.Rebase(ctx, Slice.Name, "")
	}
	if err == nil {
		d.live, err = Deciding(ctx, st, mech)
	}
	if err != nil {
		return errors.Join(err, st.Close())
	}
	d.st, d.mech = st, mech
	return nil
}

// Deciding says whether the session path decides: its switch is on, was
// turned for this very code, and the kill switch is not thrown.
func Deciding(ctx context.Context, st *store.Store, mech *liveswitch.Mechanism) (bool, error) {
	_, live, err := mech.Deciding(ctx, Slice.Name, "")
	if err != nil || !live {
		return false, err
	}
	if current, err := mech.Current(ctx, Slice.Name, ""); err != nil || !current {
		return false, err
	}
	thrown, err := st.KillSwitchThrown(ctx)
	return err == nil && !thrown, err
}

// unread answers a call no store could be read for. The shell body answers
// it, but where the core has decided before, or whether it has cannot be seen,
// a retire is refused: what stands against it, an unread item, cannot be read.
func (d *desk) unread(ctx context.Context, verb string, args []string) int {
	if verb == verbRetire {
		home, err := d.home(ctx)
		if rc, ended := errors.AsType[signalled](err); ended {
			return int(rc)
		}
		if err != nil {
			return d.refuse(fmt.Errorf("neither the core's store nor the registry can be read, so nothing was retired: %w", err))
		}
		if _, err := os.Lstat(filepath.Join(home, liveMark)); !errors.Is(err, fs.ErrNotExist) {
			return d.refuse(errors.New("the core's store cannot be read, so whether the worker has an unread item is not known; nothing was retired"))
		}
	}
	return d.replace(d.script, args)
}

func (d *desk) refuse(err error) int {
	fmt.Fprintf(d.Err, "%s: %v\n", d.script, err)
	return exitRefused
}

func (s *Shim) body(script string) string {
	return filepath.Join(s.Root, "scripts", script+"-shell.sh")
}

// replace hands the call to the shell body for good.
func (s *Shim) replace(script string, args []string) int {
	path := s.body(script)
	err := s.Replace(path, append([]string{path}, args...), s.Env)
	fmt.Fprintf(s.Err, "%s: cannot run %s: %v\n", script, path, err)
	return exitRefused
}

// child runs a script's body to its end, passing on a signal that reaches the
// core, and gives the status a shell would report.
func (s *Shim) child(ctx context.Context, script string, args []string, out, errw io.Writer) int {
	c := exec.CommandContext(ctx, s.body(script), args...) //nolint:gosec // G204: the retained body under the root the launcher names, with its caller's own arguments
	c.Dir, c.Env, c.Stdin, c.Stdout, c.Stderr = s.Dir, s.Env, s.In, out, errw
	c.WaitDelay = leftBehind
	sig := make(chan os.Signal, 1)
	for _, n := range []os.Signal{os.Interrupt, syscall.SIGTERM, syscall.SIGHUP} {
		if !signal.Ignored(n) {
			signal.Notify(sig, n)
		}
	}
	defer signal.Stop(sig)
	if err := c.Start(); err != nil {
		fmt.Fprintf(s.Err, "%s: cannot run its shell body: %v\n", script, err)
		return exitRefused
	}
	done := make(chan struct{})
	defer close(done)
	go func() {
		for {
			select {
			case n := <-sig:
				_ = c.Process.Signal(n)
			case <-done:
				return
			}
		}
	}()
	err := c.Wait()
	if err == nil || errors.Is(err, exec.ErrWaitDelay) {
		return exitDone
	}
	exit, ok := errors.AsType[*exec.ExitError](err)
	if !ok {
		return exitRefused
	}
	if ws, ok := exit.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
		return 128 + int(ws.Signal())
	}
	return exit.ExitCode()
}

// signalled is a call ended by a signal, by the status a shell reports for it.
type signalled int

func (s signalled) Error() string { return fmt.Sprintf("ended by signal %d", int(s)-128) }

// home is the fleet home of a call: one named by a relative path is taken from
// the call's directory.
func (s *Shim) home(ctx context.Context) (string, error) {
	home, err := s.namedHome(ctx)
	if err != nil {
		return "", err
	}
	if !filepath.IsAbs(home) {
		dir := s.Dir
		if dir == "" {
			if dir, err = os.Getwd(); err != nil {
				return "", err
			}
		}
		home = dir + "/" + home
	}
	return placed(home)
}

// hostHome is the fleet home for work done in no caller's directory, where a
// relative path names none.
func (s *Shim) hostHome(ctx context.Context) (string, error) {
	home, err := s.namedHome(ctx)
	if err != nil {
		return "", err
	}
	if !filepath.IsAbs(home) {
		return "", fmt.Errorf("the fleet home is not known: %q is a relative path", home)
	}
	return placed(home)
}

// placed is where an absolute path leads the way the host follows it: a ".."
// leaves the directory a link before it leads to, which joining paths as text
// gets wrong. What is not there yet stands as it is written.
func placed(path string) (string, error) {
	dir, last := filepath.Split(strings.TrimRight(path, "/"))
	if last == "" {
		return "/", nil
	}
	dir, err := placed(dir)
	if err != nil {
		return "", err
	}
	path = filepath.Join(dir, last)
	at, err := filepath.EvalSymlinks(path)
	if errors.Is(err, fs.ErrNotExist) {
		return path, nil
	}
	return at, err
}

// namedHome is the fleet home in the words of the script.
func (s *Shim) namedHome(ctx context.Context) (string, error) {
	var out, errs bytes.Buffer
	rc := s.child(ctx, FleetState, []string{"root"}, &out, &errs)
	if rc > 128 {
		return "", signalled(rc)
	}
	home := strings.TrimSuffix(out.String(), "\n")
	if rc != exitDone || home == "" {
		return "", fmt.Errorf("the fleet home is not known: %s", strings.TrimSpace(errs.String()))
	}
	return home, nil
}

func readRegistry(home string) (string, error) {
	b, err := os.ReadFile(filepath.Join(home, "registry")) //nolint:gosec // G304: the fleet home's own registry
	if errors.Is(err, fs.ErrNotExist) {
		return "", nil
	}
	return string(b), err
}

func (d *desk) observe(ctx context.Context, differs string) {
	ctx, stop := clock.Within(ctx, d.Clock, spareTime)
	defer stop()
	// The shell body has answered: a tally that is lost changes nothing.
	_ = d.mech.Observe(ctx, Slice.Name, liveswitch.Observation{Differs: differs})
}

// registry answers a call that writes the registry.
func (d *desk) registry(ctx context.Context, verb string, args []string) int {
	home, err := d.home(ctx)
	if rc, ended := errors.AsType[signalled](err); ended {
		return int(rc)
	}
	var before string
	if err == nil {
		before, err = readRegistry(home)
	}
	if err != nil {
		if d.live && verb == verbRetire {
			return d.refuse(fmt.Errorf("the registry cannot be read, so nothing was retired: %w", err))
		}
		return d.replace(d.script, args)
	}
	if d.live {
		return d.decide(ctx, home, before, verb, args)
	}
	var said bytes.Buffer
	rc := d.child(ctx, d.script, args, d.Out, io.MultiWriter(d.Err, &said))
	after, err := readRegistry(home)
	if err != nil {
		return rc
	}
	if differs, judged := compare(before, after, verb, args[1:], rc, said.String()); judged {
		d.observe(ctx, differs)
	}
	if worker := named(verb, args[1:]); worker != "" && rc == exitDone {
		ctx, stop := clock.Within(ctx, d.Clock, spareTime)
		defer stop()
		_ = d.mirror(ctx, Last(after, worker))
	}
	return rc
}

// named is the worker a call that writes the registry names, "" for none.
func named(verb string, args []string) string {
	if verb == verbAmend {
		a, _ := amendment(args)
		return a.worker
	}
	want, _, _ := registration(verb, args)
	return want.Worker
}

// hostFailed are what the body prints when the host, and not the call, is why
// it refused. No rule of the core's can agree or differ with that.
var hostFailed = []string{"gave up", "could not", "cannot", "failed to"}

// compare says in which field the core's answer to a call differs from the
// body's, "" for none. A call another writer's touched meanwhile, or the host
// failed, is not judged.
func compare(before, after, verb string, args []string, rc int, said string) (differs string, judged bool) {
	added, whole := strings.CutPrefix(after, before)
	worker := named(verb, args)
	var mine []string
	for line := range strings.Lines(added) {
		if f := strings.SplitN(line, "\t", 3); len(f) == 3 && f[1] == worker {
			mine = append(mine, line)
		}
	}
	failed := rc != exitDone && slices.ContainsFunc(hostFailed, func(s string) bool { return strings.Contains(said, s) })
	if !whole || failed || len(mine) > 1 || (rc != exitDone && len(mine) > 0) || rc >= 128 {
		return "", false
	}
	was := Last(before, worker)
	want := Answer(before, worker, verb, args)
	if want.Exit != rc {
		return FieldExit, true
	}
	if rc != exitDone {
		return "", true
	}
	var got *Row
	if len(mine) == 1 {
		got, _ = ParseRow(strings.TrimSuffix(mine[0], "\n"))
	}
	if !got.Same(want.Row) || (want.KeepsTime && got.Time != was.Time) {
		return FieldState, true
	}
	return "", true
}

const roleOwner = "mission-control:"

// mirror writes a registry row into the store.
func (d *desk) mirror(ctx context.Context, r *Row) error {
	if r == nil {
		return nil
	}
	m := store.Mirrored{ID: r.Worker, Closed: r.Closed, Live: d.live, Scope: r.Scope, Backend: given(r.Backend),
		StateDir: given(r.StateDir), Death: given(r.Death), Name: given(r.Name), Inbox: given(r.Inbox)}
	if role, is := strings.CutPrefix(given(r.Owner), roleOwner); is {
		m.OwnerRole = role
	} else {
		m.Owner = given(r.Owner)
	}
	if pid := r.PID(); pid != 0 && !r.Closed {
		var at time.Time
		if r.Time != 0 {
			at = time.Unix(r.Time, 0)
		}
		var err error
		if m.Process, err = d.recorded(r.Worker, pid, at); err != nil {
			return err
		}
		if m.Process != nil && m.Process.Seen.Equal(neverSeen) {
			if m.Process, err = d.exited(ctx, r.Worker, *m.Process); err != nil {
				return err
			}
		}
	}
	return d.st.Mirror(ctx, d.Host, m)
}

// exited is what is recorded of a row's process that runs no more. One on record
// as the worker's own keeps the time it was seen. One on record as another's, or
// as told to end, stays there as it is, and the worker gets what gone gives. One
// on record nowhere is given as it came. But where another of the worker's own is
// on record with that pid, and is not what gone gives, nil says of either that it
// is not known for the worker's.
func (d *desk) exited(ctx context.Context, worker string, p store.Process) (*store.Process, error) {
	all, err := d.st.Processes(ctx, store.ProcessQuery{})
	if err != nil {
		return nil, err
	}
	own := func(q store.Process) bool {
		return q.Session == worker && q.Kind == store.ProcessSession && q.PID == p.PID
	}
	if i := slices.IndexFunc(all, func(q store.Process) bool { return q.ID == p.ID }); i >= 0 {
		if own(all[i]) {
			p.Seen = all[i].Seen
			return &p, nil
		}
		p = d.gone(worker, p.PID)
	}
	if slices.ContainsFunc(all, func(q store.Process) bool { return own(q) && q.Start != unrecorded+worker }) {
		return nil, nil //nolint:nilnil // a process nobody can name is an answer, not a failure
	}
	return &p, nil
}

// gone is what a worker gets for a row's process that was gone when it was read,
// or that is on record as something else than the worker's own.
func (d *desk) gone(worker string, pid int) store.Process {
	return store.Process{PID: pid, Start: unrecorded + worker, PGID: pid, Root: d.Root, Seen: neverSeen}
}

// unrecorded begins the start time that gone gives, and the row's worker ends it.
// No process has it.
const unrecorded = "unrecorded:"

// neverSeen is when a process that had exited before the core first read it was
// last seen to run.
var neverSeen = time.Unix(0, 0)

// startSlack absorbs the whole seconds a row's time is written in.
const startSlack = 2 * time.Second

// recorded is the process a worker's registry row names, written at the time
// given, zero for one being written now. The row has a pid alone. One that is
// gone is recorded as a process that no longer runs, and one that has exited and
// is not reaped yet as itself, never seen. One that started after the row was
// written, and does not carry the worker's handle, is another process or a
// clock was set: which cannot be told, and nil says so.
func (d *desk) recorded(worker string, pid int, at time.Time) (*store.Process, error) {
	in, err := d.Host.Read(pid)
	if errors.Is(err, proc.ErrGone) {
		p := d.gone(worker, pid)
		return &p, nil
	}
	if err != nil {
		return nil, err
	}
	if !at.IsZero() && in.Started.After(at.Add(startSlack)) {
		if marker, _ := d.Host.Env(pid, HandleVar); marker != worker {
			return nil, nil //nolint:nilnil // a process nobody can name is an answer, not a failure
		}
	}
	p := &store.Process{ID: in.ID, PGID: in.PGID, Root: d.Root}
	if in.Zombie {
		p.Seen = neverSeen
	}
	return p, nil
}

// records says whether a worker's own process was ever recorded with a pid.
func records(w *store.Worker, pid int) bool {
	return slices.ContainsFunc(w.Processes, func(p store.Process) bool { return p.Kind == store.ProcessSession && p.PID == pid })
}

func given(v string) string {
	if v == absent {
		return ""
	}
	return v
}

func column(v string) string {
	if v == "" {
		return absent
	}
	return v
}

// decide answers a call by the store, and has the body write the line the
// store then holds.
func (d *desk) decide(ctx context.Context, home, registry, verb string, args []string) int {
	worker := named(verb, args[1:])
	want := Outcome{Exit: exitRefused}
	var held *store.Worker
	if worker != "" {
		if err := d.sync(ctx, home, registry, worker); err != nil {
			return d.refuse(err)
		}
		var err error
		if held, err = d.st.Worker(ctx, worker); err != nil {
			return d.refuse(err)
		}
		now, err := readRegistry(home)
		if err != nil {
			return d.refuse(err)
		}
		was := Last(now, worker)
		if verb == verbRetire && held != nil && was != nil {
			// The store keeps a worker's first owner, so the line may name another.
			w := *held
			w.Owner, w.OwnerRole = was.Owner, ""
			if len(lines(was, &w)) > 0 {
				return d.refuse(errMoved)
			}
		}
		if want = Answer(now, worker, verb, args[1:]); want.Row != nil && verb == verbRegister && was != nil && !was.Closed && was.Owner != absent {
			want.Row.Owner = was.Owner
		}
	}
	if verb == verbRetire && want.Exit == exitNothing {
		// The body is not asked: it reads the registry again, and a line written
		// since is the next call's to judge.
		return exitNothing
	}
	if want.Row == nil {
		// Nothing changes, and the body says why in its own words.
		return d.child(ctx, d.script, args, d.Out, d.Err)
	}
	err := d.markLive(home, true)
	if err != nil {
		return d.refuse(err)
	}
	if verb == verbRetire {
		err = d.st.RetireIf(ctx, worker, unmoved(held))
	} else {
		err = d.mirror(ctx, want.Row)
	}
	if err != nil {
		return d.refuse(err)
	}
	if err := d.export(ctx, home, worker, verb == verbRegister); err != nil {
		if verb == verbRegister {
			// No later look writes it after a last row that cannot be read.
			return d.refuse(fmt.Errorf("the store has the worker %s, but the registry may have no line of this call, so register it again: %w", worker, err))
		}
		return d.refuse(fmt.Errorf("the store has the change, and the registry's line is written at a later call: %w", err))
	}
	return exitDone
}

// errMoved refuses a retire judged on what another call has changed since.
var errMoved = errors.New("another call changed the worker meanwhile; nothing was retired")

// unmoved refuses a worker that is not the one held.
func unmoved(held *store.Worker) func(store.Worker) error {
	return func(now store.Worker) error {
		if held == nil || !sameLife(*held, now) {
			return errMoved
		}
		return nil
	}
}

// sameLife says whether a worker's row is still the one read before: neither
// registered, launched nor brought back again since.
func sameLife(was, now store.Worker) bool {
	return was.State == now.State && was.Registration == now.Registration && was.Registered.Equal(now.Registered) &&
		was.Owner == now.Owner && was.OwnerRole == now.OwnerRole &&
		slices.EqualFunc(was.Processes, now.Processes, func(a, b store.Process) bool { return a.ID == b.ID })
}

// sync brings the store and the registry's line for a worker together: a line
// still due is written, unless a shell body has registered the worker since,
// and one a shell body wrote by itself is taken in. A last row that cannot be
// read keeps a line due as it is.
func (d *desk) sync(ctx context.Context, home, registry, worker string) error {
	if err := d.markLive(home, false); err != nil {
		return err
	}
	due, err := d.st.RegistryDue(ctx)
	if err != nil {
		return err
	}
	line, torn := lastOf(registry, worker)
	if slices.Contains(due, worker) {
		if torn {
			return nil
		}
		w, err := d.st.Worker(ctx, worker)
		if err != nil {
			return err
		}
		replaced, err := d.st.RegistryLine(ctx, worker)
		if err != nil {
			return err
		}
		if w == nil || !overtakes(line, w, replaced) {
			return d.export(ctx, home, worker, false)
		}
	}
	if line == nil {
		return nil
	}
	if err := d.mirror(ctx, line); err != nil {
		return err
	}
	// What was just taken in is what the line says.
	return d.st.RegistryWritten(ctx, worker, line.Time)
}

// overtakes says whether a shell body registered the worker after the change
// the store still owes the registry. The line that change is to replace, known
// by its time, did not, though a clock set back since makes it look later.
func overtakes(line *Row, w *store.Worker, replaced int64) bool {
	if line == nil || line.Closed || line.Time <= w.Updated.Unix() || line.Time == replaced {
		return false
	}
	// One that repeats the row is an export whose second half was not written.
	row := rowOf(w)
	return w.State == store.RetiredState || !line.matches(row) ||
		(line.Name != absent && line.Name != row.Name) || (line.Inbox != absent && line.Inbox != row.Inbox)
}

// markLive leaves the mark in a fleet home. One that is not there holds
// nothing to decide on, and is made only for a line to write.
func (d *desk) markLive(home string, line bool) error {
	if !d.live {
		return nil
	}
	if line {
		// The body makes a home too, and with these rights.
		if err := os.MkdirAll(home, 0o700); err != nil {
			return err
		}
	}
	f, err := os.OpenFile(filepath.Join(home, liveMark), os.O_CREATE|os.O_WRONLY, 0o600) //nolint:gosec // G304: the fleet home the script resolved
	if !line && errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	return f.Close()
}

// errTorn leaves a line due whose place a row that cannot be read has.
var errTorn = errors.New("the worker's last row of the registry cannot be read, so nothing is written after it")

// export writes a worker's line of the registry from its row, when the line
// says anything else. Only whole, the export of a register, writes one after a
// last row that cannot be read.
func (d *desk) export(ctx context.Context, home, worker string, whole bool) error {
	if err := d.markLive(home, false); err != nil {
		return err
	}
	// The time of the line to replace is read before the registry, so it is
	// never that of a line written since.
	replaced, err := d.st.RegistryLine(ctx, worker)
	if err != nil {
		return err
	}
	// The registry is read before the row: a call the core decides is in the
	// store before its line is written, so such a line is never newer than the
	// row.
	text, err := readRegistry(home)
	if err != nil {
		return err
	}
	w, err := d.st.Worker(ctx, worker)
	if err != nil || w == nil {
		return err
	}
	line, torn := lastOf(text, worker)
	if torn && !whole {
		return errTorn
	}
	if again(line, w, replaced) {
		if err := d.mirror(ctx, line); err != nil {
			return err
		}
		if w, err = d.st.Worker(ctx, worker); err != nil || w == nil {
			return err
		}
	}
	calls := lines(line, w)
	if len(calls) > 0 {
		if err := d.markLive(home, true); err != nil {
			return err
		}
	}
	for _, args := range calls {
		var said bytes.Buffer
		if rc := d.child(ctx, FleetState, args, io.Discard, &said); rc != exitDone && rc != exitNothing {
			return fmt.Errorf("the registry's line was not written: %s", strings.TrimSpace(said.String()))
		}
	}
	// Another writer's line may follow, and one that says anything else is not
	// the row's. A registry that cannot be read again gives no time either.
	var at int64
	text, _ = readRegistry(home)
	if now := Last(text, worker); now != nil && len(lines(now, w)) == 0 {
		at = now.Time
	}
	return d.st.RegistryWritten(ctx, worker, at)
}

// again says whether a line registers a retired worker anew: one no older than
// the row's last change that says something else than the row, and is not the
// line that change is to replace, known by its time. The store keeps a worker's
// first owner, so another owner alone says nothing, and a line that repeats the
// row counts as the one the retire is to close.
func again(line *Row, w *store.Worker, replaced int64) bool {
	if w.State != store.RetiredState || line == nil || line.Closed || line.Time < w.Updated.Unix() || line.Time == replaced {
		return false
	}
	row := rowOf(w)
	row.Owner = line.Owner
	return !line.matches(row)
}

// lines are the registry calls that turn a worker's line into what its row
// says.
func lines(was *Row, w *store.Worker) [][]string {
	if w.State == store.RetiredState {
		if was == nil || was.Closed {
			return nil
		}
		return [][]string{append([]string{verbRetire}, was.fields()...)}
	}
	now := rowOf(w)
	if now.Same(was) {
		return nil
	}
	var out [][]string
	// Only a new row takes a name away.
	if was == nil || was.Closed || !was.matches(now) || (now.Name == absent && was.Name != absent) {
		out = append(out, append([]string{verbRegister}, now.fields()...))
	}
	amend := []string{verbAmend, w.ID}
	if now.Name != absent {
		amend = append(amend, "--name", now.Name)
	}
	if now.Inbox != absent {
		amend = append(amend, "--inbox", now.Inbox)
	} else if was != nil && was.Inbox != absent {
		amend = append(amend, "--clear-inbox")
	}
	if len(amend) > 2 {
		out = append(out, amend)
	}
	return out
}

// rowOf is the line that says what a worker's row says.
func rowOf(w *store.Worker) Row {
	r := Row{Worker: w.ID, Scope: column(w.Scope), Owner: column(w.Owner), Backend: column(w.Backend), StateDir: column(w.StateDir),
		Death: column(w.Death), Name: column(w.Name), Inbox: column(w.Inbox)}
	if w.OwnerRole != "" {
		r.Owner = roleOwner + w.OwnerRole
	}
	return r
}

// fields are the arguments that name a row to the registry's verbs.
func (r *Row) fields() []string {
	return []string{r.Worker, r.Scope, "--owner", r.Owner, "--backend", r.Backend, "--state-dir", r.StateDir, "--death-handle", r.Death}
}

// Sync takes in the registry's lines of the workers named, or of all, and
// names the ones whose line could not be taken in, a registered worker with no
// line in the registry as it was read among them.
func (s *Shim) Sync(ctx context.Context, st *store.Store, live bool, only ...string) (unread []string, err error) {
	d := &desk{Shim: s, script: FleetState, st: st, live: live}
	home, err := d.hostHome(ctx)
	if err != nil {
		return nil, err
	}
	text, err := readRegistry(home)
	if err != nil {
		return nil, err
	}
	seen := map[string]bool{}
	for line := range strings.Lines(text) {
		f := strings.SplitN(line, "\t", 3)
		if len(f) < 3 || seen[f[1]] || (len(only) > 0 && !slices.Contains(only, f[1])) {
			continue
		}
		seen[f[1]] = true
		row := Last(text, f[1])
		if live {
			err = d.sync(ctx, home, text, f[1])
		} else {
			err = d.mirror(ctx, row)
		}
		if err != nil || row == nil {
			unread = append(unread, f[1])
		}
	}
	missing, err := d.unlined(ctx, seen, only)
	if err != nil {
		return nil, err
	}
	unread = append(unread, missing...)
	if !live {
		return unread, ctx.Err()
	}
	// A worker whose first line was never written is in no line above.
	due, err := st.RegistryDue(ctx)
	if err != nil {
		return nil, err
	}
	for _, id := range due {
		if seen[id] || (len(only) > 0 && !slices.Contains(only, id)) {
			continue
		}
		if err := d.export(ctx, home, id, false); err != nil && !slices.Contains(unread, id) {
			unread = append(unread, id)
		}
	}
	return unread, ctx.Err()
}

// unlined are the registered workers, of the ones named or of all, that no line
// was seen for. What such a line would say is not known: the registry read may
// be another home's, or the line may still be due.
func (d *desk) unlined(ctx context.Context, seen map[string]bool, only []string) ([]string, error) {
	var out []string
	for _, id := range only {
		w, err := d.st.Worker(ctx, id)
		if err != nil {
			return nil, err
		}
		if w != nil && w.State != store.RetiredState && w.Registered.Unix() > 0 && !seen[id] {
			out = append(out, id)
		}
	}
	if len(only) > 0 {
		return out, nil
	}
	states := []string{store.LiveState}
	if !d.live {
		states = append(states, store.ShadowState)
	}
	for _, state := range states {
		workers, err := d.st.Workers(ctx, state)
		if err != nil {
			return nil, err
		}
		for _, w := range workers {
			if w.Registered.Unix() > 0 && !seen[w.ID] {
				out = append(out, w.ID)
			}
		}
	}
	return out, nil
}

// Export writes a worker's line of the registry from its row.
func (s *Shim) Export(ctx context.Context, st *store.Store, worker string) error {
	d := &desk{Shim: s, script: FleetState, st: st, live: true}
	home, err := d.hostHome(ctx)
	if err != nil {
		return err
	}
	return d.export(ctx, home, worker, false)
}
