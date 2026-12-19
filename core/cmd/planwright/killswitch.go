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
// the engine is in shadow or the kill switch is thrown; while the engine is
// live the guard only logs. When the core cannot log, the guard's answer is
// still passed on: the shell path is the one that holds.
func guardCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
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
	input, err := corehook.Read(stdin)
	if err != nil {
		fmt.Fprintln(errw, "planwright: guard:", err)
		return exitFailed
	}
	answer := runGuard(ctx, command, input)
	passed, logged, err := logGuard(ctx, clk, *root, *dir, name, input, answer)
	switch {
	case err != nil && logged:
		fmt.Fprintln(errw, "planwright: guard: the guard's answer is logged, but the routine classes did not load:", err)
	case err != nil:
		fmt.Fprintln(errw, "planwright: guard: the guard's answer is not logged:", err)
	}
	if _, err := out.Write(passed.Stdout); err != nil {
		return exitFailed
	}
	if _, err := errw.Write(passed.Stderr); err != nil {
		return exitFailed
	}
	return passed.Exit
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

// logGuard logs the guard's answer through the hook, and gives the answer to
// pass on; on any failure, the guard's own. logged reports whether the answer
// went into the log, so a policy that did not load beside a logged answer is
// not reported as an unlogged one.
func logGuard(ctx context.Context, clk clock.Clock, root, dir, name string, input []byte, a corehook.GuardAnswer) (passed corehook.GuardAnswer, logged bool, err error) {
	p, err := readPlace(ctx, clk, root, dir)
	if err != nil {
		return a, false, err
	}
	s, err := p.open(ctx, clk)
	if err != nil {
		return a, false, err
	}
	defer s.Close()
	routine, loadErr := policy.Load(ctx, floor.New(), s, root, policy.File(root, filepath.Dir(p.dir)))
	e := engine.New(engine.FloorTier(floor.New()), engine.ParserTier(routine, floor.New()))
	m, err := hookSwitches(root, s, routine)
	if err != nil {
		return a, false, errors.Join(loadErr, err)
	}
	h := &corehook.Hook{Store: s, Verbs: e.Verbs(), Getenv: os.Getenv, Resolve: landing,
		Decide: func(row *call.Session, c call.Call) engine.Decision { return e.Decide(row, c) },
		Live:   &corehook.Live{Switch: m, Version: version + " " + revision() + "; policy " + routine.Digest, Thrown: s.KillSwitchThrown, Current: engineVersion(s)},
	}
	passed, err = h.Guard(ctx, input, name, a)
	if err != nil {
		return a, false, errors.Join(loadErr, err)
	}
	return passed, true, loadErr
}
