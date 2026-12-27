// Package readiness is the one ready-flip readiness computation: a pull
// request's verdict, from the store's records and the forge's current state,
// the same for every kind of unit. Nothing a session says about its own work
// is an input.
package readiness

import (
	"fmt"
	"io"
	"path"
	"regexp"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/store"
)

// Kind is the kind of unit a pull request carries. It is named in the
// verdict, and all it decides there is which spec's ledger a unit parks in.
type Kind string

// The kinds of unit.
const (
	SpecTask       Kind = "spec-task"
	Flight         Kind = "flight"
	MissionControl Kind = "mission-control"
	Other          Kind = "other"
)

var (
	specName       = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*$`)
	specTaskBranch = regexp.MustCompile(`^planwright/([a-z0-9][a-z0-9-]*)/task-[0-9]+(\.[0-9]+)?(-[0-9]+(\.[0-9]+)?)?$`)
	flightBranch   = regexp.MustCompile(`^planwright/flight/[a-z0-9]([a-z0-9-]*[a-z0-9])?$`)
	objectName     = regexp.MustCompile(`^([0-9a-f]{40}|[0-9a-f]{64})$`)
)

// CommitID reports whether s is a commit's full id.
func CommitID(s string) bool { return objectName.MatchString(s) }

// KindOf reads a unit's kind from its branch.
func KindOf(branch string) Kind {
	switch {
	case specTaskBranch.MatchString(branch):
		return SpecTask
	case flightBranch.MatchString(branch) && strings.HasPrefix(branch, "planwright/flight/mc-"):
		return MissionControl
	case flightBranch.MatchString(branch):
		return Flight
	}
	return Other
}

// Fields are the conditions the slice's shadow run compares with the shell
// paths it replaces, which judge the same two things.
var Fields = []string{"ci", "cadence"}

// Slice is the computation's live switch.
var Slice = liveswitch.Slice{
	Name:      "readiness",
	GoLive:    "12.1",
	Kind:      liveswitch.Replaces,
	Fields:    Fields,
	WindowKey: liveswitch.WindowAfterEngine,
	Package:   "core/internal/readiness",
	Code:      Code,
	Intended:  intended,
}

// The statuses planwright posts on the head it flips; they describe the
// flip, so they are never one of its conditions.
var flipStatuses = []string{"planwright/pre-ready-flip", "planwright/pre-spec-ready-flip"}

// Config is what a repository sets for its readiness.
type Config struct {
	// OperatorFacingPaths are globs (whole path, `*` spanning `/`) whose
	// change waits on the operator's approval record.
	OperatorFacingPaths []string
	// HostedReviewChecks are globs naming the check of a hosted reviewer
	// that bills per run.
	HostedReviewChecks []string
	// ExcludedChecks are <workflow>/<check> names describing the base, not
	// the pull request, matched exactly against a workflow's check runs only.
	ExcludedChecks []string
	// SpecRoot is the directory of the repository that holds its specs, empty
	// when none is known.
	SpecRoot string
}

// Approval is an operator approval record for a pull request's ready flip.
type Approval struct {
	ID     string
	Commit string
}

// Input is everything one verdict reads.
type Input struct {
	Kind  Kind
	State forge.State
	// Runs are the store's step runs of the unit's branch.
	Runs      []store.StepRun
	Approvals []Approval
	Config    Config
	// Parks says of a commit that touches only ledgers, by its id, whether it
	// changed the text of their Awaiting-input section alone; one that is absent
	// was not read.
	Parks map[string]bool
}

// Condition is one condition of the verdict.
type Condition struct {
	Name   string
	Pass   bool
	Detail string
}

// Defect is something done against a rule that the flip cannot undo, so it
// is reported and never holds the flip.
type Defect struct {
	Name   string
	Detail string
}

// Verdict is the computation's answer.
type Verdict struct {
	Ready      bool
	Kind       Kind
	Head       string
	Conditions []Condition
	Defects    []Defect
	// Reviewed is the reviewed head of a cadence that passed, and Parked
	// counts the commits after it when each of them is a park.
	Reviewed string
	Parked   int
}

// Compute judges one pull request.
func Compute(in Input) Verdict {
	st := in.State
	v := Verdict{Kind: in.Kind, Head: st.HeadSHA}
	head := headCommit(st)
	cadence, reviewed, parked := cadenceCondition(in)
	v.Reviewed, v.Parked = reviewed, parked
	v.Conditions = []Condition{
		forgeCondition(st, head),
		openCondition(st),
		ciCondition(st, head, in.Config),
		cadence,
	}
	if c, ok := operatorCondition(st, in.Approvals, in.Config); ok {
		v.Conditions = append(v.Conditions, c)
	}
	v.Defects = hostedDefects(st, in.Config)
	v.Ready = !slices.ContainsFunc(v.Conditions, func(c Condition) bool { return !c.Pass })
	return v
}

func (v Verdict) condition(name string) *Condition {
	for i := range v.Conditions {
		if v.Conditions[i].Name == name {
			return &v.Conditions[i]
		}
	}
	return nil
}

// Differs names the first of the compared fields on which the shell path's
// result differs from this verdict, or "" when they agree on every field the
// shell judged.
func (v Verdict) Differs(shell map[string]bool) string {
	for _, f := range Fields {
		pass, judged := shell[f]
		if !judged {
			continue
		}
		c := v.condition(f)
		if c == nil || c.Pass != pass {
			return f
		}
	}
	return ""
}

// Print writes the verdict, then one line a condition and a defect.
func (v Verdict) Print(w io.Writer) error {
	word := "not-ready"
	if v.Ready {
		word = "ready"
	}
	var b strings.Builder
	fmt.Fprintf(&b, "verdict\t%s\t%s\t%s\n", word, v.Kind, oneLine(v.Head))
	for _, c := range v.Conditions {
		res := "fail"
		if c.Pass {
			res = "pass"
		}
		fmt.Fprintf(&b, "cond\t%s\t%s\t%s\n", c.Name, res, oneLine(c.Detail))
	}
	for _, d := range v.Defects {
		fmt.Fprintf(&b, "defect\t%s\t%s\n", d.Name, oneLine(d.Detail))
	}
	_, err := io.WriteString(w, b.String())
	return err
}

// oneLine keeps a forge-supplied value inside its field.
func oneLine(s string) string {
	return strings.Map(func(r rune) rune {
		if r < ' ' || r == 0x7f {
			return ' '
		}
		return r
	}, s)
}

func short(sha string) string {
	if len(sha) > 12 {
		return sha[:12]
	}
	return sha
}

// headCommit is the index of the head among the commits, or -1 when the last
// commit read is not the head.
func headCommit(st forge.State) int {
	if n := len(st.Commits); n > 0 && st.Commits[n-1].SHA == st.HeadSHA {
		return n - 1
	}
	return -1
}

func forgeCondition(st forge.State, head int) Condition {
	c := Condition{Name: "forge"}
	switch {
	case !st.Whole:
		why := st.Why
		if why == "" {
			why = "a part of it could not be read"
		}
		c.Detail = "the pull request's state was not read whole: " + why
	case !objectName.MatchString(st.HeadSHA):
		c.Detail = "the pull request's head could not be read"
	case head < 0:
		c.Detail = "the last commit read is not the head " + short(st.HeadSHA)
	default:
		c.Pass, c.Detail = true, "read whole at "+short(st.HeadSHA)
	}
	return c
}

func openCondition(st forge.State) Condition {
	switch {
	case st.Merged:
		return Condition{Name: "open", Detail: "the pull request is merged"}
	case !st.Open:
		return Condition{Name: "open", Detail: "the pull request is closed"}
	}
	return Condition{Name: "open", Pass: true, Detail: "the pull request is open"}
}

// checkKey is how a check is told from the others on its commit: a check run
// by its workflow and name, a commit status by its context.
func checkKey(c forge.CheckRun) string {
	if c.Workflow != "" {
		return c.Workflow + "/" + c.Name
	}
	return c.Name
}

// unstarted is a run queued with no start time yet, newer than any run of
// its check that has started.
func unstarted(r forge.CheckRun) bool { return r.State == forge.CheckPending && r.At.IsZero() }

// runKey tells the runs of one check from another's; a commit status and a
// check run are never the same check, whatever their names.
func runKey(r forge.CheckRun) string {
	if r.Status {
		return "\x00status\x00" + r.Name
	}
	return checkKey(r)
}

// latest keeps each check's latest run, a re-run superseding the runs before
// it; runs with the same time keep the later one read. A check whose latest
// run in another suite failed keeps that failure instead: a pull request's
// green run must not hide a push's red one of the same workflow.
func latest(runs []forge.CheckRun) []forge.CheckRun {
	newer := func(r, than forge.CheckRun) bool {
		return unstarted(r) || !unstarted(than) && !r.At.Before(than.At)
	}
	type inSuite struct {
		key   string
		suite int
	}
	idx := map[string]int{}
	bySuite := map[inSuite]forge.CheckRun{}
	var out []forge.CheckRun
	for _, r := range runs {
		k := runKey(r)
		if i, seen := idx[k]; !seen {
			idx[k] = len(out)
			out = append(out, r)
		} else if newer(r, out[i]) {
			out[i] = r
		}
		s := inSuite{k, r.Suite}
		if prev, seen := bySuite[s]; !seen || newer(r, prev) {
			bySuite[s] = r
		}
	}
	for _, r := range runs {
		i := idx[runKey(r)]
		if bySuite[inSuite{runKey(r), r.Suite}] == r && runFailed(r) && !runFailed(out[i]) {
			out[i] = r
		}
	}
	return out
}

// runFailed is a finished run that did not pass.
func runFailed(r forge.CheckRun) bool {
	switch r.State {
	case forge.CheckSuccess, forge.CheckNeutral, forge.CheckSkipped, forge.CheckPending:
		return false
	}
	return true
}

func ciCondition(st forge.State, head int, cfg Config) Condition {
	c := Condition{Name: "ci"}
	var runs []forge.CheckRun
	if head >= 0 {
		runs = st.Commits[head].Checks
	}
	var pending, failing []string
	greens := 0
	counted := 0
	for _, r := range latest(runs) {
		// Only a workflow's check run is ever excluded: a status or a run no
		// workflow made could carry an excluded check's name.
		excluded := r.Workflow != "" && !r.Status && slices.Contains(cfg.ExcludedChecks, checkKey(r))
		if excluded || slices.Contains(flipStatuses, r.Name) {
			continue
		}
		counted++
		switch r.State {
		case forge.CheckSuccess:
			greens++
		case forge.CheckNeutral, forge.CheckSkipped:
		case forge.CheckPending:
			pending = append(pending, r.Name)
		default:
			failing = append(failing, r.Name)
		}
	}
	at := " on " + short(st.HeadSHA)
	switch {
	case len(failing) > 0:
		c.Detail = "checks failing: " + strings.Join(failing, ", ") + at
	case len(pending) > 0:
		c.Detail = "checks pending: " + strings.Join(pending, ", ") + at
	case counted == 0:
		c.Detail = "no check has reported" + at
	case greens == 0:
		c.Detail = "no check has succeeded" + at
	default:
		c.Pass, c.Detail = true, fmt.Sprintf("%d check(s) green%s", greens, at)
	}
	return c
}

// bookkeeping is a unit's ledger: a spec bundle's tasks.md, which the
// ready-flip helper parks in. A commit touching nothing else changes no code,
// but it leaves a review standing only when it is a park (Input.Parks).
func bookkeeping(p string) bool { return strings.HasSuffix(p, "/tasks.md") }

// ledgerOf names the spec whose ledger every path is: a tasks.md in the
// spec's own directory, directly under the spec root. When spec is not empty
// it is the only one that will do. It is empty when a path is anything else.
func ledgerOf(root, spec string, paths []string) string {
	for _, p := range paths {
		dir := path.Dir(p)
		name := path.Base(dir)
		if root == "" || path.Base(p) != "tasks.md" || path.Dir(dir) != root || !specName.MatchString(name) || spec != "" && name != spec {
			return ""
		}
		spec = name
	}
	return spec
}

// changesCode reports whether a commit changes code, and false with ok false
// when its files were not read.
func changesCode(c forge.CommitState) (code, ok bool) {
	if !c.PathsRead {
		return false, false
	}
	return slices.ContainsFunc(c.Paths, func(p string) bool { return !bookkeeping(p) }), true
}

// record is the part of a stored record the audit reads.
type record struct {
	Type, Point, Step, Outcome, Head string
	Seq                              int
}

func readRecord(r store.StepRecord) (record, bool) {
	out := record{Point: r.Point, Step: r.Step, Outcome: r.Outcome, Seq: r.Seq}
	body := string(r.Body)
	if body == "" || !strings.HasSuffix(body, "\n") {
		return out, false
	}
	for line := range strings.Lines(body) {
		key, val, ok := strings.Cut(strings.TrimSuffix(line, "\n"), "\t")
		if !ok {
			return out, false
		}
		switch key {
		case "type":
			out.Type = val
		case "head":
			out.Head = val
		}
	}
	return out, out.Type != ""
}

func reviewPoint(p string) bool { return p == "convergence" || p == "post-pr" }

// cadenceCondition judges the newest converged run, and gives
// Verdict.Reviewed and Verdict.Parked.
func cadenceCondition(in Input) (Condition, string, int) {
	st, runs := in.State, in.Runs
	c := Condition{Name: "cadence"}
	pos := map[string]int{}
	for i, cm := range st.Commits {
		pos[cm.SHA] = i
	}
	// A record that cannot be read fails the condition only in the run it
	// judges, or when no run converged, so one bad record in a run the
	// condition never judges cannot hold every later flip.
	var chosen *store.StepRun
	var recs []record
	unreadable, chosenUnreadable := "", ""
	for i := range runs {
		var rs []record
		converged, bad := false, ""
		for _, r := range runs[i].Records {
			rec, ok := readRecord(r)
			if !ok {
				if bad == "" {
					bad = fmt.Sprintf("record %d of run %s could not be read", r.Seq, runs[i].Run)
				}
				continue
			}
			_, inPull := pos[rec.Head]
			converged = converged || rec.Type == "completion" && rec.Point == "convergence" && inPull
			rs = append(rs, rec)
		}
		if bad != "" && unreadable == "" {
			unreadable = bad
		}
		if converged {
			chosen, recs, chosenUnreadable = &runs[i], rs, bad
		}
	}
	switch {
	case chosen == nil && unreadable != "":
		c.Detail = unreadable
		return c, "", 0
	case chosen == nil:
		c.Detail = "no convergence record in the store names a head of this pull request"
		return c, "", 0
	case chosenUnreadable != "":
		c.Detail = chosenUnreadable
		return c, "", 0
	}
	head, seq := "", -1
	for _, r := range recs {
		if !reviewPoint(r.Point) {
			continue
		}
		if r.Type == "step" && (r.Outcome == "halted" || r.Outcome == "failed") {
			c.Detail = fmt.Sprintf("run %s: the %s step %s %s", chosen.Run, r.Point, r.Step, r.Outcome)
			return c, "", 0
		}
		if r.Type == "completion" && r.Seq > seq {
			head, seq = r.Head, r.Seq
		}
	}
	at, ok := pos[head]
	if !ok {
		c.Detail = fmt.Sprintf("the reviewed head of run %s is not in the pull request", chosen.Run)
		return c, "", 0
	}
	// A spec task parks in its own spec's ledger. Another unit has none named
	// for it, so the first one it parks in is its only one.
	spec := ""
	if m := specTaskBranch.FindStringSubmatch(st.Head); m != nil {
		spec = m[1]
	}
	since := st.Commits[at+1:]
	parked := 0
	for _, cm := range since {
		code, read := changesCode(cm)
		switch {
		case !read:
			c.Detail = fmt.Sprintf("the files of commit %s, since the reviewed head %s, could not be read", short(cm.SHA), short(head))
			return c, "", 0
		case code:
			c.Detail = fmt.Sprintf("commit %s, since the reviewed head %s, changes code", short(cm.SHA), short(head))
			return c, "", 0
		case len(cm.Paths) == 0:
			continue
		}
		if spec = ledgerOf(in.Config.SpecRoot, spec, cm.Paths); spec == "" {
			c.Detail = fmt.Sprintf("commit %s, since the reviewed head %s, changes a tasks.md that is not the unit's own ledger", short(cm.SHA), short(head))
			return c, "", 0
		}
		park, read := in.Parks[cm.SHA]
		switch {
		case !read:
			c.Detail = fmt.Sprintf("the tasks.md that commit %s, since the reviewed head %s, changes could not be read", short(cm.SHA), short(head))
			return c, "", 0
		case !park:
			c.Detail = fmt.Sprintf("commit %s, since the reviewed head %s, changes something other than its tasks.md's Awaiting-input section", short(cm.SHA), short(head))
			return c, "", 0
		}
		parked++
	}
	if parked != len(since) {
		parked = 0
	}
	c.Pass = true
	c.Detail = fmt.Sprintf("run %s converged on %s; %d bookkeeping commit(s) since", chosen.Run, short(head), len(since))
	return c, head, parked
}

// pathMatch matches a whole path against a glob whose `*` spans `/` and `?`
// stands for one character; every other character is itself.
func pathMatch(glob, p string) bool {
	var re strings.Builder
	re.WriteString("^")
	for _, r := range glob {
		switch r {
		case '*':
			re.WriteString(".*")
		case '?':
			re.WriteString(".")
		default:
			re.WriteString(regexp.QuoteMeta(string(r)))
		}
	}
	re.WriteString("$")
	m, err := regexp.MatchString(re.String(), p)
	return err == nil && m
}

func matchesAny(globs []string, s string) bool {
	return slices.ContainsFunc(globs, func(g string) bool { return pathMatch(g, s) })
}

// operatorCondition holds a change to an operator-facing path to the
// operator's approval record for its current head. A pull request touching
// no listed path has no such condition.
func operatorCondition(st forge.State, approvals []Approval, cfg Config) (Condition, bool) {
	var touched []string
	for _, p := range st.Paths {
		if matchesAny(cfg.OperatorFacingPaths, p) {
			touched = append(touched, p)
		}
	}
	if len(touched) == 0 {
		return Condition{}, false
	}
	sort.Strings(touched)
	touched = slices.Compact(touched)
	paths := "; operator-facing: " + strings.Join(touched, ", ")
	for _, a := range approvals {
		if a.Commit == st.HeadSHA && objectName.MatchString(a.Commit) {
			return Condition{Name: "operator-approval", Pass: true,
				Detail: "approval record " + a.ID + " names " + short(st.HeadSHA) + paths}, true
		}
	}
	return Condition{Name: "operator-approval",
		Detail: "no operator approval record for the ready flip names " + short(st.HeadSHA) + paths}, true
}

type billedRun struct {
	commit int
	name   string
	at     time.Time
}

// hostedDefects names each run of a billed hosted reviewer its rule does not
// allow: once on the final head, and once after each fix round that changes
// code. A run is a defect when the next run of its check, or the final head,
// follows it with no code-changing commit between; a commit whose files were
// not read may have changed code, so no defect is claimed across it.
func hostedDefects(st forge.State, cfg Config) []Defect {
	if len(cfg.HostedReviewChecks) == 0 {
		return nil
	}
	byCheck := map[string][]billedRun{}
	var order []string
	for i, cm := range st.Commits {
		for _, r := range cm.Checks {
			if r.State != forge.CheckSkipped && (matchesAny(cfg.HostedReviewChecks, r.Name) || matchesAny(cfg.HostedReviewChecks, checkKey(r))) {
				k := runKey(r)
				if _, seen := byCheck[k]; !seen {
					order = append(order, k)
				}
				byCheck[k] = append(byCheck[k], billedRun{commit: i, name: r.Name, at: r.At})
			}
		}
	}
	var out []Defect
	for _, k := range order {
		out = append(out, checkDefects(st, byCheck[k])...)
	}
	return out
}

// checkDefects applies the hosted-review rule to the runs of one check.
func checkDefects(st forge.State, runs []billedRun) []Defect {
	sort.SliceStable(runs, func(a, b int) bool {
		if !runs[a].at.Equal(runs[b].at) {
			return runs[a].at.Before(runs[b].at)
		}
		return runs[a].commit < runs[b].commit
	})
	last := len(st.Commits) - 1
	codeBetween := func(a, b int) bool {
		for _, cm := range st.Commits[a+1 : b+1] {
			if code, read := changesCode(cm); code || !read {
				return true
			}
		}
		return false
	}
	var out []Defect
	twice := map[int]bool{}
	for k, r := range runs {
		sha := short(st.Commits[r.commit].SHA)
		switch {
		case k+1 < len(runs) && runs[k+1].commit == r.commit:
			if !twice[r.commit] {
				twice[r.commit] = true
				out = append(out, Defect{Name: "hosted-review", Detail: fmt.Sprintf("%s ran more than once on %s", r.name, sha)})
			}
		case k+1 < len(runs) && runs[k+1].commit > r.commit && !codeBetween(r.commit, runs[k+1].commit):
			out = append(out, Defect{Name: "hosted-review", Detail: fmt.Sprintf("%s ran on %s with no code fix round before its run on %s",
				r.name, sha, short(st.Commits[runs[k+1].commit].SHA))})
		case k+1 == len(runs) && r.commit < last && !codeBetween(r.commit, last):
			out = append(out, Defect{Name: "hosted-review", Detail: fmt.Sprintf("%s ran on %s with no code fix round before the final head %s",
				r.name, sha, short(st.Commits[last].SHA))})
		}
	}
	return out
}
