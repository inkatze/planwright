package ledger

import (
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

// control-plane REQ-J1.8: the count, then one line each, oldest first, with
// how many are left out past the bound.
func TestTheListOfOpenRequests(t *testing.T) {
	open := []store.OpenRequest{
		{ID: "req-1", Kind: store.FromOperator, Words: "Move\nthe card.", Due: epoch, Work: store.WorkNone, Wait: 72 * time.Hour, PastTurn: true},
		{ID: "req-2", Kind: store.FromSession, Sender: "w", Words: strings.Repeat("é", 200), Thread: "req-1", Work: store.WorkPull, Wait: 5 * time.Hour},
		{ID: "req-3"}, {ID: "req-4"},
	}
	got := strings.Split(List(open, 2, 2), "\n")
	want := []string{"4 open, 2 more not in the store yet",
		"req-1, the operator, 3d ago, work: none, due 2026-12-01T12:00:00Z, open past its turn: Move the card.",
		"req-2, session w, 5h ago, work: a pull request, part of req-1: " + strings.Repeat("é", 119) + "…",
		"and 2 more", ""}
	if len(got) != len(want) {
		t.Fatalf("got %q", got)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("line %d: %q, want %q", i, got[i], want[i])
		}
	}
	if got := List(open, 0, 0); got != "4 open\n" {
		t.Errorf("the count alone: %q", got)
	}
	if got := List(nil, 0, 5); got != "0 open\n" {
		t.Errorf("none: %q", got)
	}
}
