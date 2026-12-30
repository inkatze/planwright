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
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/admission"
	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/gitargs"
	"github.com/inkatze/planwright/core/internal/knobs"
	"github.com/inkatze/planwright/core/internal/launchrules"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/push"
	"github.com/inkatze/planwright/core/internal/readiness"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/verb"
)

const (
	launchCheckUsage = "usage: planwright launch-check deciding --program <p> --fleet <dir>" +
		" | launch-check holds|admit|observe --program <p> --fleet <dir> --name <session> --kind <kind> [--launched <epoch>] [--seq <n>]" +
		" [admit: --pr <n> | --dir <dir> [--branch <b>]] [admit: --operator-asked]" +
		" [admit: --placed <b>] [admit: --scope <s> --goal <goal> --reason <words> --reason-held <launch> --carried --queued <id> --brief <file>] [observe: --reading usage|bound=off|clear|held|unreadable]..."

	// exitHeld is a launch refused, or a reading that holds, as the launch
	// script's own refusal exits.
	exitHeld = 4

	// eventLimit is the longest text scripts/mc-event.sh takes.
	eventLimit = 512
)

// launchDeadline bounds an admission, which reads the forge, and
// shadowDeadline the shadow's comparison, which a launch waits on while the
// check decides nothing. raiseDeadline bounds what is told once a judgement or a
// comparison is over, a tier's too: one event of an input that could not be
// read, or the record of one launch or tier of a trial.
var (
	launchDeadline = time.Minute
	shadowDeadline = 20 * time.Second
	raiseDeadline  = 10 * time.Second
)

// launchMark is left in the fleet home once the check has decided there: from
// then on a switch whose state cannot be read is live, so the launch is
// judged here, or refused, rather than given to holds nobody meant to decide.
var launchMark = filepath.Join("mission-control", "launch-check-live")

var (
	launchProgram = regexp.MustCompile(`^[a-z][a-z0-9-]{0,63}$`)
	launchHandle  = regexp.MustCompile(`^mc-[a-z0-9-]{1,61}$`)
)

// landingForge is the forge as the landing hold reads it.
type landingForge interface {
	readiness.Reader
	OpenPulls(ctx context.Context, repo string) ([]forge.OpenPull, error)
}

// The seams a test stands in for.
var (
	launchForgeOf = func() landingForge { return forge.NewGH(ghOnHost) }
	launchKilled  = func(ctx context.Context, st *store.Store) (bool, error) { return st.KillSwitchThrown(ctx) }
)

// launchCall is one call of the launch script.
type launchCall struct {
	ask         admission.Ask
	root, fleet string
	dir         string
	readings    launchReadings
	clk         clock.Clock
	out, errw   io.Writer
}

// launchReadings collects each --reading, what the launch script's own holds
// said.
type launchReadings map[string]admission.State

func (r launchReadings) String() string { return "" }

func (r launchReadings) Set(s string) error {
	input, state, _ := strings.Cut(s, "=")
	st := admission.State(state)
	if !slices.Contains(admission.Slice.Fields, input) ||
		!slices.Contains([]admission.State{admission.Off, admission.Clear, admission.Held, admission.Unreadable}, st) {
		return fmt.Errorf("%q is no reading of a compared hold", s)
	}
	if _, seen := r[input]; seen {
		return fmt.Errorf("%s is given twice", input)
	}
	r[input] = st
	return nil
}

