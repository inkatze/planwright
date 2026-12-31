package main

import (
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/store"
)

// questionRoot is settingsRoot with the shared rule-block parser and this
// repository's interaction-style rule block, as an install holds them.
func questionRoot(t *testing.T) string {
	t.Helper()
	root := settingsRoot(t)
	if err := os.Mkdir(filepath.Join(root, "doctrine"), 0o755); err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"scripts/rule-block.sh", "scripts/spec-parse.sh", question.RulesFile} {
		b, err := os.ReadFile(filepath.Join(repo(t), rel))
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(root, rel), b, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return root
}

const twoAsks = `{"session_id":"0ad12689-b3de-45f7-9020-92a59831d172","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_use_id":"toolu_q",` +
	`"tool_input":{"questions":[{"question":"Should the slow job run first? Or should it wait?","header":"Order","multiSelect":false,` +
	`"options":[{"label":"Keep the order","description":"Nothing moves; it does not shorten the wait."},` +
	`{"label":"Run it first","description":"The release starts sooner, but only when the runner is free."}]}]}}`

// REQ-E1.11: as merged, with its switch off, the executable logs the
// question check's verdict and prints nothing, so no question is held.
func TestTheQuestionCheckIsDarkWhenMerged(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	freshStore(t, dir, fixed, 1)
	rc, out, errw := hook(t, twoAsks, "pretooluse", "--store", dir, "--root", questionRoot(t))
	if rc != exitOK || out != "" || errw != "" {
		t.Fatalf("exit %d, stdout %q, stderr %q; want a silent success", rc, out, errw)
	}
	lines := logLines(t, dir)
	if len(lines) != 2 || !strings.Contains(lines[1], `"event":"question"`) || !strings.Contains(lines[1], `"outcome":"deny"`) ||
		!strings.Contains(lines[1], question.OneAsk) {
		t.Errorf("the log holds %v, want the engine's entry and the check's refusal", lines)
	}
}

// REQ-E1.11: once the core turned the switch on, the executable returns a
// failing question to its session on stdout.
func TestALiveQuestionCheckAnswersTheHarness(t *testing.T) {
	t.Parallel()
	root := questionRoot(t)
	dir := liveStore(t, root)
	rc, out, errw := hook(t, twoAsks, "pretooluse", "--store", dir, "--root", root)
	if rc != exitOK || errw != "" || !strings.Contains(out, `"permissionDecision":"deny"`) || !strings.Contains(out, question.OneAsk) {
		t.Errorf("exit %d, stdout %q, stderr %q; want the question returned", rc, out, errw)
	}
}

// liveStore is a store whose question check the core turned on, at the
// version the hook recorded for root's rules.
func liveStore(t *testing.T, root string) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "store")
	freshStore(t, dir, fixed, 1)
	if rc, _, errw := hook(t, twoAsks, "pretooluse", "--store", dir, "--root", root); rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: fixed})
	if err != nil {
		t.Fatal(err)
	}
	err = s.UpdateSwitch(t.Context(), question.Slice, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
		return &store.SwitchWrite{State: store.SwitchOn}, nil
	})
	if err = errors.Join(err, s.Close()); err != nil {
		t.Fatal(err)
	}
	return dir
}

// REQ-E1.11: once a question's return is written the call exits cleanly,
// whatever failed beside it, so the entry passes the return on: here a live
// check whose rule block is gone returns every question.
func TestAWrittenReturnExitsCleanly(t *testing.T) {
	t.Parallel()
	root := questionRoot(t)
	dir := liveStore(t, root)
	if err := os.Remove(filepath.Join(root, question.RulesFile)); err != nil {
		t.Fatal(err)
	}
	rc, out, errw := hook(t, twoAsks, "pretooluse", "--store", dir, "--root", root)
	if rc != exitOK || !strings.Contains(out, `"permissionDecision":"deny"`) || !strings.Contains(errw, "interaction-style.rules") {
		t.Errorf("exit %d, stdout %q, stderr %q; want a clean exit, the return, and the failure on stderr", rc, out, errw)
	}
}

// slowInput is a hook's standard input that spends spent on clk before it
// is read, as a slow start of the call would.
type slowInput struct {
	clk   *clock.Fake
	spent time.Duration
	r     io.Reader
}

