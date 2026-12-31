package readiness

import (
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/store"
)

const (
	headA = "a000000000000000000000000000000000000000"
	headB = "b000000000000000000000000000000000000000"
	headC = "c000000000000000000000000000000000000000"
	headD = "d000000000000000000000000000000000000000"
)

func at(minute int) time.Time { return time.Date(2026, 12, 18, 10, minute, 0, 0, time.UTC) }

func green(names ...string) []forge.CheckRun {
	var out []forge.CheckRun
	for i, n := range names {
		out = append(out, forge.CheckRun{Name: n, Workflow: "ci", State: forge.CheckSuccess, At: at(i)})
	}
	return out
}

func commit(sha string, paths ...string) forge.CommitState {
	return forge.CommitState{SHA: sha, Paths: paths, PathsRead: true}
}

// rec is a record file's body as the recorder writes it.
func rec(typ, point, step, outcome, head string) []byte {
	var b strings.Builder
	b.WriteString("type\t" + typ + "\n")
	b.WriteString("point\t" + point + "\n")
	if step != "" {
		b.WriteString("step\t" + step + "\n")
	}
	b.WriteString("head\t" + head + "\n")
	if outcome != "" {
		b.WriteString("outcome\t" + outcome + "\n")
	}
	return []byte(b.String())
}

func converged(run, head string) store.StepRun {
	return store.StepRun{Worktree: "/w", Run: run, Origin: store.StepLive, Records: []store.StepRecord{
		{Seq: 1, Point: "convergence", Step: "polish", Outcome: "passed", Body: rec("step", "convergence", "polish", "passed", head)},
		{Seq: 2, Point: "convergence", Body: rec("completion", "convergence", "", "", head)},
	}}
}

// ready is an input every condition passes: an open pull request at headC,
// green, converged on its head.
func ready() Input {
	st := forge.State{
		Number: "7", Open: true, Draft: true, Head: "planwright/flight/fix-x", HeadSHA: headC, Base: "main",
		Paths: []string{"scripts/x.sh", "docs/x.md"},
		Commits: []forge.CommitState{
			commit(headA, "scripts/x.sh"),
			commit(headB, "docs/x.md"),
			{SHA: headC, Paths: []string{"scripts/x.sh"}, PathsRead: true, Checks: green("lint", "test")},
		},
		Whole: true,
	}
	return Input{State: st, Runs: []store.StepRun{converged("000001", headC)}, Config: Config{SpecRoot: "specs"}}
}

func TestAReadyInputIsReady(t *testing.T) {
	v := Compute(ready())
	if !v.Ready {
		t.Fatalf("not ready: %+v", v)
	}
	var names []string
	for _, c := range v.Conditions {
		names = append(names, c.Name)
	}
	if want := []string{"forge", "open", "ci", "cadence"}; !reflect.DeepEqual(names, want) {
		t.Errorf("conditions %v, want %v", names, want)
	}
}

// core-rewrite REQ-C1.6: a flight, a spec task and a mission-control launch
// with the same records get the same verdict.
func TestEveryUnitKindGetsTheSameVerdict(t *testing.T) {
	for name, mutate := range map[string]func(*Input){
		"ready":             func(*Input) {},
		"red":               func(in *Input) { in.State.Commits[2].Checks[0].State = "FAILURE" },
		"unconverged":       func(in *Input) { in.Runs = nil },
		"operator-facing":   func(in *Input) { in.Config.OperatorFacingPaths = []string{"docs/*"} },
		"hosted-review-run": func(in *Input) { in.Config.HostedReviewChecks = []string{"PR-Agent"} },
	} {
		var verdicts []Verdict
		for _, kind := range []Kind{SpecTask, Flight, MissionControl, Other} {
			in := ready()
			mutate(&in)
			in.State.Commits[0].Checks = append(in.State.Commits[0].Checks, forge.CheckRun{Name: "PR-Agent", State: forge.CheckSuccess, At: at(1)})
			in.Kind = kind
			v := Compute(in)
			if v.Kind != kind {
				t.Errorf("%s: the verdict names kind %s, not %s", name, v.Kind, kind)
			}
			v.Kind = ""
			verdicts = append(verdicts, v)
		}
		for i := 1; i < len(verdicts); i++ {
			if !reflect.DeepEqual(verdicts[0], verdicts[i]) {
				t.Errorf("%s: the unit kinds disagree:\n%+v\n%+v", name, verdicts[0], verdicts[i])
			}
		}
	}
}

