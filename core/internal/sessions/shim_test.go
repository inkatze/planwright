package sessions

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/store"
)

// repoRoot is the planwright root this package sits in, whose scripts/ holds
// the shell bodies.
func repoRoot(t *testing.T) string {
	t.Helper()
	dir, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	for ; dir != filepath.Dir(dir); dir = filepath.Dir(dir) {
		if _, err := os.Stat(filepath.Join(dir, "scripts", FleetState+"-shell.sh")); err == nil {
			return dir
		}
	}
	t.Fatal("no planwright root above the package")
	return ""
}

// booth is a fleet home, a spec to lock and a shim over a store.
type booth struct {
	t           *testing.T
	home, spec  string
	dir         string
	st          *store.Store
	clock       *clock.Fake
	shim        *Shim
	out, errs   bytes.Buffer
	replacement []string
}

func newBooth(t *testing.T) *booth {
	t.Helper()
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	b := &booth{t: t, home: filepath.Join(base, "fleet"), spec: filepath.Join(base, "specs", "alpha")}
	for _, d := range []string{b.home, b.spec} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	// The lock script takes a spec only under a repository's own spec root.
	c := exec.CommandContext(t.Context(), "git", "init", "-q", base)
	c.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + base, "GIT_CONFIG_NOSYSTEM=1"}
	if out, err := c.CombinedOutput(); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	at, dir := clock.NewFake(epoch), filepath.Join(t.TempDir(), "store")
	open := func(ctx context.Context) (*store.Store, error) {
		return store.Open(ctx, store.Options{Dir: dir, BusyTimeout: 5 * time.Second, Snapshots: 1, Clock: at})
	}
	if b.st, err = open(t.Context()); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := b.st.Close(); err != nil {
			t.Error(err)
		}
	})
	b.dir, b.clock = dir, at
	b.shim = &Shim{
		Host: proc.System{}, Clock: at, Root: repoRoot(t), Dir: base, In: strings.NewReader(""),
		Env: []string{"PATH=" + os.Getenv("PATH"), "HOME=" + base, "TMPDIR=" + base, "LC_ALL=C", "GIT_CONFIG_NOSYSTEM=1",
			"PLANWRIGHT_FLEET_STATE_DIR=" + b.home},
		Store: open,
		Switch: func(st *store.Store) (*liveswitch.Mechanism, error) {
			return liveswitch.New(st, liveswitch.Options{
				Slices:      []liveswitch.Slice{Slice},
				Window:      func(context.Context, string) (time.Duration, error) { return time.Hour, nil },
				EarlyGoLive: func(context.Context) (string, error) { return liveswitch.EarlyByRecord, nil },
				MustAllow:   func() (string, error) { return "", nil },
				Rules:       liveswitch.NoRules,
			})
		},
		Replace: func(_ string, argv, _ []string) error { b.replacement = argv; return errors.New("replaced") },
	}
	return b
}

func (b *booth) run(script string, args ...string) int {
	b.t.Helper()
	b.out.Reset()
	b.errs.Reset()
	b.shim.Out, b.shim.Err = &b.out, &b.errs
	return b.shim.Run(b.t.Context(), script, args)
}

func (b *booth) want(rc int, args ...string) {
	b.t.Helper()
	if got := b.run(FleetState, args...); got != rc {
		b.t.Fatalf("%v: exit %d, want %d: %s", args, got, rc, b.errs.String())
	}
}

// line is the registry's line for the worker w.
func (b *booth) line() *Row {
	b.t.Helper()
	text, err := readRegistry(b.home)
	if err != nil {
		b.t.Fatal(err)
	}
	return Last(text, "w")
}

func (b *booth) worker(id string) *store.Worker {
	b.t.Helper()
	w, err := b.st.Worker(b.t.Context(), id)
	if err != nil {
		b.t.Fatal(err)
	}
	return w
}

// tally is what the live switch's shadow record holds: the calls judged, and
// the ones that differed.
func (b *booth) tally() (all, differ int) {
	b.t.Helper()
	sw, err := b.st.ReadSwitch(b.t.Context(), Slice.Name)
	if err != nil {
		b.t.Fatal(err)
	}
	if sw.Window == nil {
		return 0, 0
	}
	for _, y := range sw.Window.Tallies {
		all += int(y.Seen)
		if y.Differs != "" {
			differ += int(y.Seen)
		}
	}
	return all, differ
}

// turnOn turns the fixture's switch on, writing the store itself.
func (b *booth) turnOn() {
	b.t.Helper()
	err := b.st.UpdateSwitch(b.t.Context(), Slice.Name, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
		return &store.SwitchWrite{State: store.SwitchOn, EndWindow: true}, nil
	})
	if err != nil {
		b.t.Fatal(err)
	}
}

