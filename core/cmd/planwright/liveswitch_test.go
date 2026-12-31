package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/engine"
	corehook "github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/store"
)

// switchRoot answers the live switch's settings: an hour's window, the early
// go-live on an approval record, and a store lock waited on briefly.
func switchRoot(t *testing.T) string {
	t.Helper()
	return switchRootWith(t, "")
}

// switchRootWith is switchRoot with cases, each a sh case arm, answered first.
func switchRootWith(t *testing.T, cases string) string {
	t.Helper()
	dir := t.TempDir()
	if err := os.Mkdir(filepath.Join(dir, "scripts"), 0o755); err != nil {
		t.Fatal(err)
	}
	body := `case "$*" in
` + cases + `*core_store_busy_timeout*) echo 100ms ;;
*core_shadow_window*) echo 1h ;;
*core_early_go_live*) echo approval-record ;;
*mission_control_escalation_hub*) echo hub ;;
*request_turn_end_hold* | *request_handover_refusal*) echo shadow ;;
*prompt_cache_lifetime*) echo 1h ;;
*outcome_item_max_chars*) echo 600 ;;
*duration*) echo 5s ;;
*) echo 7 ;;
esac
`
	if err := os.WriteFile(filepath.Join(dir, "scripts", "resolve-config-knob.sh"), []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	return dir
}

// passing stands a must-allow check giving err in for the real one, every
// slice's rules being v1.
func passing(t *testing.T, err error) {
	t.Helper()
	old, oldRules := mustAllowCheck, sliceRules
	sliceRules = func(string) func(context.Context, string, string) (string, error) {
		return func(context.Context, string, string) (string, error) { return "v1", nil }
	}
	mustAllowCheck = func(string, *policy.Policy) (string, error) { return "", err }
	t.Cleanup(func() { mustAllowCheck, sliceRules = old, oldRules })
}

// registering stands slices in for the executable's own.
func registering(t *testing.T, own ...liveswitch.Slice) {
	t.Helper()
	old := registered
	registered = own
	t.Cleanup(func() { registered = old })
}

// unheld registers the executable's own slices with no hold on any, for a test
// of what a slice does once it is live.
func unheld(t *testing.T) {
	t.Helper()
	free := slices.Clone(registered)
	for i := range free {
		free[i].Hold = ""
	}
	registering(t, free...)
}

// switchStore is a store at clk's reading, with the mechanism over the
// executable's registered slices.
func switchStore(t *testing.T, clk clock.Clock) (string, *liveswitch.Mechanism) {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "store")
	freshStore(t, dir, clk, 1)
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: 100 * time.Millisecond, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	m, err := liveswitch.New(s, liveswitch.Options{
		Slices:      registered,
		Window:      func(context.Context, string) (time.Duration, error) { return time.Hour, nil },
		EarlyGoLive: func(context.Context) (string, error) { return liveswitch.EarlyByRecord, nil },
		MustAllow:   func() (string, error) { return "", nil },
		Rules:       liveswitch.NoRules,
		Host:        hostName(),
	})
	if err != nil {
		t.Fatal(err)
	}
	return dir, m
}

// shadowInput records one input of slice's shadow run under rules, as the hook
// does.
func shadowInput(t *testing.T, m *liveswitch.Mechanism, slice, rules string, o liveswitch.Observation) {
	t.Helper()
	if err := m.Rebase(t.Context(), slice, rules); err != nil {
		t.Fatal(err)
	}
	if err := m.Observe(t.Context(), slice, o); err != nil {
		t.Fatal(err)
	}
}

// proven records, for the version slice's window judges, a run on this host
// that showed the real sandbox refusing what the profile denies.
func proven(t *testing.T, dir string, clk clock.Clock, slice string) {
	t.Helper()
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	sw, err := s.ReadSwitch(t.Context(), slice)
	if err == nil {
		err = s.ProveSandbox(t.Context(), hostName(), slice, sw.Version)
	}
	if err != nil {
		t.Fatal(err)
	}
}

