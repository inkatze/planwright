package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/admission"
	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	corehook "github.com/inkatze/planwright/core/internal/hook"
	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/sandbox"
	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/sessions"
	"github.com/inkatze/planwright/core/internal/tiers"
)

// closedWindows is a store whose registered slices each recorded this
// executable's own check, on the rules under the root returned, over a window
// that has closed clean. The must-allow check passes and gives the digest of
// the policy it was handed.
func closedWindows(t *testing.T, clk *clock.Fake) (dir, root string) {
	t.Helper()
	old := mustAllowCheck
	mustAllowCheck = func(_ string, routine *policy.Policy) (string, error) { return routine.Digest, nil }
	t.Cleanup(func() { mustAllowCheck = old })
	dir, m := switchStore(t, clk)
	root = switchRoot(t)
	for _, d := range []string{"config", "tests", "doctrine", "scripts/rule-block.sh", "scripts/spec-parse.sh"} {
		if err := os.Symlink(filepath.Join(repo(t), d), filepath.Join(root, d)); err != nil {
			t.Fatal(err)
		}
	}
	rules, err := question.Load(t.Context(), root)
	if err != nil {
		t.Fatal(err)
	}
	body, err := os.ReadFile(filepath.Join(root, "config", policy.Name))
	if err != nil {
		t.Fatal(err)
	}
	for slice, digest := range map[string]string{
		question.Slice: rules.Digest, corehook.EngineSlice: digestOf(body), sandbox.Slice.Name: "", service.Slice.Name: "",
	} {
		for _, typ := range call.Types() {
			shadowInput(t, m, slice, digest, liveswitch.Observation{SessionType: typ})
		}
	}
	for _, typ := range call.Types() {
		shadowInput(t, m, sessions.Slice.Name, "", liveswitch.Observation{SessionType: typ})
	}
	shadowInput(t, m, admission.Slice.Name, "", liveswitch.Observation{})
	shadowInput(t, m, tiers.Slice.Name, "", liveswitch.Observation{})
	clk.Advance(time.Hour)
	return dir, root
}

// REQ-H1.5, REQ-H1.6: the core's turn holds each registered slice to the
// version it tested: the engine's with the routine policy the must-allow
// check judged, the question check's with its rule block, the sandbox
// profile's, service mode's, the session path's, the launch check's and the
// tiers' with none. Every one
// recorded under that version goes on.
func TestEachRegisteredSliceGoesOnUnderTheVersionTested(t *testing.T) {
	clk := newClock()
	dir, root := closedWindows(t, clk)
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", "--store", dir, "--root", root)
	if rc != exitOK {
		t.Errorf("exit %d, stderr %q", rc, errw)
	}
	for _, s := range registered {
		if !strings.Contains(out, s.Name+": turned on") {
			t.Errorf("%s did not go on: %q", s.Name, out)
		}
	}
}

// The hook records the engine under the version a turn tests: its own code
// with the routine policy in force.
func TestTheHookRecordsTheEngineVersionATurnTests(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "store")
	root := settingsRoot(t)
	worker(t, dir)
	if rc, _, errw := hook(t, payload("Bash", `{"command":"git status"}`), "pretooluse", "--store", dir, "--root", root); rc != exitOK {
		t.Fatalf("exit %d, stderr %q", rc, errw)
	}
	body, err := os.ReadFile(filepath.Join(root, "config", policy.Name))
	if err != nil {
		t.Fatal(err)
	}
	rules, err := rulesInForce(root)(t.Context(), corehook.EngineSlice, digestOf(body))
	if err != nil {
		t.Fatal(err)
	}
	s, m, err := openSwitches(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if ok, err := m.Current(t.Context(), corehook.EngineSlice, rules); err != nil || !ok {
		t.Errorf("the version the hook recorded is the one tested: %v, %v", ok, err)
	}
}

// A routine policy changed since the engine last recorded its check holds the
// engine, and says so, while the slices that do not read it go on.
func TestAChangedPolicyHoldsTheEngineAlone(t *testing.T) {
	clk := newClock()
	dir, root := closedWindows(t, clk)
	body, err := os.ReadFile(filepath.Join(root, "config", policy.Name))
	if err != nil {
		t.Fatal(err)
	}
	own := []byte(string(body) + "\n")
	if err := os.WriteFile(filepath.Join(filepath.Dir(dir), policy.Name), own, 0o600); err != nil {
		t.Fatal(err)
	}
	rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", "--store", dir, "--root", root)
	if rc != exitOK {
		t.Errorf("exit %d, stderr %q", rc, errw)
	}
	for _, want := range []string{
		corehook.EngineSlice + ": no change: its shadow window closed clean, but the check recorded for it",
		digestOf(own), question.Slice + ": turned on", sandbox.Slice.Name + ": turned on",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("stdout %q does not say %q", out, want)
		}
	}
}

// The must-allow check gives the digest of the policy it judged, passing or
// not.
func TestTheMustAllowCheckNamesThePolicyItJudged(t *testing.T) {
	for _, root := range []string{"", repo(t)} {
		if judged, _ := mustAllowPasses(root, &policy.Policy{Version: 1, Digest: "sha256:p"}); judged != "sha256:p" {
			t.Errorf("root %q: judged %q, want the digest of the policy given", root, judged)
		}
	}
}

// Rules that are not known for a slice are an error, never an empty digest.
func TestRulesInForceNamesWhatItCannotRead(t *testing.T) {
	read := rulesInForce(t.TempDir())
	for slice, judged := range map[string]string{corehook.EngineSlice: "", question.Slice: "sha256:p", "step-machine": "sha256:p"} {
		if d, err := read(t.Context(), slice, judged); err == nil {
			t.Errorf("%s: read the digest %q; want an error", slice, d)
		}
	}
}

// A rule block naming a rule this build has no judge for is no version a turn
// tested: the hook keeps that check in shadow, so no turn takes it live.
func TestRulesThisBuildCannotJudgeAreNoneTested(t *testing.T) {
	root := t.TempDir()
	if err := os.Mkdir(filepath.Join(root, "scripts"), 0o755); err != nil {
		t.Fatal(err)
	}
	for id, judged := range map[string]bool{question.OneAsk: true, "selector-from-the-future": false} {
		body := `printf 'rule\t%s\ts\ttest\t%s\tf\tc\n' ` + id + " " + question.CodeHome + "\n"
		if err := os.WriteFile(filepath.Join(root, "scripts", "rule-block.sh"), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
		d, err := rulesInForce(root)(t.Context(), question.Slice, "")
		if judged && (err != nil || d == "") || !judged && (err == nil || d != "" || !strings.Contains(err.Error(), id)) {
			t.Errorf("%s: read the digest %q, %v; want a digest: %v", id, d, err, judged)
		}
	}
}
