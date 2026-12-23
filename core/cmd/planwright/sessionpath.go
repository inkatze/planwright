package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/sessions"
	"github.com/inkatze/planwright/core/internal/store"
)

const (
	sessionsUsage = "usage: planwright sessions turn [--store <dir>] [--root <dir>]" +
		" | sessions record --program <name> --kind runner|loop --name <name> --pid <pid> [--store <dir>] [--root <dir>]" +
		" | sessions move --program <name> [--store <dir>] [--root <dir>]" +
		" | sessions rebuild --from <dir> [--store <dir>] [--root <dir>]"
	doctorProcessesUsage = "usage: planwright doctor processes [--store <dir>] [--root <dir>]"

	// turnLimit bounds one turn, and is how long after it was taken a turn
	// that never ended is taken again.
	turnLimit = 10 * time.Minute
	// pathScriptLimit bounds each script of the install a turn runs, and
	// remoteLimit each question a turn asks of a git remote.
	pathScriptLimit = 30 * time.Second
	remoteLimit     = 30 * time.Second
	// endGrace is how long a process has to end once told to.
	endGrace = 10 * time.Second
	// exitStuck says a process could not be ended.
	exitStuck = 3
)

// startTurn is a seam a test stands in for.
var startTurn = detachTurn

// detachTurn starts a turn that outlives the call, in a process group of its
// own that carries no mark of the calling session.
func detachTurn(root, dir string) error {
	exe, err := executablePath()
	if err != nil {
		return err
	}
	said, err := os.OpenFile(filepath.Join(dir, "turn.log"), os.O_CREATE|os.O_WRONLY|os.O_TRUNC|os.O_APPEND, 0o600) //nolint:gosec // G304: the store's own directory
	if err != nil {
		return err
	}
	defer func() { _ = said.Close() }()
	c := exec.Command(exe, "sessions", "turn", "--root", root, "--store", dir) //nolint:gosec,noctx // G204: this very executable; it outlives the call, so no context of the call's may end it
	c.Dir, c.Stdout, c.Stderr = "/", said, said
	c.Env = slices.DeleteFunc(os.Environ(), func(v string) bool { return strings.HasPrefix(v, sessions.HandleVar+"=") })
	c.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := c.Start(); err != nil {
		return err
	}
	return c.Process.Release()
}

// afterAnswer starts the core's turn from a session's call when it is due and
// the kill switch is not thrown. The turn itself asks whether the session path
// decides, and in its trial only logs. It acts on every program and answers to
// none, so nothing of it reaches the session that set it off.
func afterAnswer(ctx context.Context, s *store.Store, root, dir string) error {
	thrown, err := s.KillSwitchThrown(ctx)
	if err != nil || thrown {
		return err
	}
	due, err := s.ClaimTurn(ctx, turnLimit)
	if err != nil || !due {
		return err
	}
	return startTurn(root, dir)
}

func sessionsLive(ctx context.Context, s *store.Store, root string) (bool, error) {
	m, err := hookSwitches(root, s, nil)
	if err != nil {
		return false, err
	}
	return sessions.Deciding(ctx, s, m)
}

func sessionsCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	flags := flag.NewFlagSet("sessions", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	var p store.Process
	flags.StringVar(&p.Program, "program", "", "the program")
	flags.StringVar(&p.Kind, "kind", "", "what kind of process it is")
	flags.StringVar(&p.Name, "name", "", "the process's name in its program")
	flags.IntVar(&p.PID, "pid", 0, "its pid")
	from := flags.String("from", "", "the store directory whose exports and log are read")
	usage := func() int {
		fmt.Fprintln(errw, sessionsUsage)
		return exitUsage
	}
	if len(args) == 0 || flags.Parse(args[1:]) != nil || flags.NArg() > 0 {
		return usage()
	}
	verb, given := args[0], map[string]bool{}
	flags.Visit(func(f *flag.Flag) { given[f.Name] = f.Name != "root" && f.Name != "store" })
	want := map[string][]string{"turn": {}, "record": {"program", "kind", "name", "pid"}, "move": {"program"}, "rebuild": {"from"}}
	names, known := want[verb]
	for name, own := range given {
		known = known && (!own || slices.Contains(names, name))
	}
	for _, name := range names {
		known = known && given[name]
	}
	if !known {
		return usage()
	}
	fail := func(err error) int {
		fmt.Fprintf(errw, "planwright: sessions %s: %v\n", verb, err)
		return exitFailed
	}
	if *root == "" {
		return fail(errNoRoot)
	}
	s, at, err := openSessions(ctx, clk, *dir)
	if err != nil {
		return fail(err)
	}
	defer func() { _ = s.Close() }()
	switch verb {
	case "turn":
		bounded, stop := clock.Within(ctx, clk, turnLimit)
		defer stop()
		err = takeTurn(bounded, clk, s, *root, at)
	case "record":
		p.Root = *root
		err = loopsOf(clk, s).Record(ctx, p)
	case "rebuild":
		err = rebuildOf(clk, s, *root, *from).Run(ctx)
	case "move":
		var stuck bool
		if stuck, err = moveLoops(ctx, clk, s, p.Program, *root, out); stuck {
			_ = fail(errors.Join(errors.New("a process of another install could not be ended"), err))
			return exitStuck
		}
	}
	if err != nil {
		return fail(err)
	}
	return exitOK
}

// openSessions opens the store given, or the installed executable's own, and
// says where it is.
func openSessions(ctx context.Context, clk clock.Clock, dir string) (*store.Store, string, error) {
	if dir == "" {
		var err error
		if dir, err = storeDir(); err != nil {
			return nil, "", err
		}
	}
	s, err := store.Open(ctx, store.Options{Dir: dir, BusyTimeout: storeBusyTimeout, Snapshots: storeSnapshots, Clock: clk})
	return s, dir, err
}

func loopsOf(clk clock.Clock, s *store.Store) *sessions.Loops {
	return &sessions.Loops{Store: s, Host: proc.System{}, Ender: enderOf(clk, s)}
}

func enderOf(clk clock.Clock, s *store.Store) *sessions.Ender {
	return &sessions.Ender{Host: proc.System{}, Clock: clk, Grace: endGrace, Kept: sessions.Kept(s)}
}

// moveLoops ends a program's processes of other installs, once the session
// path decides, and prints each: what became of it, its kind, name and pid.
func moveLoops(ctx context.Context, clk clock.Clock, s *store.Store, program, root string, out io.Writer) (stuck bool, err error) {
	live, err := sessionsLive(ctx, s, root)
	if err != nil || !live {
		return false, err
	}
	moved, err := loopsOf(clk, s).Move(ctx, program, root)
	for _, p := range moved {
		fmt.Fprintf(out, "%s\t%s\t%s\t%d\n", p.State, p.Kind, p.Name, p.PID)
		stuck = stuck || p.State == store.ProcessStuck
	}
	return stuck, err
}

// takeTurn makes the core's turn: every program's timers due, the pushes they
// owe the operator, a look for processes of another install, and the
// collection of dead work when its interval is up. With the session path in
// its trial it makes the collection alone, which then only logs. A setting of
// the collection's that cannot be read holds up nothing else.
func takeTurn(ctx context.Context, clk clock.Clock, s *store.Store, root, dir string) error {
	live, err := sessionsLive(ctx, s, root)
	if err != nil {
		return err
	}
	set, unset, err := readTurnSettings(ctx, root)
	if err != nil {
		return err
	}
	errs := []error{unset}
	if live {
		pushes, err := s.Escalate(ctx, set.routing)
		errs = append(errs, err)
		for _, p := range pushes {
			if err := notifyOperator(ctx, clk, root, p); err != nil {
				errs = append(errs, err, s.PushFailed(context.WithoutCancel(ctx), p.Item.ID))
			}
		}
		installed, err := pathScript(ctx, clk, root, "resolve-installed-roots.sh", "--fresh", root)
		if err == nil && !filepath.IsAbs(installed) {
			err = fmt.Errorf("the installed root reads as %q", installed)
		}
		if err == nil {
			err = loopsOf(clk, s).Strays(ctx, installed)
		}
		errs = append(errs, err)
	}
	next := turnLimit
	if unset == nil {
		next = set.interval
		errs = append(errs, collectorOf(clk, s, set, live, root, dir).Pass(ctx))
	}
	// A trial's turn leaves the next one where the claim put it: the timers it
	// passes over would otherwise make one due at once, again and again.
	if live {
		errs = append(errs, s.NextTurn(ctx, set.routing, next))
	}
	return errors.Join(errs...)
}

