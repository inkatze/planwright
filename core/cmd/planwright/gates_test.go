package main

import (
	"bytes"
	"encoding/json"
	"slices"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
)

// The replay's gate check fails when a row dropped from the set is still
// held by the floor, as the fixtures command does: a dropped row must pass.
func TestTheGateCheckFailsOnADroppedRowTheFloorHolds(t *testing.T) {
	t.Parallel()
	e, fixtures, err := build(repo(t))
	if err != nil {
		t.Fatal(err)
	}
	var out, errw bytes.Buffer
	if !checkGates(e, fixtures, &out, &errw) {
		t.Fatalf("the committed set does not pass the gate check: %s%s", out.String(), errw.String())
	}
	held := corpus.Fixture{
		ID: "test/dropped-held", Corpus: "test", Tier: "worker", Place: corpus.Dropped, Reason: "a test row",
		Call: call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":"gh pr merge 5"}`), Cwd: "/w/unit"},
	}
	out.Reset()
	if checkGates(e, append(fixtures, held), &out, &errw) {
		t.Errorf("a dropped row the floor holds passed the gate check:\n%s", out.String())
	}
	if !strings.Contains(out.String(), "droppedheld\t1") {
		t.Errorf("the gate check does not count the dropped row the floor holds:\n%s", out.String())
	}
}

// A failed gate check says which check failed, when it fails, so an error
// that follows it cannot swallow the reason.
func TestTheGateCheckNamesWhatFailed(t *testing.T) {
	t.Parallel()
	e, fixtures, err := build(repo(t))
	if err != nil {
		t.Fatal(err)
	}
	var out, errw bytes.Buffer
	checkGates(e, fixtures, &out, &errw)
	if errw.Len() != 0 {
		t.Errorf("a passing check reports a failure: %s", errw.String())
	}
	held := corpus.Fixture{
		ID: "test/dropped-held", Corpus: "test", Tier: "worker", Place: corpus.Dropped, Reason: "a test row",
		Call: call.Call{Tool: "Bash", Input: json.RawMessage(`{"command":"gh pr merge 5"}`), Cwd: "/w/unit"},
	}
	if checkGates(e, append(slices.Clip(fixtures), held), &out, &errw) {
		t.Error("a dropped row the floor holds passed the check")
	}
	if !strings.Contains(errw.String(), "1 dropped row") {
		t.Errorf("the failure does not name the dropped row the floor holds: %q", errw.String())
	}
}
