package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/launchrules"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/store"
)

const (
	taskBranch  = "planwright/demo/task-3"
	notByLaunch = "signed task: demo task 3 is unfinished and was not dispatched for " + taskBranch + "; start it with /orchestrate demo, its launch brief naming task 3"
)

// layTasks is a rules desk whose plan reader says every task is unfinished
// and whose /orchestrate checks pass.
func layTasks(t *testing.T, bin string) *rulesDesk {
	t.Helper()
	d := layRules(t, bin)
	d.script("launch-task-read.sh", `printf 'signed\tyes\ntask\t%s\tunfinished\n' "$3"`)
	d.script("orchestrate-select.sh", `printf '%s\n' "$2"`)
	d.script("orchestrate-meta-step.sh", "exit 0")
	d.script("resolve-work-repo.sh", `printf '%s\n' "`+d.repo+`"`)
	return d
}

func newTaskDesk(t *testing.T) *rulesDesk {
	t.Helper()
	return layTasks(t, "")
}

// pullsAre stands in for the forge's program.
func (d *rulesDesk) pullsAre(answer string) {
	d.t.Helper()
	bin := filepath.Join(d.root, "bin")
	d.write(filepath.Join(bin, "gh"), "#!/bin/sh\ncat <<'EOF'\n"+answer+"\nEOF\n")
	if err := os.Chmod(filepath.Join(bin, "gh"), 0o700); err != nil {
		d.t.Fatal(err)
	}
	d.t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
}

func (d *rulesDesk) dispatch(act string, more ...string) (rc int, stdout, stderr string) {
	d.t.Helper()
	return d.call(append([]string{"dispatch", act, "--fleet", d.fleet, filepath.Join(d.repo, "specs", "demo")}, more...)...)
}

func (d *rulesDesk) dispatched(ids ...string) {
	d.t.Helper()
	if rc, out, errw := d.dispatch("record", ids...); rc != exitOK || !strings.HasPrefix(out, "recorded\n") {
		d.t.Fatalf("exit %d, %q, %q", rc, out, errw)
	}
}

// task is the arguments of a launch of demo's task 3, with a reason, so that
// its purpose holds nothing.
func (d *rulesDesk) task(more ...string) []string {
	return append([]string{"--scope", "demo:task-3", "--branch", taskBranch, "--dir", d.repo, "--reason", "why"}, more...)
}

const started = "admitted\nreason\twhy\n"

