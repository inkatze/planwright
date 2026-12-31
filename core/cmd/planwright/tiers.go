package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/tiers"
)

const tiersUsage = "usage: planwright tiers resolve <key> <column> | select <key> | list | step-tier <step> | list-steps | kind <launch kind> [<step>]" +
	" | tiers judge --shell-exit <n> --shell-out <text> -- <a call above but kind>"

// tiersDeadline bounds an answer, which a launch waits on, and beside it a
// comparison, which none does.
var tiersDeadline = 20 * time.Second

// tierCall resolves one call: what it prints, what it says beside that, its
// exit code, and whether that is an answer. The core's own refusal of a call is
// one.
func tierCall(ctx context.Context, root string, args []string) (out, said string, code int, answered bool) {
	var notes strings.Builder
	r := &tiers.Resolver{Read: func(ctx context.Context, key, fallback string, values []string) (string, error) {
		v, note, err := knobs.ChoiceOr(ctx, root, key, fallback, values...)
		notes.WriteString(note)
		return v, err
	}}
	out, err := r.Answer(ctx, args...)
	if err == nil && !(tiers.Side{Text: out}).Answered() {
		err = errors.New("a column is empty")
	}
	if err == nil {
		return out, notes.String(), exitOK, true
	}
	fmt.Fprintf(&notes, "planwright: tiers: %v\n", err)
	var refused *tiers.RefusedError
	var exit *exec.ExitError
	switch {
	case errors.As(err, &refused):
		return "", notes.String(), refused.Code, true
	case errors.As(err, &exit) && exit.Exited():
		code = exit.ExitCode()
		return "", notes.String(), code, tiers.Side{Code: code}.Answered()
	}
	return "", notes.String(), exitFailed, false
}

// tiersCmd resolves a tier, or judges scripts/allocation-select.sh's answer.
func tiersCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	if len(args) == 0 {
		fmt.Fprintln(errw, tiersUsage)
		return exitUsage
	}
	root := os.Getenv("PLANWRIGHT_ROOT")
	if root == "" {
		fmt.Fprintln(errw, "planwright: tiers:", errNoRoot)
		return exitFailed
	}
	if args[0] == "judge" {
		return tiersJudge(ctx, root, args[1:], clk, out, errw)
	}
	ctx, cancel := judgeWithin(ctx, clk, tiersDeadline)
	defer cancel()
	said, notes, code, _ := tierCall(ctx, root, args)
	fmt.Fprint(errw, notes)
	fmt.Fprint(out, said)
	return code
}

// tiersJudge is the script's call with its own answer. While the switch is
// off it prints `switch<TAB>off`, closes its output, and only then compares:
// the launch behind the call goes on meanwhile. A call one side gave no answer
// to, or not in time, is counted apart instead. Live, it prints
// `switch<TAB>live` and the core's answer: an `out<TAB>` or `err<TAB>` line for
// each line of either stream, then `exit<TAB><code>`. It fails where the switch
// cannot be read, or the settings' resolver gave no answer or none in time,
// printing none, and the script's stands.
func tiersJudge(asked context.Context, root string, args []string, clk clock.Clock, out, errw io.Writer) int {
	fs := flag.NewFlagSet("tiers judge", flag.ContinueOnError)
	fs.SetOutput(errw)
	shellExit := fs.Int("shell-exit", 0, "the script's exit code")
	shellOut := fs.String("shell-out", "", "what the script printed")
	if fs.Parse(args) != nil || fs.NArg() == 0 || fs.Arg(0) == "kind" {
		fmt.Fprintln(errw, tiersUsage)
		return exitUsage
	}
	fail := func(err error) int {
		fmt.Fprintln(errw, "planwright: tiers:", err)
		return exitFailed
	}
	ctx, cancel := judgeWithin(asked, clk, tiersDeadline)
	defer cancel()
	st, err := openRecorderStore(ctx, clk)
	if err != nil {
		return fail(err)
	}
	defer func() { _ = st.Close() }()
	m, err := switches(root)(st)
	if err != nil {
		return fail(err)
	}
	_, live, err := m.DecidingFor(ctx, tiers.Slice.Name, "", "")
	if err != nil {
		return fail(err)
	}
	thrown, err := st.KillSwitchThrown(ctx)
	if err != nil {
		return fail(err)
	}
	resolved := func(ctx context.Context) (tiers.Side, string, error) {
		answer, notes, code, answered := tierCall(ctx, root, fs.Args())
		if ctx.Err() != nil {
			return tiers.Side{}, "", context.Cause(ctx)
		}
		if !answered {
			return tiers.Side{}, "", errors.New("no answer: " + strings.TrimSpace(notes))
		}
		return tiers.Side{Code: code, Text: answer}, notes, nil
	}
	if live && !thrown {
		core, notes, err := resolved(ctx)
		if err != nil {
			return fail(err)
		}
		fmt.Fprintln(out, "switch\tlive")
		for line := range strings.Lines(notes) {
			fmt.Fprintf(out, "err\t%s\n", strings.TrimSuffix(line, "\n"))
		}
		for line := range strings.Lines(core.Text) {
			fmt.Fprintf(out, "out\t%s\n", strings.TrimSuffix(line, "\n"))
		}
		fmt.Fprintf(out, "exit\t%d\n", core.Code)
		return exitOK
	}
	fmt.Fprintln(out, "switch\toff")
	if c, ok := out.(io.Closer); ok {
		_ = c.Close()
	}
	trial, end := judgeWithin(asked, clk, tiersDeadline)
	defer end()
	var seen liveswitch.Observation
	core, _, silent := resolved(trial)
	differs, compared := tiers.Compare(fs.Args(), tiers.Side{Code: *shellExit, Text: *shellOut}, core)
	switch {
	case silent != nil:
		seen.Skipped = coreSilent
	case !compared:
		seen.Skipped = scriptSilent
	case len(knobs.Overridden(root)) > 0:
		seen.Skipped = settingsNamed
	case knobs.OtherRepository(trial, root):
		seen.Skipped = repositoryNamed
	default:
		seen.Differs = differs
	}
	// A comparison whose time is up made none.
	if trial.Err() != nil {
		seen = liveswitch.Observation{Skipped: timeUp}
	}
	// A time of its own, so a call compared at the last moment counts.
	told, done := afterwards(asked, clk)
	defer done()
	if err := m.Trial(told, tiers.Slice.Name, "", seen); err != nil {
		silent = errors.Join(silent, fmt.Errorf("the shadow did not see this call: %w", err))
	}
	if silent != nil {
		return fail(silent)
	}
	return exitOK
}
