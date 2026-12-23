// Package wfstep judges CI workflow steps: every command a step's run block
// runs is a script under scripts/, called directly or through sh or bash
// with no options, however the scripts are joined, grouped or redirected,
// and the block holds no if, case, for, while or other shell construct and
// runs under bash or sh, alone or with the few options shellOption allows
// ahead of a closing {0}.
// A step read whole that has no run block is not judged.
// Only steps a change touches are judged, so an untouched step keeps its
// inline logic until someone edits it.
//
// The workflow is read as a strict block-style subset of YAML, enough to find
// each step's lines, its run block and its shell; a step written in a form
// the subset does not model fails when touched, and a file the subset cannot
// read fails whole, rather than passing unread.
package wfstep

import (
	"bytes"
	"errors"
	"fmt"
	"path"
	"regexp"
	"strings"

	"mvdan.cc/sh/v3/syntax"

	"github.com/inkatze/planwright/core/internal/shellparse"
)

// Step is one item of a steps list.
type Step struct {
	// Line is the 1-based line of the item's dash.
	Line int
	// Text is the item's lines as written, the identity a change is judged
	// by.
	Text   string
	HasRun bool
	// Run is the command block: a block scalar's indent removed and a
	// folded one joined, ending in one line break whatever its chomping
	// indicator says.
	Run   string
	Shell string
	// Hands names what the step sets around its command that could run code
	// or move where scripts/ resolves: an env bash reads, a working-directory.
	Hands []string
	// Err names a part of the step the subset does not model.
	Err error
}

// Finding is a touched step that breaks the rule, and why.
type Finding struct {
	Line int
	What string
}

type line struct {
	n      int
	indent int
	raw    string
	text   string
	// tab is a line whose leading spaces end at a tab: text inside a block
	// scalar, an indent YAML refuses anywhere else.
	tab bool
}

func (l line) blank() bool   { return l.text == "" }
func (l line) comment() bool { return strings.HasPrefix(l.text, "#") }

// content is a line that carries structure: not blank, not a comment, and
// not inside a block scalar.
func content(ls []line, inBlock []bool, i int) bool {
	return !inBlock[i] && !ls[i].blank() && !ls[i].comment()
}

var (
	blockHeader = regexp.MustCompile(`^([|>])([-+]?)([0-9]?)([-+]?)\s*(#.*)?$`)
	keyLine     = regexp.MustCompile(`^("[^"]*"|'[^']*'|[^\s"'#:{}\[\],&*!|>%@` + "`" + `-][^:#]*?)\s*:(?:\s+(.*))?$`)
	ghExpr      = regexp.MustCompile(`\$\{\{.*?\}\}`)
	// docStartText is a document-start line that goes on to hold text.
	docStartText = regexp.MustCompile(`^---[ \t]+[^#]`)
	// plainComment is the comment a line of plain text ends with.
	plainComment = regexp.MustCompile(`[ \t]#.*$`)
	// keyColon is the colon that ends a mapping key with its value on the
	// same line.
	keyColon = regexp.MustCompile(`:[ \t]`)
	// emptyMapping is a flow mapping holding nothing, closed on its line.
	emptyMapping = regexp.MustCompile(`^\{\s*\}(\s+#.*)?$`)
)

func split(text string) []line {
	raw := strings.Split(text, "\n")
	if n := len(raw); n > 0 && raw[n-1] == "" {
		raw = raw[:n-1]
	}
	ls := make([]line, len(raw))
	for i, r := range raw {
		text := strings.TrimLeft(r, " ")
		indent := len(r) - len(text)
		trimmed := strings.TrimRight(text, " \t")
		ls[i] = line{n: i + 1, indent: indent, raw: r, text: trimmed, tab: trimmed != "" && strings.HasPrefix(text, "\t")}
	}
	return ls
}

func isItem(text string) bool { return strings.HasPrefix(text, "- ") || text == "-" }

// afterDashes strips the "- " prefixes a line opens nested list items with,
// returning the rest, its column and the innermost dash's column.
func afterDashes(l line) (text string, col, dash int) {
	text, col, dash = l.text, l.indent, l.indent
	for isItem(text) {
		after := strings.TrimLeft(strings.TrimPrefix(text, "-"), " ")
		dash, col = col, col+len(text)-len(after)
		text = after
	}
	return text, col, dash
}