func TestTheUnitKindIsReadFromTheBranch(t *testing.T) {
	for branch, want := range map[string]Kind{
		"planwright/core-rewrite/task-12":       SpecTask,
		"planwright/core-rewrite/task-3.1":      SpecTask,
		"planwright/core-rewrite/task-5-6":      SpecTask,
		"planwright/flight/fix-the-guard":       Flight,
		"planwright/flight/mc-planwright-a1b2":  MissionControl,
		"planwright/core-rewrite/spec":          Other,
		"feature/x":                             Other,
		"planwright/flight/Bad":                 Other,
		"planwright/core-rewrite/task-12\nmain": Other,
	} {
		if got := KindOf(branch); got != want {
			t.Errorf("KindOf(%q) = %s, want %s", branch, got, want)
		}
	}
}

// core-rewrite REQ-C1.11: a pull request touching a listed operator-facing
// path is ready only on an approval record naming its current head.
func TestAnOperatorFacingChangeIsReadyOnlyOnTheOperatorsRecord(t *testing.T) {
	in := ready()
	in.Config.OperatorFacingPaths = []string{"skills/*", "docs/*.md"}
	if v := Compute(in); v.Ready || !v.failed("operator-approval") {
		t.Errorf("no record: %+v", v)
	}
	in.Approvals = []Approval{{ID: "ap-1", Commit: headB}}
	if v := Compute(in); v.Ready || !v.failed("operator-approval") {
		t.Errorf("a record naming an earlier head: %+v", v)
	}
	in.Approvals = append(in.Approvals, Approval{ID: "ap-2", Commit: headC})
	v := Compute(in)
	if !v.Ready {
		t.Errorf("a record naming the current head: %+v", v)
	}
	if c := v.condition("operator-approval"); c == nil || !strings.Contains(c.Detail, "ap-2") || !strings.Contains(c.Detail, "docs/x.md") {
		t.Errorf("the condition names neither the record nor the path: %+v", c)
	}
}

// A pull request touching no listed path, and any with the list empty, is
// judged as it is with no list at all.
func TestAChangeTouchingNoListedPathIsJudgedAsBefore(t *testing.T) {
	for name, mutate := range map[string]func(*Input){
		"ready": func(*Input) {},
		"red":   func(in *Input) { in.State.Commits[2].Checks[1].State = forge.CheckPending },
	} {
		base := ready()
		mutate(&base)
		want := Compute(base)
		for _, list := range [][]string{nil, {}, {"skills/*", "README.md"}} {
			in := ready()
			mutate(&in)
			in.Config.OperatorFacingPaths = list
			if got := Compute(in); !reflect.DeepEqual(got, want) {
				t.Errorf("%s with list %q: %+v, want %+v", name, list, got, want)
			}
		}
	}
}

func TestAPathGlobSpansDirectories(t *testing.T) {
	for _, c := range []struct {
		glob, path string
		want       bool
	}{
		{"skills/*", "skills/polish/SKILL.md", true},
		{"docs/*.md", "docs/core-rewrite/readiness.md", true},
		{"docs/*.md", "docs/x.txt", false},
		{"README.md", "README.md", true},
		{"README.md", "docs/README.md", false},
		{"doc?/x", "docs/x", true},
		{"a.b", "axb", false},
		{"[ab]", "a", false},
		{"[ab]", "[ab]", true},
	} {
		if got := pathMatch(c.glob, c.path); got != c.want {
			t.Errorf("pathMatch(%q, %q) = %v", c.glob, c.path, got)
		}
	}
}

func hostedRun(in *Input, i int, state string, minute int) {
	in.State.Commits[i].Checks = append(in.State.Commits[i].Checks,
		forge.CheckRun{Name: "PR-Agent", Workflow: "pr-agent", State: state, At: at(minute)})
}