func switchDB(t *testing.T, dir string) *sql.DB {
	t.Helper()
	u := url.URL{Scheme: "file", Path: filepath.Join(dir, "core.db"), RawQuery: "_pragma=busy_timeout(1000)"}
	db, err := sql.Open("sqlite", u.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	return db
}

func switchState(t *testing.T, dir string) string {
	t.Helper()
	var state string
	err := switchDB(t, dir).QueryRowContext(t.Context(), "SELECT state FROM live_switches WHERE slice=?", question.Slice).Scan(&state)
	if errors.Is(err, sql.ErrNoRows) {
		return store.SwitchOff
	}
	if err != nil {
		t.Fatal(err)
	}
	return state
}

// holdLock takes the store's write lock from beside the command until the
// test ends.
func holdLock(t *testing.T, dir string) {
	t.Helper()
	conn, err := switchDB(t, dir).Conn(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	if _, err := conn.ExecContext(t.Context(), "BEGIN IMMEDIATE"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := conn.ExecContext(context.Background(), "ROLLBACK"); err != nil {
			t.Error(err)
		}
		conn.Close()
	})
}

func liveSwitch(ctx context.Context, t *testing.T, clk clock.Clock, args ...string) (rc int, out, errw string) {
	t.Helper()
	var o, e bytes.Buffer
	rc = run(ctx, append([]string{"live-switch"}, args...), clk, &o, &e)
	return rc, o.String(), e.String()
}

func newClock() *clock.Fake { return clock.NewFake(time.Date(2026, 12, 18, 12, 0, 0, 0, time.UTC)) }

// REQ-H1.5: the command runs the core's own turn, which turns a switch on
// once its window closed clean and the must-allow check passes, and says so.
func TestTheCoreTurnsOnASwitchWhoseWindowClosedClean(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, m := switchStore(t, clk)
	root := switchRoot(t)
	shadowInput(t, m, question.Slice, "v1", liveswitch.Observation{SessionType: call.Subagent})
	clk.Advance(time.Hour)
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", question.Slice, "--store", dir, "--root", root)
	if rc != exitOK || errw != "" || !strings.Contains(out, question.Slice+": turned on everywhere: its shadow window closed clean") {
		t.Fatalf("exit %d, stdout %q, stderr %q; want the switch turned on, with why", rc, out, errw)
	}
	if got := switchState(t, dir); got != store.SwitchOn {
		t.Fatalf("the switch is %s after the turn", got)
	}
	rc, out, errw = liveSwitch(t.Context(), t, clk, "evaluate", question.Slice, "--store", dir, "--root", root)
	if rc != exitOK || !strings.Contains(out, question.Slice+": no change: it is already live") {
		t.Errorf("a turn over a live switch: exit %d, stdout %q, stderr %q", rc, out, errw)
	}
}

// REQ-H1.5, REQ-H1.6: a window closed clean waits while the must-allow check
// fails, and the command says which check holds it.
func TestTheCoreTurnWaitsWhileTheMustAllowCheckFails(t *testing.T) {
	passing(t, errors.New("case ma-3 is asked"))
	clk := newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, question.Slice, "v1", liveswitch.Observation{})
	clk.Advance(time.Hour)
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", question.Slice, "--store", dir, "--root", switchRoot(t))
	if rc != exitOK || !strings.Contains(out, question.Slice+": no change:") || !strings.Contains(out, "case ma-3 is asked") {
		t.Errorf("exit %d, stdout %q, stderr %q; want no change, naming the failing check", rc, out, errw)
	}
	if got := switchState(t, dir); got != store.SwitchOff {
		t.Errorf("the switch is %s", got)
	}
}

// REQ-H1.5, REQ-H1.6: the go-live gate judges the policy the hook enforces,
// the operator's routine classes in the data home over the shipped ones, and
// names it when the must-allow check fails. It leaves keeping that policy to
// the hook.
func TestTheGoLiveGateJudgesTheEnforcedPolicy(t *testing.T) {
	t.Parallel()
	clk := newClock()
	dir, m := switchStore(t, clk)
	root := switchRoot(t)
	for _, d := range []string{"config", "tests"} {
		if err := os.Symlink(filepath.Join(repo(t), d), filepath.Join(root, d)); err != nil {
			t.Fatal(err)
		}
	}
	own := []byte(`{"version":1,"classes":[]}`)
	if err := os.WriteFile(filepath.Join(filepath.Dir(dir), "routine-classes.json"), own, 0o600); err != nil {
		t.Fatal(err)
	}
	shadowInput(t, m, question.Slice, "v1", liveswitch.Observation{SessionType: call.Subagent})
	clk.Advance(time.Hour)
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", question.Slice, "--store", dir, "--root", root)
	if rc != exitOK || !strings.Contains(out, question.Slice+": no change:") || !strings.Contains(out, digestOf(own)) {
		t.Errorf("exit %d, stdout %q, stderr %q; want no change, naming the operator's policy as the one judged", rc, out, errw)
	}
	var kept int
	if err := storeDB(t, dir).QueryRowContext(t.Context(), "SELECT count(*) FROM policies").Scan(&kept); err != nil || kept != 0 {
		t.Errorf("the check kept %d policies, %v; want none", kept, err)
	}
	if got := switchState(t, dir); got != store.SwitchOff {
		t.Errorf("the switch is %s", got)
	}
}

