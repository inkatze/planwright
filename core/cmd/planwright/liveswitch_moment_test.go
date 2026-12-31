package main

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/store"
)

// goLive is one store on the question check's own rules and the shipped
// lengths of the trials, driven through the commands a session's hook and its
// go-live task run.
type goLive struct {
	t         *testing.T
	clk       *clock.Fake
	dir, root string
}

func newGoLive(t *testing.T) goLive {
	t.Helper()
	t.Setenv("PLANWRIGHT_SESSION_BACKEND", "stream-json")
	t.Setenv("PLANWRIGHT_FLEET_STATE_DIR", t.TempDir())
	g := goLive{t: t, clk: newClock(), dir: filepath.Join(t.TempDir(), "store"), root: questionRoot(t)}
	freshStore(t, g.dir, g.clk, 1)
	g.lengths("")
	g.mustAllow(nil)
	return g
}

// lengths answers each trial length as config/defaults.yml ships it, own, a
// sh case arm, answered first.
func (g goLive) lengths(own string) {
	g.t.Helper()
	defaults, err := os.ReadFile(filepath.Join(repo(g.t), "config", "defaults.yml"))
	if err != nil {
		g.t.Fatal(err)
	}
	var arms strings.Builder
	for _, m := range regexp.MustCompile(`(?m)^(core_shadow_window\w*): (\w+)$`).FindAllStringSubmatch(string(defaults), -1) {
		fmt.Fprintf(&arms, "*' %s '*) echo %s ;;\n", m[1], m[2])
	}
	if !strings.Contains(arms.String(), "' "+liveswitch.WindowDefault+" '") {
		g.t.Fatalf("the defaults hold no %s", liveswitch.WindowDefault)
	}
	body := "case \" $* \" in\n" + own + arms.String() + "*core_early_go_live*) echo approval-record ;;\n*duration*) echo 5s ;;\n*) echo 7 ;;\nesac\n"
	if err := os.WriteFile(filepath.Join(g.root, "scripts", "resolve-config-knob.sh"), []byte(body), 0o644); err != nil {
		g.t.Fatal(err)
	}
}

// mustAllow stands a must-allow check giving err in for the real one.
func (g goLive) mustAllow(err error) {
	old := mustAllowCheck
	mustAllowCheck = func(string, *policy.Policy) (string, error) { return "", err }
	g.t.Cleanup(func() { mustAllowCheck = old })
}

const (
	running = "0ad12689-b3de-45f7-9020-92a59831d172"
	fresh   = "7c1de0a4-2f5b-4b1c-8a55-1f0f3c2b9e10"
)

// ask has a session put payload to the operator and returns what the hook
// answered it: nothing when the question is shown.
func (g goLive) ask(session, payload string) (out, errw string) {
	g.t.Helper()
	rc, out, errw := g.hook(strings.ReplaceAll(payload, running, session))
	if rc != exitOK && out != "" {
		g.t.Errorf("exit %d beside an answer %q", rc, out)
	}
	return out, errw
}

func (g goLive) shown(when, session, payload string) {
	g.t.Helper()
	if out, errw := g.ask(session, payload); out != "" || errw != "" {
		g.t.Errorf("%s: the hook answered %q, stderr %q; want the question shown", when, out, errw)
	}
}

func (g goLive) returned(when, session string) {
	g.t.Helper()
	g.returnedFor(when, session, twoAsks, question.OneAsk)
}

// returnedFor holds the hook's one answer to payload to a refusal saying why.
func (g goLive) returnedFor(when, session, payload, why string) {
	g.t.Helper()
	out, errw := g.ask(session, payload)
	if errw != "" || strings.Count(out, `"permissionDecision":"deny"`) != 1 || !strings.Contains(out, why) {
		g.t.Errorf("%s: the hook answered %q, stderr %q; want the question returned for %q", when, out, errw, why)
	}
}

// turn runs one live-switch verb over the question check and holds what it
// prints to want.
func (g goLive) turn(verb, want string, args ...string) string {
	g.t.Helper()
	rc, out, errw := liveSwitch(g.t.Context(), g.t, g.clk, append([]string{verb, question.Slice, "--store", g.dir, "--root", g.root}, args...)...)
	if rc != exitOK || errw != "" || !strings.Contains(out, want) {
		g.t.Errorf("%s: exit %d, stdout %q, stderr %q; want %q", verb, rc, out, errw, want)
	}
	return out
}

