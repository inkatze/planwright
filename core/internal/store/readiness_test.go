package store

import (
	"context"
	"errors"
	"reflect"
	"testing"
	"time"
)

// A session's row is found by the worktree it works in; an ended row is no
// one's, and two live rows on one worktree name no session at all.
func TestASessionIsFoundByItsWorktree(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	for _, r := range []Session{
		{ID: "a", Type: "headless-worker", Worktree: "/w/a"},
		{ID: "b", Type: "headless-worker", Worktree: "/w/b"},
		{ID: "b2", Type: "tower", Worktree: "/w/b"},
		{ID: "c", Type: "headless-worker", Worktree: "/w/c"},
	} {
		if err := s.PutSession(ctx, r); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := s.db.ExecContext(ctx, "UPDATE sessions SET state='ended' WHERE id='c'"); err != nil {
		t.Fatal(err)
	}
	if got, err := s.SessionAt(ctx, "/w/a"); err != nil || got == nil || got.ID != "a" {
		t.Errorf("the one row on /w/a: %+v, %v", got, err)
	}
	if got, err := s.SessionAt(ctx, "/w/c"); err != nil || got != nil {
		t.Errorf("an ended row: %+v, %v", got, err)
	}
	if got, err := s.SessionAt(ctx, "/w/none"); err != nil || got != nil {
		t.Errorf("no row: %+v, %v", got, err)
	}
	if got, err := s.SessionAt(ctx, "/w/b"); !errors.Is(err, ErrSessionAmbiguous) || got != nil {
		t.Errorf("two live rows on one worktree: %+v, %v", got, err)
	}
	if got, err := s.SessionAt(ctx, ""); err != nil || got != nil {
		t.Errorf("no worktree: %+v, %v", got, err)
	}
}

// Every run of every worktree a unit of the branch ran in, runs the machine
// adopted there included, oldest first; another branch's worktree is left
// out.
func TestTheRunsOfABranchAreEveryRunOfItsWorktrees(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	clk := fake(s)
	branch := "planwright/core-rewrite/task-12"
	steps := []struct {
		u   StepUnit
		run string
	}{
		{StepUnit{Worktree: "/w/one", Branch: branch, Kind: "task"}, "000001"},
		{StepUnit{Worktree: "/w/other", Branch: "planwright/flight/x", Kind: "flight"}, "000001"},
		{StepUnit{Worktree: "/w/two", Branch: branch, Kind: "task"}, "000001"},
		{StepUnit{Worktree: "/w/one", Branch: branch, Kind: "task"}, "000002"},
	}
	for _, st := range steps {
		clk.Advance(time.Second)
		if err := s.OpenStepRun(ctx, st.u, st.run, StepLive); err != nil {
			t.Fatal(err)
		}
	}
	clk.Advance(time.Second)
	if err := s.AdoptStepCache(ctx, "/w/two", []StepRun{{Run: "000000", Records: []StepRecord{stepRecord(1, "001-step-pre-ci.rec", "passed")}}}); err != nil {
		t.Fatal(err)
	}
	runs, err := s.StepRunsOnBranch(ctx, branch)
	if err != nil {
		t.Fatal(err)
	}
	var got [][2]string
	for _, r := range runs {
		got = append(got, [2]string{r.Worktree, r.Run})
	}
	want := [][2]string{{"/w/one", "000001"}, {"/w/two", "000001"}, {"/w/one", "000002"}, {"/w/two", "000000"}}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("runs %v, want %v", got, want)
	}
	if n := len(runs[3].Records); n != 1 || !runs[3].Records[0].Unverified {
		t.Errorf("the adopted run's records: %+v", runs[3].Records)
	}
	if runs, err := s.StepRunsOnBranch(ctx, "planwright/flight/none"); err != nil || len(runs) != 0 {
		t.Errorf("a branch with no unit: %v, %v", runs, err)
	}
}

// The approval records for a pull request's ready flip are those naming the
// act and the pull request; an expired one is no longer one.
func TestAFlipsApprovalRecordsAreRead(t *testing.T) {
	s := open(t, options(t))
	ctx := context.Background()
	s.approval(t, "ap-1", ActReadyFlip, "acme/widgets#7", commitA)
	s.approval(t, "ap-2", ActReadyFlip, "acme/widgets#7", "b0ffee0000000000000000000000000000000000")
	s.approval(t, "ap-3", ActReadyFlip, "acme/widgets#8", commitA)
	s.approval(t, "ap-4", "merge", "acme/widgets#7", commitA)
	s.approval(t, "ap-5", ActReadyFlip, "acme/widgets#7", commitA)
	if _, err := s.db.ExecContext(ctx, "UPDATE approvals SET scope='flip', expires=? WHERE id='ap-5'", epoch.Unix()); err != nil {
		t.Fatal(err)
	}
	got, err := s.FlipApprovals(ctx, "acme/widgets#7")
	want := []FlipApproval{{ID: "ap-1", Commit: commitA}, {ID: "ap-2", Commit: "b0ffee0000000000000000000000000000000000"}}
	if err != nil || !reflect.DeepEqual(got, want) {
		t.Errorf("records %+v, %v; want %+v", got, err, want)
	}
}
