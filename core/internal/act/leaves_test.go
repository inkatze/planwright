package act

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/verb"
)

// REQ-E1.19: no text a verb sends carries a person's words from the ledger,
// in a body, a comment or a title, and none is sent when that cannot be told.
func TestAPersonsWordsLeaveInNoText(t *testing.T) {
	const words = "move the blue card first"
	kept := errors.New("the words of req-1")
	for name, c := range map[string]struct {
		v     string
		files map[string]string
		argv  []string
	}{
		"a body":        {verb.PRWrite, map[string]string{"b": "He said: " + words}, []string{"--pr", "7", "--body-file", "b"}},
		"a title":       {verb.PRWrite, nil, []string{"--pr", "7", "--title", words}},
		"a comment":     {verb.PRReview, map[string]string{"b": "ok", "c": `[{"path":"a","body":"move the \u0062lue card first"}]`}, []string{"--pr", "7", "--event", "comment", "--body-file", "b", "--comments-file", "c"}},
		"a description": {verb.Record, nil, []string{"--sha", strings.Repeat("a", 40), "--context", "planwright/x", "--state", "success", "--description", words}},
	} {
		f := &fakeForge{}
		r := runner(t, workerRow(), f, records{})
		r.ReadFile = files(t, c.files)
		r.Leaves = func(_ context.Context, text string) error {
			if strings.Contains(text, words) {
				return kept
			}
			return nil
		}
		argv := append([]string{"--repo", repoArg}, c.argv...)
		refusal, err := run(t, r, c.v, argv...)
		if err != nil || refusal == nil || !strings.Contains(refusal.Reason, kept.Error()) {
			t.Errorf("%s: %v, %v", name, refusal, err)
		}
		r.Leaves = nil
		if refusal, err := run(t, r, c.v, argv...); err != nil || refusal == nil || !strings.Contains(refusal.Reason, "ledger cannot be read") {
			t.Errorf("%s with no ledger: %v, %v", name, refusal, err)
		}
		if len(f.acts) != 0 {
			t.Errorf("%s: acts %q", name, f.acts)
		}
	}
}
