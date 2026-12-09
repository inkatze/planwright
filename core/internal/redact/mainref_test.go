package redact

import "regexp"

// mainText is main's redaction as it stood when this branch was cut from
// it, frozen: TestNothingMainRedactedShows holds Text to never show a byte
// this redacts. Only its names differ from main's.
func mainText(s string) string {
	for _, r := range mainRules {
		s = r.re.ReplaceAllString(s, r.with)
	}
	return s
}

const mainKeyBody = `(?:[A-Za-z0-9+/=:,.-]|(?:(?:[ \t]|\\t)*(?:\r?\n|(?:\\r)?\\n|\\r))+(?:[ \t]|\\t)*|: )`

var mainRules = []struct {
	re   *regexp.Regexp
	with string
}{
	{regexp.MustCompile(`-----BEGIN [A-Z ]*` + `PRIVATE KEY-----(?:` + mainKeyBody + `*?-----END [A-Z ]*PRIVATE KEY-----|` + mainKeyBody + `*)`), "[redacted:private-key]"},
	{regexp.MustCompile(`\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+`), "[redacted:jwt]"},
	{regexp.MustCompile(`\b(?:gh[pousr]_|github_pat_|glpat-|sk-ant-|xox[abeprs]-|xapp-|ops_)[A-Za-z0-9_-]{10,}`), "[redacted:token]"},
	{regexp.MustCompile(`\bsk-[A-Za-z0-9_-]{20,}`), "[redacted:token]"},
	{regexp.MustCompile(`\b(?:AKIA|ASIA)[0-9A-Z]{16}`), "[redacted:aws-key-id]"},
	{regexp.MustCompile(`\bAIza[A-Za-z0-9_-]{35}`), "[redacted:token]"},
	{regexp.MustCompile(`(?i)\b(bearer|basic|token)\s+[A-Za-z0-9._~+/=-]{20,}`), "$1 [redacted]"},
	{regexp.MustCompile(`(://[^/\s:@"']*:)[^@\s/"']+@`), "$1[redacted]@"},
	{regexp.MustCompile(`(?i)\b([a-z0-9_]*(?:password|passwd|secret|token|api_?key|access_?key)[a-z0-9_]*)=[^\s"'\\&;$]{6,}`), "$1=[redacted]"},
}