// throwKillSwitch throws the fixture's kill switch, writing the store itself.
func (b *booth) throwKillSwitch() {
	b.t.Helper()
	db, err := sql.Open("sqlite", filepath.Join(b.dir, "core.db"))
	if err != nil {
		b.t.Fatal(err)
	}
	_, err = db.ExecContext(b.t.Context(), "INSERT INTO kill_switch (id,thrown,approval,at) VALUES (1,1,'rec',0)")
	if err := errors.Join(err, db.Close()); err != nil {
		b.t.Fatal(err)
	}
}

// sync takes in every line of the registry and wants the workers given named
// as unread.
func (b *booth) sync(unread ...string) {
	b.t.Helper()
	got, err := b.shim.Sync(b.t.Context(), b.st, true)
	if err != nil || !slices.Equal(got, unread) {
		b.t.Fatalf("unread %v, want %v, %v", got, unread, err)
	}
}

func process(pid int) string { return "process " + strconv.Itoa(pid) }

// REQ-H1.7: while the switch is off the shell body's answers and its file are
// what a caller gets, whatever the core would have said, and the store's copy
// is one no reader of live sessions sees.
func TestWithTheSwitchOffTheBodyDecides(t *testing.T) {
	b := newBooth(t)
	s := start(t, t.TempDir(), "w", alone)
	b.want(0, "register", "w", "alpha:task-1", "--owner", "mission-control:alpha", "--backend", "stream-json", "--death-handle", process(s.pids[0]))
	b.want(3, "register", "w", "alpha:task-1", "--if-changed", "--owner", "mission-control:alpha", "--backend", "stream-json", "--death-handle", process(s.pids[0]))
	b.want(0, "amend", "w", "--name", "one", "--inbox", "one.sock")
	b.want(2, "register", "../w", "alpha")
	b.want(3, "retire", "w", "alpha:task-2")
	if all, differ := b.tally(); all != 5 || differ != 0 {
		t.Errorf("%d calls judged, %d differ, want 5 and none", all, differ)
	}
	w := b.worker("w")
	if w == nil || w.State != store.ShadowState || w.OwnerRole != "alpha" || w.Name != "one" || len(w.Processes) != 1 || w.Processes[0].ID != s.ids[0] {
		t.Fatalf("the store's copy is %+v", w)
	}
	if live, err := b.st.Session(t.Context(), "w"); err != nil || live != nil {
		t.Errorf("a shadow row is read as a live session: %+v, %v", live, err)
	}
	b.want(0, "retire", "w", "alpha:task-1", "--owner", "mission-control:alpha", "--backend", "stream-json", "--death-handle", process(s.pids[0]))
	if r := b.line(); r == nil || !r.Closed || b.worker("w").State != store.RetiredState {
		t.Errorf("after the retire the line is %+v", r)
	}
	if _, err := os.Lstat(filepath.Join(b.home, liveMark)); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("a home the core never decided in is marked: %v", err)
	}
}

// A verb that writes nothing the core holds goes to the body whole, and no
// store is opened for it.
func TestOtherVerbsGoToTheBody(t *testing.T) {
	b := newBooth(t)
	b.shim.Store = func(context.Context) (*store.Store, error) {
		t.Error("a store was opened")
		return nil, errors.New("no")
	}
	for _, args := range [][]string{{"root"}, {"registry"}, {"bound-incr", "3"}, {}, {"nothing"}} {
		b.run(FleetState, args...)
		want := append([]string{filepath.Join(b.shim.Root, "scripts", FleetState+"-shell.sh")}, args...)
		if !slices.Equal(b.replacement, want) {
			t.Errorf("%v ran %v", args, b.replacement)
		}
	}
}

// REQ-H1.7: a difference is recorded by its field, and one another writer or
// the host made is not a difference.
func TestACallIsComparedByWhatItLeft(t *testing.T) {
	row := func(worker, scope string) string {
		return fmt.Sprintf("100\t%s\t%s\t-\t-\t-\t-\t-\t-\n", worker, scope)
	}
	args := []string{"w", "alpha"}
	for name, c := range map[string]struct {
		after   string
		rc      int
		said    string
		differs string
		judged  bool
	}{
		"agrees":                       {after: row("v", "x") + row("w", "alpha"), judged: true},
		"another exit":                 {after: row("v", "x"), rc: 3, differs: FieldExit, judged: true},
		"another line":                 {after: row("v", "x") + row("w", "beta"), differs: FieldState, judged: true},
		"no line":                      {after: row("v", "x"), differs: FieldState, judged: true},
		"another worker wrote too":     {after: row("v", "x") + row("u", "y") + row("w", "alpha"), judged: true},
		"written twice meanwhile":      {after: row("v", "x") + row("w", "beta") + row("w", "alpha")},
		"the registry was replaced":    {after: row("w", "alpha")},
		"the lock was not to be had":   {after: row("v", "x"), rc: 2, said: "fleet-state: gave up acquiring the lock"},
		"refused for the call's sake":  {after: row("v", "x"), rc: 2, said: "fleet-state: refusing malformed scope", differs: FieldExit, judged: true},
		"ended by a signal":            {after: row("v", "x"), rc: 143},
		"another's line, this refused": {after: row("v", "x") + row("w", "beta"), rc: 3},
	} {
		differs, judged := compare(row("v", "x"), c.after, verbRegister, args, c.rc, c.said)
		if differs != c.differs || judged != c.judged {
			t.Errorf("%s: %q, judged %t, want %q, %t", name, differs, judged, c.differs, c.judged)
		}
	}
}

