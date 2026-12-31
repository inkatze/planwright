package store

import (
	"slices"
	"strings"
	"testing"
	"time"
)

func ids(rs []Rule) []string {
	var out []string
	for _, r := range rs {
		out = append(out, r.ID)
	}
	return out
}

// REQ-A1.11: a rule's mark, its date and what it replaces are kept with it and
// written to its text export; an entry taken in again changes neither.
func TestARuleKeepsItsMarkAndDeclaration(t *testing.T) {
	s := desk(t)
	ctx := t.Context()
	put := func(rs ...Rule) {
		t.Helper()
		if err := s.PutRules(ctx, "alpha", rs); err != nil {
			t.Fatal(err)
		}
	}
	put(Rule{ID: "r-1", Text: "One gate.", Subject: "gates", Standing: true, Declares: ReplacesNothing},
		Rule{ID: "r-2", Text: "Two gates.", Subject: "gates", Review: "2027-01-01", Supersedes: "r-1", Declares: "r-1"},
		Rule{ID: "r-10", Text: "Ask first."}, Rule{ID: "r-3", Text: "Old.", Review: "2026-11-01", Supersedes: "", Declares: ""})
	if err := s.PutRules(ctx, "beta", []Rule{{ID: "r-1", Text: "Beta's."}}); err != nil {
		t.Fatal(err)
	}
	put(Rule{ID: "r-1", Text: "One gate.", Subject: "gates"}, Rule{ID: "r-2", Text: "Two gates.", Subject: "gates", Supersedes: "r-1"})
	got, err := s.RulesInForce(ctx, "alpha")
	if err != nil || !slices.Equal(ids(got), []string{"r-2", "r-3", "r-10"}) {
		t.Fatalf("in force %v, %v", ids(got), err)
	}
	now := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	if got[0].Declares != "r-1" || got[0].Review != "2027-01-01" || got[0].Past(now) || !got[1].Past(now) || got[1].Declares != "" || got[2].Marked() {
		t.Errorf("read %+v", got)
	}
	export := s.export(t, "rules")
	for _, want := range []string{`"review":"2027-01-01"`, `"declares":"r-1"`, `"declares":"nothing"`, `"standing":1`} {
		if !strings.Contains(export, want) {
			t.Errorf("the export has no %s:\n%s", want, export)
		}
	}
	put(Rule{ID: "r-11", Supersedes: "r-2", Withdrawn: true, Day: "2026-12-01"})
	if got, _ = s.RulesInForce(ctx, "alpha"); slices.Contains(ids(got), "r-2") || slices.Contains(ids(got), "r-11") {
		t.Errorf("in force after the withdrawal: %v", ids(got))
	}
	if w, err := s.Withdrawal(ctx, "alpha", "r-2"); err != nil || w == nil || w.ID != "r-11" {
		t.Errorf("withdrawn by %+v, %v", w, err)
	}
	if w, err := s.Withdrawal(ctx, "alpha", "r-1"); err != nil || w != nil {
		t.Errorf("a superseded rule reads as withdrawn by %+v, %v", w, err)
	}
	for name, want := range map[string]bool{"rule:r-10": true, "rule:r-2": false} {
		if has, err := s.HasRecord(ctx, "alpha", name); err != nil || has != want {
			t.Errorf("%s: %v, %v", name, has, err)
		}
	}
	if has, _ := s.HasRecord(ctx, "beta", "rule:r-10"); has {
		t.Error("a program was shown another's rule")
	}
}

// REQ-A1.11: a rule the migration brings in is undeclared for its mark and
// for what it replaces.
func TestTheMigrationBringsRulesInUndeclared(t *testing.T) {
	o := options(t)
	s := openBefore(t, o, "CREATE TABLE rules_new (")
	if err := s.exec(t.Context(), "INSERT INTO rules (id,text,program,at) VALUES ('r-1','One gate.','alpha',5)"); err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	s = openFresh(t, o)
	got, err := s.RulesInForce(t.Context(), "alpha")
	if err != nil || len(got) != 1 || got[0].Text != "One gate." || got[0].Marked() || got[0].Declares != "" {
		t.Errorf("brought in %+v, %v", got, err)
	}
	if err := s.PutRules(t.Context(), "alpha", []Rule{{ID: "r-2", Text: "Two.", Standing: true, Supersedes: "r-1"}}); err != nil {
		t.Fatal(err)
	}
	if got, err := s.RulesInForce(t.Context(), "alpha"); err != nil || len(got) != 1 || !got[0].Marked() || got[0].Declares != "" {
		t.Errorf("an earlier replaces field counts as a declaration: %+v, %v", got, err)
	}
}
