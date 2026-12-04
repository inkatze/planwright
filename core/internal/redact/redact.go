// Package redact removes credentials from text before it is stored.
package redact

import (
	"encoding/json"
	"regexp"
	"strings"
)

// keyBody is what a PEM or OpenSSH key holds between its markers: base64,
// header lines, and newlines raw or JSON-escaped, at any depth of escaping,
// with any indentation or trailing spaces around them. Spaces count only
// beside a newline, so a key with no END marker ends where these stop and a
// quote or a shell word on its marker's line survives. A dash run counts only
// short of five, so a key cut off before its END marker stops at the next
// key's marker rather than hiding it.
const keyBody = `(?:[A-Za-z0-9+/=:,.]|-{1,4}[A-Za-z0-9+/=:,.]|\\+/|(?:(?:[ \t]|\\+t)*(?:\r\n?|\n|(?:\\+r)?\\+n|\\+r|(?:\\+u000[dD])?\\+u000[aA]|\\+u000[dD]))+(?:[ \t]|\\+t)*|: )`

// start is where a credential may begin: the start of the text, a character
// that is not part of a word, a JSON string escape, or a URL-encoded byte. A
// word boundary alone misses the escapes, since `\n` before a token ends in a
// letter. It is captured, and the replacement keeps it.
const start = `(^|[^A-Za-z0-9_]|\\[nrtfb]|\\u[0-9A-Fa-f]{4}|%[0-9A-Fa-f]{2})`

// rule is one credential pattern and what replaces it. Every match holds one
// of its hints, so text holding none skips the expression: a hint must stay a
// literal its expression requires, and a folded rule's hints are lower case.
type rule struct {
	re    *regexp.Regexp
	with  string
	hints []string
	fold  bool
}