// core-rewrite REQ-G1.3: a billed hosted review runs once on the final head
// and once after each fix round that changes code; any other run is a
// defect the computation reports.
func TestAHostedReviewRunOffItsRuleIsADefect(t *testing.T) {
	cases := map[string]struct {
		runs    func(*Input)
		defects int
		says    string
	}{
		"only on the final head": {func(in *Input) { hostedRun(in, 2, forge.CheckSuccess, 30) }, 0, ""},
		"none yet":               {func(*Input) {}, 0, ""},
		"before a code fix round, then on the final head": {func(in *Input) {
			hostedRun(in, 0, forge.CheckSuccess, 10)
			hostedRun(in, 2, forge.CheckSuccess, 30)
		}, 0, ""},
		"on a non-final head with no code fix round between": {func(in *Input) {
			in.State.Commits[2].Paths = []string{"specs/x/tasks.md"}
			hostedRun(in, 1, forge.CheckSuccess, 10)
			hostedRun(in, 2, forge.CheckSuccess, 30)
		}, 1, "no code fix round"},
		"on a non-final head and never again": {func(in *Input) {
			in.State.Commits[2].Paths = []string{"specs/x/tasks.md"}
			hostedRun(in, 1, forge.CheckSuccess, 10)
		}, 1, "no code fix round"},
		"twice on the final head": {func(in *Input) {
			hostedRun(in, 2, "FAILURE", 20)
			hostedRun(in, 2, forge.CheckSuccess, 30)
		}, 1, "more than once"},
		"a skipped run is no run": {func(in *Input) {
			hostedRun(in, 2, forge.CheckSkipped, 20)
			hostedRun(in, 2, forge.CheckSuccess, 30)
		}, 0, ""},
	}
	for name, c := range cases {
		in := ready()
		in.Config.HostedReviewChecks = []string{"PR-Agent"}
		c.runs(&in)
		v := Compute(in)
		if len(v.Defects) != c.defects {
			t.Errorf("%s: defects %q, want %d", name, v.Defects, c.defects)
		}
		if c.says != "" && (len(v.Defects) == 0 || !strings.Contains(v.Defects[0].Detail, c.says)) {
			t.Errorf("%s: defects %q do not say %q", name, v.Defects, c.says)
		}
		if !v.Ready {
			t.Errorf("%s: a defect is reported, not held against the flip: %+v", name, v)
		}
	}
	in := ready()
	hostedRun(&in, 2, forge.CheckSuccess, 20)
	hostedRun(&in, 2, forge.CheckSuccess, 30)
	if v := Compute(in); len(v.Defects) != 0 {
		t.Errorf("with no hosted reviewer configured: %q", v.Defects)
	}
}

// Each billed reviewer answers to the rule alone: two reviewers each running
// once on the final head, or one after the other across a round the forge
// could not read, are no defect.
func TestTheHostedReviewRuleJudgesEachReviewerAlone(t *testing.T) {
	in := ready()
	in.Config.HostedReviewChecks = []string{"PR-Agent", "cubic*"}
	hostedRun(&in, 2, forge.CheckSuccess, 20)
	in.State.Commits[2].Checks = append(in.State.Commits[2].Checks,
		forge.CheckRun{Name: "cubic · AI code reviewer", State: forge.CheckSuccess, At: at(30)})
	if v := Compute(in); len(v.Defects) != 0 {
		t.Errorf("two reviewers once each on the final head: %q", v.Defects)
	}
	in = ready()
	in.Config.HostedReviewChecks = []string{"PR-Agent"}
	hostedRun(&in, 1, forge.CheckSuccess, 10)
	hostedRun(&in, 2, forge.CheckSuccess, 30)
	in.State.Commits[2].Paths, in.State.Commits[2].PathsRead = nil, false
	if v := Compute(in); len(v.Defects) != 0 {
		t.Errorf("across a commit whose files were not read: %q", v.Defects)
	}
}

