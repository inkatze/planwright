package records

import (
	"encoding/json"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/question"
	"github.com/inkatze/planwright/core/internal/store"
	"github.com/inkatze/planwright/core/internal/verb"
)

func rules(t *testing.T) question.Rules {
	t.Helper()
	_, file, _, _ := runtime.Caller(0)
	r, err := question.Load(t.Context(), filepath.Join(filepath.Dir(file), "..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	return r
}

type shownQuestion struct {
	Question string `json:"question"`
	Options  []struct {
		Label       string `json:"label"`
		Description string `json:"description"`
	} `json:"options"`
}

// Every act a record can approve has a question of the core's own words, which
// passes the check every question to the operator passes and names what the
// record will hold.
func TestEveryApprovalQuestionPassesTheQuestionCheck(t *testing.T) {
	rs, until := rules(t), epoch.Add(time.Hour)
	for act, w := range map[string]Want{
		store.ActReadyFlip:       {Target: "acme/widgets#7", Commit: "0123456789abcdef"},
		verb.KickoffPublish:      {Target: "planwright/widgets/spec", Commit: "0123456789abcdef"},
		verb.Message:             {Target: "acme/widgets#7:ana", Text: "Is Friday fine? It is the last day."},
		verb.PRReview:            {Target: "acme/widgets#7", Text: "Looks right."},
		liveswitch.ActOn:         {Target: "question-check", Commit: "sha256:0123456789abcdef"},
		liveswitch.ActOff:        {Target: "question-check", Commit: "sha256:0123456789abcdef"},
		liveswitch.ActTrial:      {Target: "question-check", Commit: "sha256:0123456789abcdef"},
		store.ActKillSwitch:      {Target: store.KillSwitchTarget, Commit: "0123456789abcdef"},
		store.ActKillSwitchReset: {Target: store.KillSwitchTarget, Commit: "0123456789abcdef"},
		store.ActHostEnable:      {Target: store.CapabilityService, Commit: "0123456789abcdef"},
		store.ActHostDisable:     {Target: store.CapabilityService, Commit: "0123456789abcdef"},
	} {
		for _, scope := range []string{"", "tonight's run"} {
			w.Act, w.Scope, w.Expires = act, scope, time.Time{}
			if scope != "" {
				w.Expires = until
			}
			raw, yes, err := Compose(w)
			if err != nil {
				t.Errorf("%s: %v", act, err)
				continue
			}
			call, err := json.Marshal(map[string]any{"questions": []json.RawMessage{raw}})
			if err != nil {
				t.Fatal(err)
			}
			if v := rs.Check(call); v.Refused() {
				t.Errorf("%s: the check returns it: %v", act, v.Reasons)
			}
			var q shownQuestion
			if err := json.Unmarshal(raw, &q); err != nil {
				t.Fatal(err)
			}
			whole := string(raw)
			if len(q.Options) != 2 || q.Options[0].Label != yes {
				t.Errorf("%s: options %+v, the approving one %q", act, q.Options, yes)
			}
			if !strings.Contains(q.Question, w.Target) || !strings.Contains(q.Question, w.Commit) {
				t.Errorf("%s: the question names not its target and commit: %s", act, q.Question)
			}
			if w.Text != "" && !strings.HasSuffix(q.Options[0].Description, w.Text) {
				t.Errorf("%s: the text is not shown whole: %s", act, whole)
			}
			if scope != "" && (!strings.Contains(whole, scope) || !strings.Contains(whole, "2026-12-01 13:00 UTC")) {
				t.Errorf("%s: the scope and its end are not shown: %s", act, whole)
			}
		}
	}
}

func TestAQuestionTheOperatorCouldNotReadIsNotComposed(t *testing.T) {
	good := Want{Act: verb.Message, Target: "acme/widgets#7:ana", Text: "Friday."}
	for name, change := range map[string]func(*Want){
		"an act no record approves":    func(w *Want) { w.Act = "format-disk" },
		"no target":                    func(w *Want) { w.Target = "" },
		"a target on two lines":        func(w *Want) { w.Target = "a\nb" },
		"a commit with a space":        func(w *Want) { w.Commit = "c1 c2" },
		"a message with no text":       func(w *Want) { w.Text = "" },
		"a text for an act sends none": func(w *Want) { w.Act = store.ActReadyFlip; w.Commit = "c1" },
		"an act with no commit":        func(w *Want) { w.Act = store.ActReadyFlip; w.Text = "" },
		"a hidden character":           func(w *Want) { w.Text = "Fri\u202eday" },
		"a control character":          func(w *Want) { w.Text = "Fri\x1b[2Kday" },
		"a text too long to show":      func(w *Want) { w.Text = strings.Repeat("a", maxShown+1) },
		"a scope with no end":          func(w *Want) { w.Scope = "tonight" },
		"an end with no scope":         func(w *Want) { w.Expires = epoch },
	} {
		w := good
		change(&w)
		if raw, _, err := Compose(w); err == nil {
			t.Errorf("%s: composed %s", name, raw)
		}
	}
}
