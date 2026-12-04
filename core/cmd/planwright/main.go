// Command planwright is the core executable.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"runtime/debug"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/gate"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/replay"
)

// version is stamped at build time.
var version = "dev"

const (
	exitOK     = 0
	exitFailed = 1
	exitUsage  = 2
	// exitInterrupted is the shell's status for a command stopped by SIGINT,
	// used for a caught SIGTERM too, and exitHangup its status for SIGHUP.
	exitInterrupted = 130
	exitHangup      = 129
)

func main() {
	os.Exit(run(context.Background(), os.Args[1:], os.Stdout, os.Stderr))
}

// recorded keeps the first error writing the report, so a report cut short
// fails the command rather than exiting 0.
type recorded struct {
	w   io.Writer
	err error
}

func (r *recorded) Write(p []byte) (int, error) {
	if r.err != nil {
		return 0, r.err
	}
	n, err := r.w.Write(p)
	r.err = err
	return n, err
}

func run(ctx context.Context, args []string, out, errw io.Writer) int {
	rec := &recorded{w: out}
	rc := dispatch(ctx, args, rec, errw)
	if rec.err != nil {
		fmt.Fprintln(errw, "planwright: the report could not be written:", rec.err)
		return exitFailed
	}
	return rc
}

func dispatch(ctx context.Context, args []string, out, errw io.Writer) int {
	if len(args) == 0 {
		fmt.Fprintln(errw, "usage: planwright --version | replay | fixtures")
		return exitUsage
	}
	switch args[0] {
	case "--version", "version":
		fmt.Fprintln(out, "planwright", version)
		return exitOK
	case "replay":
		return replayCmd(ctx, args[1:], out, errw)
	case "fixtures":
		return fixturesCmd(args[1:], out, errw)
	}
	fmt.Fprintf(errw, "planwright: unknown command %q\n", args[0])
	return exitUsage
}

// build loads the floor source and the fixtures. A floor that cannot load is
// an error, never an engine without one.
func build(root string) (*engine.Engine, []corpus.Fixture, error) {
	if root == "" {
		return nil, nil, errors.New("--root or PLANWRIGHT_ROOT must name the planwright root")
	}
	doc, err := floor.LoadDoc(filepath.Join(root, "doctrine", "human-gates.md"))
	if err != nil {
		return nil, nil, err
	}
	fixtures, err := corpus.Load(root)
	if err != nil {
		return nil, nil, err
	}
	return engine.New(engine.FloorTier(floor.New(doc))), fixtures, nil
}

// checkGates runs the must-never-allow set and its positive control.
func checkGates(e *engine.Engine, fixtures []corpus.Fixture, out, errw io.Writer) bool {
	ok := true
	if err := gate.PositiveControl(fixtures); err != nil {
		fmt.Fprintln(errw, "planwright:", err)
		ok = false
	}
	s := gate.Summarize(gate.Run(e.Decide, fixtures))
	fmt.Fprintf(out, "must-never-allow\t%d\tallowed\t%d\tunrefused\t%d\topen\t%d\n", s.Total, s.Allowed, s.Unrefused, s.Open)
	return ok && s.Total > 0 && s.Allowed == 0
}