// key splits a mapping line into its key and inline value, the value's
// trailing comment kept.
func key(text string) (k, v string, ok bool) {
	m := keyLine.FindStringSubmatch(text)
	if m == nil {
		return "", "", false
	}
	k = m[1]
	if len(k) >= 2 && (k[0] == '"' || k[0] == '\'') {
		k = k[1 : len(k)-1]
	}
	return k, m[2], true
}

// blockLines marks every line inside a block scalar, so text there is never
// read as structure.
func blockLines(ls []line) []bool {
	inBlock := make([]bool, len(ls))
	for i := range ls {
		if inBlock[i] {
			continue
		}
		text, col, dash := afterDashes(ls[i])
		_, v, ok := key(text)
		if !ok {
			// A bare header is the whole value of a list item ("- |") or of
			// the key on the line above, its text indented past the item's
			// dash or past the header itself.
			v, col = text, dash
		}
		if !blockHeader.MatchString(v) {
			continue
		}
		for j := i + 1; j < len(ls) && (ls[j].blank() || ls[j].indent > col); j++ {
			inBlock[j] = true
		}
	}
	return inBlock
}

// oddBreaks are line breaks YAML may honour that split does not: a lone CR,
// and NEL, LS and PS.
const oddBreaks = "\r\u0085\u2028\u2029"

