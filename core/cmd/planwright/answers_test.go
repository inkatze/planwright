package main

import (
	"os"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/harness"
	"github.com/inkatze/planwright/core/internal/records"
	"github.com/inkatze/planwright/core/internal/store"
)

const deskID = "3f0e2a51-6d0c-4b7a-8a55-0d6f1c2b9e77"

func selectorCall(event, response string) string {
	return `{"session_id":"` + deskID + `","hook_event_name":"` + event + `","tool_name":"AskUserQuestion","tool_use_id":"toolu_q","cwd":"/w/unit",` +
		`"tool_input":{"questions":[{"question":"Which day?","header":"Day","multiSelect":false,"options":[` +
		`{"label":"Monday","description":"Starts sooner; it does not leave time for a review."},{"label":"Friday","description":"Leaves a week, but only if nothing else slips."}]}]}` + response + `}`
}

const dayAnswer = `,"tool_response":{"answers":{"Which day?":"Friday"}}`

// personsSession clears what a launch sets in the session it starts, which
// the tests may themselves run under.
func personsSession(t *testing.T) {
	t.Helper()
	for _, v := range []string{"PLANWRIGHT_SESSION_BACKEND", "PLANWRIGHT_WORKER_HANDLE", "PLANWRIGHT_SESSION_HANDLE"} {
		t.Setenv(v, "")
	}
}

// byHarness puts the running test under the processes the harness makes for
// the registered hook command of the tree at root.
func byHarness(t *testing.T, root, event string) {
	t.Helper()
	old := readProcess
	t.Cleanup(func() { readProcess = old })
	readProcess = func(pid int) (harness.Process, error) {
		switch pid {
		case os.Getpid():
			return harness.Process{Parent: 30, Command: "planwright hook " + event}, nil
		case 30:
			return harness.Process{Parent: 20, Command: "/bin/sh " + root + "/scripts/../libexec/planwright hook " + event}, nil
		case 20:
			return harness.Process{Parent: 10, Command: "/bin/sh " + root + "/scripts/core-shadow-hook.sh " + event}, nil
		}
		return harness.Process{Parent: 1, Command: "claude"}, nil
	}
}

// A question returned to its session is never shown, so it is not recorded as
// shown; one the live engine allows is.
func TestOnlyARefusalKeepsAQuestionFromBeingShown(t *testing.T) {
	for answer, want := range map[string]bool{
		"": false,
		`{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}`:                               false,
		`{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"x"}}`: true,
	} {
		if got := refuses([]byte(answer)); got != want {
			t.Errorf("%q: %v, want %v", answer, got, want)
		}
	}
}

