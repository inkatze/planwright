package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

type ruleBook struct {
	t         *testing.T
	dir, root string
	home      string
}

// newRuleBook gives a fixture root the shipped body of the rules script, over
// one program's home.
func newRuleBook(t *testing.T, dir, root string) ruleBook {
	t.Helper()
	b := ruleBook{t, dir, root, t.TempDir()}
	for _, name := range []string{"mc-rules-shell.sh", "echo-safety.sh", "lock-lib.sh"} {
		body, err := os.ReadFile(filepath.Join("..", "..", "..", "scripts", name))
		if err != nil {
			t.Fatal(err)
		}
		script(t, filepath.Join(root, "scripts", name), string(body))
	}
	script(t, filepath.Join(root, "scripts", "mc-program.sh"), "#!/bin/sh\n[ \"$3\" = home ] && echo '"+b.home+"'/\"$2\"\n")
	return b
}

func (b ruleBook) call(args ...string) (rc int, out, errw string) {
	b.t.Helper()
	var o, e bytes.Buffer
	d := ruleDesk{clk: fixed, root: b.root, dir: b.dir, in: strings.NewReader(""), out: &o, errw: &e}
	rc = d.run(b.t.Context(), args)
	return rc, o.String(), e.String()
}

func (b ruleBook) does(args ...string) string {
	b.t.Helper()
	rc, out, errw := b.call(args...)
	if rc != exitOK || errw != "" {
		b.t.Fatalf("%q: exit %d, stderr %q", args, rc, errw)
	}
	return out
}

func (b ruleBook) doctor() string {
	b.t.Helper()
	var o, e bytes.Buffer
	if rc := run(b.t.Context(), []string{"doctor", "rules", "--store", b.dir, "--root", b.root}, fixed, &o, &e); rc != exitOK {
		b.t.Fatalf("exit %d, %q", rc, e.String())
	}
	return o.String()
}

func added(program, text string, more ...string) []string {
	return append([]string{"add", program, "--text", text, "--subject", "gates", "--source", "the operator", "--date", "2026-11-30"}, more...)
}

// REQ-A1.11: once the ledger is on, a rule is refused without its mark, an
// added one without what it replaces, and one that names a rule not in force
// in that store; what is taken is kept with both and counted by the doctor.
func TestARuleIsHeldToItsMarkAndDeclaration(t *testing.T) {
	dir, root := liveLedger(t)
	b := newRuleBook(t, dir, root)
	rc := (ruleDesk{clk: fixed, root: b.root, in: strings.NewReader(""), out: &bytes.Buffer{}, errw: &bytes.Buffer{}}).
		run(t.Context(), added("alpha", "An old rule."))
	if rc != exitOK {
		t.Fatalf("the body alone: exit %d", rc)
	}
	b.does(added("beta", "Beta's.", "--standing", "--replaces", "nothing")...)
	b.does(added("beta", "Beta's second.", "--standing", "--replaces", "nothing")...)
	for why, args := range map[string][]string{
		"--review <date> or --standing": added("alpha", "x", "--replaces", "nothing"),
		"says what it replaces":         added("alpha", "x", "--standing"),
		"in force in this":              added("alpha", "x", "--standing", "--replaces", "r-2"),
		"in this program's store: r-9":  added("alpha", "x", "--review", "2027-01-01", "--replaces", "r-9"),
		"carries --review":              {"supersede", "alpha", "r-1", "--text", "y", "--source", "s", "--date", "today"},
		"not a YYYY-MM-DD":              added("alpha", "x", "--review", "2027-02-30", "--replaces", "nothing"),
		"not both":                      added("alpha", "x", "--review", "2027-01-01", "--standing", "--replaces", "nothing"),
	} {
		if rc, out, errw := b.call(args...); rc == exitOK || out != "" || !strings.Contains(errw, why) {
			t.Errorf("%q: exit %d, %q, %q; want a refusal saying %q", args, rc, out, errw, why)
		}
	}
	before := b.doctor()
	if !strings.Contains(before, "rule\talpha\tr-1\tundeclared\tits mark, what it replaces\n") || !strings.Contains(before, "rules\talpha\t1 in force\t0 declare nothing\n") {
		t.Errorf("the doctor printed %q", before)
	}
	b.does(added("alpha", "Look again.", "--review", "2026-11-30", "--replaces", "nothing")...)
	b.does(added("alpha", "One gate.", "--standing", "--replaces", "r-1")...)
	after := b.doctor()
	if after != "rule\talpha\tr-2\tpast its review date\t2026-11-30\nrules\talpha\t2 in force\t1 declare nothing\nrules\tbeta\t2 in force\t2 declare nothing\n" {
		t.Errorf("the doctor printed %q", after)
	}
	b.does("supersede", "alpha", "r-2", "--withdraw", "--source", "the operator", "--date", "today")
	if rc, _, errw := b.call(added("alpha", "x", "--standing", "--replaces", "r-2")...); rc == exitOK || !strings.Contains(errw, "in force") {
		t.Errorf("a withdrawn rule was replaced: exit %d, %q", rc, errw)
	}
	if got := b.doctor(); !strings.Contains(got, "rules\talpha\t1 in force\t0 declare nothing\n") {
		t.Errorf("after the withdrawal the doctor printed %q", got)
	}
}

