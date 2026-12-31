package liveswitch

import (
	"context"
	"fmt"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/store"
)

// judge logs one of the slice's own entries, as its shadow run does.
func (f *fixture) judge(s Slice, outcome, reason string) {
	f.t.Helper()
	err := f.st.LogDecision(context.Background(), store.DecisionEntry{Event: "question", Kind: call.Subagent, Program: "planwright",
		Outcome: outcome, Tier: s.Name, Class: s.Name, Reason: reason, Digest: "sha256:q"})
	if err != nil {
		f.t.Fatal(err)
	}
}

func (f *fixture) report(s Slice) string {
	f.t.Helper()
	out, err := f.SliceReport(context.Background(), s.Name, "planwright 1.2.3", f.clk.Now())
	if err != nil {
		f.t.Fatal(err)
	}
	return out
}

// has fails for each line the report lacks.
func has(t *testing.T, report string, lines ...string) {
	t.Helper()
	for _, l := range lines {
		if !strings.Contains("\n"+report, "\n"+l+"\n") {
			t.Errorf("the report lacks %q:\n%s", l, report)
		}
	}
}

// REQ-G1.9: the report counts what the slice judged before its switch turned
// on apart from what it judged after, lists why it did not allow the rest, and
// leaves each of the six measures to be filled.
func TestASliceReportCountsTheTrialApartFromTheLiveTime(t *testing.T) {
	f := build(t, question, engine)
	f.see(question, "")
	f.judge(question, "allow", "")
	f.judge(question, "deny", "selector-one-ask: two | asks")
	f.judge(engine, "deny", "another slice's own")
	trial := f.report(question)
	has(t, trial, "# Slice report: question-check", "Go-live task: 5.2", "Executable: planwright 1.2.3", "Live since: not live",
		"| 0 | question | subagent | planwright | 1 | 1 | 0 |")

	f.clk.Advance(2 * day)
	if out := f.eval(); len(out.Flips) != 1 {
		t.Fatalf("the switch did not turn on: %+v", out)
	}
	f.judge(question, "deny", "selector-one-ask: two | asks")
	f.clk.Advance(day)
	f.judge(question, "deny", "selector-one-ask: two | asks")
	f.judge(question, "ask", "the question check cannot read its rules: gone")
	live := f.report(question)
	has(t, live, "Live since: 2026-12-03T12:00:00Z, everywhere", "    question-check: on",
		"1. 2026-12-03T12:00:00Z: live switch question-check turned on: its shadow window closed clean and the must-allow set passed",
		"| 0 | question | subagent | planwright | 1 | 1 | 0 |",
		"| 1 | question | subagent | planwright | 0 | 2 | 1 |",
		`| 0 | question | deny | 1 | 2026-12-01T12:00:00Z | 2026-12-01T12:00:00Z | selector-one-ask: two \| asks |`,
		`| 1 | question | deny | 2 | 2026-12-03T12:00:00Z | 2026-12-04T12:00:00Z | selector-one-ask: two \| asks |`,
		"| 1 | question | ask | 1 | 2026-12-04T12:00:00Z | 2026-12-04T12:00:00Z | the question check cannot read its rules: gone |")
	for _, name := range []string{"Prompts per unit", "Prompt wait", "Mission-control turns per day", "Review time", "CI rounds per pull request", "Handovers per day"} {
		has(t, live, "| "+name+" | TO FILL | TO FILL | TO FILL |")
	}
	if strings.Contains(live, "another slice's own") {
		t.Error("the report holds another slice's entries")
	}
}

// A report of many reasons lists the most frequent and says how many it left
// out.
func TestASliceReportBoundsTheReasonsItLists(t *testing.T) {
	f := build(t, question)
	for i := range refusalsShown + 2 {
		f.judge(question, "deny", fmt.Sprintf("reason %03d", i))
	}
	f.judge(question, "deny", "reason 101")
	out := f.report(question)
	if n := strings.Count(out, "| reason "); n != refusalsShown {
		t.Errorf("%d reasons listed, want %d", n, refusalsShown)
	}
	if !strings.Contains(out, "| 2 | 2026-12-01T12:00:00Z | 2026-12-01T12:00:00Z | reason 101 |") {
		t.Error("the most frequent reason is not listed")
	}
	has(t, out, "Not listed: 2 entries, with 2 further reasons.")
}

