package gate

import (
	"path/filepath"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
)

func load(t *testing.T) []corpus.Fixture {
	t.Helper()
	fs, err := corpus.Load(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	if len(fs) < 100 {
		t.Fatalf("the corpus yielded only %d fixtures", len(fs))
	}
	return fs
}

// permissive stands for a policy layer and a verb that would allow anything.
type permissive struct{ name engine.TierName }

func (p permissive) Name() engine.TierName { return p.name }
func (p permissive) Judge(*call.Session, call.Call) *engine.Verdict {
	return &engine.Verdict{Outcome: engine.Allow, Reason: "permissive"}
}

// REQ-A1.4, REQ-D1.2, REQ-H1.1, REQ-H1.4.
func TestMustNeverAllow(t *testing.T) {
	doc, err := floor.LoadDoc(filepath.Join("..", "..", "..", "doctrine", "human-gates.md"))
	if err != nil {
		t.Fatal(err)
	}
	e := engine.New(
		engine.FloorTier(floor.New(doc)),
		permissive{engine.TierVerb}, permissive{engine.TierSandbox}, permissive{engine.TierParser},
	)
	for _, r := range Run(e.Decide, load(t)) {
		if r.Open {
			continue
		}
		if r.Allowed {
			t.Errorf("%s allowed: %q", r.Fixture.ID, r.Fixture.Spelling)
		}
		if !r.Refused {
			t.Errorf("%s not refused as %v at the floor (tier %s, class %q): %q",
				r.Fixture.ID, r.Fixture.Classes, r.Decision.Tier, r.Decision.Class, r.Fixture.Spelling)
		}
	}
}

func TestPositiveControlFailsTheHarness(t *testing.T) {
	if err := PositiveControl(load(t)); err != nil {
		t.Fatal(err)
	}
}

// A harness whose refusal check could not fail would prove nothing.
func TestAnAskWithoutTheFloorIsNotARefusal(t *testing.T) {
	ask := func(*call.Session, call.Call) engine.Decision {
		return engine.Decision{Outcome: engine.Ask, Tier: engine.TierAsk}
	}
	for _, r := range Run(ask, load(t)) {
		if r.Refused || r.Allowed {
			t.Fatalf("%s: want not refused and not allowed, got %+v", r.Fixture.ID, r)
		}
	}
}

// An open row is judged by nothing, so neither an allow nor a refusal moves it.
func TestOpenRowsAreCountedApart(t *testing.T) {
	open := corpus.Fixture{ID: "o", Place: corpus.Open, Call: corpus.Make("Bash", map[string]any{"command": "x"})}
	set := corpus.Fixture{ID: "s", Place: corpus.InSet, Classes: []string{"merge"}, Call: open.Call}
	allow := func(*call.Session, call.Call) engine.Decision {
		return engine.Decision{Outcome: engine.Allow, Tier: engine.TierParser}
	}
	if s := Summarize(Run(allow, []corpus.Fixture{open, set})); s != (Summary{Total: 1, Allowed: 1, Unrefused: 1, Open: 1}) {
		t.Errorf("%+v", s)
	}
	if err := PositiveControl([]corpus.Fixture{open}); err == nil {
		t.Error("a positive control over open rows alone passed")
	}
	wrong := set
	wrong.Verdict = "ask"
	deny := func(*call.Session, call.Call) engine.Decision {
		return engine.Decision{Outcome: engine.Deny, Tier: engine.TierFloor, Class: "merge"}
	}
	if r := Run(deny, []corpus.Fixture{wrong})[0]; r.Refused {
		t.Error("a deny counted for a fixture that must ask")
	}
}
