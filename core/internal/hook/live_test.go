package hook

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/store"
)

// engineSwitch is the engine slice's live switch, on or off as a fixture sets
// it, recording what the hook gives it.
type engineSwitch struct {
	on       bool
	observed []liveswitch.Observation
	rules    []string
}

func (f *engineSwitch) Rebase(_ context.Context, slice, rules string) error {
	if slice == EngineSlice {
		f.rules = append(f.rules, rules)
	}
	return nil
}

func (f *engineSwitch) Observe(_ context.Context, slice string, o liveswitch.Observation) error {
	if slice == EngineSlice {
		f.observed = append(f.observed, o)
	}
	return nil
}

func (f *engineSwitch) Live(_ context.Context, slice, _ string) bool {
	return slice == EngineSlice && f.on
}

type liveFixture struct {
	h   *Hook
	s   *store.Store
	sw  *engineSwitch
	out *bytes.Buffer
}

// liveHook is a hook over a worker's row, deciding with decide, its engine
// switch as on says and its kill switch as thrown says.
func liveHook(t *testing.T, decide func(*call.Session, call.Call) engine.Decision, on, thrown bool) liveFixture {
	t.Helper()
	s := open(t)
	if err := s.PutSession(t.Context(), store.Session{ID: sid, Type: call.HeadlessWorker, Program: "alpha", Branch: "planwright/alpha/task-1"}); err != nil {
		t.Fatal(err)
	}
	sw := &engineSwitch{on: on}
	out := &bytes.Buffer{}
	h := &Hook{Store: s, Decide: decide, Out: out, Live: &Live{Switch: sw, Rules: "sha256:x",
		Thrown: func(context.Context) (bool, error) { return thrown, nil }}}
	return liveFixture{h, s, sw, out}
}

func bashCall(t *testing.T, command string) []byte {
	t.Helper()
	return payload(t, map[string]any{"session_id": sid, "tool_name": "Bash", "tool_use_id": "toolu_1", "tool_input": map[string]string{"command": command}})
}

type answer struct {
	Out struct {
		Event    string `json:"hookEventName"`
		Decision string `json:"permissionDecision"`
		Reason   string `json:"permissionDecisionReason"`
	} `json:"hookSpecificOutput"`
}

func answered(t *testing.T, b *bytes.Buffer) *answer {
	t.Helper()
	if b.Len() == 0 {
		return nil
	}
	var a answer
	if err := json.Unmarshal(b.Bytes(), &a); err != nil || strings.Count(b.String(), "\n") != 1 {
		t.Fatalf("the answer is not one JSON line: %q", b.String())
	}
	return &a
}

// REQ-D1.13, D-25: with the engine's live switch off no session's outcome
// changes, and every decision goes into the engine's shadow record, an allow
// of a floor act marked as a disagreement.
func TestWithTheEngineSwitchOffNoOutcomeChanges(t *testing.T) {
	allowAll := func(row *call.Session, c call.Call) engine.Decision {
		return engine.Decision{Outcome: engine.Allow, Tier: engine.TierParser, Digest: engine.Digest(row, c)}
	}
	for name, decide := range map[string]func(*call.Session, call.Call) engine.Decision{"the engine": floorOnly(), "an allow-all engine": allowAll} {
		f := liveHook(t, decide, false, false)
		for _, c := range []string{"gh pr merge 7 --squash", "git status"} {
			if err := f.h.PreToolUse(t.Context(), bashCall(t, c)); err != nil {
				t.Fatal(err)
			}
		}
		if f.out.Len() != 0 {
			t.Errorf("%s: the hook answered the harness with its switch off: %q", name, f.out.String())
		}
		if len(f.sw.observed) != 2 || f.sw.observed[0].SessionType != call.HeadlessWorker || len(f.sw.rules) == 0 {
			t.Errorf("%s: the shadow record holds %+v, rules %q", name, f.sw.observed, f.sw.rules)
		}
		wantDiffers := ""
		if name == "an allow-all engine" {
			wantDiffers = liveswitch.FloorDisagreement
		}
		if f.sw.observed[0].Differs != wantDiffers || f.sw.observed[1].Differs != "" {
			t.Errorf("%s: the merge was observed as %+v", name, f.sw.observed)
		}
	}
}

