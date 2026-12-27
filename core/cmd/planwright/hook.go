package main

import (
	"bytes"
	"cmp"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/admission"
	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	corehook "github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/launchrules"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/mustallow"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/readiness"
	"github.com/inkatze/planwright/core/internal/records"
	"github.com/inkatze/planwright/core/internal/reviewloop"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/sessions"
	"github.com/inkatze/planwright/core/internal/shadow"
	stepmachine "github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/tiers"
)

// stdin and executablePath are seams a test stands in for.
var (
	stdin          io.Reader = os.Stdin
	executablePath           = os.Executable
)

// hookSettings are the settings a hook run reads, each with its resolver type.
var hookSettings = map[string]string{
	"core_store_busy_timeout": "duration",
	"core_hook_time_limit":    "duration",
	"core_snapshot_keep":      "posint",
}

const (
	// settingsLifetime is how long a hook reads its settings from one round
	// of the resolver, so a changed setting reaches the hooks within it.
	settingsLifetime = time.Hour
	// settingsLimit bounds the round of the resolver a hook pays when it has
	// no snapshot to read.
	settingsLimit = 5 * time.Second
	// callMargin is how far past the hook's time limit, both counted from the
	// call's start, the whole call ends, its store writes included. It stays
	// inside the grace libexec/planwright gives the core past the same
	// setting before it kills the call and drops its answer.
	callMargin = time.Second
)

const hookUsage = "usage: planwright hook pretooluse|posttooluse|permissiondenied [--store <dir>] [--root <dir>]"

// hookCmd runs one harness hook event: it decides and logs, save at
// posttooluse, which only hands over the operator's answer, and prints no
// decision but the live question check's return of a question or the live
// engine's answer. A failure must refuse nothing, so it exits exitFailed,
// usage errors included, never the 2 the harness reads as a refusal. Once an
// answer is written the call exits exitOK whatever failed beside it, the
// failure on stderr: the shadow-hook entry drops the answer of a call that
// did not exit cleanly, and the call would go on without it.
func hookCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	answer := &counted{w: out}
	if err := runHook(ctx, args, clk, answer, errw); err != nil {
		fmt.Fprintln(errw, "planwright: hook:", err)
		if answer.n == 0 {
			return exitFailed
		}
	}
	return exitOK
}

// counted counts the bytes written through it.
type counted struct {
	w io.Writer
	n int
}

func (c *counted) Write(p []byte) (int, error) {
	n, err := c.w.Write(p)
	c.n += n
	return n, err
}

// budget is one time limit the steps of a hook call share. The question
// check's rules read stops reserve short of it, so the call's log writes,
// which follow the read, keep their time.
type budget struct {
	clk     clock.Clock
	end     time.Time
	reserve time.Duration
}

func (b budget) left() time.Duration { return b.end.Sub(b.clk.Now()) }

// writeReserve is one write's longest wait on the store's lock, but never
// more than half the limit, so a short limit still leaves the rules read
// time.
func writeReserve(p place) time.Duration { return min(p.busy, p.limit/2) }

