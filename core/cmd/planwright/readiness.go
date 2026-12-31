package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/gitargs"
	"github.com/inkatze/planwright/core/internal/readiness"
	"github.com/inkatze/planwright/core/internal/verb"
)

// exitNotReady is a verdict that is not ready, as the shell paths' own.
const exitNotReady = 4

// judgeDeadline bounds one judgement, the checkout lookup, its forge and
// store reads and the settings resolver included: a shell path waits on it,
// in shadow too. Past it the computation could not run.
var judgeDeadline = 2 * time.Minute

const readinessUsage = "usage: planwright readiness verdict --repo <owner/name> --pr <n>\n" +
	"       planwright readiness judge --repo <owner/name> --pr <n> [--reread] [--field ci|cadence=pass|fail]... [--field cadence=moved@<reviewed head>..<head>]"

// readinessForge is the forge the computation reads; a test stands in for it.
var readinessForge = func() readiness.Reader { return forge.NewGH(gh) }

// liveMark is left in a checkout's git directory by the first live judgement
// there: from then on a judgement there that cannot read the switch's state,
// or cannot run at all, is not ready rather than off. A switch read as off
// is still off.
var liveMark = filepath.Join("planwright-core", "readiness-live")

// fields collects each --field. A cadence that moved is a failed one, whose
// only reason is the commits in the range it names.
type fields struct {
	results map[string]bool
	moved   string
}

func (f *fields) String() string { return "" }

func (f *fields) Set(s string) error {
	name, res, ok := strings.Cut(s, "=")
	from, moved := strings.CutPrefix(res, "moved@")
	reviewed, head, _ := strings.Cut(from, "..")
	moved = moved && name == "cadence" && readiness.CommitID(reviewed) && readiness.CommitID(head)
	if !ok || !slices.Contains(readiness.Fields, name) || (res != "pass" && res != "fail" && !moved) {
		return fmt.Errorf("%q: %w", s, readiness.ErrUnjudged)
	}
	if _, seen := f.results[name]; seen {
		return fmt.Errorf("%s is given twice", name)
	}
	f.results[name] = res == "pass"
	if moved {
		f.moved = from
	}
	return nil
}

// judgeWithin returns ctx cancelled, with the deadline as its cause, once
// limit has passed on clk, at once when no time is left. The core takes its
// time from clk alone, so the bound is kept there and not by a context
// deadline.
func judgeWithin(ctx context.Context, clk clock.Clock, limit time.Duration) (context.Context, context.CancelFunc) {
	bounded, cancel := context.WithCancelCause(ctx)
	if limit <= 0 {
		cancel(context.DeadlineExceeded)
		return bounded, func() { cancel(nil) }
	}
	expired := clk.After(limit)
	go func() {
		select {
		case <-expired:
			cancel(context.DeadlineExceeded)
		case <-bounded.Done():
		}
	}()
	return bounded, func() { cancel(nil) }
}

// checkout is the top of the git checkout the call runs in, and its git
// directory shared by every worktree.
func checkout(ctx context.Context) (top, common string, err error) {
	out, err := exec.CommandContext(ctx, "git", gitargs.Hardened("rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir")...).Output() //nolint:gosec // G204: constant arguments
	if err != nil {
		return "", "", fmt.Errorf("not inside a git checkout: %w", err)
	}
	lines := strings.Split(strings.TrimSuffix(string(out), "\n"), "\n")
	if len(lines) != 2 {
		return "", "", errors.New("git named no checkout")
	}
	if top, err = filepath.EvalSymlinks(lines[0]); err != nil {
		return "", "", err
	}
	return top, lines[1], nil
}