func collectorOf(clk clock.Clock, s *store.Store, set turnSettings, live bool, root, dir string) *sessions.Collector {
	shim := registryOf(clk, root)
	return &sessions.Collector{
		Store: s, Host: proc.System{}, Clock: clk, Ender: enderOf(clk, s), Live: live, Routing: set.routing,
		Trees:    treesOf(clk),
		Interval: set.interval, RaiseAfter: set.raiseAfter, Idle: set.idle,
		Sync: func(ctx context.Context, only ...string) ([]string, error) { return shim.Sync(ctx, s, live, only...) },
		Home: func(ctx context.Context, program string) (string, error) {
			return programHome(ctx, clk, root, dir, program)
		},
		Close: func(ctx context.Context, id string) error { return shim.Export(ctx, s, id) },
	}
}

// rebuildOf fills an empty store from the store directory at from and what the
// host still has. Its rows are shadow rows, as a new store's switches are off.
func rebuildOf(clk clock.Clock, s *store.Store, root, from string) *sessions.Rebuild {
	shim := registryOf(clk, root)
	return &sessions.Rebuild{
		Store: s, From: from, Trees: treesOf(clk), Host: forgeHost, Pulls: forge.NewGH(gh).PullsFor,
		Sync: func(ctx context.Context, only ...string) ([]string, error) { return shim.Sync(ctx, s, false, only...) },
	}
}

// registryOf reads the worker registry the way the shell bodies at root do.
func registryOf(clk clock.Clock, root string) *sessions.Shim {
	return &sessions.Shim{Host: proc.System{}, Clock: clk, Root: root, Dir: "/", Env: os.Environ(), In: strings.NewReader(""), Out: io.Discard, Err: io.Discard}
}

func treesOf(clk clock.Clock) *sessions.Trees {
	return &sessions.Trees{Host: proc.System{}, Clock: clk, Env: os.Environ(), Limit: remoteLimit}
}

// programHome is the home of a program, or the store's own directory for a
// worker of no configured one.
func programHome(ctx context.Context, clk clock.Clock, root, dir, program string) (string, error) {
	if program == "" {
		return dir, nil
	}
	home, err := pathScript(ctx, clk, root, "mc-program.sh", "get", program, "home")
	if exit, ok := errors.AsType[*exec.ExitError](err); ok && exit.ExitCode() == notConfigured {
		return dir, nil
	}
	if err == nil && !filepath.IsAbs(home) {
		err = fmt.Errorf("the home of %s reads as %q", program, home)
	}
	return home, err
}

// notConfigured is the exit code of mc-program.sh for a program that is not
// configured.
const notConfigured = 3

// turnSettings are the settings a turn runs by.
type turnSettings struct {
	routing        store.Routing
	interval, idle time.Duration
	raiseAfter     int
}

// readTurnSettings reads a turn's settings from the core and adopter layers
// alone: they rule the whole host, so no checkout chooses them. unset is what
// is wrong with the collection's own, err with those every turn needs.
func readTurnSettings(ctx context.Context, root string) (set turnSettings, unset, err error) {
	var errs []error
	word := func(key string) string {
		v, err := knobs.BaseList(ctx, root, key)
		if err == nil && len(v) != 1 {
			err = fmt.Errorf("setting %s is not one value", key)
		}
		if err != nil {
			errs = append(errs, err)
			return ""
		}
		return v[0]
	}
	span := func(key string) time.Duration {
		v := word(key)
		if v == "" {
			return 0
		}
		d, err := knobs.ParseDuration(v)
		if err != nil {
			errs = append(errs, fmt.Errorf("setting %s: %w", key, err))
		}
		return d
	}
	set.routing = store.Routing{Hub: word("mission_control_escalation_hub"), Timer: span("mission_control_escalation_window")}
	if set.routing.Hub == "none" {
		set.routing.Hub = ""
	}
	if err := errors.Join(errs...); err != nil {
		return set, nil, err
	}
	set.interval, set.idle = span("core_collection_interval"), span("core_collection_idle")
	n, bad := strconv.Atoi(word("core_collection_raise_after"))
	if len(errs) == 0 && (bad != nil || n < 1) {
		errs = append(errs, errors.New("setting core_collection_raise_after is not a positive number"))
	}
	set.raiseAfter = n
	return set, errors.Join(errs...), nil
}