// digestOf is a routine policy file's digest.
func digestOf(body []byte) string {
	sum := sha256.Sum256(body)
	return "sha256:" + hex.EncodeToString(sum[:])
}

// A turn over a slice whose switch another writer keeps locked says it was
// not judged, naming the busy store.
func TestATurnOnABusyStoreSaysTheSliceWasNotJudged(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, _ := switchStore(t, clk)
	holdLock(t, dir)
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", question.Slice, "--store", dir, "--root", switchRoot(t))
	if rc != exitFailed || !strings.Contains(errw, "write lock") || !strings.Contains(out, question.Slice+": not judged") {
		t.Errorf("exit %d, stdout %q, stderr %q; want it not judged, the busy store named", rc, out, errw)
	}
}

// REQ-H1.15: a turn naming no slice is refused, and moves no switch.
func TestATurnNamingNoSliceIsRefused(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, question.Slice, "v1", liveswitch.Observation{})
	clk.Advance(time.Hour)
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", "--store", dir, "--root", switchRoot(t))
	if rc != exitUsage || out != "" || !strings.Contains(errw, "name one slice") {
		t.Errorf("exit %d, stdout %q, stderr %q; want the turn refused", rc, out, errw)
	}
	if got := switchState(t, dir); got != store.SwitchOff {
		t.Errorf("the refused turn left the switch %s", got)
	}
}

// REQ-H1.15: the engine's registration carries a hold, so a turn naming it
// and the operator's early go-live each leave its switch off and name it.
func TestTheEngineIsHeld(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, m := switchStore(t, clk)
	root := switchRoot(t)
	for _, typ := range call.Types() {
		shadowInput(t, m, corehook.EngineSlice, "v1", liveswitch.Observation{SessionType: typ})
	}
	clk.Advance(time.Hour)
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", corehook.EngineSlice, "--store", dir, "--root", root)
	if rc != exitOK || !strings.Contains(out, "engine: no change:") || !strings.Contains(out, engineHold) {
		t.Errorf("the turn: exit %d, stdout %q, stderr %q; want the hold named", rc, out, errw)
	}
	approval(t, dir, "early", liveswitch.ActOn, corehook.EngineSlice, "code "+engine.Code+"; rules v1", clk.Now())
	rc, out, errw = liveSwitch(t.Context(), t, clk, "on", corehook.EngineSlice, "--approval", "early", "--store", dir, "--root", root)
	if rc != exitFailed || out != "" || !strings.Contains(errw, engineHold) {
		t.Errorf("the early go-live: exit %d, stdout %q, stderr %q; want the hold named", rc, out, errw)
	}
	if m.Live(t.Context(), corehook.EngineSlice, "") {
		t.Error("the held engine is live")
	}
}

// REQ-H1.5: a window open at twice its length is raised for its go-live
// task, and every later turn says so again while it stays open, so a raise
// whose first report was lost is not lost with it.
func TestARaisedWindowIsSaidAgainEachTurn(t *testing.T) {
	passing(t, nil)
	raised := liveswitch.Slice{Name: "engine", GoLive: "8.1", Kind: liveswitch.Permission, Code: "c"}
	registering(t, raised)
	clk := newClock()
	dir, m := switchStore(t, clk)
	root := switchRoot(t)
	shadowInput(t, m, raised.Name, "v1", liveswitch.Observation{SessionType: call.Subagent})
	clk.Advance(2 * time.Hour)
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", raised.Name, "--store", dir, "--root", root)
	if rc != exitOK || !strings.Contains(out, "engine: raised for Task 8.1's Awaiting input:") {
		t.Fatalf("exit %d, stdout %q, stderr %q; want the raise", rc, out, errw)
	}
	rc, out, errw = liveSwitch(t.Context(), t, clk, "evaluate", raised.Name, "--store", dir, "--root", root)
	if rc != exitOK || !strings.Contains(out, "engine: no change:") || !strings.Contains(out, "raised on Task 8.1") {
		t.Errorf("the next turn: exit %d, stdout %q, stderr %q; want the raise said again", rc, out, errw)
	}
}

