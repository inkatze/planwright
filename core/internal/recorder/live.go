package recorder

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/steps"
	"github.com/inkatze/planwright/core/internal/store"
)

const beginUsage = "usage: step-record.sh [--worktree <dir>] begin --run <id> --point <point> --step <id> [--refire-of <point>]"

// live answers a call while the machine decides. The cache is brought to the
// store's state before the verb and again after it, so whatever a retained
// body wrote that the machine did not take is set aside.
func (c *call) live(ctx context.Context) int {
	if err := c.locate(ctx); err != nil {
		return c.fail(exitRefused, err)
	}
	if err := c.holdTree(); err != nil {
		return c.fail(exitRefused, err)
	}
	if err := c.makeCache(); err != nil {
		return c.fail(exitFailed, err)
	}
	if _, err := c.cacheRoot(); err != nil {
		return c.fail(exitRefused, err)
	}
	if err := c.markLive(); err != nil {
		return c.fail(exitFailed, err)
	}
	if err := c.mark(); err != nil {
		return c.fail(exitFailed, err)
	}
	if err := c.adopt(ctx); err != nil {
		return c.fail(exitFailed, err)
	}
	if err := c.reconcile(ctx); err != nil {
		return c.fail(exitFailed, err)
	}
	rc := c.liveVerb(ctx)
	if err := c.sameCache(); err != nil {
		// What stands at the cache's path now is reconciled like any other
		// cache, so the records planted in it are set aside, and the call
		// fails. A worktree that is no longer the one the call found is left
		// as it stands.
		if terr := c.sameTree(); terr != nil {
			return c.fail(exitFailed, errors.Join(err, terr))
		}
		_ = c.dir.Close()
		c.dir = nil
		_, rerr := c.cacheRoot()
		if rerr == nil {
			rerr = c.markLive()
		}
		if rerr == nil {
			rerr = c.markPast()
		}
		if rerr == nil {
			rerr = c.reconcile(ctx)
		}
		return c.fail(exitFailed, errors.Join(err, rerr))
	}
	// The reconcile spares only what changed between this mark and itself.
	// The mark waits for the next filesystem tick, so what the verb's own
	// body wrote and the machine did not take falls before it and is set
	// aside like any other.
	err := c.markPast()
	if err == nil {
		err = c.reconcile(ctx)
	}
	if err != nil && rc == exitOK {
		return c.fail(exitFailed, err)
	}
	return rc
}

// markLive leaves the mark that makes a store unreadable later a refusal in
// this worktree and in any directory below it.
func (c *call) markLive() error {
	if _, err := c.dir.Lstat(liveMark); err == nil {
		return nil
	}
	return put(c.dir, liveMark, nil)
}

func (c *call) liveVerb(ctx context.Context) int {
	switch c.script + " " + c.verb {
	case StepRecord + " new-run":
		return c.newRun(ctx)
	case StepRecord + " begin":
		return c.begin(ctx)
	case StepRecord + " write":
		return c.write(ctx)
	case StepRecord + " supersede":
		return c.refuse("supersede: a record the machine holds is never rewritten; record the step again in a fresh run")
	case StepRun + " resolve":
		return c.resolve(ctx)
	case StepRun + " begin":
		return c.runnerBegin(ctx)
	case StepRun + " command", StepRun + " end", StepRun + " resume", StepRun + " refire":
		return c.through(ctx, c.verb != "end")
	}
	// A verb that reads: it reads the export.
	return c.child(ctx, c.body(), c.args, c.Out)
}

// decided reports a machine or store answer: nothing, a refusal, or a fault.
func (c *call) decided(err error) int {
	switch {
	case err == nil:
		return exitOK
	case errors.Is(err, steps.ErrRefused), errors.Is(err, steps.ErrUndefined), errors.Is(err, steps.ErrUnreadable),
		errors.Is(err, steps.ErrNotDelivered), errors.Is(err, store.ErrNoStepRun):
		return c.fail(exitRefused, err)
	}
	return c.fail(exitFailed, err)
}

