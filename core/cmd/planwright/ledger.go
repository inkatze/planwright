package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/harness"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/ledger"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/store"
)

// ledgerEvents are the hook events the request ledger takes: a message as a
// session receives it, and the end of a turn.
var ledgerEvents = map[string]bool{"userpromptsubmit": true, "stop": true}

// ledgerSettings are the ledger's settings, each with its resolver type. They
// rule the whole host, so no checkout chooses them.
var ledgerSettings = map[string]string{
	"outcome_item_max_chars":            "posint",
	"outcome_items_per_message":         "posint",
	"request_overdue_window":            "duration",
	"request_turn_end_hold":             "name",
	"request_handover_refusal":          "name",
	"prompt_cache_lifetime":             "duration",
	"core_redelivery_interval":          "duration",
	"mission_control_escalation_window": "duration",
	"mission_control_escalation_hub":    "name",
}

// ledgerValues are the ledger's settings as written, from the layers that rule
// the whole host.
func ledgerValues(ctx context.Context, clk clock.Clock, root, dir string) (map[string]string, error) {
	bounded, stop := clock.Within(ctx, clk, settingsLimit)
	defer stop()
	return knobs.Snapshot(bounded, clk, knobs.SnapshotOptions{
		Root: root, Dir: filepath.Join(dir, "settings-ledger"), TTL: settingsLifetime, Keys: ledgerSettings, Base: true,
	})
}

// readLedger reads the ledger's settings for the store at dir.
func readLedger(ctx context.Context, clk clock.Clock, root, dir string) (ledger.Settings, error) {
	got, err := ledgerValues(ctx, clk, root, dir)
	if err != nil {
		return ledger.Settings{}, err
	}
	var errs []error
	span := func(key string) time.Duration {
		d, err := knobs.ParseDuration(got[key])
		errs = append(errs, err)
		return d
	}
	count := func(key string) int {
		n, err := strconv.Atoi(got[key])
		errs = append(errs, err)
		return n
	}
	set := ledger.Settings{
		Ledger: store.Ledger{Mode: store.LedgerLive, MaxChars: count("outcome_item_max_chars"), PerMessage: count("outcome_items_per_message"),
			Overdue: span("request_overdue_window")},
		Routing: store.Routing{Hub: got["mission_control_escalation_hub"], Timer: span("mission_control_escalation_window"),
			Redeliver: span("core_redelivery_interval")},
		Hold: got["request_turn_end_hold"], Refusal: got["request_handover_refusal"], Cached: span("prompt_cache_lifetime"),
	}
	if set.Routing.Hub == "none" {
		set.Routing.Hub = ""
	}
	for key, mode := range map[string]string{"request_turn_end_hold": set.Hold, "request_handover_refusal": set.Refusal} {
		if mode != ledger.HoldShadow && mode != ledger.HoldEnforce {
			errs = append(errs, fmt.Errorf("setting %s: %q is neither %s nor %s", key, mode, ledger.HoldShadow, ledger.HoldEnforce))
		}
	}
	return set, errors.Join(errs...)
}

// unproven is the kind of arrival no hook is proven to see on a real host.
const unproven = "a message sent to a session while its turn runs"

// doctorLedger prints each ledger setting the checkout it runs in gives a
// value other than the one in force, and the arrivals nothing is proven to
// capture.
func doctorLedger(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	flags := flag.NewFlagSet("doctor ledger", flag.ContinueOnError)
	flags.SetOutput(errw)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	if flags.Parse(args) != nil || flags.NArg() > 0 {
		fmt.Fprintln(errw, "usage: planwright doctor ledger [--store <dir>] [--root <dir>]")
		return exitUsage
	}
	err := func() (err error) {
		if *root == "" {
			return errNoRoot
		}
		if *dir == "" {
			if *dir, err = storeDir(); err != nil {
				return err
			}
		}
		force, err := ledgerValues(ctx, clk, *root, *dir)
		if err != nil {
			return err
		}
		for _, key := range slices.Sorted(maps.Keys(ledgerSettings)) {
			kind := ledgerSettings[key]
			if kind == "name" {
				kind = "globlist"
			}
			here, _, err := knobs.Value(ctx, *root, key, kind, "")
			if err != nil {
				here = "a value that cannot be read"
			}
			if here != force[key] {
				fmt.Fprintf(out, "setting\t%s\tignored here: %s\tin force: %s\n", key, here, force[key])
			}
		}
		_, err = fmt.Fprintf(out, "arrival\t%s\tnot proven to be captured\n", unproven)
		return err
	}()
	if err != nil {
		fmt.Fprintln(errw, "planwright: doctor ledger:", err)
		return exitFailed
	}
	return exitOK
}

