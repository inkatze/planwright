package main

import (
	"bytes"
	"cmp"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/launchrules"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/verb"
)

const (
	dispatchUsage = "usage: planwright launch-rules dispatch record|end --fleet <dir> [--program <p>] [--repo-root <dir>] <spec dir> <id>..."

	// openingLimit is how far into a brief its opening line is looked for, in
	// bytes.
	openingLimit = 64 << 10

	// The dispatch verb's exits beside exitOK.
	exitTaskNotReady   = 1
	exitTaskParked     = 4
	exitTaskUnrecorded = 5
)

// flightDeadline bounds one reading of the tasks in flight, which fetches and
// asks the forge for each plan.
var flightDeadline = 10 * time.Minute

// openingOf is the first line of a brief or an ask that shows something. One that
// is not over within the limit is an error where it may start a task.
func openingOf(path string) (string, error) {
	f, err := openPlain(path)
	if err != nil {
		return "", err
	}
	defer func() { _ = f.Close() }()
	b, err := io.ReadAll(io.LimitReader(f, openingLimit+1))
	if err != nil {
		return "", err
	}
	text := string(bytes.ToValidUTF8(b, nil))
	opening := launchrules.Opening(text)
	if len(b) > openingLimit && (opening == "" || opening[0] == '/' && !strings.Contains(strings.TrimLeftFunc(text, launchrules.ShowsNothing), "\n")) {
		return "", fmt.Errorf("it is not over within the first %d bytes", openingLimit)
	}
	return opening, nil
}

// judgeTask adds the signed-task rule's answer. A launch taken for later is
// judged when it is replayed.
func (r *rulesCall) judgeTask(ctx context.Context, j *launchrules.Judgement, st *store.Store, serr error) {
	if r.by == "queue" {
		return
	}
	if r.word != "" {
		if err := r.takesWords(ctx); err != nil {
			j.RefuseWord(err.Error())
			return
		}
	}
	branch := r.on()
	w := launchrules.Work{Scope: r.scope, Branch: branch}
	if r.brief != "" {
		if w.Opening, w.Unread = openingOf(r.brief); w.Unread != nil {
			w.Unread = fmt.Errorf("its opening line: %w", w.Unread)
		}
	}
	j.JudgeTask(ctx, w, launchrules.TaskReads{
		Dispatched: func(ctx context.Context, t launchrules.Task) (bool, error) {
			if branch == "" || r.dir == "" {
				return false, nil
			}
			if serr != nil {
				return false, serr
			}
			repo, _, err := repository(ctx, r.dir)
			if err != nil {
				return false, err
			}
			d := launchrules.Dispatch{Program: r.ask.Program, Repo: repo, Task: t, Branch: branch}
			on, err := launchrules.OnRecord(ctx, st, d)
			if err != nil || on {
				return on, err
			}
			unit, own, ok := launchrules.Unit(r.scope)
			if r.word == "" || !ok || unit != t || own != branch || r.sent.repo != repo {
				return false, nil
			}
			d.From = r.sent.host
			r.taken = &d
			return true, nil
		},
		Unfinished: r.unfinished,
		OpenPull:   r.ontoOpenPull,
	})
}

// hostWord is another host's word that it dispatched the task a launch's scope
// names, in a repository both hold.
type hostWord struct{ host, repo string }

