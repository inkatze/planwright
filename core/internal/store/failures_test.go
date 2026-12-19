package store

import (
	"strings"
	"testing"
)

func (s *Store) failureItems(t *testing.T) []Item {
	t.Helper()
	its, err := items(t.Context(), s.db, "kind='failure'")
	if err != nil {
		t.Fatal(err)
	}
	return its
}

// REQ-E1.13: while a core verb stays refused for one kind of session in a
// program it is raised once as a failure naming the program, the kind and the
// verb; it is open until that verb next succeeds for a session of that kind
// there.
func TestARefusedVerbIsRaisedOnceUntilItSucceedsForItsKind(t *testing.T) {
	s := open(t, options(t))
	ctx := t.Context()
	for i, want := range []bool{true, false} {
		raised, err := s.VerbRefused(ctx, "dotfiles", "mission-control", "push")
		if err != nil || raised != want {
			t.Errorf("refusal %d raised %v (%v), want %v", i+1, raised, err, want)
		}
	}
	its := s.failureItems(t)
	if len(its) != 1 || its[0].Owner != Operator {
		t.Fatalf("failure items: %+v", its)
	}
	for _, word := range []string{"dotfiles", "mission-control", "push"} {
		if !strings.Contains(its[0].Body, word) {
			t.Errorf("the failure %q does not name %s", its[0].Body, word)
		}
	}
	open := func() []VerbFailure {
		t.Helper()
		fs, err := s.VerbFailures(ctx)
		if err != nil {
			t.Fatal(err)
		}
		return fs
	}
	if fs := open(); len(fs) != 1 || fs[0].Program != "dotfiles" || fs[0].Kind != "mission-control" || fs[0].Verb != "push" || fs[0].Refusals != 2 {
		t.Errorf("open failures: %+v", fs)
	}
	if err := s.VerbSucceeded(ctx, "dotfiles", "headless-worker", "push"); err != nil {
		t.Fatal(err)
	}
	if fs := open(); len(fs) != 1 {
		t.Errorf("a worker's success cleared a mission control's failure: %+v", fs)
	}
	if err := s.VerbSucceeded(ctx, "dotfiles", "mission-control", "push"); err != nil {
		t.Fatal(err)
	}
	if fs := open(); len(fs) != 0 {
		t.Errorf("a mission control's success left the failure open: %+v", fs)
	}
	fake(s).Advance(timer)
	if raised, err := s.VerbRefused(ctx, "dotfiles", "mission-control", "push"); err != nil || !raised {
		t.Errorf("a refusal after the verb succeeded raised %v (%v)", raised, err)
	}
	if its := s.failureItems(t); len(its) != 2 {
		t.Errorf("failure items after a second spell: %d", len(its))
	}
	if raised, _ := s.VerbRefused(ctx, "beta", "mission-control", "push"); !raised {
		t.Error("another program's refusal was not raised on its own")
	}
}

// REQ-E1.13: a spell that opens in the same second the last one closed is
// raised as a failure of its own.
func TestASpellReopenedWithinASecondIsRaised(t *testing.T) {
	s := open(t, options(t))
	ctx := t.Context()
	if _, err := s.VerbRefused(ctx, "dotfiles", "mission-control", "push"); err != nil {
		t.Fatal(err)
	}
	if err := s.VerbSucceeded(ctx, "dotfiles", "mission-control", "push"); err != nil {
		t.Fatal(err)
	}
	if raised, err := s.VerbRefused(ctx, "dotfiles", "mission-control", "push"); err != nil || !raised {
		t.Errorf("the reopened spell raised %v (%v)", raised, err)
	}
	if its := s.failureItems(t); len(its) != 2 {
		t.Errorf("failure items: %d", len(its))
	}
}
