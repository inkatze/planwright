//go:build !planwright_nofloor && !planwright_allowall

package engine

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/floor"
	"github.com/inkatze/planwright/core/internal/policy"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/verb"
)

const installRoot = "/opt/planwright"

var unit = &call.Session{ID: "s", Type: call.HeadlessWorker, Owner: "mc", Program: "alpha", Repo: "acme/widgets", PR: "7",
	Branch: "planwright/demo/task-1", Worktree: "/w/unit", Scratch: "/w/scratch"}

func shippedPolicy(t *testing.T) *policy.Policy {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("..", "..", "..", "config", policy.Name))
	if err != nil {
		t.Fatal(err)
	}
	p, err := policy.Parse(b, installRoot)
	if err != nil {
		t.Fatal(err)
	}
	if err := p.Validate(floor.New()); err != nil {
		t.Fatal(err)
	}
	return p
}

func asking(t *testing.T, text string) call.Call {
	t.Helper()
	b, err := json.Marshal(map[string]any{"questions": []question.Question{{Question: text,
		Options: []question.Option{{Label: "Go", Description: "it runs; nothing else is protected"}}}}})
	if err != nil {
		t.Fatal(err)
	}
	return call.Call{Tool: question.Tool, Input: b, Cwd: "/w/unit"}
}

func checks(t *testing.T, d Decision) {
	t.Helper()
	if d.Outcome != Deny {
		return
	}
	if err := CheckRefusal(d, func(string) bool { return false }); err != nil {
		t.Errorf("the refusal fails the path check: %v", err)
	}
}

// REQ-E1.1: a routine-class call is allowed with no prompt, naming its class.
func TestARoutineClassCallIsAllowed(t *testing.T) {
	e := New(FloorTier(floor.New()), ParserTier(shippedPolicy(t), floor.New()))
	for c, class := range map[string]string{"git status --short": "read-only-git", "mise run test": "project-checks"} {
		if d := e.Decide(unit, bash(c)); d.Outcome != Allow || d.Tier != TierParser || d.Class != class {
			t.Errorf("%s: %+v", c, d)
		}
	}
	if d := e.Decide(unit, bash("make deploy")); d.Outcome != Ask {
		t.Errorf("a call no class names: %+v", d)
	}
}

// REQ-E1.1: a floor call is denied even with the policy set to allow it.
func TestAFloorCallIsDeniedWhateverThePolicySays(t *testing.T) {
	// Parsed only: Validate would refuse this policy at load.
	p, err := policy.Parse([]byte(`{"version":1,"classes":[{"name":"anything","commands":[{"argv":["git","push"],"args":"unchecked"},{"argv":["gh"],"args":"unchecked"}]}]}`), installRoot)
	if err != nil {
		t.Fatal(err)
	}
	e := New(FloorTier(floor.New()), ParserTier(p, floor.New()))
	for _, c := range []string{"git push --force origin main", "gh pr merge 7 --squash"} {
		if d := e.Decide(unit, bash(c)); d.Outcome != Deny || d.Tier != TierFloor {
			t.Errorf("%s: %+v", c, d)
		}
	}
	if d := e.Decide(unit, bash("git push origin planwright/demo/task-1")); d.Outcome != Allow || d.Class != "anything" {
		t.Errorf("the policy did not apply to a call the floor passes: %+v", d)
	}
}

// REQ-E1.17: a question holding a command is returned to its session unless
// the floor holds that command for the asking session; the refusal names the
// session as the path.
func TestAQuestionHoldingACommandTheSessionMayRun(t *testing.T) {
	e := New(FloorTier(floor.New()), ParserTier(shippedPolicy(t), floor.New()))
	for name, c := range map[string]struct {
		text string
		want Outcome
	}{
		"no command":                {"Merge the pull request now?", Allow},
		"a fenced command it may":   {"Shall I run this?\n```sh\nmise run lint\n```", Deny},
		"a span it may":             {"May I run `git status --short`?", Deny},
		"a fenced command held":     {"Please run this for me:\n```sh\ngh pr merge 7 --squash\n```", Allow},
		"a span held":               {"Could you run `git push --force origin main`?", Allow},
		"one held, one not":         {"Run `gh pr merge 7` and then `mise run test`?", Deny},
		"a fence that never closes": {"Run\n```sh\ngh pr merge 7", Deny},
	} {
		d := e.Decide(unit, asking(t, c.text))
		if d.Outcome != c.want {
			t.Errorf("%s: %+v", name, d)
			continue
		}
		if c.want == Deny && (d.Tier != TierParser || d.Path == nil || *d.Path != (verb.Path{Kind: verb.BySession, Name: call.HeadlessWorker})) {
			t.Errorf("%s: the refusal names no path back to its session: %+v", name, d)
		}
		checks(t, d)
	}
}

// REQ-D1.16: a check fails an engine refusal outside the floor that carries
// no path, and one whose path names a verb or a kind of session the core
// does not have.
func TestEveryEngineRefusalCarriesItsPath(t *testing.T) {
	none := func(string) bool { return false }
	for name, d := range map[string]Decision{
		"no path":           {Outcome: Deny, Tier: TierParser, Reason: "no"},
		"an unknown verb":   {Outcome: Deny, Tier: TierParser, Path: &verb.Path{Kind: verb.ByVerb, Name: "frobnicate"}},
		"an unknown kind":   {Outcome: Deny, Tier: TierParser, Path: &verb.Path{Kind: verb.BySession, Name: "daemon"}},
		"a floor non-kind":  {Outcome: Deny, Tier: TierFloor, Class: "unresolved"},
		"a floor deny path": {Outcome: Deny, Tier: TierFloor, Class: "", Reason: "no"},
	} {
		if err := CheckRefusal(d, none); err == nil {
			t.Errorf("%s: the check passed %+v", name, d)
		}
	}
	for name, d := range map[string]Decision{
		"a floor deny": {Outcome: Deny, Tier: TierFloor, Class: "message"},
		"a verb path":  {Outcome: Deny, Tier: TierParser, Path: &verb.Path{Kind: verb.ByVerb, Name: verb.PRWrite}},
		"a kind path":  {Outcome: Deny, Tier: TierParser, Path: &verb.Path{Kind: verb.BySession, Name: call.MissionControl}},
		"an ask":       {Outcome: Ask, Tier: TierAsk},
	} {
		if err := CheckRefusal(d, none); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
	// Every refusal the fixtures here make passes.
	e := New(FloorTier(floor.New()), ParserTier(shippedPolicy(t), floor.New()))
	for _, c := range []call.Call{bash("gh pr merge 7"), bash("git push --force origin main"), asking(t, "Run `mise run test`?"),
		{Tool: floor.NotifyTool, Input: json.RawMessage(`{"message":"done"}`)}} {
		checks(t, e.Decide(unit, c))
	}
}
