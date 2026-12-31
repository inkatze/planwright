package main

import (
	"cmp"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/tiers"
)

const tiersUsage = "usage: planwright tiers resolve <key> <column> | select <key> | list | step-tier <step> | list-steps | kind <launch kind> [<step>]" +
	" | tiers judge --shell-exit <n> --shell-out <text> -- <a call above but kind>"

// tiersDeadline bounds a judgement, which a launch waits on.
var tiersDeadline = 20 * time.Second

// The exits by which the settings' resolver answers without a value: a broken
// shared setting, and a broken install. Any other is of a shell that could not
// run it, or of something it ran that died.
const (
	resolverRefused = 4
	resolverBroken  = 5
)

// answers says whether a side that ended on code, printing text, answered:
// with a whole tier, or with one of the resolver's refusals. A side that did
// not is never compared, only counted apart. The core's own refusal of a call, which tierCall
// knows by its type, is an answer too.
func answers(code int, text string) bool {
	switch code {
	case exitOK:
		for line := range strings.SplitSeq(strings.TrimSuffix(text, "\n"), "\n") {
			if slices.Contains(strings.Split(line, "\t"), "") {
				return false
			}
		}
		return true
	case resolverRefused, resolverBroken:
		return true
	}
	return false
}

// tierCall resolves one call: what it prints, what it says beside that, its
// exit code, and whether that is an answer.
func tierCall(ctx context.Context, root string, args []string) (out, said string, code int, answered bool) {
	var notes strings.Builder
	r := &tiers.Resolver{Read: func(ctx context.Context, key, fallback string, values []string) (string, error) {
		v, note, err := knobs.ChoiceOr(ctx, root, key, fallback, values...)
		notes.WriteString(note)
		return v, err
	}}
	out, err := r.Answer(ctx, args...)
	if err == nil {
		return out, notes.String(), exitOK, answers(exitOK, out)
	}
	fmt.Fprintf(&notes, "planwright: tiers: %v\n", err)
	var refused *tiers.RefusedError
	var exit *exec.ExitError
	switch {
	case errors.As(err, &refused):
		return "", notes.String(), refused.Code, true
	case errors.As(err, &exit) && exit.Exited():
		code = exit.ExitCode()
		return "", notes.String(), code, answers(code, "")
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
	said, notes, code, _ := tierCall(ctx, root, args)
	fmt.Fprint(errw, notes)
	fmt.Fprint(out, said)
	return code
}

// tiersJudge is the script's call with its own answer. While the switch is
// off it prints `switch<TAB>off` and compares; a call one side gave no answer
// to is counted apart instead. Live, it prints `switch<TAB>live` and the core's answer: an
// `out<TAB>` or `err<TAB>` line for each line of either stream, then
// `exit<TAB><code>`. It fails, printing
// nothing and comparing nothing, where the switch cannot be read, the
// settings' resolver gave no answer or the time was up before it did, and the
// script's answer stands.
func tiersJudge(ctx context.Context, root string, args []string, clk clock.Clock, out, errw io.Writer) int {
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
	ctx, cancel := judgeWithin(ctx, clk, tiersDeadline)
	defer cancel()
	st, err := openRecorderStore(ctx, clk)
	if err != nil {
		return fail(err)
	}
	defer func() { _ = st.Close() }()
	m, err := switches(root)(st)
	if err == nil {
		err = m.Rebase(ctx, tiers.Slice.Name, "")
	}
	if err != nil {
		return fail(err)
	}
	_, live, err := m.Deciding(ctx, tiers.Slice.Name, "")
	if err != nil {
		return fail(err)
	}
	thrown, err := st.KillSwitchThrown(ctx)
	if err != nil {
		return fail(err)
	}
	answer, notes, code, answered := tierCall(ctx, root, fs.Args())
	observe := func(o liveswitch.Observation) {
		ctx, cancel := afterwards(ctx, clk)
		defer cancel()
		if err := m.Observe(ctx, tiers.Slice.Name, o); err != nil {
			fmt.Fprintln(errw, "planwright: tiers: the shadow did not see this call:", err)
		}
	}
	if ctx.Err() != nil {
		observe(liveswitch.Observation{Skipped: timeUp})
		return fail(context.Cause(ctx))
	}
	if !answered {
		observe(liveswitch.Observation{Skipped: coreSilent})
		return fail(errors.New("no answer: " + cmp.Or(strings.TrimSpace(notes), "a column is empty")))
	}
	if live && !thrown {
		fmt.Fprintln(out, "switch\tlive")
		for line := range strings.Lines(notes) {
			fmt.Fprintf(out, "err\t%s\n", strings.TrimSuffix(line, "\n"))
		}
		for line := range strings.Lines(answer) {
			fmt.Fprintf(out, "out\t%s\n", strings.TrimSuffix(line, "\n"))
		}
		fmt.Fprintf(out, "exit\t%d\n", code)
		return exitOK
	}
	fmt.Fprintln(out, "switch\toff")
	// The script's text comes through a shell substitution, which drops the
	// last newline.
	shell := strings.TrimSuffix(*shellOut, "\n")
	if !answers(*shellExit, shell) {
		observe(liveswitch.Observation{Skipped: scriptSilent})
		return exitOK
	}
	differs := tiers.Differs(fs.Args(), shell, strings.TrimSuffix(answer, "\n"))
	if differs == "" && *shellExit != code {
		differs = tiers.Slice.Fields[0]
	}
	seen := liveswitch.Observation{Differs: differs}
	switch {
	case len(knobs.Overridden(root)) > 0:
		seen = liveswitch.Observation{Skipped: settingsNamed}
	case knobs.OtherRepository(ctx, root):
		seen = liveswitch.Observation{Skipped: repositoryNamed}
	}
	if ctx.Err() != nil {
		seen = liveswitch.Observation{Skipped: timeUp}
	}
	observe(seen)
	return exitOK
}
