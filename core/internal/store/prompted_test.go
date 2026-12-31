package store

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"
)

// frame is a worker's permission prompt for a selector over the questions.
func frame(questions ...string) string {
	return `{"type":"control_request","request_id":"req-1","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion",` +
		`"input":{"questions":[` + strings.Join(questions, ",") + `]}}}`
}

// REQ-E1.10: the operator's answer to a worker's question, given in an
// attended session, is what the worker's own prompt is answered with.
func TestAWorkersQuestionIsAnsweredByTheOperatorsRecord(t *testing.T) {
	s, ctx := asking(t), t.Context()
	s.raise(t, routing(""), "w:req-1", KindPrompt, "w", frame(relayedQuestion, approvalQuestion))
	s.show(t, "desk", "use-1", relayedQuestion)
	s.give(t, "Which day?", "Wednesday")
	if got, err := s.Answers(ctx, "w"); err != nil || len(got) != 0 {
		t.Fatalf("answered with a question still open: %+v, %v", got, err)
	}
	s.show(t, "other", "use-2", approvalQuestion)
	if _, err := s.GiveAnswers(ctx, Given{Session: "other", ToolUse: "use-2", Answers: map[string]string{"Merge the widget change?": "Not now"}}); err != nil {
		t.Fatal(err)
	}
	got, err := s.Answers(ctx, "w")
	if err != nil || len(got) != 1 || got[0].ID != "w:req-1" {
		t.Fatalf("answers to send: %+v, %v", got, err)
	}
	var a struct {
		Behavior string `json:"behavior"`
		Input    struct {
			Questions []json.RawMessage `json:"questions"`
			Answers   map[string]string `json:"answers"`
		} `json:"updatedInput"`
	}
	if err := json.Unmarshal([]byte(got[0].Answer), &a); err != nil {
		t.Fatal(err)
	}
	if a.Behavior != "allow" || len(a.Input.Questions) != 2 || len(a.Input.Answers) != 2 ||
		a.Input.Answers["Which day?"] != "Wednesday" || a.Input.Answers["Merge the widget change?"] != "Not now" {
		t.Errorf("the prompt is answered with %s", got[0].Answer)
	}
	// Writing it to the worker is the records' one delivery.
	if n := s.one(t, "SELECT count(*) FROM inbox_items WHERE kind='answer'"); n != "0" {
		t.Errorf("%s inbox items beside the prompt's own answer", n)
	}
	if p, err := s.PendingAnswers(ctx, "w"); err != nil || len(p) != 2 {
		t.Errorf("pending before it is sent: %+v, %v", p, err)
	}
	if err := s.AnswerSent(ctx, "w:req-1"); err != nil {
		t.Fatal(err)
	}
	if p, err := s.PendingAnswers(ctx, "w"); err != nil || len(p) != 0 {
		t.Errorf("pending after it is sent: %+v, %v", p, err)
	}
	if got, err := s.Answers(ctx, "w"); err != nil || len(got) != 0 {
		t.Errorf("sent twice: %+v, %v", got, err)
	}
}

// A prompt answered another way leaves its question to no one.
func TestAPromptAnsweredAnotherWayTakesNoRecord(t *testing.T) {
	s, ctx := asking(t), t.Context()
	s.raise(t, routing(""), "w:req-1", KindPrompt, "w", frame(relayedQuestion))
	s.show(t, "other", "use-2", relayedQuestion)
	if err := s.Answer(ctx, "w:req-1", "desk", `{"behavior":"deny","message":"not now"}`, 1000); err != nil {
		t.Fatal(err)
	}
	if got, err := s.GiveAnswers(ctx, Given{Session: "other", ToolUse: "use-2", Answers: map[string]string{"Which day?": "Friday"}}); !errors.Is(err, ErrAnswered) || got != nil {
		t.Errorf("a record for a prompt already answered: %+v, %v", got, err)
	}
	s.show(t, "desk", "use-3", relayedQuestion)
	if got, err := s.GiveAnswers(ctx, Given{Session: "desk", ToolUse: "use-3", Answers: map[string]string{"Which day?": "Friday"}}); err != nil || len(got) != 1 || got[0].Session != "desk" {
		t.Errorf("shown again it is the showing session's own: %+v, %v", got, err)
	}
}

// A prompt its owner answers after the operator answered part of it may not
// carry the operator's words, so sending it leaves their answer pending.
func TestAPromptAnsweredAnotherWayDeliversNoRecord(t *testing.T) {
	s, ctx := asking(t), t.Context()
	s.raise(t, routing(""), "w:req-1", KindPrompt, "w", frame(relayedQuestion, approvalQuestion))
	s.show(t, "desk", "use-1", relayedQuestion)
	r := s.give(t, "Which day?", "Friday")[0]
	if err := s.Answer(ctx, "w:req-1", "desk", `{"behavior":"deny","message":"not now"}`, 1000); err != nil {
		t.Fatal(err)
	}
	if err := s.AnswerSent(ctx, "w:req-1"); err != nil {
		t.Fatal(err)
	}
	if p, err := s.PendingAnswers(ctx, "w"); err != nil || len(p) != 1 || p[0].ID != r.ID {
		t.Errorf("pending: %+v, %v", p, err)
	}
	if got, err := s.Answers(ctx, "w"); err != nil || len(got) != 0 {
		t.Errorf("the prompt is still to be sent: %+v, %v", got, err)
	}
}

