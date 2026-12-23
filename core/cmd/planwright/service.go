package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	corehook "github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/supervisor"
)

// serviceSettings are the settings of service mode, each with its type. They
// rule the whole host, so they come from the core and adopter layers alone.
var serviceSettings = map[string]string{
	"core_delivery_bound":               "duration",
	"core_redelivery_interval":          "duration",
	"core_service_duty_interval":        "duration",
	"core_service_update_interval":      "duration",
	"core_snapshot_interval":            "duration",
	"core_decision_log_max_age":         "duration",
	"core_prompts_max_age":              "duration",
	"core_events_max_age":               "duration",
	"core_retention_max_rows":           "posint",
	"mission_control_escalation_window": "duration",
	"mission_control_escalation_hub":    "name",
}

const (
	// noHub is the escalation hub setting's word for none.
	noHub = "none"
	// askLimit is the most a hook, or the doctor, waits on the daemon.
	askLimit = time.Second
	// seamLimit bounds one call on a script of the install, and verifyLimit
	// each run of a new install's executable, the first of which may fetch it.
	seamLimit   = 30 * time.Second
	verifyLimit = 10 * time.Minute
	// classLate and classCancelled are the engine's own words for a decision
	// it did not reach, named here because a change to its package, even a
	// new name in it, restarts its trial.
	classLate, classCancelled = "time-limit", "cancelled"
	// workerGrace is how long a worker has to end once told to.
	workerGrace = 10 * time.Second
)

// Seams a test stands in for: the exec a daemon moves by, the control group
// scopes the host gives workers, and leaving the directory it started in.
var (
	execInto   = syscall.Exec
	hostScopes = workerScopes
	leaveDir   = func() error { return os.Chdir("/") }
)

// readService reads service mode's settings for the store at dir.
func readService(ctx context.Context, clk clock.Clock, root, dir string) (service.Settings, error) {
	bounded, stop := clock.Within(ctx, clk, settingsLimit)
	defer stop()
	got, err := knobs.Snapshot(bounded, clk, knobs.SnapshotOptions{
		Root: root, Dir: filepath.Join(dir, "settings-service"), TTL: settingsLifetime, Keys: serviceSettings, Base: true,
	})
	if err != nil {
		return service.Settings{}, err
	}
	var errs []error
	span := func(key string) time.Duration {
		d, err := knobs.ParseDuration(got[key])
		errs = append(errs, err)
		return d
	}
	rows, err := strconv.Atoi(got["core_retention_max_rows"])
	errs = append(errs, err)
	hub := got["mission_control_escalation_hub"]
	if hub == noHub {
		hub = ""
	}
	events := store.Limit{MaxAge: span("core_events_max_age"), MaxRows: rows}
	set := service.Settings{
		Bound:    span("core_delivery_bound"),
		Duty:     span("core_service_duty_interval"),
		Update:   span("core_service_update_interval"),
		Snapshot: span("core_snapshot_interval"),
		Routing:  store.Routing{Hub: hub, Timer: span("mission_control_escalation_window"), Redeliver: span("core_redelivery_interval")},
		Retention: map[string]store.Limit{
			"decisions":   {MaxAge: span("core_decision_log_max_age"), MaxRows: rows},
			"prompts":     {MaxAge: span("core_prompts_max_age"), MaxRows: rows},
			"inbox_items": {MaxAge: span("core_prompts_max_age"), MaxRows: rows},
			"events":      events,
			"event_drops": events,
			"collections": events,
		},
	}
	return set, errors.Join(errs...)
}

// installScript runs a program of an install from the root directory, where
// no checkout's settings apply, in a process group a cancel ends whole, and
// gives what it wrote on standard output.
func installScript(ctx context.Context, clk clock.Clock, limit time.Duration, env []string, name string, args ...string) (string, error) {
	ctx, stop := clock.Within(ctx, clk, limit)
	defer stop()
	cmd := exec.CommandContext(ctx, name, args...) //nolint:gosec // G204: a program of the planwright install the caller runs from.
	cmd.Dir, cmd.Env = "/", env
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	cmd.WaitDelay = time.Second
	var out, errw strings.Builder
	cmd.Stdout, cmd.Stderr = &out, &errw
	if err := cmd.Run(); err != nil {
		return "", fmt.Errorf("%s: %w: %s", filepath.Base(name), err, oneLine(errw.String()))
	}
	return strings.TrimSpace(out.String()), nil
}