// checkUnder is the question check's version under rules, as an approval
// record names it.
func checkUnder(rules string) string { return "code " + question.Code + "; rules " + rules }

// approval writes an operator approval record, as no session can.
func approval(t *testing.T, dir, id, act, target, commit string, at time.Time) {
	t.Helper()
	if _, err := switchDB(t, dir).ExecContext(t.Context(), `INSERT INTO approvals (id,act,target,commit_sha,words,source,at) VALUES (?,?,?,?,?,?,?)`,
		id, act, target, commit, "yes", "selector", at.Unix()); err != nil {
		t.Fatal(err)
	}
}

// REQ-H1.5: the operator's early go-live, switch off and return to the
// trial run on an approval record naming the act, the slice and the check
// its shadow record judges; the command takes that check from the store,
// never from its caller, and a record naming another is refused with what a
// matching record must name.
func TestTheOperatorsActsRunOnARecordNamingTheCheck(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, m := switchStore(t, clk)
	root := switchRoot(t)
	shadowInput(t, m, question.Slice, "v1", liveswitch.Observation{})
	approval(t, dir, "stale", liveswitch.ActOn, question.Slice, checkUnder("v0"), clk.Now())
	rc, out, errw := liveSwitch(t.Context(), t, clk, "on", question.Slice, "--approval", "stale", "--store", dir, "--root", root)
	hint := "an approval record for this act names act " + liveswitch.ActOn + ", target " + question.Slice + " and commit " + checkUnder("v1")
	if rc != exitFailed || out != "" || !strings.Contains(errw, "refused") || !strings.Contains(errw, hint) {
		t.Errorf("a record naming another check: exit %d, stdout %q, stderr %q; want a refusal saying %q", rc, out, errw, hint)
	}
	if got := switchState(t, dir); got != store.SwitchOff {
		t.Fatalf("the switch is %s after a refused act", got)
	}
	for _, c := range []struct{ act, verb, want, state string }{
		{liveswitch.ActOn, "on", "turned on everywhere: the operator's early go-live on approval record on-1", store.SwitchOn},
		{liveswitch.ActOff, "off", "now off: the operator's switch back on approval record off-1", store.SwitchOff},
		{liveswitch.ActTrial, "trial", "now off: the operator's return to its trial on approval record trial-1", store.SwitchOff},
	} {
		id := c.verb + "-1"
		approval(t, dir, id, c.act, question.Slice, checkUnder("v1"), clk.Now())
		rc, out, errw := liveSwitch(t.Context(), t, clk, c.verb, question.Slice, "--approval", id, "--store", dir, "--root", root)
		if rc != exitOK || errw != "" || !strings.Contains(out, question.Slice+": "+c.want) {
			t.Errorf("%s: exit %d, stdout %q, stderr %q", c.verb, rc, out, errw)
		}
		if got := switchState(t, dir); got != c.state {
			t.Errorf("%s: the switch is %s, want %s", c.verb, got, c.state)
		}
	}
}

// A refusal the record did not cause (here an act that would change
// nothing) says why, and never sends the operator after another record.
func TestARefusalOnItsOwnRulesNamesNoRecord(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, question.Slice, "v2", liveswitch.Observation{})
	approval(t, dir, "trial-1", liveswitch.ActTrial, question.Slice, checkUnder("v2"), clk.Now())
	rc, _, errw := liveSwitch(t.Context(), t, clk, "trial", question.Slice, "--approval", "trial-1", "--store", dir, "--root", switchRoot(t))
	if rc != exitFailed || !strings.Contains(errw, "already in its trial") || strings.Contains(errw, "an approval record for this act") {
		t.Errorf("exit %d, stderr %q; want the refusal's own reason and no record hint", rc, errw)
	}
}

// No record can name a slice whose shadow record has judged no check yet.
func TestAnActOnASliceWithNoCheckRefuses(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, _ := switchStore(t, clk)
	rc, _, errw := liveSwitch(t.Context(), t, clk, "on", question.Slice, "--approval", "a-1", "--store", dir, "--root", switchRoot(t))
	if rc != exitFailed || !strings.Contains(errw, "no check recorded") {
		t.Errorf("exit %d, stderr %q; want a refusal saying no check is recorded", rc, errw)
	}
}

