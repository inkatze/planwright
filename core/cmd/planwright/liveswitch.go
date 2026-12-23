package main

import (
	"cmp"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/store"
)

const liveSwitchUsage = "usage: planwright live-switch evaluate [<slice>] [--store <dir>] [--root <dir>]\n" +
	"       planwright live-switch on|off|trial <slice> --approval <id> [--store <dir>] [--root <dir>]"

// mustAllowCheck is the must-allow check a live switch's turn runs, and
// sliceRules the rules it holds each slice's recorded check to; a test stands
// in for them.
var (
	mustAllowCheck = mustAllowPasses
	sliceRules     = rulesInForce
)

// operatorActs are the operator's acts by the word the command takes for
// each.
var operatorActs = map[string]string{"on": liveswitch.ActOn, "off": liveswitch.ActOff, "trial": liveswitch.ActTrial}

// liveSwitchCmd runs the live switch over the store. evaluate is the core's
// own turn: it turns a switch on once its slice's window closed clean, the
// must-allow check passes and the check recorded for the slice is the one
// tested, raises a window open too long, and says why
// every other switch stays as it is. on, off and trial are the operator's
// acts, each on an approval record. Nothing else here moves a switch.
func liveSwitchCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	usage := func(why string) int {
		if why != "" {
			fmt.Fprintln(errw, "planwright: live-switch:", why)
		}
		fmt.Fprintln(errw, liveSwitchUsage)
		return exitUsage
	}
	if len(args) == 0 {
		return usage("")
	}
	verb := args[0]
	act, isAct := operatorActs[verb]
	if verb != "evaluate" && !isAct {
		return usage(fmt.Sprintf("%q is not evaluate, on, off or trial", verb))
	}
	fs := flag.NewFlagSet("live-switch", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	root := fs.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := fs.String("store", "", "the store's directory; default the installed executable's")
	approval := fs.String("approval", "", "the operator's approval record")
	named, err := positionals(fs, args[1:])
	switch {
	case err != nil:
		return usage(err.Error())
	case len(named) > 1:
		return usage("name one slice at most")
	case isAct && len(named) == 0:
		return usage("name the slice to act on")
	case isAct && *approval == "":
		return usage("an act names the operator's approval record with --approval")
	case !isAct && *approval != "":
		return usage("--approval goes with on, off or trial")
	}
	for _, n := range named {
		if !slices.ContainsFunc(registered, func(s liveswitch.Slice) bool { return s.Name == n }) {
			return usage(fmt.Sprintf("no slice %q is registered; the registered slices are %s", n, registeredNames()))
		}
	}
	// A turn reads ctx at every step but the must-allow check, so a signal
	// stops it at the next store write or settings read.
	sig := interrupted(ctx, func(c context.Context) {
		if isAct {
			err = operatorAct(c, clk, *root, *dir, liveswitch.Request{Act: act, Slice: named[0], Approval: *approval}, out)
		} else {
			err = coreTurn(c, clk, *root, *dir, named, out)
		}
	})
	prefix := "planwright: live-switch:"
	switch {
	case sig == syscall.SIGHUP:
		fmt.Fprintln(errw, prefix, "hung up")
		return exitHangup
	case sig != nil:
		fmt.Fprintln(errw, prefix, "interrupted")
		return exitInterrupted
	case err == nil:
		return exitOK
	case ctx.Err() != nil:
		// Judged by the caller's context, never by the error's shape: a
		// write cut short can come back as another error than the cancel.
		fmt.Fprintln(errw, prefix, "stopped before it finished:", err)
		return exitFailed
	}
	fmt.Fprintln(errw, prefix, err)
	return exitFailed
}

// positionals parses flags wherever they fall among the arguments and returns
// the rest.
func positionals(fs *flag.FlagSet, args []string) ([]string, error) {
	var rest []string
	for {
		if err := fs.Parse(args); err != nil {
			return nil, err
		}
		if fs.NArg() == 0 {
			return rest, nil
		}
		rest = append(rest, fs.Arg(0))
		args = fs.Args()[1:]
	}
}

func registeredNames() string {
	var names []string
	for _, s := range registered {
		names = append(names, s.Name)
	}
	return strings.Join(names, ", ")
}

// openSwitches opens the existing store at dir, or the installed
// executable's own, with the mechanism over the registered slices.
func openSwitches(ctx context.Context, clk clock.Clock, root, dir string) (*store.Store, *liveswitch.Mechanism, error) {
	if root == "" {
		return nil, nil, errNoRoot
	}
	if dir == "" {
		var err error
		if dir, err = installedStore(); err != nil {
			return nil, nil, err
		}
	}
	if err := store.Present(dir); err != nil {
		return nil, nil, err
	}
	s, err := openStore(ctx, clk, root, dir)
	if err != nil {
		return nil, nil, err
	}
	m, err := liveswitch.New(s, liveswitch.Options{
		Slices:      registered,
		Window:      liveswitch.ConfigWindow(root),
		EarlyGoLive: liveswitch.ConfigEarlyGoLive(root),
		MustAllow: func() (string, error) {
			// The policy in force, as the hook loads it; one that does not load
			// leaves the kept one, which is the one judged.
			routine, _ := policy.Load(ctx, floor.New(), s, root, policy.File(root, filepath.Dir(dir)))
			return mustAllowCheck(root, routine)
		},
		Rules: sliceRules(root),
	})
	if err != nil {
		return nil, nil, errors.Join(err, s.Close())
	}
	return s, m, nil
}