// act runs an operator's act on a record naming the check this build recorded.
func (g goLive) act(verb, act, want string) {
	g.t.Helper()
	rules, err := question.Load(g.t.Context(), g.root)
	if err != nil {
		g.t.Fatal(err)
	}
	id := verb + g.clk.Now().Format("150405")
	approval(g.t, g.dir, id, act, question.Slice, checkUnder(rules.Digest), g.clk.Now())
	g.turn(verb, want, "--approval", id)
}

// live is a trial that closed clean and was turned on.
func (g goLive) live() {
	g.t.Helper()
	g.shown("the trial's first question", running, twoAsks)
	g.clk.Advance(72 * time.Hour)
	g.turn("evaluate", turnedOn)
}

const (
	turnedOn = "question-check: turned on everywhere: its shadow window closed clean and the must-allow set passed"
	// firstClose is when a trial whose first question came at newClock's
	// reading closes, at the shipped length.
	firstClose = "question-check: no change: its shadow window, opened 2026-12-18T12:00:00Z, closes no earlier than 2026-12-21T12:00:00Z"
)

var oneAsk = strings.Replace(twoAsks, " Or should it wait?", "", 1)

// releasing stands a release whose build of the slice named has other code in
// for the executable's own.
func releasing(t *testing.T, slice string) {
	t.Helper()
	other := slices.Clone(registered)
	for i := range other {
		if other[i].Name == slice {
			other[i].Code = "sha256:other"
		}
	}
	registering(t, other...)
}

// REQ-H1.12, REQ-E1.11: the switch turns on when the window's length has run
// and not a second sooner, for a session already running as for a new one,
// and the operator's switch off shows the next question again.
func TestTheQuestionChecksSwitchReachesRunningSessions(t *testing.T) {
	g := newGoLive(t)
	g.shown("the trial's first question", running, twoAsks)
	g.clk.Advance(71 * time.Hour)
	g.shown("the trial's last hour", running, oneAsk)
	g.clk.Advance(time.Hour - time.Second)
	g.turn("evaluate", firstClose)
	g.shown("the trial's last second", running, twoAsks)
	g.clk.Advance(time.Second)
	g.shown("a closed window nobody turned on", running, twoAsks)
	g.turn("evaluate", turnedOn)
	g.returned("a session running since the trial", running)
	g.returned("a session started after the turn", fresh)
	g.shown("a question that passes", running, oneAsk)

	g.act("off", liveswitch.ActOff, "question-check: now off: the operator's switch back")
	g.shown("a running session after the switch off", running, twoAsks)
	g.clk.Advance(100 * time.Hour)
	g.turn("evaluate", "question-check: no change: the operator turned it off")
	releasing(t, question.Slice)
	g.shown("a session of a release that changed the check", fresh, twoAsks)
	g.clk.Advance(100 * time.Hour)
	g.turn("evaluate", "question-check: no change: the operator turned it off")
}

// REQ-H1.12: the operator's return to the trial opens a whole new window.
func TestTheOperatorsReturnToTheTrialStartsItOver(t *testing.T) {
	g := newGoLive(t)
	g.live()
	g.act("trial", liveswitch.ActTrial, "question-check: now off: the operator's return to its trial")
	g.clk.Advance(time.Hour)
	g.shown("the new trial's first question", running, twoAsks)
	g.turn("evaluate", "question-check: no change: its shadow window, opened 2026-12-21T13:00:00Z")
}

// REQ-H1.13: one question asked under another build's check turns the live
// switch off for every session, and this build's check then runs a whole
// window again.
func TestAnotherBuildsQuestionTurnsTheCheckOffForAll(t *testing.T) {
	g := newGoLive(t)
	g.live()
	g.returned("before the older build asks", running)
	own := registered
	releasing(t, question.Slice)
	g.shown("the older build's session", fresh, twoAsks)
	registered = own
	g.clk.Advance(time.Hour)
	g.shown("this build's running session", running, twoAsks)
	if got := switchState(t, g.dir); got != store.SwitchOff {
		t.Errorf("the switch is %s", got)
	}
	g.turn("evaluate", "question-check: no change: its shadow window, opened 2026-12-21T13:00:00Z")
}

// An executable older than the store's schema cannot read the switch, so it
// shows its session's question and says why, and leaves the switch on for the
// sessions of the newer one.
func TestAnOlderExecutableOnANewerStoreShowsTheQuestion(t *testing.T) {
	g := newGoLive(t)
	g.live()
	db := switchDB(t, g.dir)
	var have int
	if err := db.QueryRowContext(t.Context(), "PRAGMA user_version").Scan(&have); err != nil {
		t.Fatal(err)
	}
	schema := func(n int) {
		t.Helper()
		if _, err := db.ExecContext(t.Context(), fmt.Sprintf("PRAGMA user_version = %d", n)); err != nil {
			t.Fatal(err)
		}
	}
	schema(have + 1)
	if out, errw := g.ask(running, twoAsks); out != "" || !strings.Contains(errw, store.ErrNewerStore.Error()) {
		t.Errorf("stdout %q, stderr %q; want no answer and the newer store named", out, errw)
	}
	schema(have)
	g.returned("the newer executable's session afterwards", running)
}

