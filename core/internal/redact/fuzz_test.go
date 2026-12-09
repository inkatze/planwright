package redact

import (
	"encoding/json"
	"strings"
	"testing"
)

// fuzzKinds are the credentials FuzzText plants: what is planted, and the
// secret that must not show.
func fuzzKinds() []fuzzKind {
	long := strings.Repeat("a1B2", 9)
	// A password may hold shell punctuation; the short run before it is
	// planted outside the secret, so a value cut at the first one leaks it.
	punct := "a1B2|a1B2<a1B2(a1B2)a1B2>a1B2"
	return []fuzzKind{
		{"github", "ghp_" + long, "ghp_" + long},
		{"github fine-grained", "github_pat_" + long, "github_pat_" + long},
		{"anthropic", "sk-ant-" + long, "sk-ant-" + long},
		{"openai", "sk-" + long, "sk-" + long},
		{"aws", "AKIA" + strings.Repeat("Q", 16), "AKIA" + strings.Repeat("Q", 16)},
		{"google", "AIza" + strings.Repeat("b", 35), "AIza" + strings.Repeat("b", 35)},
		{"jwt", "eyJ" + long + "." + long + "." + long, "eyJ" + long + "." + long + "." + long},
		{"bearer", "Bearer " + long, long},
		{"bearer escaped", "Bearer\\n" + long, long},
		{"bearer encoded", "Bearer%20%2B" + long, long},
		{"assigned", "PASSWORD=" + long, long},
		{"assigned quoted", `PASSWORD="` + long + ` x"`, long},
		{"assigned single", "PASSWORD='" + long + " x'", long},
		{"assigned escaped", `PASSWORD=\"` + long + ` x\"`, long},
		{"assigned joined", `PASSWORD=ab"` + long + ` x"`, long},
		{"assigned ansi", "PASSWORD=$'" + long + "'", long},
		{"assigned punctuated", "PASSWORD=ab(" + punct, punct},
		{"assigned command string", "bash -c 'PASSWORD=ab(" + punct + " x'", punct},
		{"url", "https://u:" + long + "@h", long},
		{"url escaped", `https:\/\/u:` + long + "@h", long},
		{"key", "-----BEGIN " + "RSA PRIVATE KEY-----\\n" + long + "\\n-----END RSA PRIVATE KEY-----", long},
		{"key cr", "-----BEGIN " + "RSA PRIVATE KEY-----\r" + long + "\r-----END RSA PRIVATE KEY-----", long},
	}
}

type fuzzKind struct{ name, plant, secret string }

// fuzzSeeds are FuzzText's seed inputs: text before and after a credential
// of a kind.
var fuzzSeeds = []struct{ kind, before, after string }{
	{"github", "echo ", " done"},
	{"bearer", `{"command":"echo hi\n`, `"}`},
	{"bearer escaped", `{"command":"x\u000a`, `\nEOF"}`},
	{"github", "Authorization: Bearer ", ""},
	{"url", "curl ", "/path"},
	{"url escaped", `{"u":"`, `\/x"}`},
	{"key", `{"content":"`, `\nnext"}`},
	{"key cr", "key: ", "\rnext"},
	{"assigned", "DB_", " run"},
	{"github", "q=x%3D", ""},
	{"assigned", `{"command":"export `, ` && run"}`},
	{"assigned single", `{"command":"`, ` run"}`},
	{"assigned joined", `{"command":"`, ` run"}`},
	{"assigned single", "PASSWD=", "0"},
	{"assigned quoted", `"PASSWD="'`, "0"},
	{"bearer escaped", "ſ", "0"},
	{"assigned joined", "cat <<EOF\nit's done\nEOF\n", " run"},
	{"assigned ansi", `{"command":"echo hi # don't\n`, ` run"}`},
	{"assigned ansi", `{"command":"echo $'it\\'s' `, ` run"}`},
	{"assigned joined", `echo "$(echo "it's")" `, " run"},
	{"assigned joined", "echo \"line one\nline two\" ", " run"},
	{"assigned joined", "echo '", `'z run`},
	{"assigned", `bash -c "`, ` gh pr view 5"`},
	{"assigned joined", `{"c":"echo \"`, `\""}`},
}

