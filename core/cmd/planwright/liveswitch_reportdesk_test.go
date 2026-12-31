package main

import (
	"bytes"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/question"
)

// reportDesk is one store on the question check's own rules, driven through
// the hook and the live-switch commands its slice report is made from.
type reportDesk struct {
	t         *testing.T
	clk       *clock.Fake
	dir, root string
}

func newReportDesk(t *testing.T) reportDesk {
	t.Helper()
	t.Setenv("PLANWRIGHT_SESSION_BACKEND", "stream-json")
	t.Setenv("PLANWRIGHT_FLEET_STATE_DIR", t.TempDir())
	d := reportDesk{t: t, clk: newClock(), dir: filepath.Join(t.TempDir(), "store"), root: questionRoot(t)}
	freshStore(t, d.dir, d.clk, 1)
	knobs := "case \"$*\" in *core_shadow_window*) echo 3d ;; *core_early_go_live*) echo approval-record ;; *duration*) echo 5s ;; *) echo 7 ;; esac\n"
	if err := os.WriteFile(filepath.Join(d.root, "scripts", "resolve-config-knob.sh"), []byte(knobs), 0o644); err != nil {
		t.Fatal(err)
	}
	old := mustAllowCheck
	mustAllowCheck = func(string, *policy.Policy) (string, error) { return "", nil }
	t.Cleanup(func() { mustAllowCheck = old })
	return d
}

// asks has a session put payload to the operator, and holds the hook's answer
// to a refusal where returned says so, and to none where it does not.
func (d reportDesk) asks(when, payload string, returned bool) {
	d.t.Helper()
	var out, errw bytes.Buffer
	rc := exitOK
	feed(strings.NewReader(payload), func() {
		rc = run(d.t.Context(), []string{"hook", "pretooluse", "--store", d.dir, "--root", d.root}, d.clk, &out, &errw)
	})
	denied := strings.Contains(out.String(), `"permissionDecision":"deny"`) && strings.Contains(out.String(), question.OneAsk)
	if rc != exitOK || errw.Len() != 0 || denied != returned || !returned && out.Len() != 0 {
		d.t.Errorf("%s: exit %d, the hook answered %q, stderr %q; want it returned: %v", when, rc, out.String(), errw.String(), returned)
	}
}

// says runs one live-switch verb over the question check, holds what it prints
// to want, and gives it.
func (d reportDesk) says(verb, want string, args ...string) string {
	d.t.Helper()
	rc, out, errw := liveSwitch(d.t.Context(), d.t, d.clk, append([]string{verb, question.Slice, "--store", d.dir, "--root", d.root}, args...)...)
	if rc != exitOK || errw != "" || !strings.Contains(out, want) {
		d.t.Errorf("%s: exit %d, stdout %q, stderr %q; want %q", verb, rc, out, errw, want)
	}
	return out
}

// goesLive is a trial of one question that closed clean and was turned on.
func (d reportDesk) goesLive() {
	d.t.Helper()
	d.asks("the trial's question", twoAsks, false)
	d.clk.Advance(72 * time.Hour)
	d.says("evaluate", "question-check: turned on everywhere: ")
}

// oneQuestion is twoAsks with its second question left out, which the check
// passes.
func oneQuestion() string { return strings.Replace(twoAsks, " Or should it wait?", "", 1) }

// otherBuild stands an executable whose question check has other code in for
// this one.
func otherBuild(t *testing.T) {
	t.Helper()
	other := slices.Clone(registered)
	for i := range other {
		if other[i].Name == question.Slice {
			other[i].Code = "sha256:other"
		}
	}
	registering(t, other...)
}
