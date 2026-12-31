package ledger

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/store"
)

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

type bench struct {
	*Keeper
	t   *testing.T
	sw  *fakeSwitch
	clk *clock.Fake
	set *Settings
}

// keeper is a ledger over a store that holds a mission control, "mc", and its
// worker, "w".
func keeper(t *testing.T, live bool) bench {
	t.Helper()
	dir, clk := t.TempDir(), clock.NewFake(epoch)
	s, err := store.Open(t.Context(), store.Options{Dir: filepath.Join(dir, "core"), BusyTimeout: 100 * time.Millisecond, Snapshots: 3, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	if err := errors.Join(s.RegisterSelf(t.Context(), store.Session{ID: "mc", Type: "mission-control", Program: "alpha"}),
		s.LaunchSession(t.Context(), store.Session{ID: "w", Type: "headless-worker", Program: "alpha"}, store.Launch{Launcher: "mc"})); err != nil {
		t.Fatal(err)
	}
	sw := &fakeSwitch{live: live}
	set := &Settings{Ledger: store.Ledger{Mode: store.LedgerLive, MaxChars: 600, PerMessage: 3, Overdue: 24 * time.Hour},
		Routing: store.Routing{Timer: 15 * time.Minute, Redeliver: time.Hour}, Hold: HoldShadow}
	return bench{&Keeper{Store: s, Switch: sw, Clock: clk, Started: func() error { return nil }, Aside: Aside{Dir: filepath.Join(dir, "aside")},
		Settings: func(context.Context) (Settings, error) { return *set, nil }}, t, sw, clk, set}
}

func (b bench) prompt(session, text string) error {
	b.t.Helper()
	body, err := json.Marshal(map[string]any{"session_id": session, "hook_event_name": "UserPromptSubmit", "prompt": text,
		"transcript_path": filepath.Join(b.t.TempDir(), "none.jsonl")})
	if err != nil {
		b.t.Fatal(err)
	}
	return b.Arrived(b.t.Context(), body)
}

func (b bench) types(session, text string) {
	b.t.Helper()
	if err := b.prompt(session, text); err != nil {
		b.t.Fatal(err)
	}
}

func (b bench) stop(session, reply string, held bool) string {
	b.t.Helper()
	body, err := json.Marshal(map[string]any{"session_id": session, "hook_event_name": "Stop", "last_assistant_message": reply,
		"stop_hook_active": held, "transcript_path": "/t/" + session + ".jsonl"})
	if err != nil {
		b.t.Fatal(err)
	}
	out, err := b.Ended(b.t.Context(), body)
	if err != nil {
		b.t.Fatal(err)
	}
	return out
}

func (b bench) open() []store.OpenRequest {
	b.t.Helper()
	rs, err := b.Store.OpenRequests(b.t.Context(), "alpha")
	if err != nil {
		b.t.Fatal(err)
	}
	return rs
}

// told is the text an answer shows the operator.
func told(t *testing.T, answer string) string {
	t.Helper()
	var a struct {
		Message string `json:"systemMessage"`
	}
	if answer == "" {
		return ""
	}
	if err := json.Unmarshal([]byte(answer), &a); err != nil || a.Message == "" {
		t.Fatalf("answered %q: %v", answer, err)
	}
	return a.Message
}

// REQ-E1.19: a message typed into a mission control and one typed into a
// worker are stored by the hook, with no call from the session.
func TestALiveHookStoresEachMessage(t *testing.T) {
	b := keeper(t, true)
	b.types("mc", "Move the card.")
	b.types("w", "Use the smaller font.")
	b.types("mc", `<cross-session-message from-name="nobody">`+"\nDone.\n</cross-session-message>")
	b.types("mc", "<task-notification>x</task-notification>")
	got := b.open()
	if len(got) != 3 || got[0].Words != "Move the card." || got[1].Session != "w" || got[2].Kind != store.FromSession || got[2].Sender != "nobody" {
		t.Errorf("stored %+v", got)
	}
	if len(b.sw.seen) != 0 {
		t.Errorf("a live ledger counted %v in its trial", b.sw.seen)
	}
}

func TestAPersonsSessionIsGivenItsRow(t *testing.T) {
	b := keeper(t, true)
	b.types("desk", "Hello.")
	if row, err := b.Store.Session(t.Context(), "desk"); err != nil || row == nil {
		t.Fatalf("row %+v, %v", row, err)
	}
	if got, err := b.Store.OpenRequests(t.Context(), ""); err != nil || len(got) != 1 {
		t.Errorf("stored %+v, %v", got, err)
	}
	b.Launched = true
	if err := b.prompt("other", "Do the task."); err != nil {
		t.Errorf("a launch's brief: %v", err)
	}
	if row, err := b.Store.Session(t.Context(), "other"); err != nil || row != nil {
		t.Errorf("a launched session registered itself: %+v, %v", row, err)
	}
}

// The brief of a launch, and a steer to a session nobody types into, are not
// the operator's words.
func TestALaunchedSessionsSteersAreNotTheOperators(t *testing.T) {
	b := keeper(t, true)
	b.Launched = true
	b.types("w", "Your brief.")
	b.Backend = StreamJSON
	b.types("w", "Go on.")
	if got := b.open(); len(got) != 0 {
		t.Errorf("stored %+v", got)
	}
	b.types("w", `<cross-session-message from-name="x">`+"\nHi.\n</cross-session-message>")
	if got := b.open(); len(got) != 1 {
		t.Errorf("stored %+v; want the session's message", got)
	}
}

func TestNothingIsStoredUnlessTheHarnessStartedTheHook(t *testing.T) {
	refused := errors.New("not the harness")
	for _, live := range []bool{true, false} {
		b := keeper(t, live)
		b.Started = func() error { return refused }
		if err := b.prompt("mc", "Merge it."); !errors.Is(err, refused) {
			t.Errorf("live %v: %v", live, err)
		}
		if _, err := b.Ended(t.Context(), []byte(`{"session_id":"mc","hook_event_name":"Stop"}`)); !errors.Is(err, refused) {
			t.Errorf("live %v: ended: %v", live, err)
		}
		if got := b.open(); len(got) != 0 || len(b.sw.seen) != 0 {
			t.Errorf("live %v: stored %+v, counted %v", live, got, b.sw.seen)
		}
	}
}

// control-plane REQ-J1.3: a message the store cannot take is no message lost,
// and it comes in at the next one, its owner told.
func TestAMessageKeptAsideComesInAtTheNext(t *testing.T) {
	b := keeper(t, true)
	b.types("mc", "First.")
	b.sw.rebase = errors.New("busy")
	if err := b.prompt("mc", "Second."); !errors.Is(err, b.sw.rebase) {
		t.Errorf("a store that could not be read: %v", err)
	}
	b.sw.rebase = nil
	if waiting, err := b.Aside.Waiting(); err != nil || len(waiting) != 1 {
		t.Fatalf("aside %+v, %v", waiting, err)
	}
	b.types("mc", "Third.")
	got := b.open()
	if len(got) != 3 || got[1].Words != "Second." {
		t.Errorf("stored %+v", got)
	}
	if it, err := b.Store.Item(t.Context(), "kept-aside:"+got[1].ID); err != nil || it.Kind != store.KindFailure {
		t.Errorf("the owner was told %+v, %v", it, err)
	}
	if waiting, err := b.Aside.Waiting(); err != nil || len(waiting) != 0 {
		t.Errorf("still aside: %+v, %v", waiting, err)
	}
}

// A message that waits for its session to register fails no other session's
// call, and is that session's own once it has.
func TestAWaitingMessageFailsNoOtherCall(t *testing.T) {
	b := keeper(t, true)
	if err := errors.Join(b.Aside.Begin(), b.Aside.Keep(store.Arrival{Session: "new", Sender: store.Operator, Kind: store.FromOperator, Words: "First."}, b.clk.Now())); err != nil {
		t.Fatal(err)
	}
	b.types("mc", "Hello.")
	b.stop("mc", "Done.", false)
	if waiting, err := b.Aside.Waiting(); err != nil || len(waiting) != 1 {
		t.Fatalf("aside %+v, %v", waiting, err)
	}
	b.types("new", "Second.")
	waiting, err := b.Aside.Waiting()
	if err != nil || len(waiting) != 0 {
		t.Errorf("still aside: %+v, %v", waiting, err)
	}
	if ids, err := b.Store.Unsorted(t.Context(), "new"); err != nil || len(ids) != 2 {
		t.Errorf("the session has %q to sort, %v", ids, err)
	}
}

func TestAMessageWithNoStoreIsKeptAsideOnceLive(t *testing.T) {
	b := keeper(t, true)
	input := []byte(`{"session_id":"mc","hook_event_name":"UserPromptSubmit","prompt":"Look."}`)
	if err := b.Unstored(input); err != nil {
		t.Errorf("before the ledger is live: %v", err)
	}
	if err := errors.Join(b.Aside.Begin(), b.Unstored(input)); err != nil {
		t.Fatal(err)
	}
	if waiting, err := b.Aside.Waiting(); err != nil || len(waiting) != 1 {
		t.Errorf("aside %+v, %v", waiting, err)
	}
}

// The trial keeps what a session with a row receives, says nothing, and writes
// no row for a session that has none.
func TestTheTrialKeepsAndSaysNothing(t *testing.T) {
	b := keeper(t, false)
	b.Settings = func(context.Context) (Settings, error) {
		t.Error("the trial read the settings")
		return Settings{}, nil
	}
	b.types("mc", "Move the card.")
	b.types("desk", "Hello.")
	if out := b.stop("mc", "Moved.", false) + b.stop("desk", "Hi.", false); out != "" {
		t.Errorf("answered %q", out)
	}
	if got := b.open(); len(got) != 0 {
		t.Errorf("the trial opened %+v", got)
	}
	if r, err := b.Store.Request(t.Context(), "req-1"); err != nil || !r.Trial || r.Words != "Move the card." {
		t.Errorf("kept %+v, %v", r, err)
	}
	if row, err := b.Store.Session(t.Context(), "desk"); err != nil || row != nil {
		t.Errorf("the trial wrote a row: %+v, %v", row, err)
	}
	if want := []string{"mission-control", ""}; len(b.sw.seen) != 2 || b.sw.seen[0].SessionType != want[0] || b.sw.seen[1].SessionType != want[1] ||
		b.sw.seen[0].Differs+b.sw.seen[1].Differs != "" {
		t.Errorf("counted %+v", b.sw.seen)
	}
}

// REQ-E1.19: the core shows an outcome at the end of the turn, in the session
// that holds its ask, and the operator's next message there closes the ask.
func TestAnOutcomeIsShownAtTheTurnsEnd(t *testing.T) {
	b := keeper(t, true)
	b.types("mc", `Move the "blue" card \ now.`)
	b.types("mc", "Thanks.")
	ctx, rt, l := t.Context(), b.set.Routing, b.set.Ledger
	if err := errors.Join(b.Store.CloseNothing(ctx, rt, "req-2", "mc", "an acknowledgement"),
		b.Store.CloseAsk(ctx, rt, l, store.Outcome{Ask: "req-1", By: "mc", Text: "It is first.",
			Evidence: store.Evidence{Kind: "artifact", Ref: "/p/shot.md", Found: "sha256:1"}})); err != nil {
		t.Fatal(err)
	}
	out := b.stop("mc", "Done.", false)
	if strings.Contains(strings.TrimSuffix(strings.TrimPrefix(out, `{"systemMessage":"`), `"}`), `"`) {
		t.Errorf("the answer holds a quote of its own: %s", out)
	}
	for _, want := range []string{`Move the "blue" card \ now.`, "It is first.", `1 closed as answered or asking for nothing: "Thanks."`} {
		if got := told(t, out); !strings.Contains(got, want) {
			t.Errorf("shown %q; want %q in it", got, want)
		}
	}
	if out := b.stop("mc", "", false); out != "" {
		t.Errorf("shown again: %q", out)
	}
	b.types("w", "Go on.")
	if r, err := b.Store.Request(ctx, "req-1"); err != nil || r.State != "open" {
		t.Errorf("another session's message closed it: %+v, %v", r, err)
	}
	b.types("mc", "Good.")
	if r, err := b.Store.Request(ctx, "req-1"); err != nil || r.State != "closed" {
		t.Errorf("after the next message: %+v, %v", r, err)
	}
}

func TestNothingIsShownWhereNobodyReads(t *testing.T) {
	b := keeper(t, true)
	b.types("mc", "Thanks.")
	if err := b.Store.CloseNothing(t.Context(), b.set.Routing, "req-1", "mc", "an acknowledgement"); err != nil {
		t.Fatal(err)
	}
	b.Backend = StreamJSON
	if out := b.stop("mc", "", false); out != "" {
		t.Errorf("answered %q", out)
	}
}

// control-plane REQ-J1.6, REQ-J1.12: the end of a turn over an open request is
// held once, only where the operator set the hold.
func TestATurnsEndIsHeldOnlyWhereTheOperatorSaysSo(t *testing.T) {
	b := keeper(t, true)
	b.types("mc", "Move the card.")
	if out := b.stop("mc", "", false); out != "" {
		t.Errorf("in shadow: %q", out)
	}
	if n, err := b.Store.Holds(t.Context(), epoch); err != nil || n != 1 {
		t.Errorf("%d recorded, %v", n, err)
	}
	b.set.Hold = HoldEnforce
	b.types("mc", "And the other.")
	var a struct{ Decision, Reason string }
	if err := json.Unmarshal([]byte(b.stop("mc", "", false)), &a); err != nil || a.Decision != "block" || !strings.Contains(a.Reason, "req-2") || strings.Contains(a.Reason, "req-1") {
		t.Errorf("answered %+v, %v", a, err)
	}
	if out := b.stop("mc", "", true); out != "" {
		t.Errorf("held twice: %q", out)
	}
}

// control-plane REQ-J1.10: under the kill switch messages are still kept and
// nothing is held.
func TestAThrownKillSwitchKeepsTheRecordAndHoldsNothing(t *testing.T) {
	for _, live := range []bool{true, false} {
		b := keeper(t, live)
		throwKillSwitch(t, b.Store)
		b.set.Hold = HoldEnforce
		b.types("mc", "Move the card.")
		if out := b.stop("mc", "", false); out != "" {
			t.Errorf("live %v: %q", live, out)
		}
		if got := b.open(); live != (len(got) == 1) || len(b.sw.seen) != 0 {
			t.Errorf("live %v: stored %+v, counted %v", live, got, b.sw.seen)
		}
	}
}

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