// FuzzText plants a credential of a fuzz-chosen kind in arbitrary text.
// Wherever one may begin, it is redacted, and redaction never turns valid
// JSON invalid.
func FuzzText(f *testing.F) {
	kinds := fuzzKinds()
	kind := func(name string) byte {
		for i, k := range kinds {
			if k.name == name {
				return byte(i)
			}
		}
		f.Fatalf("no credential kind %q", name)
		return 0
	}
	for i := range kinds {
		f.Add(byte(i), "", "")
	}
	for _, sd := range fuzzSeeds {
		f.Add(kind(sd.kind), sd.before, sd.after)
	}
	f.Fuzz(func(t *testing.T, which byte, before, after string) {
		k := kinds[int(which)%len(kinds)]
		in := before + k.plant + after
		out := Text(in)
		if Text(in) != out {
			t.Fatalf("redaction is not deterministic for %q", in)
		}
		// A keyword glued to a private-key marker is redacted as key text, so
		// the credential after it is a bare word: a known limit, since running
		// the keyword rule first could cut a key body short.
		// Likewise a key marker glued to a dash run before it shares those
		// dashes with the earlier match, which takes the marker's BEGIN.
		glued := k.plant != k.secret && strings.Contains(before, "PRIVATE KEY-----") ||
			strings.HasPrefix(k.plant, "-----BEGIN") && strings.HasSuffix(before, "-")
		again := strings.Contains(before, k.secret) || strings.Contains(after, k.secret)
		// An assigned credential is checked where the text around it leaves its
		// value one reading, by plainAround's model rather than the readers it
		// would check; the redaction's own tests cover quoted and nested text.
		assigned := strings.HasPrefix(k.name, "assigned")
		unmodelled := assigned && !(plainAround(before) && plainAround(after))
		// The name, URL and key rules need no boundary before their token.
		bounded := !assigned && !strings.HasPrefix(k.name, "url") && !strings.HasPrefix(k.name, "key")
		isJSON := json.Valid([]byte(in))
		if (!bounded || mayStart(before)) && !glued && !again && !unmodelled && strings.Contains(out, k.secret) {
			t.Fatalf("%q kept the credential: %q", in, out)
		}
		if isJSON && !json.Valid([]byte(out)) {
			t.Fatalf("%q is JSON and became %q", in, out)
		}
		for _, s := range []string{before, after} {
			if json.Valid([]byte(s)) && !json.Valid([]byte(Text(s))) {
				t.Fatalf("%q is JSON and became %q", s, Text(s))
			}
		}
	})
}

// mayStart reports whether a token right after before stands apart from
// it, as the rules read it: at the start, after a non-word byte, a JSON
// escape or a URL-encoded byte.
func mayStart(before string) bool {
	if before == "" {
		return true
	}
	c := before[len(before)-1]
	word := c == '_' || c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
	if !word {
		return true
	}
	n := len(before)
	if n >= 3 && before[n-3] == '%' && isHex(before[n-2:]) {
		return true
	}
	if n >= 2 && before[n-2] == '\\' && strings.IndexByte("nrtfb", c) >= 0 {
		return true
	}
	return n >= 6 && before[n-6] == '\\' && before[n-5] == 'u' && isHex(before[n-4:])
}

func isHex(s string) bool {
	for i := range len(s) {
		c := s[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') && (c < 'A' || c > 'F') {
			return false
		}
	}
	return true
}

// plainAround reports whether text beside an assigned credential leaves
// the credential's value one reading in any shell or format: no quote,
// backtick, `$` or backslash, which open, join or escape a word, no line
// break, no ſ, which a case-blind match reads as s, and no word any
// credential name is spelled with, so no other name's value can take it. It
// shares nothing with the code it checks.
func plainAround(s string) bool {
	if strings.ContainsAny(s, "\"'`$\\\r\n\u017f") {
		return false
	}
	lower := strings.ToLower(s)
	for _, w := range []string{"pass", "secret", "token", "api", "access", "key"} {
		if strings.Contains(lower, w) {
			return false
		}
	}
	return true
}

// A quoted credential after an earlier name, its value quoted or not, is
// still redacted.
func TestACredentialAfterAnEarlierNameIsRedacted(t *testing.T) {
	const secret = "a1B2a1B2a1B2a1B2a1B2"
	for _, before := range []string{
		`PASSWD=x"'`, `PASSWD=ab"c'`, `echo PASSWD="'`, `bash -c "PASSWD=ab" `,
		`"PASSWD=ab"sh -c "x`, `"PASSWD=a b"'`, `bash -c "PASSWD=x "'`,
		`"PASSWD= "'`, `"PASSWD=$(x) "'`, ``,
	} {
		in := before + `PASSWORD="` + secret + ` x"`
		if strings.Contains(Text(in), secret) {
			t.Errorf("%q kept the credential", in)
		}
	}
}