// notifyOperator hands a push to the notification seam, under a key that names
// its item; the seam's keys take no colon.
func notifyOperator(ctx context.Context, clk clock.Clock, root string, p store.Push) error {
	sum := sha256.Sum256([]byte(p.Item.ID))
	_, err := pathScript(ctx, clk, root, "fleet-attention.sh", "notify", p.Text, "--key", "inbox-"+hex.EncodeToString(sum[:16]))
	return err
}

// pathScript runs a script of the install at root and gives what it printed.
// It runs from the root directory, whose settings are no checkout's.
func pathScript(ctx context.Context, clk clock.Clock, root, name string, args ...string) (string, error) {
	return pathScriptIn(ctx, clk, "/", root, name, args...)
}

func pathScriptIn(ctx context.Context, clk clock.Clock, dir, root, name string, args ...string) (string, error) {
	ctx, stop := clock.Within(ctx, clk, pathScriptLimit)
	defer stop()
	c := exec.CommandContext(ctx, filepath.Join(root, "scripts", name), args...) //nolint:gosec // G204: a script of the install this executable serves
	c.Dir, c.WaitDelay = dir, time.Second
	c.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	c.Cancel = func() error { return syscall.Kill(-c.Process.Pid, syscall.SIGKILL) }
	var said strings.Builder
	c.Stderr = &said
	printed, err := c.Output()
	if err != nil {
		return "", fmt.Errorf("%s: %w: %s", name, err, oneLine(said.String()))
	}
	return strings.TrimSpace(string(printed)), nil
}

// doctorProcesses prints each configured program's recorded long-lived
// processes: process, the program, kind, name, pid, whether it runs, and the
// root it runs from. A program with none prints "processes", its name and
// "none".
func doctorProcesses(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	flags := flag.NewFlagSet("doctor processes", flag.ContinueOnError)
	flags.SetOutput(errw)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	if flags.Parse(args) != nil || flags.NArg() > 0 {
		fmt.Fprintln(errw, doctorProcessesUsage)
		return exitUsage
	}
	fail := func(err error) int {
		fmt.Fprintln(errw, "planwright: doctor processes:", err)
		return exitFailed
	}
	if *root == "" {
		return fail(errNoRoot)
	}
	listed, err := pathScriptIn(ctx, clk, "", *root, "mc-program.sh", "list")
	if err != nil {
		return fail(err)
	}
	if *dir == "" {
		if *dir, err = storeDir(); err != nil {
			return fail(err)
		}
	}
	if err := store.Present(*dir); err != nil {
		return fail(err)
	}
	s, _, err := openSessions(ctx, clk, *dir)
	if err != nil {
		return fail(err)
	}
	ps, err := sessions.Kept(s)(ctx)
	if err = errors.Join(err, s.Close()); err != nil {
		return fail(err)
	}
	programs := strings.Fields(listed)
	for _, p := range ps {
		programs = append(programs, p.Program)
	}
	slices.Sort(programs)
	for _, program := range slices.Compact(programs) {
		none := true
		for _, p := range ps {
			if p.Program == program {
				none = false
				fmt.Fprintf(out, "process\t%s\t%s\t%s\t%d\t%s\t%s\n", program, p.Kind, p.Name, p.PID, proc.Check(proc.System{}, p.ID), p.Root)
			}
		}
		if none {
			fmt.Fprintf(out, "processes\t%s\tnone\n", program)
		}
	}
	return exitOK
}