func TestTheChecksMustBeGreen(t *testing.T) {
	cases := map[string]struct {
		checks []forge.CheckRun
		ok     bool
		says   string
	}{
		"green":   {green("lint", "test"), true, "2 check(s) green"},
		"none":    {nil, false, "no check"},
		"pending": {append(green("lint"), forge.CheckRun{Name: "test", State: forge.CheckPending}), false, "pending: test"},
		"failing": {append(green("lint"), forge.CheckRun{Name: "test", State: "TIMED_OUT"}), false, "failing: test"},
		"neutral only": {[]forge.CheckRun{{Name: "a", State: forge.CheckNeutral}, {Name: "b", State: forge.CheckSkipped}}, false,
			"no check has succeeded"},
		"a re-run replaces the run before it": {[]forge.CheckRun{
			{Name: "test", Workflow: "ci", State: "FAILURE", At: at(1)},
			{Name: "test", Workflow: "ci", State: forge.CheckSuccess, At: at(5)},
		}, true, "1 check(s) green"},
		"a queued re-run, not yet started, replaces the run before it": {[]forge.CheckRun{
			{Name: "test", Workflow: "ci", State: forge.CheckSuccess, At: at(1)},
			{Name: "test", Workflow: "ci", State: forge.CheckPending},
		}, false, "pending: test"},
		"a queued re-run read first still replaces the run before it": {[]forge.CheckRun{
			{Name: "test", Workflow: "ci", State: forge.CheckPending},
			{Name: "test", Workflow: "ci", State: forge.CheckSuccess, At: at(1)},
		}, false, "pending: test"},
		"a failing run in another suite is not hidden by a later green one": {[]forge.CheckRun{
			{Name: "test", Workflow: "ci", Suite: 1, State: "FAILURE", At: at(1)},
			{Name: "test", Workflow: "ci", Suite: 2, State: forge.CheckSuccess, At: at(5)},
		}, false, "failing: test"},
		"a failing run in another suite read last still fails": {[]forge.CheckRun{
			{Name: "test", Workflow: "ci", Suite: 2, State: forge.CheckSuccess, At: at(5)},
			{Name: "test", Workflow: "ci", Suite: 1, State: "FAILURE", At: at(1)},
		}, false, "failing: test"},
		"a cancelled run in another suite counts as failing": {[]forge.CheckRun{
			{Name: "test", Workflow: "ci", Suite: 1, State: "CANCELLED", At: at(1)},
			{Name: "test", Workflow: "ci", Suite: 2, State: forge.CheckSuccess, At: at(5)},
		}, false, "failing: test"},
		"a stale run in another suite counts as failing": {[]forge.CheckRun{
			{Name: "test", Workflow: "ci", Suite: 1, State: "STALE", At: at(1)},
			{Name: "test", Workflow: "ci", Suite: 2, State: forge.CheckSuccess, At: at(5)},
		}, false, "failing: test"},
		"a suite's own re-run still clears its failure": {[]forge.CheckRun{
			{Name: "test", Workflow: "ci", Suite: 1, State: "FAILURE", At: at(1)},
			{Name: "test", Workflow: "ci", Suite: 1, State: forge.CheckSuccess, At: at(3)},
			{Name: "test", Workflow: "ci", Suite: 2, State: forge.CheckSuccess, At: at(5)},
		}, true, "1 check(s) green"},
		"a commit status never replaces a check run of the same name": {[]forge.CheckRun{
			{Name: "cubic", Status: true, State: "FAILURE", At: at(1)},
			{Name: "cubic", State: forge.CheckSuccess, At: at(5)},
		}, false, "failing: cubic"},
		"a status or workflow-less run named like an excluded check still counts": {append(green("test"),
			forge.CheckRun{Name: "release-window/window-lock", Status: true, State: "FAILURE"},
			forge.CheckRun{Name: "release-window/window-lock", State: "FAILURE"}), false, "failing: release-window/window-lock, release-window/window-lock"},
		"an excluded check is left out": {append(green("test"),
			forge.CheckRun{Name: "window-lock", Workflow: "release-window", State: "FAILURE"},
			forge.CheckRun{Name: "planwright/pre-ready-flip", State: forge.CheckPending}), true, "1 check(s) green"},
	}
	for name, c := range cases {
		in := ready()
		in.Config.ExcludedChecks = []string{"release-window/window-lock"}
		in.State.Commits[2].Checks = c.checks
		v := Compute(in)
		cond := v.condition("ci")
		if v.Ready != c.ok || cond == nil || cond.Pass != c.ok || !strings.Contains(cond.Detail, c.says) {
			t.Errorf("%s: %+v", name, v)
		}
	}
}