func (s *slowInput) Read(p []byte) (int, error) {
	if s.spent > 0 {
		s.clk.Advance(s.spent)
		s.spent = 0
	}
	return s.r.Read(p)
}

// hookAfter runs one hook verb on its own clock, spent passing before the
// call has read its input.
func hookAfter(t *testing.T, spent time.Duration, input string, args ...string) (rc int, out, errw string) {
	t.Helper()
	clk := clock.NewFake(fixed.Now())
	var o, e bytes.Buffer
	feed(&slowInput{clk: clk, spent: spent, r: strings.NewReader(input)}, func() {
		rc = run(t.Context(), append([]string{"hook"}, args...), clk, &o, &e)
	})
	return rc, o.String(), e.String()
}

// The hook's time limit runs from the call's start, not from its store being
// open: a call that spent the limit before then leaves the question check no
// time to read its rules, and the live check returns the question.
func TestTheHookLimitRunsFromTheCallsStart(t *testing.T) {
	t.Parallel()
	root := questionRoot(t)
	dir := liveStore(t, root)
	// questionRoot's resolver answers every duration, the hook's limit
	// included, with 5s.
	rc, out, errw := hookAfter(t, 5*time.Second, twoAsks, "pretooluse", "--store", dir, "--root", root)
	if rc != exitOK || !strings.Contains(out, `"permissionDecision":"deny"`) || !strings.Contains(errw, "time limit was spent") {
		t.Errorf("exit %d, stdout %q, stderr %q; want the question returned on a spent limit", rc, out, errw)
	}
	// The engine's decision shares the same limit, so it is not reached.
	if lines := logLines(t, dir); len(lines) < 2 || !strings.Contains(lines[len(lines)-2], `"class":"time-limit"`) {
		t.Errorf("the engine's entry on a spent limit is not its time-limit ask: %v", lines)
	}
}

// waitsClock is a fake clock that records every wait asked of it.
type waitsClock struct {
	*clock.Fake
	waits []time.Duration
}

func (c *waitsClock) After(d time.Duration) <-chan time.Time {
	c.waits = append(c.waits, d)
	return c.Fake.After(d)
}

// The rules read is bounded by what is left of the hook's limit, not by a
// fresh one.
func TestTheRulesReadTakesWhatIsLeft(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	freshStore(t, dir, fixed, 1)
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: fixed})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	clk := &waitsClock{Fake: clock.NewFake(fixed.Now())}
	b := budget{clk: clk, end: clk.Now().Add(time.Second)}
	clk.Advance(400 * time.Millisecond)
	q, err := questionsOf(b, questionRoot(t), s)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := q.Rules(t.Context()); err != nil {
		t.Fatal(err)
	}
	if len(clk.waits) != 1 || clk.waits[0] != 600*time.Millisecond {
		t.Errorf("the rules read waited %v, want what was left of the limit, 600ms", clk.waits)
	}
}

// The rules read stops short of the limit by the write reserve, so the
// call's log writes keep their time after it.
func TestTheRulesReadLeavesTheWriteReserve(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	freshStore(t, dir, fixed, 1)
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: fixed})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	clk := &waitsClock{Fake: clock.NewFake(fixed.Now())}
	b := budget{clk: clk, end: clk.Now().Add(time.Second), reserve: 300 * time.Millisecond}
	q, err := questionsOf(b, questionRoot(t), s)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := q.Rules(t.Context()); err != nil {
		t.Fatal(err)
	}
	if len(clk.waits) != 1 || clk.waits[0] != 700*time.Millisecond {
		t.Errorf("the rules read waited %v, want the limit less the reserve, 700ms", clk.waits)
	}
}

// The write reserve is one write's wait on the store's lock, the busy
// timeout, but never more than half the limit, so the rules read keeps time
// under a short limit.
func TestTheWriteReserve(t *testing.T) {
	t.Parallel()
	for _, c := range []struct{ busy, limit, want time.Duration }{
		{5 * time.Second, 10 * time.Second, 5 * time.Second},
		{2 * time.Second, 10 * time.Second, 2 * time.Second},
		{5 * time.Second, 5 * time.Second, 2500 * time.Millisecond},
	} {
		if got := writeReserve(place{busy: c.busy, limit: c.limit}); got != c.want {
			t.Errorf("busy %s, limit %s: reserve %s, want %s", c.busy, c.limit, got, c.want)
		}
	}
}

