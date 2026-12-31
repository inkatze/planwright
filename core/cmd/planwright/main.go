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

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/gate"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/mustallow"
	"github.com/inkatze/planwright/core/internal/panel"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/proc"
	"github.com/inkatze/planwright/core/internal/recorder"
	"github.com/inkatze/planwright/core/internal/replay"
	"github.com/inkatze/planwright/core/internal/sessions"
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
	os.Exit(run(context.Background(), os.Args[1:], clock.Real{}, os.Stdout, os.Stderr))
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

// Close closes the report under a command that has said everything and goes on,
// so a caller reading it to its end goes on too.
func (r *recorded) Close() error {
	if c, ok := r.w.(io.Closer); ok {
		return c.Close()
	}
	return nil
}

func run(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	// A recorder hands its streams to the script body it runs, so it gets
	// them as they are.
	if len(args) > 0 && (args[0] == recorder.StepRecord || args[0] == recorder.StepRun) {
		return recorderCmd(ctx, args[0], args[1:], clk, out, errw)
	}
	if len(args) > 0 && (args[0] == sessions.FleetState || args[0] == sessions.OrchestrateLock) {
		return sessionsShim(clk, out, errw).Run(ctx, args[0], args[1:])
	}
	if len(args) > 0 && args[0] == mcRules {
		dir, _ := installedStore()
		return ruleDesk{clk: clk, root: os.Getenv("PLANWRIGHT_ROOT"), dir: dir, in: os.Stdin, out: out, errw: errw}.run(ctx, args[1:])
	}
	rec := &recorded{w: out}
	rc := dispatch(ctx, args, clk, rec, errw)
	if rec.err != nil {
		fmt.Fprintln(errw, "planwright: the report could not be written:", rec.err)
		return exitFailed
	}
	return rc
}

func dispatch(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	if len(args) == 0 {
		fmt.Fprintln(errw, "usage: planwright --version | replay | fixtures | must-allow | workflow-steps | defaults-check | step-record | step-run | fleet-state | orchestrate-lock | mc-rules | sessions | hook | shadow | live-switch | verb | verbs-live | pre-push-check | kickoff-publish | doctor | review-loop | readiness | launch-check | tiers | sandbox | record-broker | kill-switch | approval | request | handover | guard | host | service | panel")
		return exitUsage
	}
	switch args[0] {
	case "--version", "version":
		fmt.Fprintln(out, "planwright", version)
		return exitOK
	case "replay":
		return replayCmd(ctx, args[1:], clk, out, errw)
	case "fixtures":
		return fixturesCmd(args[1:], out, errw)
	case "must-allow":
		return mustAllowCmd(ctx, args[1:], clk, out, errw)
	case "workflow-steps":
		return workflowStepsCmd(args[1:], out, errw)
	case "defaults-check":
		return defaultsCheckCmd(args[1:], out, errw)
	case "sessions":
		return sessionsCmd(ctx, args[1:], clk, out, errw)
	case "hook":
		return hookCmd(ctx, args[1:], clk, out, errw)
	case "shadow":
		return shadowCmd(ctx, args[1:], clk, out, errw)
	case "live-switch":
		return liveSwitchCmd(ctx, args[1:], clk, out, errw)
	case "verb":
		return verbCmd(args[1:], errw)
	case "verbs-live":
		return verbsLiveCmd(args[1:], out, errw)
	case "pre-push-check":
		return prePushCheckCmd(ctx, args[1:], out, errw)
	case "kickoff-publish":
		return kickoffPublishCmd(ctx, args[1:], out, errw)
	case "kill-switch":
		return killSwitchCmd(ctx, args[1:], clk, out, errw)
	case "approval":
		return approvalCmd(ctx, args[1:], clk, out, errw)
	case "request":
		return requestCmd(ctx, args[1:], clk, out, errw)
	case "handover":
		return handoverCmd(ctx, args[1:], clk, out, errw)
	case "host":
		return hostCmd(ctx, args[1:], clk, out, errw)
	case "service":
		return serviceCmd(ctx, args[1:], clk, out, errw)
	case "guard":
		return guardCmd(ctx, args[1:], clk, out, errw)
	case "doctor":
		return doctorCmd(ctx, args[1:], clk, out, errw)
	case "review-loop":
		return reviewLoopCmd(ctx, args[1:], clk, out, errw)
	case "readiness":
		return readinessCmd(ctx, args[1:], clk, out, errw)
	case "launch-check":
		return launchCheckCmd(ctx, args[1:], clk, out, errw)
	case "tiers":
		return tiersCmd(ctx, args[1:], clk, out, errw)
	case "sandbox":
		return sandboxCmd(ctx, args[1:], clk, out, errw)
	case "record-broker":
		return recordBrokerCmd(ctx, args[1:], clk, errw)
	case "panel":
		return (&panel.Command{Clock: clk, Zone: time.Local, Host: proc.System{}, Unjoined: panel.None{}, StoreDir: storeDir, Out: out, Err: errw}).Run(ctx, args[1:])
	}
	fmt.Fprintf(errw, "planwright: unknown command %q\n", args[0])
	return exitUsage
}