// launchCheckCmd answers the launch script: deciding says whose holds decide,
// admit judges a launch, holds prints the readings it compares, and observe
// compares them with the script's own for the shadow.
func launchCheckCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	misused := func() int {
		fmt.Fprintln(errw, launchCheckUsage)
		return exitUsage
	}
	if len(args) == 0 || !slices.Contains([]string{"deciding", "holds", "admit", "observe"}, args[0]) {
		return misused()
	}
	mode := args[0]
	c := &launchCall{root: os.Getenv("PLANWRIGHT_ROOT"), clk: clk, out: out, errw: errw, readings: launchReadings{}}
	rules := &rulesCall{launchCall: c, by: "launcher"}
	fs := flag.NewFlagSet("launch-check "+mode, flag.ContinueOnError)
	fs.SetOutput(errw)
	fs.StringVar(&c.ask.Program, "program", "", "the launching program")
	fs.StringVar(&c.fleet, "fleet", "", "the fleet home")
	if mode != "deciding" {
		fs.StringVar(&c.ask.Name, "name", "", "the session's name")
		fs.StringVar(&c.ask.Kind, "kind", "", "the launch kind")
		fs.Int64Var(&c.ask.Launched, "launched", 0, "when it reserved its name, in epoch seconds")
		fs.Int64Var(&c.ask.Seq, "seq", 0, "its reservation number")
	}
	switch mode {
	case "admit":
		fs.StringVar(&c.ask.Pull, "pr", "", "the open pull request it works on")
		fs.StringVar(&c.ask.Branch, "branch", "", "the branch it starts on, or whose pull request it is for")
		fs.StringVar(&rules.placed, "placed", "", "the branch it starts on where --branch is another, a hyphen for none")
		fs.StringVar(&c.dir, "dir", "", "a checkout of the repository that branch is in")
		fs.BoolVar(&c.ask.OperatorAsked, "operator-asked", false, "the operator asked for this launch")
		rules.flags(fs)
	case "observe":
		fs.Var(c.readings, "reading", "what the launch script's own hold said, input=state")
	}
	if fs.Parse(args[1:]) != nil || fs.NArg() > 0 || !launchProgram.MatchString(c.ask.Program) || c.fleet == "" {
		return misused()
	}
	fleet, err := filepath.Abs(c.fleet)
	if err != nil {
		return c.fail(err)
	}
	c.fleet = fleet
	if mode != "deciding" && (!launchHandle.MatchString(c.ask.Name) || !admission.Kind(c.ask.Kind)) {
		return misused()
	}
	if c.ask.Pull != "" && !verb.WellFormed(verb.Pull, c.ask.Pull) {
		return misused()
	}
	if err := rules.misgiven(); err != nil {
		rc := misused()
		fmt.Fprintln(errw, "planwright: launch-check:", err)
		return rc
	}
	if c.root == "" {
		return c.fail(errNoRoot)
	}
	limit := launchDeadline
	if mode == "observe" {
		limit = shadowDeadline
	}
	ctx, cancel := judgeWithin(ctx, clk, limit)
	defer cancel()
	switch mode {
	case "deciding":
		return c.deciding(ctx)
	case "holds":
		return c.holds(ctx)
	case "observe":
		return c.observe(ctx)
	}
	return rules.admit(ctx)
}

func (c *launchCall) fail(err error) int {
	fmt.Fprintln(c.errw, "planwright: launch-check:", err)
	return exitFailed
}

// deciding prints whose holds decide this program's launches. The kill switch
// gives them back to the script.
func (c *launchCall) deciding(ctx context.Context) int {
	mark := filepath.Join(c.fleet, launchMark)
	live, err := c.switchedOn(ctx, admission.Slice.Name, mark)
	if err != nil {
		fmt.Fprintln(c.errw, "planwright: launch-check:", err)
		live = marked(mark)
	}
	if !live {
		fmt.Fprintln(c.out, "switch\toff")
		return exitOK
	}
	if err := leaveMark(mark); err != nil {
		fmt.Fprintln(c.errw, "planwright: launch-check: the live mark could not be left, so a later failure here may read as off:", err)
	}
	fmt.Fprintln(c.out, "switch\tlive")
	return exitOK
}

// marked says whether the check has decided here before, or that this cannot
// be told.
func marked(mark string) bool {
	_, err := os.Lstat(mark)
	return !errors.Is(err, os.ErrNotExist) && !errors.Is(err, syscall.ENOTDIR)
}

// switchedOn says whether a slice's switch is on for this launch, mark being
// what the slice leaves in the fleet home once it decides there.
func (c *launchCall) switchedOn(ctx context.Context, slice, mark string) (bool, error) {
	st, err := openRecorderStore(ctx, c.clk)
	if err != nil {
		return false, err
	}
	defer func() { _ = st.Close() }()
	if thrown, err := launchKilled(ctx, st); err != nil || thrown {
		return false, err
	}
	m, err := switches(c.root)(st)
	if err != nil {
		return false, err
	}
	// Read before the version is recorded, which would leave a record where
	// there was none.
	sw, err := st.ReadSwitch(ctx, slice)
	if err != nil {
		return false, err
	}
	if sw.Version == "" && !sw.Held && marked(mark) {
		return false, errors.New("the store holds no record of a switch that was live here")
	}
	// A changed check goes back to its trial before it is asked.
	if err := m.Rebase(ctx, slice, ""); err != nil {
		return false, err
	}
	_, live, err := m.Deciding(ctx, slice, c.ask.Program)
	return live, err
}