// REQ-F1.1: with the switch on, a recover keeps the worker's owner, and the
// registry's line says what the store does.
func TestARecoverKeepsTheOwner(t *testing.T) {
	b := newBooth(t)
	b.want(0, "register", "w", "alpha:task-1", "--owner", "mission-control:alpha")
	b.turnOn()
	b.want(0, "register", "w", "alpha:task-1", "--owner", "somebody", "--backend", "tmux")
	w, r := b.worker("w"), b.line()
	if w.State != store.LiveState || w.OwnerRole != "alpha" || w.Backend != "tmux" || r.Owner != "mission-control:alpha" || r.Backend != "tmux" {
		t.Errorf("the row is %+v, the line %+v", w, r)
	}
	b.want(0, "amend", "w", "--name", "one")
	b.want(0, "retire", "w", "alpha:task-1", "--owner", "mission-control:alpha", "--backend", "tmux")
	b.want(0, "register", "w", "alpha:task-1", "--backend", "tmux")
	if w, r := b.worker("w"), b.line(); w.State != store.LiveState || w.OwnerRole != "alpha" || r.Closed || r.Owner != "mission-control:alpha" {
		t.Errorf("brought back, the row is %+v, the line %+v", w, r)
	}
	if due, err := b.st.RegistryDue(t.Context()); err != nil || len(due) != 0 {
		t.Errorf("lines still due: %v, %v", due, err)
	}
}

// REQ-F1.6: a session's retire of a worker with an unread item is refused,
// naming it, whatever its status, and passes once the item is read.
func TestARetireWaitsForTheUnreadItem(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha")
	it, err := b.st.Raise(t.Context(), store.Routing{Timer: time.Hour, Redeliver: time.Hour}, "w:turn:1", store.KindResult, "w", "done")
	if err != nil {
		t.Fatal(err)
	}
	if err := b.st.Complete(t.Context(), "w"); err != nil {
		t.Fatal(err)
	}
	b.want(2, "retire", "w", "alpha")
	if !strings.Contains(b.errs.String(), it.ID) || b.line().Closed || b.worker("w").State != store.LiveState {
		t.Errorf("refused with %q, the line is %+v", b.errs.String(), b.line())
	}
	// A store that cannot be read is no leave to retire either.
	opens := b.shim.Store
	b.shim.Store = func(context.Context) (*store.Store, error) { return nil, errors.New("no store") }
	b.want(2, "retire", "w", "alpha")
	b.shim.Store = opens
	if b.replacement != nil || b.line().Closed {
		t.Error("a retire went to the body with no store read")
	}
	if err := b.st.MarkRead(t.Context(), it.ID, store.Operator); err != nil {
		t.Fatal(err)
	}
	b.want(0, "retire", "w", "alpha")
	if !b.line().Closed || b.worker("w").State != store.RetiredState {
		t.Error("a retire with every item read did not go through")
	}
}

// loseStore makes the calls from here on find no store, with the shell body run
// for real where one is handed over to it. What it gives brings the store back.
func (b *booth) loseStore() (back func()) {
	opens, replace := b.shim.Store, b.shim.Replace
	b.shim.Store = func(context.Context) (*store.Store, error) { return nil, errors.New("no store") }
	b.shim.Replace = func(path string, argv, env []string) error {
		b.shim.child(b.t.Context(), FleetState, argv[1:], &b.out, &b.errs)
		return replace(path, argv, env)
	}
	return func() { b.shim.Store, b.shim.Replace = opens, replace }
}

// unreadItem leaves the worker w an item nobody has read.
func (b *booth) unreadItem() store.Item {
	b.t.Helper()
	it, err := b.st.Raise(b.t.Context(), store.Routing{Timer: time.Hour, Redeliver: time.Hour}, "w:turn:1", store.KindResult, "w", "done")
	if err != nil {
		b.t.Fatal(err)
	}
	return it
}

// nameHome names the fleet home by the path given.
func (b *booth) nameHome(path string) {
	b.shim.Env = append(slices.Clone(b.shim.Env), "PLANWRIGHT_FLEET_STATE_DIR="+path)
}

