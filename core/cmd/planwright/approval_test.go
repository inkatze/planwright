package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/act"
	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/forge"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/records"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/verb"
)

func askFor(t *testing.T, clk clock.Clock, args ...string) (rc int, out, errw string) {
	t.Helper()
	var o, e bytes.Buffer
	rc = run(t.Context(), append([]string{"approval"}, args...), clk, &o, &e)
	return rc, o.String(), e.String()
}

// recordsOn turns the records' switch on, and the question check's, which the
// questions shown then have to pass.
func recordsOn(t *testing.T, clk clock.Clock, dir, root string) {
	t.Helper()
	for _, name := range []string{question.Slice, records.Slice.Name} {
		if rc, out, errw := liveSwitch(t.Context(), t, clk, "evaluate", name, "--store", dir, "--root", root); rc != exitOK || !strings.Contains(out, name+": turned on") {
			t.Fatalf("%s: exit %d, %q, %q", name, rc, out, errw)
		}
	}
}

// liveRecords is a store whose records are live, holding a worker's row.
func liveRecords(t *testing.T) (clk *clock.Fake, dir, root string) {
	t.Helper()
	personsSession(t)
	clk = newClock()
	dir, root = closedWindows(t, clk)
	recordsOn(t, clk, dir, root)
	worker(t, dir)
	t.Setenv("CLAUDE_CODE_SESSION_ID", workerID)
	return clk, dir, root
}

// answered asks for an approval as the worker, puts the question to the
// operator in the desk session through the hook the harness runs, and has
// them pick answer. It returns the id the record has if they approved.
func answered(t *testing.T, clk clock.Clock, dir, root, toolUse, answer string, args ...string) string {
	t.Helper()
	rc, out, errw := askFor(t, clk, append(append([]string{"ask"}, args...), "--store", dir, "--root", root)...)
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
	var q struct {
		Question string `json:"question"`
	}
	if err := json.Unmarshal(asked.Question, &q); err != nil {
		t.Fatal(err)
	}
	answers, err := json.Marshal(map[string]any{"answers": map[string]string{q.Question: answer}})
	if err != nil {
		t.Fatal(err)
	}
	for _, event := range [][2]string{{"PreToolUse", ""}, {"PostToolUse", `,"tool_response":` + string(answers)}} {
		name := strings.ToLower(event[0])
		byHarness(t, root, name)
		payload := `{"session_id":"` + deskID + `","hook_event_name":"` + event[0] + `","tool_name":"AskUserQuestion","tool_use_id":"` + toolUse + `","cwd":"/w/unit",` +
			`"tool_input":{"questions":[` + string(asked.Question) + `]}` + event[1] + `}`
		if rc, out, errw := hook(t, payload, name, "--store", dir, "--root", root); rc != exitOK || refuses([]byte(out)) {
			t.Fatalf("%s: exit %d, %q, %q", name, rc, out, errw)
		}
	}
	return asked.Record
}

// spends reads the store's approval records for the core's verbs.
type spends struct{ s *store.Store }

func (u spends) Use(ctx context.Context, a act.Approval) error {
	return u.s.UseApproval(ctx, store.ApprovalUse(a))
}