// core-rewrite REQ-G1.17.
func TestASignedTaskStartsThroughOrchestrateOnly(t *testing.T) {
	d := newTaskDesk(t)
	brief := filepath.Join(d.root, "brief")
	d.write(brief, "\n  /planwright:execute-task specs/demo 3 --nested\nand more\n")
	byBrief := []string{"--brief", brief, "--branch", taskBranch, "--dir", d.repo, "--reason", "why"}
	for _, by := range []string{"launcher", "flight", "offload"} {
		d.refuses(notByLaunch, d.task("--by", by)...)
		d.refuses(notByLaunch, append(byBrief, "--by", by)...)
	}
	d.noList()
	d.refuses(notByLaunch, d.task()...)
	d.starts(started, d.task("--by", "queue")...)
	d.starts(started, d.task("--kind", "tower")...)
	d.starts(started, d.task("--scope", "docs:fix")...)

	d.dispatched("3")
	d.starts(started, d.task()...)
	d.starts(started, byBrief...)
	d.refuses("was not dispatched for planwright/demo/other", d.task("--branch", "planwright/demo/other")...)
	d.refuses("demo task 4 is unfinished", d.task("--scope", "demo:task-3-4")...)
	if rc, out, errw := d.dispatch("end", "3"); rc != exitOK || out != "ended\n" {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	d.refuses(notByLaunch, d.task()...)
	d.dispatched("3", "4")
	d.starts(started, d.task("--scope", "demo:task-3-4", "--branch", "planwright/demo/task-3-4")...)
	if d.events() != "" {
		t.Errorf("raised %q", d.events())
	}

	d.script("launch-task-read.sh", `printf 'signed\tno\n'`)
	d.starts(started, d.task()...)
	d.script("launch-task-read.sh", `printf 'signed\tyes\ntask\t%s\tfinished\n' "$3"`)
	d.starts(started, d.task()...)
}

// core-rewrite REQ-G1.17: every launch is judged for its task by what it says
// itself, one the launcher hands on too.
func TestALaunchHandedOnIsJudgedForItsTask(t *testing.T) {
	d := newTaskDesk(t)
	row := func(more ...string) {
		d.session(launchName, append([]string{"format\t1", "name\t" + launchName, "state\tlaunching", "program\talpha"}, more...)...)
	}
	const id = "q1.00000001"
	row("kind\tworker", "scope\tdocs:fix")
	d.refuses(notByLaunch, d.task("--by", "offload")...)
	for _, kind := range []string{"worker", "tower"} {
		d.write(filepath.Join(d.fleet, "mission-control", "alpha", "usage", "queue", id, "entry"),
			"format\t1\nid\t"+id+"\naction\tlaunch\nkind\t"+kind+"\nscope\tdocs:fix\ngoal\t-\nreason\t-\n")
		row("kind\t"+kind, "scope\tdocs:fix", "queued\t"+id)
		d.refuses(notByLaunch, d.task("--by", "offload")...)
	}
	d.dispatched("3")
	row("kind\tworker", "scope\tdemo:task-3")
	d.starts(started, d.task("--by", "offload")...)
	d.starts(started, d.task("--by", "offload", "--kind", "reviewer")...)
}

// core-rewrite REQ-G1.17: a dispatch stands for the branch it was made for.
func TestATaskInFlightOnAnotherBranchIsRefused(t *testing.T) {
	d := newTaskDesk(t)
	d.dispatched("3", "4")
	d.starts(started, d.task("--branch", "planwright/demo/task-3-4")...)
	for _, branch := range []string{taskBranch, "planwright/demo/task-4-3", flightBranch} {
		d.refuses("was not dispatched for "+branch, d.task("--branch", branch)...)
	}
}

const (
	word = "near.example:acme/widgets"
	// vouched is what the launcher answers on a host that takes launches from
	// another one.
	vouched = `[ "$*" = accepts-remote ] || exit 2`
	// took is told of a launch this host recorded a dispatch for by that word.
	took = "dispatch\ttaken\n"
)

// core-rewrite REQ-G1.17: a task dispatched on one host is relaunched and
// reviewed on another, which keeps a record of its own naming the first.
func TestATaskAnotherHostDispatchedStartsHere(t *testing.T) {
	d := newTaskDesk(t)
	d.script("mission-control-launch.sh", vouched)
	d.refuses(notByLaunch, d.task()...)
	d.starts(started+took, d.task("--dispatched", word)...)
	b, err := os.ReadFile(filepath.Join(d.storeDir, "decisions.jsonl"))
	if err != nil || strings.Count(string(b), "near.example") != 1 || !strings.Contains(string(b), "dispatched for "+taskBranch) {
		t.Errorf("the log holds %q, %v", b, err)
	}
	d.starts(started, d.task()...)
	d.starts(started, d.task("--name", "a-review", "--kind", "reviewer")...)
}

// core-rewrite REQ-G1.17: another host's word stands for a launch that starts.
func TestADispatchTakenForALaunchThatDidNotStartIsGivenBack(t *testing.T) {
	d := newTaskDesk(t)
	d.script("mission-control-launch.sh", vouched)
	releases := func(want string) {
		t.Helper()
		if rc, out, errw := d.call("release", "--scope", "demo:task-3", "--dir", d.repo); rc != exitOK || out != want {
			t.Errorf("exit %d, %q, %q, want %q", rc, out, errw, want)
		}
	}
	releases("none\n")
	d.starts(started+took, d.task("--dispatched", word)...)
	releases("ended\n")
	d.refuses(notByLaunch, d.task()...)
	releases("none\n")
	d.dispatched("3")
	d.starts(started, d.task("--dispatched", word)...)
	releases("none\n")
	d.starts(started, d.task()...)
}

func TestALaunchHeldForItsPurposeTakesNoDispatch(t *testing.T) {
	d := newLaunchDesk(t)
	taken := launchrules.Dispatch{Repo: "acme/widgets", Spec: "demo", ID: "3", Branch: taskBranch, From: "near.example"}
	d.withStore(func(st *store.Store) error {
		r := &rulesCall{launchCall: &launchCall{clk: d.clk}, taken: &taken}
		r.ask.Name = launchName
		j := launchrules.Judgement{Purpose: launchrules.Purpose{Reason: "over\ntwo lines"}}
		r.settle(t.Context(), st, nil, &j)
		on, err := launchrules.OnRecord(t.Context(), st, taken)
		if len(j.Holds) != 1 || j.Holds[0].Input != launchrules.PurposeInput || on {
			t.Errorf("held by %v, the dispatch on record: %t", j.Holds, on)
		}
		return err
	})
}

func TestADryRunRecordsNoDispatchOfAnotherHost(t *testing.T) {
	d := newTaskDesk(t)
	d.script("mission-control-launch.sh", vouched)
	d.starts(started, d.task("--dispatched", word, "--dry-run")...)
	d.refuses(notByLaunch, d.task()...)
}

func TestAnotherHostsWordIsForTheTaskOfItsLaunchAlone(t *testing.T) {
	d := newTaskDesk(t)
	d.script("mission-control-launch.sh", vouched)
	brief := filepath.Join(d.root, "brief")
	d.write(brief, "/execute-task demo 4\n")
	for _, tc := range [][]string{
		{"was not dispatched for planwright/demo/other", "--branch", "planwright/demo/other"},
		{notByLaunch, "--dispatched", "near.example:acme/tools"},
		{"demo task 4 is unfinished", "--brief", brief},
		{"was not dispatched for planwright/demo/task-3-4", "--scope", "demo:task-3-4", "--branch", "planwright/demo/task-3-4"},
	} {
		d.refuses(tc[0], d.task(append([]string{"--dispatched", word}, tc[1:]...)...)...)
	}
	d.refuses(notByLaunch, d.task()...)
	for _, bad := range []string{"near.example", ":acme/widgets", "near.example:widgets", "a b:acme/widgets", "near.example:/srv/widgets"} {
		if rc, _, errw := d.judge(d.task("--dispatched", bad)...); rc != exitUsage || !strings.Contains(errw, "--dispatched takes ") {
			t.Errorf("%q: exit %d, %q", bad, rc, errw)
		}
	}
}

// core-rewrite REQ-G1.17: on a host that takes no launch from another, that
// host's word is refused, whatever else the launch gives.
func TestAnotherHostsWordIsRefusedWhereItsLaunchesAreNotTaken(t *testing.T) {
	d := newTaskDesk(t)
	d.script("mission-control-launch.sh", "echo 'there is no opt-in' >&2; exit 4")
	const want = "signed task: another host says it dispatched this launch's task, which counts only on a host that takes launches from others: there is no opt-in"
	d.refuses(want, d.task("--dispatched", word)...)
	d.refuses(want, "--scope", "docs:fix", "--reason", "why", "--dispatched", word)
	d.refuses(notByLaunch, d.task()...)
	d.dispatched("3")
	d.refuses(want, d.task("--dispatched", word)...)
	d.starts(started, d.task()...)
}

func TestThisHostsWordIsWhatItsRecordSays(t *testing.T) {
	d := newTaskDesk(t)
	says := func(want string, args ...string) {
		t.Helper()
		if rc, out, errw := d.call(append([]string{"vouch"}, args...)...); rc != exitOK || out != want {
			t.Errorf("%q: exit %d, %q, %q, want %q", args, rc, out, errw, want)
		}
	}
	says("none\n", "--scope", "demo:task-3", "--dir", d.repo)
	d.dispatched("3")
	rc, out, errw := d.call("vouch", "--scope", "demo:task-3", "--dir", d.repo)
	if host, ok := strings.CutPrefix(out, "dispatched\t"); rc != exitOK || !ok || !strings.HasSuffix(host, ":acme/widgets\n") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	says("none\n", "--scope", "demo:task-4", "--dir", d.repo)
	says("none\n", "--scope", "docs:fix", "--dir", d.repo)
	says("none\n", "--scope", "demo:task-3", "--dir", t.TempDir())
	if rc, _, errw := d.dispatch("end", "3"); rc != exitOK {
		t.Fatalf("exit %d, %q", rc, errw)
	}
	says("none\n", "--scope", "demo:task-3", "--dir", d.repo)
	t.Setenv(storeOverride, "")
	if rc, out, _ := d.call("vouch", "--scope", "demo:task-3", "--dir", d.repo); rc != exitFailed || out != "" {
		t.Errorf("with no store: exit %d, %q", rc, out)
	}
}

func TestTheOpeningLineIsReadWholeOrNotAtAll(t *testing.T) {
	d := newTaskDesk(t)
	brief := filepath.Join(d.root, "brief")
	onto := []string{"--brief", brief, "--branch", taskBranch, "--dir", d.repo, "--reason", "why"}
	const line = "/execute-task specs/demo 3"
	d.write(brief, strings.Repeat("\n", openingLimit-len(line)-1)+line+"\n")
	d.refuses(notByLaunch, onto...)
	for _, text := range []string{"\ufeff" + line, "\u200b\n" + line, strings.ReplaceAll(line, " ", "\u00a0")} {
		d.write(brief, text+"\n")
		d.refuses(notByLaunch, onto...)
	}
	for what, text := range map[string]string{
		"past the limit":                       strings.Repeat("\n", openingLimit) + line + "\n",
		"cut by it":                            line + strings.Repeat(" ", openingLimit) + "4\n",
		"cut by it, under one showing nothing": "\u200b\n" + line + strings.Repeat(" ", openingLimit) + "4\n",
	} {
		d.write(brief, text)
		rc, out, errw := d.judge(onto...)
		if rc != exitHeld || !strings.Contains(out, "signed task could not be read: its opening line: ") {
			t.Errorf("%s: exit %d, %q, %q", what, rc, out, errw)
		}
	}
	d.write(brief, "Tidy "+strings.Repeat("very ", openingLimit)+"\n"+line+"\n")
	d.starts(started, onto...)
	d.write(brief, strings.Repeat("\n", openingLimit*2))
	d.refuses("signed task could not be read: its opening line: ", onto...)
	d.write(brief, "\n\n")
	d.starts(started, onto...)
}

func TestATaskThatCannotBeReadIsRaised(t *testing.T) {
	d := newTaskDesk(t)
	for want, spoil := range map[string]func() []string{
		"signed task could not be read: demo task 3: demo has no task 3": func() []string {
			d.script("launch-task-read.sh", `printf 'signed\tyes\nunreadable\tdemo has no task 3\n'; exit 1`)
			return d.task()
		},
		"demo task 3: launch-task-read.sh exited 2": func() []string {
			d.script("launch-task-read.sh", "exit 2")
			return d.task()
		},
		"demo task 3: the plan's reader gave no answer": func() []string {
			d.script("launch-task-read.sh", `printf 'signed\tyes\n'`)
			return d.task()
		},
		"demo task 3: the launch names no checkout of its repository": func() []string { return d.task("--branch", "", "--dir", "") },
		"its opening line: open ": func() []string {
			return []string{"--reason", "why", "--brief", filepath.Join(d.root, "gone")}
		},
		"is no plain file": func() []string { return []string{"--reason", "why", "--brief", d.root} },
	} {
		d.refuses(want, spoil()...)
		if got := d.events(); strings.Count(got, "\n") != 1 || !strings.Contains(got, "launch-input-unreadable "+launchName+" signed task") {
			t.Errorf("%s: raised %q", want, got)
		}
		if err := os.RemoveAll(d.said); err != nil {
			t.Fatal(err)
		}
	}
}

func TestALaunchOntoAnOpenPullRequestIsNoStart(t *testing.T) {
	d := newTaskDesk(t)
	pull := func(head, repo string) string {
		return `[{"number":7,"user":{"login":"a","type":"User"},"state":"open","head":{"ref":"` + head + `","sha":"x","repo":{"full_name":"` + repo +
			`"}},"base":{"ref":"main","repo":{"full_name":"acme/widgets"}},"title":"t"}]`
	}
	d.pullsAre(pull(taskBranch, "acme/widgets"))
	d.starts(started, d.task()...)
	d.starts(started, d.task("--pr", "7")...)
	d.refuses(notByLaunch, d.task("--pr", "8")...)
	d.pullsAre(pull(taskBranch, "fork/widgets"))
	d.refuses(notByLaunch, d.task("--pr", "7")...)
	d.pullsAre(pull("another", "acme/widgets"))
	d.refuses(notByLaunch, d.task("--pr", "7")...)
	d.pullsAre("no answer")
	d.refuses("demo task 3's pull request: ", d.task()...)
}

func TestADispatchIsRecordedOnceItsChecksPass(t *testing.T) {
	d := newTaskDesk(t)
	stops := func(rc int, want string) {
		t.Helper()
		if got, out, errw := d.dispatch("record", "3"); got != rc || !strings.HasPrefix(out, "refused\t") || !strings.Contains(out, want) || strings.Count(out, "\n") != 1 {
			t.Errorf("exit %d, %q, %q, want %d and %q", got, out, errw, rc, want)
		}
		d.refuses(notByLaunch, d.task()...)
	}
	d.script("orchestrate-select.sh", "echo 'task 3 is in progress' >&2; exit 1")
	stops(exitTaskNotReady, "demo task 3 is not ready: task 3 is in progress")
	d.script("orchestrate-select.sh", "exit 3")
	stops(exitTaskNotReady, "whether demo task 3 is ready could not be read for now")
	d.script("orchestrate-select.sh", "echo 4")
	stops(exitTaskParked, "whether demo task 3 is ready could not be read")
	d.script("orchestrate-select.sh", `printf '%s\n' "$2"`)
	d.script("orchestrate-meta-step.sh", `printf 'halt\tgate\tmismatch\nremedy\tx\n'; exit 4`)
	stops(exitTaskParked, "the freshness gate stopped demo task 3: gate: mismatch")
	d.script("orchestrate-meta-step.sh", `[ "$1" = gate ] || exit 2`)
	d.script("resolve-work-repo.sh", "echo 'none registered' >&2; exit 5")
	stops(exitTaskUnrecorded, "the work repository of task 3 did not resolve: none registered")
	d.script("resolve-work-repo.sh", `printf '%s\n' "`+d.repo+`"`)

	if rc, out, errw := d.dispatch("record", "3"); rc != exitOK || out != "recorded\ngoal\tfast-ci\n" {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	// The worker's own sessions take what it was dispatched for.
	for _, handle := range []string{"demo-task-3", "headless-demo-task-3", "tmux-demo-task-3"} {
		t.Setenv("PLANWRIGHT_WORKER_HANDLE", handle)
		d.starts("admitted\ngoal\tfast-ci\n", "--name", "a-step")
	}
	for i, list := range []string{"core-live\n", "no such form\n"} {
		d.goals(list)
		if rc, out, errw := d.dispatch("record", strconv.Itoa(4+i)); rc != exitOK || out != "recorded\nreason\tsigned spec demo\n" {
			t.Errorf("%q: exit %d, %q, %q", list, rc, out, errw)
		}
	}
	d.setting(goalsKey, "relative")
	if rc, out, errw := d.dispatch("record", "6"); rc != exitOK || out != "recorded\nreason\tsigned spec demo\n" {
		t.Errorf("the list's setting unreadable: exit %d, %q, %q", rc, out, errw)
	}

	t.Setenv(storeOverride, "")
	if rc, out, _ := d.dispatch("record", "3"); rc != exitTaskUnrecorded || !strings.HasPrefix(out, "refused\t") {
		t.Errorf("with no store: exit %d, %q", rc, out)
	}
}

func TestADispatchCallIsChecked(t *testing.T) {
	d := newTaskDesk(t)
	for _, args := range [][]string{
		{"dispatch"}, {"dispatch", "carry"}, {"dispatch", "record"}, {"dispatch", "record", "--fleet", d.fleet, "specs/demo"},
		{"dispatch", "record", "specs/demo", "3"}, {"dispatch", "record", "--fleet", d.fleet, "specs/demo", "3;x"},
		{"dispatch", "end", "--fleet", d.fleet, "specs/Demo", "3"}, {"dispatch", "record", "--fleet", d.fleet, "specs/flight", "3"},
	} {
		if rc, _, errw := d.call(args...); rc != exitUsage || !strings.Contains(errw, "usage: planwright launch-rules dispatch") {
			t.Errorf("%q: exit %d, %q", args, rc, errw)
		}
	}
}

// Off and never live here, the verb asks nothing and records no dispatch.
func TestADispatchWhereTheRulesNeverDecidedIsLeftAlone(t *testing.T) {
	d := newTaskDesk(t)
	d.turnSlice(launchrules.Slice, store.SwitchOff)
	d.script("orchestrate-select.sh", "exit 2")
	for _, act := range []string{"record", "end"} {
		if rc, out, errw := d.dispatch(act, "3"); rc != exitOK || out != "off\n" {
			t.Errorf("%s: exit %d, %q, %q", act, rc, out, errw)
		}
	}
	d.starts("off\nreason\twhy\n", d.task()...)
	d.turnSlice(launchrules.Slice, store.SwitchOn)
	d.refuses(notByLaunch, d.task()...)
	// Lifted after they were live, they hold nothing and the record is kept for
	// their return.
	d.turnSlice(launchrules.Slice, store.SwitchOff)
	if rc, out, errw := d.dispatch("record", "3"); rc != exitOK || out != "off\n" || !strings.Contains(errw, "demo task 3") {
		t.Errorf("lifted, with a check that fails: exit %d, %q, %q", rc, out, errw)
	}
	d.turnSlice(launchrules.Slice, store.SwitchOn)
	d.refuses(notByLaunch, d.task()...)
	d.turnSlice(launchrules.Slice, store.SwitchOff)
	d.script("orchestrate-select.sh", `printf '%s\n' "$2"`)
	d.dispatched("3")
	d.turnSlice(launchrules.Slice, store.SwitchOn)
	d.starts(started, d.task()...)
}

// launches is those the desk's store has on record, the time left out.
func (d *rulesDesk) launches() string {
	d.t.Helper()
	var said []string
	d.withStore(func(st *store.Store) error {
		all, err := launchrules.Starts(d.t.Context(), st, deskDay)
		for _, s := range all {
			said = append(said, fmt.Sprintf("%s %s %q %v %+v", s.Program, s.Name, s.Kind, s.Tasks, s.Purpose))
		}
		return err
	})
	return strings.Join(said, "\n")
}

// core-rewrite REQ-G1.18: every launch let start is on record once, whatever
// the switch, with what it was for or that nothing was given.
func TestEveryLaunchIsOnRecordOnce(t *testing.T) {
	d := newTaskDesk(t)
	const onto = "alpha " + launchName + ` "worker" `
	holds := func(what string, want ...string) {
		t.Helper()
		if got := d.launches(); got != strings.Join(want, "\n") {
			t.Errorf("%s: on record\n%s\nwant\n%s", what, got, strings.Join(want, "\n"))
		}
	}
	d.refuses(noPurpose)
	d.starts(started, d.task("--scope", "docs:fix", "--by", "queue")...)
	d.starts(started, d.task("--scope", "docs:fix", "--dry-run")...)
	holds("a refusal, a launch queued and a dry run")
	want := []string{onto + "[] {Goal: Reason:why HeldBy:}", onto + "[] {Goal: Reason:why HeldBy:}"}
	d.starts(started, "--reason", "why")
	d.starts(started, "--reason", "why")
	holds("the same launch made again", want...)
	d.session(launchName, "format\t1", "name\t"+launchName, "state\tlaunching", "program\talpha", "kind\tworker")
	d.starts(started, "--by", "offload", "--reason", "why")
	holds("one the launcher hands on", want...)
	d.dispatched("3", "4")
	want = append(want, ` demo-task-3-4 "" [{demo 3} {demo 4}] {Goal:fast-ci Reason: HeldBy:}`)
	holds("a dispatch", want...)
	d.starts("admitted\ngoal\tfast-ci\n", "--scope", "demo:task-3-4", "--branch", "planwright/demo/task-3-4", "--dir", d.repo)
	want = append(want, onto+"[{demo 3} {demo 4}] {Goal:fast-ci Reason: HeldBy:}")
	holds("a launch for a dispatched task", want...)
	d.noList()
	d.starts("admitted\n", "--name", "nothing")
	d.script("launch-task-read.sh", `printf 'signed\tyes\ntask\t%s\tfinished\n' "$3"`)
	d.starts(started, d.task("--name", "after")...)
	want = append(want, `alpha nothing "worker" [] {Goal: Reason: HeldBy:}`, `alpha after "worker" [] {Goal: Reason:why HeldBy:}`)
	holds("nothing given, and a finished task", want...)

	if err := os.Remove(filepath.Join(d.fleet, rulesMark)); err != nil {
		t.Fatal(err)
	}
	d.turnSlice(launchrules.Slice, store.SwitchOff)
	d.script("launch-task-read.sh", `printf 'signed\tyes\ntask\t%s\tunfinished\n' "$3"`)
	d.watches("--name", "off", "--kind", "")
	d.watches(d.task("--name", "off-task")...)
	d.watches("--by", "queue", "--name", "later")
	d.session("picker", "format\t1", "name\tpicker", "state\tlaunched", "program\tbeta", "kind\torchestrator")
	t.Setenv("PLANWRIGHT_SESSION_HANDLE", "picker")
	for _, act := range []string{"record", "end"} {
		if rc, out, errw := d.dispatch(act, "5"); rc != exitOK || out != "off\n" || errw != "" {
			t.Errorf("%s: exit %d, %q, %q", act, rc, out, errw)
		}
	}
	want = append(want, `alpha off "" [] {Goal: Reason: HeldBy:}`, `alpha off-task "worker" [{demo 3}] {Goal: Reason:why HeldBy:}`,
		`beta demo-task-5 "" [{demo 5}] {Goal: Reason: HeldBy:}`)
	holds("with the switch off", want...)

	d.turnSlice(launchrules.Slice, store.SwitchOn)
	d.watches("--name", "between", "--reason", "let go before")
	want = append(want, `alpha between "worker" [] {Goal: Reason:let go before HeldBy:}`)
	holds("one that started as the rules came on", want...)
}

// Only what a launch is for must be on record before it starts.
func TestALaunchWithNoRecordOfItsOwnStarts(t *testing.T) {
	d := newTaskDesk(t)
	d.noList()
	d.keepsNo(store.LaunchPurpose)
	for _, spoil := range []func(){func() {}, func() { t.Setenv(storeOverride, "") }} {
		spoil()
		if rc, out, errw := d.judge(); rc != exitOK || out != "admitted\n" || !strings.Contains(errw, "the launch has no record of its own: ") {
			t.Errorf("exit %d, %q, %q", rc, out, errw)
		}
	}
	if err := os.Remove(filepath.Join(d.fleet, rulesMark)); err != nil {
		t.Fatal(err)
	}
	if rc, out, errw := d.dispatch("record", "3"); rc != exitOK || out != "off\n" || !strings.Contains(errw, "the launch has no record of its own: ") {
		t.Errorf("a unit, never live here: exit %d, %q, %q", rc, out, errw)
	}
}

func TestTheTaskRuleHoldsNothingInABrokenBuild(t *testing.T) {
	d := layTasks(t, compile(t, "planwright_allowall"))
	brief := filepath.Join(d.root, "brief")
	d.write(brief, "/execute-task demo 3\n")
	for _, by := range []string{"launcher", "flight", "offload"} {
		d.starts(started, d.task("--by", by)...)
		d.starts(started, "--by", by, "--brief", brief, "--branch", taskBranch, "--dir", d.repo, "--reason", "why")
	}
}

// turnDesk is a store in which the launch rules' window has closed clean.
func turnDesk(t *testing.T) (dir, root string, clk *clock.Fake) {
	t.Helper()
	passing(t, nil)
	clk = newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, launchrules.Slice.Name, "v1", liveswitch.Observation{})
	clk.Advance(10 * 24 * time.Hour)
	return dir, switchRoot(t), clk
}

// standsIn answers what is in flight: ds and err the first time it is asked,
// then each of later, the last of all again and again.
func standsIn(t *testing.T, ds []launchrules.Dispatch, err error, later ...error) *int {
	t.Helper()
	was, asked := inFlight, 0
	inFlight = func(context.Context, clock.Clock, string) ([]launchrules.Dispatch, error) {
		asked++
		if asked > 1 && len(later) > 0 {
			return ds, later[min(asked-2, len(later)-1)]
		}
		return ds, err
	}
	t.Cleanup(func() { inFlight = was })
	return &asked
}

func turn(t *testing.T, clk *clock.Fake, dir, root string) (rc int, out, errw string) {
	t.Helper()
	return liveSwitch(t.Context(), t, clk, "evaluate", launchrules.Slice.Name, "--store", dir, "--root", root)
}

// onRecord opens the store a turn wrote to and says which of ds stand in it.
func onRecord(t *testing.T, clk *clock.Fake, dir string, ds ...launchrules.Dispatch) (st *store.Store, standing []string) {
	t.Helper()
	st, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	for _, d := range ds {
		on, err := launchrules.OnRecord(t.Context(), st, d)
		if err != nil {
			t.Fatal(err)
		}
		if on {
			standing = append(standing, d.ID)
		}
	}
	return st, standing
}

func twoInFlight() []launchrules.Dispatch {
	return []launchrules.Dispatch{
		{Repo: "acme/widgets", Spec: "demo", ID: "3", Branch: taskBranch},
		{Repo: "acme/widgets", Spec: "demo", ID: "4", Branch: "planwright/demo/task-4"},
	}
}

func TestTurningTheRulesOnRecordsTheTasksInFlight(t *testing.T) {
	dir, root, clk := turnDesk(t)
	ds := twoInFlight()
	asked := standsIn(t, ds, nil)
	if rc, out, errw := turn(t, clk, dir, root); rc != exitOK || !strings.Contains(out, "turned on everywhere") {
		t.Fatalf("exit %d, %q, %q", rc, out, errw)
	}
	st, standing := onRecord(t, clk, dir, ds...)
	if !slices.Equal(standing, []string{"3", "4"}) {
		t.Errorf("on record: %v", standing)
	}
	for _, d := range ds {
		if p, err := launchrules.RecordedPurpose(t.Context(), st, launchrules.Launch{Repo: d.Repo, Branch: d.Branch}); err != nil || p.Reason != "signed spec demo" {
			t.Errorf("%v is for %v, %v", d, p, err)
		}
	}
	// A turn over a live switch turns nothing on, so a branch made since stands
	// for nothing.
	before := *asked
	if rc, out, errw := turn(t, clk, dir, root); rc != exitOK || *asked != before {
		t.Errorf("exit %d, %q, %q, asked %d times more", rc, out, errw, *asked-before)
	}
}

// The records stand before the switch does, so a turn that ends once it is on
// leaves none out.
func TestTheTasksInFlightAreOnRecordBeforeTheRulesAreOn(t *testing.T) {
	dir, root, clk := turnDesk(t)
	ds := twoInFlight()
	standsIn(t, ds, nil, errors.New("stopped here"))
	if rc, out, errw := turn(t, clk, dir, root); rc != exitFailed || !strings.Contains(out, "turned on everywhere") || !strings.Contains(errw, "stopped here") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if _, standing := onRecord(t, clk, dir, ds...); !slices.Equal(standing, []string{"3", "4"}) {
		t.Errorf("on record: %v", standing)
	}
}

func TestATurnThatLeavesTheRulesOffLeavesNoRecord(t *testing.T) {
	dir, root, clk := turnDesk(t)
	passing(t, errors.New("a call is refused"))
	ds := twoInFlight()
	if st, _ := onRecord(t, clk, dir); launchrules.RecordDispatch(t.Context(), st, ds[0]) != nil {
		t.Fatal("fixture: no record was written")
	}
	asked := standsIn(t, ds, nil)
	if rc, out, errw := turn(t, clk, dir, root); rc != exitOK || !strings.Contains(out, "a call is refused") || *asked != 1 {
		t.Errorf("exit %d, %q, %q, asked %d times", rc, out, errw, *asked)
	}
	if _, standing := onRecord(t, clk, dir, ds...); !slices.Equal(standing, []string{"3"}) {
		t.Errorf("on record: %v, want the one that was before", standing)
	}
}

func TestTheOperatorTurningTheRulesOnRecordsTheTasksInFlight(t *testing.T) {
	dir, root, clk := turnDesk(t)
	ds := twoInFlight()
	standsIn(t, ds, nil)
	act := func(id string) (int, string, string) {
		return liveSwitch(t.Context(), t, clk, "on", launchrules.Slice.Name, "--approval", id, "--store", dir, "--root", root)
	}
	if rc, out, errw := act("none"); rc != exitFailed || out != "" {
		t.Errorf("without a record: exit %d, %q, %q", rc, out, errw)
	}
	if _, standing := onRecord(t, clk, dir, ds...); len(standing) != 0 {
		t.Errorf("a refused act left %v on record", standing)
	}
	approval(t, dir, "on-1", liveswitch.ActOn, launchrules.Slice.Name, "code "+launchrules.Code+"; rules v1", clk.Now())
	if rc, out, errw := act("on-1"); rc != exitOK || !strings.Contains(out, "turned on") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if _, standing := onRecord(t, clk, dir, ds...); !slices.Equal(standing, []string{"3", "4"}) {
		t.Errorf("on record: %v", standing)
	}
}

// during runs f once, while a turn is in its must-allow check.
func during(t *testing.T, f func()) {
	t.Helper()
	was, ran := mustAllowCheck, false
	mustAllowCheck = func(root string, routine *policy.Policy) (string, error) {
		if !ran {
			ran = true
			f()
		}
		return was(root, routine)
	}
	t.Cleanup(func() { mustAllowCheck = was })
}

func TestATurnWhoseWindowClosesWhileItRunsRecordsTheTasks(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, launchrules.Slice.Name, "v1", liveswitch.Observation{})
	clk.Advance(59 * time.Minute)
	ds := twoInFlight()
	asked := standsIn(t, ds, nil)
	during(t, func() { clk.Advance(2 * time.Minute) })
	if rc, out, errw := turn(t, clk, dir, switchRoot(t)); rc != exitOK || !strings.Contains(out, "turned on everywhere") || *asked != 1 {
		t.Fatalf("exit %d, %q, %q, asked %d times", rc, out, errw, *asked)
	}
	if _, standing := onRecord(t, clk, dir, ds...); !slices.Equal(standing, []string{"3", "4"}) {
		t.Errorf("on record: %v", standing)
	}
}