// REQ-F1.6: however a call names its fleet home, it is the one the shell body
// uses, and a retire there meets the same refusals.
func TestAHomeIsTheOneTheBodyUses(t *testing.T) {
	link := func(b *booth, base string) string {
		at := filepath.Join(b.t.TempDir(), "link")
		if err := os.Symlink(filepath.Join(base, "specs"), at); err != nil {
			b.t.Fatal(err)
		}
		return at
	}
	for name, from := range map[string]func(b *booth, base string) (path string){
		"from the call's directory": func(*booth, string) string { return "fleet" },
		"from the process's directory": func(b *booth, base string) string {
			b.t.Chdir(base)
			b.shim.Dir = ""
			return "fleet"
		},
		"from the process's directory, named back out of a link": func(b *booth, base string) string {
			b.t.Chdir(base)
			b.t.Setenv("PWD", link(b, base)+"/..")
			b.shim.Dir = ""
			return "fleet"
		},
		"from a directory reached by a link": func(b *booth, base string) string {
			b.shim.Dir = link(b, base)
			return "../fleet"
		},
		"back out of a link": func(b *booth, base string) string {
			b.shim.Dir = filepath.Dir(link(b, base))
			return "link/../fleet"
		},
		"in full, back out of a link": func(b *booth, base string) string { return link(b, base) + "/../fleet" },
	} {
		t.Run(name, func(t *testing.T) {
			b := newBooth(t)
			b.turnOn()
			b.want(0, "register", "w", "alpha")
			it := b.unreadItem()
			b.nameHome(from(b, filepath.Dir(b.home)))
			back := b.loseStore()
			b.want(2, "retire", "w", "alpha")
			if b.replacement != nil || b.line().Closed {
				t.Fatalf("a retire with no store read went to the body as %v, the line is %+v", b.replacement, b.line())
			}
			back()
			b.want(2, "retire", "w", "alpha")
			if !strings.Contains(b.errs.String(), it.ID) {
				t.Errorf("refused with %q, want %s named", b.errs.String(), it.ID)
			}
			if err := b.st.MarkRead(t.Context(), it.ID, store.Operator); err != nil {
				t.Fatal(err)
			}
			b.want(0, "retire", "w", "alpha")
			if !b.line().Closed || b.worker("w").State != store.RetiredState {
				t.Error("a retire with every item read did not go through")
			}
			b.want(0, "lock")
			if l, err := b.st.Lease(t.Context(), filepath.Join(b.home, ".fleet.lock")); err != nil || l == nil {
				t.Errorf("the lock's lease is %+v, %v", l, err)
			}
			b.want(0, "unlock")
		})
	}
}

// REQ-F1.6: a home the body still reaches and the core cannot look into is no
// leave to retire.
func TestAHomeThatCannotBeLookedInto(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("every directory is open to root")
	}
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha")
	b.unreadItem()
	shut := filepath.Join(t.TempDir(), "shut")
	in := filepath.Join(shut, "in")
	if err := errors.Join(os.MkdirAll(in, 0o700), os.Symlink(b.home, filepath.Join(in, "fleet"))); err != nil {
		t.Fatal(err)
	}
	t.Chdir(in)
	b.shim.Dir = ""
	b.nameHome("fleet")
	if err := os.Chmod(shut, 0); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if err := os.Chmod(shut, 0o700); err != nil {
			t.Error(err)
		}
	})
	b.loseStore()
	b.want(2, "retire", "w", "alpha")
	if b.replacement != nil || b.line().Closed {
		t.Errorf("a retire with no store read went to the body as %v, the line is %+v", b.replacement, b.line())
	}
}

// What of a path is not there yet stands as it is written.
func TestAPathIsPlaced(t *testing.T) {
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if err := errors.Join(os.MkdirAll(filepath.Join(base, "a", "b"), 0o700), os.Symlink("a/b", filepath.Join(base, "link"))); err != nil {
		t.Fatal(err)
	}
	for path, want := range map[string]string{
		"/link": "/a/b", "/link/": "/a/b", "/link/..": "/a", "/link/../c/d/": "/a/c/d", "/c/../d": "/d", "/link/c/../..": "/a",
		"/c/../link/../d": "/a/d", "//link//c/.": "/a/b/c",
	} {
		if got, err := placed(base + path); err != nil || got != base+want {
			t.Errorf("%s is %q, %v, want %q", path, got, err, base+want)
		}
	}
}

// A look at every worker stands in no caller's directory, so a relative home
// names nothing to it.
func TestALookTakesNoRelativeHome(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha")
	b.nameHome("fleet")
	if _, err := b.shim.Sync(t.Context(), b.st, true); err == nil {
		t.Error("the registry of a relative home was taken in")
	}
	if err := b.shim.Export(t.Context(), b.st, "w"); err == nil {
		t.Error("a line was written in a relative home")
	}
}

// With the switch on, a first register makes its fleet home, as the body does.
func TestARegisterMakesItsHome(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	if err := os.RemoveAll(b.home); err != nil {
		t.Fatal(err)
	}
	b.want(0, "register", "w", "alpha")
	at, err := os.Stat(b.home)
	if err != nil {
		t.Fatal(err)
	}
	if r := b.line(); r == nil || r.Closed || at.Mode().Perm() != 0o700 {
		t.Errorf("the line is %+v and the home's mode %v", r, at.Mode())
	}
}

