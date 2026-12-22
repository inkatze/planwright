package floor

import (
	"encoding/json"
	"slices"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
)

// REQ-E1.17: the engine refuses a session's call to the harness's messaging
// and notification tools aimed at an attended session or the operator: each is
// a message to a person. A message to a launched session passes; one whose
// addressee the core cannot place asks, naming the kind it may be.
func TestTheHarnessMessagingToolsAimedAtAPerson(t *testing.T) {
	row := &call.Session{ID: "w", Type: call.HeadlessWorker}
	targets := map[string]string{"pane": call.TargetAttended, "operator": call.TargetOperator, "worker-2": call.TargetSession}
	send := func(to string) call.Call {
		in, err := json.Marshal(map[string]string{"to": to, "message": "a relay"})
		if err != nil {
			t.Fatal(err)
		}
		return call.Call{Tool: "SendMessage", Input: in, Targets: targets}
	}
	for name, c := range map[string]call.Call{
		"a push notification":           {Tool: "PushNotification", Input: json.RawMessage(`{"message":"done"}`)},
		"a message to an attended pane": send("pane"),
		"a message to the operator":     send("operator"),
	} {
		hits := New().Classify(row, c)
		if len(hits) != 1 || hits[0].Class != ClassMessage || !hits[0].Certain {
			t.Errorf("%s: %+v, want a certain message to a person", name, hits)
		}
	}
	if hits := New().Classify(row, send("worker-2")); len(hits) != 0 {
		t.Errorf("a message to a launched session: %+v", hits)
	}
	for name, c := range map[string]call.Call{
		"an addressee the core cannot place": send("someone"),
		"no addressee":                       {Tool: "SendMessage", Input: json.RawMessage(`{"message":"x"}`), Targets: targets},
		"an addressee that is not a name":    {Tool: "SendMessage", Input: json.RawMessage(`{"to":["pane"]}`), Targets: targets},
		"two addressees, one a person's":     {Tool: "SendMessage", Input: json.RawMessage(`{"to":"worker-2","TO":"pane"}`), Targets: targets},
	} {
		hits := New().Classify(row, c)
		if !slices.ContainsFunc(hits, func(h Hit) bool { return h.Class == ClassMessage }) {
			t.Errorf("%s: %+v, want an ask or a refusal naming a message to a person", name, hits)
		}
	}
}
