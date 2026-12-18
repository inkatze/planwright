package main

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	corehook "github.com/inkatze/planwright/core/internal/hook"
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
	dir := filepath.Join(t.TempDir(), "store")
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
	root := questionRoot(t)
	dir := liveStore(t, root)
	rc, out, errw := hook(t, twoAsks, "pretooluse", "--store", dir, "--root", root)
	if rc != exitOK || errw != "" || !strings.Contains(out, `"permissionDecision":"deny"`) || !strings.Contains(out, question.OneAsk) {
		t.Errorf("exit %d, stdout %q, stderr %q; want the question returned", rc, out, errw)
	}
}

// liveStore is a store whose question check the core turned on, at the
// version this build records for root's rules.
func liveStore(t *testing.T, root string) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "store")
	if rc, _, errw := hook(t, twoAsks, "pretooluse", "--store", dir, "--root", root); rc != exitOK {
		t.Fatalf("exit %d: %s", rc, errw)
	}
	rules, err := question.Load(t.Context(), root)
	if err != nil {
		t.Fatal(err)
	}
	s, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1, Clock: fixed})
	if err != nil {
		t.Fatal(err)
	}
	v := corehook.CheckVersion(version+" "+revision(), rules)
	err = s.UpdateSwitch(t.Context(), question.Slice, nil, func(store.Switch, time.Time) (*store.SwitchWrite, error) {
		return &store.SwitchWrite{State: store.SwitchOn, Version: v}, nil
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

// The hook's whole call ends below the harness's timeout for it, and the
// question check's rules read takes only what the engine left of the limit.
func TestOneDeadlineForTheHookCall(t *testing.T) {
	b, err := os.ReadFile(filepath.Join(repo(t), "hooks", "hooks.json"))
	if err != nil {
		t.Fatal(err)
	}
	var reg struct {
		Hooks map[string][]struct {
			Hooks []struct {
				Command string `json:"command"`
				Timeout int    `json:"timeout"`
			} `json:"hooks"`
		} `json:"hooks"`
	}
	if err := json.Unmarshal(b, &reg); err != nil {
		t.Fatal(err)
	}
	found := false
	for _, group := range reg.Hooks["PreToolUse"] {
		for _, h := range group.Hooks {
			if strings.Contains(h.Command, "core-shadow-hook.sh") {
				found = true
				if time.Duration(h.Timeout)*time.Second <= callLimit {
					t.Errorf("the harness gives the hook %ds, not more than its call limit %s", h.Timeout, callLimit)
				}
			}
		}
	}
	if !found {
		t.Fatal("hooks.json registers no shadow hook at PreToolUse")
	}
	s, err := store.Open(t.Context(), store.Options{Dir: filepath.Join(t.TempDir(), "store"), BusyTimeout: time.Second, Snapshots: 1, Clock: fixed})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	q, err := questions(budget{clk: fixed, end: fixed.Now()}, questionRoot(t), s)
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
	want := liveswitch.Slice{Name: question.Slice, GoLive: question.GoLive, Kind: liveswitch.NoPath}
	for _, s := range registered {
		if s.Name == want.Name {
			if s.GoLive != want.GoLive || s.Kind != want.Kind || s.WindowKey != "" || s.Program != "" {
				t.Errorf("registered %+v, want %+v", s, want)
			}
			return
		}
	}
	t.Errorf("no slice %s is registered", want.Name)
}