// asideOf is the folder beside the store at dir for the messages it could not
// take.
func asideOf(dir string) ledger.Aside { return ledger.Aside{Dir: filepath.Join(dir, "aside")} }

// keeperOf is the ledger for one hook event over the store at dir.
func keeperOf(clk clock.Clock, s *store.Store, m ledger.Switch, root, dir, event string) *ledger.Keeper {
	return &ledger.Keeper{
		Store: s, Switch: m, Clock: clk,
		Started:  func() error { return harness.StartedHook(os.Getpid(), root, event, readProcess) },
		Launched: launched(), Backend: os.Getenv("PLANWRIGHT_SESSION_BACKEND"),
		Aside:    asideOf(dir),
		Settings: func(ctx context.Context) (ledger.Settings, error) { return readLedger(ctx, clk, root, dir) },
	}
}

// ledgerHook runs one of the ledger's events. It holds no prompt and no turn
// but where the operator set the turn-end hold.
func ledgerHook(ctx context.Context, clk clock.Clock, root, dir, event string, input []byte, out io.Writer) error {
	p, s, m, err := openLedger(ctx, clk, root, dir)
	if err != nil {
		if event == "userpromptsubmit" && p.dir != "" && store.Admits(p.dir) == nil {
			err = errors.Join(err, keeperOf(clk, nil, nil, root, p.dir, event).Unstored(input))
		}
		return err
	}
	ctx, stop := clock.Within(ctx, clk, p.limit)
	defer stop()
	k := keeperOf(clk, s, m, root, p.dir, event)
	if event == "userpromptsubmit" {
		return errors.Join(k.Arrived(ctx, input), s.Close())
	}
	answer, err := k.Ended(ctx, input)
	if answer != "" {
		_, wrote := fmt.Fprintln(out, answer)
		err = errors.Join(err, wrote)
	}
	return errors.Join(err, s.Close())
}

// openLedger opens the store with its switches. The place it gives names the
// store's directory even where the store could not be opened.
func openLedger(ctx context.Context, clk clock.Clock, root, dir string) (place, *store.Store, *liveswitch.Mechanism, error) {
	if dir == "" {
		var err error
		if dir, err = installedStore(); err != nil {
			return place{}, nil, nil, err
		}
	}
	at := place{dir: dir}
	p, err := readPlace(ctx, clk, root, dir)
	if err != nil {
		return at, nil, nil, err
	}
	s, err := p.open(ctx, clk)
	if err != nil {
		return at, nil, nil, err
	}
	m, err := hookSwitches(root, s, nil)
	if err != nil {
		return at, nil, nil, errors.Join(err, s.Close())
	}
	return p, s, m, nil
}

// raiseRequests does nothing until the ledger is live everywhere. Then it takes
// in the messages kept aside and, unless the kill switch is thrown, raises the
// open requests and follow-ups that are due.
func raiseRequests(ctx context.Context, clk clock.Clock, s *store.Store, root, dir string) error {
	m, err := hookSwitches(root, s, nil)
	if err != nil {
		return err
	}
	if current, err := m.Current(ctx, ledger.Slice.Name, ""); err != nil || !current || !m.Live(ctx, ledger.Slice.Name, "") {
		return err
	}
	set, err := readLedger(ctx, clk, root, dir)
	if err != nil {
		return err
	}
	late := keeperOf(clk, s, m, root, dir, "").TakeIn(ctx, set)
	if thrown, err := s.KillSwitchThrown(ctx); err != nil || thrown {
		return errors.Join(late, err)
	}
	return errors.Join(late, s.RaiseRequests(ctx, set.Routing, set.Ledger), s.RaiseFollowUps(ctx, set.Routing))
}