var rules = []rule{
	{
		re:    regexp.MustCompile(`-----BEGIN [A-Z ]*PRIVATE KEY-----(?:` + keyBody + `*?-----END [A-Z ]*PRIVATE KEY-----|` + keyBody + `*)`),
		with:  "[redacted:private-key]",
		hints: []string{"PRIVATE KEY-----"},
	},
	{
		re:    regexp.MustCompile(start + `eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+`),
		with:  "${1}[redacted:jwt]",
		hints: []string{"eyJ"},
	},
	{
		re:    regexp.MustCompile(start + `(?:gh[pousr]_|github_pat_|glpat-|sk-ant-|xox[abeprs]-|xapp-|ops_)[A-Za-z0-9_-]{10,}`),
		with:  "${1}[redacted:token]",
		hints: []string{"ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "glpat-", "sk-ant-", "xox", "xapp-", "ops_"},
	},
	{
		re:    regexp.MustCompile(start + `sk-[A-Za-z0-9_-]{20,}`),
		with:  "${1}[redacted:token]",
		hints: []string{"sk-"},
	},
	{
		re:    regexp.MustCompile(start + `(?:AKIA|ASIA)[0-9A-Z]{16}`),
		with:  "${1}[redacted:aws-key-id]",
		hints: []string{"AKIA", "ASIA"},
	},
	{
		re:    regexp.MustCompile(start + `AIza[A-Za-z0-9_-]{35}`),
		with:  "${1}[redacted:token]",
		hints: []string{"AIza"},
	},
	{
		re:    regexp.MustCompile(start + `((?i:bearer|basic|token))(?:\s|\\[nrt]|%20)+(?:[A-Za-z0-9._~+/=-]|\\/|%[0-9A-Fa-f]{2}){20,}`),
		with:  "${1}${2} [redacted]",
		hints: []string{"bearer", "basic", "token"},
		fold:  true,
	},
	{
		re:    regexp.MustCompile(`(:(?://|\\/\\/)[^/\s:@"']*:)[^@\s/"']+@`),
		with:  "$1[redacted]@",
		hints: []string{"://", `:\/\/`},
	},
}

// nameEnd finds a credential-named variable from its keyword through its
// `=`, the value starting right after it. Searching for the keyword rather
// than the whole word keeps one pass over the text.
var nameEnd = regexp.MustCompile(`(?i)(?:password|passwd|secret|token|api_?key|access_?key)[a-z0-9_]*=`)

// nameHints holds a literal from each of nameEnd's keywords: a keyword added
// there needs its hint here, or text naming only it is never read.
var nameHints = []string{"password", "passwd", "secret", "token", "api", "access"}

// unquoted is a plain character of an unquoted shell value. The value stops
// at shell syntax and never starts at `$`, and a `$` inside it is taken only
// with the character after it, never before a `(`: redacting half a
// substitution or pipeline would leave the floor a command it cannot read.
const (
	unquoted = "[^\\s\"'\\\\&;|()<>`$]"
	dollar   = `\$(?:` + unquoted + `|\$)`
)

// jsonShellPair is a shell escape as JSON writes it (`\\`, `\"` or `\` before
// another character), or JSON's escaped slash.
const jsonShellPair = `\\\\\\\\|\\\\\\"|\\\\[^\\"]|\\/`

// nonASCII is a JSON escape of a character past ASCII, which a shell word
// holds like any other letter.
const nonASCII = `\\u(?:00[89A-Fa-f][0-9A-Fa-f]|0[1-9A-Fa-f][0-9A-Fa-f]{2}|[1-9A-Fa-f][0-9A-Fa-f]{3})`

// The quoted parts of a shell word: single, double, and the double quotes
// JSON escapes, which pass a shell escape (`\"`, `\\`) through whole. In plain
// text a joined word's quoted part ends at its line, since text that is not
// valid JSON may still hold JSON records, one to a line.
const (
	inSingle     = `'[^']*'`
	inDouble     = `"(?:[^"\\]|\\.)*"`
	lineSingle   = `'[^'\n]*'`
	lineDouble   = `"(?:[^"\\\n]|\\.)*"`
	escapedBody  = `(?:\\\\\\\\|\\\\\\"|[^"\\]|\\[^"])`
	jsonSingle   = `'(?:[^'"\\]|\\.)*'`
	jsonDouble   = `\\"` + escapedBody + `*\\"`
	ansiText     = `\$'(?:[^'\\\n]|\\.)*'`
	ansiJSON     = `\$'(?:[^'"\\]|\\.)*'`
	jsonBareChar = unquoted + `|` + jsonShellPair + `|` + nonASCII
)

// shape is how a value may follow a credential's `=`, capturing the opening
// quote the redaction keeps and the value it replaces. A whole shape is a
// word joining quoted and unquoted parts, which is redacted whole; inJSON
// says its text is a JSON string's escaped content.
type shape struct {
	re     *regexp.Regexp
	whole  bool
	inJSON bool
}

// The value shapes, tried in order right after a name's `=`. In JSON the shell
// text is escaped, so a shell escape is a JSON pair (`\\ ` is an escaped
// space) and a raw `"` only closes the string; every shape takes a JSON pair
// whole, so JSON stays valid. Plain text is read as the shell reads it.
var (
	escapedQuote = regexp.MustCompile(`^(\\")(` + escapedBody + `{6,})`)
	inJSON       = []shape{
		{re: regexp.MustCompile(`^()((?:` + ansiJSON + `|` + jsonDouble + `|` + jsonSingle + `|` + dollar + `|` + jsonBareChar + `)+)`), whole: true, inJSON: true},
		{re: escapedQuote},
		{re: regexp.MustCompile(`^(')((?:[^'"\\]|\\.){6,})`)},
		{re: regexp.MustCompile(`^()((?:` + jsonBareChar + `)(?:` + jsonBareChar + `|` + dollar + `){5,})`)},
	}
	inText = []shape{
		{re: regexp.MustCompile(`^()((?:` + ansiText + `|` + lineDouble + `|` + lineSingle + `|` + dollar + `|\\.|` + unquoted + `)+)`), whole: true},
		{re: escapedQuote},
		{re: regexp.MustCompile(`^(')([^']{6,})`)},
		{re: regexp.MustCompile(`^(")((?:[^"\\]|\\.){6,})`)},
		{re: regexp.MustCompile(`^()((?:` + unquoted + `|\\.)(?:` + unquoted + `|` + dollar + `|\\.){5,})`)},
	}
	onePart = regexp.MustCompile(`^(?:` + inSingle + `|` + inDouble + `|` + jsonSingle + `|` + jsonDouble + `)$`)
)

// variable is a value that names a shell variable rather than holding one,
// and variables a word that only joins such names.
var (
	variable  = regexp.MustCompile(`^\$(?:[A-Za-z_][A-Za-z0-9_]*|\{[A-Za-z_][A-Za-z0-9_]*\})$`)
	variables = regexp.MustCompile(`^(?:\$(?:[A-Za-z_][A-Za-z0-9_]*|\{[A-Za-z_][A-Za-z0-9_]*\}))+$`)
)

// Text returns s with every credential it recognises replaced.
func Text(s string) string {
	for _, r := range rules {
		if mayHold(s, r.hints, r.fold) {
			s = r.re.ReplaceAllString(s, r.with)
		}
	}
	if !strings.Contains(s, "=") || !mayHold(s, nameHints, true) {
		return s
	}
	names := nameEnd.FindAllStringIndex(s, -1)
	if names == nil {
		return s
	}
	shapes := inText
	if json.Valid([]byte(s)) {
		shapes = inJSON
	}
	// Shape by shape, so a quoted value is taken before a bare one, which
	// would otherwise run into the quoted value's name. The names are found
	// again only when a shape changed the text.
	for _, sh := range shapes {
		if t, changed := assign(s, names, sh); changed {
			s, names = t, nameEnd.FindAllStringIndex(t, -1)
		}
	}
	return s
}

// assign redacts each value in s that follows one of the credential names
// found at names in shape, reporting whether it redacted any.
func assign(s string, names [][]int, sh shape) (string, bool) {
	var b strings.Builder
	var quoted []quoteState
	if sh.whole {
		quoted = openQuotes(s, names, sh.inJSON)
	}
	done, skip := 0, 0
	for i, m := range names {
		at := m[1]
		if m[0] < done || m[0] < skip {
			continue
		}
		g := sh.re.FindStringSubmatchIndex(s[at:])
		if g == nil {
			continue
		}
		quote, value := s[at+g[2]:at+g[3]], s[at+g[4]:at+g[5]]
		// A name inside a quoted string, as a JSON record's member is, is left
		// to the other shapes. They take only the leading plain run of its
		// value, so a space or quote inside the string, and text the shell
		// glues on after its close, stay unredacted. A word holding no quote
		// that would close it was misread, so it stays joined.
		if sh.whole && (!joined(value, sh.inJSON) || closes(value, quoted[i], sh.inJSON)) {
			// A word left to the other shapes is left whole: a name inside it
			// would only scan the rest of it again.
			skip = at + g[1]
			continue
		}
		if !sh.whole && quote != "'" && variable.MatchString(value) {
			continue
		}
		b.WriteString(s[done:at])
		b.WriteString(quote + "[redacted]")
		done = at + g[1]
	}
	if done == 0 {
		return s, false
	}
	b.WriteString(s[done:])
	return b.String(), true
}

// quoteState is the shell's reading of the quotes it has seen. A `$'...'`
// string is single-quoted but reads a backslash as an escape; `$$` is a
// parameter, so a quote after it opens a plain string.
type quoteState struct{ single, double, escaped, ansi, dollar bool }

func (q *quoteState) read(c byte) {
	dollar := q.dollar
	q.dollar = false
	switch {
	case q.escaped:
		q.escaped = false
	case c == '\\' && (!q.single || q.ansi):
		q.escaped = true
	case c == '\'' && !q.double:
		q.single = !q.single
		q.ansi = q.single && dollar
	case c == '"' && !q.single:
		q.double = !q.double
	case c == '$' && !q.single && !q.double:
		q.dollar = !dollar
	}
}

func (q *quoteState) open() byte {
	switch {
	case q.single:
		return '\''
	case q.double:
		return '"'
	}
	return 0
}

// openQuotes reports, for each of names in order, the shell quote it sits
// inside, none when its open is 0. The text is read two ways at once, carrying a quote
// across lines as the shell does and afresh at each line as prose with a
// stray apostrophe needs, and a quote counts only where both agree. JSON is
// read within each of its strings, through its escapes. One pass serves
// every name.
func openQuotes(s string, names [][]int, inJSON bool) []quoteState {
	out := make([]quoteState, len(names))
	var carried, line quoteState
	inString := false
	i := 0
	for k, m := range names {
		for i < m[0] && i < len(s) {
			c, n := s[i], 1
			switch {
			case !inJSON:
			case c == '"':
				inString = !inString
				carried, line = quoteState{}, quoteState{}
				i++
				continue
			case !inString:
				i++
				continue
			case c == '\\' && i+6 <= len(s) && s[i+1] == 'u':
				c, n = unicodeEscape(s[i+2:i+6]), 6
			case c == '\\' && i+1 < len(s):
				c, n = s[i+1], 2
				if c == 'n' {
					c = '\n'
				}
			}
			carried.read(c)
			if c == '\n' {
				line = quoteState{}
			} else {
				line.read(c)
			}
			i += n
		}
		if carried.open() == line.open() {
			out[k] = quoteState{single: carried.single, double: carried.double, ansi: carried.ansi}
		}
	}
	return out
}

// unicodeEscape is the byte a JSON \u escape's hex digits stand for, as far
// as the shell's quoting cares.
func unicodeEscape(hex string) byte {
	switch strings.ToLower(hex) {
	case "0022":
		return '"'
	case "0027":
		return '\''
	case "005c":
		return '\\'
	case "000a":
		return '\n'
	}
	return 'u'
}

// closes reports whether a word closes the quoted string q its name sits
// inside, read as the shell reads it, so an escaped quote does not.
func closes(word string, q quoteState, inJSON bool) bool {
	if q.open() == 0 {
		return false
	}
	shell, ok := shellText(word, inJSON)
	if !ok {
		return true
	}
	for i := range len(shell) {
		q.read(shell[i])
		if q.open() == 0 {
			return true
		}
	}
	return false
}

// shellText is a word as the shell reads it: in JSON, decoded first.
func shellText(word string, inJSON bool) (string, bool) {
	if !inJSON {
		return word, true
	}
	var s string
	return s, json.Unmarshal([]byte(`"`+word+`"`), &s) == nil
}

// joined reports whether a whole word is one the other shapes would cut
// short: quoted parts joined to more, or a `$'...'` string. A substitution
// in it, however JSON escapes it, leaves it to them, so the floor still reads
// the command; so does a word naming only variables.
func joined(word string, inJSON bool) bool {
	if len(word) < 6 || !strings.ContainsAny(word, `"'`) || onePart.MatchString(word) {
		return false
	}
	shell, ok := shellText(word, inJSON)
	if !ok {
		return false
	}
	if strings.Contains(shell, "$(") || strings.Contains(shell, "`") {
		return false
	}
	for part := range strings.SplitSeq(shell, `"`) {
		if part != "" && !variables.MatchString(part) {
			return true
		}
	}
	return false
}

// mayHold reports whether s holds one of hints. Folded, it also passes text
// holding U+017F, which (?i) matches as s and lower-casing leaves apart; the
// other such letter, U+212A, lower-cases to k.
func mayHold(s string, hints []string, fold bool) bool {
	if fold {
		if strings.Contains(s, "ſ") {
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
