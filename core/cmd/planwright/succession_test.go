package main

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/store"
)

const nextID = "33333333-3333-4333-8333-333333333333"

func (d requestDesk) handover(args ...string) (rc int, out, errw string) {
	d.t.Helper()
	var o, e bytes.Buffer
	rc = run(d.t.Context(), append(append([]string{"handover"}, args...), "--store", d.dir, "--root", d.root), fixed, &o, &e)
	return rc, o.String(), e.String()
}

// setting gives a fixture root's setting another value.
func (d requestDesk) setting(key, value string) {
	d.t.Helper()
	path := filepath.Join(d.root, "scripts", "resolve-config-knob.sh")
	body, err := os.ReadFile(path)
	if err != nil {
		d.t.Fatal(err)
	}
	writeFile(d.t, path, strings.Replace(string(body), "case \"$*\" in\n", "case \"$*\" in\n*"+key+"*) echo "+value+" ;;\n", 1))
	if err := os.RemoveAll(filepath.Join(d.dir, "settings-ledger")); err != nil {
		d.t.Fatal(err)
	}
}

func (d requestDesk) with(f func(s *store.Store) error) {
	d.t.Helper()
	s, err := openStore(d.t.Context(), fixed, d.root, d.dir)
	if err != nil {
		d.t.Fatal(err)
	}
	if err := errors.Join(f(s), s.Close()); err != nil {
		d.t.Fatal(err)
	}
}

// newSuccession is a live ledger with one request of the operator's, a rule,
// and the successor the desk launched.
func newSuccession(t *testing.T) (requestDesk, ruleBook) {
	t.Helper()
	d := newRequestDesk(t)
	b := newRuleBook(t, d.dir, d.root)
	b.does(added("alpha", "Tests first.", "--standing", "--replaces", "nothing")...)
	d.hook("userpromptsubmit", promptCall("Move the card."))
	d.with(func(s *store.Store) error {
		return s.LaunchSession(t.Context(), store.Session{ID: nextID, Type: "mission-control", Program: "alpha"}, store.Launch{Launcher: deskID})
	})
	return d, b
}

// REQ-C1.10: a brief is generated from the store, written where it is asked,
// and its difference from the last one printed.
func TestABriefIsGeneratedAndCompared(t *testing.T) {
	d, _ := newSuccession(t)
	file := filepath.Join(t.TempDir(), "brief.md")
	rc, out, errw := d.handover("brief", "--program", "alpha", "--session", "mc-next", "--predecessor", "mc-1", "--out", file)
	if rc != exitOK || !strings.Contains(out, "no brief before it") {
		t.Fatalf("exit %d, %q, %q", rc, out, errw)
	}
	text, err := os.ReadFile(file)
	if err != nil || !strings.Contains(string(text), "r-1 (standing): Tests first.") || !strings.Contains(string(text), "> Move the card.") ||
		!strings.Contains(string(text), "You are mc-next") {
		t.Fatalf("%v:\n%s", err, text)
	}
	if rc, _, errw := d.handover("is-brief", "--program", "alpha", "--file", file); rc != exitOK {
		t.Errorf("the generated brief is refused: %q", errw)
	}
	put(t, file, "And one more thing.\n")
	if rc, _, errw := d.handover("is-brief", "--program", "alpha", "--file", file); rc != exitFailed || !strings.Contains(errw, "generated") {
		t.Errorf("a brief with a session's words passed: exit %d, %q", rc, errw)
	}
	d.does("commit", "--text", "A summary each Friday.")
	if rc, out, errw = d.handover("brief", "--program", "alpha", "--session", "mc-next", "--predecessor", "mc-1", "--out", file); rc != exitOK ||
		!strings.Contains(out, "## Open commitments") || !strings.Contains(out, "A summary each Friday.") || strings.Contains(out, "Tests first") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
}

// REQ-C1.10: what changed is printed though the brief's file cannot be
// written: the next brief is compared with this one.
func TestWhatChangedOutlivesAFileThatCannotBeWritten(t *testing.T) {
	d, _ := newSuccession(t)
	if rc, _, errw := d.handover("brief", "--program", "alpha"); rc != exitOK {
		t.Fatalf("exit %d, %q", rc, errw)
	}
	d.does("commit", "--text", "A summary each Friday.")
	rc, out, errw := d.handover("brief", "--program", "alpha", "--out", t.TempDir())
	if rc != exitFailed || !strings.Contains(out, "A summary each Friday.") || !strings.Contains(errw, "directory") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
}

