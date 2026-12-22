package main

import (
	"bytes"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	corehook "github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/store"
)

const killSwitchUsage = "usage: planwright kill-switch status | throw|reset --approval <record> --commit <sha> [--store <dir>] [--root <dir>]"

// killSwitchCmd reads or moves the kill switch. A throw or a reset happens
// only on the operator's approval record naming it and the commit.
func killSwitchCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	if len(args) == 0 {
		fmt.Fprintln(errw, killSwitchUsage)
		return exitUsage
	}
	act := args[0]
	flags := flag.NewFlagSet("kill-switch", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	approval := flags.String("approval", "", "the operator's approval record")
	commit := flags.String("commit", "", "the commit the record names")
	if err := flags.Parse(args[1:]); err != nil || flags.NArg() > 0 || (act != "status" && act != "throw" && act != "reset") {
		fmt.Fprintln(errw, killSwitchUsage)
		return exitUsage
	}
	// A store that is not there is never made here: at rest would be a state
	// no store holds.
	if *dir == "" {
		var err error
		if *dir, err = installedStore(); err != nil {
			fmt.Fprintln(errw, "planwright: kill-switch:", err)
			return exitFailed
		}
	}
	if err := store.Present(*dir); err != nil {
		fmt.Fprintln(errw, "planwright: kill-switch:", err)
		return exitFailed
	}
	s, err := openStore(ctx, clk, *root, *dir)
	if err != nil {
		fmt.Fprintln(errw, "planwright: kill-switch:", err)
		return exitFailed
	}
	defer s.Close()
	switch act {
	case "throw":
		err = s.ThrowKillSwitch(ctx, *approval, *commit)
	case "reset":
		err = s.ResetKillSwitch(ctx, *approval, *commit)
	}
	if err != nil {
		fmt.Fprintln(errw, "planwright: kill-switch:", err)
		return exitFailed
	}
	thrown, err := s.KillSwitchThrown(ctx)
	if err != nil {
		fmt.Fprintln(errw, "planwright: kill-switch:", err)
		return exitFailed
	}
	state := "at-rest"
	if thrown {
		state = "thrown"
	}
	fmt.Fprintf(out, "kill-switch\t%s\n", state)
	return exitOK
}

const guardUsage = "usage: planwright guard <name> [--store <dir>] [--root <dir>] -- <command> [<arg>...]"

// guardCmd runs one shell guard on the hook payload and logs its answer
// beside the engine's. The guard's answer is passed on as it gave it while
// the engine is in shadow, its switch was turned for another build or
// policy, no policy could be read, or the kill switch is thrown; while the
// engine is live the guard only logs. When the core fails before it can tell
// which of the two holds, the guard's answer is passed on; a log write that
// fails after that changes no answer. The guard reads the whole payload, and
// runs on what was read when the rest cannot be; the answer goes out before
// the log is written.
func guardCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	start := clk.Now()
	if len(args) == 0 {
		fmt.Fprintln(errw, guardUsage)
		return exitUsage
	}
	name := args[0]
	flags := flag.NewFlagSet("guard", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory; default the installed executable's")
	if err := flags.Parse(args[1:]); err != nil || flags.NArg() == 0 {
		fmt.Fprintln(errw, guardUsage)
		return exitUsage
	}
	command := flags.Args()
	input, err := io.ReadAll(stdin)
	if err != nil {
		fmt.Fprintln(errw, "planwright: guard: the payload was not read whole:", err)
	}
	answer := runGuard(ctx, command, input)
	rc, answered := exitFailed, false
	passOn := func(passed corehook.GuardAnswer) {
		answered = true
		rc = passed.Exit
		if _, err := out.Write(passed.Stdout); err != nil {
			rc = exitFailed
		}
		if _, err := errw.Write(passed.Stderr); err != nil {
			rc = exitFailed
		}
	}
	logged, err := logGuard(ctx, clk, start, *root, *dir, name, input[:min(len(input), corehook.MaxPayload)], answer, passOn)
	if !answered {
		passOn(answer)
	}
	switch {
	case err != nil && logged:
		fmt.Fprintln(errw, "planwright: guard: the guard's answer is logged, but the routine classes did not load:", err)
	case err != nil:
		fmt.Fprintln(errw, "planwright: guard: the guard's answer is not logged:", err)
	}
	return rc
}

// runGuard runs the guard with the payload on its standard input. A guard
// that cannot be run answers as a failed one.
func runGuard(ctx context.Context, command []string, input []byte) corehook.GuardAnswer {
	var o, e bytes.Buffer
	cmd := exec.CommandContext(ctx, command[0], command[1:]...) //nolint:gosec // the guard the hook entry names
	cmd.Stdin, cmd.Stdout, cmd.Stderr = bytes.NewReader(input), &o, &e
	err := cmd.Run()
	a := corehook.GuardAnswer{Stdout: o.Bytes(), Stderr: e.Bytes()}
	var exit *exec.ExitError
	switch {
	case errors.As(err, &exit):
		a.Exit = exit.ExitCode()
	case err != nil:
		a.Exit = exitFailed
		a.Stderr = append(a.Stderr, []byte("planwright: guard: "+err.Error()+"\n")...)
	}
	return a
}

// logGuard logs the guard's answer through the hook, which passes on the
// answer to give before it logs; a failure before then leaves the guard's own
// to the caller. The input is cut where the hook's own read cuts it, so the
// entry is of the call the engine judged. logged reports whether the answer
// went into the log, so a policy that did not load beside a logged answer is
// not reported as an unlogged one.
func logGuard(ctx context.Context, clk clock.Clock, start time.Time, root, dir, name string, input []byte, a corehook.GuardAnswer, passOn func(corehook.GuardAnswer)) (logged bool, err error) {
	p, err := readPlace(ctx, clk, root, dir)
	if err != nil {
		return false, err
	}
	ctx, stop := clock.Within(ctx, clk, start.Add(p.limit+callMargin).Sub(clk.Now()))
	defer stop()
	s, err := p.open(ctx, clk)
	if err != nil {
		return false, err
	}
	defer s.Close()
	routine, loadErr := policy.Load(ctx, floor.New(), s, root, policy.File(root, filepath.Dir(p.dir)))
	e := engine.New(engine.FloorTier(floor.New()), engine.ParserTier(routine, floor.New()))
	m, err := hookSwitches(root, s, routine)
	if err != nil {
		return false, errors.Join(loadErr, err)
	}
	h := &corehook.Hook{Store: s, Verbs: e.Verbs(), Getenv: os.Getenv, Resolve: landing,
		Decide: func(row *call.Session, c call.Call) engine.Decision { return e.Decide(row, c) },
		Live:   &corehook.Live{Switch: m, Version: runningEngine(routine), Thrown: s.KillSwitchThrown, Current: engineVersion(s)},
		PassOn: passOn,
	}
	if _, err := h.Guard(ctx, input, name, a); err != nil {
		return false, errors.Join(loadErr, err)
	}
	return true, errors.Join(loadErr, routine.Keep(ctx, s))
}
