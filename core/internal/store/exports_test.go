package store

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func (s *Store) export(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(s.opts.Dir, "exports", name+".jsonl"))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// REQ-B1.6: a change to a rule, follow-up, decision, ledger row, approval or
// capability row writes its text export.
func TestAChangedWorkProductWritesItsExport(t *testing.T) {
	s := open(t, options(t))
	ctx := t.Context()
	step := func(name, holds string, change func() error) {
		t.Helper()
		if err := change(); err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if got := s.export(t, name); !strings.Contains(got, holds) {
			t.Errorf("the %s export lacks %q:\n%s", name, holds, got)
		}
	}
	step("rules", "one gate per change", func() error { return s.PutRule(ctx, "r-1", "one gate per change") })
	step("rules", "two gates per change", func() error { return s.PutRule(ctx, "r-1", "two gates per change") })
	if got := s.export(t, "rules"); strings.Contains(got, "one gate") || strings.Count(got, "\n") != 1 {
		t.Errorf("an edited rule left its old text:\n%s", got)
	}
	step("follow-ups", "prune the runs", func() error {
		return s.OpenProduct(ctx, WorkProduct{Kind: FollowUp, ID: "f-1", Program: "alpha", Text: "prune the runs"})
	})
	step("requests", "reply on the flight", func() error {
		return s.OpenProduct(ctx, WorkProduct{Kind: Request, ID: "q-1", Program: "alpha", Text: "reply on the flight"})
	})
	step("requests", "sent at noon", func() error { return s.CloseProduct(ctx, Request, "q-1", "sent at noon") })
	step("approvals", "go ahead", func() error {
		return s.exec(ctx, "INSERT INTO approvals (id,act,target,commit_sha,words,source,at) VALUES ('a','act','t','c','go ahead','s',1)")
	})
	step("approvals", `"used":7`, func() error { return s.exec(ctx, "UPDATE approvals SET used=7 WHERE id='a'") })
	step("capabilities", "turn it on", func() error {
		return s.exec(ctx, "INSERT INTO capabilities (name,enabled,words,at) VALUES ('service',1,'turn it on',1)")
	})
	if err := s.LogDecision(ctx, DecisionEntry{Session: "w", Outcome: "allow", Tier: "policy", Digest: "sha256:1"}); err != nil {
		t.Fatal(err)
	}
	if b, err := os.ReadFile(filepath.Join(s.opts.Dir, logName)); err != nil || !strings.Contains(string(b), "sha256:1") {
		t.Errorf("the decision log: %q, %v", b, err)
	}
	fi, err := os.Stat(filepath.Join(s.opts.Dir, "exports", "rules.jsonl"))
	if err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("the export's mode: %v, %v", fi, err)
	}
}

// REQ-B1.6: an export that could not be written stays due, the change it
// follows stands, and the next open writes it.
func TestAFailedExportStaysDue(t *testing.T) {
	o := options(t)
	s := open(t, o)
	blocked := filepath.Join(o.Dir, "exports")
	if err := os.WriteFile(blocked, []byte("in the way"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := s.PutRule(t.Context(), "r-1", "keep the change"); err != nil {
		t.Fatalf("a failed export failed its change: %v", err)
	}
	if due, err := s.ExportsDue(t.Context()); err != nil || len(due) != 1 || due[0] != "rules" {
		t.Errorf("due: %v, %v", due, err)
	}
	if err := os.Remove(blocked); err != nil {
		t.Fatal(err)
	}
	s.Close()
	s = open(t, o)
	if got := s.export(t, "rules"); !strings.Contains(got, "keep the change") {
		t.Errorf("the next open did not write the export: %q", got)
	}
	if due, err := s.ExportsDue(t.Context()); err != nil || len(due) != 0 {
		t.Errorf("still due: %v, %v", due, err)
	}
}

// REQ-B1.6: what only the store held is rebuilt whole from its exports and
// the decision log.
func TestWorkProductsAreRebuiltFromTheirExports(t *testing.T) {
	o := options(t)
	s := openFresh(t, o)
	ctx := t.Context()
	for _, err := range []error{
		s.PutRule(ctx, "r-1", "a rule\nof two lines"),
		s.OpenProduct(ctx, WorkProduct{Kind: FollowUp, ID: "f-1", Program: "alpha", Text: "prune the runs"}),
		s.OpenProduct(ctx, WorkProduct{Kind: Request, ID: "q-1", Text: "reply"}),
		s.CloseProduct(ctx, Request, "q-1", "sent"),
		s.exec(ctx, "INSERT INTO approvals (id,act,target,commit_sha,words,source,at) VALUES ('a','act','t','c','go ahead','s',1)"),
		s.exec(ctx, "INSERT INTO approvals (id,act,target,commit_sha,words,source,at) VALUES ('b',?,'acme/widgets#7','c','flip it','s',1)", ActReadyFlip),
		s.exec(ctx, "INSERT INTO capabilities (name,enabled,words,at) VALUES ('service',1,'turn it on',1)"),
		s.LogDecision(ctx, DecisionEntry{Session: "w", Outcome: "allow", Tier: "policy", Digest: "sha256:1"}),
	} {
		if err != nil {
			t.Fatal(err)
		}
	}
	fake(s).Advance(time.Hour)
	const all = `SELECT (SELECT group_concat(id||text||at) FROM rules)||'|'||
		(SELECT group_concat(kind||id||coalesce(program,'')||text||state||coalesce(evidence,'')||at) FROM work_products)||'|'||
		(SELECT group_concat(id||act||words) FROM approvals)||'|'||
		(SELECT group_concat(session||outcome||digest||at) FROM decisions)`
	want := s.one(t, all)
	s.Close()

	fresh := options(t)
	f := openFresh(t, fresh)
	if err := f.Restore(ctx, o.Dir); err != nil {
		t.Fatal(err)
	}
	if got := f.one(t, all); got != want {
		t.Errorf("rebuilt\n%s\nwant\n%s", got, want)
	}
	// What a text file says lets no act through.
	if got := f.one(t, "SELECT count(*) FROM approvals WHERE used IS NULL"); got != "0" {
		t.Errorf("%s approvals came back unused", got)
	}
	fake(f).Advance(-time.Hour)
	if got, err := f.FlipApprovals(ctx, "acme/widgets#7"); err != nil || len(got) != 0 {
		t.Errorf("a rebuilt ready flip approval is still open: %+v, %v", got, err)
	}
	if got := f.one(t, "SELECT enabled FROM capabilities WHERE name='service'"); got != "0" {
		t.Error("a host capability came back enabled")
	}
	if ds, err := f.Decisions(ctx, epoch.Add(-time.Hour), epoch.Add(time.Hour)); err != nil || len(ds) != 1 || ds[0].Digest != "sha256:1" {
		t.Errorf("the rebuilt log reads %+v, %v", ds, err)
	}
	if err := f.Restore(ctx, o.Dir); err == nil {
		t.Error("restored over a store that already holds work products")
	}
	if err := f.Restore(ctx, fresh.Dir); err == nil || !strings.Contains(err.Error(), "another directory") {
		t.Errorf("a store restored from itself: %v", err)
	}
	if err := f.Restore(ctx, filepath.Join(o.Dir, "none")); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("a store restored from no directory: %v", err)
	}
}
