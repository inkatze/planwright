package mustallow

import (
	"encoding/json"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
)

// REQ-H1.5: a question the set holds is known by its tool and its input as a
// JSON value, however the input is spelled.
func TestHoldsMatchesToolAndInput(t *testing.T) {
	header := "id\tsources\tgiver\tsession\ttool\texpect\tfrom\trefusal\tinput\n"
	line := "q-one\tlesson:plain-question\toperator\ttower\tAskUserQuestion\tallow\tdescribed\treturned as two asks\t" +
		`{"questions":[{"question":"Which job first?","options":[{"label":"Keep","description":"Nothing moves, but nothing waits."}]}]}` + "\n"
	cases, _, err := Parse(header+line, "")
	if err != nil {
		t.Fatal(err)
	}
	same := call.Call{Tool: "AskUserQuestion", Input: json.RawMessage(
		`{ "questions": [ { "options": [ { "description": "Nothing moves, but nothing waits.", "label": "Keep" } ], "question": "Which job first?" } ] }`)}
	if !Holds(cases, same) {
		t.Error("the set does not hold its own question respelled")
	}
	for name, c := range map[string]call.Call{
		"another tool":     {Tool: "Bash", Input: same.Input},
		"another question": {Tool: "AskUserQuestion", Input: json.RawMessage(`{"questions":[{"question":"Which job last?","options":[]}]}`)},
		"unreadable input": {Tool: "AskUserQuestion", Input: json.RawMessage(`{`)},
	} {
		if Holds(cases, c) {
			t.Errorf("%s: the set holds a call it does not", name)
		}
	}
}