// without is the environment less the variables named.
func without(names ...string) []string {
	return slices.DeleteFunc(os.Environ(), func(v string) bool {
		name, _, _ := strings.Cut(v, "=")
		return slices.Contains(names, name)
	})
}

// seamEnv is the environment the notification seam runs in: the install at
// root and the plugin data the core's home sits in, whichever session or
// daemon calls it. No planwright or Claude variable of the caller's chooses the
// defaults, the overlay, how strictly it is read, the Claude directory or the
// fleet state.
func seamEnv(root, home string) []string {
	env := append(without("PLANWRIGHT_ROOT", "CLAUDE_PLUGIN_ROOT", "CLAUDE_PLUGIN_DATA", "CLAUDE_PROJECT_DIR",
		"PLANWRIGHT_REPO_ROOT", "PLANWRIGHT_REPO_ROOT_CHECKED", "PLANWRIGHT_LOCAL_CONFIG",
		"PLANWRIGHT_CONFIG_DEFAULTS", "PLANWRIGHT_ADOPTER_OVERLAY", "PLANWRIGHT_CONFIG_STRICT_OVERLAYS", "CLAUDE_DIR",
		"PLANWRIGHT_FLEET_STATE_DIR"),
		"PLANWRIGHT_ROOT="+root, "CLAUDE_PLUGIN_ROOT="+root)
	if filepath.Base(home) == "core" {
		env = append(env, "CLAUDE_PLUGIN_DATA="+filepath.Dir(home))
	}
	return env
}

// notifier is the notification seam of the install at root.
func notifier(clk clock.Clock, root, home string) service.Notify {
	return func(ctx context.Context, key, text string) error {
		_, err := installScript(ctx, clk, seamLimit, seamEnv(root, home),
			"/bin/sh", filepath.Join(root, "scripts", "fleet-attention.sh"), "notify", text, "--key", key)
		return err
	}
}

// installedNow is the install new sessions start on, as Claude Code's own
// record names it for a daemon running from root.
func installedNow(ctx context.Context, clk clock.Clock, root string) (service.Install, error) {
	env := without("CLAUDE_PROJECT_DIR", "CLAUDE_DIR")
	if i := strings.LastIndex(root, "/plugins/cache/"); i > 0 {
		env = append(env, "CLAUDE_DIR="+root[:i])
	}
	at, err := installScript(ctx, clk, seamLimit, env, "/bin/sh", filepath.Join(root, "scripts", "resolve-installed-roots.sh"), "--fresh", root)
	if err != nil {
		return service.Install{}, err
	}
	if !filepath.IsAbs(at) {
		return service.Install{}, fmt.Errorf("the installed root reads as %q", at)
	}
	at = landed(at)
	if at == root && version == "dev" {
		// A development build runs its own checkout, whose manifest names
		// the last release.
		return service.Install{Root: at, Version: version}, nil
	}
	v, err := manifestVersion(at)
	return service.Install{Root: at, Version: v}, err
}

func manifestVersion(root string) (string, error) {
	b, err := os.ReadFile(filepath.Join(root, ".claude-plugin", "plugin.json")) //nolint:gosec // G304: the manifest of an installed root.
	if errors.Is(err, os.ErrNotExist) {
		b, err = os.ReadFile(filepath.Join(root, "plugin.json")) //nolint:gosec // G304: as above, where a writer-mode install keeps it.
	}
	if err != nil {
		return "", err
	}
	var m struct {
		Version string `json:"version"`
	}
	if err := json.Unmarshal(b, &m); err != nil || m.Version == "" {
		return "", fmt.Errorf("the manifest under %s names no version", root)
	}
	return m.Version, nil
}

func launcherOf(root string) string { return filepath.Join(root, "libexec", "planwright") }

