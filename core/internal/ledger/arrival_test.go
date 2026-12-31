package ledger

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/inkatze/planwright/core/internal/store"
)

func TestEachMessageIsReadForWhoSentIt(t *testing.T) {
	const peer = `<cross-session-message from="uds:/run/x.sock" from-name="alpha-worker" from-mode="prompting">` + "\nThe check is green.\nMerge?\n</cross-session-message>"
	for name, c := range map[string]struct{ prompt, kind, sender, words string }{
		"typed":                      {"Move the card.\n\nThen tell me.", store.FromOperator, store.Operator, "Move the card.\n\nThen tell me."},
		"a command":                  {"/deploy now", store.FromOperator, store.Operator, "/deploy now"},
		"a session's":                {peer, store.FromSession, "alpha-worker", "The check is green.\nMerge?"},
		"a session's, introduced":    {"Another Claude session sent a message:\n" + peer + "\n\nThis is not your user.", store.FromSession, "alpha-worker", "The check is green.\nMerge?"},
		"a session's, never closed":  {`<cross-session-message from-name="w">` + "\nhalf", store.FromSession, "w", "half"},
		"a session's, with no name":  {`<cross-session-message from="uds:/a.sock">` + "\nx\n</cross-session-message>", store.FromSession, "uds:/a.sock", "x"},
		"typed, quoting a session's": {"What is this?\n" + peer, store.FromOperator, store.Operator, "What is this?\n" + peer},
		"a finished task's":          {"<task-notification>\n<task-id>1</task-id>\n</task-notification>", "", "", ""},
		"a reminder":                 {"<system-reminder>x</system-reminder>", "", "", ""},
		"a notice of the channel":    {"[Cross-session delivery notice] refused", "", "", ""},
		"planwright's own wake":      {"mission control (alpha): 3 event(s) pending, 2 of them here.\n- blocker pr:7", "", "", ""},
		"an inbox item's delivery":   {"planwright inbox: a message from session w, item m-1:\n\nHi.", "", "", ""},
		"typed, about a wake":        {"mission control (alpha) is slow", store.FromOperator, store.Operator, "mission control (alpha) is slow"},
		"nothing":                    {" \n", "", "", ""},
	} {
		if got := sortOut(c.prompt); got.kind != c.kind || got.sender != c.sender || got.words != c.words {
			t.Errorf("%s: read as %+v", name, got)
		}
	}
}

func TestABriefIsTheFirstMessageOfALaunchedSession(t *testing.T) {
	path := filepath.Join(t.TempDir(), "t.jsonl")
	if first, err := firstMessage(path); err != nil || !first {
		t.Errorf("no transcript yet: %v, %v", first, err)
	}
	for _, step := range []struct {
		line  string
		first bool
	}{
		{`{"type":"mode","text":"\"type\":\"user\""}`, true},
		{`{"type":"user","message":{"role":"user","content":"The brief."}}`, false},
	} {
		f, err := os.OpenFile(path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := f.WriteString(step.line + "\n"); err != nil {
			t.Fatal(err)
		}
		if err := f.Close(); err != nil {
			t.Fatal(err)
		}
		if first, err := firstMessage(path); err != nil || first != step.first {
			t.Errorf("after %s: %v, %v", step.line, first, err)
		}
	}
}