// briefOf is a launch's prompt under the ledger: once it is live, a session's
// launch names the record it serves, and the words of each request the prompt
// names are set into it.
func briefOf(ctx context.Context, clk clock.Clock, s *store.Store, m *liveswitch.Mechanism, root string, l service.Launch) (string, error) {
	if current, err := m.Current(ctx, ledger.Slice.Name, ""); err != nil || !current || !m.Live(ctx, ledger.Slice.Name, l.Row.Program) {
		return l.Prompt, err
	}
	launches := &ledger.Launches{Store: s, Elsewhere: map[string]func(context.Context, string) (bool, error){
		"spec":    func(ctx context.Context, id string) (bool, error) { return specHas(ctx, clk, root, l.Dir, id) },
		"release": releaseIs,
		"program": func(ctx context.Context, id string) (bool, error) {
			if l.Row.Type != "mission-control" || l.Row.Program != id {
				return false, nil
			}
			_, err := pathScript(ctx, clk, root, "mc-program.sh", "get", id, "home")
			if exit, ok := errors.AsType[*exec.ExitError](err); ok && exit.ExitCode() == notConfigured {
				return false, nil
			}
			return err == nil, err
		},
	}}
	if l.Row.Type != "mission-control" || l.Launcher == "" {
		return launches.Brief(ctx, l.Launcher, l.Row.Program, l.Serves, l.Prompt)
	}
	if l.Prompt != "" {
		return "", errSessionBrief
	}
	if _, err := launches.Brief(ctx, l.Launcher, l.Row.Program, l.Serves, ""); err != nil {
		return "", err
	}
	text, _, err := programBrief(ctx, clk, s, root, ledger.Succession{Program: l.Row.Program, Successor: l.Row.ID, Predecessor: l.Launcher})
	return text, err
}

// ledgerWaits answers the daemon for the workers whose program has its ledger
// on.
type ledgerWaits struct {
	s   *store.Store
	clk clock.Clock
	m   *liveswitch.Mechanism
}

func (w ledgerWaits) Waiting(ctx context.Context) ([]store.Wait, error) {
	current, err := w.m.Current(ctx, ledger.Slice.Name, "")
	if err != nil || !current {
		return nil, err
	}
	ws, err := w.s.Waits(ctx)
	if err != nil {
		return nil, err
	}
	var out []store.Wait
	for _, wait := range ws {
		row, err := w.s.Worker(ctx, wait.Session)
		if err != nil {
			return nil, err
		}
		if row != nil && w.m.Live(ctx, ledger.Slice.Name, row.Program) {
			out = append(out, wait)
		}
	}
	return out, nil
}

func (w ledgerWaits) Brief(ctx context.Context, wait store.Wait) (string, []string, error) {
	return (&ledger.Briefs{Store: w.s, Clock: w.clk}).Worker(ctx, wait)
}

var specShape = regexp.MustCompile(`^([a-z0-9][a-z0-9-]{0,63})(?:/([0-9]+(?:\.[0-9]+)?))?$`)

// specHas reports whether the spec root of the checkout at dir holds the spec,
// or the unit of it, that id names as <spec> or <spec>/<unit>.
func specHas(ctx context.Context, clk clock.Clock, root, dir, id string) (bool, error) {
	name := specShape.FindStringSubmatch(id)
	if name == nil {
		return false, nil
	}
	at, err := pathScriptIn(ctx, clk, dir, root, "resolve-root.sh", "spec")
	if err != nil {
		return false, err
	}
	if !filepath.IsAbs(at) {
		at = filepath.Join(dir, at)
	}
	tasks, err := os.ReadFile(filepath.Join(at, name[1], "tasks.md")) //nolint:gosec // G304: the spec's own name, checked above, under the resolved root
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	return name[2] == "" || regexp.MustCompile(`(?m)^### Task `+regexp.QuoteMeta(name[2])+` `).Match(tasks), nil
}

// releaseIs reports whether the forge has the release pull request that id
// names as <owner>/<repo>#<n>.
func releaseIs(ctx context.Context, id string) (bool, error) {
	repo, n, ok := strings.Cut(id, "#")
	if !ok {
		return false, nil
	}
	_, err := requestForge().Pull(ctx, repo, n)
	return err == nil, err
}