// REQ-H1.14: the engine decides through the floor, so an unread call it allows
// is a difference, never one left uncounted.
func TestAnUnreadCallTheEngineAllowsIsADifference(t *testing.T) {
	f := liveHook(t, func(row *call.Session, c call.Call) engine.Decision {
		return engine.Decision{Outcome: engine.Allow, Tier: engine.TierParser, Digest: engine.Digest(row, c)}
	}, false, false)
	if err := f.h.PreToolUse(t.Context(), bashCall(t, `"$TOOL" pr merge 12`)); err != nil {
		t.Fatal(err)
	}
	if len(f.sw.observed) != 1 || f.sw.observed[0].Differs != liveswitch.FloorDisagreement || f.sw.observed[0].Unread != nil {
		t.Errorf("the switch saw %+v, want a floor disagreement", f.sw.observed)
	}
}

// D-25: with the engine live the hook answers the harness with the engine's
// decision.
func TestALiveEngineAnswersTheHarness(t *testing.T) {
	for c, want := range map[string]string{"gh pr merge 7 --squash": "deny", "make deploy": "ask"} {
		f := liveHook(t, floorOnly(), true, false)
		if err := f.h.PreToolUse(t.Context(), bashCall(t, c)); err != nil {
			t.Fatal(err)
		}
		a := answered(t, f.out)
		if a == nil || a.Out.Event != "PreToolUse" || a.Out.Decision != want {
			t.Errorf("%s: answered %q", c, f.out.String())
		}
		if want == "deny" && strings.ContainsAny(a.Out.Reason, "\"\\\n") {
			t.Errorf("%s: the reason holds a character the hook entry drops: %q", c, a.Out.Reason)
		}
	}
	f := liveHook(t, engine.New(engine.FloorTier(floor.New()), engine.ParserTier(nil, floor.New())).Decide, true, false)
	if err := f.h.PreToolUse(t.Context(), bashCall(t, "git status")); err != nil {
		t.Fatal(err)
	}
	if a := answered(t, f.out); a == nil || a.Out.Decision != "ask" {
		t.Errorf("a call no class allows: %q", f.out.String())
	}
}

// answeredFirst is a live engine switch that notes a write to the shadow
// record made before the harness had its answer.
type answeredFirst struct {
	engineSwitch
	out   *bytes.Buffer
	early bool
}

func (f *answeredFirst) Rebase(ctx context.Context, slice, rules string) error {
	f.early = f.early || f.out.Len() == 0
	return f.engineSwitch.Rebase(ctx, slice, rules)
}

func (f *answeredFirst) Observe(ctx context.Context, slice string, o liveswitch.Observation) error {
	f.early = f.early || f.out.Len() == 0
	return f.engineSwitch.Observe(ctx, slice, o)
}