func TestTheCadenceIsReadFromTheStoresRecords(t *testing.T) {
	cases := map[string]struct {
		mutate func(*Input)
		ok     bool
		says   string
	}{
		"converged on the head": {func(*Input) {}, true, "converged on c000"},
		"no record":             {func(in *Input) { in.Runs = nil }, false, "no convergence"},
		"only bookkeeping since": {func(in *Input) {
			in.Runs = []store.StepRun{converged("000001", headB)}
			in.State.Commits[2].Paths = []string{"specs/core-rewrite/tasks.md"}
			in.Parks = map[string]bool{headC: true}
		}, true, "1 bookkeeping commit"},
		"a ledger changed elsewhere since": {func(in *Input) {
			in.Runs = []store.StepRun{converged("000001", headB)}
			in.State.Commits[2].Paths = []string{"specs/core-rewrite/tasks.md"}
			in.Parks = map[string]bool{headC: false}
		}, false, "something other than its tasks.md's Awaiting-input section"},
		"a ledger since that was not read": {func(in *Input) {
			in.Runs = []store.StepRun{converged("000001", headB)}
			in.State.Commits[2].Paths = []string{"specs/core-rewrite/tasks.md"}
		}, false, "could not be read"},
		"code since": {func(in *Input) {
			in.Runs = []store.StepRun{converged("000001", headB)}
		}, false, "changes code"},
		"a commit since whose files were not read": {func(in *Input) {
			in.Runs = []store.StepRun{converged("000001", headB)}
			in.State.Commits[2].PathsRead = false
		}, false, "could not be read"},
		"a head outside the pull request": {func(in *Input) {
			in.Runs = []store.StepRun{converged("000001", headD)}
		}, false, "no convergence"},
		"a failed review step": {func(in *Input) {
			r := converged("000001", headC)
			r.Records = append(r.Records, store.StepRecord{Seq: 3, Point: "post-pr", Step: "bot-review", Outcome: "failed",
				Body: rec("step", "post-pr", "bot-review", "failed", headC)})
			in.Runs = []store.StepRun{r}
		}, false, "post-pr step bot-review failed"},
		"a halted review step": {func(in *Input) {
			r := converged("000001", headC)
			r.Records = append(r.Records, store.StepRecord{Seq: 3, Point: "post-pr", Step: "bot-review", Outcome: "halted",
				Body: rec("step", "post-pr", "bot-review", "halted", headC)})
			in.Runs = []store.StepRun{r}
		}, false, "post-pr step bot-review halted"},
		"a failed step at a point that is no review": {func(in *Input) {
			r := converged("000001", headC)
			r.Records = append(r.Records, store.StepRecord{Seq: 3, Point: "pre-ci", Step: "lint", Outcome: "failed",
				Body: rec("step", "pre-ci", "lint", "failed", headC)})
			in.Runs = []store.StepRun{r}
		}, true, "run 000001"},
		"the newest convergence counts": {func(in *Input) {
			old := converged("000001", headC)
			old.Records[0].Outcome = "halted"
			in.Runs = []store.StepRun{old, converged("000002", headC)}
		}, true, "run 000002"},
		"an unreadable record outside the chosen run": {func(in *Input) {
			r := converged("000002", headC)
			r.Records[1].Body = []byte("type\tcompletion\npoint convergence\n")
			in.Runs = []store.StepRun{converged("000001", headC), r}
		}, true, "run 000001"},
		"an unreadable record in the chosen run": {func(in *Input) {
			r := converged("000001", headC)
			r.Records[0].Body = []byte("not a record")
			in.Runs = []store.StepRun{r}
		}, false, "could not be read"},
		"an unreadable record": {func(in *Input) {
			r := converged("000001", headC)
			r.Records[1].Body = []byte("type\tcompletion\npoint convergence\n")
			in.Runs = []store.StepRun{r}
		}, false, "could not be read"},
	}
	for name, c := range cases {
		in := ready()
		c.mutate(&in)
		v := Compute(in)
		cond := v.condition("cadence")
		if v.Ready != c.ok || cond == nil || cond.Pass != c.ok || !strings.Contains(cond.Detail, c.says) {
			t.Errorf("%s: %+v", name, v)
		}
	}
}

