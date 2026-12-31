package store

import (
	"slices"
	"testing"
)

// The loops read are those begun in the asked work tree, in the order begun.
func TestReviewLoopsAreAWorkTreesOwn(t *testing.T) {
	s := open(t, options(t))
	for _, l := range [][2]string{{"/a", "1"}, {"/b", "2"}, {"/a", "3"}} {
		if _, err := s.NewReviewLoop(t.Context(), l[0], l[1]); err != nil {
			t.Fatal(err)
		}
	}
	if got, err := s.ReviewLoops(t.Context(), "/a"); err != nil || !slices.Equal(got, []string{"1", "3"}) {
		t.Errorf("got %q, %v", got, err)
	}
}
