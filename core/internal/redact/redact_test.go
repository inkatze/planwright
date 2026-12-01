package redact

import (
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

// A redaction that broke the JSON around it would make a record unreadable.
func TestTextKeepsJSONDelimiters(t *testing.T) {
	in := `{"command":"TOKEN=abcdefghijkl run","n":1}`
	if out := Text(in); out != `{"command":"TOKEN=[redacted] run","n":1}` {
		t.Errorf("%q", out)
	}
}
