// Package redact removes credentials from text before it is stored.
package redact

import (
	"encoding/json"
	"regexp"
	"strconv"
	"strings"
	"unicode/utf8"
)

// keyBody is what a PEM or OpenSSH key holds between its markers: base64,
// dashes, header lines, and newlines raw or JSON-escaped, at any depth of
// escaping, with any indentation or trailing spaces around them. Spaces count
// only beside a newline, so a key with no END marker ends where these stop and
// a quote or a shell word on its marker's line survives. A marker line inside
// the body is part of it: a key cut off before its END marker takes the next
// block with it, rather than stopping at its marker or, as a dash run alone
// would, at the marker's first space.
const keyBody = `(?:` + keyMarker + `|[A-Za-z0-9+/=:,.-]|\\+/|` + keyBreak + `|: )`

// keyMarker is a PEM marker line's text.
const keyMarker = `-----(?:BEGIN|END) [A-Z ]*-----`

// keyBreak is one or more line breaks in a key, raw or JSON-escaped at any
// depth, with the spaces or tabs around them.
const keyBreak = `(?:(?:[ \t]|\\+t)*(?:\r\n?|\n|(?:\\+r)?\\+n|\\+r|(?:\\+u000[dD])?\\+u000[aA]|\\+u000[dD]))+(?:[ \t]|\\+t)*`

// start is where a credential may begin: the start of the text, a character
// that is not part of a word, a JSON string escape, or a URL-encoded byte. A
// word boundary alone misses the escapes, since `\n` before a token ends in a
// letter. It is captured, and the replacement keeps it.
const start = `(^|[^A-Za-z0-9_]|\\[nrtfb]|\\u[0-9A-Fa-f]{4}|%[0-9A-Fa-f]{2})`

// rule is one credential pattern and the placeholder that replaces its
// match, or its value alone where that is set. Every match holds one
// of its hints, so text holding none skips the expression: a hint must stay a
// literal its expression requires, and a folded rule's hints are lower case.
// Where a rule's matches take ordinary text too, which redaction may, shaped
// is the stricter test Shaped runs in its place, since Shaped refuses calls.
// value, where set, is the submatch holding the credential's own text, which
// a credential name glued on after it may run into (see replace). again is
// set where a match can end on the character its start takes before the
// next credential, a dash closing a fixed-length one, so the rule runs again
// over its own output to find the credential that dash began.
type rule struct {
	re     *regexp.Regexp
	with   string
	hints  []string
	fold   bool
	shaped func(string) bool
	value  int
	again  bool
}