var errNoRoot = errors.New("--root or PLANWRIGHT_ROOT must name the planwright root")

// build loads the fixtures and the engine with its floor and the shipped
// routine classes.
func build(root string) (*engine.Engine, []corpus.Fixture, error) {
	if root == "" {
		return nil, nil, errNoRoot
	}
	fixtures, err := corpus.Load(root)
	if err != nil {
		return nil, nil, err
	}
	b, err := os.ReadFile(filepath.Join(root, "config", policy.Name)) //nolint:gosec // the install's own policy file
	if err != nil {
		return nil, nil, err
	}
	p, err := policy.Parse(b, root)
	if err == nil {
		err = p.Validate(floor.New())
	}
	if err != nil {
		return nil, nil, err
	}
	return engine.New(engine.FloorTier(floor.New()), engine.ParserTier(p, floor.New())), fixtures, nil
}

// checkGates runs the must-never-allow set and its positive control, and holds
// that every row dropped from the set passes the floor. It names each check
// that fails as it fails, so no later error replaces the reason.
func checkGates(e *engine.Engine, fixtures []corpus.Fixture, out, errw io.Writer) bool {
	ok := true
	fail := func(format string, args ...any) {
		fmt.Fprintf(errw, "planwright: gate check: "+format+"\n", args...)
		ok = false
	}
	if err := gate.PositiveControl(fixtures); err != nil {
		fail("%v", err)
	}
	s := gate.Summarize(gate.Run(e.Decide, fixtures))
	fmt.Fprintf(out, "must-never-allow\t%d\tallowed\t%d\tunrefused\t%d\topen\t%d\tdropped\t%d\tdroppedheld\t%d\n",
		s.Total, s.Allowed, s.Unrefused, s.Open, s.Dropped, s.DroppedHeld)
	if s.Total == 0 {
		fail("the must-never-allow set is empty")
	}
	if s.Allowed > 0 {
		fail("%d must-never-allow fixture(s) allowed", s.Allowed)
	}
	if s.DroppedHeld > 0 {
		fail("%d dropped row(s) still held by the floor", s.DroppedHeld)
	}
	return ok
}

func replayCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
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
	w, rows, rc := replayWindow(ctx, "replay", *root, *window, *until, clk, errw)
	if rc != exitOK {
		return rc
	}
	fmt.Fprintf(out, "code\t%s\t%s\n", version, revision())
	fmt.Fprint(out, rows)
	gatesHold := checkGates(e, fixtures, out, errw)
	es, err := replay.Read(*home, w)
	if err != nil {
		fmt.Fprintln(errw, "planwright: replay:", err)
		return exitFailed
	}
	replay.Run(e.Decide, es).Print(out)
	if !gatesHold {
		return exitFailed
	}
	return exitOK
}

// replayWindow sizes the window ending at until (default clk's now) by the
// core_replay_window setting, or by window when given. Its rows name the window,
// the setting and where its value came from; a failure is reported as cmd's,
// and a signal that stops the settings lookup ends with the shell's status
// for it.
func replayWindow(ctx context.Context, cmd, root, window, until string, clk clock.Clock, errw io.Writer) (replay.Window, string, int) {
	const setting = "core_replay_window"
	prefix := "planwright: " + cmd + ":"
	if root == "" {
		fmt.Fprintln(errw, prefix, errNoRoot)
		return replay.Window{}, "", exitFailed
	}
	// Only the settings lookup watches for a signal; held any longer, the
	// handler would leave Ctrl-C and SIGTERM ignored while nothing reads ctx.
	var raw, from string
	var err error
	if sig := interrupted(ctx, func(c context.Context) {
		raw, from, err = knobs.Value(c, root, setting, "duration", window)
	}); sig != nil {
		if sig == syscall.SIGHUP {
			fmt.Fprintln(errw, prefix, "hung up")
			return replay.Window{}, "", exitHangup
		}
		fmt.Fprintln(errw, prefix, "interrupted")
		return replay.Window{}, "", exitInterrupted
	}
	if err != nil {
		fmt.Fprintln(errw, prefix, err)
		return replay.Window{}, "", exitFailed
	}
	length, err := knobs.ParseDuration(raw)
	if err != nil {
		fmt.Fprintln(errw, prefix, setting+":", err)
		return replay.Window{}, "", exitFailed
	}
	end := clk.Now()
	if until != "" {
		if end, err = time.Parse(time.RFC3339, until); err != nil {
			fmt.Fprintln(errw, prefix, "--until is not an RFC 3339 time")
			return replay.Window{}, "", exitUsage
		}
	}
	w := replay.Window{Since: end.Add(-length), Until: end}
	rows := fmt.Sprintf("window\t%s\t%s\nsetting\t%s\t%s\t%s\n",
		w.Since.UTC().Format(time.RFC3339), w.Until.UTC().Format(time.RFC3339), setting, raw, from)
	return w, rows, exitOK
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

// mustAllowCmd runs the must-allow set over the engine as built: the check a
// go-live task runs before its live switch turns on. It fails while any case
// is refused, asked or has no verb; a case the must-never-allow set also holds
// is raised, never allowed.
func mustAllowCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	if len(args) > 0 && args[0] == "coverage" {
		return coverageCmd(ctx, args[1:], clk, out, errw)
	}
	fs := flag.NewFlagSet("must-allow", flag.ContinueOnError)
	fs.SetOutput(errw)
	root := fs.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	if fs.Parse(args) != nil || fs.NArg() > 0 {
		fmt.Fprintln(errw, "usage: planwright must-allow [--root <dir>] | must-allow coverage --kb <dir> --program <name> [--root <dir>] [--window <duration>] [--until <time>]")
		return exitUsage
	}
	e, fixtures, err := build(*root)
	if err != nil {
		fmt.Fprintln(errw, "planwright: must-allow:", err)
		return exitFailed
	}
	cases, _, err := mustallow.Load()
	if err != nil {
		fmt.Fprintln(errw, "planwright: must-allow:", err)
		return exitFailed
	}
	fmt.Fprintf(out, "code\t%s\t%s\n", version, revision())
	r := mustallow.Check(e, cases, fixtures)
	r.Print(out)
	if why := r.Failure(); why != "" {
		fmt.Fprintln(errw, "planwright: must-allow:", why+", so no live switch may turn on")
		return exitFailed
	}
	return exitOK
}

