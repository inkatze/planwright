package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/harness"
	"github.com/inkatze/planwright/core/internal/ledger"
	"github.com/inkatze/planwright/core/internal/service"
	"github.com/inkatze/planwright/core/internal/store"
)

func promptCall(text string) string {
	return `{"session_id":"` + deskID + `","hook_event_name":"UserPromptSubmit","prompt":"` + text + `","transcript_path":"/t.jsonl","cwd":"/w/unit"}`
}

const stopCall = `{"session_id":"` + deskID + `","hook_event_name":"Stop","last_assistant_message":"Moved.","stop_hook_active":false,"transcript_path":"/t.jsonl"}`

// ledgerRows are the ids and words of the requests the store at dir holds.
func ledgerRows(t *testing.T, dir, root string) [][2]string {
	t.Helper()
	s, err := openStore(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	open, err := s.OpenRequests(t.Context(), "")
	if err != nil {
		t.Fatal(err)
	}
	var out [][2]string
	for _, r := range open {
		out = append(out, [2]string{r.ID, r.Words})
	}
	return out
}

// As merged, with its switch off, the ledger prints nothing and opens no
// request; it counts the message in its trial.
func TestTheLedgerIsOffWhenMerged(t *testing.T) {
	personsSession(t)
	dir, root := t.TempDir()+"/store", questionRoot(t)
	for _, step := range [][2]string{{"userpromptsubmit", promptCall("Move the card.")}, {"stop", stopCall}} {
		byHarness(t, root, step[0])
		if rc, out, errw := hook(t, step[1], step[0], "--store", dir, "--root", root); rc != exitOK || out+errw != "" {
			t.Errorf("%s: exit %d, stdout %q, stderr %q", step[0], rc, out, errw)
		}
	}
	if got := ledgerRows(t, dir, root); len(got) != 0 {
		t.Errorf("opened %q", got)
	}
	if _, err := os.Stat(filepath.Join(dir, "aside")); !os.IsNotExist(err) {
		t.Errorf("the trial made the folder for messages kept aside: %v", err)
	}
	s, m, err := openSwitches(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if m.Live(t.Context(), ledger.Slice.Name, "") {
		t.Error("the ledger is live as merged")
	}
	sw, err := s.ReadSwitch(t.Context(), ledger.Slice.Name)
	if w := sw.Window; err != nil || w == nil || len(w.Tallies) != 1 || w.Tallies[0].Seen != 1 || w.Tallies[0].Differs != "" {
		t.Errorf("switch %+v, window %+v, %v; want one input counted", sw, w, err)
	}
}

// liveLedger is a store whose ledger is on, and the root its hooks run from.
func liveLedger(t *testing.T) (dir, root string) {
	t.Helper()
	personsSession(t)
	clk := newClock()
	dir, root = closedWindows(t, clk)
	if rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", ledger.Slice.Name, "--store", dir, "--root", root); rc != exitOK || !strings.Contains(out, ledger.Slice.Name+": turned on") {
		t.Fatalf("exit %d, %q, %q", rc, out, errw)
	}
	return dir, root
}

// REQ-E1.19: once live, a message and a selection are each one request, and
// the end of a turn shows the operator what closed.
func TestALiveLedgerKeepsMessagesAndSelections(t *testing.T) {
	dir, root := liveLedger(t)
	clk := newClock()
	clk.Advance(time.Hour)
	recordsOn(t, clk, dir, root)
	run := func(event, input string) string {
		t.Helper()
		byHarness(t, root, event)
		rc, out, errw := hook(t, input, event, "--store", dir, "--root", root)
		if rc != exitOK || strings.Contains(errw, "ledger") {
			t.Errorf("%s: exit %d, stdout %q, stderr %q", event, rc, out, errw)
		}
		return out
	}
	run("userpromptsubmit", promptCall("Thanks."))
	run("pretooluse", selectorCall("PreToolUse", ""))
	run("posttooluse", selectorCall("PostToolUse", dayAnswer))
	want := [][2]string{{"req-1", "Thanks."}, {"req-2", "Which day?\nFriday: Leaves a week, but only if nothing else slips."}}
	if got := ledgerRows(t, dir, root); len(got) != 2 || got[0] != want[0] || got[1] != want[1] {
		t.Errorf("open %q, want %q", got, want)
	}
	s, err := openStore(t.Context(), fixed, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.CloseNothing(t.Context(), store.Routing{}, "req-1", deskID, "an acknowledgement"); err != nil {
		t.Error(err)
	}
	s.Close()
	var a struct {
		Message string `json:"systemMessage"`
	}
	if out := run("stop", stopCall); json.Unmarshal([]byte(out), &a) != nil || !strings.Contains(a.Message, `"Thanks."`) {
		t.Errorf("the turn's end printed %q", out)
	}
}

// control-plane REQ-J1.3: with the store out of reach the message is kept
// aside and the hook says why, never refusing the prompt.
func TestAMessageIsKeptWhenTheStoreCannotOpen(t *testing.T) {
	dir, root := liveLedger(t)
	byHarness(t, root, "userpromptsubmit")
	if rc, _, errw := hook(t, promptCall("First."), "userpromptsubmit", "--store", dir, "--root", root); rc != exitOK {
		t.Fatal(rc, errw)
	}
	broken := t.TempDir()
	rc, out, errw := hook(t, promptCall("Second."), "userpromptsubmit", "--store", dir, "--root", broken)
	if rc != exitFailed || out != "" || errw == "" {
		t.Errorf("exit %d, stdout %q, stderr %q", rc, out, errw)
	}
	byHarness(t, broken, "userpromptsubmit")
	if rc, out, _ := hook(t, promptCall("Third."), "userpromptsubmit", "--store", dir, "--root", broken); rc != exitFailed || out != "" {
		t.Errorf("exit %d, stdout %q", rc, out)
	}
	kept, err := ledger.Aside{Dir: filepath.Join(dir, "aside")}.Waiting()
	if err != nil || len(kept) != 1 || kept[0].Words != "Third." {
		t.Errorf("kept aside %+v, %v; want the message the harness brought", kept, err)
	}
}

// REQ-E1.19: a message is never kept under a repository, aside included.
func TestNoMessageIsKeptUnderARepository(t *testing.T) {
	_, root := liveLedger(t)
	repo := t.TempDir()
	mkdir(t, filepath.Join(repo, ".git"))
	dir := filepath.Join(repo, "store")
	mkdir(t, dir)
	mkdir(t, filepath.Join(dir, "aside"))
	byHarness(t, root, "userpromptsubmit")
	if rc, _, _ := hook(t, promptCall("First."), "userpromptsubmit", "--store", dir, "--root", root); rc != exitFailed {
		t.Errorf("exit %d", rc)
	}
	if kept, err := (ledger.Aside{Dir: filepath.Join(dir, "aside")}).Waiting(); err != nil || len(kept) != 0 {
		t.Errorf("kept %+v, %v", kept, err)
	}
}

func TestALedgerHookStartedOtherwiseKeepsNothing(t *testing.T) {
	dir, root := liveLedger(t)
	for _, step := range [][2]string{{"userpromptsubmit", promptCall("Merge it.")}, {"stop", stopCall}} {
		rc, out, errw := hook(t, step[1], step[0], "--store", dir, "--root", root)
		if rc != exitFailed || out != "" || !strings.Contains(errw, harness.ErrNotHarness.Error()) {
			t.Errorf("%s: exit %d, stdout %q, stderr %q", step[0], rc, out, errw)
		}
	}
	if got := ledgerRows(t, dir, root); len(got) != 0 {
		t.Errorf("opened %q", got)
	}
}

func TestTheShippedLedgerSettingsAreRead(t *testing.T) {
	set, err := readLedger(t.Context(), fixed, repo(t), t.TempDir())
	if err != nil || set.Ledger.MaxChars != 600 || set.Ledger.PerMessage != 3 || set.Ledger.Overdue.Hours() != 24 || set.Hold != ledger.HoldShadow {
		t.Errorf("%+v, %v", set, err)
	}
}

// REQ-E1.19: a launch is held to its record only once the ledger is live.
func TestALaunchIsBriefedByTheLiveLedger(t *testing.T) {
	d := newRequestDesk(t)
	d.hook("userpromptsubmit", promptCall("Move the card."))
	s, m, err := openSwitches(t.Context(), fixed, d.root, d.dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	put(t, filepath.Join(d.root, "scripts", "resolve-root.sh"), "#!/bin/sh\necho specs\n")
	if err := os.Chmod(filepath.Join(d.root, "scripts", "resolve-root.sh"), 0o755); err != nil {
		t.Fatal(err)
	}
	l := service.Launch{Launcher: deskID, Dir: repo(t), Prompt: "Do req-1.", Row: store.Session{Type: "headless-worker", Program: "alpha"}}
	brief := func(serves string) (string, error) {
		l.Serves = serves
		return briefOf(t.Context(), fixed, s, m, d.root, l)
	}
	if got, err := brief("request:req-1"); err != nil || !strings.Contains(got, "> Move the card.") {
		t.Errorf("%q, %v", got, err)
	}
	for _, serves := range []string{"spec:core-rewrite/13.2", "release:acme/widgets#7"} {
		if _, err := brief(serves); err != nil {
			t.Errorf("%s: %v", serves, err)
		}
	}
	for _, serves := range []string{"", "spec:core-rewrite/999", "spec:no-such-spec", "spec:../x", "release:acme/widgets#8", "release:x", "program:alpha"} {
		if got, err := brief(serves); err == nil {
			t.Errorf("%q passed: %q", serves, got)
		}
	}
	dark, err := openStore(t.Context(), fixed, d.root, filepath.Join(t.TempDir(), "store"))
	if err != nil {
		t.Fatal(err)
	}
	defer dark.Close()
	off, err := hookSwitches(d.root, dark, nil)
	if err != nil {
		t.Fatal(err)
	}
	l.Serves = ""
	if got, err := briefOf(t.Context(), fixed, dark, off, d.root, l); err != nil || got != l.Prompt {
		t.Errorf("with the ledger off: %q, %v", got, err)
	}
}

// REQ-E1.19, REQ-E1.18, REQ-H1.5: while the ledger is off, the core's turn
// raises neither an open request past its window nor a follow-up that is due,
// with the session path in its trial or on. The same rows are raised once the
// ledger is on.
func TestATurnRaisesNothingWhileTheLedgerIsOff(t *testing.T) {
	h := newHost(t)
	ctx, s := t.Context(), h.open()
	h.must(s.RegisterSelf(ctx, store.Session{ID: "mc", Type: "mission-control", Program: "alpha"}))
	_, err := s.Capture(ctx, store.Routing{}, store.Ledger{Mode: store.LedgerLive},
		store.Arrival{Session: "mc", Sender: store.Operator, Kind: store.FromOperator, Words: "Move the card."})
	h.must(err)
	h.must(s.OpenProduct(ctx, store.WorkProduct{Kind: store.FollowUp, ID: "f-1", Program: "alpha", Text: "Look again.", Day: h.clock.Now().Add(time.Minute)}))
	h.clock.Advance(time.Hour)
	db := storeDB(t, h.dir)
	ledgerIs := func(state string) {
		t.Helper()
		_, err := db.ExecContext(ctx, `INSERT INTO live_switches (slice, state, at, version) VALUES (?,?,0,?)
			ON CONFLICT(slice) DO UPDATE SET state=excluded.state`, ledger.Slice.Name, state, "code "+ledger.Code)
		h.must(err)
	}
	raised := func() (n int) {
		t.Helper()
		h.want(h.clock, "sessions", "turn")
		h.must(db.QueryRowContext(t.Context(), "SELECT count(*) FROM inbox_items WHERE kind IN ('request','follow-up')").Scan(&n))
		return n
	}
	ledgerIs("off")
	for _, path := range []string{"in its trial", "on"} {
		if path == "on" {
			h.turnOn()
		}
		if n := raised(); n != 0 || h.pushes() != nil {
			t.Errorf("the session path %s: a turn with the ledger off raised %d items and pushed %q", path, n, h.pushes())
		}
		h.clock.Advance(time.Hour)
	}
	ledgerIs("on")
	if n := raised(); n < 2 {
		t.Errorf("a turn with the ledger on raised %d items, want the request and the follow-up", n)
	}
}
