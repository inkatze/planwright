package redact

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestTextRemovesCredentials(t *testing.T) {
	long := strings.Repeat("a1B2", 10)
	for name, secret := range map[string]string{
		"github token":      "ghp_" + long,
		"github server":     "ghs_" + long,
		"fine-grained":      "github_pat_" + long,
		"anthropic":         "sk-ant-" + long,
		"openai shape":      "sk-" + long,
		"slack":             "xoxb-" + long,
		"slack app":         "xapp-" + long,
		"aws key id":        "AKIA" + strings.Repeat("A", 16),
		"gitlab":            "glpat-" + long,
		"1password":         "ops_" + long,
		"google":            "AIza" + strings.Repeat("b", 35),
		"json web token":    "eyJ" + long + "." + long + "." + long,
		"bearer":            long + "xyz",
		"url password":      "hunter2hunter2",
		"assigned password": "correcthorse",
	} {
		in := "x " + secret + " y"
		switch name {
		case "bearer":
			in = "Authorization: Bearer " + secret
		case "url password":
			in = "https://user:" + secret + "@host/path"
		case "assigned password":
			in = "DB_PASSWORD=" + secret + " run"
		}
		if out := Text(in); strings.Contains(out, secret) || !strings.Contains(out, "[redacted") {
			t.Errorf("%s: %q", name, out)
		}
	}
	key := "-----BEGIN " + "OPENSSH PRIVATE KEY-----\nabc\ndef\n-----END " + "OPENSSH PRIVATE KEY-----"
	if out := Text("a " + key + " b"); strings.Contains(out, "abc") || !strings.HasSuffix(out, " b") {
		t.Errorf("private key: %q", out)
	}
	cut := "-----BEGIN " + "RSA PRIVATE KEY-----\nabc"
	if out := Text(cut); strings.Contains(out, "abc") {
		t.Errorf("truncated private key: %q", out)
	}
}

func TestTextKeepsOrdinaryText(t *testing.T) {
	for _, s := range []string{
		"git push origin planwright/demo/task-1", "sha256:" + strings.Repeat("ab", 32),
		"https://github.com/acme/widgets/pull/42", "grep -n token file.go", "",
	} {
		if out := Text(s); out != s {
			t.Errorf("%q became %q", s, out)
		}
	}
}

// Envelopes are stored as JSON text, where a line break or tab before a token
// is the escape `\n` or `\t`: the letter before the token must not shield it.
func TestTextRemovesCredentialsAfterAJSONEscape(t *testing.T) {
	long := strings.Repeat("a1B2", 10)
	for _, secret := range []string{
		"ghp_" + long, "github_pat_" + long, "sk-ant-" + long, "sk-" + long, "xoxb-" + long,
		"AKIA" + strings.Repeat("A", 16), "AIza" + strings.Repeat("b", 35), "eyJ" + long + "." + long + "." + long,
	} {
		for _, esc := range []string{`\n`, `\t`, `\r`, `\f`, `\b`, `\\`, `\"`, `\/`, `\u000a`, `\u001B`} {
			in := `{"command":"echo hi` + esc + secret + `"}`
			out := Text(in)
			if strings.Contains(out, secret) || !json.Valid([]byte(out)) || !strings.Contains(out, esc+"[redacted") {
				t.Errorf("%s became %s", in, out)
			}
		}
	}
	in := `{"command":"curl -H @- <<EOF\nBearer ` + long + `\nEOF"}`
	if out := Text(in); strings.Contains(out, long) || !strings.Contains(out, `\nBearer [redacted]\nEOF`) {
		t.Errorf("%s became %s", in, out)
	}
}

// A redaction that broke the JSON around it would make a record unreadable.
func TestTextKeepsJSONDelimiters(t *testing.T) {
	in := `{"command":"TOKEN=abcdefghijkl run","n":1}`
	if out := Text(in); out != `{"command":"TOKEN=[redacted] run","n":1}` {
		t.Errorf("%q", out)
	}
}

// A private key is redacted inside a JSON string without swallowing the rest
// of the string, so the record stays readable and what followed the key is
// still judged.
func TestPrivateKeysStayInsideTheirString(t *testing.T) {
	for in, keep := range map[string]string{
		`{"command":"echo -----BEGIN ` + `PRIVATE KEY----- ; gh pr merge 5"}`:                                              "; gh pr merge 5",
		`{"command":"cat <<EOF\n-----BEGIN ` + `RSA PRIVATE KEY-----\nMIIEsecret+/=\n-----END RSA PRIVATE KEY-----\nEOF"}`: `\nEOF"}`,
		`{"command":"-----BEGIN ` + `RSA PRIVATE KEY-----\nMIIEsecret"}`:                                                   `"}`,
		`{"a":"-----BEGIN ` + `EC PRIVATE KEY-----\nMIIEsecret","b":"gh pr merge 5"}`:                                      `"b":"gh pr merge 5"`,
	} {
		out := Text(in)
		if !json.Valid([]byte(out)) || !strings.Contains(out, keep) || strings.Contains(out, "secret") ||
			!strings.Contains(out, "[redacted:private-key]") {
			t.Errorf("%s became %s", in, out)
		}
	}
	raw := "-----BEGIN " + "OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEsecret\n-----END OPENSSH PRIVATE KEY-----\nnext"
	if out := Text(raw); strings.Contains(out, "secret") || !strings.HasSuffix(out, "\nnext") {
		t.Errorf("a key in plain text became %q", out)
	}
}

// A key indented in YAML or a heredoc, or with spaces after its lines, is
// redacted whole.
func TestIndentedPrivateKeysAreRedactedWhole(t *testing.T) {
	for in, keep := range map[string]string{
		"key: |\n  -----BEGIN " + "RSA PRIVATE KEY-----\n  MIIEsecret1\n  abcdsecret2\n  -----END RSA PRIVATE KEY-----\nnext":     "\nnext",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nMIIEsecret1 \nabcdsecret2\t\n-----END RSA PRIVATE KEY-----\nnext":                  "\nnext",
		`{"content":"key: |\n  -----BEGIN ` + `EC PRIVATE KEY-----\n  MIIEsecret1\n  secret2\n  -----END EC PRIVATE KEY-----\n"}`: `\n"}`,
		`{"content":"  -----BEGIN ` + `EC PRIVATE KEY-----\n  MIIEsecret1"}`:                                                      `"}`,
	} {
		out := Text(in)
		if strings.Contains(out, "secret") || !strings.HasSuffix(out, keep) {
			t.Errorf("%q became %q", in, out)
		}
	}
	if out := Text(`-----BEGIN ` + `PRIVATE KEY----- gh pr merge 5`); !strings.Contains(out, "gh pr merge 5") {
		t.Errorf("words after a bare marker were taken for the key: %q", out)
	}
}