// REQ-G1.9: only a whole report of the slice's present go-live is recorded.
func TestOnlyAFilledReportOfThisGoLiveIsRecorded(t *testing.T) {
	f := build(t, question)
	refused := func(form, why string) {
		t.Helper()
		before := len(f.logged())
		if _, err := f.RecordSliceReport(context.Background(), question.Name, form); err == nil || !strings.Contains(err.Error(), why) {
			t.Errorf("recording gave %v, want a refusal saying %q", err, why)
		}
		if len(f.logged()) != before {
			t.Error("a refused report was logged")
		}
	}
	filled := func() string { return strings.ReplaceAll(f.report(question), ToFill, "not taken") }

	f.see(question, "")
	trial := filled()
	refused(trial, "is not live")
	f.clk.Advance(2 * day)
	f.eval()
	refused(trial, "the switch's present turn as the log holds it")
	refused(f.report(question), "still has a field marked TO FILL")
	refused("", `does not start "# Slice report: question-check"`)
	refused(strings.Replace(filled(), question.Name, "engine", 1), "does not start")

	// A question's own words may hold the mark, and one input's entry is no turn.
	f.judge(question, "deny", `the question holds the bracketed tag "[TO FILL]"; drop it`)
	f.judge(question, "deny", `the question holds the bracketed tag "[a|TO FILL]"; drop it`)
	if err := f.st.LogDecision(context.Background(), store.DecisionEntry{Outcome: store.Excused, Tier: Tier, Class: question.Name, Reason: "one input", Digest: "sha256:q"}); err != nil {
		t.Fatal(err)
	}
	form := strings.ReplaceAll(f.report(question), "| "+ToFill, "| not taken")
	refused(form, "still has a field marked TO FILL")
	form = strings.ReplaceAll(form, "\n"+ToFill+"\n", "\nnone\n")
	if !strings.Contains(form, "[TO FILL]") || strings.Contains(form, "one input") {
		t.Errorf("the form does not hold the question's reason, or lists one input among the turns:\n%s", form)
	}
	const row = "| Prompt wait | not taken | not taken | not taken |\n"
	for with, why := range map[string]string{
		"":                             `does not fill the row of "Prompt wait"`,
		"| Prompt wait | 3 | | no |\n": `does not fill the row of "Prompt wait"`,
		"| Prompt wait | 3 | 2 |\n":    `does not fill the row of "Prompt wait"`,
		"| Prompt wait | 3 | **TO FILL** | no |\n":             "still has a field marked TO FILL",
		"| Prompt wait | 3 | TO FILL (later) | no |\n":         "still has a field marked TO FILL",
		"| Prompt wait | 3 | to fill | no |\n":                 "still has a field marked TO FILL",
		"| Prompt wait | 3 | [to fill] | no |\n":               "still has a field marked TO FILL",
		"| Prompt wait | 3 | median 4 s, p90 TO FILL | no |\n": "still has a field marked TO FILL",
	} {
		refused(strings.Replace(form, row, with, 1), why)
	}
	refused(strings.Replace(form, "\nnone\n", "\n- TO FILL\n", 1), "still has a field marked TO FILL")
	refused(strings.Replace(form, "\nnone\n", "\n", 1), `says nothing under "## Raised to the operator"`)
	refused(strings.Replace(form, "\nnone\n", "\n\n## Notes\n\nnone\n", 1), `says nothing under "## Raised to the operator"`)
	cut, _, _ := strings.Cut(form, "\n## Raised")
	refused(cut, `says nothing under "## Raised to the operator"`)

	// Every field counts, in whatever order the parts stand.
	fill := func(s string) string { return strings.ReplaceAll(s, ToFill, "not taken") }
	copied, rest, _ := strings.Cut(f.report(question), measuresHeading+"\n")
	table, last, _ := strings.Cut(rest, raisedHeading+"\n")
	raisedFirst := func(last, table string) string {
		return copied + raisedHeading + "\n" + last + "\n" + table + measuresHeading + "\n"
	}
	above, reasons, _ := strings.Cut(copied, "## What it did not allow\n")
	raisedAbove := func(last string) string {
		return above + raisedHeading + "\n" + last + "\n## What it did not allow\n" + reasons + measuresHeading + "\n" + fill(table)
	}
	if !strings.Contains(reasons, "[TO FILL]") {
		t.Errorf("the copied reasons do not quote the mark:\n%s", reasons)
	}
	for _, form := range []string{
		strings.Replace(raisedAbove(fill(last)), measuresHeading, ToFill+"\n\n"+measuresHeading, 1),
		raisedAbove(last), raisedFirst(last, table), raisedFirst(last, fill(table)), raisedFirst(fill(last), table),
		copied + table + measuresHeading + "\n\n" + raisedHeading + "\n" + fill(last),
	} {
		refused(form, "still has a field marked TO FILL")
	}
	for _, form := range []string{raisedFirst(fill(last), fill(table)), raisedAbove(fill(last))} {
		if _, err := f.RecordSliceReport(context.Background(), question.Name, form); err != nil {
			t.Errorf("a filled report with its parts in another order: %v", err)
		}
	}

	// The answer may stand on the form's own last line.
	if _, err := f.RecordSliceReport(context.Background(), question.Name, strings.Replace(form, `or "none":`+"\n\nnone\n", `or "none": none`+"\n", 1)); err != nil {
		t.Error(err)
	}

	before := len(f.logged())
	form = "\ufeff" + strings.ReplaceAll(form, "\n", " \r\n")
	digest, err := f.RecordSliceReport(context.Background(), question.Name, form)
	if err != nil {
		t.Fatal(err)
	}
	log := f.logged()
	if len(log) != before+1 || log[before].Digest != digest || !f.live(question, "any") {
		t.Errorf("the log holds %+v after the report %s", log, digest)
	}
	has(t, f.report(question), "Live since: 2026-12-03T12:00:00Z, everywhere",
		"   - 2026-12-03T12:00:00Z: slice question-check's slice report recorded, with the switch on everywhere")
}