// verifyInstall proves that the install's launcher finds its executable, of
// that version, verified and running, and that it could serve the store: given,
// or the executable's own when empty.
func verifyInstall(ctx context.Context, clk clock.Clock, at service.Install, given string) error {
	env := without(service.RootVars...)
	got, err := installScript(ctx, clk, verifyLimit, env, launcherOf(at.Root), "--version")
	if err != nil {
		return err
	}
	if got != "planwright "+at.Version {
		return fmt.Errorf("the executable of %s says it is %q, not planwright %s", at.Root, got, at.Version)
	}
	args := []string{"service", "check"}
	if given != "" {
		args = append(args, "--store", given)
	}
	if _, err = installScript(ctx, clk, verifyLimit, env, launcherOf(at.Root), args...); err != nil {
		return fmt.Errorf("planwright %s cannot serve this host's store: %w", at.Version, err)
	}
	return nil
}

// workerScopes is the user's service manager as it holds workers in control
// group scopes, or why this host has none.
func workerScopes(clk clock.Clock) (func(string) supervisor.Scope, error) {
	if runtime.GOOS != "linux" {
		return nil, errors.New("this host has no control groups, so a worker is ended by its process group")
	}
	start, err := exec.LookPath("systemd-run")
	if err != nil {
		return nil, err
	}
	control, err := exec.LookPath("systemctl")
	if err != nil {
		return nil, err
	}
	s := service.Systemd{Clock: clk, Run: start, Control: control}
	if err := s.Answers(); err != nil {
		return nil, err
	}
	return s.Scope, nil
}

// decider is the hook that decides with routine within b, and no more: what
// it answers and logs is the caller's to add.
func decider(ctx context.Context, b budget, s *store.Store, routine *policy.Policy) *corehook.Hook {
	e := engine.New(engine.FloorTier(floor.New()), engine.ParserTier(routine, floor.New()))
	return &corehook.Hook{
		Store: s, Verbs: e.Verbs(), Getenv: os.Getenv, Resolve: landing,
		Decide: func(row *call.Session, c call.Call) engine.Decision {
			return e.DecideWithin(ctx, b.clk, b.left(), row, c)
		},
	}
}

// judge decides a payload as the hook run from root does, and writes nothing.
func (p place) judge(clk clock.Clock, s *store.Store, root string) func(context.Context, []byte) (service.Decision, error) {
	return func(ctx context.Context, payload []byte) (service.Decision, error) {
		// A policy that does not load leaves the last one kept in force, for
		// the hook as for the daemon.
		routine, _ := policy.Load(ctx, floor.New(), s, root, policy.File(root, filepath.Dir(p.dir)))
		b := budget{clk: clk, end: clk.Now().Add(p.limit)}
		return decisionOf(decider(ctx, b, s, routine).Judge(ctx, payload), root, routine.Digest), nil
	}
}

// decisionOf is a logged decision as the two modes compare it. One the time
// limit cut short says how loaded the host was, not what the engine decides,
// so it names no check and is compared with nothing.
func decisionOf(e store.DecisionEntry, root, rules string) service.Decision {
	d := service.Decision{Session: e.Session, Outcome: engine.Outcome(e.Outcome), Tier: engine.TierName(e.Tier), Class: e.Class, Digest: e.Digest}
	cut := d.Tier == engine.TierAsk && (d.Class == classLate || d.Class == classCancelled)
	if rules != "" && !cut {
		d.Check = strings.Join([]string{version, revision(), engine.Code, service.Code, rules, landed(root)}, " ")
	}
	return d
}

// serviceLive reports whether service mode's switch is on and was turned for
// this executable's service mode.
func serviceLive(ctx context.Context, m *liveswitch.Mechanism) (bool, error) {
	if current, err := m.Current(ctx, service.Slice.Name, ""); err != nil || !current {
		return false, err
	}
	return m.Live(ctx, service.Slice.Name, ""), nil
}

// afterCall is what a hook does for service mode once its call is answered.
// Live, it records the root the session runs from and, with no live daemon
// serving, takes the inbox's turn itself. Otherwise it compares its decision
// with the daemon's, when one serves, for the trial; with neither it does
// nothing. note takes what went wrong, which never fails the hook.
type afterCall struct {
	b     budget
	p     place
	root  string
	s     *store.Store
	m     *liveswitch.Mechanism
	rules string
	input []byte
	note  func(error)
}