// A rule written to a file the store does not read is not in the store, and
// marks no rule there that has its id.
func TestARuleWrittenElsewhereMarksNoOther(t *testing.T) {
	dir, root := liveLedger(t)
	b := newRuleBook(t, dir, root)
	host := ruleDesk{clk: fixed, root: b.root, in: strings.NewReader(""), out: &bytes.Buffer{}, errw: &bytes.Buffer{}}
	if rc := host.run(t.Context(), added("alpha", "The host's.")); rc != exitOK {
		t.Fatalf("the body alone: exit %d", rc)
	}
	script(t, filepath.Join(root, "scripts", "mc-program.sh"),
		"#!/bin/sh\nhome='"+t.TempDir()+"'\n[ \"$(pwd)\" != / ] || home='"+b.home+"'\n[ \"$3\" = home ] && echo \"$home/$2\"\n")
	for _, id := range []string{"r-1", "r-2"} {
		rc, out, errw := b.call(added("alpha", "The checkout's.", "--standing", "--replaces", "nothing")...)
		if rc != exitOK || !strings.HasPrefix(out, "rule "+id+" added") || !strings.Contains(errw, "from another file") {
			t.Errorf("%s: exit %d, %q, %q", id, rc, out, errw)
		}
	}
	if got := b.doctor(); got != "rule\talpha\tr-1\tundeclared\tits mark, what it replaces\nrules\talpha\t1 in force\t0 declare nothing\n" {
		t.Errorf("the doctor printed %q", got)
	}
}

// Each write's own reversal is one the store takes.
func TestARulesReversalIsTaken(t *testing.T) {
	dir, root := liveLedger(t)
	b := newRuleBook(t, dir, root)
	b.does(added("alpha", "One gate.", "--review", "2027-01-01", "--replaces", "nothing")...)
	undo := func(said string) {
		t.Helper()
		_, line, _ := strings.Cut(said, "\nundo\t")
		f := strings.Split(strings.TrimSpace(line), "\t")
		var words []string
		for i, part := range strings.Split(f[len(f)-1], "'") {
			if i%2 == 1 {
				words = append(words, part)
			} else {
				words = append(words, strings.Fields(part)...)
			}
		}
		b.does(words[1:]...)
	}
	undo(b.does("supersede", "alpha", "r-1", "--text", "Two gates.", "--standing", "--source", "s", "--date", "today"))
	undo(b.does("supersede", "alpha", "r-3", "--withdraw", "--source", "s", "--date", "today"))
	s, err := openStore(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	got, err := s.RulesInForce(t.Context(), "alpha")
	if err != nil || len(got) != 1 || got[0].Text != "One gate." || got[0].Review != "2027-01-01" || got[0].Declares != store.ReplacesNothing {
		t.Errorf("in force %+v, %v", got, err)
	}
}

// As merged, every call is the shell body's own answer and the store takes
// nothing.
func TestTheRulesScriptIsItsBodyWhileTheLedgerIsOff(t *testing.T) {
	dir, root := t.TempDir()+"/store", questionRoot(t)
	b := newRuleBook(t, dir, root)
	if out := b.does(added("alpha", "One gate.")...); !strings.HasPrefix(out, "rule r-1 added (program): gates: One gate.\nundo\trule-add\t") {
		t.Errorf("printed %q", out)
	}
	if _, err := os.Stat(dir); !os.IsNotExist(err) {
		t.Errorf("a store was made: %v", err)
	}
	if rc, _, errw := b.call(); rc != exitUsage || !strings.Contains(errw, "usage: mc-rules.sh") {
		t.Errorf("exit %d, %q", rc, errw)
	}
}

// The script takes today for a date, and the store keeps the day.
func TestAReviewTodayIsKeptAsItsDay(t *testing.T) {
	dir, root := liveLedger(t)
	newRuleBook(t, dir, root).does(added("alpha", "One gate.", "--review", "today", "--replaces", "nothing")...)
	s, err := openStore(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	got, err := s.RulesInForce(t.Context(), "alpha")
	if want := fixed.Now().UTC().Format(time.DateOnly); err != nil || len(got) != 1 || got[0].Review != want {
		t.Errorf("in force %+v, %v; want a review on %s", got, err, want)
	}
}

// A caller of the script tells a program that is not configured, and a rule
// that cannot be superseded, by its exit code.
func TestARefusedRuleKeepsTheScriptsExitCode(t *testing.T) {
	dir, root := liveLedger(t)
	b := newRuleBook(t, dir, root)
	b.does(added("alpha", "One gate.", "--standing", "--replaces", "nothing")...)
	for id, want := range map[string]int{"r-9": exitFailed, "r-0": exitUsage, "r-1234567890": exitUsage} {
		if rc, _, errw := b.call("supersede", "alpha", id, "--text", "x", "--standing", "--source", "s", "--date", "today"); rc != want {
			t.Errorf("%s: exit %d, %q; want %d", id, rc, errw, want)
		}
	}
	for _, want := range []int{exitUsage, 3} {
		script(t, filepath.Join(root, "scripts", "mc-program.sh"), "#!/bin/sh\nexit "+strconv.Itoa(want)+"\n")
		if rc, _, errw := b.call(added("alpha", "x", "--standing", "--replaces", "nothing")...); rc != want {
			t.Errorf("exit %d, %q; want the script's own %d", rc, errw, want)
		}
	}
}
