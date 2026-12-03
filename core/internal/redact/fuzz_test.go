package redact

import (
	"encoding/json"
	"strings"
	"testing"
)

// FuzzText plants a token in arbitrary text. Wherever a token may begin, it
// is redacted, and redaction never turns valid JSON invalid.
func FuzzText(f *testing.F) {
	f.Add("", "")
	f.Add("echo ", " done")
	f.Add(`{"command":"echo hi\n`, `"}`)
	f.Add(`{"command":"x\u000a`, `\nEOF"}`)
	f.Add("Authorization: Bearer ", "")
	f.Add("https://user:", "@host/path")
	f.Add("-----BEGIN RSA PRIVATE KEY-----\n", "\n-----END RSA PRIVATE KEY-----")
	f.Add("DB_PASSWORD=", " run")
	token := "ghp_" + strings.Repeat("a1B2", 9)
	f.Fuzz(func(t *testing.T, before, after string) {
		in := before + token + after
		out := Text(in)
		if Text(in) != out {
			t.Fatalf("redaction is not deterministic for %q", in)
		}
		if mayStart(before) && strings.Contains(out, token) {
			t.Fatalf("%q kept the token: %q", in, out)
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
// it, as the rules read it: at the start, after a non-word byte, or after a
// JSON escape.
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