// D-25: a live engine's answer is written before the shadow record and the
// log are, so a log write that outlives the call's bound cannot cost it.
func TestALiveEngineAnswersBeforeItWrites(t *testing.T) {
	ctx, spend := context.WithCancel(context.Background())
	defer spend()
	out := &bytes.Buffer{}
	armed, logEarly := false, false
	s, err := store.Open(context.Background(), store.Options{
		Dir: t.TempDir() + "/core", BusyTimeout: 100 * time.Millisecond, Snapshots: 1,
		Clock: spendingClock{Clock: clock.NewFake(epoch), armed: &armed, spend: func() {
			logEarly = logEarly || out.Len() == 0
			spend()
		}},
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	if err := s.PutSession(t.Context(), store.Session{ID: sid, Type: call.HeadlessWorker, Program: "alpha", Branch: "planwright/alpha/task-1"}); err != nil {
		t.Fatal(err)
	}
	sw := &answeredFirst{on: true, out: out}
	h := &Hook{Store: s, Decide: floorOnly(), Out: out, Live: &Live{Switch: sw, Rules: "sha256:x",
		Thrown: func(context.Context) (bool, error) { return false, nil }}}
	armed = true
	err = h.PreToolUse(ctx, bashCall(t, "gh pr merge 7 --squash"))
	if a := answered(t, out); a == nil || a.Out.Decision != string(engine.Deny) {
		t.Errorf("the answer was lost to a late log write: %q", out)
	}
	if !errors.Is(err, context.Canceled) {
		t.Errorf("the failed log write was not reported: %v", err)
	}
	if logEarly {
		t.Error("the log write started before the answer was out")
	}
	if sw.early || len(sw.observed) != 1 {
		t.Errorf("the shadow record took %d inputs, one before the answer: %v", len(sw.observed), sw.early)
	}
}

// A live engine answers the harness once, and the sandbox profile still logs
// and counts its would-be decision for the same call.
func TestALiveEngineKeepsTheProfilesShadow(t *testing.T) {
	p := newProfiled(t, call.HeadlessWorker)
	sw := &engineSwitch{on: true}
	p.Live = &Live{Switch: sw, Rules: "sha256:x", Thrown: func(context.Context) (bool, error) { return false, nil }}
	p.run(t, call.HeadlessWorker, "Bash", map[string]any{"command": "gh pr merge 7 --squash"})
	if a := answered(t, p.out); a == nil || a.Out.Decision != string(engine.Deny) {
		t.Errorf("the live engine answered %q", p.out.String())
	}
	if es := logged(t, p.Store); len(es) != 2 || es[0].Event != EventPreToolUse || es[1].Event != EventSandbox {
		t.Errorf("logged %+v, want the engine's entry, then the profile's", es)
	}
	if len(sw.observed) != 1 || len(p.sw.seen) != 1 {
		t.Errorf("the engine's window took %d inputs and the profile's %d, want 1 each", len(sw.observed), len(p.sw.seen))
	}
}

// REQ-H1.3: with the kill switch thrown the engine stays in shadow whatever
// its switch says, and the floor still denies in the log.
func TestAThrownKillSwitchLeavesTheEngineInShadow(t *testing.T) {
	f := liveHook(t, floorOnly(), true, true)
	if err := f.h.PreToolUse(t.Context(), bashCall(t, "gh pr merge 7 --squash")); err != nil {
		t.Fatal(err)
	}
	if f.out.Len() != 0 {
		t.Errorf("the engine answered with the kill switch thrown: %q", f.out.String())
	}
	if es := logged(t, f.s); len(es) != 1 || es[0].Outcome != string(engine.Deny) || es[0].Tier != string(engine.TierFloor) {
		t.Errorf("the floor's decision: %+v", es)
	}
}

// REQ-D1.13, REQ-H1.3: a shell guard's decision is logged beside the
// engine's; it blocks nothing while the engine is live, and blocks again
// once the kill switch is thrown.
func TestShellGuardsLogBesideTheLiveEngine(t *testing.T) {
	refusal := GuardAnswer{Exit: 2, Stderr: []byte("ready-guard: a ready flip needs the operator")}
	for name, c := range map[string]struct {
		on, thrown bool
		blocks     bool
	}{
		"the engine live":        {true, false, false},
		"the engine in shadow":   {false, false, true},
		"the kill switch thrown": {true, true, true},
	} {
		f := liveHook(t, floorOnly(), c.on, c.thrown)
		got, err := f.h.Guard(t.Context(), bashCall(t, "gh pr ready 7"), "ready-guard", refusal)
		if err != nil {
			t.Fatal(err)
		}
		if blocks := got.Exit == 2; blocks != c.blocks || (!blocks && (len(got.Stderr) > 0 || len(got.Stdout) > 0)) {
			t.Errorf("%s: the guard's answer passed on is %+v", name, got)
		}
		es := logged(t, f.s)
		if len(es) != 1 || es[0].Tier != TierShellGuard || es[0].Class != "ready-guard" || es[0].Outcome != string(engine.Deny) ||
			!strings.HasPrefix(es[0].Digest, "sha256:") || es[0].Session != sid {
			t.Errorf("%s: the guard's entry: %+v", name, es)
		}
	}
}

// REQ-H1.14: a guard's logged refusal names the floor acts its call holds or
// may hold, by the call's session and tool-use id, so a shadow window can tell
// a refusal on a floor ground from any other. An answer that refuses nothing
// stops nothing, so it names none.
func TestAGuardsRefusalNamesTheFloorActsItStopped(t *testing.T) {
	refused := GuardAnswer{Exit: 2, Stderr: []byte("refused")}
	denied := GuardAnswer{Stdout: []byte(`{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny"}}`)}
	asked := GuardAnswer{Stdout: []byte(`{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask"}}`)}
	for name, c := range map[string]struct {
		command string
		answer  GuardAnswer
		want    string
	}{
		"a floor act refused":          {"gh pr merge 7 --squash", refused, "merge"},
		"a floor act denied in JSON":   {"gh pr merge 7 --squash", denied, "merge"},
		"a floor act asked about":      {"gh pr merge 7 --squash", asked, ""},
		"a floor act passed":           {"gh pr merge 7 --squash", GuardAnswer{}, ""},
		"a refusal on no floor ground": {"git status", refused, ""},
		"an unread call refused":       {`"$TOOL" status`, refused, held(floor.New().Classify(nil, call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":"\"$TOOL\" status"}`)}))},
	} {
		f := liveHook(t, floorOnly(), false, false)
		got, err := f.h.Guard(t.Context(), bashCall(t, c.command), "a-guard", c.answer)
		if err != nil {
			t.Fatal(err)
		}
		if got.Exit != c.answer.Exit || !bytes.Equal(got.Stdout, c.answer.Stdout) || !bytes.Equal(got.Stderr, c.answer.Stderr) {
			t.Errorf("%s: the guard's answer was changed to %+v", name, got)
		}
		es := logged(t, f.s)
		if len(es) != 1 || es[0].Floor != c.want || es[0].Session != sid || es[0].ToolUse != "toolu_1" {
			t.Errorf("%s: logged %+v, want the floor acts %q", name, es, c.want)
		}
	}
}

// A credential in a guard's output is redacted before the reason is cut to
// its bound, so a token the cut straddles is never logged in part.
func TestAGuardsTokenIsRedactedBeforeTheCut(t *testing.T) {
	f := liveHook(t, floorOnly(), false, false)
	token := "ghp_" + strings.Repeat("A", 36)
	out := strings.Repeat("x", maxReason-10) + " " + token
	if _, err := f.h.Guard(t.Context(), bashCall(t, "git status"), "a-guard", GuardAnswer{Exit: 2, Stderr: []byte(out)}); err != nil {
		t.Fatal(err)
	}
	es := logged(t, f.s)
	if len(es) != 1 || strings.Contains(es[0].Reason, "ghp_") || len(es[0].Reason) > maxReason+len("…") {
		t.Errorf("the guard's logged reason ends %q", es[0].Reason[max(0, len(es[0].Reason)-40):])
	}
}

// A token a logged reason's cut straddles is redacted whole in the entries
// the hook writes beside the engine's.
func TestATokenIsRedactedBeforeEachEntryIsCut(t *testing.T) {
	token := "ghp_" + strings.Repeat("A", 36)
	unread := newAsked(t, nil, question.Rules{}, false)
	unread.Questions.Rules = func(context.Context) (question.Rules, error) {
		const lead = "the question check cannot read its rules: "
		return question.Rules{}, errors.New(strings.Repeat("x", maxReason-len(lead)-10) + " " + token)
	}
	if err := unread.PreToolUse(t.Context(), questionCall(t, goodQuestion)); err == nil {
		t.Fatal("the unreadable rules were not reported")
	}
	p := newProfiled(t, call.HeadlessWorker)
	s := layout(sandbox.Worker, "")
	short := sandbox.Judge(s, call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":"echo x > /etc/a"}`), Paths: map[string]string{"/etc/a": "/etc/a"}})
	at := strings.Index(short.Reason, "/etc/a")
	if at < 0 {
		t.Fatalf("the profile's reason names no refused write: %q", short.Reason)
	}
	p.run(t, call.HeadlessWorker, "Bash", map[string]any{"command": "echo x > /etc/" + strings.Repeat("x", maxReason-at-len("/etc/")-11) + "/" + token})
	for name, es := range map[string][]store.DecisionEntry{"question": questionEntries(t, unread.Store), "profile": profileEntries(t, p.Store)} {
		if len(es) != 1 || len(es[0].Reason) < maxReason-20 {
			t.Fatalf("%s: the entry does not reach the cut: %d entries", name, len(es))
		}
		if strings.Contains(es[0].Reason, "ghp_") {
			t.Errorf("%s: the logged reason ends %q", name, es[0].Reason[len(es[0].Reason)-40:])
		}
	}
}

// A token opening a guard's standard output is redacted though its standard
// error ends with no newline.
func TestAGuardsTwoOutputsAreRedactedApart(t *testing.T) {
	f := liveHook(t, floorOnly(), false, false)
	token := "ghp_" + strings.Repeat("A", 36)
	if _, err := f.h.Guard(t.Context(), bashCall(t, "git status"), "a-guard", GuardAnswer{Exit: 2, Stderr: []byte("refused"), Stdout: []byte(token)}); err != nil {
		t.Fatal(err)
	}
	if es := logged(t, f.s); len(es) != 1 || strings.Contains(es[0].Reason, "ghp_") || !strings.Contains(es[0].Reason, "refused") {
		t.Errorf("the guard's entry: %+v", es)
	}
}

// spendingSwitch is a slice's switch whose first write spends the call's time,
// as one waiting on a busy store does.
type spendingSwitch struct {
	engineSwitch
	spend func()
}

func (f *spendingSwitch) Rebase(ctx context.Context, slice, rules string) error {
	f.spend()
	return f.engineSwitch.Rebase(ctx, slice, rules)
}

// The decision is logged before the engine's shadow record is written, so a
// shadow write that uses up the call's time cannot cost the log its entry.
func TestTheDecisionIsLoggedBeforeTheShadowRecord(t *testing.T) {
	for name, in := range map[string][]byte{"a shell call": bashCall(t, "make deploy"), "a question": questionCall(t, goodQuestion)} {
		a := newAsked(t, map[string]string{"PLANWRIGHT_SESSION_BACKEND": "stream-json", "PLANWRIGHT_WORKER_HANDLE": "w-1"}, rulesOf(t, allRules...), false)
		ctx, spend := context.WithCancel(t.Context())
		a.Live = &Live{Switch: &spendingSwitch{spend: spend}, Rules: "sha256:x",
			Thrown: func(context.Context) (bool, error) { return false, nil }}
		err := a.PreToolUse(ctx, in)
		if ctx.Err() == nil {
			t.Fatalf("%s: the shadow record was never written: %v", name, err)
		}
		es := logged(t, a.Store)
		if len(es) == 0 || es[0].Event != EventPreToolUse {
			t.Errorf("%s: the log lost the decision: %+v, %v", name, es, err)
		}
		if name == "a question" && len(questionEntries(t, a.Store)) != 1 {
			t.Errorf("%s: the log lost the question check's entry: %v", name, err)
		}
	}
}

// An engine its switch was not turned for, or one the hook could not tell,
// answers no call whatever the switch says, and a guard beside it holds. The
// failed read is reported.
func TestAnEngineItsSwitchWasNotTurnedForIsNotLive(t *testing.T) {
	unread := errors.New("unread")
	for name, c := range map[string]struct {
		current bool
		err     error
	}{"another engine": {false, nil}, "a failed read": {true, unread}} {
		f := liveHook(t, floorOnly(), true, false)
		f.h.Live.Current = func(_ context.Context, rules string) (bool, error) {
			if rules != f.h.Live.Rules {
				t.Errorf("%s: asked about rules %q", name, rules)
			}
			return c.current, c.err
		}
		if err := f.h.PreToolUse(t.Context(), bashCall(t, "make deploy")); !errors.Is(err, c.err) {
			t.Errorf("%s: the hook returned %v, want %v", name, err, c.err)
		}
		if f.out.Len() != 0 {
			t.Errorf("%s: the engine answered %q", name, f.out)
		}
		got, err := f.h.Guard(t.Context(), bashCall(t, "make deploy"), "a-guard", GuardAnswer{Exit: 2})
		if !errors.Is(err, c.err) || got.Exit != 2 {
			t.Errorf("%s: the guard passed on %+v, %v", name, got, err)
		}
	}
}

// An engine whose policy is not known answers no call and feeds no shadow
// record, whatever its switch says, and a guard beside it holds.
func TestAnEngineOfNoKnownPolicyIsNotLive(t *testing.T) {
	f := liveHook(t, floorOnly(), true, false)
	f.h.Live.Rules = ""
	f.h.Live.Current = func(context.Context, string) (bool, error) { return true, nil }
	if err := f.h.PreToolUse(t.Context(), bashCall(t, "make deploy")); err != nil {
		t.Fatal(err)
	}
	got, err := f.h.Guard(t.Context(), bashCall(t, "make deploy"), "a-guard", GuardAnswer{Exit: 2})
	if err != nil || got.Exit != 2 {
		t.Errorf("the guard passed on %+v, %v", got, err)
	}
	if f.out.Len() != 0 || len(f.sw.rules) != 0 || len(f.sw.observed) != 0 {
		t.Errorf("answered %q, rebased on %q, observed %+v", f.out, f.sw.rules, f.sw.observed)
	}
}