// A switch off needs no check to have been recorded: it is how the operator
// answers for a store whose record of the slice was lost.
func TestASliceWithNoCheckCanBeSwitchedOff(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, _ := switchStore(t, clk)
	root := switchRoot(t)
	rc, _, errw := liveSwitch(t.Context(), t, clk, "off", question.Slice, "--approval", "a-1", "--store", dir, "--root", root)
	if hint := "target " + question.Slice + " and commit " + noCheck; rc != exitFailed || !strings.Contains(errw, hint) {
		t.Errorf("with no record: exit %d, stderr %q; want a refusal saying %q", rc, errw, hint)
	}
	approval(t, dir, "a-1", liveswitch.ActOff, question.Slice, noCheck, clk.Now())
	if rc, out, errw := liveSwitch(t.Context(), t, clk, "off", question.Slice, "--approval", "a-1", "--store", dir, "--root", root); rc != exitOK || !strings.Contains(out, "now off") {
		t.Errorf("exit %d, stdout %q, stderr %q", rc, out, errw)
	}
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: clk})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if sw, err := s.ReadSwitch(t.Context(), question.Slice); err != nil || !sw.Held {
		t.Errorf("the store holds %+v, %v; want the operator's hold on it", sw, err)
	}
}

// A turn stopped part-way says it was stopped, whatever error shape the
// store's write came back with.
func TestAStoppedTurnSaysSo(t *testing.T) {
	passing(t, nil)
	clk := newClock()
	dir, m := switchStore(t, clk)
	shadowInput(t, m, question.Slice, "v1", liveswitch.Observation{})
	clk.Advance(time.Hour)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	rc, _, errw := liveSwitch(ctx, t, clk, "evaluate", question.Slice, "--store", dir, "--root", switchRoot(t))
	if rc != exitFailed || !strings.Contains(errw, "planwright: live-switch: stopped before it finished") {
		t.Errorf("exit %d, stderr %q; want the stop named", rc, errw)
	}
	if got := switchState(t, dir); got != store.SwitchOff {
		t.Errorf("a stopped turn left the switch %s", got)
	}
}

// The command opens only a store that already exists: a place with none is
// refused, and nothing is created there.
func TestTheCommandNeedsAStore(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	rc, _, errw := liveSwitch(t.Context(), t, newClock(), "evaluate", question.Slice, "--store", dir, "--root", switchRoot(t))
	if rc != exitFailed || errw == "" {
		t.Errorf("exit %d, stderr %q; want a failure", rc, errw)
	}
	if _, err := os.Stat(dir); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the command made a store at %s: %v", dir, err)
	}
}

func TestLiveSwitchUsage(t *testing.T) {
	t.Parallel()
	dir, _ := switchStore(t, newClock())
	for _, args := range [][]string{
		{},
		{"flip"},
		{"evaluate"},
		{"evaluate", "a", "b"},
		{"evaluate", "no-such-slice"},
		{"on", question.Slice},
		{"on", "--approval", "a-1"},
		{"on", "no-such-slice", "--approval", "a-1"},
		{"off", question.Slice, "extra", "--approval", "a-1"},
		{"evaluate", "--approval", "a-1"},
		{"evaluate", "--bogus"},
	} {
		rc, _, errw := liveSwitch(t.Context(), t, newClock(), append(args, "--store", dir, "--root", switchRoot(t))...)
		if rc != exitUsage || !strings.Contains(errw, "usage: planwright live-switch") {
			t.Errorf("%q: exit %d, stderr %q; want the usage", args, rc, errw)
		}
	}
	_, _, errw := liveSwitch(t.Context(), t, newClock(), "evaluate", "no-such-slice", "--store", dir, "--root", switchRoot(t))
	if !strings.Contains(errw, question.Slice) {
		t.Errorf("an unknown slice's usage %q does not name the registered ones", errw)
	}
}

// A rebase to the version the switch already holds takes no write lock, so a
// busy store does not hold up the hook that asks for it.
func TestARebaseToTheSameVersionTakesNoLock(t *testing.T) {
	t.Parallel()
	dir, m := switchStore(t, newClock())
	if err := m.Rebase(t.Context(), question.Slice, "v1"); err != nil {
		t.Fatal(err)
	}
	holdLock(t, dir)
	if err := m.Rebase(t.Context(), question.Slice, "v1"); err != nil {
		t.Errorf("a rebase to the same version: %v", err)
	}
}
