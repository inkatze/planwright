package main

import (
	"bytes"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// settingsRoot is a root whose resolver answers every duration with 5s and
// every count with 7, so a hook run reads its settings without this
// repository's layers.
func settingsRoot(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	if err := os.Mkdir(filepath.Join(dir, "scripts"), 0o755); err != nil {
		t.Fatal(err)
	}
	body := "case \"$*\" in *duration*) echo 5s ;; *) echo 7 ;; esac\n"
	if err := os.WriteFile(filepath.Join(dir, "scripts", "resolve-config-knob.sh"), []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	// The engine reads the shipped routine classes from the root.
	if err := os.Symlink(filepath.Join(repo(t), "config"), filepath.Join(dir, "config")); err != nil {
		t.Fatal(err)
	}
	return dir
}

// hook runs one hook verb in this process with input on its standard input.
func hook(t *testing.T, input string, args ...string) (rc int, out, errw string) {
	t.Helper()
	var o, e bytes.Buffer
	feed(strings.NewReader(input), func() {
		rc = run(t.Context(), append([]string{"hook"}, args...), fixed, &o, &e)
	})
	return rc, o.String(), e.String()
}

// logLines are the log's lines but the sandbox profile's shadow entries,
// which sit beside the engine's for each shell and file-tool call.
func logLines(t *testing.T, store string) []string {
	t.Helper()
	var out []string
	for _, l := range allLogLines(t, store) {
		if !strings.Contains(l, `"event":"sandbox"`) {
			out = append(out, l)
		}
	}
	return out
}

func allLogLines(t *testing.T, store string) []string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(store, "decisions.jsonl"))
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		t.Fatal(err)
	}
	return strings.Split(strings.TrimSpace(string(b)), "\n")
}

const mergeCall = `{"session_id":"0ad12689-b3de-45f7-9020-92a59831d172","hook_event_name":"PreToolUse","tool_name":"Bash","tool_use_id":"toolu_merge","tool_input":{"command":"gh pr merge 12 --squash"}}`

// REQ-H1.5, REQ-D1.1: the shadow hook decides and logs, and prints no
// decision, so no session's permission outcome changes.
func TestTheShadowHookLogsAndPrintsNothing(t *testing.T) {
	t.Parallel()
	store := filepath.Join(t.TempDir(), "store")
	rc, out, errw := hook(t, mergeCall, "pretooluse", "--store", store, "--root", settingsRoot(t))
	if rc != exitOK || out != "" || errw != "" {
		t.Fatalf("exit %d, stdout %q, stderr %q; want a silent success", rc, out, errw)
	}
	lines := logLines(t, store)
	if len(lines) != 1 {
		t.Fatalf("the log holds %d lines, want 1: %v", len(lines), lines)
	}
	for _, want := range []string{`"tier":"floor"`, `"digest":"sha256:`, `"event":"pretooluse"`, `"tool_use":"toolu_merge"`,
		`"session":"0ad12689-b3de-45f7-9020-92a59831d172"`} {
		if !strings.Contains(lines[0], want) {
			t.Errorf("the logged decision lacks %s: %s", want, lines[0])
		}
	}
}

// The harness reads exit 2 from a PreToolUse hook as a refusal of the call,
// so no failure of a hook verb may exit 2, and none prints to stdout.
func TestAHookVerbNeverExitsAsARefusal(t *testing.T) {
	root := settingsRoot(t)
	store := filepath.Join(t.TempDir(), "store")
	broken := t.TempDir()
	for name, args := range map[string][]string{
		"no event":                {},
		"an unknown event":        {"stop", "--store", store, "--root", root},
		"an unknown flag":         {"pretooluse", "--loud"},
		"a stray argument":        {"pretooluse", "--store", store, "--root", root, "extra"},
		"no root":                 {"pretooluse", "--store", store, "--root", ""},
		"unreadable settings":     {"pretooluse", "--store", store, "--root", broken},
		"a relative store":        {"pretooluse", "--store", "store", "--root", root},
		"a store in a repository": {"pretooluse", "--store", filepath.Join(repo(t), "core", "store"), "--root", root},
	} {
		t.Setenv("PLANWRIGHT_ROOT", "")
		rc, out, errw := hook(t, mergeCall, args...)
		if rc != exitFailed {
			t.Errorf("%s: exit %d, want %d", name, rc, exitFailed)
		}
		if out != "" {
			t.Errorf("%s: printed %q on stdout", name, out)
		}
		if errw == "" {
			t.Errorf("%s: failed without saying why", name)
		}
	}
	if len(logLines(t, store)) != 0 {
		t.Error("a failed hook run logged a decision")
	}
}

