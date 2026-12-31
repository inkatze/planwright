package hook

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/mustallow"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/store"
)

// rulesOf is the check applying the given rules, as the block would name it.
func rulesOf(t *testing.T, ids ...string) question.Rules {
	t.Helper()
	var lines []string
	for _, id := range ids {
		lines = append(lines, strings.Join([]string{"rule", id, "Selectors with recommendations", "test", question.CodeHome, "f", "c"}, "\t"))
	}
	r, err := question.FromEntries(strings.Join(lines, "\n"))
	if err != nil {
		t.Fatal(err)
	}
	return r
}

var allRules = []string{question.NoIdentifiers, question.NoSectionTags, question.OneAsk, question.OptionConsequence}

// fakeSwitch records what the hook tells the live switch.
type fakeSwitch struct {
	live      bool
	rebaseErr error
	rules     []string
	seen      []liveswitch.Observation
}

func (f *fakeSwitch) Rebase(_ context.Context, slice, rules string) error {
	if slice != question.Slice {
		return errors.New("wrong slice")
	}
	if f.rebaseErr != nil {
		return f.rebaseErr
	}
	f.rules = append(f.rules, rules)
	return nil
}

func (f *fakeSwitch) Observe(_ context.Context, slice string, o liveswitch.Observation) error {
	if slice != question.Slice {
		return errors.New("wrong slice")
	}
	f.seen = append(f.seen, o)
	return nil
}

// Live reads off once the call's context is done, as the real switch does
// when it cannot read the store.
func (f *fakeSwitch) Live(ctx context.Context, _, _ string) bool { return f.live && ctx.Err() == nil }

// questionCall is a question call whose options conform, asking q.
func questionCall(t *testing.T, q string) []byte {
	t.Helper()
	return payload(t, map[string]any{
		"session_id": sid, "hook_event_name": "PreToolUse", "tool_name": question.Tool, "tool_use_id": "toolu_q",
		"tool_input": map[string]any{"questions": []any{map[string]any{
			"question": q, "header": "Pick", "multiSelect": false,
			"options": []any{
				map[string]any{"label": "Keep the order", "description": "Nothing moves; it does not shorten the wait."},
				map[string]any{"label": "Run it first", "description": "The release starts sooner, but only when the runner is free."},
			},
		}}},
	})
}

const goodQuestion = "Which job should run first tonight?"

func questionEntries(t *testing.T, s *store.Store) []store.DecisionEntry {
	t.Helper()
	var out []store.DecisionEntry
	for _, e := range logged(t, s) {
		if e.Event == EventQuestion {
			out = append(out, e)
		}
	}
	return out
}

type asked struct {
	*Hook
	sw  *fakeSwitch
	out *bytes.Buffer
}

func newAsked(t *testing.T, vars map[string]string, rules question.Rules, mustAllow bool) asked {
	t.Helper()
	sw := &fakeSwitch{}
	out := &bytes.Buffer{}
	h := &Hook{Store: open(t), Decide: floorOnly(), Getenv: env(vars), Out: out, Questions: &Questions{
		Rules:     func(context.Context) (question.Rules, error) { return rules, nil },
		Switch:    sw,
		MustAllow: func(call.Call) bool { return mustAllow },
	}}
	return asked{h, sw, out}
}

// REQ-E1.11: with the live switch off, a failing question is logged with its
// reasons and not held: the hook answers the harness nothing.
func TestAFailingQuestionInShadowIsLoggedNotHeld(t *testing.T) {
	a := newAsked(t, nil, rulesOf(t, allRules...), false)
	in := questionCall(t, "Does REQ-E1.11 hold? Or not?")
	if err := a.PreToolUse(context.Background(), in); err != nil {
		t.Fatal(err)
	}
	if a.out.Len() != 0 {
		t.Errorf("a question was held with the switch off: %s", a.out)
	}
	es := questionEntries(t, a.Store)
	if len(es) != 1 {
		t.Fatalf("logged %d question entries, want 1", len(es))
	}
	e := es[0]
	if e.Outcome != "deny" || e.Tier != TierQuestion || e.Class != question.Slice || e.ToolUse != "toolu_q" ||
		!strings.Contains(e.Reason, question.NoIdentifiers) || !strings.Contains(e.Reason, question.OneAsk) {
		t.Errorf("the question logged %+v", e)
	}
	if len(logged(t, a.Store)) != 2 {
		t.Error("the engine's own entry for the call is not beside the question's")
	}
	if len(a.sw.seen) != 1 || a.sw.seen[0].Differs != "" || len(a.sw.rules) != 1 || a.sw.rules[0] != rulesOf(t, allRules...).Digest {
		t.Errorf("the switch saw %+v under rules %q", a.sw.seen, a.sw.rules)
	}
}