func (c *call) env(name string) string {
	for _, e := range slices.Backward(c.Env) {
		if v, ok := strings.CutPrefix(e, name+"="); ok {
			return v
		}
	}
	return ""
}

// adopt takes over the cache as it stands the first time the machine decides
// in a worktree: its runs keep their records and take no more.
func (c *call) adopt(ctx context.Context) error {
	adopted, _, err := c.st.StepCache(ctx, c.worktree)
	if err != nil || adopted {
		return err
	}
	found, err := c.found()
	if err != nil {
		return err
	}
	return c.st.AdoptStepCache(ctx, c.worktree, found)
}

// newRun lets the body issue the run id and directory, and opens the run.
func (c *call) newRun(ctx context.Context) int {
	var out bytes.Buffer
	rc := c.child(ctx, c.body(), c.args, &out)
	if rc != exitOK {
		_, _ = c.Out.Write(out.Bytes())
		return rc
	}
	id := strings.TrimSpace(out.String())
	branch, _ := c.gitAt(ctx, "branch", "--show-current")
	unit := store.StepUnit{Worktree: c.worktree, Branch: branch, Kind: c.env("PLANWRIGHT_STEP_UNIT_KIND")}
	if err := c.st.OpenStepRun(ctx, unit, id, store.StepLive); err != nil {
		return c.fail(exitFailed, err)
	}
	fmt.Fprintln(c.Out, id)
	return exitOK
}

// beginFlags reads a begin's arguments, which name a run, a point and a step
// and may name the point a re-fire's step was declared at.
func (c *call) beginFlags() (map[string]string, bool) {
	f, ok := flags(c.rest)
	for name := range f {
		ok = ok && slices.Contains([]string{"--run", "--point", "--step", "--refire-of"}, name)
	}
	return f, ok && runID.MatchString(f["--run"]) && steps.KnownPoint(f["--point"]) && steps.KnownStep(f["--step"])
}

func (c *call) begin(ctx context.Context) int {
	f, ok := c.beginFlags()
	if !ok {
		return c.refuse(beginUsage)
	}
	head, err := c.head(ctx)
	if err != nil {
		return c.fail(exitFailed, err)
	}
	now := c.Clock.Now()
	return c.decided(c.st.UpdateStepRun(ctx, c.worktree, f["--run"], func(sr *store.StepRun) error {
		return steps.BeginStep(sr, f["--point"], f["--step"], f["--refire-of"], now, head)
	}))
}

// write records a step's end, its skip, a point's completion or a full-suite
// run. The machine decides first, on a copy; the retained body then writes
// the record as it always did, and the machine takes it with the core's own
// stamps in place of the ones the body was handed.
func (c *call) write(ctx context.Context) int {
	f, ok := flags(c.rest)
	if !ok {
		return c.refuse("write: a flag is missing its value")
	}
	_, suite := f["--full-suite"]
	for _, s := range stampFlags {
		// A full-suite record times the suite runner's own wait and run: the
		// core stamps none of it.
		if _, given := f[s]; given && !suite {
			return c.refuse("%s: the core stamps a record's times from its own clock and its heads from git; a caller supplies neither", s)
		}
	}
	sr, err := c.st.StepRun(ctx, c.worktree, f["--run"])
	if err != nil {
		return c.decided(err)
	}
	end, err := c.head(ctx)
	if err != nil {
		return c.fail(exitFailed, err)
	}
	now := c.Clock.Now()
	args := slices.Clone(c.args)
	_, completion := f["--completion"]
	switch {
	case suite:
	case completion:
		if c.last, err = c.lastPass(ctx, f["--point"]); err != nil {
			return c.decided(err)
		}
		if _, err := steps.CompletePoint(sr, f["--point"], c.last, now); err != nil {
			return c.decided(err)
		}
		args = append(args, "--head", end)
	default:
		st, err := c.judge(sr, f, now)
		if err != nil {
			return c.decided(err)
		}
		if st.StartHead == "" {
			st.StartHead = end
		}
		args = append(args, "--head", st.StartHead, "--end-head", end, "--start", c.passable())
	}
	var out bytes.Buffer
	if rc := c.child(ctx, c.body(), args, io.MultiWriter(c.Out, &out)); rc != exitOK {
		return rc
	}
	return c.decided(c.take(ctx, out.Bytes(), false, now, end))
}

