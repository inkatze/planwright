package records

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/store"
)

var epoch = time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)

const (
	ask    = "Merge the widget change?"
	object = `{"question":"Merge the widget change?","header":"Merge","options":[{"label":"Merge it","description":"It reaches users."},{"label":"Not now","description":"Nothing changes."}]}`
)

// fakeSwitch is a switch whose state the test sets.
type fakeSwitch struct {
	live   bool
	rebase error
	seen   []liveswitch.Observation
}

func (f *fakeSwitch) Rebase(context.Context, string, string) error { return f.rebase }
func (f *fakeSwitch) Live(context.Context, string, string) bool    { return f.live }
func (f *fakeSwitch) Observe(_ context.Context, _ string, o liveswitch.Observation) error {
	f.seen = append(f.seen, o)
	return nil
}

func recorder(t *testing.T, live bool) (*Recorder, *fakeSwitch) {
	t.Helper()
	s, err := store.Open(t.Context(), store.Options{Dir: filepath.Join(t.TempDir(), "core"),
		BusyTimeout: 100 * time.Millisecond, Snapshots: 3, Clock: clock.NewFake(epoch)})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	sw := &fakeSwitch{live: live}
	return &Recorder{Store: s, Switch: sw, Started: func() error { return nil }}, sw
}

func selector(t *testing.T, event string, change func(map[string]any)) []byte {
	t.Helper()
	p := map[string]any{"session_id": "desk", "hook_event_name": event, "tool_name": "AskUserQuestion", "tool_use_id": "use-1",
		"tool_input": map[string]any{"questions": []any{json.RawMessage(object)}}}
	if event == "PostToolUse" {
		p["tool_response"] = map[string]any{"questions": []any{json.RawMessage(object)}, "answers": map[string]any{ask: "Merge it"}}
	}
	if change != nil {
		change(p)
	}
	b, err := json.Marshal(p)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// relayed opens a worker's approval ask for the attended session to show.
func relayed(t *testing.T, r *Recorder) {
	t.Helper()
	ctx := t.Context()
	if err := r.Store.LaunchSession(ctx, store.Session{ID: "w", Type: "headless-worker"}, store.Launch{}); err != nil {
		t.Fatal(err)
	}
	if err := r.Store.OpenAsk(ctx, store.Ask{ID: "ap-1", Session: "w", Question: json.RawMessage(object),
		Approves: &store.Approves{Act: "merge", Target: "acme/widgets#7", Commit: "c1", Yes: "Merge it"}}); err != nil {
		t.Fatal(err)
	}
}

// REQ-E1.5, REQ-E1.10: the operator's answer in the session that showed the
// question becomes the asking session's answer record and the approval.
func TestTheOperatorsAnswerBecomesTheRecord(t *testing.T) {
	r, sw := recorder(t, true)
	relayed(t, r)
	if err := r.Shown(t.Context(), selector(t, "PreToolUse", nil)); err != nil {
		t.Fatal(err)
	}
	got, err := r.Answered(t.Context(), selector(t, "PostToolUse", nil))
	if err != nil || len(got) != 1 || got[0].Session != "w" || got[0].GivenIn != "desk" || got[0].Words != "Merge it" {
		t.Fatalf("records %+v, %v", got, err)
	}
	if err := r.Store.UseApproval(t.Context(), store.ApprovalUse{ID: got[0].Approval, Act: "merge", Target: "acme/widgets#7", Commit: "c1"}); err != nil {
		t.Error(err)
	}
	if len(sw.seen) != 0 {
		t.Errorf("a live recorder counted %d inputs in its trial", len(sw.seen))
	}
}

// An approval record is written only from a question the harness showed.
func TestNothingIsRecordedUnlessTheHarnessStartedTheHook(t *testing.T) {
	refused := errors.New("not the harness")
	for _, live := range []bool{true, false} {
		r, sw := recorder(t, live)
		relayed(t, r)
		if err := r.Shown(t.Context(), selector(t, "PreToolUse", nil)); err != nil {
			t.Fatal(err)
		}
		r.Started = func() error { return refused }
		err := r.Shown(t.Context(), selector(t, "PreToolUse", func(p map[string]any) { p["tool_use_id"] = "use-2" }))
		if live != errors.Is(err, refused) {
			t.Errorf("live %v: shown: %v", live, err)
		}
		if got, err := r.Answered(t.Context(), selector(t, "PostToolUse", nil)); !errors.Is(err, refused) || got != nil {
			t.Errorf("live %v: answered: %+v, %v", live, got, err)
		}
		if len(sw.seen) != 0 {
			t.Errorf("live %v: counted in the trial: %v", live, sw.seen)
		}
	}
}

func TestALaunchedSessionsAnswerIsNoRecord(t *testing.T) {
	r, sw := recorder(t, true)
	r.Launched = true
	if err := r.Shown(t.Context(), selector(t, "PreToolUse", nil)); err != nil {
		t.Fatal(err)
	}
	if got, err := r.Answered(t.Context(), selector(t, "PostToolUse", nil)); err != nil || got != nil || len(sw.seen) != 0 {
		t.Errorf("records %+v, %v, counted %v", got, err, sw.seen)
	}
	if row, err := r.Store.Session(t.Context(), "desk"); err != nil || row != nil {
		t.Errorf("a launched session registered itself: %+v, %v", row, err)
	}
}

func TestOtherCallsAndSubagentsAreLeftAlone(t *testing.T) {
	r, sw := recorder(t, true)
	r.Started = func() error { t.Error("the processes were read"); return nil }
	for name, change := range map[string]func(map[string]any){
		"another tool": func(p map[string]any) { p["tool_name"] = "Bash" },
		"a subagent":   func(p map[string]any) { p["agent_id"] = "a" },
	} {
		if err := r.Shown(t.Context(), selector(t, "PreToolUse", change)); err != nil {
			t.Errorf("%s: %v", name, err)
		}
		if got, err := r.Answered(t.Context(), selector(t, "PostToolUse", change)); err != nil || got != nil {
			t.Errorf("%s: %+v, %v", name, got, err)
		}
	}
	if len(sw.seen) != 0 {
		t.Errorf("counted %v", sw.seen)
	}
}

// With the switch off no row of any kind is written, and an answer the
// recorder could not have kept makes the window unclean.
func TestATrialWritesNoRecord(t *testing.T) {
	r, sw := recorder(t, false)
	if err := r.Shown(t.Context(), selector(t, "PreToolUse", nil)); err != nil {
		t.Fatal(err)
	}
	if got, err := r.Answered(t.Context(), selector(t, "PostToolUse", nil)); err != nil || got != nil {
		t.Fatalf("%+v, %v", got, err)
	}
	for name, change := range map[string]func(map[string]any){
		"no answers":           func(p map[string]any) { p["tool_response"] = map[string]any{} },
		"answers another form": func(p map[string]any) { p["tool_response"] = map[string]any{"answers": []string{"x"}} },
		"a response in text":   func(p map[string]any) { p["tool_response"] = "x" },
	} {
		if _, err := r.Answered(t.Context(), selector(t, "PostToolUse", change)); !errors.Is(err, ErrUnreadable) {
			t.Errorf("%s: %v", name, err)
		}
	}
	want := []string{"", liveswitch.MustAllowRefusal, liveswitch.MustAllowRefusal, liveswitch.MustAllowRefusal}
	if len(sw.seen) != len(want) {
		t.Fatalf("counted %v", sw.seen)
	}
	for i, w := range want {
		if sw.seen[i].Differs != w {
			t.Errorf("input %d differs on %q, want %q", i, sw.seen[i].Differs, w)
		}
	}
	if row, err := r.Store.Session(t.Context(), "desk"); err != nil || row != nil {
		t.Errorf("the trial wrote a session row: %+v, %v", row, err)
	}
}

// The hook reads a payload up to a limit, so a longer one arrives cut short.
// At the answer event that is an answer lost; before a call it can be any tool.
func TestAnAnswerCutShortIsUnreadable(t *testing.T) {
	for _, live := range []bool{true, false} {
		r, sw := recorder(t, live)
		whole := selector(t, "PostToolUse", nil)
		if got, err := r.Answered(t.Context(), whole[:len(whole)-1]); !errors.Is(err, ErrUnreadable) || got != nil {
			t.Errorf("live %v: %+v, %v", live, got, err)
		}
		if counted := len(sw.seen) == 1 && sw.seen[0].Differs == liveswitch.MustAllowRefusal; counted == live {
			t.Errorf("live %v: counted %v", live, sw.seen)
		}
		before := selector(t, "PreToolUse", nil)
		if err := r.Shown(t.Context(), before[:len(before)-1]); err != nil {
			t.Errorf("live %v: shown: %v", live, err)
		}
	}
}

func TestAFailedRebaseRecordsNothing(t *testing.T) {
	r, sw := recorder(t, true)
	sw.rebase = errors.New("busy")
	if err := r.Shown(t.Context(), selector(t, "PreToolUse", nil)); !errors.Is(err, sw.rebase) {
		t.Errorf("shown: %v", err)
	}
	if got, err := r.Answered(t.Context(), selector(t, "PostToolUse", nil)); !errors.Is(err, sw.rebase) || got != nil || len(sw.seen) != 0 {
		t.Errorf("answered: %+v, %v, counted %v", got, err, sw.seen)
	}
}

// A thrown kill switch stops the records and their trial.
func TestAThrownKillSwitchStopsTheRecords(t *testing.T) {
	for _, live := range []bool{true, false} {
		r, sw := recorder(t, live)
		relayed(t, r)
		if err := r.Shown(t.Context(), selector(t, "PreToolUse", nil)); err != nil {
			t.Fatal(err)
		}
		throwKillSwitch(t, r.Store)
		if got, err := r.Answered(t.Context(), selector(t, "PostToolUse", nil)); err != nil || got != nil || len(sw.seen) != 0 {
			t.Errorf("live %v: %+v, %v, counted %v", live, got, err, sw.seen)
		}
	}
}

func TestAQuestionShownUnderAThrownKillSwitchIsNotRecorded(t *testing.T) {
	r, _ := recorder(t, true)
	relayed(t, r)
	throwKillSwitch(t, r.Store)
	if err := r.Shown(t.Context(), selector(t, "PreToolUse", nil)); err != nil {
		t.Fatal(err)
	}
	if row, err := r.Store.Session(t.Context(), "desk"); err != nil || row != nil {
		t.Errorf("the session was given a row: %+v, %v", row, err)
	}
	if _, err := r.Store.GiveAnswers(t.Context(), store.Given{Session: "desk", ToolUse: "use-1", Answers: map[string]string{ask: "Merge it"}}); !errors.Is(err, store.ErrNotGiven) {
		t.Errorf("the question was recorded as shown: %v", err)
	}
}

// throwKillSwitch throws it on an approval of its own.
func throwKillSwitch(t *testing.T, s *store.Store) {
	t.Helper()
	ctx, q := t.Context(), json.RawMessage(`{"question":"Stop?","options":[{"label":"Stop"},{"label":"Go on"}]}`)
	if err := errors.Join(
		s.RegisterSelf(ctx, store.Session{ID: "stopper", Type: "tower"}),
		s.OpenAsk(ctx, store.Ask{ID: "stop", Session: "w", Question: q,
			Approves: &store.Approves{Act: store.ActKillSwitch, Target: store.KillSwitchTarget, Commit: "c1", Yes: "Stop"}}),
		s.ShowAsks(ctx, store.Shown{Session: "stopper", ToolUse: "use-s", Questions: []json.RawMessage{q}}),
	); err != nil {
		t.Fatal(err)
	}
	got, err := s.GiveAnswers(ctx, store.Given{Session: "stopper", ToolUse: "use-s", Answers: map[string]string{"Stop?": "Stop"}})
	if err != nil {
		t.Fatal(err)
	}
	if err := s.ThrowKillSwitch(ctx, got[0].Approval, "c1"); err != nil {
		t.Fatal(err)
	}
}