// readinessCmd answers a readiness call: verdict computes the verdict
// whatever the switch says; judge is a shell path's call with its own
// results, which decides nothing while the switch is off.
func readinessCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	if len(args) == 0 || (args[0] != "verdict" && args[0] != "judge") {
		fmt.Fprintln(errw, readinessUsage)
		return exitUsage
	}
	mode := args[0]
	fs := flag.NewFlagSet("readiness "+mode, flag.ContinueOnError)
	fs.SetOutput(errw)
	repo := fs.String("repo", "", "the repository, owner/name")
	pr := fs.String("pr", "", "the pull request's number")
	shell := &fields{results: map[string]bool{}}
	reread := false
	if mode == "judge" {
		fs.Var(shell, "field", "the shell path's result on a compared field, name=pass|fail, or cadence=moved@<reviewed head>..<head>")
		fs.BoolVar(&reread, "reread", false, "the caller reads its checks again and calls once more, without this, when told again<TAB>ci")
	}
	if fs.Parse(args[1:]) != nil || fs.NArg() > 0 || !verb.WellFormed(verb.Repo, *repo) || !verb.WellFormed(verb.Pull, *pr) {
		fmt.Fprintln(errw, readinessUsage)
		return exitUsage
	}
	fail := func(err error) int {
		fmt.Fprintln(errw, "planwright: readiness:", err)
		return exitFailed
	}
	if mode == "judge" {
		bounded, cancel := judgeWithin(ctx, clk, judgeDeadline)
		defer cancel()
		ctx = bounded
	}
	top, common, err := checkout(ctx)
	if err != nil {
		return fail(err)
	}
	root := os.Getenv("PLANWRIGHT_ROOT")
	if root == "" {
		return fail(errNoRoot)
	}
	st, err := openRecorderStore(ctx, clk)
	if err != nil {
		if mode == "judge" {
			return judged(out, errw, common, readiness.SwitchUnknown, readiness.Verdict{}, err)
		}
		return fail(err)
	}
	defer func() { _ = st.Close() }()
	mech, err := switches(root)(st)
	if err != nil {
		if mode == "judge" {
			return judged(out, errw, common, readiness.SwitchUnknown, readiness.Verdict{}, err)
		}
		return fail(err)
	}
	j := &readiness.Judge{Forge: readinessForge(), Store: st, Switch: mech, Reread: reread, Moved: shell.moved,
		Settings: func(ctx context.Context, row *call.Session, layer readiness.Layer) (readiness.Config, error) {
			return readiness.Settings(ctx, root, row, layer)
		}}
	if mode == "judge" {
		live, v, err := j.Judge(ctx, top, *repo, *pr, shell.results)
		if errors.Is(err, readiness.ErrReadAgain) {
			fmt.Fprintln(out, "switch\toff\nagain\tci")
			return exitOK
		}
		return judged(out, errw, common, live, v, err)
	}
	v, err := j.Verdict(ctx, top, *repo, *pr)
	if err != nil {
		return fail(err)
	}
	if err := v.Print(out); err != nil {
		return fail(err)
	}
	if !v.Ready {
		return exitNotReady
	}
	return exitOK
}

// judged prints a judgement: `switch<TAB>off` alone while the shell path
// decides, else `switch<TAB>live` and the verdict. A failure with the switch
// read as off is only warned of, mark or none, so a switch turned back off is
// honoured; with its state unknown, a checkout the computation has decided in
// before, or whose mark cannot be looked for, reads it as live and not ready.
func judged(out, errw io.Writer, common string, live readiness.Switched, v readiness.Verdict, err error) int {
	mark := filepath.Join(common, liveMark)
	if err != nil {
		fmt.Fprintln(errw, "planwright: readiness:", err)
	}
	switch live {
	case readiness.SwitchOff:
		fmt.Fprintln(out, "switch\toff")
		return exitOK
	case readiness.SwitchUnknown:
		if _, serr := os.Lstat(mark); errors.Is(serr, os.ErrNotExist) || errors.Is(serr, syscall.ENOTDIR) {
			fmt.Fprintln(out, "switch\toff")
			return exitOK
		}
		why := "its switch could not be read"
		if err != nil {
			why = strings.ReplaceAll(err.Error(), "\n", " ")
		}
		v = readiness.Verdict{Kind: readiness.Other, Conditions: []readiness.Condition{{Name: "core",
			Detail: "the readiness computation decided in this checkout before, or its mark cannot be looked for, and cannot now: " + why}}}
	case readiness.SwitchLive:
	}
	if merr := leaveMark(mark); merr != nil {
		fmt.Fprintln(errw, "planwright: readiness: the live mark could not be left, so a later failure here may read as off:", merr)
	}
	fmt.Fprintln(out, "switch\tlive")
	if perr := v.Print(out); perr != nil {
		fmt.Fprintln(errw, "planwright: readiness:", perr)
		return exitFailed
	}
	return exitOK
}

// afterMarkDirCheck runs between the mark directory's check and the mark's
// creation; a test swaps the directory there.
var afterMarkDirCheck = func() {}

// leaveMark creates the mark, never through a link: its directory must be a
// real one, the mark is created through a handle on that same directory, so
// one swapped for a link after its check is refused, and the mark is created
// exclusively, so an entry already there, a planted link included, is left
// as it is and already reads as the mark.
func leaveMark(mark string) error {
	dir := filepath.Dir(mark)
	if err := os.Mkdir(dir, 0o700); err != nil && !errors.Is(err, os.ErrExist) {
		return err
	}
	checked, err := os.Lstat(dir)
	if err != nil {
		return err
	}
	if !checked.IsDir() {
		return fmt.Errorf("%s is not a directory", dir)
	}
	afterMarkDirCheck()
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer func() { _ = root.Close() }()
	if opened, err := root.Stat("."); err != nil {
		return err
	} else if !os.SameFile(checked, opened) {
		return fmt.Errorf("%s changed while the mark was being left", dir)
	}
	f, err := root.OpenFile(filepath.Base(mark), os.O_CREATE|os.O_EXCL|os.O_WRONLY|syscall.O_NOFOLLOW, 0o600)
	if errors.Is(err, os.ErrExist) {
		return nil
	}
	if err != nil {
		return err
	}
	return f.Close()
}