func runHook(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) error {
	start := clk.Now()
	if len(args) == 0 {
		return errors.New(hookUsage)
	}
	event := args[0]
	if event != "pretooluse" && event != "posttooluse" && event != "permissiondenied" {
		return fmt.Errorf("unknown event %s; %s", strconv.Quote(event), hookUsage)
	}
	flags := flag.NewFlagSet("hook", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	if err := flags.Parse(args[1:]); err != nil {
		return fmt.Errorf("%w; %s", err, hookUsage)
	}
	if flags.NArg() > 0 {
		return errors.New(hookUsage)
	}
	input, err := corehook.Read(stdin)
	if err != nil {
		return err
	}
	p, err := readPlace(ctx, clk, *root, *dir)
	if err != nil {
		return err
	}
	// The engine's decision and the question check's rules read share the
	// hook's one time limit, run from the call's start.
	b := budget{clk: clk, end: start.Add(p.limit), reserve: writeReserve(p)}
	ctx, stop := clock.Within(ctx, clk, b.end.Add(callMargin).Sub(clk.Now()))
	defer stop()
	s, err := p.open(ctx, clk)
	if err != nil {
		return err
	}
	if event == "posttooluse" {
		return errors.Join(recordAnswers(ctx, s, *root, input), s.Close())
	}
	// A policy that does not load leaves the last one kept in force, and its
	// error is the hook's.
	routine, loadErr := policy.Load(ctx, floor.New(), s, *root, policy.File(*root, filepath.Dir(p.dir)))
	h := decider(ctx, b, s, routine)
	if event == "pretooluse" {
		var m *liveswitch.Mechanism
		if m, err = hookSwitches(*root, s, routine); err != nil {
			return errors.Join(err, loadErr, s.Close())
		}
		h.Questions = questions(b, *root, m)
		h.Live = engineLive(s, m, routine)
		h.Profile = &corehook.Profile{Switch: m, Layout: profileLayout(p.dir, os.UserHomeDir)}
		var said bytes.Buffer
		h.Out = io.MultiWriter(out, &said)
		inbox := afterCall{b: b, p: p, root: *root, s: s, m: m, rules: routine.Digest, input: input, note: func(err error) {
			if err != nil {
				fmt.Fprintln(errw, "planwright: hook: service mode, which changes no answer:", oneLine(err.Error()))
			}
		}}
		kind := ""
		h.After = func(ctx context.Context, e store.DecisionEntry) {
			kind = e.Kind
			inbox.run(ctx, e)
		}
		err = h.PreToolUse(ctx, input)
		if !refuses(said.Bytes()) {
			if unkept := recordShown(ctx, s, m, *root, kind, input); unkept != nil {
				fmt.Fprintln(errw, "planwright: hook: the answer records, which change no answer:", oneLine(unkept.Error()))
			}
		}
		if after := afterAnswer(ctx, s, *root, p.dir); after != nil {
			fmt.Fprintln(errw, "planwright: hook: the core's turn, which changes no answer:", oneLine(after.Error()))
		}
	} else {
		err = h.PermissionDenied(ctx, input)
	}
	return errors.Join(err, loadErr, routine.Keep(ctx, s), s.Close())
}

// hookSwitches is the live-switch mechanism over the store with every
// registered slice. Its must-allow check judges the engine with the routine
// classes given; nil suits a caller that turns no switch.
func hookSwitches(root string, s *store.Store, routine *policy.Policy) (*liveswitch.Mechanism, error) {
	return liveswitch.New(s, liveswitch.Options{
		Slices:      registered,
		Window:      liveswitch.ConfigWindow(root),
		EarlyGoLive: liveswitch.ConfigEarlyGoLive(root),
		MustAllow:   func() (string, error) { return mustAllowPasses(root, routine) },
		Rules:       rulesInForce(root),
		Host:        hostName(),
	})
}

// profileLayout reads a session's layout for the profile's shadow: its
// repository's from the working directory, the home, and the core's data
// home, which holds the store at dir. Its scratch is not known here.
func profileLayout(dir string, home func() (string, error)) func(sandbox.Kind, string) sandbox.Session {
	return func(k sandbox.Kind, cwd string) sandbox.Session {
		s := sandbox.Session{}
		if filepath.IsAbs(cwd) {
			s = sandbox.DiscoverGitDirs(cwd)
		}
		// Discover's paths are resolved, so these are too, as a launch
		// resolves them, or a linked home would match nothing.
		s.Kind, s.CoreHome = k, landed(filepath.Dir(dir))
		if h, err := home(); err == nil && filepath.IsAbs(h) {
			s.Home = landed(h)
		}
		return s
	}
}

// landed is p through its links, or p as given where it cannot be followed.
func landed(p string) string {
	if r, err := filepath.EvalSymlinks(p); err == nil {
		return r
	}
	return p
}

// questions is the question check over the store's live switch: its rules
// read from root within what is left of the hook's time limit less the write
// reserve, and the must-allow set read only when a refused question needs it.
func questions(b budget, root string, m *liveswitch.Mechanism) *corehook.Questions {
	return &corehook.Questions{
		Rules: func(ctx context.Context) (question.Rules, error) {
			left := b.left() - b.reserve
			if left <= 0 {
				return question.Rules{}, errors.New("the hook's time limit was spent before the question check could read its rules")
			}
			bounded, stop := clock.Within(ctx, b.clk, left)
			defer stop()
			return question.Load(bounded, root)
		},
		Switch: m,
		MustAllow: func(c call.Call) bool {
			cases, _, err := mustallow.Load()
			return err == nil && mustallow.Holds(cases, c)
		},
	}
}

// mustAllowPasses runs the must-allow check over the engine the hook runs:
// its routine classes the policy in force, not the shipped file. It returns
// the digest of the policy it judged, which a failure names.
func mustAllowPasses(root string, routine *policy.Policy) (string, error) {
	judged := ""
	if routine != nil {
		judged = routine.Digest
	}
	if root == "" {
		return judged, errNoRoot
	}
	fixtures, err := corpus.Load(root)
	if err != nil {
		return judged, err
	}
	cases, _, err := mustallow.Load()
	if err != nil {
		return judged, err
	}
	e := engine.New(engine.FloorTier(floor.New()), engine.ParserTier(routine, floor.New()))
	if why := mustallow.Check(e, cases, fixtures).Failure(); why != "" {
		return judged, fmt.Errorf("%s (routine classes %s)", why, cmp.Or(judged, "none"))
	}
	return judged, nil
}

// rulesInForce gives the digest of the rules each registered slice's check
// reads, as the hook rebases that slice: the engine's is the policy the
// must-allow check judged, the question check's is read under root, and the
// others read none. The launch rules' own launches that must be let through are
// judged here too, since the must-allow set holds tool calls alone. A rule
// block naming a rule this build has no judge for is an error, though the hook
// rebases on it: the hook keeps that check in shadow.
func rulesInForce(root string) func(ctx context.Context, slice, judged string) (string, error) {
	return func(ctx context.Context, slice, judged string) (string, error) {
		switch slice {
		case corehook.EngineSlice:
			if judged == "" {
				return "", errors.New("the must-allow check judged no routine policy")
			}
			return judged, nil
		case question.Slice:
			r, err := question.Load(ctx, root)
			if err == nil && len(r.Unknown) > 0 {
				err = fmt.Errorf("this build cannot judge the rules %s", strings.Join(r.Unknown, ", "))
			}
			if err != nil {
				return "", err
			}
			return r.Digest, nil
		case sandbox.Slice.Name, service.Slice.Name, stepmachine.Slice.Name, readiness.Slice.Name, reviewloop.Slice.Name, sessions.Slice.Name, admission.Slice.Name, tiers.Slice.Name, records.Slice.Name:
			return "", nil
		case launchrules.Slice.Name:
			return "", launchrules.CheckMustAllow(launchCases)
		}
		return "", fmt.Errorf("no rules are known for slice %s", slice)
	}
}

// place is a store's directory and the settings root's layers give it, the
// hook's time limit among them.
type place struct {
	dir         string
	busy, limit time.Duration
	keep        int
}

// openStore opens the store at dir, or the installed executable's own when
// dir is empty, with the settings root's layers give it.
func openStore(ctx context.Context, clk clock.Clock, root, dir string) (*store.Store, error) {
	p, err := readPlace(ctx, clk, root, dir)
	if err != nil {
		return nil, err
	}
	return p.open(ctx, clk)
}

func (p place) open(ctx context.Context, clk clock.Clock) (*store.Store, error) {
	return store.Open(ctx, store.Options{Dir: p.dir, BusyTimeout: p.busy, Snapshots: p.keep, Clock: clk})
}

// readPlace reads the settings of the store at dir, or of the installed
// executable's own when dir is empty.
func readPlace(ctx context.Context, clk clock.Clock, root, dir string) (place, error) {
	if root == "" {
		return place{}, errNoRoot
	}
	if dir == "" {
		var err error
		if dir, err = installedStore(); err != nil {
			return place{}, err
		}
	}
	// The settings snapshot is kept inside the store's directory, so the
	// place is checked before anything is written there.
	if err := store.Admits(dir); err != nil {
		return place{}, err
	}
	bounded, stop := clock.Within(ctx, clk, settingsLimit)
	settings, err := knobs.Snapshot(bounded, clk, knobs.SnapshotOptions{
		Root: root, Dir: filepath.Join(dir, "settings"), Scope: scope(), TTL: settingsLifetime, Keys: hookSettings,
	})
	stop()
	if err != nil {
		return place{}, err
	}
	p := place{dir: dir}
	if p.busy, err = knobs.ParseDuration(settings["core_store_busy_timeout"]); err != nil {
		return place{}, err
	}
	if p.limit, err = knobs.ParseDuration(settings["core_hook_time_limit"]); err != nil {
		return place{}, err
	}
	if p.keep, err = strconv.Atoi(settings["core_snapshot_keep"]); err != nil {
		return place{}, err
	}
	return p, nil
}

// installedStore is the store beside the executable the launcher installed:
// <data home>/store, the executable being <data home>/<version>/<platform>/planwright.
// An executable anywhere else has no store of its own.
func installedStore() (string, error) {
	exe, err := executablePath()
	if err == nil {
		exe, err = filepath.EvalSymlinks(exe)
	}
	if err != nil {
		return "", err
	}
	platform := filepath.Dir(exe)
	if filepath.Base(exe) != "planwright" || filepath.Base(platform) != runtime.GOOS+"-"+runtime.GOARCH {
		return "", errors.New("this executable was not installed by the launcher, so its store has no default place; pass --store")
	}
	return filepath.Join(filepath.Dir(filepath.Dir(platform)), "store"), nil
}

// scope names the repository the hook runs in, whose layers the resolver
// reads: the nearest directory at or above the working directory holding a
// .git entry. Outside any repository the resolver reads no repository layer,
// so every such directory shares the empty scope; a GIT_DIR in the
// environment names a repository no directory walk finds, so it scopes by
// the directory and that value.
func scope() string {
	wd, err := os.Getwd()
	if err != nil {
		return ""
	}
	if dir := os.Getenv("GIT_DIR"); dir != "" {
		return wd + "\x00" + dir
	}
	for dir := wd; ; dir = filepath.Dir(dir) {
		if _, err := os.Lstat(filepath.Join(dir, ".git")); err == nil {
			return dir
		}
		if dir == filepath.Dir(dir) {
			return ""
		}
	}
}

// landing says where a path a call writes really lands: its links resolved as
// far as the path exists, the part not yet there kept as written. A path it
// cannot follow (a link to nothing, a directory it may not read, a home it
// does not know) is left unresolved, which the engine asks about.
func landing(p string) (string, bool) {
	if p == "~" || strings.HasPrefix(p, "~/") {
		home, err := os.UserHomeDir()
		if err != nil || !filepath.IsAbs(home) {
			return "", false
		}
		p = filepath.Join(home, p[1:])
	}
	if !filepath.IsAbs(p) {
		return "", false
	}
	rest := ""
	for at := filepath.Clean(p); ; at = filepath.Dir(at) {
		landed, err := filepath.EvalSymlinks(at)
		if err == nil {
			return filepath.Join(landed, rest), true
		}
		// A name that exists and still does not resolve is a link to
		// nothing: a write through it lands where the link points.
		if _, lerr := os.Lstat(at); !errors.Is(err, os.ErrNotExist) || !errors.Is(lerr, os.ErrNotExist) || at == filepath.Dir(at) {
			return "", false
		}
		rest = filepath.Join(filepath.Base(at), rest)
	}
}

const shadowUsage = "usage: planwright shadow report --store <dir> [--root <dir>] [--events <dir>] [--window <duration>] [--until <time>]"

// shadowCmd reports how the decisions logged over the window compare with
// what the sessions recorded the shell guards doing. It fails when the engine
// allowed anything the floor or a guard refuses.
func shadowCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	if len(args) == 0 || args[0] != "report" {
		fmt.Fprintln(errw, shadowUsage)
		return exitUsage
	}
	flags := flag.NewFlagSet("shadow report", flag.ContinueOnError)
	flags.SetOutput(errw)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory")
	events := flags.String("events", "", "stream-json home holding the sessions' events")
	until := flags.String("until", "", "end of the window, RFC 3339; default now")
	window := flags.String("window", "", "window length; default the core_replay_window setting")
	if flags.Parse(args[1:]) != nil || flags.NArg() > 0 || *dir == "" {
		fmt.Fprintln(errw, shadowUsage)
		return exitUsage
	}
	w, rows, rc := replayWindow(ctx, "shadow report", *root, *window, *until, clk, errw)
	if rc != exitOK {
		return rc
	}
	fail := func(err error) int {
		fmt.Fprintln(errw, "planwright: shadow report:", err)
		return exitFailed
	}
	if err := store.Present(*dir); err != nil {
		return fail(err)
	}
	s, err := openStore(ctx, clk, *root, *dir)
	if err != nil {
		return fail(err)
	}
	// A window is read up to its end, not including it. One that ends now
	// takes in the second it ends in, or a decision just logged would wait
	// for the next report.
	end := w.Until
	if *until == "" {
		end = end.Add(time.Second)
	}
	entries, err := s.Decisions(ctx, w.Since, end)
	if err = errors.Join(err, s.Close()); err != nil {
		return fail(err)
	}
	// With no events home every decision is unrecorded: the report still
	// names an allowed floor act, which needs no record to be wrong.
	logged := map[string]shadow.Record{}
	if *events != "" {
		if logged, err = shadow.ReadRecords(*events); err != nil {
			return fail(err)
		}
	}
	fmt.Fprintf(out, "code\t%s\t%s\n", version, revision())
	fmt.Fprint(out, rows)
	r := shadow.Run(entries, logged)
	r.Print(out)
	if why := r.Failure(); why != "" {
		return fail(errors.New(why))
	}
	return exitOK
}

// engineLive is the engine's live switch over the store, for an engine that
// decides with the routine policy given. A policy that could not be read has
// no digest, which leaves the engine unknown and not live.
func engineLive(s *store.Store, m *liveswitch.Mechanism, routine *policy.Policy) *corehook.Live {
	return &corehook.Live{Switch: m, Rules: routine.Digest, Thrown: s.KillSwitchThrown,
		Current: func(ctx context.Context, rules string) (bool, error) {
			return m.Current(ctx, corehook.EngineSlice, rules)
		}}
}
