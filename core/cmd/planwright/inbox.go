package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/store"
)

// doctorFailures prints each core verb the harness keeps refusing for a kind
// of session in a program, open until the verb next succeeds for that kind
// there: failure, the program ("-" for none), the kind, the verb, when it was
// first refused and how often. With none open it prints "failures none".
func doctorFailures(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	flags := flag.NewFlagSet("doctor failures", flag.ContinueOnError)
	flags.SetOutput(errw)
	root := flags.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	dir := flags.String("store", "", "the store's directory")
	if flags.Parse(args) != nil || flags.NArg() > 0 || *dir == "" {
		fmt.Fprintln(errw, "usage: planwright doctor failures --store <dir> [--root <dir>]")
		return exitUsage
	}
	fail := func(err error) int {
		fmt.Fprintln(errw, "planwright: doctor failures:", err)
		return exitFailed
	}
	if err := store.Present(*dir); err != nil {
		return fail(err)
	}
	s, err := openStore(ctx, clk, *root, *dir)
	if err != nil {
		return fail(err)
	}
	fs, err := s.VerbFailures(ctx)
	if err = errors.Join(err, s.Close()); err != nil {
		return fail(err)
	}
	if len(fs) == 0 {
		fmt.Fprintln(out, "failures\tnone")
	}
	for _, f := range fs {
		program := f.Program
		if program == "" {
			program = "-"
		}
		fmt.Fprintf(out, "failure\t%s\t%s\t%s\t%s\t%d\n", program, f.Kind, f.Verb, f.Since.Format(time.RFC3339), f.Refusals)
	}
	return exitOK
}