func (a afterCall) run(ctx context.Context, e store.DecisionEntry) {
	left := a.b.left()
	if left <= 0 {
		return
	}
	ctx, stop := clock.Within(ctx, a.b.clk, left)
	defer stop()
	live, err := serviceLive(ctx, a.m)
	switch {
	case err != nil:
		a.note(err)
	case live:
		a.note(a.s.SeenRoot(ctx, e.Session, landed(a.root)))
		if !a.served(ctx, min(left, askLimit)) {
			a.note(a.direct(ctx))
		}
	default:
		a.note(a.compare(ctx, e, min(left, askLimit)))
	}
}

// served reports whether a daemon carries the inbox. One that runs an older
// service mode, for which the switch is off, does not.
func (a afterCall) served(ctx context.Context, limit time.Duration) bool {
	res, err := service.Ask(ctx, a.b.clk, a.p.dir, limit, service.Request{Op: service.OpStatus})
	if err != nil && !errors.Is(err, service.ErrNoDaemon) {
		a.note(err)
	}
	return err == nil && res.Status != nil && res.Status.Live
}

func (a afterCall) direct(ctx context.Context) error {
	set, err := readService(ctx, a.b.clk, a.root, a.p.dir)
	if err != nil {
		return err
	}
	if err := service.Pass(ctx, a.s, set.Routing, nil); err != nil {
		return err
	}
	return service.Push(ctx, a.s, set.Routing, notifier(a.b.clk, a.root, filepath.Dir(a.p.dir)))
}

func (a afterCall) compare(ctx context.Context, e store.DecisionEntry, limit time.Duration) error {
	mine := decisionOf(e, a.root, a.rules)
	if mine.Check == "" {
		return nil
	}
	res, err := service.Ask(ctx, a.b.clk, a.p.dir, limit, service.Request{Op: service.OpHook, Hook: a.input})
	if errors.Is(err, service.ErrNoDaemon) {
		return nil
	}
	if err != nil {
		return err
	}
	if res.Decision == nil {
		return errors.New("the daemon answered with no decision")
	}
	differs, ok := service.Compare(mine, *res.Decision)
	if !ok {
		return nil
	}
	kind := e.Kind
	if !call.KnownType(kind) {
		kind = ""
	}
	if err := a.m.Rebase(ctx, service.Slice.Name, ""); err != nil {
		return err
	}
	return a.m.Observe(ctx, service.Slice.Name, liveswitch.Observation{SessionType: kind, Differs: differs})
}

const serviceUsage = "usage: planwright service run|check [--store <dir>] [--root <dir>]"

// serviceCmd runs the per-user daemon in the foreground, for the service
// manager the operator set up to keep, and refuses with exitOff on a host the
// operator has not enabled service mode on. Its check, which a daemon runs
// before it moves to an install, says whether this one could serve the store,
// and migrates nothing.
func serviceCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	flags := flag.NewFlagSet("service", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	taken := flags.String("handover", "", "the handover a daemon left for this process to go on from")
	if len(args) == 0 || (args[0] != "run" && args[0] != "check") || flags.Parse(args[1:]) != nil || flags.NArg() > 0 {
		fmt.Fprintln(errw, serviceUsage)
		return exitUsage
	}
	if args[0] == "check" {
		if err := checkService(ctx, clk, *root, *dir); err != nil {
			sayService(errw, "", err)
			return exitFailed
		}
		fmt.Fprintln(out, "fits")
		return exitOK
	}
	rc := exitFailed
	var err error
	// A signal is how a service manager stops the daemon, so one is no
	// failure.
	interrupted(ctx, func(c context.Context) {
		rc, err = serve(c, clk, *root, *dir, *taken, out, errw)
	})
	if err != nil {
		sayService(errw, "", err)
	}
	return rc
}