// REQ-E1.11: once live, a failing question is returned to its session with
// the reason, and a conforming one passes untouched.
func TestALiveCheckReturnsAFailingQuestion(t *testing.T) {
	a := newAsked(t, nil, rulesOf(t, allRules...), false)
	a.sw.live = true
	if err := a.PreToolUse(context.Background(), questionCall(t, "[Risks] "+goodQuestion)); err != nil {
		t.Fatal(err)
	}
	var got struct {
		Out struct {
			Event    string `json:"hookEventName"`
			Decision string `json:"permissionDecision"`
			Reason   string `json:"permissionDecisionReason"`
		} `json:"hookSpecificOutput"`
	}
	if err := json.Unmarshal(a.out.Bytes(), &got); err != nil {
		t.Fatalf("the answer %q is not one JSON object: %v", a.out, err)
	}
	if got.Out.Event != "PreToolUse" || got.Out.Decision != "deny" || !strings.Contains(got.Out.Reason, question.NoSectionTags) ||
		!strings.Contains(got.Out.Reason, "[Risks]") || !strings.Contains(got.Out.Reason, "rewrite") {
		t.Errorf("the answer %+v does not return the question with its reason", got.Out)
	}
	a.out.Reset()
	if err := a.PreToolUse(context.Background(), questionCall(t, goodQuestion)); err != nil {
		t.Fatal(err)
	}
	if a.out.Len() != 0 {
		t.Errorf("a conforming question was held: %s", a.out)
	}
	if es := questionEntries(t, a.Store); len(es) != 2 || es[1].Outcome != "allow" || es[1].Reason != "" {
		t.Errorf("the conforming question logged %+v", es)
	}
}

// REQ-E1.11: a question a launched session asks, which mission control
// relays to the operator, is checked like a selector question.
func TestARelayedQuestionIsCheckedLikeASelector(t *testing.T) {
	for _, typ := range []string{call.HeadlessWorker, call.TmuxSession, call.MissionControl} {
		t.Run(typ, func(t *testing.T) {
			vars := map[string]string{"PLANWRIGHT_FLEET_STATE_DIR": t.TempDir()}
			maps.Copy(vars, profiles[typ].env)
			if typ == call.MissionControl {
				// Mission control is marked by its fleet mark; the profile's
				// environment alone reads as a headless worker.
				s := open(t)
				if err := s.PutSession(context.Background(), store.Session{ID: sid, Type: call.MissionControl, Program: "planwright"}); err != nil {
					t.Fatal(err)
				}
				a := newAsked(t, vars, rulesOf(t, allRules...), false)
				a.Store = s
				a.sw.live = true
				check(t, a, typ)
				return
			}
			a := newAsked(t, vars, rulesOf(t, allRules...), false)
			a.sw.live = true
			check(t, a, typ)
		})
	}
}

func check(t *testing.T, a asked, typ string) {
	t.Helper()
	if err := a.PreToolUse(context.Background(), questionCall(t, "Is D-33 settled?")); err != nil {
		t.Fatal(err)
	}
	es := questionEntries(t, a.Store)
	if len(es) != 1 || es[0].Kind != typ || es[0].Outcome != "deny" {
		t.Errorf("the %s question logged %+v", typ, es)
	}
	if !strings.Contains(a.out.String(), "deny") {
		t.Errorf("the %s question was not returned", typ)
	}
	if len(a.sw.seen) != 1 || a.sw.seen[0].SessionType != typ {
		t.Errorf("the switch saw %+v", a.sw.seen)
	}
}

