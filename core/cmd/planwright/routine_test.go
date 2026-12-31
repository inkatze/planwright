package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/store"
)

// worker gives the store at dir the fixture worker's row, as its launch
// would.
func worker(t *testing.T, dir string) {
	t.Helper()
	freshStore(t, dir, fixed, 1)
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: fixed})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if err := s.PutSession(t.Context(), store.Session{ID: workerID, Type: call.HeadlessWorker, Program: "alpha",
		Branch: "planwright/alpha/task-1", Worktree: "/w/unit"}); err != nil {
		t.Fatal(err)
	}
}

func payload(tool, input string) string {
	return `{"session_id":"` + workerID + `","hook_event_name":"PreToolUse","tool_name":"` + tool + `","tool_use_id":"toolu_1","cwd":"/w/unit","tool_input":` + input + `}`
}

const workerID = "6c1c7e0e-5b1e-4f0e-9a51-6f3c2a8f1d10"

// REQ-E1.1: a routine-class call is allowed with no prompt and logged; the
// hook, in shadow, still answers the harness nothing.
func TestARoutineCallIsAllowedAndLogged(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	worker(t, dir)
	rc, out, errw := hook(t, payload("Bash", `{"command":"git status --short"}`), "pretooluse", "--store", dir, "--root", settingsRoot(t))
	if rc != exitOK || out != "" || errw != "" {
		t.Fatalf("exit %d, stdout %q, stderr %q", rc, out, errw)
	}
	lines := logLines(t, dir)
	if len(lines) != 1 {
		t.Fatalf("the log holds %v", lines)
	}
	for _, want := range []string{`"outcome":"allow"`, `"tier":"parser"`, `"class":"read-only-git"`} {
		if !strings.Contains(lines[0], want) {
			t.Errorf("the logged decision lacks %s: %s", want, lines[0])
		}
	}
}

// REQ-D1.16, REQ-E1.17: a question holding a command the session may run is
// refused with its path, the asking session's kind, in the log.
func TestAQuestionRefusalLogsItsPath(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	worker(t, dir)
	ask := `{"questions":[{"question":"May I run ` + "`mise run test`" + `?","header":"Tests","multiSelect":false,"options":[{"label":"Yes","description":"runs the tests"},{"label":"No","description":"skips them"}]}]}`
	rc, _, errw := hook(t, payload("AskUserQuestion", ask), "pretooluse", "--store", dir, "--root", questionRoot(t))
	if rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	lines := logLines(t, dir)
	if len(lines) == 0 || !strings.Contains(lines[0], `"outcome":"deny"`) || !strings.Contains(lines[0], `"path":"session:headless-worker"`) {
		t.Errorf("the engine's entry: %v", lines)
	}
}

// REQ-E1.1: an operator's policy naming a floor act is refused at load; the
// hook still decides and logs, under the policy kept before it, and says why
// it failed.
func TestABadOperatorPolicyKeepsThePreviousOne(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	dir := filepath.Join(home, "store")
	worker(t, dir)
	root := settingsRoot(t)
	gitStatus := payload("Bash", `{"command":"git status --short"}`)
	if rc, _, errw := hook(t, gitStatus, "pretooluse", "--store", dir, "--root", root); rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	bad := `{"version":1,"classes":[{"name":"x","tools":["PushNotification"]}]}`
	if err := os.WriteFile(filepath.Join(home, "routine-classes.json"), []byte(bad), 0o600); err != nil {
		t.Fatal(err)
	}
	rc, out, errw := hook(t, gitStatus, "pretooluse", "--store", dir, "--root", root)
	if rc != exitFailed || out != "" || !strings.Contains(errw, "routine classes") {
		t.Errorf("exit %d, stdout %q, stderr %q", rc, out, errw)
	}
	lines := logLines(t, dir)
	if len(lines) != 2 || !strings.Contains(lines[1], `"class":"read-only-git"`) {
		t.Errorf("the second call was not decided under the kept policy: %v", lines)
	}
}

// A new routine policy is written to the store only once the call is
// answered and logged, so a store slow to take it costs the call neither, and
// it is kept for a later load that fails.
func TestAPolicyIsKeptAfterTheDecisionIsLogged(t *testing.T) {
	t.Parallel()
	for name, verb := range map[string]func(t *testing.T, dir, root string){
		"the hook": func(t *testing.T, dir, root string) {
			t.Helper()
			if rc, _, errw := hook(t, payload("Bash", `{"command":"git status"}`), "pretooluse", "--store", dir, "--root", root); rc != exitOK {
				t.Fatalf("exit %d, %q", rc, errw)
			}
		},
		"a guard": func(t *testing.T, dir, root string) {
			t.Helper()
			if rc, _, errw := guardRun(t, payload("Bash", `{"command":"git status"}`), dir, root, guardScript(t, "cat >/dev/null\nexit 0\n")); rc != exitOK {
				t.Fatalf("exit %d, %q", rc, errw)
			}
		},
	} {
		dir := filepath.Join(t.TempDir(), "store")
		root := settingsRoot(t)
		worker(t, dir)
		db := storeDB(t, dir)
		// The log's length as the policy lands: nothing was logged yet when
		// the policy goes first.
		if _, err := db.ExecContext(t.Context(), `CREATE TABLE kept_after (n INTEGER);
			CREATE TRIGGER kept AFTER INSERT ON policies BEGIN INSERT INTO kept_after SELECT count(*) FROM decisions; END`); err != nil {
			t.Fatal(err)
		}
		verb(t, dir, root)
		var logged int
		if err := db.QueryRowContext(t.Context(), "SELECT n FROM kept_after").Scan(&logged); err != nil {
			t.Fatalf("%s: the policy was not kept: %v", name, err)
		}
		if logged == 0 {
			t.Errorf("%s: the policy was written before the decision was logged", name)
		}
	}
}

// The hook keeps a new routine policy on the harness's refusal of a call too,
// though it logs no decision for one.
func TestARefusedCallKeepsThePolicy(t *testing.T) {
	t.Parallel()
	dir := filepath.Join(t.TempDir(), "store")
	worker(t, dir)
	if rc, _, errw := hook(t, payload("Bash", `{"command":"git status"}`), "permissiondenied", "--store", dir, "--root", settingsRoot(t)); rc != exitOK {
		t.Fatalf("exit %d, %q", rc, errw)
	}
	var kept int
	if err := storeDB(t, dir).QueryRowContext(t.Context(), "SELECT count(*) FROM policies").Scan(&kept); err != nil || kept != 1 {
		t.Errorf("the store holds %d policies, %v; want the one loaded", kept, err)
	}
}