// check is the admission check over this install's scripts, settings and
// registry; landing is left out where only the compared holds are read.
func (c *launchCall) check(landing func(context.Context, admission.Ask) admission.Reading) *admission.Check {
	return &admission.Check{
		Usage: admission.ReadUsage(func(ctx context.Context, program string) (string, int, error) {
			return c.script(ctx, "mc-usage.sh", "held", "--program", program)
		}),
		Bound: admission.ReadBound(filepath.Join(c.fleet, "mission-control", "sessions"), func(ctx context.Context) (string, error) {
			return c.threshold(ctx, admission.BoundKey)
		}),
		Landing: landing,
		Record: func(ctx context.Context, a admission.Ask, r admission.Reading) error {
			kind := map[string]string{admission.Usage: "usage-bypass", admission.Bound: "host-cap-bypass", admission.Landing: "landing-bypass"}[r.Input]
			return c.event(ctx, a, kind, "allowed past the "+r.Input+" hold because the operator asked ("+r.Why+")")
		},
		Raise: func(ctx context.Context, a admission.Ask, r admission.Reading) error {
			ctx, cancel := judgeWithin(context.WithoutCancel(ctx), c.clk, raiseDeadline)
			defer cancel()
			return c.event(ctx, a, "launch-input-unreadable", r.Input+" could not be read, so the launch is held: "+r.Why)
		},
	}
}

func (c *launchCall) threshold(ctx context.Context, key string) (string, error) {
	v, _, err := knobs.Value(ctx, c.root, key, "threshold", "")
	return v, err
}

// landingLimit reads the landing hold's setting, which may name the setting
// of the program's parallel units instead of a number.
func (c *launchCall) landingLimit(ctx context.Context) (string, error) {
	if v, err := knobs.Choice(ctx, c.root, admission.LandingKey, admission.ParallelKey); err == nil && v == admission.ParallelKey {
		n, err := knobs.Count(ctx, c.root, admission.ParallelKey)
		return strconv.Itoa(n), err
	}
	return c.threshold(ctx, admission.LandingKey)
}

// script runs one of the install's scripts in the caller's directory, whose
// settings the launch script reads too, and gives what it printed and its
// exit code. The error is a script that did not run to an exit.
func (c *launchCall) script(ctx context.Context, name string, args ...string) (string, int, error) {
	out, code, _, err := c.scriptTold(ctx, name, args...)
	return out, code, err
}

// scriptTold is script, with the last line it wrote on stderr when it failed.
func (c *launchCall) scriptTold(ctx context.Context, name string, args ...string) (stdout string, code int, why string, err error) {
	cmd := exec.CommandContext(ctx, "/bin/bash", append([]string{filepath.Join(c.root, "scripts", name)}, args...)...) //nolint:gosec // G204: a script of the install this executable serves, its arguments checked by the caller
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	cmd.WaitDelay = time.Second
	out, err := cmd.Output()
	var exit *exec.ExitError
	if errors.As(err, &exit) && exit.Exited() {
		said := strings.Split(strings.TrimSpace(string(exit.Stderr)), "\n")
		return string(out), exit.ExitCode(), said[len(said)-1], nil
	}
	if err != nil {
		return "", -1, "", fmt.Errorf("%s: %w", name, err)
	}
	return string(out), 0, "", nil
}

func (c *launchCall) event(ctx context.Context, a admission.Ask, kind, text string) error {
	text = admission.Printable(text)
	if len(text) > eventLimit {
		text = strings.ToValidUTF8(text[:eventLimit], "")
	}
	_, code, err := c.script(ctx, "mc-event.sh", "emit", "--program", a.Program, "--", kind, a.Name, text)
	if err == nil && code != 0 {
		err = fmt.Errorf("mc-event.sh emit exited %d", code)
	}
	return err
}