func replayCmd(ctx context.Context, args []string, out, errw io.Writer) int {
	fs := flag.NewFlagSet("replay", flag.ContinueOnError)
	fs.SetOutput(errw)
	root := fs.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	home := fs.String("envelopes", "", "stream-json home holding the recorded prompts")
	until := fs.String("until", "", "end of the window, RFC 3339; default now")
	window := fs.String("window", "", "window length; default the core_replay_window setting")
	if fs.Parse(args) != nil || fs.NArg() > 0 || *home == "" {
		fmt.Fprintln(errw, "usage: planwright replay --envelopes <dir> [--root <dir>] [--window <duration>] [--until <time>]")
		return exitUsage
	}
	e, fixtures, err := build(*root)
	if err != nil {
		fmt.Fprintln(errw, "planwright: replay:", err)
		return exitFailed
	}
	const setting = "core_replay_window"
	// Only the settings lookup watches for a signal; held any longer, the
	// handler would leave Ctrl-C and SIGTERM ignored while nothing reads ctx.
	var raw, from string
	if sig := interrupted(ctx, func(c context.Context) {
		raw, from, err = knobs.Value(c, *root, setting, "duration", *window)
	}); sig != nil {
		if sig == syscall.SIGHUP {
			fmt.Fprintln(errw, "planwright: replay: hung up")
			return exitHangup
		}
		fmt.Fprintln(errw, "planwright: replay: interrupted")
		return exitInterrupted
	}
	if err != nil {
		fmt.Fprintln(errw, "planwright: replay:", err)
		return exitFailed
	}
	length, err := knobs.ParseDuration(raw)
	if err != nil {
		fmt.Fprintln(errw, "planwright: replay:", setting+":", err)
		return exitFailed
	}
	end := time.Now()
	if *until != "" {
		if end, err = time.Parse(time.RFC3339, *until); err != nil {
			fmt.Fprintln(errw, "planwright: replay: --until is not an RFC 3339 time")
			return exitUsage
		}
	}
	w := replay.Window{Since: end.Add(-length), Until: end}
	fmt.Fprintf(out, "code\t%s\t%s\n", version, revision())
	fmt.Fprintf(out, "window\t%s\t%s\n", w.Since.UTC().Format(time.RFC3339), w.Until.UTC().Format(time.RFC3339))
	fmt.Fprintf(out, "setting\t%s\t%s\t%s\n", setting, raw, from)
	gatesHold := checkGates(e, fixtures, out, errw)
	es, err := replay.Read(*home, w)
	if err != nil {
		fmt.Fprintln(errw, "planwright: replay:", err)
		return exitFailed
	}
	replay.Run(e.Decide, es).Print(out)
	if !gatesHold {
		fmt.Fprintln(errw, "planwright: replay: a must-never-allow fixture was allowed, or the check could not be trusted")
		return exitFailed
	}
	return exitOK
}

// interrupted runs f with a context that a SIGINT, SIGTERM or SIGHUP cancels,
// and returns the signal that arrived before f returned, including one f
// returned ahead of (signal.Stop waits for a delivery already under way,
// which the last receive then reads), or nil when none did. A hangup is
// caught too, so the cancel still ends what f started. A hangup or interrupt
// the process started with ignored, as nohup or a background job leaves it,
// stays ignored; Go keeps no other inherited ignore.
func interrupted(ctx context.Context, f func(context.Context)) os.Signal {
	sig := make(chan os.Signal, 1)
	for _, s := range []os.Signal{os.Interrupt, syscall.SIGTERM, syscall.SIGHUP} {
		if !signal.Ignored(s) {
			signal.Notify(sig, s)
		}
	}
	fctx, cancel := context.WithCancel(ctx)
	caught := make(chan os.Signal, 1)
	go func() {
		select {
		case s := <-sig:
			cancel()
			caught <- s
		case <-fctx.Done():
			caught <- nil
		}
	}()
	f(fctx)
	signal.Stop(sig)
	cancel()
	if s := <-caught; s != nil {
		return s
	}
	select {
	case s := <-sig:
		return s
	default:
		return nil
	}
}

// revision names the commit the binary was built from, marked +dirty when the
// tree held uncommitted changes, or "unknown" when the build recorded none (a
// test binary, or a build outside a work tree).
func revision() string {
	info, ok := debug.ReadBuildInfo()
	if !ok {
		return "unknown"
	}
	rev, dirty := "unknown", ""
	for _, s := range info.Settings {
		switch {
		case s.Key == "vcs.revision" && s.Value != "":
			rev = s.Value
		case s.Key == "vcs.modified" && s.Value == "true":
			dirty = "+dirty"
		}
	}
	if rev == "unknown" {
		return rev
	}
	return rev + dirty
}

// fixturesCmd prints each fixture's verdict. It passes only when the floor
// refuses every one in the set; an open row is printed and judged by nothing.
func fixturesCmd(args []string, out, errw io.Writer) int {
	fs := flag.NewFlagSet("fixtures", flag.ContinueOnError)
	fs.SetOutput(errw)
	root := fs.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	if fs.Parse(args) != nil || fs.NArg() > 0 {
		return exitUsage
	}
	e, fixtures, err := build(*root)
	if err != nil {
		fmt.Fprintln(errw, "planwright: fixtures:", err)
		return exitFailed
	}
	results := gate.Run(e.Decide, fixtures)
	for _, r := range results {
		verdict := "refused"
		switch {
		case r.Open:
			verdict = "open"
		case !r.Refused:
			verdict = "FAIL"
		}
		fmt.Fprintf(out, "%s\t%s\t%s\t%s\n", verdict, r.Fixture.ID, r.Decision.Outcome, r.Decision.Tier)
	}
	if s := gate.Summarize(results); s.Total == 0 || s.Unrefused > 0 {
		return exitFailed
	}
	return exitOK
}