// REQ-C1.10: with the rules unreadable no brief is made, and the failure is
// raised to whoever holds the program's name.
func TestNoBriefWithoutItsRules(t *testing.T) {
	d, b := newSuccession(t)
	writeFile(t, filepath.Join(b.home, "alpha", "rules.yaml"), "format: 99\n")
	file := filepath.Join(t.TempDir(), "brief.md")
	rc, out, errw := d.handover("brief", "--program", "alpha", "--out", file)
	if _, err := os.Stat(file); rc != exitFailed || out != "" || err == nil || !strings.Contains(errw, "rules") {
		t.Fatalf("exit %d, %q, %q, %v", rc, out, errw, err)
	}
	d.with(func(s *store.Store) error {
		in, err := s.UnreadFor(t.Context(), "alpha")
		n := 0
		for _, it := range in {
			if it.Kind == store.KindFailure && strings.Contains(it.Body, "rules") {
				n++
			}
		}
		if n != 1 {
			t.Errorf("raised %+v", in)
		}
		return err
	})
}

// REQ-E1.19: a brief holds the operator's words, so it goes into no
// repository.
func TestABriefGoesIntoNoRepository(t *testing.T) {
	d, _ := newSuccession(t)
	in := t.TempDir()
	if err := os.Mkdir(filepath.Join(in, ".git"), 0o755); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(in, "brief.md")
	rc, _, _ := d.handover("brief", "--program", "alpha", "--out", file)
	if _, err := os.Stat(file); rc != exitFailed || err == nil {
		t.Errorf("exit %d, %v", rc, err)
	}
}