// A home is made only for a line: a look, an export or a retire with none to
// write leaves an absent one absent.
func TestNoHomeIsMadeForNoLine(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha")
	at := filepath.Join(t.TempDir(), "no", "fleet")
	b.nameHome(at)
	for name, call := range map[string]func(){
		"a look": func() { b.sync() },
		"an export": func() {
			if err := b.shim.Export(t.Context(), b.st, "w"); err != nil {
				t.Error(err)
			}
		},
		"a retire": func() { b.want(3, "retire", "v", "alpha") },
	} {
		if err := errors.Join(b.st.Recover(t.Context(), "w"), b.st.Retire(t.Context(), "w")); err != nil {
			t.Fatal(err)
		}
		call()
		if _, err := os.Lstat(filepath.Dir(at)); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("%s made a home: %v", name, err)
		}
	}
}

// REQ-F1.6: a home is marked by the first call the core decides there, one that
// finds a line still due included, whatever became of an earlier mark.
func TestAHomeIsMarkedWithALineDue(t *testing.T) {
	mark := func(b *booth) string { return filepath.Join(b.home, liveMark) }
	for name, decide := range map[string]func(b *booth){
		"after a mark that failed": func(b *booth) {
			if err := os.Mkdir(mark(b), 0o700); err != nil {
				b.t.Fatal(err)
			}
			b.want(2, "amend", "w", "--name", "one")
			if w := b.worker("w"); w.State != store.ShadowState {
				b.t.Errorf("a home that could not be marked had its worker taken in: %+v", w)
			}
			if err := os.Remove(mark(b)); err != nil {
				b.t.Fatal(err)
			}
			b.want(0, "amend", "w", "--name", "one")
		},
		"after a change of the core's own": func(b *booth) {
			if err := b.st.Recover(b.t.Context(), "w"); err != nil {
				b.t.Fatal(err)
			}
			b.want(0, "amend", "w", "--name", "one")
		},
		"by a look at the workers": func(b *booth) {
			if err := b.st.Recover(b.t.Context(), "w"); err != nil {
				b.t.Fatal(err)
			}
			b.sync()
		},
		"with no line and no home": func(b *booth) {
			if err := errors.Join(b.st.Recover(b.t.Context(), "w"), os.RemoveAll(b.home)); err != nil {
				b.t.Fatal(err)
			}
			b.sync("w")
		},
	} {
		t.Run(name, func(t *testing.T) {
			b := newBooth(t)
			b.want(0, "register", "w", "alpha")
			b.turnOn()
			b.unreadItem()
			if _, err := os.Lstat(mark(b)); !errors.Is(err, os.ErrNotExist) {
				t.Fatalf("the home is marked before the core decides there: %v", err)
			}
			decide(b)
			b.loseStore()
			b.want(2, "retire", "w", "alpha")
			if r := b.line(); b.replacement != nil || r == nil || r.Closed {
				t.Errorf("a retire with no store read went to the body as %v, the line is %+v", b.replacement, r)
			}
		})
	}
}

// With the switch on, a line that could not be written is written by the next
// call, and one a shell body wrote by itself is taken in.
func TestTheRegistryCatchesUp(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha")
	// The body writes its lines by the host's clock.
	b.clock.Advance(time.Unix(b.line().Time, 0).Sub(epoch) + time.Minute)
	if err := b.st.Retire(t.Context(), "w"); err != nil {
		t.Fatal(err)
	}
	b.sync()
	if !b.line().Closed {
		t.Error("the line of a retired worker is still open")
	}
	if rc := b.shim.child(t.Context(), FleetState, []string{"register", "v", "beta"}, &b.out, &b.errs); rc != 0 {
		t.Fatalf("exit %d: %s", rc, b.errs.String())
	}
	b.sync()
	if w := b.worker("v"); w == nil || w.State != store.LiveState || w.Scope != "beta" {
		t.Errorf("a line the shell wrote is %+v", w)
	}
}

// write puts a line into the registry, after the ones there or in their place.
func (b *booth) write(how int, line Row) {
	b.t.Helper()
	f, err := os.OpenFile(filepath.Join(b.home, "registry"), os.O_WRONLY|how, 0)
	if err != nil {
		b.t.Fatal(err)
	}
	_, err = f.WriteString(line.String() + "\n")
	if err := errors.Join(err, f.Close()); err != nil {
		b.t.Fatal(err)
	}
}

// age makes the line of w a minute older, for the core too: one the body writes
// next is then no longer of the same second.
func (b *booth) age() {
	b.t.Helper()
	line := *b.line()
	line.Time -= 60
	b.write(os.O_TRUNC, line)
	b.sync()
}