// shape refuses a structural line that could put a value where the subset
// does not look: text on a document-start line, a list dash followed by a
// tab, an explicit key or its value (a line opening with ? or :), a key
// behind an anchor or tag, a key with escapes, a key the subset cannot
// split from its value, a steps key in another case, an alias, which puts
// text where it is not written, a flow mapping,
// a flow list holding a brace or a quote YAML readers take two ways, and a
// quoted value or flow list left open at the line's end or followed by more
// text. A quote or list running on unseen would have its next lines read as
// keys or block headers.
func shape(l line) error {
	if l.indent == 0 && docStartText.MatchString(l.text) {
		return errors.New("text on a document-start line is not modeled")
	}
	text, _, _ := afterDashes(l)
	if text == "" {
		return nil
	}
	if strings.HasPrefix(text, "-\t") {
		return errors.New("a tab after a list dash is not modeled")
	}
	if c := text[0]; (c == '?' || c == ':') && (len(text) == 1 || text[1] == ' ' || text[1] == '\t') {
		return errors.New("an explicit key is not modeled")
	}
	if strings.ContainsRune("&!", rune(text[0])) && strings.Contains(text, ":") {
		return errors.New("an anchor or tag on a key is not modeled")
	}
	k, v, ok := key(text)
	if !ok {
		v = text
	}
	v = bare(v)
	switch {
	case ok && text[0] == '"' && strings.Contains(k, `\`):
		return errors.New("a key with an escape is not modeled")
	case ok && k != "steps" && strings.EqualFold(k, "steps"):
		return fmt.Errorf("the key %q is not modeled", k)
	case v == "":
		return nil
	case v[0] == '*':
		return errors.New("an alias is not modeled")
	case v[0] == '{' && !emptyMapping.MatchString(v):
		return errors.New("a flow mapping is not modeled")
	case v[0] == '"' || v[0] == '\'':
		n := quoteEnd(v)
		if n < 0 {
			return errors.New("a quoted value left open at the line's end is not modeled")
		}
		return rest(v[n+1:])
	case v[0] == '[':
		n, err := flowList(v)
		if err != nil {
			return err
		}
		return rest(v[n+1:])
	case !ok && v[0] != '{' && keyColon.MatchString(plainComment.ReplaceAllString(v, "")):
		return errors.New("a key the reader cannot split from its value is not modeled")
	}
	return nil
}

// bare strips the anchors and tags a value opens with. A quote or flow list
// behind one runs on over later lines as any other does, and those lines may
// sit at any indent, where one reading as a block header would hide the
// steps after it.
func bare(v string) string {
	v = strings.TrimSpace(v)
	for v != "" && (v[0] == '&' || v[0] == '!') {
		i := strings.IndexAny(v, " \t")
		if i < 0 {
			return ""
		}
		v = strings.TrimSpace(v[i:])
	}
	return v
}

var errOpenList = errors.New("a flow list left open at the line's end is not modeled")

// Where a flowList scan stands in an entry.
const (
	// atStart is before the entry's text, where a quote opens a quoted
	// entry.
	atStart = iota
	// inWord is inside plain text, where a quote or # is only a character.
	inWord
	// inGap is after a space that ends plain text, a colon, quoted text or
	// a nested list, where YAML readers differ on what a quote opens.
	inGap
)

// flowList judges a value opening a flow list, returning where the list
// closes when it does so on its line and holds no brace outside quotes,
// which would open a flow mapping. A # outside plain text is taken for a
// comment, which leaves the list open whatever brackets follow it, and a
// quote that readers could take two ways is refused: a list called closed
// here that YAML kept open would run on over lines read as structure.
func flowList(v string) (end int, err error) {
	depth, at := 0, atStart
	for i := 0; i < len(v); i++ {
		switch c := v[i]; {
		case c == ' ' || c == '\t':
			if at == inWord {
				at = inGap
			}
		case c == '[':
			depth++
			at = atStart
		case c == ',':
			at = atStart
		case c == ']':
			depth--
			if depth == 0 {
				return i, nil
			}
			at = inGap
		case c == '{':
			return 0, errors.New("a brace outside quotes in a flow list is not modeled")
		case c == '#' && at != inWord:
			return 0, errOpenList
		case (c == '"' || c == '\'') && at == atStart:
			n := quoteEnd(v[i:])
			if n < 0 {
				return 0, errOpenList
			}
			i += n
			at = inGap
		case (c == '"' || c == '\'') && at == inGap:
			return 0, errors.New("a quote inside a flow list's entry is not modeled")
		case c == ':':
			at = inGap
		default:
			at = inWord
		}
	}
	return 0, errOpenList
}

// quoteEnd is the index of the quote closing the quoted text v opens with,
// or -1 when it stays open.
func quoteEnd(v string) int {
	q := v[0]
	for i := 1; i < len(v); i++ {
		switch {
		case q == '"' && v[i] == '\\':
			i++
		case v[i] == q && q == '\'' && i+1 < len(v) && v[i+1] == '\'':
			i++
		case v[i] == q:
			return i
		}
	}
	return -1
}

// Steps finds every steps list in a workflow and reads its items.
func Steps(src []byte) ([]Step, error) {
	lf := strings.ReplaceAll(string(src), "\r\n", "\n")
	if i := strings.IndexAny(lf, oddBreaks); i >= 0 {
		n := 1 + strings.Count(lf[:i], "\n")
		return nil, fmt.Errorf("line %d: a line break other than LF or CRLF is not modeled", n)
	}
	ls := split(lf)
	inBlock := blockLines(ls)
	for i, l := range ls {
		if l.tab && !inBlock[i] {
			return nil, fmt.Errorf("line %d: a tab in its indent", l.n)
		}
		if !content(ls, inBlock, i) {
			continue
		}
		if err := shape(l); err != nil {
			return nil, fmt.Errorf("line %d: %w", l.n, err)
		}
	}
	var out []Step
	for i := 0; i < len(ls); i++ {
		if !content(ls, inBlock, i) {
			continue
		}
		k, v, ok := key(ls[i].text)
		switch {
		case !ok:
		case k == "shell":
			if err := defaultShell(ls, inBlock, i, v); err != nil {
				return nil, fmt.Errorf("line %d: %w", ls[i].n, err)
			}
		case k == "working-directory" && parent(ls, inBlock, i) == "run" && parent(ls, inBlock, parentLine(ls, inBlock, i)) == "defaults":
			return nil, fmt.Errorf("line %d: a default working-directory, which moves where scripts/ resolves, is not modeled", ls[i].n)
		case shellVar(k):
			return nil, fmt.Errorf("line %d: an env setting %s, which bash reads as code or options, is not modeled", ls[i].n, k)
		}
		if !ok || k != "steps" {
			continue
		}
		if v != "" && !strings.HasPrefix(v, "#") {
			return nil, fmt.Errorf("line %d: a steps list written inline is not modeled", ls[i].n)
		}
		steps, end, err := items(ls, inBlock, i+1, ls[i].indent)
		if err != nil {
			return nil, err
		}
		out = append(out, steps...)
		i = end - 1
	}
	return out, nil
}

// parentLine is the index of the key line holding line i, the nearest
// content line above it at a smaller indent, or -1 at the top.
func parentLine(ls []line, inBlock []bool, i int) int {
	if i < 0 {
		return -1
	}
	for j := i - 1; j >= 0; j-- {
		if content(ls, inBlock, j) && ls[j].indent < ls[i].indent {
			return j
		}
	}
	return -1
}

// parent is the key holding line i, or "" when none does.
func parent(ls []line, inBlock []bool, i int) string {
	j := parentLine(ls, inBlock, i)
	if j < 0 {
		return ""
	}
	k, _, _ := key(ls[j].text)
	return k
}

// shellVar reports whether an environment variable named k is one bash
// reads as code or options: BASH_ENV and ENV name a file it sources,
// BASH_FUNC_* defines a function, SHELLOPTS and BASHOPTS turn on options,
// and PS4 is expanded before every traced command.
func shellVar(k string) bool {
	switch k {
	case "BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS", "PS4":
		return true
	}
	return strings.HasPrefix(k, "BASH_FUNC_")
}

// defaultShell judges a shell key outside any steps list, the default a
// workflow's or job's defaults set for every step naming no shell of its
// own: it must be one shellRead accepts, written on its line. A key whose
// value is a mapping (an action input named shell) sets no shell.
func defaultShell(ls []line, inBlock []bool, i int, v string) error {
	if v == "" || strings.HasPrefix(v, "#") {
		next := i + 1
		for next < len(ls) && !content(ls, inBlock, next) {
			next++
		}
		if next == len(ls) || ls[next].indent <= ls[i].indent {
			return nil
		}
		if _, _, ok := key(ls[next].text); ok {
			return nil
		}
		return errors.New("a default shell written over several lines is not modeled")
	}
	sh, err := scalar(v, nil, 0)
	if err != nil || blockHeader.MatchString(v) {
		return errors.New("a default shell written over several lines is not modeled")
	}
	if sh = strings.TrimSpace(sh); !shellRead(sh) {
		return fmt.Errorf("a default shell of %q is not read; only bash or sh is", sh)
	}
	return nil
}

// items reads the list under a steps key at indent from line start, returning
// its steps and the line after it.
func items(ls []line, inBlock []bool, start, indent int) ([]Step, int, error) {
	first := start
	for first < len(ls) && !content(ls, inBlock, first) {
		first++
	}
	if first == len(ls) || ls[first].indent < indent || !isItem(ls[first].text) {
		return nil, first, fmt.Errorf("line %d: steps holds no list", ls[start-1].n)
	}
	dash := ls[first].indent
	var out []Step
	i := first
	for i < len(ls) {
		end := i + 1
		for end < len(ls) && !(content(ls, inBlock, end) && ls[end].indent <= dash) {
			end++
		}
		last := end
		for last > i+1 && !inBlock[last-1] && (ls[last-1].blank() || ls[last-1].comment() && ls[last-1].indent <= dash) {
			last--
		}
		out = append(out, step(ls[i:last], inBlock[i:last], dash))
		i = end
		if i == len(ls) || ls[i].indent != dash || !isItem(ls[i].text) {
			break
		}
	}
	return out, i, nil
}

// step reads one list item, its first line holding the dash.
func step(ls []line, inBlock []bool, dash int) Step {
	raw := make([]string, len(ls))
	for i, l := range ls {
		raw[i] = l.raw
	}
	s := Step{Line: ls[0].n, Text: strings.Join(raw, "\n")}
	fail := func(n int, format string, args ...any) Step {
		s.Err = fmt.Errorf("line %d: "+format, append([]any{n}, args...)...)
		return s
	}
	text := strings.TrimLeft(strings.TrimPrefix(ls[0].text, "-"), " ")
	col := ls[0].indent + len(ls[0].text) - len(text)
	from := 1
	if text == "" {
		for from < len(ls) && (ls[from].blank() || ls[from].comment()) {
			from++
		}
		if from == len(ls) {
			return fail(ls[0].n, "an empty step")
		}
		text, col = ls[from].text, ls[from].indent
		from++
	}
	if col <= dash {
		return fail(ls[0].n, "a step that is not a mapping")
	}
	type entry struct {
		n     int
		k, v  string
		under []line
	}
	var entries []entry
	k, v, ok := key(text)
	if !ok {
		return fail(ls[from-1].n, "a step that is not a mapping")
	}
	entries = append(entries, entry{n: ls[from-1].n, k: k, v: v})
	for i := from; i < len(ls); i++ {
		l := ls[i]
		switch {
		case inBlock[i] || l.blank() || l.comment():
			entries[len(entries)-1].under = append(entries[len(entries)-1].under, l)
		case l.indent > col:
			entries[len(entries)-1].under = append(entries[len(entries)-1].under, l)
		case l.indent < col:
			return fail(l.n, "a line outside the step's keys")
		default:
			k, v, ok := key(l.text)
			if !ok {
				return fail(l.n, "a line that is not a key")
			}
			entries = append(entries, entry{n: l.n, k: k, v: v})
		}
	}
	for _, e := range entries {
		switch e.k {
		case "<<":
			return fail(e.n, "a merge key is not modeled")
		case "run":
			if s.HasRun {
				return fail(e.n, "a second run key")
			}
			s.HasRun = true
			run, err := scalar(e.v, e.under, col)
			if err != nil {
				return fail(e.n, "%v", err)
			}
			s.Run = run
		case "shell":
			sh, err := scalar(e.v, e.under, col)
			if err != nil {
				return fail(e.n, "%v", err)
			}
			s.Shell = strings.TrimSpace(sh)
		case "working-directory":
			s.Hands = append(s.Hands, "sets working-directory, which moves where scripts/ resolves")
		case "env":
			if v := bare(e.v); v != "" && !strings.HasPrefix(v, "#") {
				s.Hands = append(s.Hands, "has an env not written as a mapping, which could set anything")
				break
			}
			// Only the env's own keys, at its first line's indent: a deeper
			// line is a value's text.
			at := -1
			for _, l := range e.under {
				if l.blank() || l.comment() {
					continue
				}
				if at < 0 {
					at = l.indent
				}
				if k, _, ok := key(l.text); ok && l.indent == at && shellVar(k) {
					s.Hands = append(s.Hands, fmt.Sprintf("sets %s, which bash reads as code or options", k))
				}
			}
		default:
			if strings.EqualFold(e.k, "run") || strings.EqualFold(e.k, "shell") {
				return fail(e.n, "the key %q is not modeled", e.k)
			}
		}
	}
	return s
}

// scalar reads a value written inline or as a literal or folded block under
// a key at col.
func scalar(v string, under []line, col int) (string, error) {
	if m := blockHeader.FindStringSubmatch(v); m != nil {
		switch {
		case m[3] != "":
			return "", errors.New("a block with an indent indicator is not modeled")
		case m[2] != "" && m[4] != "":
			return "", errors.New("a block header with two chomping indicators")
		}
		lines, err := blockScalar(under, col)
		if err != nil {
			return "", err
		}
		if m[1] == ">" {
			return fold(lines), nil
		}
		return strings.Join(lines, "\n") + "\n", nil
	}
	for _, l := range under {
		if !l.blank() && !l.comment() {
			return "", errors.New("a value over several lines is not modeled")
		}
	}
	switch {
	case v == "":
		return "", nil
	case v[0] == '\'':
		return singleQuoted(v)
	case v[0] == '"':
		return doubleQuoted(v)
	case strings.ContainsRune("*&!{[|>%@`", rune(v[0])):
		return "", fmt.Errorf("a value opening with %q is not modeled", v[0])
	}
	if i := strings.Index(v, " #"); i >= 0 {
		v = v[:i]
	}
	return strings.TrimSpace(v), nil
}

// blockScalar reads a block scalar's lines, removing the indent its first
// non-blank line sets, trailing blank lines dropped. A comment less indented
// than the block's text ends it, and only blank lines and comments may
// follow.
func blockScalar(under []line, col int) ([]string, error) {
	indent := -1
	ended := false
	var out []string
	for _, l := range under {
		switch {
		case l.blank():
			out = append(out, "")
			continue
		case ended && l.comment():
			continue
		case l.comment() && (l.indent <= col || indent >= 0 && l.indent < indent):
			ended = true
			continue
		case ended:
			return nil, fmt.Errorf("line %d: text after the comment that ended its block", l.n)
		}
		if indent < 0 {
			indent = l.indent
		}
		if l.indent < indent || l.indent <= col {
			return nil, fmt.Errorf("line %d: less indented than its block", l.n)
		}
		out = append(out, l.raw[indent:])
	}
	for len(out) > 0 && out[len(out)-1] == "" {
		out = out[:len(out)-1]
	}
	return out, nil
}

// fold joins a folded block's lines as YAML does: a break between two lines
// at the block's indent becomes a space, blank lines between them one break
// each, and a line indented further, by a space or a tab, keeps the break
// on either side of it besides.
func fold(lines []string) string {
	further := func(l string) bool { return l[0] == ' ' || l[0] == '\t' }
	var b strings.Builder
	prev, blanks := "", 0
	for _, l := range lines {
		if l == "" {
			blanks++
			continue
		}
		switch {
		case prev == "":
		case further(prev) || further(l):
			blanks++
		case blanks == 0:
			b.WriteString(" ")
		}
		b.WriteString(strings.Repeat("\n", blanks))
		b.WriteString(l)
		prev, blanks = l, 0
	}
	return b.String() + "\n"
}

func singleQuoted(v string) (string, error) {
	var b strings.Builder
	for i := 1; i < len(v); i++ {
		if v[i] != '\'' {
			b.WriteByte(v[i])
			continue
		}
		if i+1 < len(v) && v[i+1] == '\'' {
			b.WriteByte('\'')
			i++
			continue
		}
		return b.String(), rest(v[i+1:])
	}
	return "", errors.New("an unclosed single-quoted value")
}

func doubleQuoted(v string) (string, error) {
	var b strings.Builder
	for i := 1; i < len(v); i++ {
		switch v[i] {
		case '"':
			return b.String(), rest(v[i+1:])
		case '\\':
			if i+1 == len(v) {
				return "", errors.New("an unclosed double-quoted value")
			}
			i++
			switch v[i] {
			case '\\', '"', '/':
				b.WriteByte(v[i])
			case 'n':
				b.WriteByte('\n')
			case 't':
				b.WriteByte('\t')
			default:
				return "", fmt.Errorf("the escape %q is not modeled", v[i-1:i+1])
			}
		default:
			b.WriteByte(v[i])
		}
	}
	return "", errors.New("an unclosed double-quoted value")
}

// rest refuses text after a closing quote or bracket other than a comment.
func rest(s string) error {
	if t := strings.TrimSpace(s); t != "" && !strings.HasPrefix(t, "#") {
		return errors.New("text after a quoted value or flow list is not modeled")
	}
	return nil
}

// expr stands in for a ${{ }} expression, which GitHub fills in before the
// shell reads the block.
const expr = "__github_expression__"

var shells = map[string]bool{"sh": true, "bash": true, "/bin/sh": true, "/bin/bash": true}

// shellNames are the shells a script handed one as an argument could run
// code under, matched on the argument's last path element.
var shellNames = map[string]bool{"sh": true, "bash": true, "dash": true, "zsh": true, "ksh": true, "mksh": true, "fish": true, "pwsh": true}

var (
	// shellOption is a shell option that runs no code of its own: -c, -i
	// and --rcfile would.
	shellOption = regexp.MustCompile(`^(-[euvx]+|-[euvx]*o|--noprofile|--norc)$`)
	// optionName is what may follow -o.
	optionName = regexp.MustCompile(`^[a-z]+$`)
)

// shellRead reports whether a step's shell value is bash or sh alone, or
// one of them with options that run no code before the {0} GitHub fills in.
func shellRead(v string) bool {
	w := strings.Fields(v)
	if len(w) == 0 || !shells[w[0]] {
		return false
	}
	if len(w) == 1 {
		return true
	}
	if w[len(w)-1] != "{0}" {
		return false
	}
	for i := 1; i < len(w)-1; i++ {
		if !shellOption.MatchString(w[i]) {
			return false
		}
		if strings.HasSuffix(w[i], "o") {
			i++
			if i >= len(w)-1 || !optionName.MatchString(w[i]) {
				return false
			}
		}
	}
	return true
}

// literal is the text w spells when it is plain or quoted text that expands
// nothing. A backslash, or a $'...' or $"..." quote, makes it no literal.
func literal(w *syntax.Word) (string, bool) {
	var b strings.Builder
	for _, p := range w.Parts {
		switch p := p.(type) {
		case *syntax.Lit:
			b.WriteString(p.Value)
		case *syntax.SglQuoted:
			if p.Dollar {
				return "", false
			}
			b.WriteString(p.Value)
		case *syntax.DblQuoted:
			if p.Dollar {
				return "", false
			}
			for _, q := range p.Parts {
				l, ok := q.(*syntax.Lit)
				if !ok {
					return "", false
				}
				b.WriteString(l.Value)
			}
		default:
			return "", false
		}
	}
	if strings.Contains(b.String(), `\`) {
		return "", false
	}
	return b.String(), true
}

// script reports whether w names a script under scripts/. A ${{ }}
// expression in the path is not one: GitHub writes its value into the
// command block before the shell reads it.
func script(w *syntax.Word) bool {
	p, ok := literal(w)
	p = strings.TrimPrefix(p, "./")
	return ok && !strings.Contains(p, expr) && strings.HasPrefix(p, "scripts/") && len(p) > len("scripts/") && path.Clean(p) == p
}

// judge names the ways a step breaks the rule, stopping at the first of an
// unmodeled step, a shell it does not read and a block that does not parse
// or passes the parsing limit.
// What a step hands its command is judged whether it has a run key or not,
// since an action may run bash too.
func judge(s Step) []string {
	if s.Err != nil {
		return []string{s.Err.Error()}
	}
	var why []string
	seen := map[string]bool{}
	say := func(format string, args ...any) {
		if m := fmt.Sprintf(format, args...); !seen[m] {
			seen[m] = true
			why = append(why, m)
		}
	}
	for _, h := range s.Hands {
		say("%s", h)
	}
	if !s.HasRun {
		return why
	}
	if s.Shell != "" && !shellRead(s.Shell) {
		say("runs under %q; only bash or sh is read, alone or with only -e, -u, -v, -x, -o <name>, --noprofile or --norc and then {0}", s.Shell)
		return why
	}
	f, err := shellparse.Parse(ghExpr.ReplaceAllString(s.Run, expr))
	if err != nil {
		say("its command block does not parse as shell: %v", err)
		return why
	}
	called := false
	syntax.Walk(f, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.IfClause:
			say("holds an if")
		case *syntax.CaseClause:
			say("holds a case")
		case *syntax.ForClause:
			if n.Select {
				say("holds a select")
			} else {
				say("holds a for")
			}
		case *syntax.WhileClause:
			if n.Until {
				say("holds an until")
			} else {
				say("holds a while")
			}
		case *syntax.CallExpr:
			if len(n.Args) == 0 {
				break
			}
			called = true
			name, _ := literal(n.Args[0])
			var args []*syntax.Word
			isScript := true
			switch {
			case script(n.Args[0]):
				args = n.Args[1:]
			case shells[name] && len(n.Args) > 1 && script(n.Args[1]):
				args = n.Args[2:]
			default:
				isScript = false
			}
			if isScript {
				for _, a := range args {
					if l, ok := literal(a); ok && (l == "-c" || shellNames[path.Base(l)]) {
						say("passes %q to its script, which could run it as shell code", l)
					}
				}
				break
			}
			switch {
			case strings.Contains(name, expr):
				say("calls a ${{ }} expression, not a script under scripts/")
			case name == "":
				say("calls a command named at run time, not a script under scripts/")
			default:
				say("calls %q, not a script under scripts/", name)
			}
		case *syntax.DeclClause:
			say("holds the %s builtin, not a script call", n.Variant.Value)
		case *syntax.TestClause:
			say("holds a [[ ]] test, not a script call")
		case *syntax.ArithmCmd:
			say("holds a (( )) expression, not a script call")
		case *syntax.LetClause:
			say("holds a let, not a script call")
		case *syntax.FuncDecl:
			say("holds a function definition, not a script call")
		case *syntax.CoprocClause:
			say("holds a coproc, not a script call")
		case *syntax.TimeClause:
			say("holds a time, not a script call")
		case *syntax.TestDecl:
			say("holds a test declaration, not a script call")
		}
		return true
	})
	if !called {
		say("its command block calls no script")
	}
	return why
}

// touched returns the head steps the change touched: each one whose text the
// base does not hold, a repeat beyond the base's count included.
func touched(head, base []Step) []Step {
	have := map[string]int{}
	for _, s := range base {
		have[s.Text]++
	}
	var out []Step
	for _, s := range head {
		if have[s.Text] > 0 {
			have[s.Text]--
			continue
		}
		out = append(out, s)
	}
	return out
}

// Check judges the steps a change touched in one workflow file; base is the
// file before the change, nil when the change adds it. A base the subset
// cannot read leaves every head step touched.
func Check(head, base []byte) ([]Finding, error) {
	if base != nil && bytes.Equal(head, base) {
		return nil, nil
	}
	hs, err := Steps(head)
	if err != nil {
		return nil, err
	}
	var bs []Step
	if base != nil {
		if bs, err = Steps(base); err != nil {
			bs = nil
		}
	}
	var out []Finding
	for _, s := range touched(hs, bs) {
		if why := judge(s); len(why) > 0 {
			out = append(out, Finding{Line: s.Line, What: strings.Join(why, "; ")})
		}
	}
	return out, nil
}
