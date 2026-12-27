package launchrules

import (
	"context"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/store"
)

func newStore(t *testing.T) (st *store.Store, dir string) {
	t.Helper()
	dir = filepath.Join(t.TempDir(), "core")
	st, err := store.Open(t.Context(), store.Options{Dir: dir, BusyTimeout: time.Second, Snapshots: 1,
		Clock: clock.NewFake(time.Date(2026, 12, 25, 12, 0, 0, 0, time.UTC))})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = st.Close() })
	return st, dir
}

func recordedFor(t *testing.T, st *store.Store, l Launch) Purpose {
	t.Helper()
	p, err := RecordedPurpose(t.Context(), st, l)
	if err != nil {
		t.Fatal(err)
	}
	return p
}

func TestAPurposeIsFoundByTheWorkAndByTheLaunch(t *testing.T) {
	st, dir := newStore(t)
	work := Launch{Program: "alpha", Name: "mc-alpha-worker-1", Repo: "Acme/Widgets", Branch: "planwright/flight/fix-0123abcd"}
	first := Purpose{Goal: "fast-ci"}
	if err := RecordPurpose(t.Context(), st, work, first); err != nil {
		t.Fatal(err)
	}
	for what, l := range map[string]Launch{
		"the work under another name": {Name: "mc-alpha-reviewer-2", Repo: "acme/widgets", Branch: work.Branch},
		"the launch alone":            {Name: work.Name},
	} {
		if got := recordedFor(t, st, l); got != first {
			t.Errorf("%s: %+v", what, got)
		}
	}
	for what, l := range map[string]Launch{
		"the branch in another repository": {Name: "x", Repo: "acme/tools", Branch: work.Branch},
		"another branch":                   {Name: "x", Repo: "acme/widgets", Branch: "planwright/flight/fix-0123abce"},
		"another launch":                   {Name: "x"},
	} {
		if got := recordedFor(t, st, l); !got.None() {
			t.Errorf("%s: %+v", what, got)
		}
	}
	// The work's last one stands, whichever launch gave it.
	second := Purpose{Goal: "core-live", Reason: "the operator's word"}
	if err := RecordPurpose(t.Context(), st, Launch{Name: "mc-alpha-reviewer-2", Repo: work.Repo, Branch: work.Branch}, second); err != nil {
		t.Fatal(err)
	}
	if got := recordedFor(t, st, work); got != second {
		t.Errorf("the work: %+v", got)
	}
	if got := recordedFor(t, st, Launch{Name: work.Name}); got != first {
		t.Errorf("the first launch: %+v", got)
	}
	held := Purpose{HeldBy: "mc-alpha-worker-9"}
	if err := RecordPurpose(t.Context(), st, Launch{Name: "far"}, held); err != nil {
		t.Fatal(err)
	}
	rebuilt, _ := newStore(t)
	if err := rebuilt.Restore(t.Context(), dir); err != nil {
		t.Fatal(err)
	}
	if got := recordedFor(t, rebuilt, work); got != second {
		t.Errorf("rebuilt: %+v", got)
	}
	if got := recordedFor(t, rebuilt, Launch{Name: "far"}); got != held {
		t.Errorf("rebuilt, held elsewhere: %+v", got)
	}
}

func TestASecretInAReasonIsMasked(t *testing.T) {
	st, _ := newStore(t)
	token := "ghp_" + strings.Repeat("a1B2", 9)
	l := Launch{Name: "one"}
	if err := RecordPurpose(t.Context(), st, l, Purpose{Reason: "use " + token}); err != nil {
		t.Fatal(err)
	}
	if got := recordedFor(t, st, l); !strings.HasPrefix(got.Reason, "use ") || strings.Contains(got.Reason, token) {
		t.Errorf("kept %q", got.Reason)
	}
}

func TestNothingIsRecordedOfNoPurposeOrNoLaunch(t *testing.T) {
	st, _ := newStore(t)
	for _, tc := range []struct {
		l Launch
		p Purpose
	}{
		{Launch{Name: "one"}, Purpose{}},
		{Launch{}, Purpose{Goal: "fast-ci"}},
		{Launch{Name: "one"}, Purpose{Reason: "a\nb"}},
		{Launch{Name: "one"}, Purpose{Reason: "  "}},
	} {
		if RecordPurpose(t.Context(), st, tc.l, tc.p) == nil {
			t.Errorf("%+v for %+v was recorded", tc.p, tc.l)
		}
	}
	ended, cancel := context.WithCancel(t.Context())
	cancel()
	if RecordPurpose(ended, st, Launch{Name: "one"}, Purpose{Goal: "fast-ci"}) == nil {
		t.Error("a write that was stopped says it was made")
	}
	if got := recordedFor(t, st, Launch{Name: "one"}); !got.None() {
		t.Errorf("%+v stands", got)
	}
}
