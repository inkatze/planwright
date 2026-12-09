//go:build !planwright_nofloor && !planwright_allowall

package engine

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
)

func bash(s string) call.Call {
	b, err := json.Marshal(map[string]string{"command": s})
	if err != nil {
		panic(err)
	}
	return call.Call{Tool: "Bash", Input: b, Cwd: "/w/unit"}
}

// REQ-D1.10: an ask at the floor names each kind the call may be, in its
// class and in words; a deny names the one act it is.
func TestAFloorAskNamesEachKind(t *testing.T) {
	worker := &call.Session{ID: "s", Type: call.HeadlessWorker, Owner: "mc", Branch: "planwright/demo/task-1"}
	every := floor.Describe(floor.Kinds)
	for name, c := range map[string]struct {
		f    *floor.Floor
		call call.Call
	}{
		"no floor":           {nil, bash("ls")},
		"an unreadable call": {floor.New(), bash(`$X push`)},
	} {
		d := New(FloorTier(c.f)).Decide(worker, c.call)
		if d.Outcome != Ask || d.Tier != TierFloor || !strings.HasSuffix(d.Reason, "; it may be "+every) {
			t.Errorf("%s: %+v", name, d)
		}
		for _, k := range append([]floor.Class{floor.ClassUnresolved}, floor.Kinds...) {
			if !strings.Contains(","+d.Class+",", ","+string(k)+",") {
				t.Errorf("%s: the class %q does not name %s", name, d.Class, k)
			}
		}
	}
	d := New(FloorTier(floor.New())).Decide(worker, bash("gh pr merge 5"))
	if d.Outcome != Deny || d.Class != string(floor.ClassMerge) || strings.Contains(d.Reason, "it may be") {
		t.Errorf("a merge: %+v", d)
	}
	d = New(FloorTier(floor.New())).Decide(worker, bash("git push -f origin \"$B\""))
	if d.Outcome != Ask || !strings.HasSuffix(d.Reason, "; it may be "+floor.Describe([]floor.Class{floor.ClassBranch})) {
		t.Errorf("a push to an unread branch: %+v", d)
	}
}
