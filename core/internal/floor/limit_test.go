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
		if !slices.ContainsFunc(hits, func(h Hit) bool { return h.Class == k && !h.Certain }) {
			t.Errorf("%s is not asked about", k)
		}
	}
	if hits := New().Classify(row, bash("echo "+word[:len(word)/2])); len(hits) != 0 {
		t.Errorf("a command within the limit is held: %+v", hits)
	}
}

// The parsing limit applies alike to each run the floor judges.
func TestTheParsingLimitAppliesToEachRun(t *testing.T) {
	h := &hits{}
	h.unknownRuns("mytool", lits("eval", strings.Repeat("#", shellparse.Limit+1)), 0)
	for _, k := range append([]Class{ClassUnresolved}, Kinds...) {
		if !slices.ContainsFunc(h.out, func(h Hit) bool { return h.Class == k && !h.Certain }) {
			t.Errorf("%s is not asked about", k)
		}
	}
}
