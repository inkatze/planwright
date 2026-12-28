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

func onRecord(t *testing.T, st *store.Store, d Dispatch) bool {
	t.Helper()
	on, err := OnRecord(t.Context(), st, d)
	if err != nil {
		t.Fatal(err)
	}
	return on
}

func dispatchOf(id, branch string) Dispatch {
	return Dispatch{Repo: "Acme/Widgets", Task: Task{"demo", id}, Branch: branch}
}

func TestADispatchStandsForItsTaskAndBranchAlone(t *testing.T) {
	st, dir := newStore(t)
	three := dispatchOf("3", unitBranch)
	if err := RecordDispatch(t.Context(), st, three); err != nil {
		t.Fatal(err)
	}
	same := three
	same.Repo, same.Program = "acme/widgets", "beta"
	if !onRecord(t, st, three) || !onRecord(t, st, same) {
		t.Error("it is not on record")
	}
	for what, d := range map[string]Dispatch{
		"another repository": {Repo: "acme/tools", Task: three.Task, Branch: unitBranch},
		"another plan":       {Repo: three.Repo, Task: Task{"other", "3"}, Branch: unitBranch},
		"another task":       dispatchOf("4", unitBranch),
		"another branch":     dispatchOf("3", "planwright/flight/fix-0123abcd"),
	} {
		if onRecord(t, st, d) {
			t.Errorf("%s is on record", what)
		}
		if err := EndDispatch(t.Context(), st, d); err != nil {
			t.Errorf("ending %s: %v", what, err)
		}
	}
	if !onRecord(t, st, three) {
		t.Error("another's ending ended it")
	}
	bundle := []Dispatch{dispatchOf("5", "planwright/demo/task-5-6"), dispatchOf("6", "planwright/demo/task-5-6")}
	if err := RecordDispatch(t.Context(), st, bundle...); err != nil || !onRecord(t, st, bundle[0]) || !onRecord(t, st, bundle[1]) {
		t.Errorf("a bundle: %v", err)
	}
	if err := EndDispatch(t.Context(), st, bundle...); err != nil || onRecord(t, st, bundle[0]) || onRecord(t, st, bundle[1]) {
		t.Errorf("a bundle that ended: %v", err)
	}
	if err := RecordDispatch(t.Context(), st, bundle[0]); err != nil {
		t.Fatal(err)
	}
	rebuilt, _ := newStore(t)
	if err := rebuilt.Restore(t.Context(), dir); err != nil {
		t.Fatal(err)
	}
	if !onRecord(t, rebuilt, three) || !onRecord(t, rebuilt, bundle[0]) || onRecord(t, rebuilt, bundle[1]) {
		t.Error("a rebuilt store holds other dispatches")
	}
}

func TestADispatchOfNoTaskIsNotRecorded(t *testing.T) {
	st, _ := newStore(t)
	for _, d := range []Dispatch{
		{}, {Repo: "acme/widgets", Task: Task{"demo", "3"}}, {Task: Task{"demo", "3"}, Branch: unitBranch},
		{Repo: "acme/widgets", Task: Task{"../demo", "3"}, Branch: unitBranch}, dispatchOf("3;", unitBranch), dispatchOf("3-4", unitBranch),
	} {
		if RecordDispatch(t.Context(), st, dispatchOf("7", unitBranch), d) == nil {
			t.Errorf("%+v was recorded", d)
		}
	}
	if onRecord(t, st, dispatchOf("7", unitBranch)) {
		t.Error("half of a bundle was recorded")
	}
}

// A record that says nothing readable is never taken for no record.
func TestARecordThatCannotBeReadIsAnError(t *testing.T) {
	st, _ := newStore(t)
	one := Launch{Name: "one"}
	d := dispatchOf("3", unitBranch)
	for _, detail := range []string{"goal fast-ci", "{}"} {
		if err := st.LogLaunch(t.Context(), store.DecisionEntry{Session: "one", Outcome: forGoal, Tier: tier, Class: store.LaunchPurpose,
			Detail: detail, Digest: one.keys()[0]}); err != nil {
			t.Fatal(err)
		}
		if p, err := RecordedPurpose(t.Context(), st, one); err == nil || !p.None() {
			t.Errorf("%q was read as %+v", detail, p)
		}
	}
	if err := RecordDispatch(t.Context(), st, d); err != nil {
		t.Fatal(err)
	}
	stopped, cancel := context.WithCancel(t.Context())
	cancel()
	if p, err := RecordedPurpose(stopped, st, one); err == nil {
		t.Errorf("a reading that was stopped gave %+v", p)
	}
	if on, err := OnRecord(stopped, st, d); err == nil || on {
		t.Errorf("a reading that was stopped gave %t, %v", on, err)
	}
	if err := EndDispatch(stopped, st, d); err == nil {
		t.Error("an end that was stopped says it was made")
	}
	if was, err := EndTaken(stopped, st, d); err == nil || was {
		t.Errorf("a give-back that was stopped gave %t, %v", was, err)
	}
	if !onRecord(t, st, d) {
		t.Error("the dispatch does not stand")
	}
}

func TestNoRecordIsReadOrEndedOfADispatchOfNoTask(t *testing.T) {
	st, _ := newStore(t)
	for _, d := range []Dispatch{{}, dispatchOf("3;", unitBranch), {Task: Task{"demo", "3"}, Branch: unitBranch}} {
		if on, err := OnRecord(t.Context(), st, d); err == nil || on {
			t.Errorf("%+v: on record %t, %v", d, on, err)
		}
		if err := EndDispatch(t.Context(), st, d); err == nil {
			t.Errorf("%+v was ended", d)
		}
		if was, err := EndTaken(t.Context(), st, d); err == nil || was {
			t.Errorf("%+v was given back: %t, %v", d, was, err)
		}
	}
}