// admit judges the launch: `admitted`, or `refused<TAB><message>`. It judges
// none where the live mark cannot be left. The launch rules are judged with it:
// a launch they hold is refused in the one message, without the operator's pass
// of the other holds being recorded, since it does not start. That pass is on
// record already where only the write of the launch's purpose or dispatch fails.
func (r *rulesCall) admit(ctx context.Context) int {
	c := r.launchCall
	if err := leaveMark(filepath.Join(c.fleet, launchMark)); err != nil {
		fmt.Fprintf(c.out, "refused\t%s\n", admission.Printable(fmt.Sprintf(
			"refusing to launch %s: the launch check's live mark could not be left: %v", c.ask.Name, err)))
		return exitHeld
	}
	ruled, err := r.inForce(ctx)
	if err != nil {
		return r.refused(err.Error())
	}
	st, serr := openRecorderStore(ctx, c.clk)
	if serr == nil {
		defer func() { _ = st.Close() }()
	}
	l := &landingReader{c: c, f: launchForgeOf(), st: st, serr: serr, at: map[string]string{}, cfg: map[string]readiness.Config{}}
	if c.ask.Branch != "" && c.dir != "" {
		// A repository that cannot be named only leaves the launch to the
		// count, which holds it where the hold is reached.
		c.ask.Repo, _ = l.slug(ctx, c.dir)
	}
	check := c.check(admission.ReadLanding(admission.LandingReads{
		Limit: c.landingLimit, Repos: l.repos, Open: l.f.OpenPulls, Ready: l.ready,
	}))
	var j launchrules.Judgement
	if ruled {
		if j = r.read(ctx, st, serr); len(j.Holds) > 0 {
			return r.refusedWith(ctx, check, j)
		}
	}
	v, err := check.Admit(ctx, c.ask)
	if err != nil {
		fmt.Fprintln(c.errw, "planwright: launch-check:", err)
	}
	if v.Admitted() {
		if !ruled {
			// Told, so that the script has the launch watched once it is made.
			fmt.Fprintln(c.out, "admitted\nrules\toff")
			r.tell(r.stands())
			return exitOK
		}
		r.settle(ctx, st, serr, &j)
		if len(j.Holds) > 0 {
			return r.refused(heldBy(j.Holds, nil))
		}
		fmt.Fprintln(c.out, "admitted")
		r.tell(j.Purpose)
		return exitOK
	}
	msg := v.Message(c.ask.Name)
	if msg == "" {
		return exitFailed
	}
	fmt.Fprintf(c.out, "refused\t%s\n", msg)
	return exitHeld
}

// refusedWith refuses a launch the rules hold, naming the check's own inputs
// that hold it too. The operator's ask would have passed those, so an asked
// launch is not told of them.
func (r *rulesCall) refusedWith(ctx context.Context, check *admission.Check, j launchrules.Judgement) int {
	readings, err := check.Read(ctx, r.ask)
	var beside []admission.Reading
	for _, h := range readings {
		switch h.State {
		case admission.Unreadable:
			err = errors.Join(err, check.Raise(ctx, r.ask, h))
			beside = append(beside, h)
		case admission.Held:
			if !r.ask.OperatorAsked {
				beside = append(beside, h)
			}
		case admission.Off, admission.Clear:
		}
	}
	if err != nil {
		fmt.Fprintln(r.errw, "planwright: launch-check:", err)
	}
	r.raise(ctx, j)
	return r.refused(heldBy(j.Holds, beside))
}

// landingReader reads a program's pull requests and their readiness.
type landingReader struct {
	c    *launchCall
	f    landingForge
	st   *store.Store
	serr error
	// at is where each repository read is checked out, and cfg its settings.
	at  map[string]string
	cfg map[string]readiness.Config
}

// gitIn runs git in a directory the program's configuration names.
func gitIn(ctx context.Context, dir string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, "git", gitargs.Hardened(append([]string{"-C", dir}, args...)...)...) //nolint:gosec // G204: this file's own words and that directory
	cmd.Env = withoutRepoVars()
	return cmd.Output()
}

