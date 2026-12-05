package floor

import "testing"

// The word token in a command, a commit message or prose is ordinary work.
func TestTheWordTokenInOrdinaryWorkPasses(t *testing.T) {
	f := New()
	for _, c := range []struct{ tool, in string }{
		{"Bash", `{"command":"grep -rn token core/internal/floor/shell.go"}`},
		{"Bash", `{"command":"git commit -m 'fix token validation-in-the-middleware'"}`},
		{"Bash", `{"command":"grep -rn token validateTokenWithOAuth2Provider"}`},
		{"Bash", `{"command":"grep -rn token src/Components/Button2/index.tsx"}`},
		{"Bash", `{"command":"git commit -m 'basic ConfigurationHandlerV2Implementation'"}`},
		{"Write", `{"file_path":"/w/unit/docs/x.md","content":"The basic configuration-of-the-floor-in-one-place keeps the token handling-in-the-middleware."}`},
	} {
		if got, _ := judged(f, worker(nil), tool(c.tool, c.in)); len(got) != 0 {
			t.Errorf("%s %s: refused as %v", c.tool, c.in, names(got))
		}
	}
}

// A token is found in a tool's decoded values, not only in its raw input.
func TestAJSONEscapedTokenIsFound(t *testing.T) {
	f := New()
	for _, in := range []string{
		`{"command":"echo g\u0068p_abcdefghijklmnopqrstuvwxyz0123"}`,
		`{"file_path":"/w/unit/a.txt","content":"Authorization: Bearer abcdefghijklmnopq\u0072stuvwxyz"}`,
	} {
		name := "Bash"
		if in[2] == 'f' {
			name = "Write"
		}
		got, certain := judged(f, worker(nil), tool(name, in))
		if !got[ClassSecret] || !certain {
			t.Errorf("%s: want a certain %s, got %v", in, ClassSecret, names(got))
		}
	}
}

// A repeated key hides nothing: every occurrence's value is scanned, and a
// key's own text with it.
func TestAnEscapedTokenUnderARepeatedKeyIsFound(t *testing.T) {
	f := New()
	for _, in := range []string{
		`{"command":"echo \u0067hp_abcdefghijklmnopqrstuvwxyz0123","command":"ls"}`,
		`{"env":{"k":"\u0067hp_abcdefghijklmnopqrstuvwxyz0123","k":"x"},"command":"ls"}`,
		`{"\u0067hp_abcdefghijklmnopqrstuvwxyz0123":1,"command":"ls"}`,
	} {
		got, certain := judged(f, worker(nil), tool("Bash", in))
		if !got[ClassSecret] || !certain {
			t.Errorf("%s: want a certain %s, got %v", in, ClassSecret, names(got))
		}
	}
}