var rules = []rule{
	{
		re:    regexp.MustCompile(`-----BEGIN [A-Z ]*PRIVATE KEY-----(?:` + keyBody + `*?-----END [A-Z ]*PRIVATE KEY-----|` + keyBody + `*)`),
		with:  "[redacted:private-key]",
		hints: []string{"PRIVATE KEY-----"},
	},
	{
		re:    regexp.MustCompile(start + `(eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+)`),
		with:  "[redacted:jwt]",
		hints: []string{"eyJ"},
		value: 2,
	},
	{
		re:    regexp.MustCompile(start + `((?:gh[pousr]_|github_pat_|glpat-|sk-ant-|xox[abeprs]-|xapp-|ops_)[A-Za-z0-9_-]{10,})`),
		with:  "[redacted:token]",
		hints: []string{"ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "glpat-", "sk-ant-", "xox", "xapp-", "ops_"},
		value: 2,
	},
	{
		re:    regexp.MustCompile(start + `(sk-[A-Za-z0-9_-]{20,})`),
		with:  "[redacted:token]",
		hints: []string{"sk-"},
		value: 2,
	},
	{
		re:    regexp.MustCompile(start + `((?:AKIA|ASIA)[0-9A-Z]{16})`),
		with:  "[redacted:aws-key-id]",
		hints: []string{"AKIA", "ASIA"},
		value: 2,
	},
	{
		re:    regexp.MustCompile(start + `(AIza[A-Za-z0-9_-]{35})`),
		with:  "[redacted:token]",
		hints: []string{"AIza"},
		value: 2,
		again: true,
	},
	// The scheme's separator is kept as written: a space written in place of
	// an encoded or escaped one would end a value a credential name holds.
	// The value class folds case even though it lists both, since folding
	// also takes the Kelvin sign and the long s.
	{
		re:     regexp.MustCompile(start + `((?i:bearer|basic|token))((?:\s|\\[nrt]|%20)+)((?i:[A-Za-z0-9._~+/=-]|\\/|%[0-9A-Fa-f]{2}){20,})`),
		with:   "[redacted]",
		hints:  []string{"bearer", "basic", "token"},
		fold:   true,
		shaped: schemeShaped,
		value:  4,
	},
	{
		re:    regexp.MustCompile(`(:(?://|\\/\\/)[^/\s:@"']*:)([^@\s/"']+)(@)`),
		with:  "[redacted]",
		hints: []string{"://", `:\/\/`},
		value: 2,
	},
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

// Shaped reports whether s holds a value shaped like a credential: a token's
// own prefix or form, a private key, an authorization header's value, or a
// password in a URL.
func Shaped(s string) bool {
	for _, r := range rules {
		if !mayHold(s, r.hints, r.fold) {
			continue
		}
		if r.shaped != nil && r.shaped(s) || r.shaped == nil && r.re.MatchString(s) {
			return true
		}
	}
	return false
}

// nameEnd finds a credential-named variable from its keyword through its
// `=`, the value starting right after it. Searching for the keyword rather
// than the whole word keeps one pass over the text.
var nameEnd = regexp.MustCompile(`(?i)(?:password|passwd|secret|token|api_?key|access_?key)[a-z0-9_]*=`)

// nameHints holds a literal from each of nameEnd's keywords: a keyword added
// there needs its hint here, or text naming only it is never read.
var nameHints = []string{"password", "passwd", "secret", "token", "api", "access"}

// plain is a character of a value outside every quote, or in a quoted string
// no shell reads again, which runs to its next space or quote, `&` or `;`, as
// a value in a URL, a JSON string or a config line does: a pipe, a
// parenthesis, an angle bracket or a backtick may be part of a password. A
// backslash is no plain character; the shapes take it with the character it
// escapes. plainWord is plain in a word joining quoted parts, which ends at a
// backtick: joined leaves a word holding one to the bare shapes, which would
// cut it short at its first quote. A value inside a command string is
// plainWord too, a backtick there being a substitution the nested reading
// takes with its word. A bare value never starts at `$` (a word joining quoted
// parts may), and a `$` inside it is taken only with the character after it,
// never before a `(` or a backtick: redacting half a substitution would leave
// the floor a command it cannot read.
const (
	plain     = "[^\\s\"'\\\\&;$]"
	plainWord = "[^\\s\"'\\\\&;$`]"
	dollar    = `\$(?:` + "[^\\s\"'\\\\&;|()<>`$]" + `|\$)`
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
	inSingle    = `'[^']*'`
	inDouble    = `"(?:[^"\\]|\\.)*"`
	lineSingle  = `'[^'\n]*'`
	lineDouble  = `"(?:[^"\\\n]|\\.)*"`
	escapedBody = `(?:\\\\\\\\|\\\\\\"|[^"\\]|\\[^"])`
	jsonSingle  = `'(?:[^'"\\]|\\.)*'`
	jsonDouble  = `\\"` + escapedBody + `*\\"`
	ansiText    = `\$'(?:[^'\\\n]|\\.)*'`
	ansiJSON    = `\$'(?:[^'"\\]|\\.)*'`
)

// shape is how a value may follow a credential's `=`, capturing the opening
// quote the redaction keeps and the value it replaces: re for a name outside
// every quote or in a string no shell reads again, nested for one inside a
// command string. A whole shape is a word joining quoted and unquoted parts,
// which is redacted whole.
type shape struct {
	re, nested *regexp.Regexp
	whole      bool
}

// escapedQuote is a value opened by a quote JSON or a shell escapes.
const escapedQuote = `^(\\")(` + escapedBody + `{6,})`

// The value shapes, tried in order right after a name's `=`. In JSON the shell
// text is escaped, so a shell escape is a JSON pair (`\\ ` is an escaped
// space) and a raw `"` only closes the string; every shape takes a JSON pair
// whole, so JSON stays valid. Plain text is read as the shell reads it.
var (
	jsonShapes = compileShapes(jsonExprs, jsonTick)
	textShapes = compileShapes(textExprs, textTick)
	onePart    = regexp.MustCompile(`^(?:` + inSingle + `|` + inDouble + `|` + jsonSingle + `|` + jsonDouble + `)$`)
	// The whole shape with a backtick taken as a plain character, escaped
	// in JSON too: a bare value beside one runs on through the quoted parts
	// its word goes on with, which the bare shapes stop short of.
	jsonWord = regexp.MustCompile(jsonExprs(plain, plain+`|\\u0060`)[0])
	textWord = regexp.MustCompile(textExprs(plain, plain)[0])
)

// jsonExprs is the value shapes' expressions for JSON text, bareChar being a
// plain character of a bare value and wordChar one of a joined word.
func jsonExprs(bareChar, wordChar string) []string {
	bare := bareChar + `|` + jsonShellPair + `|` + nonASCII
	word := wordChar + `|` + jsonShellPair + `|` + nonASCII
	return []string{
		`^()((?:` + ansiJSON + `|` + jsonDouble + `|` + jsonSingle + `|` + dollar + `|` + word + `)+)`,
		escapedQuote,
		`^(')((?:[^'"\\]|\\.){6,})`,
		`^()((?:` + bare + `)(?:` + bare + `|` + dollar + `){5,})`,
	}
}

// textExprs is the value shapes' expressions for plain text, bareChar and
// wordChar as for jsonExprs.
func textExprs(bareChar, wordChar string) []string {
	return []string{
		`^()((?:` + ansiText + `|` + lineDouble + `|` + lineSingle + `|` + dollar + `|\\.|` + wordChar + `)+)`,
		escapedQuote,
		`^(')([^']{6,})`,
		`^(")((?:[^"\\]|\\.){6,})`,
		`^()((?:` + bareChar + `|\\.)(?:` + bareChar + `|` + dollar + `|\\.){5,})`,
	}
}

// wordFor is the whole shape, taking backticks, for JSON text or plain text.
func wordFor(inJSON bool) *regexp.Regexp {
	if inJSON {
		return jsonWord
	}
	return textWord
}

// A backtick substitution, in plain text or in a JSON string, is one unit
// of a value inside a command string, spaces and all, so a value the nested
// reading leaves to the shapes takes it whole. A backtick is otherwise a
// plain character there, as in main's class: where the substitution as one
// unit leaves the value under six, its bytes count one by one.
const (
	textTick = "`[^`\\n]*`"
	jsonTick = "`[^`\"\\\\]*`"
)

// compileShapes compiles the expressions of gives, once with the plain
// characters of a value outside every quote or in a string no shell reads
// again (re) and once with those of one inside a command string, a backtick
// substitution tick among them (nested); the first is the whole shape.
func compileShapes(of func(bareChar, wordChar string) []string, tick string) []shape {
	unit := `(?:` + tick + `|` + plain + `)`
	top, nested := of(plain, plainWord), of(unit, unit)
	out := make([]shape, len(top))
	for i := range top {
		out[i] = shape{re: regexp.MustCompile(top[i]), nested: regexp.MustCompile(nested[i]), whole: i == 0}
	}
	return out
}

// shapesFor is the value shapes for JSON text or for plain text.
func shapesFor(inJSON bool) []shape {
	if inJSON {
		return jsonShapes
	}
	return textShapes
}

// in is the expression sh reads a value with where q is the quote state
// before its name and inner the nested shell's: nested only where the
// innermost quote the name sits in is surely a command string. Where the
// quote readings disagree, none is sure, as after a stray apostrophe in prose.
func (sh shape) in(q, inner quoteState) *regexp.Regexp {
	if !q.unsure && commandString(q, inner) {
		return sh.nested
	}
	return sh.re
}

// commandString reports whether the innermost quote a name sits in, the
// shell's own (q) or the nested shell's (inner), is a command string.
func commandString(q, inner quoteState) bool {
	if inner.open() != 0 {
		return inner.command
	}
	return q.open() != 0 && q.command
}

// variable is a value that names a shell variable rather than holding one,
// and variables a word that only joins such names.
var (
	variable  = regexp.MustCompile(`^\$(?:[A-Za-z_][A-Za-z0-9_]*|\{[A-Za-z_][A-Za-z0-9_]*\})$`)
	variables = regexp.MustCompile(`^(?:\$(?:[A-Za-z_][A-Za-z0-9_]*|\{[A-Za-z_][A-Za-z0-9_]*\}))+$`)
)

// Reading a name's value scans the rest of its word, so the cost grows with
// names times length. Past any of these bounds, text holding a name is
// redacted whole: the product bound caps that cost, the other two cap each
// factor, and nothing is redacted less. All three sit well past the largest
// tool inputs the fleet's logs hold.
const (
	maxNamedLen  = 64 << 10
	maxNames     = 256
	maxNamedWork = 2_000_000
)

// Text returns s with every credential it recognises replaced. Where its
// own reading leaves in view a byte main's rule table hides, or may, it reads
// main's output as well and hides what either reading does, so it never hides
// less than main did. Main's output alone would not do: its narrower rules
// can take a credential's start and leave a rest that reads as ordinary text.
func Text(s string) string {
	out := text(s)
	floor := floorText(s)
	if floor == s || covers(s, floor, out) {
		return out
	}
	return hideBoth(read(floorDraft(traced(s))), read(traced(s)), len(s)).s
}

// written is where a byte of a draft came from when redaction wrote it.
const written = -1

// draft is a text part way through redaction. from, on a traced draft, is
// the input byte each of its bytes came from, or written.
type draft struct {
	s    string
	from []int
}

// traced is an input as the first draft of itself, traced.
func traced(s string) draft {
	from := make([]int, len(s))
	for i := range from {
		from[i] = i
	}
	return draft{s, from}
}

// edit builds the draft after one: runs of it kept and text written between
// them, left to right.
type edit struct {
	of   draft
	s    strings.Builder
	from []int
}

func (d draft) edit() *edit {
	e := &edit{of: d}
	if d.from != nil {
		e.from = make([]int, 0, len(d.from))
	}
	return e
}

func (e *edit) keep(from, to int) {
	e.s.WriteString(e.of.s[from:to])
	if e.of.from != nil {
		e.from = append(e.from, e.of.from[from:to]...)
	}
}

func (e *edit) write(s string) {
	e.s.WriteString(s)
	if e.of.from != nil {
		for range len(s) {
			e.from = append(e.from, written)
		}
	}
}

func (e *edit) draft() draft { return draft{e.s.String(), e.from} }

// replaceAll is d with each match of re replaced by with, after the first
// submatch where re has one.
func (d draft) replaceAll(re *regexp.Regexp, with string) draft {
	ms := re.FindAllStringSubmatchIndex(d.s, -1)
	if ms == nil {
		return d
	}
	e, done := d.edit(), 0
	for _, m := range ms {
		e.keep(done, m[0])
		if len(m) > 2 {
			e.keep(m[2], m[3])
		}
		e.write(with)
		done = m[1]
	}
	e.keep(done, len(d.s))
	return e.draft()
}

// hideBoth is d without the input's bytes that other hides, both being
// traced readings of one input of n bytes; a placeholder stands for each run
// of them that has none beside it. Where other shows none of the input, it is
// the answer.
func hideBoth(d, other draft, n int) draft {
	shown, some := make([]bool, n), false
	for _, at := range other.from {
		if at != written {
			shown[at], some = true, true
		}
	}
	if !some {
		return other
	}
	hides := func(i int) bool { return d.from[i] != written && !shown[d.from[i]] }
	e := d.edit()
	for i := 0; i < len(d.s); {
		if !hides(i) {
			e.keep(i, i+1)
			i++
			continue
		}
		start := i
		for i < len(d.s) && hides(i) {
			i++
		}
		after := start > 0 && d.from[start-1] == written && d.s[start-1] == ']'
		before := i < len(d.s) && d.from[i] == written && strings.HasPrefix(d.s[i:], "[redacted")
		if !after && !before {
			e.write("[redacted]")
		}
	}
	return e.draft()
}

// text is Text's own reading.
func text(s string) string { return read(draft{s: s}).s }

// read is d with the rules and then the names' readings applied. Text
// holding a name is redacted whole when it is past a bound on the reading's
// cost, or holds every placeholder mark.
func read(d draft) draft {
	cut := false
	for _, r := range rules {
		for more := mayHold(d.s, r.hints, r.fold); more; {
			t, c := r.replace(d)
			cut = cut || c
			more = r.again && t.s != d.s
			d = t
		}
	}
	if !strings.Contains(d.s, "=") || !mayHold(d.s, nameHints, true) {
		return d
	}
	names := nameEnd.FindAllStringIndex(d.s, -1)
	if names == nil {
		return d
	}
	isJSON := json.Valid([]byte(d.s))
	// A quoted name's value is read first, as the nested shell reads it; its
	// placeholder carries a mark the shapes leave alone, so none runs past
	// where that shell ends the value. Text holding every mark has none, and
	// the shapes alone would leave part of a quoted value.
	mark := freeMark(d.s)
	if mark == "" || len(d.s) > maxNamedLen || len(names) > maxNames || len(d.s)*len(names) > maxNamedWork {
		e := d.edit()
		if isJSON {
			e.write(`"[redacted]"`)
		} else {
			e.write("[redacted]")
		}
		return e.draft()
	}
	if t, changed := quotedNames(d, names, isJSON, mark); changed {
		d, names = t, nameEnd.FindAllStringIndex(t.s, -1)
	}
	// Shape by shape, so a quoted value is taken before a bare one, which
	// would otherwise run into the quoted value's name. The names are found
	// again only when a shape changed the text.
	for _, sh := range shapesFor(isJSON) {
		if t, changed := assign(d, names, sh, isJSON, mark); changed {
			d, names = t, nameEnd.FindAllStringIndex(t.s, -1)
		}
	}
	d = d.without(mark)
	if cut {
		d = d.replaceAll(gluedNames, "")
	}
	return d
}

// without is d with each mark in it dropped.
func (d draft) without(mark string) draft {
	at := markAt(d.s, mark)
	if len(at) == 1 {
		return d
	}
	e, done := d.edit(), 0
	for _, i := range at {
		e.keep(done, i)
		done = min(i+len(mark), len(d.s))
	}
	return e.draft()
}

// floorKeyBody and floorRules are main's rule table as it stood when this
// redaction replaced it. Text never hides less than they do, so a reading of
// its own that misses what one of them took still leaves nothing in view. A
// match keeps its first submatch, where it has one, before the rule's text.
const floorKeyBody = `(?:[A-Za-z0-9+/=:,.-]|(?:(?:[ \t]|\\t)*(?:\r?\n|(?:\\r)?\\n|\\r))+(?:[ \t]|\\t)*|: )`

var floorRules = []rule{
	{re: regexp.MustCompile(`-----BEGIN [A-Z ]*` + `PRIVATE KEY-----(?:` + floorKeyBody + `*?-----END [A-Z ]*PRIVATE KEY-----|` + floorKeyBody + `*)`), with: "[redacted:private-key]", hints: []string{"PRIVATE" + " KEY-----"}, fold: false},
	{re: regexp.MustCompile(`\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+`), with: "[redacted:jwt]", hints: []string{"eyJ"}, fold: false},
	{re: regexp.MustCompile(`\b(?:gh[pousr]_|github_pat_|glpat-|sk-ant-|xox[abeprs]-|xapp-|ops_)[A-Za-z0-9_-]{10,}`), with: "[redacted:token]", hints: []string{"ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "glpat-", "sk-ant-", "xox", "xapp-", "ops_"}, fold: false},
	{re: regexp.MustCompile(`\bsk-[A-Za-z0-9_-]{20,}`), with: "[redacted:token]", hints: []string{"sk-"}, fold: false},
	{re: regexp.MustCompile(`\b(?:AKIA|ASIA)[0-9A-Z]{16}`), with: "[redacted:aws-key-id]", hints: []string{"AKIA", "ASIA"}, fold: false},
	{re: regexp.MustCompile(`\bAIza[A-Za-z0-9_-]{35}`), with: "[redacted:token]", hints: []string{"AIza"}, fold: false},
	{re: regexp.MustCompile(`(?i)\b(bearer|basic|token)\s+[A-Za-z0-9._~+/=-]{20,}`), with: " [redacted]", hints: []string{"bearer", "basic", "token"}, fold: true},
	{re: regexp.MustCompile(`(://[^/\s:@"']*:)[^@\s/"']+@`), with: "[redacted]@", hints: []string{"://"}, fold: false},
	{re: regexp.MustCompile(`(?i)\b([a-z0-9_]*(?:password|passwd|secret|token|api_?key|access_?key)[a-z0-9_]*)=[^\s"'\\&;$]{6,}`), with: "=[redacted]", hints: nameHints, fold: true},
}

// floorText is s with floorRules applied in turn, as main applied them.
func floorText(s string) string { return floorDraft(draft{s: s}).s }

func floorDraft(d draft) draft {
	for _, r := range floorRules {
		if mayHold(d.s, r.hints, r.fold) {
			d = d.replaceAll(r.re, r.with)
		}
	}
	return d
}

// placeholders is what a rule puts in a credential's place, with the space
// main's scheme rule writes before it, which need not be the input's, or what
// is left of one a later rule took the rest of, as main's URL rule can.
var placeholders = regexp.MustCompile(` ?\[redacted(?::[a-z-]+\]|:|\])`)

// hiddenBy marks the bytes of in that out replaced, reading out as in's text
// with placeholders standing for runs of it; false when out does not read
// so, or reads so in more than one way. A kept run that could stand at two
// places may be the copy out shows at the later one, and reading it at the
// earlier would count what out shows as hidden.
func hiddenBy(in, out string) ([]bool, bool) {
	kept := placeholders.Split(out, -1)
	last := kept[len(kept)-1]
	if len(kept) == 1 {
		return make([]bool, len(in)), in == out
	}
	if !strings.HasPrefix(in, kept[0]) || len(in)-len(last) < len(kept[0]) || !strings.HasSuffix(in, last) {
		return nil, false
	}
	middle := kept[1 : len(kept)-1]
	first, end := len(kept[0]), len(in)-len(last)
	latest := make([]int, len(middle))
	for n, hi := len(middle)-1, end; n >= 0; n-- {
		i := strings.LastIndex(in[first:hi], middle[n])
		if i < 0 {
			return nil, false
		}
		latest[n] = first + i
		hi = latest[n]
	}
	hidden := make([]bool, len(in))
	at := first
	for n, k := range middle {
		i := strings.Index(in[at:end], k)
		// An empty run hides the same bytes wherever it stands.
		if i < 0 || k != "" && at+i != latest[n] {
			return nil, false
		}
		for j := at; j < at+i; j++ {
			hidden[j] = true
		}
		at += i + len(k)
	}
	for j := at; j < end; j++ {
		hidden[j] = true
	}
	return hidden, true
}

// covers reports that out hides every byte of in that floor hides, white
// space aside, which main's scheme rule rewrites rather than hides.
func covers(in, floor, out string) bool {
	need, ok := hiddenBy(in, floor)
	got, ok2 := hiddenBy(in, out)
	if !ok || !ok2 {
		return false
	}
	for i, h := range need {
		if h && !got[i] && !strings.ContainsRune(" \t\r\n", rune(in[i])) {
			return false
		}
	}
	return true
}

// replace redacts r's matches in d, reporting whether it cut one short. A
// credential's text that runs into a credential name, as a token glued to an
// assignment does, ends before the name, which gluedAs stands in for, so the
// name's reading takes the value; Text then drops the stand-in and its `=`
// from beside the placeholder (gluedNames). The name's own text never shows,
// even where another match starts inside a name running on past this one.
// Where the credential's text goes on past the name's `=`, that part is
// redacted in place, so a value too short for the name's reading still does
// not show. A scheme's word the credential's text takes has its value hidden
// with it (swallowed).
func (r rule) replace(d draft) (draft, bool) {
	if r.value == 0 {
		return d.replaceAll(r.re, r.with), false
	}
	s := d.s
	ms := r.re.FindAllStringSubmatchIndex(s, -1)
	if ms == nil {
		return d, false
	}
	b := d.edit()
	done, cut := 0, false
	for _, m := range ms {
		// A match inside a name an earlier one ran into ends before the
		// name's `=`, a character none of the rules' classes takes there.
		if m[0] < done {
			continue
		}
		from, end := m[2*r.value], m[2*r.value+1]
		b.keep(done, from)
		b.write(r.with)
		n, eq := gluedName(s, from, end)
		if n < 0 {
			b.keep(end, m[1])
			done = swallowed(b, from, end, m[1])
			continue
		}
		cut = true
		// What follows the credential's own text in the match is left to
		// the name's reading with the rest.
		b.write(gluedAs)
		done = eq - 1
		if eq < end {
			b.write("=[redacted]")
			done = swallowed(b, from, end, end)
		}
	}
	b.keep(done, len(s))
	return b.draft(), cut
}

// schemeWord is a scheme's word, as the scheme rule reads one after its
// start.
var schemeWord = regexp.MustCompile(`^(?i:bearer|basic|token)`)

// minSchemeValue is the fewest characters the scheme rule's value takes.
const minSchemeValue = 20

// startsBefore is start, ending where a credential begins, and maxStart the
// most bytes it takes.
var startsBefore = regexp.MustCompile(`(?:[^A-Za-z0-9_]|\\[nrtfb]|\\u[0-9A-Fa-f]{4}|%[0-9A-Fa-f]{2})$`)

const maxStart = len(`\u0000`)

// maxSchemeWord is the longest a scheme's word runs in bytes, folded letters
// included.
const maxSchemeWord = len("to\u212aen")

// swallowed hides the value of a scheme's word inside a credential's text,
// from:end in the draft b edits, where that value starts at or past t, the
// redaction's end: the scheme rule never sees a word another match took, and
// the value would show. It writes what lies between t and the value, the rest
// of the word and its separator, then a placeholder, and returns where the
// redaction now ends, t when there is no such word. The word ends at t or
// past it, or before encoded spaces running up to t, since nothing else that
// separates a value is part of a credential's text.
func swallowed(b *edit, from, end, t int) int {
	s := b.of.s
	lo := t
	for lo-3 >= from && s[lo-3:lo] == "%20" {
		lo -= 3
	}
	for p := max(from, lo-maxSchemeWord); p < end; p++ {
		if !startsBefore.MatchString(s[max(from, p-maxStart):p]) {
			continue
		}
		w := schemeWord.FindStringIndex(s[p:min(len(s), p+maxSchemeWord)])
		if w == nil {
			continue
		}
		if v, e := schemeValue(s, p+w[1], t); v >= 0 {
			b.keep(t, v)
			b.write("[redacted]")
			return e
		}
	}
	return t
}

// schemeValue is where the value a scheme's word ending at q opens starts
// and ends, as the scheme rule reads it, or -1 when it has none starting at
// or past t. Only a value it returns is read to its end, and the redaction
// takes that, so no run is read twice. The rule prefers the most separators,
// and an encoded space it gives back starts the value.
func schemeValue(s string, q, t int) (value, end int) {
	var seps []int
	for n := sepUnit(s, q); n > 0; n = sepUnit(s, q) {
		q += n
		seps = append(seps, q)
	}
	for i := len(seps) - 1; i >= 0 && seps[i] >= t; i-- {
		e, units := seps[i], 0
		for n := valueUnit(s, e); n > 0; n = valueUnit(s, e) {
			e += n
			units++
			if units == minSchemeValue {
				for n := valueUnit(s, e); n > 0; n = valueUnit(s, e) {
					e += n
				}
				return seps[i], e
			}
		}
	}
	return -1, -1
}

// sepUnit is how many bytes one unit of the scheme rule's separator takes
// at i: a space, an escaped line break or tab, or an encoded space; 0 for
// none.
func sepUnit(s string, i int) int {
	switch {
	case i >= len(s):
		return 0
	case strings.IndexByte(" \t\n\f\r", s[i]) >= 0:
		return 1
	case s[i] == '\\' && i+1 < len(s) && strings.IndexByte("nrt", s[i+1]) >= 0:
		return 2
	case strings.HasPrefix(s[i:], "%20"):
		return 3
	}
	return 0
}

// valueUnit is how many bytes one character of the scheme rule's value
// class takes at i, case folded as the rule reads it; 0 for none.
func valueUnit(s string, i int) int {
	if i >= len(s) {
		return 0
	}
	c := s[i]
	switch {
	case '0' <= c && c <= '9', 'a' <= c|0x20 && c|0x20 <= 'z', strings.IndexByte("._~+/=-", c) >= 0:
		return 1
	case c == '\\' && i+1 < len(s) && s[i+1] == '/':
		return 2
	case c == '%' && i+2 < len(s) && hexDigit(s[i+1]) && hexDigit(s[i+2]):
		return 3
	case c >= utf8.RuneSelf:
		if r, size := utf8.DecodeRuneInString(s[i:]); r == kelvin || r == longS {
			return size
		}
	}
	return 0
}

func hexDigit(c byte) bool {
	return '0' <= c && c <= '9' || 'a' <= c|0x20 && c|0x20 <= 'f'
}

// gluedAs is the name replace writes in place of a glued credential name.
const gluedAs = "password"

// kelvin and longS are the letters beyond ASCII that a name's case-folded
// class takes, as k and s.
const (
	kelvin = 0x212A
	longS  = 0x017F
)

// gluedNames is a credential name and its `=` right after a rule's
// placeholder. Only the name folds case: a placeholder written in another
// case is the input's own text, which the floor must find unchanged.
var gluedNames = regexp.MustCompile(`(\[redacted(?::[a-z-]+)?\])(?i:[a-z0-9_]*(?:password|passwd|secret|token|api_?key|access_?key)[a-z0-9_]*)=`)

// gluedName is where the first credential name starting in s[from:end]
// starts and where its `=` ends, or -1 for none. The name may run on past
// end, as a fixed-length match or one whose class stops at a folded letter
// leaves it, through the characters a name holds.
func gluedName(s string, from, end int) (name, eq int) {
	lim := end
	for lim < len(s) {
		c, size := utf8.DecodeRuneInString(s[lim:])
		if c != '_' && c != kelvin && c != longS && !('a' <= c|0x20 && c|0x20 <= 'z') && !('0' <= c && c <= '9') {
			break
		}
		lim += size
	}
	if lim < len(s) && s[lim] == '=' {
		lim++
	}
	n := nameEnd.FindStringIndex(s[from:lim])
	if len(n) < 2 || from+n[0] >= end {
		return -1, -1
	}
	return from + n[0], from + n[1]
}

// freeMark is a noncharacter s does not hold, or "" when it holds them all.
// Text does not carry noncharacters in practice, so one tags a placeholder
// unambiguously.
func freeMark(s string) string {
	for r := rune(0xFDD0); r <= 0xFDEF; r++ {
		if !strings.ContainsRune(s, r) {
			return string(r)
		}
	}
	return ""
}

// assign redacts each value in d that follows one of the credential names
// found at names in shape, reporting whether it redacted any. No value runs
// into a mark: the quotes a placeholder replaced may have bounded it. One
// that starts at a mark was redacted already and is left.
func assign(d draft, names [][]int, sh shape, inJSON bool, mark string) (draft, bool) {
	s, b := d.s, d.edit()
	outer, inner := openQuotes(s, names, inJSON)
	marks := markAt(s, mark)
	done, skip := 0, 0
	for i, m := range names {
		at := m[1]
		if m[0] < done || m[0] < skip {
			continue
		}
		for len(marks) > 1 && marks[0] < at {
			marks = marks[1:]
		}
		limit := max(marks[0], at)
		g := sh.in(outer[i], inner[i]).FindStringSubmatchIndex(s[at:limit])
		if g == nil {
			continue
		}
		quote, value := s[at+g[2]:at+g[3]], s[at+g[4]:at+g[5]]
		// A name inside a quoted string whose value quotedNames leaves, as one
		// holding a substitution, is left to the other shapes when its word
		// closes that string: they take only its leading plain run. A word
		// holding no quote that would close it was misread, so it stays
		// joined.
		if sh.whole && (!joined(value, inJSON) || closes(value, outer[i], inJSON)) {
			// A word left to the other shapes is left whole: a name inside it
			// would only scan the rest of it again.
			skip = at + g[1]
			continue
		}
		if !sh.whole && quote != "'" && variable.MatchString(value) {
			continue
		}
		if closesNamesQuote(s, at, outer[i], inner[i], inJSON) {
			continue
		}
		end := at + g[1]
		// A bare value holding a backtick, which the whole shape leaves to the
		// bare ones, runs on through the quoted parts its word goes on with.
		if !sh.whole && quote == "" && sh.in(outer[i], inner[i]) == sh.re && besideBacktick(s, value, at+g[1], inJSON) {
			if w := wordFor(inJSON).FindStringIndex(s[at:limit]); w != nil {
				end = max(end, at+w[1])
			}
		}
		end = cutAt(s, names[i+1:], outer[i+1:], end, sh, inJSON)
		if end <= at+len(quote) {
			continue
		}
		b.keep(done, at+len(quote))
		b.write("[redacted]")
		done = end
	}
	if done == 0 {
		return d, false
	}
	b.keep(done, len(s))
	return b.draft(), true
}

// closesNamesQuote reports whether the quote at s[at], right after a name's
// `=`, closes the quote the name sits in, the shell's own (q) or the nested
// shell's (inner), with a space or shell operator after it. The name then has
// no value, and what follows is command text: shown, even when it is a bare
// word that may have been meant as the value.
func closesNamesQuote(s string, at int, q, inner quoteState, inJSON bool) bool {
	if q.open() == 0 || q.ansi || at >= len(s) {
		return false
	}
	c, n, edge := shellByte(s, at, inJSON)
	if edge {
		return false
	}
	if c != q.open() {
		// A double-quoted string hands an escaped quote on as a quote.
		if q.double && c == '\\' && at+n < len(s) {
			d, m, e := shellByte(s, at+n, inJSON)
			if e || d != '"' {
				return false
			}
			c, n = d, n+m
		}
		if inner.open() == 0 || inner.ansi || c != inner.open() {
			return false
		}
	}
	if at+n >= len(s) {
		return false
	}
	next, _, _ := shellByte(s, at+n, inJSON)
	return strings.IndexByte(stops, next) >= 0
}

// besideBacktick reports whether a value holds a backtick or stops at one,
// as a JSON value stops at an escaped one.
func besideBacktick(s, value string, end int, inJSON bool) bool {
	if strings.Contains(value, "`") {
		return true
	}
	if end >= len(s) {
		return false
	}
	c, _, _ := shellByte(s, end, inJSON)
	return c == '`'
}

// markAt is where each mark in s starts, then len(s).
func markAt(s, mark string) []int {
	var at []int
	for i := 0; mark != ""; {
		j := strings.Index(s[i:], mark)
		if j < 0 {
			break
		}
		at = append(at, i+j)
		i += j + len(mark)
	}
	return append(at, len(s))
}

// cutAt is where a value ending at end stops: before a later name, surely
// unquoted, whose `=` ends the value and which the shape gives a value of its
// own, so that value is read next rather than left after a swallowed name. A
// name with nothing to take, as before a space or a substitution, stays part
// of the value, and so does one before an escape, which the shell reads as no
// quote though a shape may.
func cutAt(s string, later [][]int, outer []quoteState, end int, sh shape, inJSON bool) int {
	for j, n := range later {
		if n[0] >= end {
			break
		}
		if n[1] == end && outer[j].open() == 0 && !outer[j].unsure && !escapes(s, end, inJSON) && sh.re.MatchString(s[end:]) {
			return n[0]
		}
	}
	return end
}

// escapes reports whether the shell's byte at s[i] is a backslash.
func escapes(s string, i int, inJSON bool) bool {
	if i >= len(s) {
		return false
	}
	c, _, _ := shellByte(s, i, inJSON)
	return c == '\\'
}

// quoteState is the shell's reading of the quotes it has seen. A `$'...'`
// string is single-quoted but reads a backslash as an escape; `$$` is a
// parameter, so a quote after it opens a plain string.
// unsure marks a name openQuotes's two readings place differently, and
// command an open quote that is a command string.
type quoteState struct{ single, double, escaped, ansi, dollar, unsure, command bool }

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

// pass reads c as the shell reading a string in quote state q does, and
// returns what that string hands a nested shell for it: nothing for an
// escaping backslash, and the backslash too before a byte double quotes do
// not escape. A `$'...'` string's escapes are not decoded. closed reports
// that c closed the string.
func (q *quoteState) pass(c byte) (out string, closed bool) {
	escaped := q.escaped
	q.read(c)
	switch {
	case q.open() == 0:
		return "", true
	case q.escaped:
		return "", false
	case escaped && strings.IndexByte("\"\\$`", c) < 0:
		return `\` + string(c), false
	}
	return string(c), false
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
// inside, none when it sits outside every quote. The text is read two ways
// at once, carrying a quote across lines as the shell does and afresh at
// each line as prose with a stray apostrophe needs, and a quote counts only
// where both agree. JSON is read within each of its strings, through its
// escapes. One pass serves every name. inner is, for a name inside a quote,
// the reading of the shell the word holding that quoted string is handed to:
// quoted parts joined into one word reach it as one text. A `$'...'` part,
// whose escapes are not decoded, leaves that reading unknown for the rest of
// its word, reported as a `$'...'` quote, which nestedValue leaves. Either
// reading marks an open quote that is a command string (see words).
func openQuotes(s string, names [][]int, inJSON bool) (outer, inner []quoteState) {
	outer, inner = make([]quoteState, len(names)), make([]quoteState, len(names))
	var carried, line, nested quoteState
	top, deep := idleWords(), idleWords()
	inString, blind := false, false
	i := 0
	for k, m := range names {
		for i < m[0] && i < len(s) {
			c, n, edge := shellByte(s, i, inJSON)
			from := i
			i += n
			switch {
			case edge:
				inString = !inString
				carried, line, nested = quoteState{}, quoteState{}, quoteState{}
				top, deep = idleWords(), idleWords()
				blind = false
				continue
			case inJSON && !inString:
				continue
			}
			if carried.open() == 0 {
				escaped := carried.escaped
				top.see(s, from, c, escaped)
				carried.read(c)
				carried.command = carried.open() != 0 && top.command
				switch {
				case carried.open() != 0 || carried.escaped || carried.dollar:
				case !escaped && strings.IndexByte(stops, c) >= 0:
					nested, blind, deep = quoteState{}, false, idleWords()
				default:
					deep.read(&nested, s, from, c)
				}
			} else if carried.ansi {
				blind = true
				carried.read(c)
			} else if got, closed := carried.pass(c); !closed {
				for j := range len(got) {
					deep.read(&nested, s, from, got[j])
				}
			}
			if c == '\n' {
				line = quoteState{}
			} else {
				line.read(c)
			}
		}
		if carried.open() != line.open() {
			outer[k].unsure = true
		} else {
			outer[k] = quoteState{single: carried.single, double: carried.double, ansi: carried.ansi, command: carried.command}
			switch {
			case carried.open() != 0 && blind:
				inner[k] = quoteState{single: true, ansi: true}
			case carried.open() != 0:
				inner[k] = quoteState{single: nested.single, double: nested.double, ansi: nested.ansi, command: nested.command}
			}
		}
	}
	return outer, inner
}

// words follows the shell words a reading meets outside its quotes, to tell
// whether a quote opens a command string, one a shell reads again: an `eval`
// argument, or the argument of an option cluster ending in c, as `bash -lc`,
// once a shell has been named in the same command, so `git -c` is none. A
// word is the text of s it was read from, from start, and the word before it
// ends at the stop after it. shell holds from a shell's word to the next
// shell operator or line break.
type words struct {
	start, prevStart, prevEnd int
	shell, command            bool
}

// idleWords is a reading between words, with none before.
func idleWords() words { return words{start: -1} }

// see reads c, read from s[from] on, outside every quote of the reading,
// escaped when a backslash came before it. The command flag holds for the
// word c is part of.
func (w *words) see(s string, from int, c byte, escaped bool) {
	if !escaped && strings.IndexByte(stops, c) >= 0 {
		if w.start >= 0 {
			w.prevStart, w.prevEnd, w.start = w.start, from, -1
			w.shell = w.shell || shellWord(s[w.prevStart:w.prevEnd])
		}
		if c != ' ' && c != '\t' {
			w.shell = false
		}
		return
	}
	if w.start < 0 {
		w.start = from
		prev := s[w.prevStart:w.prevEnd]
		w.command = prev == "eval" || w.shell && commandOption(prev)
	}
}

// read reads c, read from s[from] on, as q does, following q's words.
func (w *words) read(q *quoteState, s string, from int, c byte) {
	if q.open() == 0 {
		w.see(s, from, c, q.escaped)
	}
	q.read(c)
	q.command = q.open() != 0 && w.command
}

// shellWord reports whether word ends in a shell's name, as a path does or
// a JSON record's string read in text does after its key.
func shellWord(word string) bool {
	i := len(word)
	for i > 0 && (word[i-1]|0x20 >= 'a' && word[i-1]|0x20 <= 'z' || word[i-1] >= '0' && word[i-1] <= '9' || word[i-1] == '_') {
		i--
	}
	switch word[i:] {
	case "sh", "bash", "zsh", "dash", "ksh", "su":
		return true
	}
	return false
}

// commandOption reports whether word is an option cluster ending in c, whose
// next argument a shell reads as commands.
func commandOption(word string) bool {
	if len(word) < 2 || word[0] != '-' || word[len(word)-1] != 'c' {
		return false
	}
	for i := 1; i < len(word)-1; i++ {
		if c := word[i] | 0x20; c < 'a' || c > 'z' {
			return false
		}
	}
	return true
}

// shellByte is the shell's byte at s[i] and how many bytes of s it spans:
// in JSON an escape is decoded, and edge reports a quote opening or closing a
// JSON string.
func shellByte(s string, i int, inJSON bool) (c byte, n int, edge bool) {
	c = s[i]
	switch {
	case !inJSON:
	case c == '"':
		return c, 1, true
	case c == '\\' && i+6 <= len(s) && s[i+1] == 'u':
		return unicodeEscape(s[i+2 : i+6]), 6, false
	case c == '\\' && i+1 < len(s):
		switch c = s[i+1]; c {
		case 'n':
			c = '\n'
		case 't':
			c = '\t'
		}
		return c, 2, false
	}
	return c, 1, false
}

// unicodeEscape is the byte a JSON unicode escape's hex digits stand for;
// past ASCII, a letter, which is all the shell sees in it.
func unicodeEscape(hex string) byte {
	r, err := strconv.ParseUint(hex, 16, 16)
	if err != nil || r >= utf8.RuneSelf {
		return 'u'
	}
	return byte(r)
}

// stops are the bytes that end an unquoted shell word, operators those
// that start a command. A value's word ends only at valueEnds: a pipe, a
// parenthesis or an angle bracket may be part of a password, as for a value
// outside every quote.
const (
	operators = ";&|()<>"
	stops     = " \t\n" + operators
	valueEnds = " \t\n&;"
)

// quotedNames redacts the value of each name in d that sits inside a quoted
// string, read as nestedValue reads it, and reports whether it redacted any.
// In a command string, as `bash -c "..."` hands to a nested shell, it leaves
// what follows the value's first space, `&` or `;` outside the quotes
// opened within it; in any other quoted string the value runs to the
// string's close. Either way it leaves text the shell glues on after the
// close of a quote the name sits in.
func quotedNames(d draft, names [][]int, inJSON bool, mark string) (draft, bool) {
	s, b := d.s, d.edit()
	done := 0
	for i, end := range quotedValues(s, names, inJSON) {
		if end < 0 {
			continue
		}
		b.keep(done, names[i][1])
		b.write(mark + "[redacted]")
		done = end
	}
	if done == 0 {
		return d, false
	}
	b.keep(done, len(s))
	return b.draft(), true
}

// shapeReach is the furthest any shape reads a value starting at s[at].
func shapeReach(s string, at int, inJSON bool) int {
	end := at
	for _, sh := range shapesFor(inJSON) {
		if g := sh.re.FindStringIndex(s[at:]); g != nil {
			end = max(end, at+g[1])
		}
	}
	return end
}

// quotedValues is where the value of each of names ends when quotedNames
// takes it, -1 for one it leaves to the other shapes.
func quotedValues(s string, names [][]int, inJSON bool) []int {
	outer, inner := openQuotes(s, names, inJSON)
	ends := make([]int, len(names))
	skip := 0
	for i, m := range names {
		ends[i] = -1
		if m[0] < skip {
			continue
		}
		// A name in what the other shapes read as the value of a name this
		// pass leaves, as one outside quotes, is part of that value.
		if outer[i].open() == 0 {
			skip = shapeReach(s, m[1], inJSON)
			continue
		}
		end, ok := nestedValue(s, m[1], outer[i], inner[i], inJSON)
		// A value holding another name, or whose word runs straight on into
		// one, may be part of that name's word, so both are left to the other
		// shapes; oneWord holds for a name starting inside the value. A value
		// no shell reads again takes the names inside it, unless its word goes
		// on past the close, where it may hold the rest of a later name's value.
		next := i+1 < len(names)
		takesNext := next && names[i+1][0] < end && !commandString(outer[i], inner[i]) && !gluedAfterClose(s, end, inJSON)
		if next && !takesNext && oneWord(s, end, names[i+1][0], inJSON) {
			ok, end = false, max(end, names[i+1][1])
		}
		switch {
		case ok:
			ends[i], skip = end, end
		case closesNamesQuote(s, m[1], outer[i], inner[i], inJSON):
			// The other shapes leave a name with no value too.
			skip = end
		default:
			skip = max(end, shapeReach(s, m[1], inJSON))
		}
	}
	return ends
}

// nestedValue reads the value at s[at] of a name inside the quoted string q,
// inner being the nested shell's quote state at the name; the innermost of
// the two decides how. A name the nested shell reads unquoted in the command
// string q has its value read as that shell reads it, through the quotes
// opened within it, to its first space, `&` or `;` outside them, a
// backtick substitution in its word taken with it. One inside a command
// string of the nested shell's own is read a level deeper still, as text that
// quote hands on, to its first space, `&` or `;`. One inside a quote no
// shell reads again, the shell's own (see quotedValue) or the nested
// shell's, runs to that quote's close. The value never runs past a line break
// or the close of a quote the name sits in. It returns where the value ends,
// and false for a value it leaves to the other shapes: an empty one, one
// naming only variables, one holding a `$(` substitution, which the floor
// must still read, one in a `$'...'` string, whose escapes it does not
// decode, one a level deeper holding a quote, which may be a deeper shell's,
// one whose own quote runs past a line break, and one whose own quote holds
// a shell operator and closes within the value, or is left open at the
// outer close with more of the word glued on after it.
func nestedValue(s string, at int, q, inner quoteState, inJSON bool) (int, bool) {
	r := valueReader{inner: inner, enclosed: inner.open() != 0}
	if q.ansi || r.enclosed && inner.ansi {
		return at, false
	}
	switch {
	case r.enclosed:
		r.literal = !inner.command
	case !q.command:
		return quotedValue(s, at, q, inJSON)
	}
	// from is where the byte being read began, with any escape handing it
	// on, which is where the value ends when that byte stops it.
	end, from := at, at
	for end < len(s) {
		if !q.escaped && !r.inner.escaped {
			from = end
		}
		c, n, edge := shellByte(s, end, inJSON)
		// A quote of the value's own carries it on past a line break, which
		// the value is not read past.
		if c == '\n' && r.word.open() != 0 {
			return end + n, false
		}
		if edge || c == '\n' {
			return from, r.taken()
		}
		got, closed := q.pass(c)
		// A quote of the value's own holding a shell operator, left open at
		// the close, may be closed by text glued on after it, which hands
		// the nested shell that operator as a command.
		if closed && r.operator && glued(s, end+n, inJSON) {
			return end + n, false
		}
		if closed {
			return from, r.taken()
		}
		switch stop, leave := r.feed(got); {
		case leave:
			return end + n, false
		case stop:
			return from, r.taken()
		}
		end += n
	}
	if q.escaped || r.inner.escaped {
		return from, r.taken()
	}
	return end, r.taken()
}

// quotedValue reads the value at s[at] of a name inside the quoted string
// q, which no shell reads again: to that string's close, never past a line
// break or the end of a JSON string. It returns where the value ends, and
// false for a value it leaves to the other shapes: an empty one, one naming
// only variables, one holding a substitution the string expands, and one
// whose string does not close before a line break or the end of the text,
// where the quote may be a stray apostrophe.
func quotedValue(s string, at int, q quoteState, inJSON bool) (int, bool) {
	var value []byte
	double := q.double
	end := at
	for end < len(s) {
		c, n, edge := shellByte(s, end, inJSON)
		if edge || c == '\n' {
			return end, false
		}
		got, closed := q.pass(c)
		if closed {
			break
		}
		value = append(value, got...)
		end += n
	}
	v := string(value)
	if end >= len(s) || double && (strings.Contains(v, "$(") || strings.Contains(v, "`")) {
		return end, false
	}
	return end, holdsValue(v)
}

// oneWord reports whether no shell word stop lies from s[from] to s[to].
func oneWord(s string, from, to int, inJSON bool) bool {
	for i := from; i < to; {
		c, n, edge := shellByte(s, i, inJSON)
		if edge || strings.IndexByte(stops, c) >= 0 {
			return false
		}
		i += n
	}
	return true
}

// gluedAfterClose reports whether the shell word goes on after the quote at
// s[at], which closes a value.
func gluedAfterClose(s string, at int, inJSON bool) bool {
	if at >= len(s) {
		return false
	}
	_, n, edge := shellByte(s, at, inJSON)
	return !edge && glued(s, at+n, inJSON)
}

// glued reports whether the shell word goes on at s[i].
func glued(s string, i int, inJSON bool) bool {
	if i >= len(s) {
		return false
	}
	c, _, edge := shellByte(s, i, inJSON)
	return !edge && strings.IndexByte(stops, c) < 0
}

// valueReader reads a quoted name's value from the text its outer string
// hands on: through inner, the quote the name sits in when enclosed, then as
// a shell word.
type valueReader struct {
	inner    quoteState
	enclosed bool
	literal  bool
	word     quoteState
	value    []byte
	dollar   bool
	operator bool
	tick     bool
}

// feed reads the text the outer string hands on for one of its bytes,
// reporting whether it ends the value or makes it one to leave.
func (r *valueReader) feed(got string) (stop, leave bool) {
	for j := range len(got) {
		text := got[j : j+1]
		if r.enclosed {
			var closed bool
			if text, closed = r.inner.pass(got[j]); closed {
				return true, false
			}
		}
		for k := range len(text) {
			if stop, leave = r.step(text[k]); stop || leave {
				return stop, leave
			}
		}
	}
	return false, false
}

// step reads a byte of the value's own shell word, reporting whether it ends
// the value or makes it one to leave.
func (r *valueReader) step(b byte) (stop, leave bool) {
	// A quote of the nested shell's own that no shell reads again is read to
	// its close, which feed finds; only a substitution it expands is left.
	if r.literal {
		if r.inner.double && (b == '`' || b == '(' && r.dollar) {
			return false, true
		}
		r.dollar = b == '$'
		r.value = append(r.value, b)
		return false, false
	}
	// A backtick substitution in the value's own word is part of the value,
	// taken whole with it: leaving the value to the other shapes would keep
	// a short one, and the word after the substitution, in clear.
	if r.tick || b == '`' && !r.word.escaped && !r.word.single {
		r.tick = r.tick != (b == '`')
		r.value = append(r.value, b)
		return false, false
	}
	// Inside a quote of the nested shell's own, a quote may be a deeper
	// shell's, whose state at the name is not read, so neither where the
	// value ends nor what follows it is known. An escaped backtick, or one in
	// the word's single quote, is a letter.
	if b == '(' && r.dollar || r.enclosed && (b == '\'' || b == '"') {
		return false, true
	}
	quoted := r.word.open() != 0
	if !r.word.escaped && !quoted && strings.IndexByte(valueEnds, b) >= 0 {
		return true, false
	}
	// A shell operator inside a quote the value opens is a command to any
	// shell that reads the value again, as eval does, so a value whose such
	// quote closes is left to the other shapes.
	r.operator = r.operator || quoted && strings.IndexByte(operators, b) >= 0
	r.word.read(b)
	if r.word.open() == 0 && r.operator {
		return false, true
	}
	// A `$(` counts even with a backslash between, which the joined-word
	// check does not count: a shell further out may expand it.
	r.dollar = b == '$' || r.dollar && b == '\\'
	r.value = append(r.value, b)
	return false, false
}

// taken reports whether the value read holds a credential.
func (r *valueReader) taken() bool {
	return holdsValue(string(r.value))
}

// holdsValue reports whether shell text holds a credential: something other
// than quotes and variable names.
func holdsValue(shell string) bool {
	return strings.Trim(shell, `'"`) != "" && !onlyVariables(shell)
}

// onlyVariables reports whether shell text, its double quotes aside, only
// joins variable names.
func onlyVariables(shell string) bool {
	for part := range strings.SplitSeq(shell, `"`) {
		if part != "" && !variables.MatchString(part) {
			return false
		}
	}
	return true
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
	return !onlyVariables(shell)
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