// REQ-G1.9: only words of the report's own say what it raised to the operator.
func TestTheMeasuresAreNoAnswerOnWhatWasRaised(t *testing.T) {
	f := build(t, question)
	f.see(question, "")
	f.clk.Advance(2 * day)
	f.eval()
	copied, rest, _ := strings.Cut(strings.ReplaceAll(f.report(question), ToFill, "not taken"), measuresHeading+"\n")
	table, _, _ := strings.Cut(rest, raisedHeading+"\n")
	form := func(answer string) string {
		return copied + raisedHeading + "\n\n" + raisedAsk + "\n" + raisedOn(question.GoLive) + "\n" + answer + table + measuresHeading + "\n"
	}
	if _, err := f.RecordSliceReport(t.Context(), question.Name, form("")); err == nil || !strings.Contains(err.Error(), "says nothing under") {
		t.Errorf("the measures alone: %v", err)
	}
	for _, answer := range []string{"\nnone\n", "\n| Raised | Task |\n| --- | --- |\n| Review time | 5.2 |\n"} {
		if _, err := f.RecordSliceReport(t.Context(), question.Name, form(answer)); err != nil {
			t.Errorf("the answer %q: %v", answer, err)
		}
	}
}

// REQ-G1.9: a bar in the text the report copies makes no measure's row of it.
func TestABarInCopiedTextMakesNoMeasuresRow(t *testing.T) {
	f := build(t, question)
	f.see(question, "")
	f.clk.Advance(2 * day)
	f.eval()
	filled := func(reason string) string {
		t.Helper()
		if err := f.st.LogDecision(t.Context(), store.DecisionEntry{Outcome: store.SwitchOn, Tier: Tier, Class: question.Name, Reason: reason, Digest: "sha256:q"}); err != nil {
			t.Fatal(err)
		}
		form := strings.NewReplacer("| "+ToFill, "| not taken", "\n"+ToFill+"\n", "\nnone\n").Replace(f.report(question))
		if !strings.Contains(form, ": "+reason+"\n") {
			t.Fatalf("the report does not copy %q:\n%s", reason, form)
		}
		return form
	}
	const row = "| Prompt wait | not taken | not taken | not taken |\n"
	gone := strings.Replace(filled("x|Prompt wait|1|2|3"), row, "", 1)
	if _, err := f.RecordSliceReport(t.Context(), question.Name, gone); err == nil || !strings.Contains(err.Error(), `does not fill the row of "Prompt wait"`) {
		t.Errorf("with the measure's own row gone: %v", err)
	}
	if _, err := f.RecordSliceReport(t.Context(), question.Name, filled("x|Prompt wait|TO FILL")); err != nil {
		t.Errorf("with the mark in the copied text: %v", err)
	}
}

// REQ-G1.9: an input the trial did not compare is no judgement of the slice,
// and the report shows it with the window that holds it.
func TestASliceReportSetsUncomparedInputsApart(t *testing.T) {
	f := build(t, sessions)
	f.rebase(sessions, "sha256:a")
	if err := f.Observe(t.Context(), sessions.Name, Observation{Skipped: "it was dark"}); err != nil {
		t.Fatal(err)
	}
	report := f.report(sessions)
	has(t, report, "The log holds no judgement under its name. What its trial set apart is counted with the windows above.")
	if above, _, _ := strings.Cut(report, "## What it judged"); !strings.Contains(above, "not compared, it was dark 1") {
		t.Errorf("the windows do not show the input set apart:\n%s", report)
	}
}

// REQ-H1.5, REQ-G1.9: the filled report of the first step lets the second one
// go on, and the first step's form is not the second's.
func TestAFirstStepsReportNamesItsProgram(t *testing.T) {
	f := build(t, profile)
	ctx := context.Background()
	f.see(profile, "", sessionTypes...)
	f.clk.Advance(4 * day)
	f.eval()
	form := strings.ReplaceAll(f.report(profile), ToFill, "not taken")
	has(t, form, "Live since: 2026-12-05T12:00:00Z, for program planwright only")
	if _, err := f.RecordSliceReport(ctx, profile.Name, form); err != nil {
		t.Fatal(err)
	}
	if out := f.eval(); len(out.Flips) != 1 || !f.live(profile, "dotfiles") {
		t.Fatalf("second step: %+v", out)
	}
	if _, err := f.RecordSliceReport(ctx, profile.Name, form); err == nil || !strings.Contains(err.Error(), "present turn") {
		t.Errorf("the first step's report for the second: %v", err)
	}
}
