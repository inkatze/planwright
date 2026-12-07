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

// A value is shaped like a credential by its own form; a name such as
// PASSWORD= alone is ordinary text's too. A flag one rule sets reaches no
// other.
func TestShapedReadsTheValueNotItsName(t *testing.T) {
	long := strings.Repeat("a1B2", 10)
	for _, s := range []string{
		"x ghp_" + long, "github_pat_" + long, "glpat-" + long, "xoxb-" + long, "ops_" + long, "sk-ant-" + long, "sk-" + long, "AIza" + strings.Repeat("b", 35), "AKIA" + strings.Repeat("A", 16), "eyJ" + long + "." + long + "." + long,
		"Authorization: Bearer " + long, "authorization: BEARER " + long, "https://user:pw@host/path",
		"-----BEGIN " + "RSA PRIVATE KEY-----\nabc",
	} {
		if !Shaped(s) {
			t.Errorf("not shaped: %q", s)
		}
	}
	for _, s := range []string{"DB_PASSWORD=correcthorse run", "akia" + strings.Repeat("a", 16), "ls -la", "see https://host/path"} {
		if Shaped(s) {
			t.Errorf("shaped: %q", s)
		}
	}
}

// An authorization scheme's word followed by ordinary text is prose, a path
// or a command, not a credential: only a header or a token-like value is.
func TestShapedPassesTheWordTokenInOrdinaryText(t *testing.T) {
	for _, s := range []string{
		"grep -rn token core/internal/floor/shell.go",
		"git commit -m 'fix token validation-in-the-middleware'",
		"Pass the token through the request-handling-middleware before replying.",
		"the basic configuration-of-the-floor-in-one-place",
		"Bearer authentication-is-described-here-at-length",
		"grep token specs/core-rewrite/task-1.4",
		"token core/internal/floor/task1/shell.go",
	} {
		if Shaped(s) {
			t.Errorf("shaped: %q", s)
		}
	}
	for _, s := range []string{
		"curl -H 'Authorization: Bearer abcdefghijklmnopqrstuvwxyz'",
		"Proxy-Authorization: Basic dXNlcm5hbWU6cGFzc3dvcmQ=",
		"Authorization: token core/internal/floor/shell.go/x",
		"token 0123456789abcdef0123456789abcdef01234567",
		"Bearer AbC123dEf456GhI789jKl0",
		"basic dXNlcm5hbWU6cGFzc3dvcmQ=",
	} {
		if !Shaped(s) {
			t.Errorf("not shaped: %q", s)
		}
	}
}

// A scheme's word counts only where it opens a value: an identifier or a
// path after the word in a command or a message is ordinary work.
func TestShapedPassesAnIdentifierAfterASchemeWord(t *testing.T) {
	for _, s := range []string{
		"grep -rn token validateTokenWithOAuth2Provider",
		"grep -rn token src/Components/Button2/index.tsx",
		"git commit -m 'basic ConfigurationHandlerV2Implementation'",
		"auth: basic\nConfigurationHandlerV2Implementation: on",
	} {
		if Shaped(s) {
			t.Errorf("shaped: %q", s)
		}
	}
	for _, s := range []string{
		"curl --oauth2-bearer AbC123dEf456GhI789jKl0 https://host/x",
		"tool --auth-token AbC123dEf456GhI789jKl0",
		"X-Api-Auth: Bearer AbC123dEf456GhI789jKl0",
		`{"auth":"Bearer AbC123dEf456GhI789jKl0"}`,
		"AUTH='basic dXNlcm5hbWU6cGFzc3dvcmQ='",
	} {
		if !Shaped(s) {
			t.Errorf("not shaped: %q", s)
		}
	}
}

// A header is one whether its name is bare or a quoted key, as JSON and a
// header map write it, with the quotes escaped or not.
func TestShapedReadsAQuotedHeaderName(t *testing.T) {
	for _, s := range []string{
		`{"Authorization":"Bearer abcdefghijklmnopqrstuvwxyz"}`,
		`{"Authorization": "Bearer 123e4567-e89b-12d3-a456-426614174000"}`,
		`{\"Authorization\":\"Bearer abcdefghijklmnopqrstuvwxyz\"}`,
		`'authorization' : 'token abcdefghijklmnopqrstuvwxyz'`,
	} {
		if !Shaped(s) {
			t.Errorf("not shaped: %q", s)
		}
	}
	for _, s := range []string{
		`{"Authorization":"Bearer"}`,
		`the "authorization": "bearer" scheme is described-at-length-elsewhere`,
	} {
		if Shaped(s) {
			t.Errorf("shaped: %q", s)
		}
	}
}