// coreTurn runs the core's own turn over the slice named, or over every
// registered slice whose switch can move when none is, and says what it did
// to each and why.
func coreTurn(ctx context.Context, clk clock.Clock, root, dir string, named []string, out io.Writer) (err error) {
	s, m, err := openSwitches(ctx, clk, root, dir)
	if err != nil {
		return err
	}
	defer func() { err = errors.Join(err, s.Close()) }()
	judge, idle := named, map[string]string{}
	if len(judge) == 0 {
		if judge, idle, err = movable(ctx, s); err != nil {
			return err
		}
	}
	var o liveswitch.Outcome
	if len(judge) > 0 {
		o, err = m.Evaluate(ctx, judge...)
	}
	said := map[string]string{}
	for _, f := range o.Flips {
		said[f.Slice] = flipped(f)
	}
	for _, e := range o.Raised {
		said[e.Slice] = fmt.Sprintf("raised for Task %s's Awaiting input: %s", e.Task, e.Text)
	}
	for _, w := range o.Waiting {
		said[w.Slice] = "no change: " + w.Why
	}
	for _, name := range judge {
		line, ok := said[name]
		if !ok {
			line = "not judged this turn"
		}
		fmt.Fprintf(out, "%s: %s\n", name, line)
	}
	for _, sl := range registered {
		if why, ok := idle[sl.Name]; ok {
			fmt.Fprintf(out, "%s: no change: %s\n", sl.Name, why)
		}
	}
	return err
}

// movable splits the registered slices into those a turn judges, the oldest
// window first, and those whose switch it cannot move, with why. The second
// take no write lock, and judging the oldest window first means a window
// opened later never delays one that has waited longer when a busy store ends
// the turn early.
func movable(ctx context.Context, s *store.Store) ([]string, map[string]string, error) {
	type open struct {
		name   string
		opened time.Time
	}
	var judge []open
	idle := map[string]string{}
	for _, sl := range registered {
		sw, err := s.ReadSwitch(ctx, sl.Name)
		if err != nil {
			return nil, nil, fmt.Errorf("slice %s: %w", sl.Name, err)
		}
		if why, ok := liveswitch.Idle(sw); ok {
			idle[sl.Name] = why
			continue
		}
		judge = append(judge, open{sl.Name, sw.Window.Opened})
	}
	slices.SortStableFunc(judge, func(a, b open) int { return cmp.Or(a.opened.Compare(b.opened), cmp.Compare(a.name, b.name)) })
	names := make([]string, 0, len(judge))
	for _, j := range judge {
		names = append(names, j.name)
	}
	return names, idle, nil
}

// flipped says what a flip did and why. A flip to off says the switch is now
// off, never that it was turned off: a switch back off or a return to the
// trial can leave a switch that was already off.
func flipped(f liveswitch.Flip) string {
	what := "turned " + f.To
	switch {
	case f.To == store.SwitchOff:
		what = "now off"
	case f.To == store.SwitchOn && f.Program != "":
		what += " for program " + f.Program + " only"
	case f.To == store.SwitchOn:
		what += " everywhere"
	}
	return what + ": " + f.Cause
}

// approvedCheck is what an approval record for an act on a slice must name as
// its commit: the check the slice's shadow record judges, as the slice's own
// shadow run recorded it. It comes from the store, never from the caller, so
// a record answers only for the check it was given for, whatever the window
// keys that check on.
func approvedCheck(sw store.Switch) string { return sw.Version }

// operatorAct performs one of the operator's acts on its approval record.
func operatorAct(ctx context.Context, clk clock.Clock, root, dir string, r liveswitch.Request, out io.Writer) (err error) {
	s, m, err := openSwitches(ctx, clk, root, dir)
	if err != nil {
		return err
	}
	defer func() { err = errors.Join(err, s.Close()) }()
	sw, err := s.ReadSwitch(ctx, r.Slice)
	if err != nil {
		return err
	}
	if r.Commit = approvedCheck(sw); r.Commit == "" {
		return fmt.Errorf("slice %s has no check recorded yet, so no approval record can name one; its shadow run records one with its next input", r.Slice)
	}
	f, err := m.Act(ctx, r)
	if errors.Is(err, store.ErrNoApproval) {
		return fmt.Errorf("%w\nan approval record for this act names act %s, target %s and commit %s", err, r.Act, r.Slice, r.Commit)
	}
	if err != nil {
		return err
	}
	fmt.Fprintf(out, "%s: %s\n", f.Slice, flipped(f))
	return nil
}
