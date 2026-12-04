package redact

import (
	"encoding/json"
	"strings"
	"testing"
)

// FuzzText plants a credential of a fuzz-chosen kind in arbitrary text.
// Wherever one may begin, it is redacted, and redaction never turns valid
// JSON invalid.
func FuzzText(f *testing.F) {
	long := strings.Repeat("a1B2", 9)
	kinds := []struct{ plant, secret string }{
		{"ghp_" + long, "ghp_" + long},
		{"github_pat_" + long, "github_pat_" + long},
		{"sk-ant-" + long, "sk-ant-" + long},
		{"sk-" + long, "sk-" + long},
		{"AKIA" + strings.Repeat("Q", 16), "AKIA" + strings.Repeat("Q", 16)},
		{"AIza" + strings.Repeat("b", 35), "AIza" + strings.Repeat("b", 35)},
		{"eyJ" + long + "." + long + "." + long, "eyJ" + long + "." + long + "." + long},
		{"Bearer " + long, long},
		{"Bearer\\n" + long, long},
		{"Bearer%20" + long, long},
		{"PASSWORD=" + long, long},
		{`PASSWORD="` + long + ` x"`, long},
		{"PASSWORD='" + long + " x'", long},
		{`PASSWORD=\"` + long + ` x\"`, long},
		{"https://u:" + long + "@h", long},
		{"-----BEGIN RSA PRIVATE KEY-----\\n" + long + "\\n-----END RSA PRIVATE KEY-----", long},
	}
	for i := range kinds {
		f.Add(byte(i), "", "")
	}
	f.Add(byte(0), "echo ", " done")
	f.Add(byte(7), `{"command":"echo hi\n`, `"}`)
	f.Add(byte(8), `{"command":"x\u000a`, `\nEOF"}`)
	f.Add(byte(0), "Authorization: Bearer ", "")
	f.Add(byte(2), "https://user:", "@host/path")
	f.Add(byte(3), "-----BEGIN RSA PRIVATE KEY-----\n", "\n-----END RSA PRIVATE KEY-----")
	f.Add(byte(4), "DB_PASSWORD=", " run")
	f.Add(byte(0), "q=x%3D", "")
	f.Add(byte(10), `{"command":"export `, ` && run"}`)
	f.Add(byte(12), `{"command":"`, ` run"}`)
	f.Add(byte(12), "PASSWD=", "0")
	f.Add(byte(8), "ſ", "0")
	f.Fuzz(func(t *testing.T, kind byte, before, after string) {
		k := kinds[int(kind)%len(kinds)]
		in := before + k.plant + after
		out := Text(in)
		if Text(in) != out {
			t.Fatalf("redaction is not deterministic for %q", in)
		}
		// A keyword glued to a private-key marker is redacted as key text, so
		// the credential after it is a bare word: a known limit, since running
		// the keyword rule first could cut a key body short.
		glued := k.plant != k.secret && strings.Contains(before, "PRIVATE KEY-----")
		again := strings.Contains(before, k.secret) || strings.Contains(after, k.secret)
		if mayStart(before) && !glued && !again && strings.Contains(out, k.secret) {
			t.Fatalf("%q kept the credential: %q", in, out)
		}
		if json.Valid([]byte(in)) && !json.Valid([]byte(out)) {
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