// A refused question the must-allow set holds is the window's one unclean
// result.
func TestARefusedMustAllowQuestionIsUnclean(t *testing.T) {
	a := newAsked(t, nil, rulesOf(t, allRules...), true)
	if err := a.PreToolUse(context.Background(), questionCall(t, "Is D-33 settled?")); err != nil {
		t.Fatal(err)
	}
	if len(a.sw.seen) != 1 || a.sw.seen[0].Differs != liveswitch.MustAllowRefusal {
		t.Errorf("the switch saw %+v, want a must-allow refusal", a.sw.seen)
	}
	b := newAsked(t, nil, rulesOf(t, allRules...), true)
	if err := b.PreToolUse(context.Background(), questionCall(t, goodQuestion)); err != nil {
		t.Fatal(err)
	}
	if len(b.sw.seen) != 1 || b.sw.seen[0].Differs != "" {
		t.Errorf("a passing question the set holds was unclean: %+v", b.sw.seen)
	}
}

// REQ-H1.14: over the real switch, one refused question the must-allow set
// holds leaves the trial unclean, and the turn at its close says on what.
func TestAMustAllowRefusalSpoilsTheTrial(t *testing.T) {
	clk := clock.NewFake(epoch)
	dir := t.TempDir() + "/core"
	copyStore(t, dir, 1)
	s, err := store.Open(context.Background(), store.Options{Dir: dir, BusyTimeout: 100 * time.Millisecond, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	rules := rulesOf(t, allRules...)
	m := mechanism(t, s, func() question.Rules { return rules })
	h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(nil), Out: &bytes.Buffer{}, Questions: &Questions{
		Rules:     func(context.Context) (question.Rules, error) { return rules, nil },
		Switch:    m,
		MustAllow: func(call.Call) bool { return true },
	}}
	for _, q := range []string{goodQuestion, "Is D-33 settled?", goodQuestion} {
		if err := h.PreToolUse(context.Background(), questionCall(t, q)); err != nil {
			t.Fatal(err)
		}
	}
	clk.Advance(72 * time.Hour)
	out, err := m.Evaluate(context.Background(), question.Slice)
	if err != nil {
		t.Fatal(err)
	}
	if len(out.Flips) != 0 || len(out.Waiting) != 1 || !strings.Contains(out.Waiting[0].Why, "unclean (an input differed on "+liveswitch.MustAllowRefusal) {
		t.Errorf("the turn gave %+v, want the switch off and what spoiled the trial", out)
	}
	if m.Live(context.Background(), question.Slice, "") {
		t.Error("an unclean trial went live")
	}
}

// refusedCases names each question of the must-allow set the check returns.
func refusedCases(r question.Rules, cases []mustallow.Case) []string {
	var refused []string
	for _, c := range cases {
		if c.Call.Tool == question.Tool && r.Check(c.Call.Input).Refused() {
			refused = append(refused, c.ID)
		}
	}
	return refused
}

// REQ-H1.6: the check, on the shipped rules, returns no question the shipped
// must-allow set holds, and one it would return is named. The set may hold
// none: the two questions added here show that the check reads them.
func TestTheCheckReturnsNoMustAllowQuestion(t *testing.T) {
	_, here, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("cannot locate this test file")
	}
	rules, err := question.Load(context.Background(), filepath.Join(filepath.Dir(here), "..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	cases, _, err := mustallow.Load()
	if err != nil {
		t.Fatal(err)
	}
	if refused := refusedCases(rules, cases); len(refused) > 0 {
		t.Errorf("the check returns the must-allow questions %v", refused)
	}
	added := []mustallow.Case{
		{ID: "q-passes", Call: call.Call{Tool: question.Tool, Input: json.RawMessage(`{"questions":[{"question":"Which job first?","options":[{"label":"Keep","description":"Nothing moves."}]}]}`)}},
		{ID: "q-returned", Call: call.Call{Tool: question.Tool, Input: json.RawMessage(`{"questions":[{"question":"Is D-33 settled?","options":[{"label":"Keep","description":"Nothing moves."}]}]}`)}},
	}
	if refused := refusedCases(rules, append(cases, added...)); !slices.Equal(refused, []string{"q-returned"}) {
		t.Errorf("the set with one question the check returns gave %v", refused)
	}
}

// Four questions of four options, none with a limit stated, still give one
// answer that names every option and holds the words whole.
func TestTheLargestCallsReasonsFitTheAnswer(t *testing.T) {
	a := newAsked(t, nil, rulesOf(t, allRules...), false)
	a.sw.live = true
	var options []map[string]any
	var questions []any
	for range 4 {
		options = append(options, map[string]any{"label": "Move", "description": "It moves."})
	}
	for range 4 {
		questions = append(questions, map[string]any{"question": goodQuestion, "options": options})
	}
	answer := func() string {
		in := payload(t, map[string]any{"session_id": sid, "tool_name": question.Tool, "tool_input": map[string]any{"questions": questions}})
		a.out.Reset()
		if err := a.PreToolUse(context.Background(), in); err != nil {
			t.Fatal(err)
		}
		return a.out.String()
	}
	out := answer()
	if n := strings.Count(out, "option 1, option 2, option 3, option 4; "); n != 4 || strings.Count(out, "or a contraction in n't") != 1 {
		t.Errorf("the answer names the options of %d questions: %q", n, out)
	}
	if !strings.Contains(out, "question 4: ") || !strings.Contains(out, "say it with one of the words listed above") {
		t.Errorf("the last question's reason is cut: %q", out)
	}
	// With more reasons than the answer holds, its end is cut and the words stay.
	for _, o := range options {
		o["label"] = strings.Repeat("D-33 ", 20)
	}
	if out := answer(); strings.Contains(out, "question 4: ") || !strings.Contains(out, "or a contraction in n't") {
		t.Errorf("the cut answer lost the words, or was not cut: %q", out)
	}
}

// Only a question is checked.
func TestOtherToolsAreNotQuestions(t *testing.T) {
	a := newAsked(t, nil, rulesOf(t, allRules...), false)
	a.sw.live = true
	in := payload(t, map[string]any{"session_id": sid, "tool_name": "Bash", "tool_input": map[string]any{"command": "echo 'Is D-33 settled? Or not?'"}})
	if err := a.PreToolUse(context.Background(), in); err != nil {
		t.Fatal(err)
	}
	if len(questionEntries(t, a.Store)) != 0 || a.out.Len() != 0 || len(a.sw.seen) != 0 {
		t.Error("a shell call was checked as a question")
	}
}

// A check that cannot read its rules logs why and, while live, returns the
// question rather than show it unchecked; in shadow it holds nothing.
func TestUnreadableRules(t *testing.T) {
	for _, live := range []bool{false, true} {
		a := newAsked(t, nil, question.Rules{}, false)
		a.Questions.Rules = func(context.Context) (question.Rules, error) { return question.Rules{}, errors.New("no rule file") }
		a.sw.live = live
		err := a.PreToolUse(context.Background(), questionCall(t, goodQuestion))
		if err == nil || !strings.Contains(err.Error(), "no rule file") {
			t.Errorf("live=%v: the error %v does not name the unreadable rules", live, err)
		}
		es := questionEntries(t, a.Store)
		if len(es) != 1 || es[0].Outcome != "ask" || !strings.Contains(es[0].Reason, "cannot read its rules") {
			t.Errorf("live=%v: logged %+v", live, es)
		}
		if held := a.out.Len() != 0; held != live {
			t.Errorf("live=%v: held=%v", live, held)
		}
		if len(a.sw.rules) != 0 || len(a.sw.seen) != 0 {
			t.Errorf("live=%v: an unread check was recorded on the switch", live)
		}
	}
}

// A live check whose version the switch did not record holds nothing on what
// it read, and observes nothing.
func TestAnUnrecordedVersionHoldsNothing(t *testing.T) {
	a := newAsked(t, nil, rulesOf(t, allRules...), false)
	a.sw.live = true
	a.sw.rebaseErr = errors.New("store busy")
	err := a.PreToolUse(context.Background(), questionCall(t, "Is D-33 settled?"))
	if err == nil || !strings.Contains(err.Error(), "store busy") {
		t.Errorf("the error %v does not name the unrecorded version", err)
	}
	if a.out.Len() != 0 {
		t.Errorf("a question was held on a version the switch never recorded: %s", a.out)
	}
	if len(a.sw.seen) != 0 {
		t.Errorf("the switch observed %+v under an unrecorded version", a.sw.seen)
	}
}

// mechanism is the live switch as the executable registers the check.
func mechanism(t *testing.T, s *store.Store, rules func() question.Rules) *liveswitch.Mechanism {
	t.Helper()
	m, err := liveswitch.New(s, liveswitch.Options{
		Slices:      []liveswitch.Slice{{Name: question.Slice, GoLive: question.GoLive, Kind: liveswitch.NoPath, Code: question.Code}},
		Window:      func(context.Context, string) (time.Duration, error) { return 72 * time.Hour, nil },
		EarlyGoLive: func(context.Context) (string, error) { return liveswitch.EarlyOff, nil },
		MustAllow:   func() (string, error) { return "", nil },
		Rules:       func(context.Context, string, string) (string, error) { return rules().Digest, nil },
	})
	if err != nil {
		t.Fatal(err)
	}
	return m
}

// REQ-E1.11, REQ-H1.5: over the real switch, a question is held only once the
// core turned the switch on after a clean window, and a change to the rule
// block changes the verdict and returns the check to shadow.
func TestTheRealSwitchAndAChangedBlock(t *testing.T) {
	clk := clock.NewFake(epoch)
	dir := t.TempDir() + "/core"
	copyStore(t, dir, 1)
	s, err := store.Open(context.Background(), store.Options{Dir: dir, BusyTimeout: 100 * time.Millisecond, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	rules := rulesOf(t, allRules...)
	m := mechanism(t, s, func() question.Rules { return rules })
	out := &bytes.Buffer{}
	h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(nil), Out: out, Questions: &Questions{
		Rules:  func(context.Context) (question.Rules, error) { return rules, nil },
		Switch: m,
	}}
	twoAsks := questionCall(t, "Should the slow job run first? Or should it wait?")
	run := func() {
		t.Helper()
		out.Reset()
		if err := h.PreToolUse(context.Background(), twoAsks); err != nil {
			t.Fatal(err)
		}
	}
	run()
	clk.Advance(72*time.Hour - time.Second)
	if _, err := m.Evaluate(context.Background(), question.Slice); err != nil {
		t.Fatal(err)
	}
	run()
	if out.Len() != 0 {
		t.Fatal("a question was held before the window closed")
	}
	clk.Advance(time.Second)
	if _, err := m.Evaluate(context.Background(), question.Slice); err != nil {
		t.Fatal(err)
	}
	run()
	if !strings.Contains(out.String(), question.OneAsk) {
		t.Fatalf("the live check did not return two asks: %q", out)
	}
	rules = rulesOf(t, question.NoIdentifiers, question.NoSectionTags, question.OptionConsequence)
	run()
	if out.Len() != 0 {
		t.Errorf("two asks were held after the block dropped the rule: %q", out)
	}
	if m.Live(context.Background(), question.Slice, "") {
		t.Error("a changed check stayed live")
	}
	es, err := s.Decisions(context.Background(), epoch, clk.Now().Add(time.Second))
	if err != nil {
		t.Fatal(err)
	}
	if last := es[len(es)-1]; last.Event != EventQuestion || last.Outcome != "allow" {
		t.Errorf("the changed check's verdict logged %+v", last)
	}
}

// spendingClock, once armed, spends the call's bound the first time the
// store reads it, which in a hook call is as its first decision-log write
// starts.
type spendingClock struct {
	clock.Clock
	armed *bool
	spend context.CancelFunc
}

func (c spendingClock) Now() time.Time {
	if *c.armed {
		c.spend()
	}
	return c.Clock.Now()
}

// REQ-E1.11: a live check's return is written before anything is logged, so
// a decision-log write that outlives the call's bound cannot cost it; the
// failed writes are still reported.
func TestALogWritePastTheBoundKeepsTheReturn(t *testing.T) {
	ctx, spend := context.WithCancel(context.Background())
	defer spend()
	armed := false
	dir := t.TempDir() + "/core"
	copyStore(t, dir, 1)
	s, err := store.Open(context.Background(), store.Options{
		Dir: dir, BusyTimeout: 100 * time.Millisecond, Snapshots: 1,
		Clock: spendingClock{Clock: clock.NewFake(epoch), armed: &armed, spend: spend},
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	sw := &fakeSwitch{live: true}
	out := &bytes.Buffer{}
	rules := rulesOf(t, allRules...)
	h := &Hook{Store: s, Decide: floorOnly(), Getenv: env(nil), Out: out, Questions: &Questions{
		Rules:  func(context.Context) (question.Rules, error) { return rules, nil },
		Switch: sw,
	}}
	armed = true
	err = h.PreToolUse(ctx, questionCall(t, "Should the slow job run first? Or should it wait?"))
	if !strings.Contains(out.String(), question.OneAsk) {
		t.Errorf("the return was lost to a late log write: %q", out)
	}
	if !errors.Is(err, context.Canceled) {
		t.Errorf("the failed log write was not reported: %v", err)
	}
}

// A block naming a rule this build cannot judge keeps the check in shadow:
// the known rules are judged and logged with the unknown one named, nothing
// is held though the switch reads live, and nothing feeds the window.
func TestAnUnknownRuleKeepsTheCheckInShadow(t *testing.T) {
	line := func(id string) string {
		return strings.Join([]string{"rule", id, "Selectors with recommendations", "test", question.CodeHome, "f", "c"}, "\t")
	}
	r, err := question.FromEntries(line(question.OneAsk) + "\n" + line("selector-from-the-future"))
	if err != nil {
		t.Fatal(err)
	}
	a := newAsked(t, nil, r, false)
	a.sw.live = true
	if err := a.PreToolUse(context.Background(), questionCall(t, "Should the slow job run first? Or should it wait?")); err != nil {
		t.Fatal(err)
	}
	if a.out.Len() != 0 {
		t.Errorf("a check with an unknown rule held a question: %s", a.out)
	}
	if len(a.sw.rules) != 1 || len(a.sw.seen) != 0 {
		t.Errorf("rebased on %q, observations %+v; want the check rebased and nothing observed", a.sw.rules, a.sw.seen)
	}
	es := questionEntries(t, a.Store)
	if len(es) != 1 || es[0].Outcome != "deny" || !strings.Contains(es[0].Reason, "selector-from-the-future") ||
		!strings.Contains(es[0].Reason, question.OneAsk) {
		t.Errorf("logged %+v; want the known rule's refusal and the unknown rule named", es)
	}
}

// The returned reason's JSON string holds no quote and no backslash, whatever
// the question carried, so the shadow-hook entry can tell it from a line that
// adds keys.
func TestTheReturnedReasonNeedsNoEscape(t *testing.T) {
	a := newAsked(t, nil, rulesOf(t, allRules...), false)
	a.sw.live = true
	q := "[a \"quoted\\\" <tag>\u2028 line\x01] Which job should run first tonight?"
	if err := a.PreToolUse(context.Background(), questionCall(t, q)); err != nil {
		t.Fatal(err)
	}
	line := strings.TrimSuffix(a.out.String(), "\n")
	const prefix = `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"`
	rest, ok := strings.CutPrefix(line, prefix)
	rest, ok2 := strings.CutSuffix(rest, `"}}`)
	if !ok || !ok2 || strings.ContainsAny(rest, "\"\\\n") || !strings.Contains(rest, question.NoSectionTags) {
		t.Errorf("the answer %q is not the one-line refusal with a plain reason", line)
	}
}

// A reason carrying raw text unquoted, as an unreadable rules error does,
// still needs no escape: control characters, line separators and invalid
// bytes reach the answer as plain text.
func TestARawReasonNeedsNoEscape(t *testing.T) {
	a := newAsked(t, nil, question.Rules{}, false)
	a.Questions.Rules = func(context.Context) (question.Rules, error) {
		return question.Rules{}, errors.New("first line\nsecond \x01 \u2028 \xff \"q\" \\ end")
	}
	a.sw.live = true
	if err := a.PreToolUse(context.Background(), questionCall(t, goodQuestion)); err == nil {
		t.Fatal("an unreadable rules error was not reported")
	}
	line := strings.TrimSuffix(a.out.String(), "\n")
	const prefix = `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"`
	rest, ok := strings.CutPrefix(line, prefix)
	rest, ok2 := strings.CutSuffix(rest, `"}}`)
	if !ok || !ok2 || strings.ContainsAny(rest, "\"\\\n") || !strings.Contains(rest, "second") {
		t.Errorf("the answer %q is not the one-line refusal with a plain reason", line)
	}
}

// A refusal whose reasons are too large to redact in the hook's time is
// logged as a fixed note of their size, holding none of their text; the
// verdict, the answer and the shadow record are what they were.
func TestAVeryLargeQuestionIsLoggedAsANote(t *testing.T) {
	token := "ghp_" + strings.Repeat("a1B2", 9)
	in := questionCall(t, strings.Repeat("[Risks "+token+"] ", maxRedacted/40)+goodQuestion)
	rules := rulesOf(t, allRules...)
	var sent struct {
		Input json.RawMessage `json:"tool_input"`
	}
	if err := json.Unmarshal(in, &sent); err != nil {
		t.Fatal(err)
	}
	reasons := rules.Check(sent.Input).Reasons
	size := len(strings.Join(reasons, "; "))
	for _, live := range []bool{false, true} {
		a := newAsked(t, nil, rules, true)
		a.sw.live = live
		if err := a.PreToolUse(context.Background(), in); err != nil {
			t.Fatal(err)
		}
		es := questionEntries(t, a.Store)
		if len(es) != 1 {
			t.Fatalf("live=%v: logged %d question entries, want 1", live, len(es))
		}
		if want := fmt.Sprintf("the reasons are too large to log: %d bytes", size); es[0].Reason != want {
			t.Errorf("live=%v: logged %d bytes opening %.80q, want %q", live, len(es[0].Reason), es[0].Reason, want)
		}
		if es[0].Outcome != "deny" {
			t.Errorf("live=%v: the verdict logged is %q", live, es[0].Outcome)
		}
		if len(a.sw.seen) != 1 || a.sw.seen[0].Differs != liveswitch.MustAllowRefusal {
			t.Errorf("live=%v: the switch saw %+v", live, a.sw.seen)
		}
		var answer bytes.Buffer
		if live {
			if err := returned(&answer, reasons); err != nil {
				t.Fatal(err)
			}
		}
		if a.out.String() != answer.String() {
			t.Errorf("live=%v: the session was told %.200q, want %.200q", live, a.out, &answer)
		}
		if live && !strings.Contains(a.out.String(), question.NoSectionTags) {
			t.Errorf("the session was told %.200q, which holds none of the reasons", a.out)
		}
	}
}

// Reasons of exactly the bound are still redacted and then cut, a token the
// cut straddles hidden whole; one byte more is logged as the note.
func TestTheLargestReasonsRedacted(t *testing.T) {
	const lead = "the question check cannot read its rules: "
	text := strings.Repeat("x", maxReason-len(lead)-10) + " ghp_" + strings.Repeat("A", 36) + " "
	text += strings.Repeat("y", maxRedacted-len(lead)-len(text))
	for _, c := range []struct {
		name, text string
		note       bool
	}{{"at the bound", text, false}, {"a byte past it", text + "y", true}} {
		a := newAsked(t, nil, question.Rules{}, false)
		a.Questions.Rules = func(context.Context) (question.Rules, error) { return question.Rules{}, errors.New(c.text) }
		if err := a.PreToolUse(context.Background(), questionCall(t, goodQuestion)); err == nil {
			t.Fatalf("%s: the unreadable rules were not reported", c.name)
		}
		es := questionEntries(t, a.Store)
		if len(es) != 1 {
			t.Fatalf("%s: logged %d question entries, want 1", c.name, len(es))
		}
		if es[0].Outcome != "ask" {
			t.Errorf("%s: the verdict logged is %q", c.name, es[0].Outcome)
		}
		got := es[0].Reason
		if c.note {
			if want := fmt.Sprintf("the reasons are too large to log: %d bytes", maxRedacted+1); got != want {
				t.Errorf("%s: logged %.80q, want %q", c.name, got, want)
			}
			continue
		}
		if !strings.HasPrefix(got, lead+"xxx") || len(got) < maxReason-20 || len(got) > maxReason || strings.Contains(got, "ghp_") || strings.Contains(got, "AAAA") {
			t.Errorf("%s: logged %d bytes, ending %q", c.name, len(got), got[max(0, len(got)-40):])
		}
	}
}

// The size is taken without building the text it measures: a call past the
// bound allocates next to nothing, where a join or a redaction would allocate
// the whole text at least once.
func TestMeasuringLargeReasonsBuildsNoText(t *testing.T) {
	reasons := slices.Repeat([]string{strings.Repeat("x", 1<<10)}, 32<<10)
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	got := loggedReasons(reasons)
	runtime.ReadMemStats(&after)
	if used := after.TotalAlloc - before.TotalAlloc; used > 1<<20 {
		t.Errorf("measuring %d bytes of reasons allocated %d", len(reasons)<<10, used)
	}
	if !strings.HasPrefix(got, "the reasons are too large to log: ") {
		t.Errorf("logged %.80q", got)
	}
}

// The tests at the bound size their text by maxRedacted, so a small raise of
// it fails none of them; this one fails on any raise.
func TestTheRedactedSizeStaysSmall(t *testing.T) {
	if got := loggedReasons([]string{strings.Repeat("x", 64<<10+1)}); !strings.HasPrefix(got, "the reasons are too large to log: ") {
		t.Errorf("%d bytes of reasons were redacted", 64<<10+1)
	}
}