func TestATurnOvertakenByAnotherLeavesTheRecords(t *testing.T) {
	dir, root, clk := turnDesk(t)
	ds := twoInFlight()
	standsIn(t, ds, nil)
	during(t, func() {
		if rc, out, errw := turn(t, clk, dir, root); rc != exitOK || !strings.Contains(out, "turned on everywhere") {
			t.Errorf("the turn within: exit %d, %q, %q", rc, out, errw)
		}
	})
	if rc, out, errw := turn(t, clk, dir, root); rc != exitOK || !strings.Contains(out, "already live") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	if _, standing := onRecord(t, clk, dir, ds...); !slices.Equal(standing, []string{"3", "4"}) {
		t.Errorf("on record: %v", standing)
	}
}

func TestATurnOverAnUncleanWindowReadsNoTask(t *testing.T) {
	dir, root, clk := turnDesk(t)
	st, _ := onRecord(t, clk, dir)
	m, err := switches(root)(st)
	if err != nil {
		t.Fatal(err)
	}
	shadowInput(t, m, launchrules.Slice.Name, "v1", liveswitch.Observation{Differs: liveswitch.MustAllowRefusal})
	asked := standsIn(t, nil, errors.New("the forge is down"))
	if rc, out, errw := turn(t, clk, dir, root); rc != exitOK || !strings.Contains(out, "unclean") || *asked != 0 {
		t.Errorf("exit %d, %q, %q, asked %d times", rc, out, errw, *asked)
	}
}

