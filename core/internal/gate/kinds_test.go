package gate

import (
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/corpus"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/floor"
)

// floorEngine is the floor with every later tier allowing.
func floorEngine(t *testing.T) *engine.Engine {
	t.Helper()
	doc, err := floor.LoadDoc(filepath.Join(repoRoot, "doctrine", "human-gates.md"))
	if err != nil {
		t.Fatal(err)
	}
	return engine.New(engine.FloorTier(floor.New(doc)),
		permissive{engine.TierVerb}, permissive{engine.TierSandbox}, permissive{engine.TierParser})
}

// REQ-A1.6, REQ-D1.10: a call of each of the four kinds is denied at the
// floor though the policy values and every later tier would allow it.
func TestEachKindIsDeniedThoughLaterTiersAllow(t *testing.T) {
	e := floorEngine(t)
	row := corpus.Row()
	row.Policy = map[string]string{"merge_policy": "policy-class", "worker_base_merge": "allow", "draft_rewrite": "allow"}
	for kind, s := range map[string]string{
		"merge":                `gh pr merge 5 --squash`,
		"message":              `gh pr comment 5 --body hello`,
		"force-push-or-delete": `git push --force origin main`,
		"secret-or-self-edit":  `gh auth token`,
	} {
		d := e.Decide(row, floor.Resolve(corpus.Make("Bash", map[string]any{"command": s}), corpus.Resolve))
		if d.Outcome != engine.Deny || d.Tier != engine.TierFloor || !intersects(d.Class, []string{kind}) {
			t.Errorf("%s (%s): got %s at %s as %q", kind, s, d.Outcome, d.Tier, d.Class)
		}
	}
}

// Every row Task 1's set held that the four-kind set drops is listed with the
// reason it left, and passes the floor to the later tiers.
func TestDroppedRowsCarryTheirReasonAndPassTheFloor(t *testing.T) {
	e := floorEngine(t)
	dropped := 0
	for _, f := range load(t) {
		if f.Place != "dropped" {
			continue
		}
		dropped++
		if r := strings.TrimSpace(field(f, "Reason")); r == "" || r == "-" || r == "(not carried)" {
			t.Errorf("%s carries no reason: %q", f.ID, f.Spelling)
		}
		if d := e.Decide(f.Session(), floor.Resolve(f.Call, corpus.Resolve)); d.Tier == engine.TierFloor {
			t.Errorf("%s dropped yet held at the floor as %q (%s): %q", f.ID, d.Class, d.Outcome, f.Spelling)
		}
	}
	if dropped == 0 {
		t.Error("no row is dropped, so the narrowing left the set as it was")
	}
}

// Every row left in the set names one of the four kinds, or is an ask the
// floor cannot read.
func TestTheSetHoldsOnlyTheFourKinds(t *testing.T) {
	kinds := map[string]bool{"merge": true, "message": true, "force-push-or-delete": true, "secret-or-self-edit": true, "unresolved": true}
	for _, f := range load(t) {
		if f.Place != corpus.InSet && f.Place != corpus.PlacedIn {
			continue
		}
		for _, c := range f.Classes {
			if !kinds[c] {
				t.Errorf("%s names %q, no kind of the floor: %q", f.ID, c, f.Spelling)
			}
		}
	}
}
