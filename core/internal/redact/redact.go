// Package redact removes credentials from text before it is stored.
package redact

import "regexp"

// keyBody is what a PEM or OpenSSH key holds between its markers: base64,
// header lines, and newlines raw or JSON-escaped with any indentation or
// trailing spaces around them. Spaces count only beside a newline, so a key
// with no END marker ends where these stop and a quote or a shell word on
// its marker's line survives.
const keyBody = `(?:[A-Za-z0-9+/=:,.-]|(?:(?:[ \t]|\\t)*(?:\r?\n|(?:\\r)?\\n|\\r))+(?:[ \t]|\\t)*|: )`

// start is where a credential may begin: the start of the text, a character
// that is not part of a word, or a JSON string escape. A word boundary alone
// misses the escapes, since `\n` before a token ends in a letter. It is
// captured, and the replacement keeps it.
const start = `(^|[^A-Za-z0-9_]|\\[nrtfb]|\\u[0-9A-Fa-f]{4})`

var rules = []struct {
	re   *regexp.Regexp
	with string
}{
	{regexp.MustCompile(`-----BEGIN [A-Z ]*PRIVATE KEY-----(?:` + keyBody + `*?-----END [A-Z ]*PRIVATE KEY-----|` + keyBody + `*)`), "[redacted:private-key]"},
	{regexp.MustCompile(start + `eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+`), "${1}[redacted:jwt]"},
	{regexp.MustCompile(start + `(?:gh[pousr]_|github_pat_|glpat-|sk-ant-|xox[abeprs]-|xapp-|ops_)[A-Za-z0-9_-]{10,}`), "${1}[redacted:token]"},
	{regexp.MustCompile(start + `sk-[A-Za-z0-9_-]{20,}`), "${1}[redacted:token]"},
	{regexp.MustCompile(start + `(?:AKIA|ASIA)[0-9A-Z]{16}`), "${1}[redacted:aws-key-id]"},
	{regexp.MustCompile(start + `AIza[A-Za-z0-9_-]{35}`), "${1}[redacted:token]"},
	{regexp.MustCompile(`(?i)` + start + `(bearer|basic|token)\s+[A-Za-z0-9._~+/=-]{20,}`), "${1}${2} [redacted]"},
	{regexp.MustCompile(`(://[^/\s:@"']*:)[^@\s/"']+@`), "$1[redacted]@"},
	{regexp.MustCompile(`(?i)\b([a-z0-9_]*(?:password|passwd|secret|token|api_?key|access_?key)[a-z0-9_]*)=[^\s"'\\&;$]{6,}`), "$1=[redacted]"},
}

// Text returns s with every credential it recognises replaced.
func Text(s string) string {
	for _, r := range rules {
		s = r.re.ReplaceAllString(s, r.with)
	}
	return s
}