func checkService(ctx context.Context, clk clock.Clock, root, dir string) error {
	if dir == "" {
		var err error
		if dir, err = installedStore(); err != nil {
			return err
		}
	}
	// Before the settings, whose snapshot is written beside the store.
	if err := store.Present(dir); err != nil {
		return err
	}
	root = landed(root)
	p, err := readPlace(ctx, clk, root, dir)
	if err != nil {
		return err
	}
	if err := store.Fits(ctx, p.dir, p.busy); err != nil {
		return err
	}
	_, err = readService(ctx, clk, root, p.dir)
	return err
}

func sayService(errw io.Writer, what string, err error) {
	fmt.Fprintln(errw, "planwright: service:", what+oneLine(err.Error()))
}

// linkAllowed points the unit's link at root while the operator's yes stands,
// read again because it may have been withdrawn since the daemon started. One
// withdrawn just after is found at the daemon's next turn, and the link dropped.
func linkAllowed(ctx context.Context, s *store.Store, home, root string) error {
	yes, err := s.Capability(ctx, store.CapabilityService)
	if err != nil || !yes.Enabled {
		return err
	}
	return pointCurrent(home, root)
}

// dropUnallowed takes the unit's link away while no yes stands, read again
// because ending the workers takes time, in which the operator may have given a
// new one. A yes that cannot be read leaves the link: the next daemon to find
// none takes it away.
func dropUnallowed(ctx context.Context, s *store.Store, home string) error {
	yes, err := s.Capability(context.WithoutCancel(ctx), store.CapabilityService)
	if err != nil || yes.Enabled {
		return err
	}
	return dropCurrent(home)
}

const takingOver = "taking over the running workers: "

// takenOver are the workers of the handover left for this process, kept from
// the scripts it runs before it adopts them.
func takenOver(dir, nonce string, errw io.Writer) []service.Handover {
	if nonce == "" {
		return nil
	}
	workers, err := takeHandover(dir, nonce)
	if err != nil {
		sayService(errw, takingOver, err)
	}
	for _, w := range workers {
		syscall.CloseOnExec(w.In)
		syscall.CloseOnExec(w.Out)
	}
	return workers
}

func serve(ctx context.Context, clk clock.Clock, root, dir, taken string, out, errw io.Writer) (rc int, err error) {
	for _, p := range []*string{&root, &dir} {
		if *p != "" {
			if *p, err = filepath.Abs(*p); err != nil {
				return exitFailed, err
			}
		}
	}
	given := dir
	if dir == "" {
		if dir, err = installedStore(); err != nil {
			return exitFailed, err
		}
	}
	// Taken before anything can fail: a worker no daemon adopts is ended, not
	// left to run with no one reading it.
	workers := takenOver(dir, taken, errw)
	defer func() {
		if len(workers) > 0 {
			scope, _ := hostScopes(clk)
			err = errors.Join(err, service.Abandon(workers, workerGrace, clk, scope))
		}
	}()
	if root == "" {
		return exitFailed, errNoRoot
	}
	if err := leaveDir(); err != nil {
		return exitFailed, err
	}
	if err := store.Present(dir); err != nil {
		return exitFailed, err
	}
	root = landed(root)
	p, err := readPlace(ctx, clk, root, dir)
	if err != nil {
		return exitFailed, err
	}
	s, err := p.open(ctx, clk)
	if err != nil {
		return exitFailed, err
	}
	defer func() { err = errors.Join(err, s.Close()) }()
	yes, err := s.Capability(ctx, store.CapabilityService)
	if err != nil {
		return exitFailed, err
	}
	home := filepath.Dir(p.dir)
	if !yes.Enabled && len(workers) == 0 {
		return exitOff, errors.Join(errors.New("service mode is not enabled on this host; the operator enables it with planwright host enable service"), dropUnallowed(ctx, s, home))
	}
	d, err := newDaemon(clk, p, s, root, given, errw)
	if err != nil {
		return exitFailed, err
	}
	adopting := workers
	workers = nil
	if err := d.Adopt(ctx, adopting); err != nil {
		sayService(errw, takingOver, err)
	}
	if !yes.Enabled {
		return exitOff, errors.Join(errors.New("service mode was disabled on this host, so the daemon stopped"), d.StopWorkers(ctx), dropUnallowed(ctx, s, home))
	}
	for {
		ln, err := service.Listen(ctx, p.dir)
		if err != nil {
			return exitFailed, errors.Join(err, d.StopWorkers(ctx))
		}
		if err := linkAllowed(ctx, s, home, root); err != nil {
			sayService(errw, "", err)
		}
		fmt.Fprintf(out, "serving\t%s\t%s\n", version, root)
		why, to, err := d.Run(ctx, ln)
		if err != nil || why != service.Moved {
			return finish(ctx, d, s, home, why, err)
		}
		// Only a move that failed comes back, and the daemon goes on as it
		// was.
		if err := moveTo(ctx, d, p.dir, given, to); ctx.Err() == nil {
			d.Stayed(err)
		}
	}
}