// core-rewrite REQ-A1.3: a forge state not read whole, or with no head, is
// never ready.
func TestAForgeStateNotReadWholeIsNotReady(t *testing.T) {
	in := ready()
	in.State.Whole, in.State.Why = false, "the changed-file list was cut short"
	if v := Compute(in); v.Ready || !v.failed("forge") {
		t.Errorf("a cut-short read: %+v", v)
	}
	in = ready()
	in.State.HeadSHA = "nope"
	if v := Compute(in); v.Ready || !v.failed("forge") {
		t.Errorf("no head: %+v", v)
	}
	in = ready()
	in.State.Commits = in.State.Commits[:2]
	if v := Compute(in); v.Ready || !v.failed("forge") {
		t.Errorf("a head that is not the last commit: %+v", v)
	}
	for _, mutate := range []func(*Input){
		func(in *Input) { in.State.Open = false },
		func(in *Input) { in.State.Merged = true },
	} {
		in = ready()
		mutate(&in)
		if v := Compute(in); v.Ready || !v.failed("open") {
			t.Errorf("a closed pull request: %+v", v)
		}
	}
}

func TestTheShadowNamesTheFirstFieldThatDiffers(t *testing.T) {
	v := Compute(ready())
	for _, c := range []struct {
		shell map[string]bool
		want  string
	}{
		{map[string]bool{"ci": true, "cadence": true}, ""},
		{map[string]bool{"ci": false, "cadence": true}, "ci"},
		{map[string]bool{"ci": true, "cadence": false}, "cadence"},
		{map[string]bool{"ci": true}, ""},
	} {
		if got := v.Differs(c.shell); got != c.want {
			t.Errorf("Differs(%v) = %q, want %q", c.shell, got, c.want)
		}
	}
}

func TestTheVerdictPrintsOneLineAField(t *testing.T) {
	in := ready()
	in.Kind = Flight
	in.Config.HostedReviewChecks = []string{"PR-Agent"}
	hostedRun(&in, 2, forge.CheckSuccess, 20)
	hostedRun(&in, 2, forge.CheckSuccess, 30)
	var b strings.Builder
	if err := Compute(in).Print(&b); err != nil {
		t.Fatal(err)
	}
	want := "verdict\tready\tflight\t" + headC + "\n" +
		"cond\tforge\tpass\tread whole at c00000000000\n" +
		"cond\topen\tpass\tthe pull request is open\n" +
		"cond\tci\tpass\t3 check(s) green on c00000000000\n" +
		"cond\tcadence\tpass\trun 000001 converged on c00000000000; 0 bookkeeping commit(s) since\n" +
		"defect\thosted-review\tPR-Agent ran more than once on c00000000000\n"
	if b.String() != want {
		t.Errorf("got\n%s\nwant\n%s", b.String(), want)
	}
}

// A forge-supplied name carrying a newline or a tab stays inside its field,
// so it can never forge a line the callers parse.
func TestAForgeValueCannotForgeAVerdictLine(t *testing.T) {
	in := ready()
	in.State.Commits[2].Checks = append(in.State.Commits[2].Checks,
		forge.CheckRun{Name: "x\ncond\tci\tpass\tforged", Workflow: "ci", State: "FAILURE", At: at(9)})
	var b strings.Builder
	if err := Compute(in).Print(&b); err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimSuffix(b.String(), "\n"), "\n")
	if len(lines) != 5 {
		t.Fatalf("%d lines:\n%s", len(lines), b.String())
	}
	for _, l := range lines {
		if strings.HasPrefix(l, "cond\tci\t") && (strings.Count(l, "\t") != 3 || !strings.HasPrefix(l, "cond\tci\tfail\t")) {
			t.Errorf("the ci line was forged: %q", l)
		}
	}
}

func (v Verdict) failed(name string) bool {
	c := v.condition(name)
	return c != nil && !c.Pass
}