// slug names the forge repository a checkout's origin is, empty when it has
// no origin.
func (l *landingReader) slug(ctx context.Context, dir string) (string, error) {
	// Outside a repository git reads the caller's own settings and exits 1 for
	// an origin they do not name, as it does for a repository without one.
	if _, err := gitIn(ctx, dir, "rev-parse", "--git-dir"); err != nil {
		return "", fmt.Errorf("%s is no repository git can read: %w", dir, err)
	}
	out, err := gitIn(ctx, dir, "config", "--get", "remote.origin.url")
	var exit *exec.ExitError
	if errors.As(err, &exit) && exit.ExitCode() == 1 {
		return "", nil
	}
	if err != nil {
		return "", fmt.Errorf("the origin of %s: %w", dir, err)
	}
	repo, ok := push.Repo(strings.TrimSpace(string(out)), forgeHost)
	if !ok || !verb.WellFormed(verb.Repo, repo) {
		return "", fmt.Errorf("the origin of %s is no repository on %s", dir, forgeHost)
	}
	return repo, nil
}

func (l *landingReader) repos(ctx context.Context, program string) ([]string, error) {
	out, code, err := l.c.script(ctx, "mc-program.sh", "get", program, "repositories")
	if err != nil {
		return nil, err
	}
	dirs := strings.FieldsFunc(out, func(r rune) bool { return r == '\n' })
	if code != 0 || len(dirs) == 0 {
		return nil, fmt.Errorf("mc-program.sh exited %d and named %d", code, len(dirs))
	}
	var repos []string
	for _, dir := range dirs {
		repo, err := l.slug(ctx, dir)
		if err != nil {
			return nil, err
		}
		if repo == "" || slices.Contains(repos, repo) {
			continue
		}
		l.at[repo] = dir
		repos = append(repos, repo)
	}
	return repos, nil
}

func (l *landingReader) settings(ctx context.Context, repo string) (readiness.Config, error) {
	if cfg, ok := l.cfg[repo]; ok {
		return cfg, nil
	}
	cfg, err := readiness.Settings(ctx, l.c.root, &call.Session{Worktree: l.at[repo], Repo: repo}, func(ctx context.Context) ([]byte, error) {
		branch, err := l.f.DefaultBranch(ctx, repo)
		if err != nil {
			return nil, err
		}
		commit, err := l.f.BranchHead(ctx, repo, branch)
		if err != nil {
			return nil, err
		}
		return l.f.SettingsLayer(ctx, repo, commit)
	})
	if err == nil {
		l.cfg[repo] = cfg
	}
	return cfg, err
}

// ready asks the readiness computation about one pull request. A state the
// forge did not give whole, or a store that cannot be opened, is no answer.
func (l *landingReader) ready(ctx context.Context, repo, n string) (bool, error) {
	if l.serr != nil {
		return false, l.serr
	}
	st, err := l.f.State(ctx, repo, n)
	if err != nil {
		return false, err
	}
	if !st.Whole {
		return false, fmt.Errorf("its state on the forge is not whole: %s", st.Why)
	}
	cfg, err := l.settings(ctx, repo)
	if err != nil {
		return false, err
	}
	in, err := readiness.Read(ctx, l.f, l.st, repo, n, st, cfg)
	if err != nil {
		return false, err
	}
	return readiness.Compute(in).Ready, nil
}

// read reads the holds the slice compares.
func (c *launchCall) read(ctx context.Context) ([]admission.Reading, error) {
	return c.check(nil).Read(ctx, c.ask, admission.Slice.Fields...)
}

func (c *launchCall) holds(ctx context.Context) int {
	readings, err := c.read(ctx)
	if err != nil {
		return c.fail(err)
	}
	rc := exitOK
	for _, r := range readings {
		r.Why = strings.Join(strings.Fields(admission.Printable(r.Why)), " ")
		switch r.State {
		case admission.Unreadable:
			fmt.Fprintf(c.errw, "planwright: launch-check: %s could not be read: %s\n", r.Input, r.Why)
			r.Why = ""
			rc = exitHeld
		case admission.Held:
			rc = exitHeld
		case admission.Off, admission.Clear:
		}
		fmt.Fprintf(c.out, "%s\t%s\t%s\n", r.Input, r.State, r.Why)
	}
	return rc
}

