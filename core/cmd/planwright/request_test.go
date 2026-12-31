package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/ledger"
	"github.com/inkatze/planwright/core/internal/store"
)

type mergedPull struct{}

func (mergedPull) Pull(_ context.Context, repo, n string) (forge.Pull, error) {
	if repo+"#"+n != "acme/widgets#7" {
		return forge.Pull{}, errors.New("no such pull request")
	}
	return forge.Pull{Number: n, Merged: true, HeadSHA: "c1"}, nil
}

func (mergedPull) State(context.Context, string, string) (forge.State, error) {
	return forge.State{}, errors.New("not read here")
}

// requestDesk is a live ledger, the operator's messages typed into the desk
// session, and that session's calls of the request command.
type requestDesk struct {
	t         *testing.T
	dir, root string
}

func newRequestDesk(t *testing.T) requestDesk {
	t.Helper()
	dir, root := liveLedger(t)
	old := requestForge
	requestForge = func() ledger.Forge { return mergedPull{} }
	t.Cleanup(func() { requestForge = old })
	t.Setenv("CLAUDE_CODE_SESSION_ID", deskID)
	s, err := openStore(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	if err := errors.Join(s.RegisterSelf(t.Context(), store.Session{ID: deskID, Type: "mission-control", Program: "alpha"}), s.Close()); err != nil {
		t.Fatal(err)
	}
	return requestDesk{t, dir, root}
}

func (d requestDesk) hook(event, input string) string {
	d.t.Helper()
	byHarness(d.t, d.root, event)
	rc, out, errw := hook(d.t, input, event, "--store", d.dir, "--root", d.root)
	if rc != exitOK {
		d.t.Fatalf("%s: exit %d, stderr %q", event, rc, errw)
	}
	return out
}

func (d requestDesk) call(args ...string) (rc int, out, errw string) {
	d.t.Helper()
	var o, e bytes.Buffer
	rc = run(d.t.Context(), append(append([]string{"request"}, args...), "--store", d.dir, "--root", d.root), fixed, &o, &e)
	return rc, o.String(), e.String()
}

func (d requestDesk) does(args ...string) string {
	d.t.Helper()
	rc, out, errw := d.call(args...)
	if rc != exitOK {
		d.t.Fatalf("%q: exit %d, stderr %q", args, rc, errw)
	}
	return out
}

// throwKillSwitch throws it on an approval of its own.
func (d requestDesk) throwKillSwitch() {
	d.t.Helper()
	ctx, q := d.t.Context(), json.RawMessage(`{"question":"Stop?","options":[{"label":"Stop"},{"label":"Go on"}]}`)
	s, err := openStore(ctx, fixed, d.root, d.dir)
	if err != nil {
		d.t.Fatal(err)
	}
	defer s.Close()
	if err := errors.Join(
		s.RegisterSelf(ctx, store.Session{ID: "asker", Type: "tower"}),
		s.OpenAsk(ctx, store.Ask{ID: "stop", Session: "asker", Question: q,
			Approves: &store.Approves{Act: store.ActKillSwitch, Target: store.KillSwitchTarget, Commit: "c1", Yes: "Stop"}}),
		s.ShowAsks(ctx, store.Shown{Session: deskID, ToolUse: "use-s", Questions: []json.RawMessage{q}}),
	); err != nil {
		d.t.Fatal(err)
	}
	got, err := s.GiveAnswers(ctx, store.Given{Session: deskID, ToolUse: "use-s", Answers: map[string]string{"Stop?": "Stop"}})
	if err != nil {
		d.t.Fatal(err)
	}
	if err := s.ThrowKillSwitch(ctx, got[0].Approval, "c1"); err != nil {
		d.t.Fatal(err)
	}
}

func (d requestDesk) refuses(why string, args ...string) {
	d.t.Helper()
	if rc, out, errw := d.call(args...); rc != exitFailed || out != "" || !strings.Contains(errw, why) {
		d.t.Errorf("%q: exit %d, stdout %q, stderr %q; want a refusal saying %q", args, rc, out, errw, why)
	}
}

// REQ-E1.19: an ask closes on evidence the core read, once later messages are
// sorted, and only after the operator has seen its outcome.
func TestASessionClosesAnAskOnEvidence(t *testing.T) {
	d := newRequestDesk(t)
	d.hook("userpromptsubmit", promptCall("The card is wrong. Move it."))
	d.hook("userpromptsubmit", promptCall("The blue one."))
	const pull = "pull:acme/widgets#7"
	d.refuses("names no source the core reads", "close", "req-1", "--outcome", "Done.", "--evidence", "the worker says so")
	d.refuses("no such pull request", "close", "req-1", "--outcome", "Done.", "--evidence", "pull:acme/widgets#8")
	d.refuses("not sorted yet: req-2", "close", "req-1", "--outcome", "Done.", "--evidence", pull)
	d.does("attach", "req-2", "--to", "req-1")
	d.refuses("shown with an image", "close", "req-1", "--outcome", "Done.", "--evidence", pull, "--visible")
	d.refuses("names no pull request, rule or follow-up", "close", "req-1", "--outcome", "Done.", "--evidence", pull, "--problem")
	d.refuses("holds no rule:r-1", "close", "req-1", "--outcome", "Done.", "--evidence", pull, "--problem", "--fix", "rule:r-1")
	d.refuses("holds no rule:r-1", "close", "req-1", "--outcome", "Done.", "--evidence", pull, "--fix", "rule:r-1")
	if out := d.does("asks", "req-1", "--ask", "The card is wrong.", "--ask", "Move it."); out != "req-1.1\nreq-1.2\n" {
		t.Errorf("recorded %q", out)
	}
	d.does("close", "req-1.1", "--outcome", "It was the old list.", "--evidence", pull, "--problem", "--fix", pull)
	d.does("close", "req-1.2", "--outcome", "It is first.", "--evidence", pull)
	d.does("close", "req-2", "--outcome", "The blue one moved.", "--evidence", pull)
	if out := d.does("list"); !strings.HasPrefix(out, "2 open\nreq-1, the operator, 0m ago, work: none: The card is wrong. Move it.\nreq-2, ") {
		t.Errorf("listed %q", out)
	}
	if out := d.hook("stop", stopCall); !strings.Contains(out, "It is first.") {
		t.Errorf("shown %q", out)
	}
	d.hook("userpromptsubmit", promptCall("Good."))
	if out := d.does("list"); !strings.HasPrefix(out, "1 open\nreq-3, ") {
		t.Errorf("listed %q", out)
	}
	d.does("reopen", "req-1", "--changed", "It moved back.")
	d.does("due", "req-1", "--at", "2099-01-02T15:04:05Z")
	if out := d.does("list"); !strings.Contains(out, "req-1, the operator, 0m ago, work: none, due 2099-01-02T15:04:05Z") {
		t.Errorf("listed %q", out)
	}
}

func TestASessionSortsAndAnswersItsMessages(t *testing.T) {
	d := newRequestDesk(t)
	for _, text := range []string{"Thanks.", "Which day is it?", "Tell the worker to use blue."} {
		d.hook("userpromptsubmit", promptCall(text))
	}
	d.does("nothing", "req-1", "--reason", "an acknowledgement")
	d.does("question", "req-2")
	d.does("own", "req-3")
	if out := d.does("show", "req-3"); !strings.Contains(out, "> Tell the worker to use blue.") {
		t.Errorf("shown %q", out)
	}
	if out := d.does("commit", "--text", "Blue by Friday.", "--request", "req-3", "--at", "2099-01-02T15:04:05Z"); !strings.HasPrefix(out, "commitment-") {
		t.Errorf("recorded %q", out)
	}
	s, err := openStore(t.Context(), fixed, d.root, d.dir)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.LaunchSession(t.Context(), store.Session{ID: "w", Type: "headless-worker"}, store.Launch{Launcher: deskID}); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(t.TempDir(), "steer.txt")
	if err := os.WriteFile(file, []byte("See req-3."), 0o600); err != nil {
		t.Fatal(err)
	}
	d.refuses("a paraphrase alone", "relay", "--to", "w", "--text-file", file, "--about", "req-2")
	id := strings.TrimSpace(d.does("relay", "--to", "w", "--text-file", file, "--about", "req-3"))
	if it, err := s.Item(t.Context(), id); err != nil || !strings.Contains(it.Body, "> Tell the worker to use blue.") {
		t.Errorf("relayed %+v, %v", it, err)
	}
	s.Close()
}

// The session is the harness's, and the ledger must be on.
func TestTheRequestCommandIsForALiveSession(t *testing.T) {
	d := newRequestDesk(t)
	d.hook("userpromptsubmit", promptCall("Move the card."))
	t.Setenv("CLAUDE_CODE_SESSION_ID", "somebody")
	d.refuses("has no live row", "own", "req-1")
	t.Setenv("CLAUDE_CODE_SESSION_ID", "")
	d.refuses("no harness session is asking", "own", "req-1")
	t.Setenv("CLAUDE_CODE_SESSION_ID", deskID)
	off := requestDesk{t, filepath.Join(t.TempDir(), "store"), questionRoot(t)}
	s, err := openStore(t.Context(), fixed, off.root, off.dir)
	if err != nil {
		t.Fatal(err)
	}
	if err := errors.Join(s.RegisterSelf(t.Context(), store.Session{ID: deskID, Type: "tower"}), s.Close()); err != nil {
		t.Fatal(err)
	}
	off.refuses("the request ledger is not on", "list")
	for _, args := range [][]string{{}, {"merge"}, {"own"}, {"own", "--to"}, {"nothing", "req-1"}, {"own", "req-1", "--reason", "x"}, {"list", "extra"},
		{"due", "req-1", "--at", "soon"}} {
		if rc, _, errw := d.call(args...); rc != exitUsage || !strings.Contains(errw, "usage: planwright request") {
			t.Errorf("%q: exit %d, %q", args, rc, errw)
		}
	}
}

// control-plane REQ-J1.8, REQ-J1.10: a wake carries the program's open
// requests, only their count under the kill switch, nothing while the ledger
// is off, and never none where it cannot be read.
func TestAWakeCarriesTheOpenRequests(t *testing.T) {
	d := newRequestDesk(t)
	d.hook("userpromptsubmit", promptCall("Move the card."))
	wake := func(dir, root string) string {
		t.Helper()
		var o, e bytes.Buffer
		if rc := run(t.Context(), []string{"request", "wake", "--program", "alpha", "--store", dir, "--root", root}, fixed, &o, &e); rc != exitOK {
			t.Errorf("exit %d, stderr %q", rc, e.String())
		}
		return o.String()
	}
	if got := wake(d.dir, d.root); got != "Requests: 1 open\nreq-1, the operator, 0m ago, work: none: Move the card.\n" {
		t.Errorf("printed %q", got)
	}
	d.throwKillSwitch()
	if got := wake(d.dir, d.root); got != "Requests: 1 open\n" {
		t.Errorf("under the kill switch: %q", got)
	}
	if got := wake(d.dir, t.TempDir()); got != "Requests: the ledger cannot be read.\n" {
		t.Errorf("unreadable: %q", got)
	}
	if got := wake(filepath.Join(t.TempDir(), "store"), d.root); got != "" {
		t.Errorf("with no store: %q", got)
	}
}

// REQ-E1.16, REQ-E1.18: a session opens, times and closes its program's
// follow-ups; one over a refusal closes on the later entry that allowed the
// call, and one that is due reaches the inbox at the core's turn.
func TestASessionKeepsItsProgramsFollowUps(t *testing.T) {
	d := newRequestDesk(t)
	logged := func(outcome, use string) {
		t.Helper()
		s, err := openStore(t.Context(), fixed, d.root, d.dir)
		if err != nil {
			t.Fatal(err)
		}
		if err := errors.Join(s.LogDecision(t.Context(), store.DecisionEntry{Session: deskID, Outcome: outcome, Tier: "parser", Call: "sha256:c",
			ToolUse: use, Digest: "sha256:r"}), s.Close()); err != nil {
			t.Fatal(err)
		}
	}
	logged("deny", "u-1")
	refused, _, _ := strings.Cut(d.does("refusals"), "\t")
	n := strings.TrimPrefix(refused, "decision:")
	id := strings.TrimSpace(d.does("follow-up", "--text", "Push it again.", "--at", fixed.Now().Add(-time.Minute).Format(time.RFC3339), "--entry", n))
	if out := d.does("follow-ups"); !strings.Contains(out, id+", on ") || !strings.Contains(out, "over "+refused+": Push it again.") {
		t.Errorf("listed %q", out)
	}
	s, err := openStore(t.Context(), fixed, d.root, d.dir)
	if err != nil {
		t.Fatal(err)
	}
	if err := raiseRequests(t.Context(), fixed, s, d.root, d.dir); err != nil {
		t.Error(err)
	}
	it, err := s.Item(t.Context(), "follow-up:"+id+":1")
	if err = errors.Join(err, s.Close()); err != nil || it.Owner != "role:alpha" {
		t.Errorf("raised %+v, %v", it, err)
	}
	d.refuses("opened over a refusal", "done", id, "--evidence", "pull:acme/widgets#7")
	d.refuses("no follow-up", "done", "f-none", "--evidence", "pull:acme/widgets#7")
	d.refuses("one day to come", "retime", id, "--at", fixed.Now().Add(-time.Hour).Format(time.RFC3339))
	d.does("retime", id, "--event", "release-cut")
	logged("allow", "u-2")
	allowed, _, _ := strings.Cut(d.does("refusals", "--entry", n), "\t")
	d.does("done", id, "--evidence", allowed)
	if out := d.does("follow-ups"); out != "" {
		t.Errorf("still open: %q", out)
	}
	plain := strings.TrimSpace(d.does("follow-up", "--text", "Look again."))
	d.refuses("names no source", "done", plain, "--evidence", "the worker says so")
	d.does("done", plain, "--evidence", "pull:acme/widgets#7")
}

// control-plane REQ-J1.11, REQ-J1.12: a program's days on the ledger, and in
// one line what its two holds stopped or would have.
func TestTheLedgersDaysArePrinted(t *testing.T) {
	d := newRequestDesk(t)
	if out := d.does("counts"); !strings.HasPrefix(out, "Nothing happened") {
		t.Errorf("an empty ledger: %q", out)
	}
	d.hook("userpromptsubmit", promptCall("Move the card."))
	d.does("nothing", "req-1", "--reason", "It is done.")
	out := d.does("counts", "--most", "7")
	day := fixed.Now().Local().Format(time.DateOnly)
	if !strings.Contains(out, day+": 1 captured; closed 1 (nothing 1); 0 raised as unanswered\n") ||
		!strings.Contains(out, "The turn-end hold (shadow) covered 0 turns and the take's refusal (shadow) 0 takes") {
		t.Errorf("%q", out)
	}
}