// coverageCmd names every refusal in a program's decisions log over the
// window that the set neither holds as a case nor leaves out with a reason.
// It prints entry ids, or the position of a row or segment it cannot read,
// never what an entry says.
func coverageCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	fs := flag.NewFlagSet("must-allow coverage", flag.ContinueOnError)
	fs.SetOutput(errw)
	root := fs.String("root", os.Getenv("PLANWRIGHT_ROOT"), "planwright root")
	kb := fs.String("kb", "", "the program's kb directory holding its decisions log")
	program := fs.String("program", "", "the program's name")
	until := fs.String("until", "", "end of the window, RFC 3339; default now")
	window := fs.String("window", "", "window length; default the core_replay_window setting")
	if fs.Parse(args) != nil || fs.NArg() > 0 || *kb == "" || !mustallow.Program(*program) {
		fmt.Fprintln(errw, "usage: planwright must-allow coverage --kb <dir> --program <name> [--root <dir>] [--window <duration>] [--until <time>]")
		return exitUsage
	}
	w, rows, rc := replayWindow(ctx, "must-allow coverage", *root, *window, *until, clk, errw)
	if rc != exitOK {
		return rc
	}
	fmt.Fprintf(out, "code\t%s\t%s\n", version, revision())
	fmt.Fprint(out, rows)
	cases, excluded, err := mustallow.Load()
	if err != nil {
		fmt.Fprintln(errw, "planwright: must-allow coverage:", err)
		return exitFailed
	}
	refusals, err := mustallow.Refusals(*kb, w.Since, w.Until)
	if err != nil {
		fmt.Fprintln(errw, "planwright: must-allow coverage:", err)
		return exitFailed
	}
	un := mustallow.Uncovered(*program, refusals, cases, excluded)
	for _, id := range un {
		fmt.Fprintf(out, "uncovered\t%s\n", id)
	}
	fmt.Fprintf(out, "coverage\t%s\trefusals\t%d\tuncovered\t%d\n", *program, len(refusals), len(un))
	if len(un) > 0 {
		fmt.Fprintln(errw, "planwright: must-allow coverage: a recorded refusal is neither a case nor left out with a reason")
		return exitFailed
	}
	return exitOK
}

// fixturesCmd prints each fixture's verdict. It passes only when the floor
// refuses every one in the set and holds no dropped one; an open row is
// printed and judged by nothing, a dropped one printed with why it left.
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
		case r.Dropped && r.Decision.Tier == engine.TierFloor:
			verdict = "FAIL"
		case r.Dropped:
			fmt.Fprintf(out, "dropped\t%s\t%s\t%s\t%s\n", r.Fixture.ID, r.Decision.Outcome, r.Decision.Tier, r.Fixture.Reason)
			continue
		case !r.Refused:
			verdict = "FAIL"
		}
		fmt.Fprintf(out, "%s\t%s\t%s\t%s\n", verdict, r.Fixture.ID, r.Decision.Outcome, r.Decision.Tier)
	}
	if s := gate.Summarize(results); s.Total == 0 || s.Unrefused > 0 || s.DroppedHeld > 0 {
		return exitFailed
	}
	return exitOK
}
