// Package redact removes credentials from text before it is stored.
package redact

import (
	"encoding/json"
	"regexp"
	"strings"
)

// keyBody is what a PEM or OpenSSH key holds between its markers: base64,
// header lines, and newlines raw or JSON-escaped with any indentation or
// trailing spaces around them. Spaces count only beside a newline, so a key
// with no END marker ends where these stop and a quote or a shell word on
// its marker's line survives.
const keyBody = `(?:[A-Za-z0-9+/=:,.-]|(?:(?:[ \t]|\\t)*(?:\r?\n|(?:\\r)?\\n|\\r|(?:\\u000[dD])?\\u000[aA]|\\u000[dD]))+(?:[ \t]|\\t)*|: )`

// start is where a credential may begin: the start of the text, a character
// that is not part of a word, a JSON string escape, or a URL-encoded byte. A
// word boundary alone misses the escapes, since `\n` before a token ends in a
// letter. It is captured, and the replacement keeps it.
const start = `(^|[^A-Za-z0-9_]|\\[nrtfb]|\\u[0-9A-Fa-f]{4}|%[0-9A-Fa-f]{2})`

// A rule's hints are literals one of which every match holds, so text
// holding none skips the expression; fold hints are matched in lower case.
type rule struct {
	re   *regexp.Regexp
	with string
	hint []string
	fold bool
}

var rules = []rule{
	{regexp.MustCompile(`-----BEGIN [A-Z ]*PRIVATE KEY-----(?:` + keyBody + `*?-----END [A-Z ]*PRIVATE KEY-----|` + keyBody + `*)`), "[redacted:private-key]", []string{"PRIVATE KEY-----"}, false},
	{regexp.MustCompile(start + `eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+`), "${1}[redacted:jwt]", []string{"eyJ"}, false},
	{regexp.MustCompile(start + `(?:gh[pousr]_|github_pat_|glpat-|sk-ant-|xox[abeprs]-|xapp-|ops_)[A-Za-z0-9_-]{10,}`), "${1}[redacted:token]", []string{"gh", "github_pat_", "glpat-", "sk-ant-", "xox", "xapp-", "ops_"}, false},
	{regexp.MustCompile(start + `sk-[A-Za-z0-9_-]{20,}`), "${1}[redacted:token]", []string{"sk-"}, false},
	{regexp.MustCompile(start + `(?:AKIA|ASIA)[0-9A-Z]{16}`), "${1}[redacted:aws-key-id]", []string{"AKIA", "ASIA"}, false},
	{regexp.MustCompile(start + `AIza[A-Za-z0-9_-]{35}`), "${1}[redacted:token]", []string{"AIza"}, false},
	{regexp.MustCompile(start + `((?i:bearer|basic|token))(?:\s|\\[nrt]|%20)+(?:[A-Za-z0-9._~+/=-]|\\/){20,}`), "${1}${2} [redacted]", []string{"bearer", "basic", "token"}, true},
	{regexp.MustCompile(`(://[^/\s:@"']*:)[^@\s/"']+@`), "$1[redacted]@", []string{"://"}, false},
}

// nameEnd finds a credential-named variable from its keyword through its
// `=`, the value starting right after it. Searching for the keyword rather
// than the whole word keeps one pass over the text.
var nameEnd = regexp.MustCompile(`(?i)(?:password|passwd|secret|token|api_?key|access_?key)[a-z0-9_]*=`)

var nameHints = []string{"password", "passwd", "secret", "token", "api", "access"}

// unquoted is a plain character of an unquoted shell value. The value stops
// at shell syntax and never starts at `$`: redacting half a substitution or
// pipeline would leave the floor a command it cannot read.
const unquoted = "[^\\s\"'\\\\&;|()<>`$]"

// The value shapes, tried in order right after a name's `=`, each capturing
// the opening quote and the value. In JSON the shell text is escaped, so a
// shell escape is a JSON pair (`\\ ` is an escaped space) and a raw `"` only
// closes the string; every shape takes a JSON pair whole, so JSON stays
// valid. Plain text is read as the shell reads it.
var (
	escapedQuote = regexp.MustCompile(`^(\\")((?:\\\\\\\\|\\\\\\"|[^"\\]|\\[^"]){6,})`)
	inJSON       = []*regexp.Regexp{
		escapedQuote,
		regexp.MustCompile(`^(')((?:[^'"\\]|\\.){6,})`),
		regexp.MustCompile(`^()((?:` + unquoted + `|` + jsonShellPair + `)(?:` + unquoted + `|\$|` + jsonShellPair + `){5,})`),
	}
	inText = []*regexp.Regexp{
		escapedQuote,
		regexp.MustCompile(`^(')([^']{6,})`),
		regexp.MustCompile(`^(")((?:[^"\\]|\\.){6,})`),
		regexp.MustCompile(`^()((?:` + unquoted + `|\\.)(?:` + unquoted + `|\$|\\.){5,})`),
	}
)

// jsonShellPair is a shell escape as JSON writes it (`\\`, `\"` or `\` before
// another character), or JSON's escaped slash.
const jsonShellPair = `\\\\\\\\|\\\\\\"|\\\\[^\\"]|\\/`

// variable is a value that names a shell variable rather than holding one.
var variable = regexp.MustCompile(`^\$(?:[A-Za-z_][A-Za-z0-9_]*|\{[A-Za-z_][A-Za-z0-9_]*\})$`)

// Text returns s with every credential it recognises replaced.
func Text(s string) string {
	for _, r := range rules {
		if mayHold(s, r.hint, r.fold) {
			s = r.re.ReplaceAllString(s, r.with)
		}
	}
	if !strings.Contains(s, "=") || !mayHold(s, nameHints, true) {
		return s
	}
	shapes := inText
	if json.Valid([]byte(s)) {
		shapes = inJSON
	}
	// Shape by shape, so a quoted value is taken before a bare one, which
	// would otherwise run into the quoted value's name.
	for _, re := range shapes {
		s = assign(s, re)
	}
	return s
}

// assign redacts each value in s that follows a credential name in shape.
func assign(s string, shape *regexp.Regexp) string {
	var b strings.Builder
	done := 0
	for _, m := range nameEnd.FindAllStringIndex(s, -1) {
		at := m[1]
		if m[0] < done {
			continue
		}
		g := shape.FindStringSubmatchIndex(s[at:])
		if g == nil {
			continue
		}
		quote, value := s[at+g[2]:at+g[3]], s[at+g[4]:at+g[5]]
		if quote != "'" && variable.MatchString(value) {
			continue
		}
		b.WriteString(s[done:at])
		b.WriteString(quote + "[redacted]")
		done = at + g[1]
	}
	if done == 0 {
		return s
	}
	b.WriteString(s[done:])
	return b.String()
}

// mayHold reports whether s holds one of hints. Folded, it also passes text
// holding the two non-ASCII letters (U+017F, U+212A) that (?i) matches as s
// and k, which lower-casing leaves apart.
func mayHold(s string, hints []string, fold bool) bool {
	if fold {
		if strings.ContainsAny(s, "ſK") {
			return true
		}
		s = strings.ToLower(s)
	}
	for _, h := range hints {
		if strings.Contains(s, h) {
			return true
		}
	}
	return false
}