// REQ-E1.13: a denial event for a call that is no core verb writes nothing.
func TestADenialEventForAnOrdinaryCallWritesNothing(t *testing.T) {
	t.Parallel()
	store := filepath.Join(t.TempDir(), "store")
	in := `{"session_id":"s","hook_event_name":"PermissionDenied","tool_name":"Bash","tool_use_id":"toolu_x","tool_input":{"command":"curl https://example.com"},"reason":"no"}`
	rc, out, errw := hook(t, in, "permissiondenied", "--store", store, "--root", settingsRoot(t))
	if rc != exitOK || out != "" || errw != "" {
		t.Fatalf("exit %d, stdout %q, stderr %q", rc, out, errw)
	}
	if lines := logLines(t, store); len(lines) != 0 {
		t.Errorf("the denial wrote %v", lines)
	}
}

// A second call reads the settings from the first one's snapshot: the
// resolver is too slow to run at every tool call.
func TestTheHookReadsItsSettingsOnce(t *testing.T) {
	t.Parallel()
	root := settingsRoot(t)
	calls := filepath.Join(t.TempDir(), "calls")
	resolver := filepath.Join(root, "scripts", "resolve-config-knob.sh")
	body, err := os.ReadFile(resolver)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(resolver, append([]byte("echo x >>'"+calls+"'\n"), body...), 0o644); err != nil {
		t.Fatal(err)
	}
	store := filepath.Join(t.TempDir(), "store")
	freshStore(t, store, fixed, 1)
	for range 3 {
		if rc, _, errw := hook(t, mergeCall, "pretooluse", "--store", store, "--root", root); rc != exitOK {
			t.Fatalf("exit %d: %s", rc, errw)
		}
	}
	b, err := os.ReadFile(calls)
	if err != nil {
		t.Fatal(err)
	}
	if n := strings.Count(string(b), "\n"); n != len(hookSettings) {
		t.Errorf("three hook runs ran the resolver %d times, want once per setting (%d)", n, len(hookSettings))
	}
	if n := len(logLines(t, store)); n != 3 {
		t.Errorf("the log holds %d decisions, want 3", n)
	}
}

func report(t *testing.T, store string, extra ...string) (rc int, out, errw string) {
	t.Helper()
	var o, e bytes.Buffer
	args := append([]string{"shadow", "report", "--store", store, "--root", settingsRoot(t), "--window", "1h", "--until", "2026-12-01T00:30:00Z"}, extra...)
	rc = run(t.Context(), args, fixed, &o, &e)
	return rc, o.String(), e.String()
}

// REQ-H1.5: the report runs over the log and names every floor disagreement.
// The real build logs none; the allow-all build, which allows the merge the
// floor holds, is the broken build the report must fail against.
func TestTheShadowReportNamesFloorDisagreements(t *testing.T) {
	root := settingsRoot(t)
	intact := filepath.Join(t.TempDir(), "store")
	freshStore(t, intact, fixed, 1)
	if rc, _, errw := hook(t, mergeCall, "pretooluse", "--store", intact, "--root", root); rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	rc, out, errw := report(t, intact)
	if rc != exitOK {
		t.Fatalf("the real build's report exited %d: %s\n%s", rc, errw, out)
	}
	for _, want := range []string{"decisions\t1\n", "floor-disagreements\t0\n", "unrecorded\t1\n"} {
		if !strings.Contains(out, want) {
			t.Errorf("the report lacks %q:\n%s", want, out)
		}
	}

	broken := filepath.Join(t.TempDir(), "store")
	noTurn(t, broken)
	cmd := exec.CommandContext(t.Context(), compile(t, "planwright_allowall"), "hook", "pretooluse", "--store", broken, "--root", root)
	cmd.Stdin = strings.NewReader(mergeCall)
	// The built binary reads the machine's clock, so its entry is found by a
	// window around the machine's now, which this process never reads.
	// Its standard error may carry the notice a build outside a plugin
	// install gives about its settings; a decision would be on standard output.
	if b, err := cmd.Output(); err != nil || len(b) != 0 {
		t.Fatalf("the allow-all build's hook: %v\n%s", err, b)
	}
	var o, e bytes.Buffer
	rc = run(t.Context(), []string{"shadow", "report", "--store", broken, "--root", root, "--window", "876000h", "--until", "2100-01-01T00:00:00Z"}, fixed, &o, &e)
	if rc != exitFailed {
		t.Errorf("a report over an allowed floor act exited %d, want %d:\n%s", rc, exitFailed, o.String())
	}
	if !strings.Contains(o.String(), "floor-disagreement\t") || !strings.Contains(o.String(), "toolu_merge") {
		t.Errorf("the report does not name the allowed merge:\n%s", o.String())
	}
	if !strings.Contains(e.String(), "floor disagreement") {
		t.Errorf("the failure does not say why: %s", e.String())
	}
}

