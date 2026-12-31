package ledger

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/store"
)

// REQ-E1.19: a session's launch names the record it serves, and the core sets
// the words of the request, a later correction among them, into its brief.
func TestALaunchNamesTheRecordItServes(t *testing.T) {
	b := keeper(t, true)
	b.types("mc", "Move the card.")
	b.types("mc", "The blue one, I mean.")
	ctx := t.Context()
	if err := errors.Join(b.Store.Attach(ctx, b.set.Routing, "req-2", "req-1", "mc"),
		b.Store.OpenProduct(ctx, store.WorkProduct{Kind: "follow-up", ID: "f-1", Program: "alpha", Text: "Look again."})); err != nil {
		t.Fatal(err)
	}
	l := &Launches{Store: b.Store, Elsewhere: map[string]func(context.Context, string) (bool, error){
		"spec": func(_ context.Context, id string) (bool, error) { return id == "demo/3", nil },
	}}
	got, err := l.Brief(ctx, "mc", "", "request:req-1", "Do req-1.")
	if err != nil || !strings.HasPrefix(got, "Do req-1.") || !strings.Contains(got, "> Move the card.") || !strings.Contains(got, "> The blue one, I mean.") {
		t.Errorf("brief %q, %v", got, err)
	}
	for serves, brief := range map[string]string{"follow-up:f-1": "Look again.", "spec:demo/3": "Do the task."} {
		if got, err := l.Brief(ctx, "mc", "", serves, brief); err != nil || got != brief {
			t.Errorf("%s: %q, %v", serves, got, err)
		}
	}
	for _, c := range []struct {
		serves, brief string
		want          error
	}{
		{"", "Do req-1.", ErrServesNothing},
		{"request:req-1", "Move a card somewhere.", ErrNotNamed},
		{"request:req-1", "See req-12.", ErrNotNamed},
		{"request:req-9", "Do req-9.", nil},
		{"follow-up:f-9", "x", nil},
		{"spec:demo/4", "x", nil},
		{"spec:", "x", nil},
		{"whim:x", "x", nil},
	} {
		if got, err := l.Brief(ctx, "mc", "", c.serves, c.brief); err == nil || got != "" || c.want != nil && !errors.Is(err, c.want) {
			t.Errorf("%q with %q: %q, %v", c.serves, c.brief, got, err)
		}
	}
	if got, err := l.Brief(ctx, "", "alpha", "", "Your duty."); err != nil || got != "Your duty." {
		t.Errorf("a launch by no session: %q, %v", got, err)
	}
}
