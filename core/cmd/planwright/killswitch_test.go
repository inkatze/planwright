package main

import (
	"bytes"
	"database/sql"
	"errors"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"testing/iotest"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/engine"
	corehook "github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/sessions"
	"github.com/inkatze/planwright/core/internal/store"
)

// storeDB opens the store's file beside the core, as no session's call can.
func storeDB(t *testing.T, dir string) *sql.DB {
	t.Helper()
	u := url.URL{Scheme: "file", Path: filepath.Join(dir, "core.db"), RawQuery: "_pragma=busy_timeout(1000)"}
	db, err := sql.Open("sqlite", u.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	return db
}

func approve(t *testing.T, dir, id, act string) {
	t.Helper()
	if _, err := storeDB(t, dir).ExecContext(t.Context(), `INSERT INTO approvals (id,act,target,commit_sha,words,source,at) VALUES (?,?,?,?,'yes','selector',0)`,
		id, act, store.KillSwitchTarget, "c0ffee"); err != nil {
		t.Fatal(err)
	}
}

func killSwitch(t *testing.T, args ...string) (rc int, out, errw string) {
	t.Helper()
	var o, e bytes.Buffer
	rc = run(t.Context(), append([]string{"kill-switch"}, args...), fixed, &o, &e)
	return rc, o.String(), e.String()
}

func guardRun(t *testing.T, input, dir, root, script string) (rc int, out, errw string) {
	t.Helper()
	var o, e bytes.Buffer
	feed(strings.NewReader(input), func() {
		rc = run(t.Context(), []string{"guard", "ready-guard", "--store", dir, "--root", root, "--", "/bin/sh", script}, fixed, &o, &e)
	})
	return rc, o.String(), e.String()
}

// REQ-H1.3, REQ-D1.13: the kill switch is thrown only on an operator
// approval record; thrown, it returns the session to the shell path, the
// guards blocking again and the engine in shadow, the floor still denying in
// the log. With the engine live and the switch at rest, a guard's refusal is
// logged beside the engine's decision and blocks nothing.
func TestTheKillSwitchReturnsTheShellPath(t *testing.T) {
	unheld(t)
	dir := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	worker(t, dir)
	if _, err := storeDB(t, dir).ExecContext(t.Context(), `INSERT INTO live_switches (slice, state, held, reported, at) VALUES ('engine','on',0,0,0)`); err != nil {
		t.Fatal(err)
	}
	script := filepath.Join(t.TempDir(), "guard.sh")
	if err := os.WriteFile(script, []byte("cat >/dev/null\necho 'ready-guard: a ready flip needs the operator' >&2\nexit 2\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	merge := payload("Bash", `{"command":"gh pr merge 12 --squash"}`)
	// The switch answers only for the engine it was turned for: a first call
	// records this one's version, as its shadow run would have.
	if rc, _, errw := hook(t, payload("Bash", `{"command":"git status"}`), "pretooluse", "--store", dir, "--root", root); rc != exitOK {
		t.Fatalf("the first call: exit %d, %q", rc, errw)
	}

	rc, out, errw := hook(t, merge, "pretooluse", "--store", dir, "--root", root)
	if rc != exitOK || !strings.Contains(out, `"permissionDecision":"deny"`) {
		t.Fatalf("the live engine's answer: exit %d, %q, %q", rc, out, errw)
	}
	if rc, out, errw := guardRun(t, merge, dir, root, script); rc != exitOK || out != "" || errw != "" {
		t.Errorf("a guard beside the live engine passed on exit %d, %q, %q", rc, out, errw)
	}

	if rc, _, errw := killSwitch(t, "throw", "--store", dir, "--root", root, "--approval", "rec-1", "--commit", "c0ffee"); rc != exitFailed || !strings.Contains(errw, "no approval record") {
		t.Errorf("a throw without a record: exit %d, %q", rc, errw)
	}
	if _, out, _ := killSwitch(t, "status", "--store", dir, "--root", root); out != "kill-switch\tat-rest\n" {
		t.Errorf("after a refused throw: %q", out)
	}
	approve(t, dir, "rec-1", store.ActKillSwitch)
	if rc, out, errw := killSwitch(t, "throw", "--store", dir, "--root", root, "--approval", "rec-1", "--commit", "c0ffee"); rc != exitOK || out != "kill-switch\tthrown\n" {
		t.Fatalf("the throw: exit %d, %q, %q", rc, out, errw)
	}

	if rc, out, errw := hook(t, merge, "pretooluse", "--store", dir, "--root", root); rc != exitOK || out != "" {
		t.Errorf("the engine answered with the kill switch thrown: exit %d, %q, %q", rc, out, errw)
	}
	if rc, _, errw := guardRun(t, merge, dir, root, script); rc != 2 || !strings.Contains(errw, "a ready flip needs the operator") {
		t.Errorf("the guard does not block on the shell path: exit %d, %q", rc, errw)
	}
	var engineDenies, guardEntries int
	for _, l := range logLines(t, dir) {
		switch {
		case strings.Contains(l, `"tier":"floor"`) && strings.Contains(l, `"outcome":"deny"`):
			engineDenies++
		case strings.Contains(l, `"tier":"shell-guard"`) && strings.Contains(l, `"class":"ready-guard"`):
			guardEntries++
		}
	}
	if engineDenies != 2 || guardEntries != 2 {
		t.Errorf("the log holds %d floor denials and %d guard entries:\n%s", engineDenies, guardEntries, strings.Join(logLines(t, dir), "\n"))
	}
}

// D-25, REQ-H1.7: neither the engine's switch nor the session path's turns on
// with no clean closed window, on the core's own turn or on an operator's early
// go-live the settings do not allow.
func TestASwitchRefusesToTurnOnWithoutACleanWindow(t *testing.T) {
	t.Parallel()
	for _, slice := range []string{"engine", sessions.Slice.Name} {
		t.Run(slice, func(t *testing.T) { refusesWithoutAWindow(t, slice) })
	}
}

func refusesWithoutAWindow(t *testing.T, slice string) {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	worker(t, dir)
	s, err := openStore(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	m, err := hookSwitches(root, s, nil)
	if err != nil {
		t.Fatal(err)
	}
	out, err := m.Evaluate(t.Context(), slice)
	if err != nil || len(out.Flips) != 0 {
		t.Errorf("the core's turn: %+v, %v", out, err)
	}
	approve(t, dir, "rec-on", liveswitch.ActOn)
	if _, err := m.Act(t.Context(), liveswitch.Request{Act: liveswitch.ActOn, Slice: slice, Approval: "rec-on", Commit: "c0ffee"}); !errors.Is(err, liveswitch.ErrRefused) {
		t.Errorf("an early go-live: %v", err)
	}
	if m.Live(t.Context(), slice, "alpha") {
		t.Error("the switch is on")
	}
}

// Reading or moving the kill switch of a store that is not there fails, and
// makes no store.
func TestTheKillSwitchNeedsAStore(t *testing.T) {
	t.Parallel()
	for _, act := range [][]string{{"status"}, {"throw", "--approval", "rec-1", "--commit", "c0ffee"}} {
		dir := filepath.Join(t.TempDir(), "store")
		rc, out, errw := killSwitch(t, append(act, "--store", dir, "--root", settingsRoot(t))...)
		if rc != exitFailed || out != "" || errw == "" {
			t.Errorf("%s: exit %d, %q, %q; want a failure", act[0], rc, out, errw)
		}
		if _, err := os.Stat(dir); !errors.Is(err, os.ErrNotExist) {
			t.Errorf("%s made a store at %s: %v", act[0], dir, err)
		}
	}
}

// A policy that does not load is reported beside a live switch that cannot
// be built, and a guard's answer logged beside a policy that did not load is
// said to be logged.
func TestAPolicyLoadErrorIsNeverDropped(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	worker(t, dir)
	if err := os.WriteFile(filepath.Join(filepath.Dir(dir), "routine-classes.json"), []byte("{"), 0o600); err != nil {
		t.Fatal(err)
	}
	script := filepath.Join(t.TempDir(), "guard.sh")
	if err := os.WriteFile(script, []byte("cat >/dev/null\nexit 0\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	status := payload("Bash", `{"command":"git status"}`)
	rc, _, errw := guardRun(t, status, dir, root, script)
	if rc != exitOK || strings.Contains(errw, "not logged") || !strings.Contains(errw, "routine classes") {
		t.Errorf("a guard logged beside a policy that did not load: exit %d, %q", rc, errw)
	}
	if n := len(logLines(t, dir)); n != 1 {
		t.Errorf("the guard's answer was logged %d times", n)
	}
	registering(t, liveswitch.Slice{Name: "Not A Name", GoLive: "8.1", Kind: liveswitch.NoPath})
	_, _, errw = hook(t, status, "pretooluse", "--store", dir, "--root", root)
	if !strings.Contains(errw, "malformed") || !strings.Contains(errw, "routine classes") {
		t.Errorf("the hook's stderr drops an error: %q", errw)
	}
}

// A shell guard's entry is logged at an event of its own: the shadow report
// counts the engine's decisions, never the guard's answer beside one.
func TestAGuardsEntryIsNoEngineDecision(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	worker(t, dir)
	script := filepath.Join(t.TempDir(), "guard.sh")
	if err := os.WriteFile(script, []byte("cat >/dev/null\necho 'a-guard: no' >&2\nexit 2\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	status := payload("Bash", `{"command":"git status"}`)
	if rc, _, errw := hook(t, status, "pretooluse", "--store", dir, "--root", root); rc != exitOK {
		t.Fatalf("the hook: exit %d, %q", rc, errw)
	}
	if rc, _, errw := guardRun(t, status, dir, root, script); rc != 2 {
		t.Fatalf("the guard: exit %d, %q", rc, errw)
	}
	if n := len(logLines(t, dir)); n != 2 {
		t.Fatalf("the log holds %d entries, want the engine's and the guard's", n)
	}
	rc, out, errw := report(t, dir)
	if rc != exitOK || !strings.Contains(out, "decisions\t1\n") {
		t.Errorf("the report: exit %d, %q, %q; want the engine's one decision", rc, out, errw)
	}
}

// A switch on for an engine other than the one running holds no answer: the
// engine does not answer for it and a guard beside it is not silenced, so a
// changed engine whose switch is not yet rebased leaves the guards holding.
func TestASwitchOnForAnotherEngineLeavesTheGuardHolding(t *testing.T) {
	unheld(t)
	dir := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	worker(t, dir)
	if _, err := storeDB(t, dir).ExecContext(t.Context(), `INSERT INTO live_switches (slice, state, held, reported, at, version) VALUES ('engine','on',0,0,0,'an older engine')`); err != nil {
		t.Fatal(err)
	}
	script := filepath.Join(t.TempDir(), "guard.sh")
	if err := os.WriteFile(script, []byte("cat >/dev/null\necho 'ready-guard: no' >&2\nexit 2\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	merge := payload("Bash", `{"command":"gh pr merge 12 --squash"}`)
	if rc, _, errw := guardRun(t, merge, dir, root, script); rc != 2 {
		t.Errorf("the guard beside a switch on for another engine: exit %d, %q", rc, errw)
	}
}

// REQ-H1.11: an operator's edit to the routine classes is a changed engine. A
// guard beside a switch turned for the old classes holds, and the next hook
// call answers nothing and turns the switch off under a new version.
func TestAChangedPolicyIsAChangedEngine(t *testing.T) {
	unheld(t)
	dir := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	worker(t, dir)
	merge := payload("Bash", `{"command":"gh pr merge 12 --squash"}`)
	call := func() string {
		t.Helper()
		rc, out, errw := hook(t, merge, "pretooluse", "--store", dir, "--root", root)
		if rc != exitOK {
			t.Fatalf("the hook: exit %d, %q", rc, errw)
		}
		return out
	}
	call()
	db := storeDB(t, dir)
	if _, err := db.ExecContext(t.Context(), "UPDATE live_switches SET state='on' WHERE slice='engine'"); err != nil {
		t.Fatal(err)
	}
	read := func() (state, version string) {
		t.Helper()
		if err := db.QueryRowContext(t.Context(), "SELECT state, version FROM live_switches WHERE slice='engine'").Scan(&state, &version); err != nil {
			t.Fatal(err)
		}
		return state, version
	}
	if out := call(); !strings.Contains(out, `"permissionDecision":"deny"`) {
		t.Fatalf("the live engine answered %q", out)
	}
	_, was := read()
	if err := os.WriteFile(filepath.Join(filepath.Dir(dir), "routine-classes.json"), []byte(`{"version":1,"classes":[]}`), 0o600); err != nil {
		t.Fatal(err)
	}
	script := guardScript(t, "cat >/dev/null\necho 'ready-guard: no' >&2\nexit 2\n")
	if rc, _, errw := guardRun(t, merge, dir, root, script); rc != 2 {
		t.Errorf("the guard beside an engine with other classes: exit %d, %q", rc, errw)
	}
	if out := call(); out != "" {
		t.Errorf("the engine answered under classes its switch was not turned for: %q", out)
	}
	if state, version := read(); state != store.SwitchOff || version == was {
		t.Errorf("the switch is %s under %q, want it off under another version than %q", state, version, was)
	}
}

// REQ-H1.11: the engine's slice is registered under its own package's digest,
// so a change to another slice's package is not taken for a changed engine.
func TestTheEngineIsRegistered(t *testing.T) {
	t.Parallel()
	want := liveswitch.Slice{Hold: engineHold, Name: corehook.EngineSlice, GoLive: engineGoLive, Kind: liveswitch.Permission, WindowKey: liveswitch.WindowEngine, Code: engine.Code}
	for _, s := range registered {
		if s.Name == want.Name {
			if s.GoLive != want.GoLive || s.Kind != want.Kind || s.WindowKey != want.WindowKey || s.Program != "" || s.Code != want.Code || s.Hold != want.Hold {
				t.Errorf("registered %+v, want %+v", s, want)
			}
			return
		}
	}
	t.Errorf("no slice %s is registered", want.Name)
}

func guardWith(t *testing.T, in io.Reader, clk clock.Clock, errw io.Writer, dir, root, script string) (rc int, out string) {
	t.Helper()
	var o bytes.Buffer
	feed(in, func() {
		rc = run(t.Context(), []string{"guard", "a-guard", "--store", dir, "--root", root, "--", "/bin/sh", script}, clk, &o, errw)
	})
	return rc, o.String()
}

func guardScript(t *testing.T, body string) string {
	t.Helper()
	script := filepath.Join(t.TempDir(), "guard.sh")
	if err := os.WriteFile(script, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	return script
}

// A guard reads the whole payload, however far past the hook's own bound.
func TestAGuardReadsAPayloadPastTheHookBound(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	worker(t, dir)
	input := payload("Bash", `{"command":"echo `+strings.Repeat("a", corehook.MaxPayload)+`"}`)
	var e bytes.Buffer
	rc, out := guardWith(t, strings.NewReader(input), fixed, &e, dir, root, guardScript(t, "wc -c | tr -d ' '\n"))
	if rc != exitOK || out != strconv.Itoa(len(input))+"\n" {
		t.Errorf("the guard read %q of %d bytes: exit %d, %q", out, len(input), rc, e.String())
	}
}

// A payload that cannot be read whole still reaches the guard, which
// answers; the read error is reported beside its answer.
func TestAGuardRunsOnAReadError(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	worker(t, dir)
	in := io.MultiReader(strings.NewReader(payload("Bash", `{"command":"git status"}`)), iotest.ErrReader(errors.New("the pipe broke")))
	var e bytes.Buffer
	rc, _ := guardWith(t, in, fixed, &e, dir, root, guardScript(t, "cat >/dev/null\necho 'a-guard: no' >&2\nexit 2\n"))
	if rc != 2 || !strings.Contains(e.String(), "a-guard: no") || !strings.Contains(e.String(), "the pipe broke") {
		t.Errorf("a guard on a read error: exit %d, %q", rc, e.String())
	}
}

// answerWatch notes how many entries the log held when the guard's answer
// was passed on.
type answerWatch struct {
	t      *testing.T
	dir    string
	logged int
	b      bytes.Buffer
}

func (w *answerWatch) Write(p []byte) (int, error) {
	if bytes.Contains(p, []byte("a-guard: no")) {
		w.logged = len(logLines(w.t, w.dir))
	}
	return w.b.Write(p)
}

// The guard's answer is passed on before it is logged.
func TestAGuardAnswersBeforeItLogs(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	worker(t, dir)
	w := &answerWatch{t: t, dir: dir, logged: -1}
	rc, _ := guardWith(t, strings.NewReader(payload("Bash", `{"command":"git status"}`)), fixed, w, dir, root, guardScript(t, "cat >/dev/null\necho 'a-guard: no' >&2\nexit 2\n"))
	if rc != 2 || w.logged != 0 {
		t.Errorf("the answer was passed on with %d entries logged: exit %d, %q", w.logged, rc, w.b.String())
	}
	if n := len(logLines(t, dir)); n != 1 {
		t.Errorf("the guard's answer was logged %d times", n)
	}
}

// Logging a guard's answer keeps to the hook's time limit from the call's
// start: a call that spent it answers with the guard's own and logs nothing.
func TestAGuardsLoggingKeepsToTheHookLimit(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	worker(t, dir)
	clk := clock.NewFake(fixed.Now())
	// settingsRoot's resolver answers the hook's limit with 5s.
	in := &slowInput{clk: clk, spent: 5*time.Second + callMargin + time.Second, r: strings.NewReader(payload("Bash", `{"command":"git status"}`))}
	var e bytes.Buffer
	rc, _ := guardWith(t, in, clk, &e, dir, root, guardScript(t, "cat >/dev/null\necho 'a-guard: no' >&2\nexit 2\n"))
	if rc != 2 || !strings.Contains(e.String(), "a-guard: no") || !strings.Contains(e.String(), "not logged") {
		t.Errorf("a spent call: exit %d, %q", rc, e.String())
	}
	if n := len(logLines(t, dir)); n != 0 {
		t.Errorf("a spent call logged %d entries", n)
	}
}

// A routine policy the store could not give, read once in error, is not a
// changed engine: the engine's trial window and version stay as they were,
// and a live switch stays on.
func TestAnUnreadPolicyIsNoChangedEngine(t *testing.T) {
	unheld(t)
	for _, state := range []string{"off", "on"} {
		dir := filepath.Join(t.TempDir(), "store")
		root := settingsRoot(t)
		worker(t, dir)
		status := payload("Bash", `{"command":"git status"}`)
		if rc, _, errw := hook(t, status, "pretooluse", "--store", dir, "--root", root); rc != exitOK {
			t.Fatalf("the first call: exit %d, %q", rc, errw)
		}
		db := storeDB(t, dir)
		for _, q := range []string{"UPDATE live_switches SET state='" + state + "' WHERE slice='engine'", "ALTER TABLE policies RENAME TO away"} {
			if _, err := db.ExecContext(t.Context(), q); err != nil {
				t.Fatal(err)
			}
		}
		read := func() (got string) {
			t.Helper()
			if err := db.QueryRowContext(t.Context(), `SELECT s.state || ' ' || s.version || ' ' ||
				(SELECT count(*) FROM shadow_windows w WHERE w.slice='engine' AND w.ended IS NULL)
				FROM live_switches s WHERE s.slice='engine'`).Scan(&got); err != nil {
				t.Fatal(err)
			}
			return got
		}
		before := read()
		if !strings.HasPrefix(before, state+" ") || !strings.HasSuffix(before, " 1") {
			t.Fatalf("before the failed read the engine's switch is %q", before)
		}
		rc, out, errw := hook(t, status, "pretooluse", "--store", dir, "--root", root)
		if rc != exitFailed || out != "" || !strings.Contains(errw, "reading the kept policy") {
			t.Errorf("%s: a call that could not read the policy: exit %d, %q, %q", state, rc, out, errw)
		}
		if after := read(); after != before {
			t.Errorf("a failed read moved the engine's switch from %q to %q", before, after)
		}
	}
}
