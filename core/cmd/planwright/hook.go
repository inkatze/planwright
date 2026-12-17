package main

import (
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

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	corehook "github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/mustallow"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/shadow"
	"github.com/inkatze/planwright/core/internal/store"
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
)

const hookUsage = "usage: planwright hook pretooluse|permissiondenied [--store <dir>] [--root <dir>]"

// registered are the slices whose live switches the mechanism holds.
var registered = []liveswitch.Slice{
	{Name: question.Slice, GoLive: question.GoLive, Kind: liveswitch.NoPath},
}

// hookCmd runs one harness hook event: it decides and logs, and prints no
// decision but the live question check's return of a question. Every failure
// exits exitFailed, usage errors included: the harness reads exit 2 from a
// hook as a refusal of the tool call, and a shadow hook refuses nothing.
func hookCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	if err := runHook(ctx, args, clk, out); err != nil {
		fmt.Fprintln(errw, "planwright: hook:", err)
		return exitFailed
	}
	return exitOK
}

func runHook(ctx context.Context, args []string, clk clock.Clock, out io.Writer) error {
	if len(args) == 0 {
		return errors.New(hookUsage)
	}
	event := args[0]
	if event != "pretooluse" && event != "permissiondenied" {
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
	s, limit, err := openStore(ctx, clk, *root, *dir)
	if err != nil {
		return err
	}
	e := engine.New(engine.FloorTier(floor.New()))
	h := &corehook.Hook{
		Store: s, Verbs: e.Verbs(), Getenv: os.Getenv, Resolve: landing,
		Decide: func(row *call.Session, c call.Call) engine.Decision {
			return e.DecideWithin(ctx, clk, limit, row, c)
		},
	}
	if event == "pretooluse" {
		if h.Questions, err = questions(clk, limit, *root, s); err != nil {
			return errors.Join(err, s.Close())
		}
		h.Out = out
		err = h.PreToolUse(ctx, input)
	} else {
		err = h.PermissionDenied(ctx, input)
	}
	return errors.Join(err, s.Close())
}

// questions is the question check over the store's live switch: its rules
// read from root within the hook's time limit, and the must-allow set read
// only when a refused question needs it.
func questions(clk clock.Clock, limit time.Duration, root string, s *store.Store) (*corehook.Questions, error) {
	m, err := liveswitch.New(s, liveswitch.Options{
		Slices:      registered,
		Window:      liveswitch.ConfigWindow(root),
		EarlyGoLive: liveswitch.ConfigEarlyGoLive(root),
		MustAllow:   func() error { return mustAllowPasses(root) },
	})
	if err != nil {
		return nil, err
	}
	return &corehook.Questions{
		Rules: func(ctx context.Context) (question.Rules, error) {
			bounded, stop := within(ctx, clk, limit)
			defer stop()
			return question.Load(bounded, root)
		},
		Switch: m,
		MustAllow: func(c call.Call) bool {
			cases, _, err := mustallow.Load()
			return err == nil && mustallow.Holds(cases, c)
		},
	}, nil
}

// mustAllowPasses runs the must-allow check over the engine as built.
func mustAllowPasses(root string) error {
	e, fixtures, err := build(root)
	if err != nil {
		return err
	}
	cases, _, err := mustallow.Load()
	if err != nil {
		return err
	}
	if why := mustallow.Check(e, cases, fixtures).Failure(); why != "" {
		return errors.New(why)
	}
	return nil
}

// openStore opens the store at dir, or the installed executable's own when
// dir is empty, with the settings root's layers give it, and returns the
// hook's time limit with it.
func openStore(ctx context.Context, clk clock.Clock, root, dir string) (*store.Store, time.Duration, error) {
	if root == "" {
		return nil, 0, errNoRoot
	}
	if dir == "" {
		var err error
		if dir, err = installedStore(); err != nil {
			return nil, 0, err
		}
	}
	// The settings snapshot is kept inside the store's directory, so the
	// place is checked before anything is written there.
	if err := store.Admits(dir); err != nil {
		return nil, 0, err
	}
	bounded, stop := within(ctx, clk, settingsLimit)
	settings, err := knobs.Snapshot(bounded, clk, knobs.SnapshotOptions{
		Root: root, Dir: filepath.Join(dir, "settings"), Scope: scope(), TTL: settingsLifetime, Keys: hookSettings,
	})
	stop()
	if err != nil {
		return nil, 0, err
	}
	busy, err := knobs.ParseDuration(settings["core_store_busy_timeout"])
	if err != nil {
		return nil, 0, err
	}
	limit, err := knobs.ParseDuration(settings["core_hook_time_limit"])
	if err != nil {
		return nil, 0, err
	}
	keep, err := strconv.Atoi(settings["core_snapshot_keep"])
	if err != nil {
		return nil, 0, err
	}
	s, err := store.Open(ctx, store.Options{Dir: dir, BusyTimeout: busy, Snapshots: keep, Clock: clk})
	return s, limit, err
}

// within returns ctx cancelled once limit has passed on clk. The core takes
// its time from clk alone, so the bound is kept there and not by a context
// deadline.
func within(ctx context.Context, clk clock.Clock, limit time.Duration) (context.Context, context.CancelFunc) {
	bounded, cancel := context.WithCancel(ctx)
	expired := clk.After(limit)
	go func() {
		select {
		case <-expired:
			cancel()
		case <-bounded.Done():
		}
	}()
	return bounded, cancel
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
	s, _, err := openStore(ctx, clk, *root, *dir)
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
	records := map[string]shadow.Record{}
	if *events != "" {
		if records, err = shadow.ReadRecords(*events); err != nil {
			return fail(err)
		}
	}
	fmt.Fprintf(out, "code\t%s\t%s\n", version, revision())
	fmt.Fprint(out, rows)
	r := shadow.Run(entries, records)
	r.Print(out)
	if why := r.Failure(); why != "" {
		return fail(errors.New(why))
	}
	return exitOK
}
