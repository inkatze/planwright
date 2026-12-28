package launchrules

import (
	"context"
	"errors"
	"slices"
	"strings"
	"testing"
)

const unitBranch = "planwright/demo/task-3"

// plan is a signed plan demo whose task 1 is finished; what a test turns.
type plan struct {
	recorded []Task
	open     bool
	asked    []string
	fails    map[string]error
}

func (p *plan) reads() TaskReads {
	note := func(what string) error {
		p.asked = append(p.asked, what)
		return p.fails[what]
	}
	return TaskReads{
		Dispatched: func(_ context.Context, t Task) (bool, error) {
			return slices.Contains(p.recorded, t), note("record")
		},
		Unfinished: func(_ context.Context, t Task) (bool, error) {
			return t.Spec == "demo" && t.ID != "1", note("plan")
		},
		OpenPull: func(context.Context) (bool, error) { return p.open, note("forge") },
	}
}

func judgeTask(t *testing.T, kind string, w Work, p *plan) Judgement {
	t.Helper()
	j := Judge(t.Context(), Ask{Kind: kind, Given: Purpose{Reason: "x"}}, Reads{})
	j.JudgeTask(t.Context(), w, p.reads())
	return j
}

func undispatched(id, branch string) string {
	return "signed task: demo task " + id + " is unfinished and was not dispatched for " + branch + "; start it with /orchestrate demo, its launch brief naming task " + id
}

// core-rewrite REQ-G1.17.
func TestAnUndispatchedSignedTaskIsRefused(t *testing.T) {
	for _, w := range []Work{
		{Scope: "demo:task-3"}, {Opening: "/execute-task 3 demo"}, {Opening: "/planwright:execute-task 3 demo"},
		{Opening: "/execute-task 3 specs/demo/"}, {Opening: "/execute-task 3 demo --resume run:point"},
		{Opening: "/execute-task demo 3"}, {Opening: "/planwright:execute-task specs/demo 3"}, {Opening: "/execute-task 1 3 demo"},
		{Opening: "/execute-task 3 demo\r"}, {Opening: "  /execute-task\t3 demo"}, {Opening: "/execute-task 3"},
		{Scope: "demo:task-1-3"}, {Scope: "demo:task-3", Opening: "/execute-task 3 demo"},
	} {
		w.Branch = unitBranch
		j := judgeTask(t, "worker", w, &plan{})
		if len(j.Holds) != 1 || j.Holds[0].String() != undispatched("3", unitBranch) || j.Facts.Task != Undispatched {
			t.Errorf("%+v: %+v", w, j)
		}
	}
	j := judgeTask(t, "", Work{Scope: "demo:task-3-4", Branch: "planwright/flight/fix-0123abcd"}, &plan{recorded: []Task{{"demo", "4"}}})
	if len(j.Holds) != 1 || !strings.Contains(j.Holds[0].Why, "task 3 is unfinished and was not dispatched for planwright/flight/fix-0123abcd;") {
		t.Errorf("one of two dispatched: %+v", j)
	}
}

func TestWhatTheTaskRuleDoesNotCover(t *testing.T) {
	for _, w := range []Work{
		{}, {Scope: "docs:typo"}, {Scope: "demo:task-1"}, {Scope: "other:task-3"}, {Scope: "demo:task-x"},
		{Opening: "Fix it as /execute-task 3 demo would"}, {Opening: "/execute-tasks 3 demo"}, {Opening: "text /execute-task 3 demo"},
		{Opening: "/execute-task T-4 shop"},
	} {
		if j := judgeTask(t, "worker", w, &plan{}); len(j.Holds) != 0 {
			t.Errorf("%+v: %+v", w, j)
		}
	}
	for _, kind := range []string{"tower", "orchestrator", "mission-control"} {
		if j := judgeTask(t, kind, Work{Scope: "demo:task-3"}, &plan{}); len(j.Holds) != 0 {
			t.Errorf("%s: %+v", kind, j)
		}
	}
}

