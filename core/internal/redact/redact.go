// Package redact removes credentials from text before it is stored.
package redact

import (
	"regexp"
	"strings"
)

// keyBody is what a PEM or OpenSSH key holds between its markers: base64,
// header lines, and newlines raw or JSON-escaped with any indentation or
// trailing spaces around them. Spaces count only beside a newline, so a key
// with no END marker ends where these stop and a quote or a shell word on
// its marker's line survives.
const keyBody = `(?:[A-Za-z0-9+/=:,.-]|(?:(?:[ \t]|\\t)*(?:\r?\n|(?:\\r)?\\n|\\r))+(?:[ \t]|\\t)*|: )`

// shaped rules recognise a credential by its own shape; the others by the name
// it is given, which ordinary text shares. hints are the lowercase literals one
// of which every match of a shaped rule holds, so Shaped skips a rule whose
// hints a long input lacks rather than scan it.
var rules = []struct {
	re    *regexp.Regexp
	with  string
	hints []string
}{
	{regexp.MustCompile(`-----BEGIN [A-Z ]*PRIVATE KEY-----(?:` + keyBody + `*?-----END [A-Z ]*PRIVATE KEY-----|` + keyBody + `*)`), "[redacted:private-key]", []string{"private key-----"}},
	{regexp.MustCompile(`\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+`), "[redacted:jwt]", []string{"eyj"}},
	{regexp.MustCompile(`\b(?:gh[pousr]_|github_pat_|glpat-|sk-ant-|xox[abeprs]-|xapp-|ops_)[A-Za-z0-9_-]{10,}`), "[redacted:token]", []string{"gh", "github_pat_", "glpat-", "sk-ant-", "xox", "xapp-", "ops_"}},
	{regexp.MustCompile(`\bsk-[A-Za-z0-9_-]{20,}`), "[redacted:token]", []string{"sk-"}},
	{regexp.MustCompile(`\b(?:AKIA|ASIA)[0-9A-Z]{16}`), "[redacted:aws-key-id]", []string{"akia", "asia"}},
	{regexp.MustCompile(`\bAIza[A-Za-z0-9_-]{35}`), "[redacted:token]", []string{"aiza"}},
	{regexp.MustCompile(`(?i)\b(bearer|basic|token)\s+[A-Za-z0-9._~+/=-]{20,}`), "$1 [redacted]", []string{"bearer", "basic", "token"}},
	{regexp.MustCompile(`(://[^/\s:@"']*:)[^@\s/"']+@`), "$1[redacted]@", []string{"://"}},
	{regexp.MustCompile(`(?i)\b([a-z0-9_]*(?:password|passwd|secret|token|api_?key|access_?key)[a-z0-9_]*)=[^\s"'\\&;$]{6,}`), "$1=[redacted]", nil},
}

// Text returns s with every credential it recognises replaced.
func Text(s string) string {
	for _, r := range rules {
		s = r.re.ReplaceAllString(s, r.with)
	}
	return s
}

// Shaped reports whether s holds a value shaped like a credential: a token's
// own prefix or form, a private key, an authorization header's value, or a
// password in a URL.
func Shaped(s string) bool {
	lower := strings.ToLower(s)
	for _, r := range rules {
		for _, h := range r.hints {
			if strings.Contains(lower, h) {
				if r.re.MatchString(s) {
					return true
				}
				break
			}
		}
	}
	return false
}