// finish ends the workers of a daemon that does not move, and gives its exit.
// A link that cannot be taken away is told and changes no exit: the unit keeps
// a daemon that ended for want of a yes from starting again by its exitOff.
func finish(ctx context.Context, d *service.Daemon, s *store.Store, home string, why service.End, err error) (int, error) {
	err = errors.Join(err, d.StopWorkers(ctx))
	var left error
	if why == service.Disallowed {
		left = dropUnallowed(ctx, s, home)
	}
	switch {
	case err != nil:
		return exitFailed, errors.Join(err, left)
	case why == service.Disallowed:
		return exitOff, errors.Join(errors.New("service mode was disabled on this host, so the daemon stopped"), left)
	}
	return exitOK, nil
}

// newDaemon wires a daemon to the store, the install at root and this host.
// given is the store's directory as the daemon was told it, if it was.
func newDaemon(clk clock.Clock, p place, s *store.Store, root, given string, errw io.Writer) (*service.Daemon, error) {
	m, err := hookSwitches(root, s, nil)
	if err != nil {
		return nil, err
	}
	log := func(line string) { fmt.Fprintln(errw, "planwright: service:", oneLine(line)) }
	scope, err := hostScopes(clk)
	if err != nil {
		log("workers get no control group scope: " + err.Error())
	}
	claude, err := exec.LookPath("claude")
	if err != nil {
		log("no worker can be launched: " + err.Error())
	}
	return service.New(service.Options{
		Store: s, Clock: clk, Install: service.Install{Root: root, Version: version},
		Settings: func(ctx context.Context) (service.Settings, error) { return readService(ctx, clk, root, p.dir) },
		Allowed: func(ctx context.Context) (bool, error) {
			yes, err := s.Capability(ctx, store.CapabilityService)
			return yes.Enabled, err
		},
		Live:      func(ctx context.Context) (bool, error) { return serviceLive(ctx, m) },
		Checkout:  !pluginInstall(root),
		Judge:     p.judge(clk, s, root),
		Notify:    notifier(clk, root, filepath.Dir(p.dir)),
		Installed: func(ctx context.Context) (service.Install, error) { return installedNow(ctx, clk, root) },
		Verify:    func(ctx context.Context, at service.Install) error { return verifyInstall(ctx, clk, at, given) },
		Turn:      func(ctx context.Context) error { return coreTurn(ctx, clk, root, p.dir, nil, io.Discard) },
		Claude:    claude, Scope: scope, Grace: workerGrace, Log: log,
	})
}

// moveTo hands the daemon's workers over and becomes the new install's
// daemon. It returns only when it could not, the workers taken back.
func moveTo(ctx context.Context, d *service.Daemon, dir, given string, to service.Install) error {
	workers, err := d.Suspend(ctx)
	if err != nil {
		return err
	}
	nonce, err := leaveHandover(dir, workers)
	if err == nil {
		argv := []string{launcherOf(to.Root), "service", "run", "--handover", nonce}
		if given != "" {
			argv = append(argv, "--store", given)
		}
		// A stop that came meanwhile is this daemon's to act on.
		if err = ctx.Err(); err == nil {
			err = execInto(argv[0], argv, without(service.RootVars...))
		}
	}
	return errors.Join(err, dropHandover(dir), d.Adopt(ctx, workers))
}