// scriptHolds reads the launch script's own holds again.
func (c *launchCall) scriptHolds(ctx context.Context) (launchReadings, error) {
	out, code, err := c.script(ctx, "launch-holds.sh", "--program", c.ask.Program, "--fleet", c.fleet, "--name", c.ask.Name,
		"--kind", c.ask.Kind, "--launched", strconv.FormatInt(c.ask.Launched, 10), "--seq", strconv.FormatInt(c.ask.Seq, 10))
	if err != nil {
		return nil, err
	}
	if code != exitOK && code != exitHeld {
		return nil, fmt.Errorf("launch-holds.sh exited %d", code)
	}
	got := launchReadings{}
	for line := range strings.Lines(out) {
		f := strings.SplitN(strings.TrimSuffix(line, "\n"), "\t", 3)
		if len(f) != 3 {
			return nil, errors.New("launch-holds.sh printed no reading")
		}
		if err := got.Set(f[0] + "=" + f[1]); err != nil {
			return nil, err
		}
	}
	return got, nil
}

// observe adds one launch to the shadow. The core reads after the script did,
// so a session or a usage window that moved between the two would read as a
// difference: one is counted only where both sides, read again, say what they
// said before, and one that could not be compared is counted apart with the
// reason. Whatever fails here, the launch goes on.
func (c *launchCall) observe(ctx context.Context) int {
	if err := c.compare(ctx); err != nil {
		fmt.Fprintln(c.errw, "planwright: launch-check: the shadow did not see this launch:", err)
	}
	return exitOK
}

func (c *launchCall) compare(ctx context.Context) error {
	if len(c.readings) == 0 {
		return nil
	}
	if len(knobs.Overridden(c.root)) > 0 {
		return c.record(ctx, liveswitch.Observation{Skipped: settingsNamed})
	}
	if knobs.OtherRepository(ctx, c.root) {
		return c.leaveOut(ctx, repositoryNamed, nil)
	}
	core, err := c.read(ctx)
	if err != nil {
		return c.leaveOut(ctx, noReading, err)
	}
	if len(core) == 0 {
		return nil
	}
	found := admission.Compare(c.readings, core)
	if first := found.Core; found.Differs != "" {
		field := found.Differs
		shell, err := c.scriptHolds(ctx)
		if err != nil {
			return c.leaveOut(ctx, noReading, err)
		}
		for input := range c.readings {
			if _, read := shell[input]; !read {
				return c.leaveOut(ctx, noReading, nil)
			}
		}
		again, err := c.read(ctx)
		if err != nil {
			return c.leaveOut(ctx, noReading, err)
		}
		found = admission.Compare(shell, again)
		if found.Differs != "" && (found.Differs != field || shell[field] != c.readings[field] || !first.Same(found.Core)) {
			return c.leaveOut(ctx, holdsMoved, nil)
		}
	}
	if ctx.Err() != nil {
		return c.leaveOut(ctx, timeUp, nil)
	}
	return c.record(ctx, liveswitch.Observation{Differs: found.Differs, Case: found, Detail: found.Detail()})
}

// leaveOut counts a launch that could not be compared apart, with why, and
// gives back the error behind it. A comparison whose time is up made none.
func (c *launchCall) leaveOut(ctx context.Context, why string, err error) error {
	if ctx.Err() != nil {
		why = timeUp
	}
	return errors.Join(err, c.record(ctx, liveswitch.Observation{Skipped: why}))
}

// afterwards is the time to record a comparison that may have used up its own.
func afterwards(ctx context.Context, clk clock.Clock) (context.Context, context.CancelFunc) {
	return judgeWithin(context.WithoutCancel(ctx), clk, raiseDeadline)
}

// Why the trial left a launch or a tier uncompared. It prints them as they
// stand, after "not compared".
const (
	// The script follows such files and the core does not.
	settingsNamed = "its environment names settings files"
	// The script reads that repository's settings and the core its own.
	repositoryNamed = "its environment names another repository"
	noReading       = "one side gave no reading"
	holdsMoved      = "its holds moved while they were read"
	timeUp          = "its time was up"
	scriptSilent    = "the script gave no answer"
	coreSilent      = "the core gave no answer"
)

// record has a time of its own, so a launch compared at the last moment counts.
func (c *launchCall) record(ctx context.Context, o liveswitch.Observation) error {
	ctx, cancel := afterwards(ctx, c.clk)
	defer cancel()
	st, err := openRecorderStore(ctx, c.clk)
	if err != nil {
		return err
	}
	defer func() { _ = st.Close() }()
	m, err := switches(c.root)(st)
	if err != nil {
		return err
	}
	return m.Trial(ctx, admission.Slice.Name, "", o)
}
