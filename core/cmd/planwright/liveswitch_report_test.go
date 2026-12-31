package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/question"
)

// REQ-G1.9: the go-live task prints the report's form from the store, fills
// in the rest and records it; a form with a field left, one from the trial and
// a file that is not there are each refused.
func TestTheGoLiveTaskRecordsItsSliceReport(t *testing.T) {
	g := newReportDesk(t)
	file := filepath.Join(t.TempDir(), "report.md")
	record := func(form, want string) {
		t.Helper()
		if err := os.WriteFile(file, []byte(form), 0o600); err != nil {
			t.Fatal(err)
		}
		rc, out, errw := liveSwitch(t.Context(), t, g.clk, "record-report", question.Slice, "--report", file, "--store", g.dir, "--root", g.root)
		if rc != exitFailed || out != "" || !strings.Contains(errw, want) {
			t.Errorf("exit %d, stdout %q, stderr %q; want a refusal saying %q", rc, out, errw, want)
		}
	}
	g.goesLive()
	g.asks("the live check", twoAsks, true)
	g.asks("a question that passes", oneQuestion(), false)
	form := g.says("slice-report", "# Slice report: question-check\n")
	for _, want := range []string{"Executable: planwright " + version + " (", "Live since: 2026-12-21T12:00:00Z, everywhere\n",
		"| 0 | question | headless-worker | none | 0 | 1 | 0 |\n", "| 1 | question | headless-worker | none | 1 | 1 | 0 |\n",
		"| 1 | question | deny | 1 | 2026-12-21T12:00:00Z | 2026-12-21T12:00:00Z | " + question.OneAsk} {
		if !strings.Contains(form, want) {
			t.Errorf("the form lacks %q:\n%s", want, form)
		}
	}
	record(form, "still has a field marked TO FILL")
	record(strings.Replace(form, "Live since: ", "Live since: about ", 1), "the switch's present turn as the log holds it")
	filled := strings.ReplaceAll(form, liveswitch.ToFill, "not taken")
	if err := os.WriteFile(file, []byte(filled), 0o600); err != nil {
		t.Fatal(err)
	}
	g.says("record-report", "question-check: its slice report is recorded, sha256:", "--report", file)
	g.says("slice-report", "slice question-check's slice report recorded, with the switch on everywhere")
	g.asks("the check once reported", twoAsks, true)
	if err := os.Remove(file); err != nil {
		t.Fatal(err)
	}
	if rc, _, errw := liveSwitch(t.Context(), t, g.clk, "record-report", question.Slice, "--report", file, "--store", g.dir, "--root", g.root); rc != exitFailed || !strings.Contains(errw, "report.md") {
		t.Errorf("a missing file: exit %d, stderr %q", rc, errw)
	}
}

// A report printed after another build's question says the switch is off and
// what turned it off.
func TestASliceReportSaysWhyTheSwitchIsOff(t *testing.T) {
	g := newReportDesk(t)
	g.goesLive()
	otherBuild(t)
	g.asks("the other build's session", twoAsks, false)
	if out := g.says("slice-report", "Live since: not live\n"); !strings.Contains(out, "live switch question-check turned off: its check changed, its own code") {
		t.Errorf("the report does not say why the switch is off:\n%s", out)
	}
}
