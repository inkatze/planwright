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
// hints a long input lacks rather than scan it. Where a rule's matches take
// ordinary text too, which redaction may, shaped is the stricter test Shaped
// runs in its place, since Shaped refuses calls.
var rules = []struct {
	re     *regexp.Regexp
	with   string
	hints  []string
	shaped func(string) bool
}{
	{regexp.MustCompile(`-----BEGIN [A-Z ]*PRIVATE KEY-----(?:` + keyBody + `*?-----END [A-Z ]*PRIVATE KEY-----|` + keyBody + `*)`), "[redacted:private-key]", []string{"private key-----"}, nil},
	{regexp.MustCompile(`\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+`), "[redacted:jwt]", []string{"eyj"}, nil},
	{regexp.MustCompile(`\b(?:gh[pousr]_|github_pat_|glpat-|sk-ant-|xox[abeprs]-|xapp-|ops_)[A-Za-z0-9_-]{10,}`), "[redacted:token]", []string{"gh", "github_pat_", "glpat-", "sk-ant-", "xox", "xapp-", "ops_"}, nil},
	{regexp.MustCompile(`\bsk-[A-Za-z0-9_-]{20,}`), "[redacted:token]", []string{"sk-"}, nil},
	{regexp.MustCompile(`\b(?:AKIA|ASIA)[0-9A-Z]{16}`), "[redacted:aws-key-id]", []string{"akia", "asia"}, nil},
	{regexp.MustCompile(`\bAIza[A-Za-z0-9_-]{35}`), "[redacted:token]", []string{"aiza"}, nil},
	{regexp.MustCompile(`(?i)\b(bearer|basic|token)\s+[A-Za-z0-9._~+/=-]{20,}`), "$1 [redacted]", []string{"bearer", "basic", "token"}, schemeShaped},
	{regexp.MustCompile(`(://[^/\s:@"']*:)[^@\s/"']+@`), "$1[redacted]@", []string{"://"}, nil},
	{regexp.MustCompile(`(?i)\b([a-z0-9_]*(?:password|passwd|secret|token|api_?key|access_?key)[a-z0-9_]*)=[^\s"'\\&;$]{6,}`), "$1=[redacted]", nil, nil},
}

// header is an authorization header's scheme and value, its name bare or a
// quoted key (a JSON object, a header map) with the quotes escaped or not.
var header = regexp.MustCompile(`(?i)authorization[\\"']*\s*:\s*[\\"']*(?:bearer|basic|token)\s+[A-Za-z0-9._~+/=-]{20,}`)

// bare is a scheme's word where it opens a value, and the run on its line
// that a credential would fill: at the start of the text, after a colon or
// an equals sign (another header, an assignment, quoted or not), or ending
// an option's name (--oauth2-bearer, --auth-token). After a space or a quote
// alone the word is prose or a pattern, and what follows it an identifier or
// a path.
var bare = regexp.MustCompile(`(?i)(?:^|[:=][ \t]*\\*["']?|-)(?:bearer|basic|token)[ \t]+([A-Za-z0-9._~+/=-]{20,})`)

var hexRun = regexp.MustCompile(`^[0-9a-fA-F]{32,}$`)

// schemeShaped reports an authorization scheme's word followed by a
// credential, which the same word in prose, a path or a command line is not:
// the value follows an authorization header, or the word opens a value that
// is token-like (a long hex digest, or a run mixing upper case, lower case
// and digits).
func schemeShaped(s string) bool {
	if header.MatchString(s) {
		return true
	}
	for _, m := range bare.FindAllStringSubmatch(s, -1) {
		run := strings.TrimRight(m[1], "=")
		if hexRun.MatchString(run) || strings.ContainsAny(run, "ABCDEFGHIJKLMNOPQRSTUVWXYZ") &&
			strings.ContainsAny(run, "abcdefghijklmnopqrstuvwxyz") && strings.ContainsAny(run, "0123456789") && !wordy(run) {
			return true
		}
	}
	return false
}

// word is a word of a name: lower case, capitalised or not.
var word = regexp.MustCompile(`[A-Z]?[a-z]{2,}`)

// wordy reports a run made mostly of words, with separators between them:
// a camel-case identifier or a path, which a random credential is not.
func wordy(run string) bool {
	covered := strings.Count(run, "/") + strings.Count(run, "-") + strings.Count(run, "_")
	for _, w := range word.FindAllString(run, -1) {
		covered += len(w)
	}
	return covered*10 >= len(run)*7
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
				if r.shaped != nil && r.shaped(s) || r.shaped == nil && r.re.MatchString(s) {
					return true
				}
				break
			}
		}
	}
	return false
}