// judge is the machine's answer to a step record's write, on a copy of the
// run. The kind a caller names must be the one the step resolved as, since
// the delivery rule reads it.
func (c *call) judge(sr *store.StepRun, f map[string]string, now time.Time) (steps.Stamps, error) {
	rec := record{Type: "step", Point: f["--point"], Step: f["--step"], Outcome: f["--outcome"]}
	for _, p := range sr.Points {
		for _, st := range p.Steps {
			if p.Point == rec.Point && st.Step == rec.Step && st.Kind != steps.KindNone && st.Kind != f["--kind"] {
				return steps.Stamps{}, fmt.Errorf("%w: step %s resolved as a %s step, not a %s one", steps.ErrRefused, rec.Step, st.Kind, f["--kind"])
			}
		}
	}
	return apply(sr, rec, nil, false, time.Time{}, "", now)
}

// passable is a start the retained body lets through. That body judges a
// start as a caller's claim (too near its own clock, or a round number of
// minutes from it, reads as invented), and the core's own stamps are no
// claim: they replace this one once the record is written.
func (c *call) passable() string {
	t := c.BodyClock.Now().UTC().Add(-97 * time.Second)
	if t.Second() == 0 {
		t = t.Add(-4 * time.Second)
	}
	return t.Format(stamp)
}

// stampsOf is the lines of a record the core stamps: a step's times and
// heads, the source of a session step's start, and a completion's head. end
// is the head git holds now. The truth check over stored records reads a
// start with no source as a caller's claim.
func stampsOf(rec record, st steps.Stamps, end string) map[string]string {
	set := map[string]string{}
	switch rec.Type {
	case "completion":
		set["head"] = end
	case "step":
		set["start"], set["end"] = st.Start.UTC().Format(stamp), st.End.UTC().Format(stamp)
		set["head"], set["end-head"] = st.StartHead, end
		if st.StartHead == "" {
			set["head"] = end
		}
		if (rec.Kind == steps.KindSkill || rec.Kind == steps.KindPrompt) && rec.Outcome != steps.OutcomeSkipped {
			set["start-source"] = "begin"
		}
	}
	if end == "" {
		delete(set, "head")
		delete(set, "end-head")
	}
	return set
}

// printed is the record files a retained body's output names, by run: a
// field of a line that is the path of a record file in the cache.
func (c *call) printed(out []byte) map[string][]string {
	got := map[string][]string{}
	for line := range strings.Lines(string(out)) {
		for field := range strings.SplitSeq(strings.TrimSuffix(line, "\n"), "\t") {
			if !filepath.IsAbs(field) || !recordName.MatchString(filepath.Base(field)) {
				continue
			}
			dir, err := filepath.EvalSymlinks(filepath.Dir(field))
			if err != nil || filepath.Dir(dir) != c.cache() || !runID.MatchString(filepath.Base(dir)) {
				continue
			}
			run, name := filepath.Base(dir), filepath.Base(field)
			if !slices.Contains(got[run], name) {
				got[run] = append(got[run], name)
			}
		}
	}
	return got
}

// listing is a run directory's record files as one read found them.
type listing struct {
	files map[string][]byte
	names []string
}

