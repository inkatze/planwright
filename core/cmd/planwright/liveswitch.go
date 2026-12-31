package main

import (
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

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/store"
)

const liveSwitchUsage = "usage: planwright live-switch evaluate <slice> [--store <dir>] [--root <dir>]\n" +
	"       planwright live-switch on|off|trial <slice> --approval <id> [--store <dir>] [--root <dir>]\n" +
	"       planwright live-switch report|sample|unjudged <slice> [--store <dir>] [--root <dir>]\n" +
	"       planwright live-switch review <slice> <id>=harmless|floor|unsure ... [--store <dir>] [--root <dir>]\n" +
	"       planwright live-switch slice-report <slice> [--store <dir>] [--root <dir>]\n" +
	"       planwright live-switch record-report <slice> --report <file> [--store <dir>] [--root <dir>]\n" +
	"       planwright live-switch checks [--root <dir>]"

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

// trialVerbs are the words that read a slice's trial or record its review, and
// those that print its slice report's form and record the filled one.
var trialVerbs = []string{"report", "sample", "review", "unjudged", "slice-report", "record-report"}

// liveSwitchCmd runs the live switch over the store. evaluate is the core's
// own turn over the slice it names: it turns the switch on once the slice's
// window closed clean, the must-allow check passes and the check recorded for
// the slice is the one tested, raises a window open too long, and otherwise
// says why the switch stays as it is. on, off and trial are the operator's
// acts, each on an approval record. Nothing else here moves a switch: report
// prints where the slice's trial stands, sample and review are the reader's of
// its drawn calls, unjudged shows the operator those the reader could not
// judge, slice-report prints the slice report's form as the store fills it,
// record-report records the filled one, and checks prints what this build
// judges each trial by.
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
	isTrial := slices.Contains(trialVerbs, verb)
	if verb != "evaluate" && verb != "checks" && !isAct && !isTrial {
		return usage(fmt.Sprintf("%q is not evaluate, on, off, trial, report, sample, review, unjudged, slice-report, record-report or checks", verb))
	}
	fs := flag.NewFlagSet("live-switch", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	root := fs.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := fs.String("store", "", "the store's directory; default the installed executable's")
	approval := fs.String("approval", "", "the operator's approval record")
	filled := fs.String("report", "", "the filled slice report")
	named, err := positionals(fs, args[1:])
	var given map[string]string
	switch {
	case err != nil:
		return usage(err.Error())
	case verb == "record-report" && *filled == "":
		return usage("record-report names the filled report's file with --report")
	case verb != "record-report" && *filled != "":
		return usage("--report goes with record-report")
	case verb == "checks" && len(named) == 0 && *approval == "" && *dir == "":
		if err := printChecks(ctx, *root, out); err != nil {
			fmt.Fprintln(errw, "planwright: live-switch:", err)
			return exitFailed
		}
		return exitOK
	case verb == "checks":
		return usage("checks takes only --root")
	case verb == "review" && len(named) > 1:
		if given, err = verdicts(named[1:]); err != nil {
			return usage(err.Error())
		}
		named = named[:1]
	case verb == "review" && len(named) == 1:
		return usage("a review gives each drawn call's verdict as <id>=<verdict>")
	}
	switch {
	case len(named) != 1:
		return usage("name one slice")
	case isAct && *approval == "":
		return usage("an act names the operator's approval record with --approval")
	case !isAct && *approval != "":
		return usage("--approval goes with on, off or trial")
	}
	slice := named[0]
	if !slices.ContainsFunc(registered, func(s liveswitch.Slice) bool { return s.Name == slice }) {
		return usage(fmt.Sprintf("no slice %q is registered; the registered slices are %s", slice, registeredNames()))
	}
	// A turn reads ctx at every step but the must-allow check, so a signal
	// stops it at the next store write or settings read.
	sig := interrupted(ctx, func(c context.Context) {
		switch verb {
		case "report":
			err = reportTrial(c, clk, *root, *dir, slice, out)
			return
		case "sample":
			err = showSample(c, clk, *root, *dir, slice, out)
			return
		case "review":
			err = reviewSample(c, clk, *root, *dir, slice, given, out)
			return
		case "unjudged":
			err = showUnjudged(c, clk, *root, *dir, slice, out)
			return
		case "slice-report":
			err = printSliceReport(c, clk, *root, *dir, slice, out)
			return
		case "record-report":
			err = recordSliceReport(c, clk, *root, *dir, slice, *filled, out)
			return
		}
		if isAct {
			err = operatorAct(c, clk, *root, *dir, liveswitch.Request{Act: act, Slice: slice, Approval: *approval}, out)
		} else {
			err = coreTurn(c, clk, *root, *dir, slice, out)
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
		Rules:   sliceRules(root),
		Session: thisSession(),
		Host:    hostName(),
		Rulings: readRulings(clk),
	})
	if err != nil {
		return nil, nil, errors.Join(err, s.Close())
	}
	return s, m, nil
}

// coreTurn runs the core's own turn over the slice named, and says what it
// did to its switch and why.
func coreTurn(ctx context.Context, clk clock.Clock, root, dir, slice string, out io.Writer) (err error) {
	s, m, err := openSwitches(ctx, clk, root, dir)
	if err != nil {
		return err
	}
	defer func() { err = errors.Join(err, s.Close()) }()
	o, err := m.Evaluate(ctx, slice)
	line := "not judged this turn"
	switch {
	case len(o.Flips) > 0:
		line = flipped(o.Flips[0])
	case len(o.Raised) > 0:
		line = fmt.Sprintf("raised for Task %s's Awaiting input: %s", o.Raised[0].Task, o.Raised[0].Text)
	case len(o.Waiting) > 0:
		line = "no change: " + o.Waiting[0].Why
	}
	fmt.Fprintf(out, "%s: %s\n", slice, oneLine(line))
	return err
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
// keys that check on. A switch with no check recorded can still be turned off,
// on a record naming noCheck.
func approvedCheck(sw store.Switch, act string) string {
	if sw.Version == "" && act == liveswitch.ActOff {
		return noCheck
	}
	return sw.Version
}

const noCheck = "none"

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
	if r.Commit = approvedCheck(sw, r.Act); r.Commit == "" {
		return fmt.Errorf("slice %s has no check recorded yet, so no approval record can name one; its shadow run records one with its next input, "+
			"or, where a live switch's record was lost, once the switch was turned off", r.Slice)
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
