package store

import (
	"context"
	"errors"
	"reflect"
	"testing"
	"time"
)

const stepTree = "/work/tree"

func stepRecord(seq int, name, outcome string) StepRecord {
	return StepRecord{Seq: seq, Name: name, Point: "pre-ci", Step: "lint", Outcome: outcome, Body: []byte("outcome\t" + outcome + "\n")}
}

// A run's points, steps and records come back as they were left, and a run
// opens once.
func TestAStepRunRoundTrips(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	unit := StepUnit{Worktree: stepTree, Branch: "work", Kind: "task"}
	if err := s.OpenStepRun(ctx, StepUnit{}, "000001", StepLive); err == nil {
		t.Error("a run opened with no worktree")
	}
	if err := s.OpenStepRun(ctx, unit, "000001", StepLive); err != nil {
		t.Fatal(err)
	}
	if err := s.OpenStepRun(ctx, unit, "000001", StepLive); !errors.Is(err, ErrStepRunExists) {
		t.Errorf("a run opened twice: %v", err)
	}
	if err := s.OpenStepRun(ctx, unit, "000002", StepLive); err != nil {
		t.Errorf("a unit's second run: %v", err)
	}
	if _, err := s.StepRun(ctx, stepTree, "000009"); !errors.Is(err, ErrNoStepRun) {
		t.Errorf("a run the store does not hold: %v", err)
	}

	at := epoch.Add(time.Minute)
	want := StepRun{Worktree: stepTree, Run: "000001", Origin: StepLive,
		Points: []StepPoint{
			{Point: "pre-ci", State: "completed", Resolved: epoch, Ended: at, Steps: []StepState{
				{Step: "lint", Kind: "command", Posture: "halt", State: "ended"},
				{Step: "fmt", Kind: "prompt", Posture: "continue", State: "begun", Started: at, StartHead: "abc"},
			}},
			{Point: "pre-pr", State: "resolved", Resolved: at},
		},
		Records: []StepRecord{stepRecord(1, "001-step-pre-ci.rec", "passed")},
	}
	err := s.UpdateStepRun(ctx, stepTree, "000001", func(r *StepRun) error {
		r.Points, r.Records = want.Points, want.Records
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	got, err := s.StepRun(ctx, stepTree, "000001")
	if err != nil || !reflect.DeepEqual(*got, want) {
		t.Errorf("the run read back:\n%+v\nwant\n%+v\n%v", got, want, err)
	}

	// A change that fails stores nothing, and a stored record is never removed.
	failed := errors.New("refused")
	err = s.UpdateStepRun(ctx, stepTree, "000001", func(r *StepRun) error {
		r.Points = nil
		r.Records = append(r.Records, stepRecord(2, "002-step-pre-ci.rec", "failed"))
		return failed
	})
	if !errors.Is(err, failed) {
		t.Errorf("a failed change: %v", err)
	}
	if err := s.UpdateStepRun(ctx, stepTree, "000001", func(r *StepRun) error { r.Records = nil; return nil }); err == nil {
		t.Error("a stored record was removed")
	}
	if err := s.UpdateStepRun(ctx, stepTree, "000009", func(*StepRun) error { return nil }); !errors.Is(err, ErrNoStepRun) {
		t.Errorf("a change to a run the store does not hold: %v", err)
	}
	if got, err := s.StepRun(ctx, stepTree, "000001"); err != nil || !reflect.DeepEqual(*got, want) {
		t.Errorf("the run after two refused changes: %+v, %v", got, err)
	}
}

// A step's begin reading is kept in the store, never in a file the caller
// can write, until its write drops it.
func TestAStepBeginIsKeptUntilDropped(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	at := time.Unix(1_767_614_400, 7).UTC()
	if _, _, ok, err := s.StepBegin(ctx, stepTree, "000001", "pre-ci", "lint"); ok || err != nil {
		t.Fatalf("a begin before any: %v, %v", ok, err)
	}
	for _, head := range []string{"a1", "b2"} {
		if err := s.PutStepBegin(ctx, stepTree, "000001", "pre-ci", "lint", at, head); err != nil {
			t.Fatal(err)
		}
	}
	if got, head, ok, err := s.StepBegin(ctx, stepTree, "000001", "pre-ci", "lint"); !ok || err != nil || !got.Equal(at) || head != "b2" {
		t.Errorf("the kept begin: %v %q %v %v", got, head, ok, err)
	}
	if err := s.DropStepBegin(ctx, stepTree, "000001", "pre-ci", "lint"); err != nil {
		t.Fatal(err)
	}
	if _, _, ok, err := s.StepBegin(ctx, stepTree, "000001", "pre-ci", "lint"); ok || err != nil {
		t.Errorf("a dropped begin: %v, %v", ok, err)
	}
}

// Adopting a worktree's cache stores the runs found in it, closes every run
// opened while the machine was off, leaves a live one alone, and happens once.
func TestAStepCacheIsAdoptedOnce(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	unit := StepUnit{Worktree: stepTree, Branch: "work", Kind: "task"}
	for run, origin := range map[string]string{"000001": StepOff, "000002": StepLive} {
		if err := s.OpenStepRun(ctx, unit, run, origin); err != nil {
			t.Fatal(err)
		}
	}
	held := stepRecord(1, "001-step-pre-ci.rec", "passed")
	if err := s.UpdateStepRun(ctx, stepTree, "000001", func(r *StepRun) error { r.Records = []StepRecord{held}; return nil }); err != nil {
		t.Fatal(err)
	}
	if adopted, runs, err := s.StepCache(ctx, stepTree); err != nil || adopted || len(runs) != 2 {
		t.Fatalf("the cache before its adoption: %v, %d run(s), %v", adopted, len(runs), err)
	}

	found := []StepRun{
		{Run: "000001", Records: []StepRecord{stepRecord(1, "001-step-pre-ci.rec", "edited"), stepRecord(2, "002-done-pre-ci.rec", "")}},
		{Run: "000002", Records: []StepRecord{stepRecord(1, "001-step-pre-ci.rec", "passed")}},
		{Run: "000003", Records: []StepRecord{stepRecord(1, "001-step-pre-ci.rec", "failed")}},
	}
	if err := s.AdoptStepCache(ctx, stepTree, found); err != nil {
		t.Fatal(err)
	}
	if err := s.AdoptStepCache(ctx, stepTree, []StepRun{{Run: "000004"}}); err != nil {
		t.Fatal(err)
	}
	adopted, runs, err := s.StepCache(ctx, stepTree)
	if err != nil || !adopted || len(runs) != 3 {
		t.Fatalf("the adopted cache: %v, %d run(s), %v", adopted, len(runs), err)
	}
	if r := runs[0]; r.Origin != StepAdopted || len(r.Records) != 2 || !reflect.DeepEqual(r.Records[0], held) {
		t.Errorf("a run opened off, adopted: %+v", r)
	}
	if r := runs[1]; r.Origin != StepLive || len(r.Records) != 0 {
		t.Errorf("a live run took a record at adoption: %+v", r)
	}
	if r := runs[2]; r.Run != "000003" || r.Origin != StepAdopted || len(r.Records) != 1 || r.Records[0].Outcome != "failed" {
		t.Errorf("a run found in the cache: %+v", r)
	}
	// What adoption took from the cache is marked unverified; what the store
	// held before is not.
	if !runs[0].Records[1].Unverified || runs[0].Records[0].Unverified || !runs[2].Records[0].Unverified {
		t.Errorf("the unverified marks: %+v, %+v", runs[0].Records, runs[2].Records)
	}
	if adopted, runs, err := s.StepCache(ctx, "/another/tree"); err != nil || adopted || len(runs) != 0 {
		t.Errorf("another worktree's cache: %v, %d run(s), %v", adopted, len(runs), err)
	}
}
