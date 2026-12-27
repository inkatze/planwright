package readiness

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"regexp"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/store"
)

// maxPathReads bounds how many commits one judgement reads the files of; a
// commit past it stays unread, which no condition takes for a pass.
const maxPathReads = 50

// Reader is the forge as the computation reads it.
type Reader interface {
	State(ctx context.Context, repo, n string) (forge.State, error)
	CommitPaths(ctx context.Context, repo, sha string) ([]string, error)
	// File is the file at path as the commit ref holds it, nil when it holds
	// none.
	File(ctx context.Context, repo, path, ref string) ([]byte, error)
	DefaultBranch(ctx context.Context, repo string) (string, error)
	BranchHead(ctx context.Context, repo, branch string) (string, error)
	SettingsLayer(ctx context.Context, repo, ref string) ([]byte, error)
}

// Records is the store as the computation reads it.
type Records interface {
	SessionAt(ctx context.Context, worktree string) (*call.Session, error)
	StepRunsOnBranch(ctx context.Context, branch string) ([]store.StepRun, error)
	FlipApprovals(ctx context.Context, target string) ([]store.FlipApproval, error)
}

// Switch is the slice's live switch.
type Switch interface {
	DecidingFor(ctx context.Context, slice, rules, program string) (state string, live bool, err error)
	Trial(ctx context.Context, slice, rules string, o liveswitch.Observation) error
}

// Switched is what a judgement read of the switch: off, live, or unknown
// when its state could not be read.
type Switched int

// The readings a judgement takes of the switch.
const (
	SwitchOff Switched = iota
	SwitchLive
	SwitchUnknown
)

// Judge computes verdicts for the session working in a worktree.
type Judge struct {
	Forge    Reader
	Store    Records
	Switch   Switch
	Settings func(ctx context.Context, row *call.Session, layer Layer) (Config, error)
	// Reread says the caller reads its checks again and calls once more when
	// answered ErrReadAgain, that second call without Reread.
	Reread bool
	// Moved is <reviewed head>..<head> as the shell judged them, when it
	// failed cadence for one reason alone, the commits between; else empty.
	Moved string
}

// ErrReadAgain asks a caller that offered a second reading for it. The shell's
// read of the checks and the core's are moments apart, and a check that
// finished between them is two inputs and no difference, so the first
// reading's difference on ci is not observed and the second's is.
var ErrReadAgain = errors.New("readiness: the results differ on ci; read the checks again")

// Read gathers one pull request's input from st, its current state on the
// forge: the store's step runs of its head branch and the approval records
// for its ready flip, and the files of the commits a condition needs.
func Read(ctx context.Context, f Reader, r Records, repo, n string, st forge.State, cfg Config) (Input, error) {
	runs, err := r.StepRunsOnBranch(ctx, st.Head)
	if err != nil {
		return Input{}, err
	}
	approvals, err := r.FlipApprovals(ctx, repo+"#"+n)
	if err != nil {
		return Input{}, err
	}
	in := Input{Kind: KindOf(st.Head), State: st, Runs: runs, Config: cfg}
	for _, a := range approvals {
		in.Approvals = append(in.Approvals, Approval{ID: a.ID, Commit: a.Commit})
	}
	from := anchor(in)
	fillPaths(ctx, f, repo, &in, from)
	fillParks(ctx, f, repo, &in, from)
	return in, nil
}

// anchor is the earliest commit a record of the store's runs, or a billed
// hosted review, names: the conditions judge only the commits after it.
// It is -1 when none does.
func anchor(in Input) int {
	pos := map[string]int{}
	for i, c := range in.State.Commits {
		pos[c.SHA] = i
	}
	first := -1
	take := func(i int) {
		if first < 0 || i < first {
			first = i
		}
	}
	for _, run := range in.Runs {
		for _, r := range run.Records {
			if rec, ok := readRecord(r); ok {
				if i, in := pos[rec.Head]; in {
					take(i)
				}
			}
		}
	}
	if len(in.Config.HostedReviewChecks) > 0 {
		for i, c := range in.State.Commits {
			for _, r := range c.Checks {
				if r.State != forge.CheckSkipped && (matchesAny(in.Config.HostedReviewChecks, r.Name) || matchesAny(in.Config.HostedReviewChecks, checkKey(r))) {
					take(i)
				}
			}
		}
	}
	return first
}

