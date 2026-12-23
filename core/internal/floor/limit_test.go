package floor

import (
	"slices"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/shellparse"
)

// A command past the parsing limit is one the floor cannot work out, so it is
// asked about as every kind of act it may be.
func TestACommandPastTheParsingLimitIsAskedAbout(t *testing.T) {
	word := "x" + strings.Repeat("#x", shellparse.Limit+1)
	hits := New().Classify(row, bash("echo "+word))
	for _, k := range append([]Class{ClassUnresolved}, Kinds...) {
		if !slices.ContainsFunc(hits, func(h Hit) bool { return h.Class == k && !h.Certain && strings.Contains(h.Reason, "parsing limit") }) {
			t.Errorf("%s is not asked about", k)
		}
	}
	if hits := New().Classify(row, bash("echo "+word[:len(word)/2])); len(hits) != 0 {
		t.Errorf("a command within the limit is held: %+v", hits)
	}
}

// The parsing limit applies alike to each run the floor judges, and a later run
// within it is judged on its own.
func TestTheParsingLimitAppliesToEachRun(t *testing.T) {
	h := &hits{}
	h.unknownRuns("mytool", lits("eval", strings.Repeat("#", shellparse.Limit+1)), 0)
	for _, k := range append([]Class{ClassUnresolved}, Kinds...) {
		if !slices.ContainsFunc(h.out, func(h Hit) bool { return h.Class == k && !h.Certain }) {
			t.Errorf("%s is not asked about", k)
		}
	}
	n := len(h.out)
	h.unknownRuns("mytool", lits("env"), 0)
	if len(h.out) != n || !h.limited {
		t.Errorf("a later run added %+v, the limit still noted: %v", h.out[n:], h.limited)
	}
}
