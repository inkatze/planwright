package service

import (
	"errors"
	"slices"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/store"
)

// table is a host's processes for place: each one's parent.
type table map[int]int

func (p table) parent(pid int) (int, error) {
	up, ok := p[pid]
	if !ok {
		return 0, errors.New("no such process")
	}
	return up, nil
}

func inScope(session string) string {
	return "0::/user.slice/app.slice/" + scopeName(session) + ".scope/"
}

const noScope = "0::/user.slice/app.slice/shell.scope/"

// REQ-B1.9: a caller is the worker its control group scope, its parents and
// its process group name.
func TestACallerIsPlacedUnderItsWorker(t *testing.T) {
	// Worker c runs under worker b.
	workers := []*owned{{session: "b", pid: 200}, {session: "a", pid: 100}, {session: "c", pid: 220}}
	host := table{100: 50, 110: 100, 111: 110, 200: 50, 210: 200, 220: 210, 230: 220, 300: 1, 310: 300, 50: 1}
	for name, c := range map[string]struct {
		at   calling
		want string
		err  bool
	}{
		"the worker itself":              {calling{pid: 100, group: 100, scope: inScope("a")}, "a", false},
		"its hook's own process":         {calling{pid: 111, group: 100, scope: inScope("a")}, "a", false},
		"one that left its group":        {calling{pid: 111, group: 111, scope: inScope("a")}, "a", false},
		"one that left its parents":      {calling{pid: 310, group: 310, scope: inScope("a")}, "a", false},
		"with no scopes, by its parents": {calling{pid: 210, group: 210}, "b", false},
		"the nearest of two workers":     {calling{pid: 230, group: 220}, "c", false},
		"with no scopes, by its group":   {calling{pid: 310, group: 200}, "b", false},
		"one of no worker":               {calling{pid: 310, group: 300, scope: noScope}, "", false},
		"one that cannot be traced":      {calling{pid: 999, group: 999, scope: noScope}, "", true},
	} {
		c.at.parent = host.parent
		if got, err := place(workers, c.at); got != c.want || (err != nil) != c.err {
			t.Errorf("%s: placed under %q, %v; want %q", name, got, err, c.want)
		}
	}
}

// REQ-B1.9: a caller whose scope, parents and group name two workers is
// neither's.
func TestACallerOfTwoWorkersIsRefused(t *testing.T) {
	workers := []*owned{{session: "a", pid: 100}, {session: "b", pid: 200}}
	host := table{100: 50, 110: 100, 200: 50, 210: 200, 310: 1, 50: 1}
	for name, at := range map[string]calling{
		"its scope and its group":   {pid: 310, group: 200, scope: inScope("a")},
		"its parents and its group": {pid: 110, group: 200},
		"its scope and its parents": {pid: 210, group: 310, scope: inScope("a")},
		"two scopes":                {pid: 310, group: 310, scope: inScope("a") + scopeName("b") + ".scope/"},
	} {
		at.parent = host.parent
		if got, err := place(workers, at); err == nil {
			t.Errorf("%s name two workers, and it was placed under %q", name, got)
		}
	}
}

// REQ-B1.9: a caller with more parents than the daemon looks through may be a
// worker's, so it is refused.
func TestACallerTooDeepToTraceIsRefused(t *testing.T) {
	workers := []*owned{{session: "a", pid: 100}}
	host := table{100: 1}
	const first = 1000
	// The process at depth n has n parents up to the worker.
	for n := 1; n <= maxAncestors; n++ {
		host[first+n] = first + n - 1
	}
	host[first+1] = 100
	if got, err := place(workers, calling{pid: first + maxAncestors - 1, parent: host.parent}); err != nil || got != "a" {
		t.Errorf("the deepest caller the daemon looks through is placed under %q, %v", got, err)
	}
	if got, err := place(workers, calling{pid: first + maxAncestors, parent: host.parent}); err == nil {
		t.Errorf("one deeper is placed under %q", got)
	}
}