// REQ-H1.12: time alone is no trial. With no question asked no window opens,
// however long the check has been installed.
func TestNoTrialRunsWithoutAQuestion(t *testing.T) {
	g := newGoLive(t)
	if rc, _, errw := g.hook(`{"session_id":"` + running + `","tool_name":"Bash","tool_input":{"command":"ls"}}`); rc != exitOK {
		t.Fatalf("exit %d, stderr %q", rc, errw)
	}
	g.clk.Advance(100 * time.Hour)
	g.turn("evaluate", "question-check: no change: no shadow window is open")
	if got := switchState(t, g.dir); got != store.SwitchOff {
		t.Errorf("the switch is %s after 100 hours with no question", got)
	}
}

// hook runs one hook call on payload.
func (g goLive) hook(payload string) (rc int, out, errw string) {
	g.t.Helper()
	var o, e bytes.Buffer
	feed(strings.NewReader(payload), func() {
		rc = run(g.t.Context(), []string{"hook", "pretooluse", "--store", g.dir, "--root", g.root}, g.clk, &o, &e)
	})
	return rc, o.String(), e.String()
}

// REQ-H1.12: the trial runs the length the operator's layer sets.
func TestTheTrialRunsTheConfiguredLength(t *testing.T) {
	g := newGoLive(t)
	g.lengths("*' " + liveswitch.WindowDefault + " '*) echo 5d ;;\n")
	g.shown("the trial's first question", running, twoAsks)
	g.clk.Advance(72 * time.Hour)
	g.turn("evaluate", "question-check: no change: its shadow window, opened 2026-12-18T12:00:00Z, closes no earlier than 2026-12-23T12:00:00Z")
	g.clk.Advance(48 * time.Hour)
	g.turn("evaluate", turnedOn)
}

// REQ-H1.13: a trial goes on through a release that changes other packages
// and through a reworded rule that is not the check's, and starts over at a
// changed rule of its own.
func TestATrialFollowsItsOwnRulesAlone(t *testing.T) {
	for _, c := range []struct {
		name, from, to string
		goesOn         bool
	}{
		{"another rule reworded", "checks: a multi-turn pass asks at most five questions", "checks: a multi-turn pass asks at most six questions", true},
		{"its own rule reworded", "checks: a question holds one ask", "checks: a question holds one ask alone", false},
	} {
		t.Run(c.name, func(t *testing.T) {
			g := newGoLive(t)
			g.shown("the trial's first question", running, twoAsks)
			g.clk.Advance(24 * time.Hour)
			file := filepath.Join(g.root, question.RulesFile)
			b, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			changed := strings.Replace(string(b), c.from, c.to, 1)
			if changed == string(b) {
				t.Fatalf("the block does not say %q", c.from)
			}
			if err := os.WriteFile(file, []byte(changed), 0o644); err != nil {
				t.Fatal(err)
			}
			releasing(t, "engine")
			g.shown("a question under the changed block", running, twoAsks)
			g.clk.Advance(48 * time.Hour)
			want := "question-check: no change: its shadow window, opened 2026-12-19T12:00:00Z"
			if c.goesOn {
				want = turnedOn
			}
			g.turn("evaluate", want)
		})
	}
}

// A block naming a rule this build has no judge for holds the turn, which
// names the rule; the question asked under it is shown and counted nowhere.
func TestATurnNamesTheRuleThisBuildCannotJudge(t *testing.T) {
	g := newGoLive(t)
	g.shown("the trial's first question", running, twoAsks)
	file := filepath.Join(g.root, question.RulesFile)
	b, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	added := "\nrule: selector-from-the-future\nat: Selectors with recommendations\nchecks: something new\ntest: " + question.CodeHome +
		"\nfixture: core/internal/question/question_test.go\n"
	if err := os.WriteFile(file, append(b, added...), 0o644); err != nil {
		t.Fatal(err)
	}
	g.clk.Advance(72 * time.Hour)
	g.turn("evaluate", "this build cannot judge the rules selector-from-the-future")
	g.shown("a question under the newer block", running, twoAsks)
	g.turn("evaluate", "question-check: no change: no shadow window is open")
}