// listPrinted reads each held run's record files once, and refuses a record
// the body printed that this reading does not hold.
func (c *call) listPrinted(runs []store.StepRun, printed map[string][]string) (map[string]listing, error) {
	listed := map[string]listing{}
	for _, r := range runs {
		files, names, err := recordFiles(c.dir, r.Run)
		if err != nil {
			return nil, err
		}
		listed[r.Run] = listing{files, names}
	}
	for run, names := range printed {
		l, ok := listed[run]
		if !ok {
			return nil, fmt.Errorf("%w: the body printed a record of run %s, which the machine does not hold", steps.ErrRefused, run)
		}
		for _, n := range names {
			if !slices.Contains(l.names, n) {
				return nil, fmt.Errorf("%w: the body printed %s of run %s, which it never wrote", steps.ErrRefused, n, run)
			}
		}
	}
	return listed, nil
}

// take moves the machine by each record file a retained body printed it
// wrote, stores the record with the core's stamps and rewrites its file to
// match. A record the machine refuses is set aside with the others printed
// beside it. begins says a pass the files end had no begin of its own, so it
// began at began on head.
func (c *call) take(ctx context.Context, out []byte, begins bool, began time.Time, head string) error {
	_, runs, err := c.st.StepCache(ctx, c.worktree)
	if err != nil {
		return err
	}
	now := c.Clock.Now()
	end, _ := c.head(ctx)
	printed := c.printed(out)
	listed, err := c.listPrinted(runs, printed)
	if err != nil {
		return err
	}
	for _, r := range runs {
		files, names := listed[r.Run].files, listed[r.Run].names
		fresh := slices.DeleteFunc(slices.Clone(names), func(n string) bool {
			return !slices.Contains(printed[r.Run], n) ||
				slices.ContainsFunc(r.Records, func(rec store.StepRecord) bool { return rec.Name == n })
		})
		if len(fresh) == 0 {
			continue
		}
		stamped := map[string][]byte{}
		err = c.st.UpdateStepRun(ctx, c.worktree, r.Run, func(sr *store.StepRun) error {
			for _, n := range fresh {
				rec, err := parseRecord(n, files[n])
				if err != nil {
					return err
				}
				if err := rec.named(); err != nil {
					return err
				}
				st, err := apply(sr, rec, c.last, begins, began, head, now)
				if err != nil {
					return err
				}
				last := &sr.Records[len(sr.Records)-1]
				last.Seq, last.Name, last.Body = rec.Seq, rec.Name, restamp(rec.Body, stampsOf(rec, st, end))
				stamped[n] = last.Body
			}
			return nil
		})
		if err != nil {
			for _, n := range fresh {
				err = errors.Join(err, setAside(c.dir, r.Run, n))
			}
			return err
		}
		for _, n := range fresh {
			if err := c.put(filepath.Join(r.Run, n), stamped[n]); err != nil {
				return err
			}
		}
	}
	return nil
}

// resolve lets the body resolve the points, and records a resolve that
// delivered its steps as the delivery.
func (c *call) resolve(ctx context.Context) int {
	var out bytes.Buffer
	if rc := c.child(ctx, c.body(), c.args, io.MultiWriter(c.Out, &out)); rc != exitOK {
		return rc
	}
	now := c.Clock.Now()
	return c.decided(c.st.UpdateStepRun(ctx, c.worktree, value(c.rest, "--run"), func(sr *store.StepRun) error {
		for i := 0; i < len(c.rest); i++ {
			if c.rest[i] == "--run" {
				i++
				continue
			}
			if strings.HasPrefix(c.rest[i], "-") {
				continue
			}
			rows, err := steps.ParseRows(out.String(), c.rest[i])
			if err != nil {
				return err
			}
			if err := steps.ResolvePoint(sr, c.rest[i], rows, now); err != nil {
				return err
			}
		}
		return nil
	}))
}

// through runs a runner verb that may record, and takes what it recorded:
// the pass began when the verb did, unless an earlier verb began it.
func (c *call) through(ctx context.Context, begins bool) int {
	began := c.Clock.Now()
	head, _ := c.head(ctx)
	var out bytes.Buffer
	rc := c.child(ctx, c.body(), c.args, io.MultiWriter(c.Out, &out))
	if err := c.take(ctx, out.Bytes(), begins, began, head); err != nil {
		return c.decided(err)
	}
	return rc
}