func rowsIn(t *testing.T, dir, root string) (n int) {
	t.Helper()
	s, err := openStore(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	p, err := s.AnswersIn(t.Context(), deskID)
	if err != nil {
		t.Fatal(err)
	}
	return len(p)
}

// REQ-H1.12: with the records' switch off, as merged, the hook writes no
// record and answers the harness nothing; its trial counts the answer.
func TestTheRecordsAreOffWhenMerged(t *testing.T) {
	personsSession(t)
	dir, root := t.TempDir()+"/store", questionRoot(t)
	for event, input := range map[string]string{"pretooluse": selectorCall("PreToolUse", ""), "posttooluse": selectorCall("PostToolUse", dayAnswer)} {
		byHarness(t, root, event)
		rc, out, errw := hook(t, input, event, "--store", dir, "--root", root)
		if rc != exitOK || out != "" || strings.Contains(errw, "answer records") {
			t.Errorf("%s: exit %d, stdout %q, stderr %q", event, rc, out, errw)
		}
	}
	if n := rowsIn(t, dir, root); n != 0 {
		t.Errorf("%d answer records with the switch off", n)
	}
	s, m, err := openSwitches(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if m.Live(t.Context(), records.Slice.Name, "") {
		t.Error("the records are live as merged")
	}
	sw, err := s.ReadSwitch(t.Context(), records.Slice.Name)
	if w := sw.Window; err != nil || w == nil || len(w.Tallies) != 1 || w.Tallies[0].Seen != 1 || w.Tallies[0].Differs != "" {
		t.Errorf("switch %+v, window %+v, %v; want one input counted", sw, w, err)
	}
}

// REQ-E1.10: once live, the answer the operator gave is a record.
func TestALiveHookRecordsTheOperatorsAnswer(t *testing.T) {
	personsSession(t)
	clk := newClock()
	dir, root := closedWindows(t, clk)
	if rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", "--store", dir, "--root", root); rc != exitOK || !strings.Contains(out, records.Slice.Name+": turned on") {
		t.Fatalf("exit %d, %q, %q", rc, out, errw)
	}
	for _, step := range [][2]string{{"pretooluse", selectorCall("PreToolUse", "")}, {"posttooluse", selectorCall("PostToolUse", dayAnswer)}} {
		byHarness(t, root, step[0])
		if rc, out, errw := hook(t, step[1], step[0], "--store", dir, "--root", root); rc != exitOK || refuses([]byte(out)) || strings.Contains(errw, "answer records") {
			t.Errorf("%s: exit %d, stdout %q, stderr %q", step[0], rc, out, errw)
		}
	}
	if n := rowsIn(t, dir, root); n != 1 {
		t.Errorf("%d answer records, want one", n)
	}
}

// A question the live check returns to its session is never shown to the
// operator, so an answer to it is no record.
func TestAReturnedQuestionIsNotRecordedAsShown(t *testing.T) {
	_, dir, root := liveRecords(t)
	step := func(event, input string) (int, string, string) {
		byHarness(t, root, event)
		return hook(t, strings.ReplaceAll(input, "Which day?", "Which day does REQ-A1.1 need?"), event, "--store", dir, "--root", root)
	}
	if rc, out, errw := step("pretooluse", selectorCall("PreToolUse", "")); rc != exitOK || !refuses([]byte(out)) {
		t.Fatalf("not returned: exit %d, stdout %q, stderr %q", rc, out, errw)
	}
	if rc, _, errw := step("posttooluse", selectorCall("PostToolUse", dayAnswer)); rc != exitFailed || !strings.Contains(errw, store.ErrNotGiven.Error()) {
		t.Errorf("exit %d, stderr %q", rc, errw)
	}
	if n := rowsIn(t, dir, root); n != 0 {
		t.Errorf("%d answer records", n)
	}
}

// A session holding any of the marks a launch leaves records no answer and
// takes no row of its own.
func TestAMarkedSessionRecordsNoAnswer(t *testing.T) {
	_, dir, root := liveRecords(t)
	for _, mark := range []string{"PLANWRIGHT_SESSION_BACKEND", "PLANWRIGHT_WORKER_HANDLE", "PLANWRIGHT_SESSION_HANDLE"} {
		t.Run(mark, func(t *testing.T) {
			t.Setenv(mark, "x")
			for _, step := range [][2]string{{"pretooluse", selectorCall("PreToolUse", "")}, {"posttooluse", selectorCall("PostToolUse", dayAnswer)}} {
				byHarness(t, root, step[0])
				if rc, _, errw := hook(t, step[1], step[0], "--store", dir, "--root", root); rc != exitOK {
					t.Errorf("%s: exit %d, stderr %q", step[0], rc, errw)
				}
			}
			if n := rowsIn(t, dir, root); n != 0 {
				t.Errorf("%d answer records", n)
			}
			s, err := openStore(t.Context(), fixed, root, dir)
			if err != nil {
				t.Fatal(err)
			}
			defer s.Close()
			if row, err := s.Session(t.Context(), deskID); err != nil || row != nil {
				t.Errorf("row %+v, %v", row, err)
			}
		})
	}
}

// A hook the harness did not start records nothing and says why.
func TestAHookStartedOtherwiseRecordsNothing(t *testing.T) {
	personsSession(t)
	dir, root := t.TempDir()+"/store", settingsRoot(t)
	rc, out, errw := hook(t, selectorCall("PostToolUse", dayAnswer), "posttooluse", "--store", dir, "--root", root)
	if rc != exitFailed || out != "" || !strings.Contains(errw, harness.ErrNotHarness.Error()) {
		t.Errorf("exit %d, stdout %q, stderr %q", rc, out, errw)
	}
	if n := rowsIn(t, dir, root); n != 0 {
		t.Errorf("%d answer records", n)
	}
}