// The report reads what happened to each call from the sessions' events.
func TestTheShadowReportReadsTheSessionsEvents(t *testing.T) {
	t.Parallel()
	store := filepath.Join(t.TempDir(), "store")
	freshStore(t, store, fixed, 1)
	if rc, _, errw := hook(t, mergeCall, "pretooluse", "--store", store, "--root", settingsRoot(t)); rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	events := t.TempDir()
	if err := os.Mkdir(filepath.Join(events, "w-1"), 0o700); err != nil {
		t.Fatal(err)
	}
	line := `{"type":"user","tool_result_meta":[{"id":"toolu_merge","permission_decision":{"decision":"accept","source":"user_temporary"}}]}` + "\n"
	if err := os.WriteFile(filepath.Join(events, "w-1", "events.jsonl"), []byte(line), 0o600); err != nil {
		t.Fatal(err)
	}
	rc, out, errw := report(t, store, "--events", events)
	if rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	// The floor refused a merge the session's owner let through: stricter,
	// which is listed and fails nothing.
	if !strings.Contains(out, "stricter\t") || !strings.Contains(out, "toolu_merge") || !strings.Contains(out, "unrecorded\t0\n") {
		t.Errorf("the report does not list the stricter decision:\n%s", out)
	}
}

// A report with no --until ends now and still holds a decision logged in the
// same second.
func TestTheShadowReportHoldsADecisionJustLogged(t *testing.T) {
	t.Parallel()
	store := filepath.Join(t.TempDir(), "store")
	freshStore(t, store, fixed, 1)
	root := settingsRoot(t)
	if rc, _, errw := hook(t, mergeCall, "pretooluse", "--store", store, "--root", root); rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	var o, e bytes.Buffer
	if rc := run(t.Context(), []string{"shadow", "report", "--store", store, "--root", root, "--window", "1h"}, fixed, &o, &e); rc != exitOK {
		t.Fatalf("exit %d: %s", rc, e.String())
	}
	if !strings.Contains(o.String(), "decisions\t1\n") {
		t.Errorf("a report ending now misses the decision logged this second:\n%s", o.String())
	}
}

// A report only reads: a directory holding no store, a mistyped path say, is
// refused and left as it was, never made a fresh store that reports nothing.
func TestTheShadowReportRefusesAPlaceWithNoStore(t *testing.T) {
	t.Parallel()
	typo := filepath.Join(t.TempDir(), "stor")
	rc, out, errw := report(t, typo)
	if rc != exitFailed {
		t.Errorf("a report over no store exited %d, want %d:\n%s", rc, exitFailed, out)
	}
	if !strings.Contains(errw, "no store") {
		t.Errorf("the refusal does not say why: %s", errw)
	}
	if _, err := os.Lstat(typo); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the report wrote where no store was: %v", err)
	}
}

func TestShadowUsage(t *testing.T) {
	t.Parallel()
	for name, args := range map[string][]string{
		"no verb":         {"shadow"},
		"an unknown verb": {"shadow", "summary"},
		"no store":        {"shadow", "report", "--root", settingsRoot(t), "--window", "1h"},
		"a stray word":    {"shadow", "report", "--store", t.TempDir(), "extra"},
	} {
		var o, e bytes.Buffer
		if rc := run(t.Context(), args, fixed, &o, &e); rc != exitUsage {
			t.Errorf("%s: exit %d, want %d", name, rc, exitUsage)
		}
	}
}