// A prompt raised again opens nothing twice, and one that is no selector, or
// holds no question the core can read, opens nothing and is raised all the
// same.
func TestOnlyASelectorsPromptOpensAsks(t *testing.T) {
	for name, tc := range map[string]struct{ body, want string }{
		"a selector":            {frame(relayedQuestion), "1"},
		"another tool":          {strings.Replace(frame(relayedQuestion), "AskUserQuestion", "Bash", 1), "0"},
		"one unreadable":        {frame(relayedQuestion, `{"options":[]}`), "0"},
		"the same one twice":    {frame(relayedQuestion, relayedQuestion), "0"},
		"a masked question":     {frame(strings.Replace(relayedQuestion, "Which day?", "Is ghp_"+strings.Repeat("a1B2", 9)+" old?", 1)), "0"},
		"masked across a line":  {frame(strings.Replace(relayedQuestion, "Which day?", `Use http://localhost:3000\n@ana agrees?`, 1)), "0"},
		"a masked option":       {frame(strings.Replace(relayedQuestion, "Monday", "ghp_"+strings.Repeat("a1B2", 9), 1)), "0"},
		"no frame":              {"which day?", "0"},
		"a selector asking not": {frame(), "0"},
	} {
		s := asking(t)
		for range 2 {
			if it := s.raise(t, routing(""), "w:req-1", KindPrompt, "w", tc.body); it.State != "queued" {
				t.Errorf("%s: raised as %s", name, it.State)
			}
		}
		if got := s.one(t, "SELECT count(*) FROM asks"); got != tc.want {
			t.Errorf("%s: %s asks, want %s", name, got, tc.want)
		}
	}
}

// While the records are off a worker's prompt is raised as any other: nothing
// is kept beside it.
func TestAPromptOpensNoAsksWhileTheRecordsAreOff(t *testing.T) {
	for _, state := range []string{"none", SwitchOff, SwitchProgram} {
		s := asking(t)
		if _, err := s.db.ExecContext(t.Context(), "DELETE FROM live_switches"); err != nil {
			t.Fatal(err)
		}
		if state != "none" {
			s.records(t, state)
		}
		if it := s.raise(t, routing(""), "w:req-1", KindPrompt, "w", frame(relayedQuestion)); it.State != "queued" {
			t.Errorf("%s: raised as %s", state, it.State)
		}
		if n := s.one(t, "SELECT count(*) FROM asks"); n != "0" {
			t.Errorf("%s: %s asks", state, n)
		}
	}
}

// A request id used again after its prompt was pruned raises a prompt as any
// other. What the first one asked is withdrawn with it and answers nothing.
func TestAPrunedPromptsIdIsRaisedAgain(t *testing.T) {
	for _, state := range []string{SwitchOff, SwitchOn} {
		s, ctx := asking(t), t.Context()
		s.records(t, state)
		s.raise(t, routing(""), "w:req-1", KindPrompt, "w", frame(relayedQuestion))
		s.show(t, "other", "use-2", relayedQuestion)
		if err := s.MarkRead(ctx, "w:req-1", "desk"); err != nil {
			t.Fatal(err)
		}
		fake(s).Advance(48 * time.Hour)
		if n, err := s.Prune(ctx, "inbox_items", Limit{MaxAge: 24 * time.Hour}); err != nil || n != 1 {
			t.Fatalf("%s: pruned %d, %v", state, n, err)
		}
		if it := s.raise(t, routing(""), "w:req-1", KindPrompt, "w", frame(approvalQuestion)); it.State != "queued" {
			t.Errorf("%s: raised again as %s", state, it.State)
		}
		if state == SwitchOff {
			continue
		}
		if got, err := s.GiveAnswers(ctx, Given{Session: "other", ToolUse: "use-2", Answers: map[string]string{"Which day?": "Friday"}}); !errors.Is(err, ErrAnswered) || got != nil {
			t.Errorf("an answer to the pruned prompt: %+v, %v", got, err)
		}
		if got, err := s.Answers(ctx, "w"); err != nil || len(got) != 0 {
			t.Errorf("the second prompt was answered: %+v, %v", got, err)
		}
	}
}

// Pruning a prompt withdraws its own questions only: one still waiting for the
// operator keeps its question, and its answer.
func TestPruningAPromptLeavesAnothersQuestionsOpen(t *testing.T) {
	s, ctx := asking(t), t.Context()
	s.raise(t, routing(""), "w:req-1", KindPrompt, "w", frame(relayedQuestion))
	s.raise(t, routing(""), "w:req-2", KindPrompt, "w", frame(approvalQuestion))
	if err := s.MarkRead(ctx, "w:req-1", "desk"); err != nil {
		t.Fatal(err)
	}
	fake(s).Advance(48 * time.Hour)
	if n, err := s.Prune(ctx, "inbox_items", Limit{MaxAge: 24 * time.Hour}); err != nil || n != 1 {
		t.Fatalf("pruned %d, %v", n, err)
	}
	if got := s.one(t, "SELECT group_concat(prompt||' '||state, ', ' ORDER BY prompt) FROM asks"); got != "w:req-1 withdrawn, w:req-2 open" {
		t.Errorf("the prompts' questions: %s", got)
	}
	s.show(t, "desk", "use-1", approvalQuestion)
	s.give(t, "Merge the widget change?", "Not now")
	if got, err := s.Answers(ctx, "w"); err != nil || len(got) != 1 || got[0].ID != "w:req-2" {
		t.Errorf("answers to send: %+v, %v", got, err)
	}
}