var hostForm = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9.-]{0,63}$`)

func readWord(s string) (w hostWord, ok bool) {
	host, repo, _ := strings.Cut(s, ":")
	return hostWord{host, strings.ToLower(repo)}, hostForm.MatchString(host) && verb.WellFormed(verb.Repo, repo)
}

// takesWords says why another host's word does not count here. The launcher owns
// the test, which it makes of any launch from another host.
func (r *rulesCall) takesWords(ctx context.Context) error {
	_, code, why, err := r.scriptTold(ctx, "mission-control-launch.sh", "accepts-remote")
	if err == nil && code != exitOK {
		err = errors.New(cmp.Or(why, fmt.Sprintf("mission-control-launch.sh exited %d", code)))
	}
	return err
}

// vouch gives this host's word for a launch sent to another. A dispatch in a
// repository no forge names could not be told from another there.
func (r *rulesCall) vouch(ctx context.Context) int {
	none := func() int {
		fmt.Fprintln(r.out, "none")
		return exitOK
	}
	t, branch, ok := launchrules.Unit(r.scope)
	if !ok {
		return none()
	}
	ctx, cancel := judgeWithin(ctx, r.clk, shadowDeadline)
	defer cancel()
	repo, _, err := repository(ctx, r.dir)
	if err != nil || filepath.IsAbs(repo) {
		return none()
	}
	st, err := openRecorderStore(ctx, r.clk)
	if err != nil {
		return r.failed(err)
	}
	defer func() { _ = st.Close() }()
	on, err := launchrules.OnRecord(ctx, st, launchrules.Dispatch{Repo: repo, Task: t, Branch: branch})
	if err != nil {
		return r.failed(err)
	}
	if !on {
		return none()
	}
	fmt.Fprintf(r.out, "dispatched\t%s:%s\n", thisHost(), repo)
	return exitOK
}

// release ends the record of a dispatch another host's word was taken for, the
// launch it came with not having started.
func (r *rulesCall) release(ctx context.Context) int {
	ctx, cancel := judgeWithin(ctx, r.clk, shadowDeadline)
	defer cancel()
	t, branch, ok := launchrules.Unit(r.scope)
	if !ok {
		return r.failed(errors.New("the scope names no one task"))
	}
	repo, _, err := repository(ctx, r.dir)
	if err != nil {
		return r.failed(err)
	}
	st, err := openRecorderStore(ctx, r.clk)
	if err != nil {
		return r.failed(err)
	}
	defer func() { _ = st.Close() }()
	was, err := launchrules.EndTaken(ctx, st, launchrules.Dispatch{Repo: repo, Task: t, Branch: branch})
	if err != nil {
		return r.failed(err)
	}
	if was {
		fmt.Fprintln(r.out, "ended")
	} else {
		fmt.Fprintln(r.out, "none")
	}
	return exitOK
}

// thisHost is this host's name, in the form a word gives it.
func thisHost() string {
	name, _ := os.Hostname()
	name = strings.Map(func(c rune) rune {
		if c == '.' || c == '-' || c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' {
			return c
		}
		return '-'
	}, name)
	if name = strings.TrimLeft(name, ".-"); len(name) > 64 {
		name = name[:64]
	}
	return cmp.Or(name, "unnamed")
}

// keepTaken writes this host's own record of a dispatch another host made.
func (r *rulesCall) keepTaken(ctx context.Context, st *store.Store) error {
	if r.taken == nil || r.dry {
		return nil
	}
	return launchrules.RecordDispatch(ctx, st, *r.taken)
}

// unfinished asks the plan reader, which reads the default branch alone.
func (r *rulesCall) unfinished(ctx context.Context, t launchrules.Task) (bool, error) {
	if r.dir == "" {
		return false, errors.New("the launch names no checkout of its repository")
	}
	lines, err := r.plan(ctx, r.dir, t.Spec, t.ID)
	if err != nil {
		return false, err
	}
	switch {
	case slices.Equal(lines, []string{"signed\tno"}), slices.Equal(lines, []string{"signed\tyes", "task\t" + t.ID + "\tfinished"}):
		return false, nil
	case slices.Equal(lines, []string{"signed\tyes", "task\t" + t.ID + "\tunfinished"}):
		return true, nil
	}
	return false, errors.New("the plan's reader gave no answer")
}

// plan runs the plan reader and gives the lines it printed.
func (r *rulesCall) plan(ctx context.Context, args ...string) ([]string, error) {
	out, code, err := r.script(ctx, "launch-task-read.sh", args...)
	if err != nil {
		return nil, err
	}
	lines := strings.FieldsFunc(out, func(r rune) bool { return r == '\n' })
	if code == exitOK {
		return lines, nil
	}
	if len(lines) > 0 {
		if why, ok := strings.CutPrefix(lines[len(lines)-1], "unreadable\t"); ok {
			return nil, errors.New(why)
		}
	}
	return nil, fmt.Errorf("launch-task-read.sh exited %d", code)
}

// ontoOpenPull says whether the launch's branch heads an open pull request of
// its own repository, the one it names where it names one.
func (r *rulesCall) ontoOpenPull(ctx context.Context) (bool, error) {
	branch := r.on()
	if r.dir == "" || branch == "" {
		return false, nil
	}
	repo, _, err := repository(ctx, r.dir)
	if err != nil {
		return false, err
	}
	heads, err := openHeads(ctx, repo)
	if err != nil {
		return false, err
	}
	n, ok := heads[branch]
	return ok && (r.ask.Pull == "" || slices.Contains(n, r.ask.Pull)), nil
}

// openHeads gives the open pull requests of a repository by their branch, one
// from a fork left out. A repository no forge holds has none.
func openHeads(ctx context.Context, repo string) (map[string][]string, error) {
	if filepath.IsAbs(repo) {
		return map[string][]string{}, nil
	}
	open, err := launchForgeOf().OpenPulls(ctx, repo)
	if err != nil {
		return nil, err
	}
	heads := map[string][]string{}
	for _, p := range open {
		if strings.EqualFold(p.HeadRepo, p.BaseRepo) {
			heads[p.Head] = append(heads[p.Head], p.Number)
		}
	}
	return heads, nil
}

// dispatchCall is one call of the dispatch verb.
type dispatchCall struct {
	*rulesCall
	spec     string
	specDir  string
	ids      []string
	repoRoot string
}

// dispatchCmd is the verb /orchestrate calls before it creates anything: record
// writes that tasks are dispatched once the checks it makes have passed, and
// end takes that back when their launch failed. It prints `off` while the rules
// have never decided here, `recorded` or `ended`, or `refused<TAB><why>`.
func dispatchCmd(ctx context.Context, args []string, clk clock.Clock, out, errw io.Writer) int {
	d := &dispatchCall{rulesCall: &rulesCall{launchCall: &launchCall{root: os.Getenv("PLANWRIGHT_ROOT"), clk: clk, out: out, errw: errw}}}
	misused := func() int {
		fmt.Fprintln(errw, dispatchUsage)
		return exitUsage
	}
	if len(args) == 0 || (args[0] != "record" && args[0] != "end") {
		return misused()
	}
	fs := flag.NewFlagSet("launch-rules dispatch "+args[0], flag.ContinueOnError)
	fs.SetOutput(errw)
	fs.StringVar(&d.fleet, "fleet", "", "the fleet home")
	fs.StringVar(&d.ask.Program, "program", "", "the program it is dispatched for")
	fs.StringVar(&d.repoRoot, "repo-root", "", "the primary checkout the step runs from")
	named, err := positionals(fs, args[1:])
	if err != nil || len(named) < 2 || d.fleet == "" || (d.ask.Program != "" && !launchProgram.MatchString(d.ask.Program)) {
		return misused()
	}
	if d.specDir, err = filepath.Abs(named[0]); err != nil {
		return misused()
	}
	d.spec, d.ids = filepath.Base(d.specDir), named[1:]
	for _, id := range d.ids {
		if !launchrules.ValidTask(launchrules.Task{Spec: d.spec, ID: id}) {
			return misused()
		}
	}
	if d.root == "" {
		return d.failed(errNoRoot)
	}
	if d.fleet, err = filepath.Abs(d.fleet); err != nil {
		return d.failed(err)
	}
	if d.ask.Program == "" {
		d.ask.Program = d.startersProgram()
	}
	live, err := d.inForce(ctx)
	if err != nil {
		return d.stopped(exitTaskUnrecorded, err.Error())
	}
	if !live && !marked(filepath.Join(d.fleet, rulesMark)) {
		if args[0] == "record" {
			d.keepUnit(ctx)
		}
		fmt.Fprintln(out, "off")
		return exitOK
	}
	ctx, cancel := judgeWithin(ctx, d.clk, time.Duration(len(d.ids)+1)*launchDeadline)
	defer cancel()
	if args[0] == "end" {
		return d.end(ctx)
	}
	code, why := d.checks(ctx)
	if code == exitOK {
		if err = d.record(ctx); err == nil {
			d.keepUnit(ctx)
			return exitOK
		}
		code, why = exitTaskUnrecorded, "the dispatch could not be recorded: "+err.Error()
	}
	if !live {
		// The rules were lifted, and hold nothing for want of a record.
		fmt.Fprintln(errw, "planwright: launch-rules: the dispatch was not recorded:", flat(errors.New(why)))
		d.keepUnit(ctx)
		fmt.Fprintln(out, "off")
		return exitOK
	}
	return d.stopped(code, why)
}

// keepUnit writes the unit's own record as a launch, which waits on no switch:
// no worker of /orchestrate's asks these rules itself.
func (d *dispatchCall) keepUnit(ctx context.Context) {
	j := launchrules.Judgement{Purpose: d.given}
	for _, id := range d.ids {
		j.Tasks = append(j.Tasks, launchrules.Task{Spec: d.spec, ID: id})
	}
	d.ask.Name = d.spec + "-task-" + strings.Join(d.ids, "-")
	st, err := openRecorderStore(ctx, d.clk)
	if err == nil {
		defer func() { _ = st.Close() }()
	}
	d.keepStart(ctx, st, err, j)
}

func (d *dispatchCall) stopped(code int, why string) int {
	fmt.Fprintf(d.out, "refused\t%s\n", flat(errors.New(why)))
	return code
}

// checks runs what /orchestrate runs before a dispatch, by the same scripts:
// each task is ready, and the plan is the one signed. It gives exitOK, or the
// verb's exit and why.
func (d *dispatchCall) checks(ctx context.Context) (failed int, because string) {
	for _, id := range d.ids {
		out, code, why, err := d.scriptTold(ctx, "orchestrate-select.sh", "--task", id, d.specDir)
		switch {
		case err != nil:
			return exitTaskParked, err.Error()
		case code == 1:
			return exitTaskNotReady, fmt.Sprintf("%s task %s is not ready: %s", d.spec, id, why)
		case code == 3:
			// The forge did not answer, which a later step may find mended.
			return exitTaskNotReady, fmt.Sprintf("whether %s task %s is ready could not be read for now: %s", d.spec, id, why)
		case code != exitOK || strings.TrimSpace(out) != id:
			return exitTaskParked, fmt.Sprintf("whether %s task %s is ready could not be read (orchestrate-select.sh exited %d): %s", d.spec, id, code, why)
		}
		gate := []string{"gate", d.specDir, id}
		if d.repoRoot != "" {
			gate = append(gate, "--repo-root", d.repoRoot)
		}
		out, code, why, err = d.scriptTold(ctx, "orchestrate-meta-step.sh", gate...)
		if err != nil {
			return exitTaskParked, err.Error()
		}
		if code != exitOK {
			for line := range strings.Lines(out) {
				if halt, ok := strings.CutPrefix(line, "halt\t"); ok {
					why = strings.ReplaceAll(halt, "\t", ": ")
				}
			}
			return exitTaskParked, fmt.Sprintf("the freshness gate stopped %s task %s: %s", d.spec, id, why)
		}
	}
	return exitOK, ""
}

// dispatches are the records of the call's tasks, all on the one branch a unit
// has.
func (d *dispatchCall) dispatches(ctx context.Context) ([]launchrules.Dispatch, error) {
	branch := "planwright/" + d.spec + "/task-" + strings.Join(d.ids, "-")
	var ds []launchrules.Dispatch
	for _, id := range d.ids {
		out, code, why, err := d.scriptTold(ctx, "resolve-work-repo.sh", d.specDir, "--task", id)
		if err == nil && code != exitOK {
			err = fmt.Errorf("the work repository of task %s did not resolve: %s", id, why)
		}
		if err != nil {
			return nil, err
		}
		repo, _, err := repository(ctx, strings.TrimSuffix(out, "\n"))
		if err != nil {
			return nil, err
		}
		if len(ds) > 0 && ds[0].Repo != repo {
			return nil, errors.New("the tasks are of more than one repository")
		}
		ds = append(ds, launchrules.Dispatch{Program: d.ask.Program, Repo: repo, Spec: d.spec, ID: id, Branch: branch})
	}
	return ds, nil
}

func (d *dispatchCall) record(ctx context.Context) error {
	ds, err := d.dispatches(ctx)
	if err != nil {
		return err
	}
	st, err := openRecorderStore(ctx, d.clk)
	if err != nil {
		return err
	}
	defer func() { _ = st.Close() }()
	p := servedBy(d.listing(ctx), ds[0])
	if err := recordDispatched(ctx, st, p, ds...); err != nil {
		return err
	}
	d.given = p
	fmt.Fprintln(d.out, "recorded")
	d.tell(p)
	return nil
}

func (d *dispatchCall) end(ctx context.Context) int {
	ds, err := d.dispatches(ctx)
	if err == nil {
		var st *store.Store
		if st, err = openRecorderStore(ctx, d.clk); err == nil {
			err = errors.Join(launchrules.EndDispatch(ctx, st, ds...), st.Close())
		}
	}
	if err != nil {
		return d.stopped(exitTaskUnrecorded, "the dispatch's record could not be ended: "+err.Error())
	}
	fmt.Fprintln(d.out, "ended")
	return exitOK
}

// servedBy is what a dispatched task is for: the goal its plan is listed
// under, else that plan itself.
func servedBy(l launchrules.Listing, d launchrules.Dispatch) launchrules.Purpose {
	if l.State == launchrules.ListRead {
		if goal, ok := l.List.Serving(d.Repo, d.Spec); ok {
			return launchrules.Purpose{Goal: goal}
		}
	}
	return launchrules.Purpose{Reason: "signed spec " + d.Spec}
}

// recordDispatched writes what the tasks are for and then that they are
// dispatched. The purpose is kept under the names the launch scripts give a
// unit's worker, so a session that worker starts finds it.
func recordDispatched(ctx context.Context, st *store.Store, p launchrules.Purpose, ds ...launchrules.Dispatch) error {
	unit := strings.ReplaceAll(strings.TrimPrefix(ds[0].Branch, "planwright/"), "/", "-")
	for _, name := range []string{unit, "headless-" + unit, "tmux-" + unit} {
		if err := launchrules.RecordPurpose(ctx, st, launchrules.Launch{Program: ds[0].Program, Name: name, Repo: ds[0].Repo, Branch: ds[0].Branch}, p); err != nil {
			return err
		}
	}
	return launchrules.RecordDispatch(ctx, st, ds...)
}

// inFlight reads every task in flight of the repositories this host works in:
// each program's, each live session's and the caller's own. A test stands in
// for it.
var inFlight = func(ctx context.Context, clk clock.Clock, root string) ([]launchrules.Dispatch, error) {
	r := &rulesCall{launchCall: &launchCall{root: root, clk: clk, out: io.Discard, errw: io.Discard}}
	dirs, err := r.workedIn(ctx)
	if err != nil {
		return nil, err
	}
	var ds []launchrules.Dispatch
	seen := map[string]bool{}
	for _, dir := range dirs {
		// Two clones of one repository hold plans and branches of their own.
		common, err := gitIn(ctx, dir, "rev-parse", "--path-format=absolute", "--git-common-dir")
		if err != nil {
			return nil, fmt.Errorf("%s is no repository git can read: %w", dir, err)
		}
		if seen[string(common)] {
			continue
		}
		seen[string(common)] = true
		lines, err := r.plan(ctx, dir, "--in-flight")
		if err != nil {
			return nil, fmt.Errorf("the plans of %s: %w", dir, err)
		}
		for _, line := range lines {
			f := strings.Split(line, "\t")
			if len(f) != 5 || f[0] != "in-flight" {
				return nil, errors.New("the plan's reader gave no answer")
			}
			d := launchrules.Dispatch{Spec: f[1], ID: f[2]}
			if d.Repo, _, err = repository(ctx, f[3]); err != nil {
				return nil, err
			}
			if d.Branch, err = branchOf(ctx, d, strings.Fields(f[4])); err != nil {
				return nil, err
			}
			if !slices.Contains(ds, d) {
				ds = append(ds, d)
			}
		}
	}
	return ds, nil
}

// branchOf is the one branch a task in flight is on: of several, or of none
// fetched here, the one that heads an open pull request.
func branchOf(ctx context.Context, d launchrules.Dispatch, branches []string) (string, error) {
	if len(branches) == 1 {
		return branches[0], nil
	}
	name := d.Spec + " task " + d.ID
	heads, err := openHeads(ctx, d.Repo)
	if err != nil {
		return "", fmt.Errorf("%s's pull request: %w", name, err)
	}
	var open []string
	for head := range heads {
		ids, ok := strings.CutPrefix(head, "planwright/"+d.Spec+"/task-")
		if ok && slices.Contains(strings.Split(ids, "-"), d.ID) && (len(branches) == 0 || slices.Contains(branches, head)) {
			open = append(open, head)
		}
	}
	switch {
	case len(open) == 1:
		return open[0], nil
	case len(branches) == 0 && len(open) == 0:
		return "", fmt.Errorf("%s is in flight on no branch that names it", name)
	}
	return "", fmt.Errorf("%s is in flight on more than one branch, and not one of them alone heads an open pull request", name)
}

// workedIn lists a checkout of each repository this host works in: each a
// program names that is checked out here, readable or not, and each a session or
// the caller stands in.
func (r *rulesCall) workedIn(ctx context.Context) ([]string, error) {
	out, code, why, err := r.scriptTold(ctx, "mc-program.sh", "list")
	if err != nil || code != exitOK {
		return nil, errors.Join(err, fmt.Errorf("the programs could not be listed (mc-program.sh exited %d): %s", code, why))
	}
	var dirs []string
	for p := range strings.FieldsSeq(out) {
		repos, code, why, err := r.scriptTold(ctx, "mc-program.sh", "get", p, "repositories")
		if err != nil || code != exitOK {
			return nil, errors.Join(err, fmt.Errorf("the repositories of %s could not be read (mc-program.sh exited %d): %s", p, code, why))
		}
		for dir := range strings.FieldsFuncSeq(repos, func(r rune) bool { return r == '\n' }) {
			if _, err := os.Stat(dir); !errors.Is(err, os.ErrNotExist) {
				dirs = append(dirs, dir)
			}
		}
	}
	var stood []string
	home, code, why, err := r.scriptTold(ctx, "fleet-state.sh", "root")
	if err != nil || code != exitOK {
		return nil, errors.Join(err, fmt.Errorf("the fleet home could not be read (fleet-state.sh exited %d): %s", code, why))
	}
	r.fleet = strings.TrimSuffix(home, "\n")
	rows, err := os.ReadDir(filepath.Join(r.fleet, "mission-control", "sessions"))
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	for _, e := range rows {
		if !launchHandle.MatchString(e.Name()) {
			continue
		}
		row, err := r.row(e.Name())
		if err != nil {
			return nil, fmt.Errorf("the session row %s: %w", e.Name(), err)
		}
		// A directory that is gone holds no session's work any longer.
		if fi, err := os.Stat(row["cwd"]); err == nil && fi.IsDir() {
			stood = append(stood, row["cwd"])
		}
	}
	if cwd, err := os.Getwd(); err == nil {
		stood = append(stood, cwd)
	}
	for _, dir := range stood {
		if _, err := gitIn(ctx, dir, "rev-parse", "--git-dir"); err == nil {
			dirs = append(dirs, dir)
		}
	}
	return dirs, ctx.Err()
}

// couldTurnOn says whether the core's own turn could switch the launch rules
// on: a window is open, clean, and has run its length. Of another slice it is
// not asked.
func couldTurnOn(ctx context.Context, clk clock.Clock, root, slice string, sw store.Switch) (bool, error) {
	if slice != launchrules.Slice.Name || sw.State == store.SwitchOn || sw.Held || sw.Window == nil ||
		slices.ContainsFunc(sw.Window.Tallies, func(t store.Tally) bool { return t.Differs != "" }) {
		return false, nil
	}
	length, err := liveswitch.ConfigWindow(root)(ctx, cmp.Or(launchrules.Slice.WindowKey, liveswitch.WindowDefault))
	return err == nil && clk.Now().Sub(sw.Window.Opened) >= length, err
}

// turningOn records the tasks in flight before a turn that could switch the
// launch rules on, so that they are on record whatever stops the turn once it
// has. What it gives is called with whether the switch went on: if so it records
// what was dispatched meanwhile, and if not it ends the records it wrote, unless
// another turn has switched the rules on by then. A turn on any other slice
// reads nothing, and one that could not switch them on only where it did, as
// when its window closed while it ran. Where a task cannot be read or recorded
// the turn is not taken.
func turningOn(ctx context.Context, clk clock.Clock, st *store.Store, root, slice string, could bool) (func(ctx context.Context, on bool) error, error) {
	if slice != launchrules.Slice.Name {
		return func(context.Context, bool) error { return nil }, nil
	}
	var written []launchrules.Dispatch
	takeBack := func(ctx context.Context) error {
		if len(written) == 0 {
			return nil
		}
		ctx = context.WithoutCancel(ctx)
		if sw, err := st.ReadSwitch(ctx, slice); err != nil || sw.State == store.SwitchOn {
			return err
		}
		return launchrules.EndDispatch(ctx, st, written...)
	}
	if could {
		var err error
		if written, err = recordInFlight(ctx, clk, st, root); err != nil {
			return nil, errors.Join(
				fmt.Errorf("no change: the tasks in flight, which are recorded as dispatched when it is turned on, could not be: %w", err), takeBack(ctx))
		}
	}
	return func(ctx context.Context, on bool) error {
		if !on {
			return takeBack(ctx)
		}
		if _, err := recordInFlight(ctx, clk, st, root); err != nil {
			return fmt.Errorf("it is on, but a task in flight when it was turned on may be on no record, so that a launch for it is refused: %w", err)
		}
		return nil
	}, nil
}

// recordInFlight records each task in flight that is not on record, and gives
// those it wrote.
func recordInFlight(ctx context.Context, clk clock.Clock, st *store.Store, root string) ([]launchrules.Dispatch, error) {
	ctx, cancel := judgeWithin(ctx, clk, flightDeadline)
	defer cancel()
	ds, err := inFlight(ctx, clk, root)
	if err != nil {
		return nil, err
	}
	r := &rulesCall{launchCall: &launchCall{root: root, clk: clk, out: io.Discard, errw: io.Discard}}
	list := r.listing(ctx)
	var written []launchrules.Dispatch
	for _, d := range ds {
		on, err := launchrules.OnRecord(ctx, st, d)
		if err == nil && on {
			continue
		}
		var p launchrules.Purpose
		if err == nil {
			p, err = launchrules.RecordedPurpose(ctx, st, launchrules.Launch{Repo: d.Repo, Branch: d.Branch})
		}
		if now := servedBy(list, d); err == nil && (p.None() || now.Goal != "") {
			p = now
		}
		if err == nil {
			err = recordDispatched(ctx, st, p, d)
		}
		if err != nil {
			return written, fmt.Errorf("%s task %s, in flight on %s: %w", d.Spec, d.ID, d.Branch, err)
		}
		written = append(written, d)
	}
	return written, nil
}
