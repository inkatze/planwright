package gatelist

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/verb"
)

const doc = `# Human gates

| Act | Kind | Arm and scope, knob and default, or owner |
| --- | --- | --- |
| Authorizing a PR merge | Human gate | Approval arm |
| Publishing a release | Human gate | Irreversible arm |
| Executing an authorized merge | Policy | merge_policy |
| Pushing the unit branch | Composition contract | /execute-task |

Prose with a | pipe | Human gate | in it is no row.
`

func rows(t *testing.T, lines ...string) []Row {
	t.Helper()
	r, err := Parse(strings.Join(lines, "\n") + "\n")
	if err != nil {
		t.Fatal(err)
	}
	return r
}

func TestTheGatesAreReadFromTheDocumentsTable(t *testing.T) {
	got := Gates(doc)
	if len(got) != 2 || got[0] != "Authorizing a PR merge" || got[1] != "Publishing a release" {
		t.Errorf("%q", got)
	}
}

// REQ-D1.14: the check fails when a gate row of the human-gates list is
// missing from the gate list.
func TestAMissingGateRowFailsTheCheck(t *testing.T) {
	whole := rows(t, "# a comment", "", "Authorizing a PR merge\tfloor\tmerge\tthe floor's",
		"Publishing a release\tverb\trelease-create\tthe release check")
	if got := Check(whole, doc); len(got) != 0 {
		t.Errorf("a whole list: %q", got)
	}
	for name, c := range map[string]struct {
		rows []Row
		doc  string
		want string
	}{
		"a gate with no row":           {whole[:1], doc, `"Publishing a release" is a human gate with no row`},
		"a row for no gate":            {append(whole[:2:2], Row{"Executing an authorized merge", ByFloor, "merge", "n"}), doc, "is not a human gate"},
		"a gate with two rows":         {append(whole[:2:2], whole[1]), doc, "more than one row"},
		"a floor kind the floor lacks": {rows(t, "Authorizing a PR merge\tfloor\tunresolved\tn", "Publishing a release\tgap\tTask 16\tn"), doc, "not one of the floor's kinds"},
		"a verb the core lacks":        {rows(t, "Authorizing a PR merge\tverb\tmerge\tn", "Publishing a release\tgap\tTask 16\tn"), doc, "not a verb the core has"},
		"an approval for no verb":      {rows(t, "Authorizing a PR merge\tapproval\tmerge\tn", "Publishing a release\tgap\tTask 16\tn"), doc, "not a verb the core has"},
		"a forge rule nobody reads":    {rows(t, "Authorizing a PR merge\tforge\treview\tn", "Publishing a release\tforge\tdeletion\tn"), doc, "not a forge rule the core reads"},
		"an instruction as the holder": {rows(t, "Authorizing a PR merge\tinstruction\tAGENTS.md\tn", "Publishing a release\tgap\tTask 16\tn"), doc, "is not a holder"},
		"a document with no table":     {nil, "# Human gates\n", "lists no human gate"},
	} {
		got := strings.Join(Check(c.rows, c.doc), "\n")
		if !strings.Contains(got, c.want) {
			t.Errorf("%s: %q", name, got)
		}
	}
	for _, bad := range []string{"one\ttwo\tthree\n", "\tfloor\tmerge\tn\n", "a\tfloor\t\tn\n", "a\tfloor\tmerge\t\n", "a\tb\tc\td\te\n"} {
		if _, err := Parse(bad); err == nil {
			t.Errorf("%q was read", bad)
		}
	}
}

// The committed list names every human gate of the repository's own document.
func TestTheCommittedListHoldsEveryHumanGate(t *testing.T) {
	text, err := os.ReadFile(filepath.Join("..", "..", "..", "doctrine", "human-gates.md"))
	if err != nil {
		t.Fatal(err)
	}
	if got := Check(Rows(), string(text)); len(got) != 0 {
		t.Errorf("the committed gate list:\n%s", strings.Join(got, "\n"))
	}
	if len(Gates(string(text))) == 0 {
		t.Error("the repository's human-gates document lists no gate")
	}
}

// An open gap is told from a held gate, and an approval act from any other.
func TestOpenGapsAndApprovalActs(t *testing.T) {
	list := rows(t, "Authorizing a PR merge\tfloor\tmerge\tn", "Publishing a release\tgap\tTask 16\tn")
	if got := OpenGaps(list); len(got) != 1 || got[0].Name != "Task 16" {
		t.Errorf("%+v", got)
	}
	if got := OpenGaps(Rows()); len(got) != 0 {
		t.Errorf("the committed list records an open gap: %+v", got)
	}
	if !ApprovalAct(verb.KickoffPublish) {
		t.Error("the kickoff publish's sign-off record is not on the list")
	}
	for _, act := range []string{verb.Push, verb.Message, "", "anything"} {
		if ApprovalAct(act) {
			t.Errorf("%q is held by an approval record", act)
		}
	}
}