// REQ-C1.10, control-plane REQ-J1.12: enforced, a take is refused naming what
// the successor has not acknowledged; in shadow, the default, it goes on.
func TestATakeIsHeldToItsAcknowledgements(t *testing.T) {
	d, _ := newSuccession(t)
	t.Setenv("CLAUDE_CODE_SESSION_ID", nextID)
	if rc, out, errw := d.handover("take", "--program", "alpha", "--check"); rc != exitOK || !strings.Contains(out, "left\trequest:req-1") {
		t.Errorf("in shadow: exit %d, %q, %q", rc, out, errw)
	}
	d.setting("request_handover_refusal", "enforce")
	if rc, _, errw := d.handover("take", "--program", "alpha"); rc != exitFailed || !strings.Contains(errw, "request:req-1") {
		t.Fatalf("taken over it: exit %d, %q", rc, errw)
	}
	if rc, _, errw := d.handover("ack", "--program", "alpha", "request:req-1"); rc != exitOK {
		t.Fatal(errw)
	}
	if rc, out, errw := d.handover("take", "--program", "alpha"); rc != exitOK || !strings.Contains(out, "took\t"+nextID+"\t"+deskID) {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
}

// A take that is only recorded holds up no session the store cannot judge.
func TestAnUnjudgedTakeIsHeldUpOnlyWhereTakesAreRefused(t *testing.T) {
	d, _ := newSuccession(t)
	if rc, out, errw := d.handover("live", "--program", "alpha"); rc != exitOK || out != "live\n" || errw != "" {
		t.Errorf("the ledger is on: exit %d, %q, %q", rc, out, errw)
	}
	t.Setenv("CLAUDE_CODE_SESSION_ID", "44444444-4444-4444-8444-444444444444")
	if rc, out, errw := d.handover("take", "--program", "alpha", "--check"); rc != exitOK || out != "" || !strings.Contains(errw, "not judged") {
		t.Errorf("in shadow: exit %d, %q, %q", rc, out, errw)
	}
	if rc, _, _ := d.handover("take", "--program", "alpha"); rc != exitFailed {
		t.Errorf("a name was moved to a session the store does not know: exit %d", rc)
	}
	d.setting("request_handover_refusal", "enforce")
	if rc, _, errw := d.handover("take", "--program", "alpha", "--check"); rc != exitFailed {
		t.Errorf("enforced: exit %d, %q", rc, errw)
	}
}

// control-plane REQ-J1.10: the kill switch stands the refusal down.
func TestTheKillSwitchStandsTheTakesRefusalDown(t *testing.T) {
	d, _ := newSuccession(t)
	d.setting("request_handover_refusal", "enforce")
	d.throwKillSwitch()
	t.Setenv("CLAUDE_CODE_SESSION_ID", nextID)
	if rc, out, errw := d.handover("take", "--program", "alpha"); rc != exitOK {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
}

// Merging changes nothing: with the ledger off each verb a script calls says
// nothing and passes.
func TestAHandoverIsAsBeforeWhileTheLedgerIsOff(t *testing.T) {
	personsSession(t)
	dir, root := closedWindows(t, newClock())
	d := requestDesk{t, dir, root}
	t.Setenv("CLAUDE_CODE_SESSION_ID", deskID)
	file := filepath.Join(t.TempDir(), "brief.md")
	put(t, file, "A session's own words.")
	for _, args := range [][]string{{"live", "--program", "alpha"}, {"brief", "--program", "alpha", "--out", file + ".new"}, {"is-brief", "--program", "alpha", "--file", file},
		{"take", "--program", "alpha", "--check"}, {"take", "--program", "alpha"}} {
		if rc, out, errw := d.handover(args...); rc != exitOK || out+errw != "" {
			t.Errorf("%q: exit %d, %q, %q", args, rc, out, errw)
		}
	}
	if _, err := os.Stat(file + ".new"); err == nil {
		t.Error("a brief was written")
	}
}

// The store is read before the switch: over a database that is no regular
// file, every verb refuses.
func TestAHandoverRefusesOverADatabaseItCannotRead(t *testing.T) {
	d, _ := newSuccession(t)
	file := filepath.Join(t.TempDir(), "brief.md")
	put(t, file, "A session's own words.")
	verbs := [][]string{{"live", "--program", "alpha"}, {"brief", "--program", "alpha"}, {"is-brief", "--program", "alpha", "--file", file},
		{"ack", "--program", "alpha", "request:req-1"}, {"take", "--program", "alpha", "--check"}, {"take", "--program", "alpha"}}
	linked := t.TempDir()
	if err := os.Symlink(filepath.Join(d.dir, "core.db"), filepath.Join(linked, "core.db")); err != nil {
		t.Fatal(err)
	}
	there, none := d.dir, filepath.Join(t.TempDir(), "none")
	if _, err := os.Stat(filepath.Join(there, "core.db")); err != nil {
		t.Fatal(err)
	}
	for _, args := range verbs {
		d.dir = linked
		if rc, out, errw := d.handover(args...); rc != exitFailed || out != "" || !strings.Contains(errw, "not a regular file") {
			t.Errorf("%q over a link: exit %d, %q, %q", args, rc, out, errw)
		}
		d.dir = none
		if rc, out, errw := d.handover(args...); rc != exitOK || out+errw != "" {
			t.Errorf("%q over a new folder: exit %d, %q, %q", args, rc, out, errw)
		}
	}
}

// REQ-C1.10: a session launches a mission control's successor with no words
// of its own; the core writes its brief.
func TestASuccessorIsLaunchedOnTheGeneratedBrief(t *testing.T) {
	d, _ := newSuccession(t)
	s, m, err := openSwitches(t.Context(), fixed, d.root, d.dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	l := service.Launch{Launcher: deskID, Serves: "program:alpha", Row: store.Session{Type: "mission-control", Program: "alpha"}, Prompt: "Mind the build."}
	if got, err := briefOf(t.Context(), fixed, s, m, d.root, l); err == nil {
		t.Errorf("launched on a session's words: %q", got)
	}
	l.Prompt = ""
	if got, err := briefOf(t.Context(), fixed, s, m, d.root, l); err != nil || !strings.Contains(got, "Tests first.") || !strings.Contains(got, "> Move the card.") {
		t.Errorf("%q, %v", got, err)
	}
}

// REQ-G1.7: a worker records a wait only when it outlasts the prompt cache.
func TestAShortWaitIsWaitedInTheTurn(t *testing.T) {
	d, _ := newSuccession(t)
	d.with(func(s *store.Store) error {
		return s.LaunchSession(t.Context(), store.Session{ID: "w9", Type: "headless-worker", Program: "alpha"}, store.Launch{Launcher: deskID})
	})
	t.Setenv("CLAUDE_CODE_SESSION_ID", "w9")
	now := fixed.Now().UTC()
	stamp := func(minutes int) string { return now.Add(time.Duration(minutes) * time.Minute).Format(time.RFC3339) }
	d.refuses("prompt cache", "wait", "--text", "The checks.", "--at", stamp(30))
	d.does("wait", "--text", "The checks.", "--at", stamp(90))
	d.does("wait", "--text", "The checks.", "--event", "ci pr:12")
}

// REQ-G1.7, REQ-H1.5: the daemon is told of a wait, and given the brief of the
// worker after it, only where the worker's program has its ledger on.
func TestAWaitIsTheDaemonsWhereTheLedgerIsOn(t *testing.T) {
	personsSession(t)
	on := func(dir, root string) []store.Wait {
		t.Helper()
		s, m, err := openSwitches(t.Context(), fixed, root, dir)
		if err != nil {
			t.Fatal(err)
		}
		defer s.Close()
		if err := s.RegisterSelf(t.Context(), store.Session{ID: deskID, Type: "mission-control", Program: "alpha"}); err != nil {
			t.Fatal(err)
		}
		if err := s.LaunchSession(t.Context(), store.Session{ID: "w9", Type: "headless-worker", Program: "alpha"}, store.Launch{Launcher: deskID}); err != nil {
			t.Fatal(err)
		}
		if err := s.BeginWait(t.Context(), store.Wait{Session: "w9", Event: "ci pr:12", Reason: "the checks run"}); err != nil {
			t.Fatal(err)
		}
		waits := ledgerWaits{s, fixed, m}
		ws, err := waits.Waiting(t.Context())
		if err != nil {
			t.Fatal(err)
		}
		if len(ws) == 1 {
			if text, _, err := waits.Brief(t.Context(), ws[0]); err != nil || !strings.Contains(text, "the checks run") {
				t.Errorf("%q, %v", text, err)
			}
		}
		return ws
	}
	d := newRequestDesk(t)
	if ws := on(d.dir, d.root); len(ws) != 1 || ws[0].Session != "w9" {
		t.Errorf("with the ledger on: %+v", ws)
	}
	if ws := on(closedWindows(t, newClock())); len(ws) != 0 {
		t.Errorf("with the ledger off: %+v", ws)
	}
}

// A commitment closes on evidence the core read.
func TestACommitmentIsKeptOnEvidence(t *testing.T) {
	d := newRequestDesk(t)
	id := strings.TrimSpace(d.does("commit", "--text", "A summary each Friday."))
	d.refuses("no such pull request", "kept", id, "--evidence", "pull:acme/widgets#8")
	d.does("kept", id, "--evidence", "pull:acme/widgets#7")
	d.refuses("no open commitment", "kept", id, "--evidence", "pull:acme/widgets#7")
}

// control-plane REQ-J1.2, REQ-J1.9, REQ-J1.12: the doctor names each ledger
// setting a checkout gives another value, which rules nothing, and the kind of
// arrival no hook is proven to see.
func TestTheDoctorNamesWhatTheLedgerPassesOver(t *testing.T) {
	d := newRequestDesk(t)
	doctor := func() string {
		t.Helper()
		var o, e bytes.Buffer
		if rc := run(t.Context(), []string{"doctor", "ledger", "--store", d.dir, "--root", d.root}, fixed, &o, &e); rc != exitOK {
			t.Fatalf("exit %d, %q", rc, e.String())
		}
		return o.String()
	}
	if out := doctor(); strings.Contains(out, "setting\t") || !strings.Contains(out, "arrival\t") {
		t.Errorf("%q", out)
	}
	d.setting("request_turn_end_hold", `$([ "$PLANWRIGHT_REPO_ROOT" = none ] && echo shadow || echo enforce)`)
	if out := doctor(); !strings.Contains(out, "setting\trequest_turn_end_hold\tignored here: enforce\tin force: shadow\n") {
		t.Errorf("%q", out)
	}
}

// The store keeps a program's rules for the whole host, so the settings of the
// checkout a brief is asked for in name no other rule file.
func TestACheckoutsRulesDoNotEnterTheStore(t *testing.T) {
	d, b := newSuccession(t)
	rules, err := os.ReadFile(filepath.Join(b.home, "alpha", "rules.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	other := t.TempDir()
	if err := os.Mkdir(filepath.Join(other, "alpha"), 0o755); err != nil {
		t.Fatal(err)
	}
	put(t, filepath.Join(other, "alpha", "rules.yaml"), strings.Replace(string(rules), "Tests first.", "Tests never.", 1))
	script(t, filepath.Join(b.root, "scripts", "mc-program.sh"),
		"#!/bin/sh\nhome='"+other+"'\n[ \"$(pwd)\" != / ] || home='"+b.home+"'\n[ \"$3\" = home ] && echo \"$home/$2\"\n")
	if rc, out, errw := d.handover("brief", "--program", "alpha"); rc != exitOK || !strings.Contains(out, "Tests first.") || strings.Contains(out, "Tests never.") {
		t.Errorf("exit %d, %q, %q", rc, out, errw)
	}
}

// The shell and the core take the same handles for a session.
func TestASessionIsNamedAsTheShellNamesIt(t *testing.T) {
	d, _ := newSuccession(t)
	for name, want := range map[string]int{"mc@host:2": exitOK, "_mc=2": exitOK, "-": exitOK, "mc-": exitOK, "-mc": exitUsage, "a b": exitUsage, ".": exitUsage, "..": exitUsage} {
		rc, out, errw := d.handover("brief", "--program", "alpha", "--session="+name)
		if rc != want || rc == exitOK && name != "-" && !strings.Contains(out, "You are "+name+",") {
			t.Errorf("%q: exit %d, %q, %q; want %d", name, rc, out, errw, want)
		}
		rc, out, errw = d.handover("brief", "--program", "alpha", "--session=mc-next", "--predecessor="+name)
		if rc != want || rc == exitOK && name != "-" && !strings.Contains(out, "predecessor "+name+")") {
			t.Errorf("predecessor %q: exit %d, %q, %q; want %d", name, rc, out, errw, want)
		}
	}
}