// A line still due does not overwrite one a shell body wrote after the change
// it is due for: the worker registered again is the one that runs.
func TestALineDueYieldsToANewerOne(t *testing.T) {
	for _, change := range []string{"retired", "registered"} {
		b := newBooth(t)
		b.turnOn()
		b.want(0, "register", "w", "alpha", "--backend", "tmux")
		b.age()
		// The change is in the store, and its line was never written.
		if change == "retired" {
			if err := b.st.Retire(t.Context(), "w"); err != nil {
				t.Fatal(err)
			}
		} else {
			d := &desk{Shim: b.shim, script: FleetState, st: b.st, live: true}
			want := Decide(b.line(), verbRegister, []string{"w", "alpha", "--backend", "other"})
			if err := d.mirror(t.Context(), want.Row); err != nil {
				t.Fatal(err)
			}
		}
		if rc := b.shim.child(t.Context(), FleetState, []string{"register", "w", "alpha", "--backend", "stream-json"}, &b.out, &b.errs); rc != 0 {
			t.Fatalf("exit %d: %s", rc, b.errs.String())
		}
		b.sync()
		if r, w := b.line(), b.worker("w"); r.Closed || r.Backend != "stream-json" || w.State != store.LiveState || w.Backend != "stream-json" {
			t.Errorf("%s, then registered by the body: the line is %+v, the row %+v", change, r, w)
		}
	}
}

// noWrites is a planwright root whose registry body names the fleet home and
// writes nothing.
func (b *booth) noWrites() string {
	b.t.Helper()
	root := b.t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "scripts"), 0o700); err != nil {
		b.t.Fatal(err)
	}
	body := fmt.Sprintf("#!/bin/sh\n[ \"$1\" = root ] || exit 2\nprintf '%%s\\n' '%s'\n", b.home)
	if err := os.WriteFile(filepath.Join(root, "scripts", FleetState+"-shell.sh"), []byte(body), 0o700); err != nil {
		b.t.Fatal(err)
	}
	return root
}

// A line the store's change is to replace does not undo it, though the clock was
// set back since the line was written, and wherever the call was cut short. One
// written after the change is taken in.
func TestTheLineAChangeReplacesDoesNotUndoIt(t *testing.T) {
	collect := func(b *booth) {
		if err := b.st.CollectProven(b.t.Context(), "w", func(store.Worker) error { return nil }); err != nil {
			b.t.Fatal(err)
		}
	}
	// after is what follows the change, at the moment the case is about.
	for name, change := range map[string]func(b *booth, after func()){
		"retired":                       func(b *booth, after func()) { b.want(2, "retire", "w", "alpha", "--backend", "tmux"); after() },
		"registered":                    func(b *booth, after func()) { b.want(2, "register", "w", "alpha", "--backend", "other"); after() },
		"amended":                       func(b *booth, after func()) { b.want(2, "amend", "w", "--name", "two"); after() },
		"collected, its line not tried": func(b *booth, after func()) { collect(b); after() },
		"collected, its line not written": func(b *booth, after func()) {
			collect(b)
			after()
			if err := b.shim.Export(b.t.Context(), b.st, "w"); err == nil && b.worker("w").State == store.RetiredState {
				b.t.Error("a line was written by a body that writes none")
			}
		},
	} {
		for _, since := range []bool{false, true} {
			t.Run(fmt.Sprintf("%s, registered since: %t", name, since), func(t *testing.T) {
				b := newBooth(t)
				b.turnOn()
				b.want(0, "register", "w", "alpha", "--backend", "tmux")
				b.want(0, "amend", "w", "--name", "one")
				line := *b.line()
				// The body writes its lines by the host's clock, and the store's is
				// behind it.
				if line.Time <= b.clock.Now().Unix() {
					t.Fatalf("the line was written at %d, not after %v", line.Time, b.clock.Now())
				}
				root, want := b.shim.Root, store.Worker{}
				b.shim.Root = b.noWrites()
				change(b, func() {
					want = *b.worker("w")
					if !since {
						return
					}
					line.Time++
					line.Backend = "stream-json"
					b.write(os.O_APPEND, line)
					want.State, want.Registration = store.LiveState, store.Registration{Scope: "alpha", Backend: "stream-json", Name: "one"}
				})
				b.shim.Root = root
				b.sync()
				if w := b.worker("w"); w.State != want.State || w.Registration != want.Registration {
					t.Errorf("the row is %s %+v, want %s %+v", w.State, w.Registration, want.State, want.Registration)
				}
				if r := b.line(); r.Closed != (want.State == store.RetiredState) || given(r.Backend) != want.Backend || (!r.Closed && given(r.Name) != want.Name) {
					t.Errorf("the line is %+v", r)
				}
			})
		}
	}
}

// Nor does it once the worker is registered with other fields and collected
// before its line was written, though it then says something else than the row.
func TestTheLineOfAnEarlierRegistrationBringsNoWorkerBack(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha", "--backend", "tmux")
	root := b.shim.Root
	b.shim.Root = b.noWrites()
	b.want(2, "register", "w", "alpha", "--backend", "other")
	if err := b.st.Collect(t.Context(), "w"); err != nil {
		t.Fatal(err)
	}
	b.shim.Root = root
	b.sync()
	if w, r := b.worker("w"), b.line(); w.State != store.RetiredState || !r.Closed {
		t.Errorf("the row is %+v, the line %+v", w, r)
	}
}