// runnerBegin is the runner's begin of a session-hosted command: the pass is
// begun once the runner left its pending state, and a begin that recorded
// the step itself (a skip, an expired wait) is taken as recorded.
func (c *call) runnerBegin(ctx context.Context) int {
	began := c.Clock.Now()
	head, _ := c.head(ctx)
	var out bytes.Buffer
	rc := c.child(ctx, c.body(), c.args, io.MultiWriter(c.Out, &out))
	if err := c.take(ctx, out.Bytes(), true, began, head); err != nil {
		return c.decided(err)
	}
	run, point, step := value(c.rest, "--run"), value(c.rest, "--point"), value(c.rest, "--step")
	if rc != exitOK || !runID.MatchString(run) || !steps.KnownPoint(point) || !steps.KnownStep(step) {
		return rc
	}
	if _, err := c.dir.Lstat(filepath.Join(run, "runner-pending-"+point+"-"+step)); err != nil {
		return rc
	}
	return c.decided(c.st.UpdateStepRun(ctx, c.worktree, run, func(sr *store.StepRun) error {
		return steps.BeginStep(sr, point, step, value(c.rest, "--refire-of"), began, head)
	}))
}

// observe adds a completion the retained body accepted to the slice's shadow
// record: whether the machine, walked through the same run, agrees. A
// completion is observed once, as it is written, so a failure here leaves it
// uncompared for good, with whatever step the machine refused before it, and
// changes nothing the caller sees.
func (c *call) observe(ctx context.Context, mech *liveswitch.Mechanism) {
	f, ok := flags(c.rest)
	if !ok || !runID.MatchString(f["--run"]) || c.locate(ctx) != nil {
		return
	}
	r, err := c.cacheRoot()
	if err != nil {
		return
	}
	last, err := c.lastPass(ctx, f["--point"])
	if err != nil {
		last = func(store.StepRecord) (applied, known bool, _ error) { return false, false, err }
	}
	refused, judged := replay(r, f["--run"], f["--point"], last)
	if !judged {
		return
	}
	o := liveswitch.Observation{}
	if len(refused) > 0 {
		o.Differs, o.Case = steps.Verdict, refused
	}
	_ = mech.Trial(ctx, steps.Slice.Name, "", o)
}

// offBegin is begin while the machine does not decide: the core's reading of
// its clock and of git is kept in the store for the step's write to use, so
// a caller can leave its stamps to the core before the switch turns on.
func (c *call) offBegin(ctx context.Context) int {
	f, ok := c.beginFlags()
	if !ok {
		return c.refuse(beginUsage)
	}
	if c.st == nil {
		return c.fail(exitFailed, errors.New("begin: the core has no store it can read, so there is nowhere to keep the step's begin"))
	}
	if err := c.locate(ctx); err != nil {
		return c.fail(exitRefused, err)
	}
	r, err := c.cacheRoot()
	if errors.Is(err, fs.ErrNotExist) {
		return c.refuse("--run: no such run")
	} else if err != nil {
		return c.fail(exitRefused, err)
	}
	if info, err := r.Lstat(f["--run"]); err != nil || !info.IsDir() {
		return c.refuse("--run: no such run")
	}
	head, err := c.head(ctx)
	if err != nil {
		return c.fail(exitFailed, err)
	}
	if err := c.st.PutStepBegin(ctx, c.worktree, f["--run"], f["--point"], f["--step"], c.Clock.Now(), head); err != nil {
		return c.fail(exitFailed, err)
	}
	return exitOK
}