// REQ-B1.9: a caller in the scope of a worker the daemon does not run is no
// outside caller, whether or not the daemon runs another.
func TestACallerInAnEndedWorkersScopeIsRefused(t *testing.T) {
	host := table{310: 1, 110: 100, 100: 1}
	for name, workers := range map[string][]*owned{"with no worker left": nil, "beside another worker": {{session: "a", pid: 100}}} {
		for _, pid := range []int{310, 110} {
			if got, err := place(workers, calling{pid: pid, group: pid, scope: inScope("gone"), parent: host.parent}); err == nil {
				t.Errorf("%s, process %d is placed under %q", name, pid, got)
			}
		}
		if got, err := place(workers, calling{pid: 310, group: 310, scope: noScope, parent: host.parent}); err != nil || got != "" {
			t.Errorf("%s, an outside caller is placed under %q, %v", name, got, err)
		}
	}
}

// REQ-B1.9: a control group's path names each worker scope it runs through, on
// every line of it, and one that is gone as well.
func TestAControlGroupNamesItsWorkers(t *testing.T) {
	for group, want := range map[string][]string{
		"":                            nil,
		noScope:                       nil,
		inScope("a"):                  {"a"},
		inScope("a") + "inner":        {"a"},
		"0::/" + scopeName("a") + "/": nil,
		"1:cpu:/shell.scope\n0::/x/" + scopeName("b") + ".scope/": {"b"},
		"0::/x/" + scopeName("a") + ".scope (deleted)/":           {"a"},
	} {
		if got := scopedTo(group); !slices.Equal(got, want) {
			t.Errorf("%q names %q, want %q", group, got, want)
		}
	}
}

// refusedFor has a caller outside every worker make each call under a session
// name, over an item it could settle, and wants each refused with the reason.
func (r *rig) refusedFor(session, item, why string) {
	r.t.Helper()
	before := r.item(item)
	for _, op := range []string{OpHook, OpAnswer, OpRead} {
		if _, err := r.ask(Request{Op: op, Hook: as(session), Item: item, Text: "{}"}); !errors.Is(err, ErrRefused) || !strings.Contains(err.Error(), why) {
			r.t.Errorf("%s as %s: %v, want it refused: %s", op, session, err, why)
		}
	}
	if it := r.item(item); it.State != before.State || it.Answer != "" {
		r.t.Errorf("%s left the item %s with %q", session, it.State, it.Answer)
	}
}

// REQ-B1.9: the operator is no session, so no caller of the socket is one.
func TestNoCallerIsTheOperator(t *testing.T) {
	r := newRig(t)
	r.start()
	w := r.launch("ask")
	r.asked(w)
	r.refusedFor(store.Operator, w+":req-1", "not a session")
}

// REQ-B1.9: a session the daemon runs is known by its process, so a caller
// outside it that names it is refused, and one naming another session is not.
func TestAnOutsideCallerIsNoneOfTheDaemonsWorkers(t *testing.T) {
	r := newRig(t)
	r.start()
	lead := r.launch("tell")
	r.worker("w", "alpha", lead)
	r.raise()
	r.step(bound)
	if it := r.item("p"); it.DeliveredTo != lead {
		t.Fatalf("the prompt went to %q, want the daemon's own %s", it.DeliveredTo, lead)
	}
	r.refusedFor(lead, "p", "this daemon runs")
	if _, err := r.ask(Request{Op: OpHook, Hook: as("w")}); err != nil {
		t.Errorf("a session the daemon does not run: %v", err)
	}
}

// REQ-B1.9: a worker's payload is given the worker's own session, and one that
// is no object is left as it is, to be judged as unreadable.
func TestOnlyAnObjectIsGivenItsWorkersSession(t *testing.T) {
	for payload, want := range map[string]string{
		`{"session_id":"mc","tool_name":"Bash"}`: `{"session_id":"w","tool_name":"Bash"}`,
		`{"Session_ID":"mc"}`:                    `{"session_id":"w"}`,
		`{}`:                                     `{"session_id":"w"}`,
		`null`:                                   `null`,
		` null `:                                 ` null `,
		`[]`:                                     `[]`,
		`"w"`:                                    `"w"`,
		`7`:                                      `7`,
		`{`:                                      `{`,
		``:                                       ``,
	} {
		if got := string(asSession([]byte(payload), "w")); got != want {
			t.Errorf("%q became %q, want %q", payload, got, want)
		}
	}
}
