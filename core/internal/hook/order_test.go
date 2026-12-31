package hook

import (
	"context"
	"errors"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/liveswitch"
)

// orderedSwitch calls before ahead of each trial record it passes on.
type orderedSwitch struct {
	Switch
	before func(write string)
}

// failingSwitch fails every trial record.
type failingSwitch struct{ Switch }

var errTrial = errors.New("the trial record failed")

func (failingSwitch) Observe(context.Context, string, liveswitch.Observation) error { return errTrial }

func (o orderedSwitch) Rebase(ctx context.Context, slice, rules string) error {
	o.before("rebase")
	return o.Switch.Rebase(ctx, slice, rules)
}

func (o orderedSwitch) Observe(ctx context.Context, slice string, ob liveswitch.Observation) error {
	o.before("observe")
	return o.Switch.Observe(ctx, slice, ob)
}

// A question's two log entries are written before the check's trial counts it,
// so a slow trial write cannot cost the log an entry.
func TestAQuestionIsLoggedBeforeItsTrialCountsIt(t *testing.T) {
	a := newAsked(t, nil, rulesOf(t, allRules...), false)
	at := -1
	a.Questions.Switch = orderedSwitch{a.sw, func(write string) {
		if write == "observe" {
			at = len(logged(t, a.Store))
		}
	}}
	if err := a.PreToolUse(context.Background(), questionCall(t, goodQuestion)); err != nil {
		t.Fatal(err)
	}
	if at != 2 || len(a.sw.seen) != 1 {
		t.Errorf("the trial counted %d inputs with %d entries logged, want one after both", len(a.sw.seen), at)
	}
}

// The sandbox profile's log entry is written before its trial record.
func TestAProfiledCallIsLoggedBeforeItsTrialRecord(t *testing.T) {
	p := newProfiled(t, call.HeadlessWorker)
	at := map[string]int{}
	p.Profile.Switch = orderedSwitch{p.sw, func(write string) { at[write] = len(profileEntries(t, p.Store)) }}
	p.run(t, call.HeadlessWorker, "Bash", map[string]any{"command": "ls"})
	if at["rebase"] != 1 || at["observe"] != 1 || len(p.sw.seen) != 1 {
		t.Errorf("entries logged before each trial write: %v; want one before both", at)
	}
}

// A question's trial write that the call's end cuts short leaves both of its
// log entries.
func TestAFailedTrialRecordKeepsTheLogEntry(t *testing.T) {
	ctx, stop := context.WithCancel(context.Background())
	defer stop()
	a := newAsked(t, nil, rulesOf(t, allRules...), false)
	a.Questions.Switch = orderedSwitch{a.sw, func(write string) {
		if write == "observe" {
			stop()
		}
	}}
	_ = a.PreToolUse(ctx, questionCall(t, goodQuestion))
	if n := len(questionEntries(t, a.Store)); n != 1 || len(logged(t, a.Store)) != 2 {
		t.Errorf("%d question entries of %d logged, want both kept", n, len(logged(t, a.Store)))
	}
}

// A question's failed trial record is the hook's own error. In shadow a question
// the check would return is still shown.
func TestAQuestionsFailedTrialRecordIsReported(t *testing.T) {
	a := newAsked(t, nil, rulesOf(t, allRules...), false)
	a.Questions.Switch = failingSwitch{a.sw}
	if err := a.PreToolUse(context.Background(), questionCall(t, "Is D-33 settled?")); !errors.Is(err, errTrial) {
		t.Errorf("the hook returned %v", err)
	}
	if n := len(questionEntries(t, a.Store)); n != 1 || a.out.Len() != 0 {
		t.Errorf("%d entries, the answer %q; want the entry kept and the question shown", n, a.out)
	}
}

// A sandbox profile entry that cannot be logged is reported, for a session of
// a known type and for one of none.
func TestAProfileEntryNotLoggedIsReported(t *testing.T) {
	for _, kind := range []string{call.HeadlessWorker, ""} {
		p := newProfiled(t, call.HeadlessWorker)
		ctx, stop := context.WithCancel(context.Background())
		stop()
		j := judged{call: call.Call{Tool: "Bash", Input: []byte(`{"command":"ls"}`), Cwd: "/work"}}
		j.entry.Kind = kind
		if err := p.shadowProfile(ctx, j); !errors.Is(err, context.Canceled) {
			t.Errorf("session type %q: the shadow run returned %v", kind, err)
		}
	}
}