func TestATurnBeforeTheWindowClosesReadsNoTask(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, launchrules.Slice.Name, "v1", liveswitch.Observation{})
	asked := standsIn(t, nil, errors.New("the forge is down"))
	if rc, out, errw := turn(t, clk, dir, switchRoot(t)); rc != exitOK || !strings.Contains(out, "closes no earlier than") || *asked != 0 {
		t.Errorf("exit %d, %q, %q, asked %d times", rc, out, errw, *asked)
	}
}

func TestTheRulesStayOffWhileATaskInFlightCannotBeRead(t *testing.T) {
	dir, root, clk := turnDesk(t)
	standsIn(t, nil, errors.New("demo task 3 is in flight on no branch that names it"))
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", launchrules.Slice.Name, "--store", dir, "--root", root)
	if rc != exitFailed || !strings.Contains(errw, "demo task 3 is in flight on no branch") || strings.Contains(out, "turned on") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
	st, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	if sw, err := st.ReadSwitch(t.Context(), launchrules.Slice.Name); err != nil || sw.State == store.SwitchOn {
		t.Errorf("the switch is %q, %v", sw.State, err)
	}
}

func TestTheTasksInFlightAreReadFromWhereThisHostWorks(t *testing.T) {
	d := newLaunchDesk(t)
	t.Chdir(t.TempDir())
	d.script("mc-program.sh", `case "$*" in list) echo alpha ;; "get alpha repositories") printf '%s\n' "`+d.repo+`" ;; *) exit 3 ;; esac`)
	d.script("fleet-state.sh", `[ "$1" = root ] && printf '%s\n' "`+d.fleet+`"`)
	d.session("mc-alpha-worker-x", "format\t1", "name\tmc-alpha-worker-x", "state\tlaunched", "program\talpha", "kind\tworker", "cwd\t"+d.repo)
	lists := func(branches string) {
		d.script("launch-task-read.sh", `[ "$2" = --in-flight ] || exit 2; printf 'in-flight\tdemo\t3\t%s\t%s\n' "`+d.repo+`" "`+branches+`"`)
	}
	reads := func(want, why string) {
		t.Helper()
		ds, err := inFlight(t.Context(), d.clk, d.root)
		if why != "" {
			if err == nil || !strings.Contains(err.Error(), why) {
				t.Errorf("%v, %v, want %q", ds, err, why)
			}
			return
		}
		if err != nil || !slices.Equal(ds, []launchrules.Dispatch{{Repo: "acme/widgets", Spec: "demo", ID: "3", Branch: want}}) {
			t.Errorf("%v, %v, want %q", ds, err, want)
		}
	}
	lists(taskBranch)
	reads(taskBranch, "")
	lists("")
	reads("", "demo task 3 is in flight on no branch")
	d.pulls.open = []forge.OpenPull{
		{Number: "7", Head: "planwright/demo/task-3-4", Open: true, HeadRepo: "acme/widgets", BaseRepo: "acme/widgets"},
		{Number: "8", Head: "planwright/demo/task-13", Open: true, HeadRepo: "acme/widgets", BaseRepo: "acme/widgets"},
	}
	reads("planwright/demo/task-3-4", "")
	d.pulls.open = nil
	lists(taskBranch + " planwright/demo/task-3-4")
	reads("", "more than one branch")
	d.pulls.open = []forge.OpenPull{{Number: "7", Head: "planwright/demo/task-3-4", Open: true, HeadRepo: "acme/widgets", BaseRepo: "acme/widgets"}}
	reads("planwright/demo/task-3-4", "")
	clone := filepath.Join(d.root, "clone")
	for _, args := range [][]string{{"init", "-q", clone}, {"-C", clone, "remote", "add", "origin", "https://github.com/acme/widgets"}} {
		if out, err := exec.CommandContext(t.Context(), "git", args...).CombinedOutput(); err != nil {
			t.Fatalf("git %q: %v: %s", args, err, out)
		}
	}
	d.script("launch-task-read.sh", `id=3; [ "$1" != "`+clone+`" ] || id=4; printf 'in-flight\tdemo\t%s\t%s\tplanwright/demo/task-%s\n' "$id" "$1" "$id"`)
	d.session("mc-alpha-worker-y", "format\t1", "name\tmc-alpha-worker-y", "state\tlaunched", "program\talpha", "kind\tworker", "cwd\t"+clone)
	d.session("mc-alpha-worker-z", "format\t1", "name\tmc-alpha-worker-z", "state\tlaunched", "program\talpha", "kind\tworker", "cwd\t"+t.TempDir())
	if ds, err := inFlight(t.Context(), d.clk, d.root); err != nil || !slices.Equal(ds, twoInFlight()) {
		t.Errorf("two clones of one repository: %v, %v", ds, err)
	}
	d.script("launch-task-read.sh", "exit 0")
	programs := func(dir string) {
		d.script("mc-program.sh", `case "$1" in list) echo alpha ;; get) printf '%s\n' "`+d.repo+`" "`+dir+`" ;; esac`)
	}
	programs(filepath.Join(d.root, "gone"))
	if ds, err := inFlight(t.Context(), d.clk, d.root); err != nil || len(ds) != 0 {
		t.Errorf("a repository that is not checked out: %v, %v", ds, err)
	}
	programs(t.TempDir())
	reads("", "is no repository git can read")
	programs(d.repo)
	d.script("launch-task-read.sh", `printf 'unreadable\tno answer\n'; exit 1`)
	reads("", "the plans of "+d.repo+": no answer")
	d.script("mc-program.sh", "exit 4")
	reads("", "the programs could not be listed")
}