// A line a shell body writes right after an export is not taken for the
// export's: a change made before it was taken in yields to it.
func TestALineWrittenBesideAnExportIsNotTheExports(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha", "--backend", "tmux")
	next := *b.line()
	next.Time++
	next.Backend = "stream-json"
	bodies, root := b.shim.Root, b.noWrites()
	body := fmt.Sprintf("#!/bin/sh\n'%s' \"$@\" || exit\n[ \"$1\" = root ] || printf '%%s\\n' '%s' >>'%s'\n",
		filepath.Join(bodies, "scripts", FleetState+"-shell.sh"), next.String(), filepath.Join(b.home, "registry"))
	if err := os.WriteFile(filepath.Join(root, "scripts", FleetState+"-shell.sh"), []byte(body), 0o700); err != nil {
		t.Fatal(err)
	}
	b.shim.Root = root
	b.want(0, "amend", "w", "--name", "one")
	b.shim.Root = bodies
	if err := b.st.Retire(t.Context(), "w"); err != nil {
		t.Fatal(err)
	}
	b.sync()
	if w, r := b.worker("w"), b.line(); w.State != store.LiveState || w.Backend != "stream-json" || r.Closed {
		t.Errorf("the row is %+v, the line %+v", w, r)
	}
}

// A newer line that repeats the row is a half-written export, and is finished,
// unless it names what the row does not.
func TestAHalfWrittenLineIsFinished(t *testing.T) {
	for given, want := range map[string]string{"": "due", "new": "new"} {
		b := newBooth(t)
		b.turnOn()
		b.want(0, "register", "w", "alpha", "--backend", "tmux")
		b.age()
		d := &desk{Shim: b.shim, script: FleetState, st: b.st, live: true}
		if err := d.mirror(t.Context(), Decide(b.line(), verbAmend, []string{"w", "--name", "due"}).Row); err != nil {
			t.Fatal(err)
		}
		calls := [][]string{{"register", "w", "alpha", "--backend", "tmux"}}
		if given != "" {
			calls = append(calls, []string{"amend", "w", "--name", given})
		}
		for _, args := range calls {
			if rc := b.shim.child(t.Context(), FleetState, args, &b.out, &b.errs); rc != 0 {
				t.Fatalf("exit %d: %s", rc, b.errs.String())
			}
		}
		b.sync()
		if r, w := b.line(), b.worker("w"); r.Name != want || w.Name != want {
			t.Errorf("with %q in the line, it names %q and the row %q, want %q", given, r.Name, w.Name, want)
		}
	}
}

