package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/act"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/records"
	"github.com/inkatze/planwright/core/internal/store"
)

func askFor(t *testing.T, clk clock.Clock, args ...string) (rc int, out, errw string) {
	t.Helper()
	var o, e bytes.Buffer
	rc = run(t.Context(), append([]string{"approval"}, args...), clk, &o, &e)
	return rc, o.String(), e.String()
}

// liveRecords is a store whose records are live, holding a worker's row.
func liveRecords(t *testing.T) (clk *clock.Fake, dir, root string) {
	t.Helper()
	personsSession(t)
	clk = newClock()
	dir, root = closedWindows(t, clk)
	if rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", "--store", dir, "--root", root); rc != exitOK || !strings.Contains(out, records.Slice.Name+": turned on") {
		t.Fatalf("exit %d, %q, %q", rc, out, errw)
	}
	worker(t, dir)
	t.Setenv("CLAUDE_CODE_SESSION_ID", workerID)
	return clk, dir, root
}

// REQ-E1.5: a relayed go performs its act on the record the operator's own
// answer wrote, with no session carrying more than the question.
func TestAnApprovalIsAskedAnsweredAndRecorded(t *testing.T) {
	clk, dir, root := liveRecords(t)
	text := filepath.Join(t.TempDir(), "body.md")
	if err := os.WriteFile(text, []byte("Is Friday fine?"), 0o600); err != nil {
		t.Fatal(err)
	}
	rc, out, errw := askFor(t, clk, "ask", "--act", "message", "--target", "acme/widgets#7:ana", "--text-file", text, "--store", dir, "--root", root)
	if rc != exitOK {
		t.Fatalf("exit %d, stderr %q", rc, errw)
	}
	var asked struct {
		Record   string          `json:"record"`
		Question json.RawMessage `json:"question"`
	}
	if err := json.Unmarshal([]byte(out), &asked); err != nil {
		t.Fatalf("%v in %q", err, out)
	}
	const ask = "Should this message be sent to acme/widgets#7:ana?"
	for _, event := range [][2]string{{"PreToolUse", ""}, {"PostToolUse", `,"tool_response":{"answers":{"` + ask + `":"Send it"}}`}} {
		name := strings.ToLower(event[0])
		byHarness(t, root, name)
		call := `{"session_id":"` + deskID + `","hook_event_name":"` + event[0] + `","tool_name":"AskUserQuestion","tool_use_id":"toolu_q","cwd":"/w/unit",` +
			`"tool_input":{"questions":[` + string(asked.Question) + `]}` + event[1] + `}`
		if rc, out, errw := hook(t, call, name, "--store", dir, "--root", root); rc != exitOK || refuses([]byte(out)) {
			t.Fatalf("%s: exit %d, %q, %q", name, rc, out, errw)
		}
	}
	s, err := openStore(t.Context(), clk, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	use := store.ApprovalUse{ID: asked.Record, Act: "message", Target: "acme/widgets#7:ana", Text: act.Digest("Is Friday fine?")}
	if err := s.UseApproval(t.Context(), use); err != nil {
		t.Error(err)
	}
}

func TestAnApprovalIsNotAskedInTheTrial(t *testing.T) {
	personsSession(t)
	clk := newClock()
	dir, root := closedWindows(t, clk)
	worker(t, dir)
	t.Setenv("CLAUDE_CODE_SESSION_ID", workerID)
	rc, out, errw := askFor(t, clk, "ask", "--act", "ready-flip", "--target", "acme/widgets#7", "--commit", "c1", "--store", dir, "--root", root)
	if rc != exitFailed || out != "" || !strings.Contains(errw, "not on") {
		t.Errorf("exit %d, stdout %q, stderr %q", rc, out, errw)
	}
}

func TestApprovalUsageAndRefusals(t *testing.T) {
	clk, dir, root := liveRecords(t)
	at := []string{"--store", dir, "--root", root}
	for name, tc := range map[string]struct {
		args []string
		rc   int
		says string
	}{
		"no command":          {nil, exitUsage, "usage"},
		"no answer argument":  {[]string{"ask", "--act", "ready-flip", "--target", "acme/widgets#7", "--commit", "c1", "--answer", "yes"}, exitUsage, "usage"},
		"a stray word":        {append([]string{"ask"}, append(at, "extra")...), exitUsage, "usage"},
		"an unknown act":      {append([]string{"ask", "--act", "x", "--target", "a", "--commit", "c"}, at...), exitFailed, "no approval record"},
		"an end not a time":   {append([]string{"ask", "--act", "ready-flip", "--target", "a", "--commit", "c", "--scope", "x", "--for", "soon"}, at...), exitFailed, "--for"},
		"a text not readable": {append([]string{"ask", "--act", "message", "--target", "a", "--text-file", "/nowhere"}, at...), exitFailed, "/nowhere"},
	} {
		if rc, out, errw := askFor(t, clk, tc.args...); rc != tc.rc || out != "" || !strings.Contains(errw, tc.says) {
			t.Errorf("%s: exit %d, stdout %q, stderr %q", name, rc, out, errw)
		}
	}
	t.Setenv("CLAUDE_CODE_SESSION_ID", "")
	if rc, _, errw := askFor(t, clk, append([]string{"ask", "--act", "ready-flip", "--target", "a", "--commit", "c"}, at...)...); rc != exitFailed || !strings.Contains(errw, "session") {
		t.Errorf("no session: exit %d, stderr %q", rc, errw)
	}
}