// REQ-E1.5: a relayed go performs its act on the forge on the record the
// operator's own answer wrote, with no session carrying more than the
// question. The act is refused with no approval, for another text and a
// second time.
func TestAnApprovedActReachesTheForge(t *testing.T) {
	clk, dir, root := liveRecords(t)
	files := t.TempDir()
	body, other, comments := filepath.Join(files, "body.md"), filepath.Join(files, "other.md"), filepath.Join(files, "comments.json")
	for path, text := range map[string]string{body: "Is Friday fine?", other: "Is Monday fine?", comments: `[{"path":"a","line":1,"body":"x"}]`} {
		if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	acts := []struct {
		verb, target, yes, sent string
		argv                    []string
	}{
		{verb.Message, "acme/widgets#7:ana", "Send it", `repos/acme/widgets/issues/7/comments {"body":"@ana Is Friday fine?"}`,
			[]string{"--repo", "acme/widgets", "--issue", "7", "--to", "ana"}},
		{verb.PRReview, "acme/widgets#9", "Post it", `repos/acme/widgets/pulls/9/reviews {"body":"Is Friday fine?","event":"COMMENT"}`,
			[]string{"--repo", "acme/widgets", "--pr", "9", "--event", "comment"}},
	}
	record := map[string]string{}
	for i, a := range acts {
		ask := []string{"--act", a.verb, "--target", a.target, "--text-file", body}
		record[a.verb] = answered(t, clk, dir, root, fmt.Sprintf("toolu_yes%d", i), a.yes, ask...)
		record[a.verb+" declined"] = answered(t, clk, dir, root, fmt.Sprintf("toolu_no%d", i), "No", ask...)
	}
	s, err := openStore(t.Context(), clk, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	var posted []string
	r := &act.Runner{
		Row: &call.Session{ID: workerID, Type: call.HeadlessWorker, Repo: "acme/widgets", Branch: "planwright/alpha/task-1", PR: "5"},
		Forge: forge.NewGH(func(_ context.Context, stdin []byte, args ...string) ([]byte, error) {
			if stdin != nil {
				posted = append(posted, args[3]+" "+string(stdin))
			}
			return []byte(`{"number":9,"user":{"login":"ana","type":"User"},"state":"open"}`), nil
		}),
		Approvals: spends{s}, ReadFile: os.ReadFile, Leaves: s.Leaves,
	}
	refusal, err := r.Run(t.Context(), verb.PRReview, append(slices.Clone(acts[1].argv),
		"--body-file", body, "--comments-file", comments, "--approval", record[verb.PRReview]))
	if refusal == nil || err != nil || posted != nil {
		t.Errorf("comments the question did not show: refusal %v, %v, posted %q", refusal, err, posted)
	}
	for _, a := range acts {
		for _, step := range []struct {
			name, file, record string
			done               bool
		}{
			{"the operator said no", body, record[a.verb+" declined"], false},
			{"another text", other, record[a.verb], false},
			{"approved", body, record[a.verb], true},
			{"a second time", body, record[a.verb], false},
		} {
			posted = nil
			refusal, err := r.Run(t.Context(), a.verb, append(slices.Clone(a.argv), "--body-file", step.file, "--approval", step.record))
			if err != nil || (refusal == nil) != step.done {
				t.Errorf("%s, %s: refusal %v, %v", a.verb, step.name, refusal, err)
			}
			if want := []string{a.sent}; step.done && !slices.Equal(posted, want) || !step.done && posted != nil {
				t.Errorf("%s, %s: posted %q", a.verb, step.name, posted)
			}
		}
	}
}

// REQ-E1.5: the record holds the commit and the scope the question named.
func TestAnApprovalHoldsTheCommitAndScopeAsked(t *testing.T) {
	clk, dir, root := liveRecords(t)
	flip := []string{"--act", store.ActReadyFlip, "--target", "acme/widgets#7", "--commit", "c1"}
	once := answered(t, clk, dir, root, "toolu_once", "Mark it ready", flip...)
	scoped := answered(t, clk, dir, root, "toolu_scoped", "Mark it ready", append(flip, "--scope", "this run", "--for", "1h")...)
	s, err := openStore(t.Context(), clk, root, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	use := func(record, commit string, passes bool, when string) {
		t.Helper()
		err := s.UseApproval(t.Context(), store.ApprovalUse{ID: record, Act: store.ActReadyFlip, Target: "acme/widgets#7", Commit: commit})
		if passes != (err == nil) || !passes && !errors.Is(err, store.ErrNoApproval) {
			t.Errorf("%s: %v", when, err)
		}
	}
	use(once, "c2", false, "another commit")
	use(once, "c1", true, "the commit asked")
	use(once, "c1", false, "a second use")
	use(scoped, "c1", true, "in scope")
	use(scoped, "c1", true, "in scope again")
	clk.Advance(time.Hour)
	use(scoped, "c1", false, "past the scope's end")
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