// REQ-F1.5: a worker whose line cannot be read is named, so nothing is judged
// of it.
func TestALineThatCannotBeReadIsNamed(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha")
	b.want(0, "register", "v", "alpha")
	f, err := os.OpenFile(filepath.Join(b.home, "registry"), os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := f.WriteString("1\tw\talpha\ttorn\n"); err != nil {
		t.Fatal(err)
	}
	if err := f.Close(); err != nil {
		t.Fatal(err)
	}
	b.sync("w")
}

// REQ-H1.3: the kill switch gives every call back to the shell body, and no
// longer than it is thrown.
func TestTheKillSwitchGivesTheCallsBack(t *testing.T) {
	b := newBooth(t)
	b.turnOn()
	b.want(0, "register", "w", "alpha")
	decides := func(want bool, when string) {
		t.Helper()
		mech, err := b.shim.Switch(b.st)
		if err != nil {
			t.Fatal(err)
		}
		if got, err := Deciding(t.Context(), b.st, mech); err != nil || got != want {
			t.Errorf("%s the session path decides: %t, %v", when, got, err)
		}
	}
	decides(true, "with its switch on")
	b.throwKillSwitch()
	decides(false, "with the kill switch thrown")
	b.want(0, "retire", "w", "alpha")
	if !b.line().Closed {
		t.Error("the shell body did not retire the worker")
	}
}

// REQ-F1.5: a registry row has a pid and no start time, so a pid that is gone
// is a worker that exited, and one that may have been taken since is unclear.
func TestARowsProcessIsReadByWhenItWasWritten(t *testing.T) {
	b := newBooth(t)
	s := start(t, t.TempDir(), "", alone)
	d := &desk{Shim: b.shim}
	in, err := proc.System{}.Read(s.pids[0])
	if err != nil {
		t.Fatal(err)
	}
	for name, at := range map[string]time.Time{"older than its row": in.Started.Add(time.Minute), "named by a row being written": {}} {
		if p, err := d.recorded("w", s.pids[0], at); err != nil || p == nil || p.ID != s.ids[0] {
			t.Errorf("a process %s is %+v, %v", name, p, err)
		}
	}
	// It may be another process, or the worker after the clock was set forward.
	if p, err := d.recorded("w", s.pids[0], in.Started.Add(-time.Hour)); err != nil || p != nil {
		t.Errorf("a process younger than its row is %+v, %v", p, err)
	}
	marked := start(t, t.TempDir(), "w", alone)
	if p, err := d.recorded("w", marked.pids[0], in.Started.Add(-time.Hour)); err != nil || p == nil || p.ID != marked.ids[0] {
		t.Errorf("the worker's own, by its handle, is %+v, %v", p, err)
	}
	s.exit(t)
	if err := s.cmd.Wait(); err == nil {
		t.Fatal("the killed process ended well")
	}
	p, err := d.recorded("w", s.pids[0], in.Started.Add(time.Minute))
	if err != nil || p == nil || proc.Check(proc.System{}, p.ID) != proc.Exited {
		t.Errorf("a process that is gone is %+v, %v", p, err)
	}
	if other, err := d.recorded("v", s.pids[0], in.Started.Add(time.Minute)); err != nil || other.ID == p.ID {
		t.Errorf("two workers share the record of one gone pid: %+v, %v", other, err)
	}
}

// The lock verbs answer as the body does with the switch off, and with it on
// the hold is a lease as well, which goes when the lock does.
func TestTheLockVerbs(t *testing.T) {
	for _, live := range []bool{false, true} {
		t.Run(fmt.Sprintf("live %t", live), func(t *testing.T) {
			b := newBooth(t)
			if live {
				b.turnOn()
			}
			s := start(t, t.TempDir(), "", alone)
			pid := strconv.Itoa(s.pids[0])
			path := filepath.Join(b.home, ".fleet.lock")
			lease := func() string {
				t.Helper()
				l, err := b.st.Lease(t.Context(), path)
				if err != nil {
					t.Fatal(err)
				}
				if l == nil {
					return ""
				}
				return l.Token
			}
			b.want(0, "lock", "--owner-pid", pid)
			token := strings.TrimSpace(b.out.String())
			if got := lease(); token == "" || (live && got != token) || (!live && got != "") {
				t.Errorf("the token is %q and the lease %q", token, got)
			}
			b.want(1, "lock", "--owner-pid", pid)
			b.want(1, "unlock", "other-token")
			b.want(0, "unlock", token)
			if holderOf(path) != "" || lease() != "" {
				t.Errorf("given back, the link is %q and the lease %q", holderOf(path), lease())
			}
			b.want(0, "lock")
			b.want(1, "lock")
			b.want(0, "unlock")
			// A lock another road cleared leaves no lease that blocks it.
			b.want(0, "lock")
			if err := os.Remove(path); err != nil {
				t.Fatal(err)
			}
			b.want(0, "lock", "--owner-pid", pid)
			b.want(0, "unlock")
			if got := lease(); got != "" {
				t.Errorf("a lease is left: %q", got)
			}
			if _, differ := b.tally(); differ != 0 {
				t.Errorf("%d lock calls differ", differ)
			}

			if rc := b.run(OrchestrateLock, "acquire", b.spec, "--owner-pid", pid); rc != 0 {
				t.Fatalf("acquire: exit %d: %s", rc, b.errs.String())
			}
			if rc := b.run(OrchestrateLock, "acquire", b.spec); rc != 1 {
				t.Errorf("a held spec lock was taken: exit %d", rc)
			}
			if rc := b.run(OrchestrateLock, "release", b.spec, "--owner-pid", pid); rc != 0 {
				t.Errorf("release: exit %d: %s", rc, b.errs.String())
			}
			if l, err := b.st.Lease(t.Context(), filepath.Join(b.spec, ".orchestrate.lock")); err != nil || l != nil {
				t.Errorf("the spec's lease is %+v, %v", l, err)
			}
		})
	}
}

// What the lease rules say of a lock is compared, except where the lock moved
// during the call.
func TestALockCallIsCompared(t *testing.T) {
	for name, c := range map[string]struct {
		want, rc      int
		taking        bool
		before, after string
		differs       string
	}{
		"taken":                           {taking: true, after: "a"},
		"held":                            {want: 1, rc: 1, taking: true, before: "a", after: "a"},
		"given back in between":           {want: 1, rc: 0, taking: true, before: "a", after: "b"},
		"taken by another in between":     {want: 0, rc: 1, taking: true, after: "b"},
		"refused though free":             {want: 0, rc: 1, taking: true, differs: FieldExit},
		"taken with no link":              {taking: true, differs: FieldState},
		"given back and still there":      {before: "a", after: "a", differs: FieldState},
		"not given back, though its own":  {rc: 1, before: "a", after: "a", differs: FieldExit},
		"given back, then another's hold": {before: "a", after: "b"},
	} {
		if got := lockDiffers(c.want, c.rc, c.taking, c.before, c.after); got != c.differs {
			t.Errorf("%s: %q, want %q", name, got, c.differs)
		}
	}
}