// A call that has spent all but the write reserve leaves the rules read no
// time: the live check returns the question, and both log writes still land.
func TestTheHookKeepsItsWriteReserve(t *testing.T) {
	t.Parallel()
	root := questionRoot(t)
	dir := liveStore(t, root)
	before := len(logLines(t, dir))
	// questionRoot's resolver answers every duration with 5s, so the reserve
	// is half the 5s limit.
	rc, out, errw := hookAfter(t, 2500*time.Millisecond, twoAsks, "pretooluse", "--store", dir, "--root", root)
	if rc != exitOK || !strings.Contains(out, `"permissionDecision":"deny"`) || !strings.Contains(errw, "time limit was spent") {
		t.Errorf("exit %d, stdout %q, stderr %q; want the question returned with the reserve kept", rc, out, errw)
	}
	if got := len(logLines(t, dir)) - before; got != 2 {
		t.Errorf("the call logged %d entries, want the engine's and the check's", got)
	}
}

// The whole call ends past the hook's limit by its margin, counted from the
// call's start: one that has spent both before its store is open writes
// nothing and fails.
func TestTheWholeCallEndsAtItsBound(t *testing.T) {
	t.Parallel()
	root := questionRoot(t)
	dir := liveStore(t, root)
	rc, out, _ := hookAfter(t, 5*time.Second+callMargin, twoAsks, "pretooluse", "--store", dir, "--root", root)
	if rc != exitFailed || out != "" {
		t.Errorf("exit %d, stdout %q; want a failed call that wrote nothing", rc, out)
	}
}

// The whole call's bound sits under the launcher's: the launcher kills the
// core a grace past the same core_hook_time_limit setting, and a killed call's
// answer is dropped, so the call must end inside that grace. The question
// check's rules read takes only what the engine left of the limit.
func TestOneDeadlineForTheHookCall(t *testing.T) {
	t.Parallel()
	b, err := os.ReadFile(filepath.Join(repo(t), "libexec", "planwright"))
	if err != nil {
		t.Fatal(err)
	}
	launcher := string(b)
	if !strings.Contains(launcher, "/^core_hook_time_limit:/") || !regexp.MustCompile(`(?m)^[ \t]*hook_limit$`).MatchString(launcher) {
		t.Error("the launcher's hook bound does not read core_hook_time_limit")
	}
	m := regexp.MustCompile(`rc_limit=\$\(\(hl \+ ([0-9]+)\)\)`).FindStringSubmatch(launcher)
	if m == nil {
		t.Fatal("the launcher's grace past the hook's limit was not found")
	}
	grace, err := strconv.Atoi(m[1])
	if err != nil {
		t.Fatal(err)
	}
	if callMargin <= 0 || callMargin >= time.Duration(grace)*time.Second {
		t.Errorf("the call ends %s past the hook's limit, not inside the launcher's %ds grace", callMargin, grace)
	}
}

// The question check's rules read takes only what the engine left of the
// hook's limit.
func TestASpentBudgetRefusesTheRulesRead(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	freshStore(t, dir, fixed, 1)
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: fixed})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	q, err := questionsOf(budget{clk: fixed, end: fixed.Now()}, questionRoot(t), s)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := q.Rules(t.Context()); err == nil || !strings.Contains(err.Error(), "time limit was spent") {
		t.Errorf("a rules read with no time left got %v", err)
	}
}

// REQ-H1.5: the executable registers the check's switch as a slice that
// replaces no path, judged on the default window, going live under its own
// task.
func TestTheQuestionCheckIsRegistered(t *testing.T) {
	t.Parallel()
	want := liveswitch.Slice{Name: question.Slice, GoLive: question.GoLive, Kind: liveswitch.NoPath, Code: question.Code}
	for _, s := range registered {
		if s.Name == want.Name {
			if s.GoLive != want.GoLive || s.Kind != want.Kind || s.WindowKey != "" || s.Program != "" || s.Code != want.Code {
				t.Errorf("registered %+v, want %+v", s, want)
			}
			return
		}
	}
	t.Errorf("no slice %s is registered", want.Name)
}
