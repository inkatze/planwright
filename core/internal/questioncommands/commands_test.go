package questioncommands

import (
	"encoding/json"
	"slices"
	"testing"

	"github.com/inkatze/planwright/core/internal/question"
)

func asked(t *testing.T, text string, options ...question.Option) json.RawMessage {
	t.Helper()
	if len(options) == 0 {
		options = []question.Option{{Label: "Go", Description: "it runs; nothing else is protected"}}
	}
	b, err := json.Marshal(map[string]any{"questions": []question.Question{{Question: text, Options: options}}})
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// REQ-E1.17: a question holds a command when its text has a fenced code
// block, untagged or in a shell language, or a code span the shell parser
// reads as a command with an argument.
func TestTheCommandsAQuestionHolds(t *testing.T) {
	for _, c := range []struct {
		name string
		in   json.RawMessage
		want []string
	}{
		{"no command", asked(t, "Merge the pull request now?"), nil},
		{"a fenced block", asked(t, "Run this?\n```sh\ngh pr merge 12 --squash\n```"), []string{"gh pr merge 12 --squash\n"}},
		{"a fenced block with no info string", asked(t, "Run this?\n```\ngit push origin x\n```"), []string{"git push origin x\n"}},
		{"a span with an argument", asked(t, "May I run `git push --force origin x`?"), []string{"git push --force origin x"}},
		{"a span that is a path", asked(t, "Shall I edit `config/defaults.yml`?"), nil},
		{"a span that is one word", asked(t, "Is `mise` installed?"), nil},
		{"in an option's description", asked(t, "Which?", question.Option{Label: "Push", Description: "runs `git push origin main`; protects nothing"}),
			[]string{"git push origin main"}},
		{"a block in another language", asked(t, "Is this right?\n```go\nfmt.Println(x)\n```\n```json\n{\"a\": 1}\n```"), nil},
		{"a console block", asked(t, "Run this?\n```console\n$ git push origin x\n```"), []string{"$ git push origin x\n"}},
		{"a block tagged shell", asked(t, "Run this?\n```shell\ngit push origin x\n```"), []string{"git push origin x\n"}},
		{"a shell tag in capitals", asked(t, "Run this?\n```Bash\ngit push origin x\n```"), []string{"git push origin x\n"}},
		{"an inline triple-backtick span", asked(t, "May I run ```git push origin x``` now?"), []string{"git push origin x"}},
		{"a triple-backtick span opening a line", asked(t, "```git push origin x``` now?"), []string{"git push origin x"}},
		{"a longer fence holding a shorter one", asked(t, "Run this?\n````go\n```\ngit push origin x\n```\n````"), nil},
		{"in an option's label", asked(t, "Which?", question.Option{Label: "`gh pr merge 3`", Description: "merges; protects nothing"}),
			[]string{"gh pr merge 3"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			got, err := Commands(c.in)
			if err != nil || !slices.Equal(got, c.want) {
				t.Errorf("commands %q (%v), want %q", got, err, c.want)
			}
		})
	}
	if _, err := Commands(json.RawMessage(`{"questions":"x"}`)); err == nil {
		t.Error("a question the check cannot parse gave its commands")
	}
	if _, err := Commands(asked(t, "Run this?\n```sh\ngit push origin x")); err == nil {
		t.Error("an unclosed fence gave its commands")
	}
}