func TestARecordOrAnOpenPullRequestLetsATaskThrough(t *testing.T) {
	w := Work{Scope: "demo:task-3", Branch: unitBranch}
	p := &plan{recorded: []Task{{"demo", "3"}}}
	if j := judgeTask(t, "worker", w, p); len(j.Holds) != 0 || j.Facts.Task != Dispatched || !slices.Equal(p.asked, []string{"record"}) {
		t.Errorf("on record: %+v, asked %q", j, p.asked)
	}
	p = &plan{open: true}
	if j := judgeTask(t, "worker", w, p); len(j.Holds) != 0 || j.Facts.Task != OpenPull || !slices.Equal(p.asked, []string{"record", "plan", "forge"}) {
		t.Errorf("an open pull request: %+v, asked %q", j, p.asked)
	}
	p = &plan{}
	judgeTask(t, "worker", Work{Scope: "demo:task-3-4-5"}, p)
	if n := len(p.asked); n != 7 {
		t.Errorf("asked %q", p.asked)
	}
}

func TestWhatCannotBeReadCountsAgainstTheTask(t *testing.T) {
	const step = "; it starts with /orchestrate demo, its launch brief naming task 3"
	down := errors.New("it is down")
	for _, tc := range []struct {
		fails map[string]error
		want  string
	}{
		{map[string]error{"record": down}, "signed task could not be read: demo task 3's dispatch record: it is down" + step},
		{map[string]error{"plan": down}, "signed task could not be read: demo task 3: it is down" + step},
		{map[string]error{"forge": down}, "signed task could not be read: demo task 3's pull request: it is down" + step},
	} {
		j := judgeTask(t, "worker", Work{Scope: "demo:task-3"}, &plan{fails: tc.fails})
		if len(j.Holds) != 1 || j.Holds[0].String() != tc.want || !j.Holds[0].Unreadable || j.Facts.Task != TaskUnreadable {
			t.Errorf("%+v, want %q", j, tc.want)
		}
	}
	if j := judgeTask(t, "worker", Work{Scope: "demo:task-1"}, &plan{fails: map[string]error{"record": down}}); len(j.Holds) != 0 {
		t.Errorf("a finished task needs no record: %+v", j)
	}
	for _, line := range []string{"/execute-task", "/execute-task demo", "/execute-task 3", "/execute-task 3 demo other", "/execute-task 3 demo T-4", "/execute-task 3 ../..", "/execute-task 3 flight"} {
		j := judgeTask(t, "worker", Work{Opening: line, Branch: "planwright/flight/fix-0123abcd"}, &plan{})
		if len(j.Holds) != 1 || !j.Holds[0].Unreadable || !strings.HasSuffix(j.Holds[0].Why, "; a signed plan's task starts with /orchestrate, its launch brief naming the task") {
			t.Errorf("%q: %+v", line, j)
		}
	}
}

func TestAScopeThatNamesNoPlansTaskHoldsTheLaunch(t *testing.T) {
	for scope, held := range map[string]bool{"demo:task-3..4": true, "flight:task-3": true, "demo:task-3-": false} {
		j := judgeTask(t, "worker", Work{Scope: scope}, &plan{})
		if (len(j.Holds) == 1) != held {
			t.Errorf("%q: %+v, want held %t", scope, j, held)
		}
		if held && len(j.Holds) == 1 && (!j.Holds[0].Unreadable || !strings.Contains(j.Holds[0].Why, "in a form no plan has")) {
			t.Errorf("%q: held by %v", scope, j.Holds)
		}
	}
}

func TestTheOpeningLineIsTheFirstThatIsNotBlank(t *testing.T) {
	for text, want := range map[string]string{
		"": "", "\n \n\t/execute-task 3 demo\r\nmore": "/execute-task 3 demo", "prose\n/execute-task 3 demo\n": "prose",
		"\ufeff/execute-task 3 demo\n": "/execute-task 3 demo", "\u200b\n/execute-task\u00a03\u2003demo": "/execute-task 3 demo",
		"\x00/execute-task 3 demo\n": "/execute-task 3 demo", "\x01/execute-task 3 demo\n": "/execute-task 3 demo",
		"\x7f/execute-task 3 demo\n": "/execute-task 3 demo", "/execute\x0b-task 3 demo\n": "/execute-task 3 demo",
	} {
		if got := Opening(text); got != want {
			t.Errorf("%q: %q, want %q", text, got, want)
		}
	}
}