// fillPaths reads the files of each commit after from, at most maxPathReads
// of them; one that cannot be read stays unread.
func fillPaths(ctx context.Context, f Reader, repo string, in *Input, from int) {
	if from < 0 {
		return
	}
	reads := 0
	for i := from + 1; i < len(in.State.Commits) && reads < maxPathReads; i++ {
		c := &in.State.Commits[i]
		if c.PathsRead {
			continue
		}
		reads++
		if paths, err := f.CommitPaths(ctx, repo, c.SHA); err == nil {
			c.Paths, c.PathsRead = paths, true
		}
	}
}

// awaiting is the heading of a ledger's Awaiting-input section, which runs to
// the next heading of its level.
var awaiting = regexp.MustCompile(`^## Awaiting input[ \t\r]*$`)

// outsideAwaiting is a ledger without its Awaiting-input section's body, as
// scripts/ready-flip.sh compares one.
func outsideAwaiting(ledger []byte) string {
	var b strings.Builder
	in := false
	for line := range strings.Lines(string(ledger)) {
		line = strings.TrimSuffix(line, "\n")
		if strings.HasPrefix(line, "## ") {
			in = false
		}
		if !in {
			b.WriteString(line + "\n")
		}
		if awaiting.MatchString(line) {
			in = true
		}
	}
	return strings.TrimRight(b.String(), "\n")
}

// fillParks reads, for each commit after from that touches only ledgers,
// whether it is a park: each ledger as the commit before it and the commit
// itself hold it, changed, and only in its Awaiting-input section. A ledger
// whose text is the same had something else changed, as its file mode, and that
// is no park. One that cannot be read stays out of Parks. A merge commit's files are never read, so the
// commits judged here follow each other.
func fillParks(ctx context.Context, f Reader, repo string, in *Input, from int) {
	if from < 0 {
		return
	}
	type at struct{ path, ref string }
	kept := map[at][]byte{}
	read := func(path, ref string) ([]byte, error) {
		if b, ok := kept[at{path, ref}]; ok {
			return b, nil
		}
		b, err := f.File(ctx, repo, path, ref)
		if err == nil {
			kept[at{path, ref}] = b
		}
		return b, err
	}
	park := func(before string, c forge.CommitState) (bool, error) {
		for _, p := range c.Paths {
			was, err := read(p, before)
			if err != nil {
				return false, err
			}
			now, err := read(p, c.SHA)
			if err != nil {
				return false, err
			}
			if was == nil || now == nil || bytes.Equal(was, now) || outsideAwaiting(was) != outsideAwaiting(now) {
				return false, nil
			}
		}
		return true, nil
	}
	in.Parks = map[string]bool{}
	for i := from + 1; i < len(in.State.Commits); i++ {
		c := in.State.Commits[i]
		if code, ok := changesCode(c); !ok || code || len(c.Paths) == 0 {
			continue
		}
		if ok, err := park(in.State.Commits[i-1].SHA, c); err == nil {
			in.Parks[c.SHA] = ok
		}
	}
}

func (j *Judge) compute(ctx context.Context, row *call.Session, repo, n string) (Verdict, error) {
	st, err := j.Forge.State(ctx, repo, n)
	if err != nil {
		return Verdict{}, err
	}
	if row.Repo == "" || row.Branch == "" || !strings.EqualFold(row.Repo, repo) || row.Branch != st.Head || !strings.EqualFold(st.HeadRepo, repo) {
		return Verdict{}, ErrNotItsPull
	}
	// The default branch, never the base, which the pull request's author
	// picks and could point at a branch committing relaxed settings; read at
	// the commit its head names, so no tag of its name answers for it.
	layer := func(ctx context.Context) ([]byte, error) {
		branch, err := j.Forge.DefaultBranch(ctx, repo)
		if err != nil {
			return nil, err
		}
		commit, err := j.Forge.BranchHead(ctx, repo, branch)
		if err != nil {
			return nil, err
		}
		return j.Forge.SettingsLayer(ctx, repo, commit)
	}
	cfg, err := j.Settings(ctx, row, layer)
	if err != nil {
		return Verdict{}, err
	}
	in, err := Read(ctx, j.Forge, j.Store, repo, n, st, cfg)
	if err != nil {
		return Verdict{}, err
	}
	return Compute(in), nil
}