// offWrite is a write that names no stamp while the machine does not decide.
// A skip, or a step the core began, is written by the retained body and
// stamped by the core; anything else is the body's own to answer.
func (c *call) offWrite(ctx context.Context) int {
	f, _ := c.beginFlagsOf()
	if f == nil || c.st == nil || c.locate(ctx) != nil {
		return c.replace(ctx)
	}
	r, err := c.cacheRoot()
	if errors.Is(err, fs.ErrNotExist) {
		return c.replace(ctx)
	} else if err != nil {
		return c.fail(exitRefused, err)
	}
	if err := unlinked(r, f["--run"]); err != nil {
		return c.fail(exitRefused, err)
	}
	end, err := c.head(ctx)
	if err != nil {
		return c.replace(ctx)
	}
	now := c.Clock.Now()
	st := steps.Stamps{Start: now, End: now, StartHead: end}
	began := false
	if f["--outcome"] != steps.OutcomeSkipped {
		at, head, ok, err := c.st.StepBegin(ctx, c.worktree, f["--run"], f["--point"], f["--step"])
		if err != nil {
			return c.fail(exitFailed, err)
		}
		if !ok {
			return c.replace(ctx)
		}
		st.Start, st.StartHead, began = at, head, true
	}
	var out bytes.Buffer
	args := append(slices.Clone(c.args), "--head", st.StartHead, "--end-head", end, "--start", c.passable())
	rc := c.child(ctx, c.body(), args, &out)
	if rc != exitOK {
		_, _ = c.Out.Write(out.Bytes())
		return rc
	}
	if err := c.sameCache(); err != nil {
		return c.fail(exitFailed, err)
	}
	if err := c.stampWritten(strings.TrimSuffix(out.String(), "\n"), f["--run"], st, end, began); err != nil {
		return c.fail(exitFailed, err)
	}
	if began {
		// The record is written; a begin left behind is only replaced by the
		// step's next begin.
		drop := c.dropBegin
		if drop == nil {
			drop = c.st.DropStepBegin
		}
		if err := drop(ctx, c.worktree, f["--run"], f["--point"], f["--step"]); err != nil {
			fmt.Fprintf(c.Err, "%s.sh: warning: the step's begin reading was not cleared: %v\n", c.script, err)
		}
	}
	_, _ = c.Out.Write(out.Bytes())
	return rc
}

// stampWritten puts the core's stamps in the record an off write's body
// printed, or sets that record aside: unstamped, it carries the start the
// body was handed. began says the start was read at a begin.
func (c *call) stampWritten(path, run string, st steps.Stamps, end string, began bool) error {
	name := filepath.Base(path)
	if filepath.Dir(path) != filepath.Join(c.cache(), run) || !recordName.MatchString(name) {
		err := fmt.Errorf("the shell body printed %q, no record of run %s", path, run)
		if dir := filepath.Dir(path); filepath.Dir(dir) == c.cache() && runID.MatchString(filepath.Base(dir)) &&
			recordName.MatchString(name) && unlinked(c.dir, filepath.Base(dir)) == nil {
			err = errors.Join(err, setAside(c.dir, filepath.Base(dir), name))
		}
		return err
	}
	body, err := c.dir.ReadFile(filepath.Join(run, name))
	var rec record
	if err == nil {
		rec, err = parseRecord(name, body)
	}
	if err == nil {
		err = rec.named()
	}
	if err == nil && rec.Type != "step" {
		err = fmt.Errorf("%w: the shell body printed a %s record, not a step's", steps.ErrUnreadable, rec.Type)
	}
	if err == nil {
		set := stampsOf(rec, st, end)
		if !began {
			delete(set, "start-source")
		}
		err = c.put(filepath.Join(run, name), restamp(body, set))
	}
	if err != nil {
		if linkErr := unlinked(c.dir, run); linkErr != nil {
			return errors.Join(err, linkErr)
		}
		return errors.Join(err, setAside(c.dir, run, name))
	}
	return nil
}

// beginFlagsOf is the run, point and step a write names, when it names all
// three as a begin would.
func (c *call) beginFlagsOf() (map[string]string, bool) {
	f, ok := flags(c.rest)
	if !ok || !runID.MatchString(f["--run"]) || !steps.KnownPoint(f["--point"]) || !steps.KnownStep(f["--step"]) {
		return nil, false
	}
	return f, true
}