// REQ-H1.13, REQ-H1.15: a turn run by another build than the one the trial
// judged turns nothing on and names the version recorded.
func TestATurnOfAnotherBuildTurnsNothingOn(t *testing.T) {
	g := newGoLive(t)
	g.shown("the trial's first question", running, twoAsks)
	g.clk.Advance(72 * time.Hour)
	own := registered
	releasing(t, question.Slice)
	g.turn("evaluate", "question-check: no change: its shadow window closed clean, but the check recorded for it (code "+question.Code)
	if got := switchState(t, g.dir); got != store.SwitchOff {
		t.Errorf("the switch is %s", got)
	}
	registered = own
	g.turn("evaluate", turnedOn)
}

// REQ-H1.6: a closed clean trial waits while one must-allow case fails, and
// the turn after the case passes turns the check on.
func TestAFailingMustAllowCaseHoldsTheQuestionCheck(t *testing.T) {
	g := newGoLive(t)
	g.mustAllow(errors.New("case ma-3 is asked"))
	g.shown("the trial's first question", running, twoAsks)
	g.clk.Advance(72 * time.Hour)
	g.turn("evaluate", "case ma-3 is asked")
	g.shown("a question after the turn that waited", running, twoAsks)
	g.mustAllow(nil)
	g.turn("evaluate", turnedOn)
	g.returned("a question after the turn", running)
}

// REQ-E1.11: live, input the check cannot parse is returned, saying so.
func TestALiveCheckReturnsWhatItCannotParse(t *testing.T) {
	g := newGoLive(t)
	g.live()
	for name, input := range map[string]string{
		"no question call": `{"questions":"x"}`,
		"no question":      `{"questions":[]}`,
		"no text":          `{"questions":[{"question":" ","options":[{"label":"a","description":"b, but not c"}]}]}`,
		"no option":        `{"questions":[{"question":"Which one?","options":[]}]}`,
	} {
		g.returnedFor(name, running, `{"session_id":"`+running+`","tool_name":"AskUserQuestion","tool_use_id":"toolu_q","tool_input":`+input+`}`, "cannot parse the question")
	}
}

// REQ-E1.11: a call of four questions with the third at fault comes back
// whole, once, the reason naming question 3.
func TestALiveCheckNamesTheFaultyQuestionOfFour(t *testing.T) {
	g := newGoLive(t)
	g.live()
	const good = `{"question":"Which job first?","options":[{"label":"Keep","description":"Nothing moves."}]}`
	four := `{"session_id":"` + running + `","tool_name":"AskUserQuestion","tool_use_id":"toolu_q","tool_input":{"questions":[` +
		strings.Join([]string{good, good, strings.Replace(good, "first?", "first? And last?", 1), good}, ",") + `]}}`
	g.returnedFor("four questions", running, four, "question 3: ")
	if out, _ := g.ask(running, four); strings.Contains(out, "question 1: ") || strings.Contains(out, "question 4: ") {
		t.Errorf("the answer %q names a question with no fault", out)
	}
}

// REQ-E1.11: a session told which words state a limit passes when it asks
// again with one of them, and the log holds the return and then the pass.
func TestTheSecondAskingIsShown(t *testing.T) {
	g := newGoLive(t)
	g.live()
	first := strings.Replace(oneAsk, "Nothing moves; it does not shorten the wait.", "The order stays as it is.", 1)
	g.returnedFor("the first asking", running, first, "with one of these words: ")
	g.shown("the second asking", running, strings.Replace(first, "The order stays", "Only the order stays", 1))
	lines := logLines(t, g.dir)
	var outcomes []string
	for _, l := range lines {
		if strings.Contains(l, `"event":"question"`) {
			outcomes = append(outcomes, regexp.MustCompile(`"outcome":"(\w+)"`).FindStringSubmatch(l)[1])
		}
	}
	if got := strings.Join(outcomes, " "); got != "deny deny allow" {
		t.Errorf("the check logged %q, want the trial's question, the return and the pass", got)
	}
}

// REQ-H1.3: the kill switch returns the sessions to the shell path and leaves
// the question check on, which replaces no script and has its own switch.
func TestTheKillSwitchLeavesTheQuestionCheckOn(t *testing.T) {
	g := newGoLive(t)
	g.live()
	for i, act := range []struct{ verb, record string }{{"throw", store.ActKillSwitch}, {"reset", store.ActKillSwitchReset}} {
		id := fmt.Sprintf("rec-%d", i)
		approve(t, g.dir, id, act.record)
		if rc, _, errw := killSwitch(t, act.verb, "--store", g.dir, "--root", g.root, "--approval", id, "--commit", "c0ffee"); rc != exitOK {
			t.Fatalf("%s: exit %d, %q", act.verb, rc, errw)
		}
		g.returned("after the "+act.verb, running)
	}
}