// Verdict computes the verdict for a pull request, whatever the switch says,
// with the settings of the session working in worktree.
func (j *Judge) Verdict(ctx context.Context, worktree, repo, n string) (Verdict, error) {
	row, err := j.Store.SessionAt(ctx, worktree)
	if err != nil {
		return Verdict{}, err
	}
	if row == nil {
		return Verdict{}, ErrNoRow
	}
	return j.compute(ctx, row, repo, n)
}

// failed is the verdict of a computation that could not run, and its error,
// which says so when the call's deadline passed.
func failed(ctx context.Context, err error) (Verdict, error) {
	if errors.Is(context.Cause(ctx), context.DeadlineExceeded) && !errors.Is(err, context.DeadlineExceeded) {
		err = fmt.Errorf("its deadline passed: %w", err)
	}
	return Verdict{Kind: Other, Conditions: []Condition{{Name: "core", Detail: "the readiness computation could not run: " + oneLine(err.Error())}}}, err
}

// Judge is the call a shell path makes with its own results on the compared
// fields. While the switch is off for the session's program it decides
// nothing: the call is observed for the slice's shadow window and an empty
// verdict comes back, and one with no session row or no field is not judged;
// one that differs on ci is ErrReadAgain while the caller offers to read again.
// Live, the core's verdict comes back, and one it cannot compute is not
// ready. A switch whose state cannot be read, or one on for a single program
// with no row read to name the session's, is unknown, with a verdict that is
// not ready; the caller decides what unknown means for it.
func (j *Judge) Judge(ctx context.Context, worktree, repo, n string, shell map[string]bool) (Switched, Verdict, error) {
	row, rerr := j.Store.SessionAt(ctx, worktree)
	program := ""
	if row != nil {
		program = row.Program
	}
	state, live, serr := j.Switch.DecidingFor(ctx, Slice.Name, "", program)
	if serr == nil && !live && state == store.SwitchProgram {
		if rerr == nil && row == nil {
			rerr = ErrNoRow
		}
		serr = rerr
	}
	if serr != nil {
		v, err := failed(ctx, serr)
		return SwitchUnknown, v, err
	}
	if !live {
		if row == nil || len(shell) == 0 {
			return SwitchOff, Verdict{}, rerr
		}
		v, err := j.compute(ctx, row, repo, n)
		if err != nil {
			_, err = failed(ctx, err)
			return SwitchOff, Verdict{}, err
		}
		o := liveswitch.Observation{SessionType: row.Type, Differs: v.Differs(shell)}
		if o.Differs == "ci" && j.Reread {
			return SwitchOff, Verdict{}, ErrReadAgain
		}
		if o.Differs != "" {
			o.Case = Comparison{Differs: o.Differs, Kind: v.Kind, Moved: j.Moved, Since: v.Reviewed + ".." + v.Head, Parked: v.Parked}
		}
		return SwitchOff, Verdict{}, j.Switch.Trial(ctx, Slice.Name, "", o)
	}
	if rerr == nil && row == nil {
		rerr = ErrNoRow
	}
	if rerr != nil {
		v, err := failed(ctx, rerr)
		return SwitchLive, v, err
	}
	v, err := j.compute(ctx, row, repo, n)
	if err != nil {
		v, err = failed(ctx, err)
		return SwitchLive, v, err
	}
	return SwitchLive, v, nil
}

// ErrUnjudged is a shell field the slice does not compare.
var ErrUnjudged = errors.New("readiness: the shadow compares only the fields ci and cadence")
