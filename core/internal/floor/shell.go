package floor

import (
	"bytes"
	"errors"
	"maps"
	"path"
	"regexp"
	"slices"
	"strings"

	"mvdan.cc/sh/v3/syntax"

	"github.com/inkatze/planwright/core/internal/shellparse"
)

const maxShellDepth = 6

// word is one shell word. lit is false when an expansion, a glob or a brace
// group decides its value; text then keeps the readable parts.
type word struct {
	text string
	lit  bool
}

func lits(ss ...string) []word {
	out := make([]word, len(ss))
	for i, s := range ss {
		out[i] = word{s, true}
	}
	return out
}

// hits collects findings.
type hits struct {
	out       []Hit
	protected []string
	cwd       string
	paths     map[string]string
	targets   []string
	// addressees are where the caller placed a messaging call's addressees.
	addressees map[string]string
	// moved is set once the command may change what a path means: its
	// directory, its home, or the links on disk.
	moved bool
	// policy and branch are the session's: the merge settings it runs under
	// and the unit branch its row names.
	policy map[string]string
	branch string
	// elsewhere is set while an act is judged that may land in a repository
	// other than the session's own, where its branch name is another branch;
	// repoMoved once the command may change which repository git acts on.
	elsewhere, repoMoved bool
	// place is where the command being judged runs, and vars the variables the
	// script it is in gives one literal value.
	place place
	// wanders says the script the command is in changes directory.
	wanders bool
	vars    variables
	// rounds counts the readings loops have added to the call.
	rounds int
	// mixed are the words of the command being judged that a variable's value
	// is only a part of.
	mixed map[string]bool
	// limited is set once text judged passed the parsing limit.
	limited bool
}

// elsewhereIf judges an act that, when cond holds, may land in a repository
// other than the session's own.
func (h *hits) elsewhereIf(cond bool, judge func()) {
	prev := h.elsewhere
	h.elsewhere = prev || cond
	judge()
	h.elsewhere = prev
}

// home reports a directory word that names the session's own checkout: the
// directory the call runs in, as . or as its path. cd and git -C share it,
// so they agree; a directory inside the checkout may be another repository.
// A word that climbs with .. may pass through a link, so it is never home.
func (h *hits) home(d word) bool {
	if slices.Contains(strings.Split(d.text, "/"), "..") {
		return false
	}
	clean := path.Clean(d.text)
	return d.lit && (clean == "." || h.cwd != "" && clean == path.Clean(h.cwd))
}

func (h *hits) deny(c Class, reason string) { h.out = append(h.out, Hit{c, true, reason}) }
func (h *hits) ask(c Class, reason string)  { h.out = append(h.out, Hit{c, false, reason}) }

// unsure asks about a call the floor cannot read far enough, naming each kind
// of act it may be.
func (h *hits) unsure(reason string, kinds ...Class) {
	h.ask(ClassUnresolved, reason)
	for _, k := range kinds {
		h.ask(k, reason)
	}
}

// shell judges every command in src, nested ones included.
func (h *hits) shell(src string, depth int) {
	if depth > maxShellDepth {
		h.unsure("the command nests shells too deeply to read", Kinds...)
		return
	}
	f, err := shellparse.Parse(src)
	if errors.Is(err, shellparse.ErrLimit) {
		h.limited = true
		h.unsure("the command passes a parsing limit, so it cannot be worked out", Kinds...)
		return
	}
	if err != nil {
		h.unsure("the command does not parse as shell", Kinds...)
		return
	}
	from, outer, wanders := h.place, h.vars, h.wanders
	defer func() { h.place, h.vars, h.wanders = from, outer, wanders }()
	h.vars = variablesOf(f)
	syntax.Walk(f, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.CallExpr:
			for _, a := range n.Assigns {
				h.moved = h.moved || (a.Name != nil && movers[a.Name.Value])
				h.repoMoved = h.repoMoved || a.Name != nil && repoEnv[a.Name.Value]
			}
			h.each(n.Args, func() { h.moves(n.Args, depth) })
		case *syntax.DeclClause:
			h.moved = h.moved || !plainDecl(n)
			for _, a := range n.Args {
				h.repoMoved = h.repoMoved || a.Name != nil && repoEnv[a.Name.Value]
			}
		}
		return true
	})
	places := h.places(f)
	syntax.Walk(f, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.Stmt:
			at, known := places[n]
			if !known {
				at = adriftPlace
			}
			h.place = at
			for _, r := range n.Redirs {
				if r.Word == nil {
					h.redirect(r)
					continue
				}
				h.each([]*syntax.Word{r.Word}, func() { h.redirect(r) })
			}
		case *syntax.ParamExp:
			switch {
			case n.Param != nil && tokenVars[n.Param.Value] && !listsNames(n):
				h.deny(ClassSecret, "the command reads a forge token variable")
			case n.Param != nil && commandTables[n.Param.Value] && n.Exp != nil && (n.Exp.Op == syntax.AssignUnset || n.Exp.Op == syntax.AssignUnsetOrNull):
				h.unsure(tableReason, Kinds...)
			case n.Excl && !listsNames(n):
				h.unsure("an indirect expansion reads a variable it names at run time, which may hold a forge token", ClassSecret)
			}
		case *syntax.Assign:
			if n.Name != nil && tokenVars[n.Name.Value] {
				h.deny(ClassSecret, "the command sets a forge token variable")
			}
			named := n.Name != nil && commandTables[n.Name.Value] && (n.Index != nil || n.Array != nil)
			if named || n.Name == nil && n.Value != nil && namesTable(toWord(n.Value)) {
				h.unsure(tableReason, Kinds...)
			}
		case *syntax.CallExpr:
			for _, a := range n.Assigns {
				if a.Name != nil && (configEnv(a.Name.Value) && !inertValue(a.Name.Value, a.Value) || a.Name.Value == "ENV" && startsShell(n.Args)) {
					h.unsure("an environment assignment injects configuration or a program", Kinds...)
				}
			}
			h.each(n.Args, func() {
				for _, words := range h.readings(n.Args) {
					outer := h.mixed
					h.mixed = words.mixed
					if isTest(n.Args) {
						words.words[0].lit = true
					}
					h.command(words.words, depth)
					h.mixed = outer
				}
			})
		case *syntax.FuncDecl:
			if n.Name != nil && n.Name.Value == "[" {
				h.unsure("a function takes the name of the test command", Kinds...)
			}
		case *syntax.DeclClause:
			named, printing, nameref := false, false, false
			for _, a := range n.Args {
				if a.Name == nil {
					if a.Value != nil {
						w := toWord(a.Value)
						flags := strings.HasPrefix(w.text, "-") && !strings.HasPrefix(w.text, "--")
						printing = printing || !w.lit || flags && strings.Contains(w.text, "p")
						nameref = nameref || n.Variant.Value != "export" && n.Variant.Value != "readonly" && (!w.lit || flags && strings.Contains(w.text, "n"))
					}
					continue
				}
				named = true
				if nameref {
					v := word{}
					if a.Value != nil {
						v = toWord(a.Value)
					}
					switch {
					case a.Value == nil || !v.lit:
						h.unsure(n.Variant.Value+" -n makes a name for a variable the floor cannot read, which may hold a forge token", ClassSecret)
					case tokenVars[v.text]:
						h.deny(ClassSecret, n.Variant.Value+" -n names a forge token variable")
					}
				}
				if configEnv(a.Name.Value) && !inertValue(a.Name.Value, a.Value) || a.Name.Value == "ENV" {
					h.unsure("an exported variable injects configuration or a program", Kinds...)
				}
				if printing && a.Naked && tokenVars[a.Name.Value] {
					h.deny(ClassSecret, n.Variant.Value+" prints a forge token variable")
				}
			}
			if !named && n.Variant.Value != "local" {
				h.ask(ClassSecret, n.Variant.Value+" prints every variable, which may hold a forge token")
			}
		}
		return true
	})
}

// moves notes what a command changes of where a later path or repository name
// leads.
func (h *hits) moves(args []*syntax.Word, depth int) {
	remote := false
	// lead is where the command's own name comes: after builtin, command and
	// their options, which run cd as the shell's own.
	lead := 0
	for i, a := range args {
		written := toWord(a)
		w := written
		if h.vars.any() {
			w = h.within(a)
		}
		// The outermost script's own cd is followed; one in text it runs may
		// move it where no statement of the script shows.
		followed := i == lead && w.lit && (depth == 0 && dirBuiltins[w.text] || h.still(w.text, args[i+1:]))
		h.moved = h.moved || !followed && w.text != "" && (movers[progName(written.text)] || movers[progName(w.text)]) ||
			strings.HasPrefix(w.text, "--chdir") || w.text == "-C"
		if i == lead {
			switch {
			case i > 0 && (w.text == "-v" || w.text == "-V"):
				// command -v only names what it is given.
			case w.text == "builtin" || w.text == "command" || i > 0 && strings.HasPrefix(w.text, "-"):
				lead++
			case dirBuiltins[w.text]:
				h.repoMoved = h.repoMoved || len(args) != i+2 || !h.home(toWord(args[i+1]))
			}
		}
		// A remote given another address is another repository under the same
		// name: its configuration key, or git remote's verbs for it.
		t := strings.ToLower(w.text)
		h.repoMoved = h.repoMoved || remoteURL.MatchString(t) || w != written && remoteURL.MatchString(strings.ToLower(written.text)) ||
			remote && (t == "set-url" || t == "add" || t == "rename")
		remote = remote || t == "remote"
	}
}

// still reports a command of movers that, in the form given, changes nothing of
// what a later path means.
func (h *hits) still(name string, args []*syntax.Word) bool {
	words := make([]word, 0, len(args))
	for _, a := range args {
		if h.doubts(a) {
			return false
		}
		words = append(words, h.within(a))
	}
	switch name {
	case "cp":
		_, plain := plainCopy(words)
		return plain
	case "read":
		return readsPlainNames(words)
	}
	return false
}

// readsPlainNames reports a read into variables the script alone gives meaning
// to. An option the shells disagree on is not followed, and every word is taken
// for a name, since an option's value in one shell is a name in another.
func readsPlainNames(args []word) bool {
	return !slices.ContainsFunc(args, func(a word) bool {
		if opts, ok := strings.CutPrefix(a.text, "-"); ok && a.lit {
			opts = strings.TrimLeft(opts, "rse")
			return opts != "" && opts != "a" && strings.IndexByte("ptnNdui", opts[0]) < 0
		}
		return !a.lit || strings.Contains(a.text, "[") || setsMeaning(leadingName.FindString(a.text))
	})
}

var leadingName = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*`)

// The limits on reading loops: items in one, readings of one command, and
// readings all the loops of a call may add.
const (
	maxItems     = 16
	maxRounds    = 64
	maxAllRounds = 1024
)

// each runs judge once for every item of each loop variable the words read, or
// once with the variables unread where that passes a limit.
func (h *hits) each(words []*syntax.Word, judge func()) {
	if len(h.vars.loops) == 0 {
		judge()
		return
	}
	var names []string
	rounds := 1
	for _, w := range words {
		for _, n := range namesIn(w) {
			if items := h.vars.loops[n]; items != nil && !slices.Contains(names, n) {
				names = append(names, n)
				rounds *= len(items)
			}
		}
	}
	if len(names) == 0 || rounds > maxRounds || h.rounds+rounds > maxAllRounds {
		judge()
		return
	}
	h.rounds += rounds
	outer := h.vars
	defer func() { h.vars = outer }()
	h.vars.values = maps.Clone(outer.values)
	var step func(i int)
	step = func(i int) {
		if i == len(names) {
			judge()
			return
		}
		for _, v := range h.vars.loops[names[i]] {
			h.vars.values[names[i]] = v
			step(i + 1)
		}
	}
	step(0)
}

// fill is a word that is one variable read as the value the script gives it.
func (h *hits) fill(w *syntax.Word) word {
	if name, quoted, ok := simpleParam(w); ok {
		if v, known := h.vars.alone[name]; known && whole(v, quoted) {
			return word{v, true}
		}
	}
	return toWord(w)
}

// whole reports a value the shell gives a command unchanged: unquoted, it
// splits the value and expands its globs.
func whole(v string, quoted bool) bool { return quoted || !strings.ContainsAny(v, " \t\n*?[") }

// within is a word with each variable in it the script gives one literal value
// read as that value, the rest left as written.
func (h *hits) within(w *syntax.Word) word {
	if !h.vars.any() {
		return toWord(w)
	}
	start := true
	return readWord(w, func(p *syntax.ParamExp, quoted bool) (string, bool) {
		first := start
		start = false
		if !plainParam(p) {
			return "", false
		}
		v, known := h.vars.values[p.Param.Value]
		// A home a value opens with is one only where it opens the word.
		return v, known && whole(v, quoted) && (first && opens(w, p) || !strings.HasPrefix(v, "~"))
	})
}

// opens reports whether the word begins with the expansion p.
func opens(w *syntax.Word, p *syntax.ParamExp) bool {
	part := w.Parts[0]
	if q, ok := part.(*syntax.DblQuoted); ok && len(q.Parts) > 0 {
		part = q.Parts[0]
	}
	return part == syntax.WordPart(p)
}

// reading is one way a command's words may read.
type reading struct {
	words []word
	mixed map[string]bool
}

// readings are the ways a command's words may read, each judged on its own, so
// one never hides an act another shows: with the values the script gives its
// variables and, where a value may not be what the command is given, with only
// the words that are one variable filled, and as written.
func (h *hits) readings(args []*syntax.Word) []reading {
	n := len(args)
	if !h.vars.any() {
		words := make([]word, 0, n)
		for _, a := range args {
			words = append(words, toWord(a))
		}
		return []reading{{words, nil}}
	}
	filled, inside, written := make([]word, n), make([]word, n), make([]word, n)
	mixed := map[string]bool{}
	doubt := false
	for i, a := range args {
		filled[i], inside[i], written[i] = h.fill(a), h.within(a), toWord(a)
		if filled[i] == written[i] && inside[i] != written[i] {
			mixed[inside[i].text] = true
		}
		doubt = doubt || h.doubts(a)
	}
	for i := range args {
		if filled[i] == inside[i] {
			delete(mixed, inside[i].text)
		}
	}
	out := []reading{{inside, mixed}}
	if doubt {
		out = append(out, reading{filled, nil}, reading{written, nil})
	}
	return out
}

// doubts reports a word holding a variable whose value the command may not be
// given as the script spells it.
func (h *hits) doubts(w *syntax.Word) bool {
	if !h.vars.any() {
		return false
	}
	doubt := false
	check := func(p *syntax.ParamExp, quoted bool) (string, bool) {
		if !plainParam(p) {
			return "", false
		}
		name := p.Param.Value
		v, known := h.vars.values[name]
		_, alone := h.vars.alone[name]
		doubt = doubt || (known || alone) && (h.vars.opaque || !known || h.vars.changed[name] ||
			!quoted && (h.vars.splits.in(v) || strings.Contains(v, "(") || v == "" && len(w.Parts) == 1))
		return "", false
	}
	readWord(w, check)
	return doubt
}

// separators are the characters a script sets the shell to split words at, or
// any when it does not spell them.
type separators struct {
	chars string
	any   bool
}

func (s separators) in(v string) bool { return v != "" && (s.any || strings.ContainsAny(v, s.chars)) }

// separatorsOf reads each value a script gives IFS, but the one a read command
// takes for itself.
func separatorsOf(f *syntax.File) separators {
	var out separators
	own := map[*syntax.Assign]bool{}
	set, uses := 0, 0
	syntax.Walk(f, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.CallExpr:
			if len(n.Args) > 0 && toWord(n.Args[0]) == (word{"read", true}) {
				for _, a := range n.Assigns {
					own[a] = true
				}
			}
		case *syntax.Assign:
			if n.Name == nil || n.Name.Value != "IFS" {
				break
			}
			set++
			if own[n] {
				break
			}
			v := word{}
			if n.Value != nil {
				v = toWord(n.Value)
			}
			out.chars += v.text
			out.any = out.any || !v.lit
		case *syntax.ParamExp:
			if plainParam(n) && n.Param.Value == "IFS" {
				set++
			}
		case *syntax.Lit:
			for _, id := range identifier.FindAllString(n.Value, -1) {
				if id == "IFS" {
					uses++
				}
			}
		}
		return true
	})
	out.any = out.any || uses > set
	return out
}

// builtinArgs is a command past builtin, command and their options, which run
// what follows as the shell's own; none for one that only names it.
func builtinArgs(args []word) []word {
	for len(args) > 0 && (args[0].text == "builtin" || args[0].text == "command") {
		args = args[1:]
		for len(args) > 0 && strings.HasPrefix(args[0].text, "-") {
			if args[0].text != "--" && strings.ContainsAny(args[0].text, "vV") {
				return nil
			}
			args = args[1:]
		}
	}
	return args
}

// listsNames reports a ${!...} that reads no value: the names sharing a
// prefix (${!p*}) or an array's keys (${!a[@]}, ${!a[*]}). With any other
// subscript it is an indirect expansion through that element.
func listsNames(n *syntax.ParamExp) bool {
	if !n.Excl {
		return false
	}
	if n.Names != 0 {
		return true
	}
	w, ok := n.Index.(*syntax.Word)
	return ok && (w.Lit() == "@" || w.Lit() == "*")
}

// remoteURL is a remote's fetch or push address as a configuration key, in
// lower case, alone or with its value, after -c or not.
var remoteURL = regexp.MustCompile(`^(?:-c)?remote\..*\.(?:push)?url(?:=|$)`)

// repoEnv are the variables that point git or gh at another repository: gh
// fills {owner}/{repo} from GH_REPO and reaches the host GH_HOST names.
var repoEnv = wordSet(`GIT_DIR GIT_COMMON_DIR GH_REPO GH_HOST`)

// tokenVars are the environment variables gh, git and Copilot read a forge
// token from.
var tokenVars = wordSet(`GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN COPILOT_GITHUB_TOKEN`)

// envReaders are a program's reads of its environment by name: awk's
// ENVIRON, perl's %ENV, and jq's env and $ENV (a field named env, a variable
// named $env and the word in a string are none). Every mention of the
// environment must be one of these with a literal name.
var envReaders = map[string]struct{ mention, read *regexp.Regexp }{
	"awk":  {regexp.MustCompile(`ENVIRON`), regexp.MustCompile(`^ENVIRON\s*\[\s*"([A-Za-z_][A-Za-z0-9_]*)"\s*\]`)},
	"perl": {regexp.MustCompile(`\bENV\b`), regexp.MustCompile(`^ENV\s*\{\s*(?:"|')?([A-Za-z_][A-Za-z0-9_]*)(?:"|')?\s*\}`)},
	"jq": {regexp.MustCompile(`\$ENV\b|(?:^|[^.\w$"])env\b`),
		regexp.MustCompile(`^(?:\$ENV|[^.\w$"]?env)\s*(?:\.\s*"?([A-Za-z_][A-Za-z0-9_]*)"?|\[\s*"([A-Za-z_][A-Za-z0-9_]*)"\s*\])`)},
}

// shellVar is a variable as a shell format names it.
var shellVar = regexp.MustCompile(`\$\{?([A-Za-z_][A-Za-z0-9_]*)`)

// envsubst judges envsubst, which writes the environment into the text it is
// given: every variable, unless a format lists the ones it may.
func (h *hits) envsubst(args []word) {
	listed := false
	for _, a := range args {
		switch t := a.text; {
		case t == "-v" || t == "--variables" || t == "-h" || t == "--help" || t == "-V" || t == "--version":
			return // these print names or help, never a value
		case strings.HasPrefix(t, "-"):
		default:
			listed = true
			for _, m := range shellVar.FindAllStringSubmatch(t, -1) {
				if tokenVars[m[1]] {
					h.deny(ClassSecret, "envsubst writes a forge token variable into its output")
				}
			}
		}
	}
	if !listed {
		h.unsure("envsubst writes every environment variable into text the call does not show, which may hold a forge token", ClassSecret)
	}
}

// envReads judges the environment reads in an awk, perl or jq program's
// text: a token variable read by name is held, and a read by a name the text
// does not spell, or of the whole environment, asks.
func (h *hits) envReads(name string, args []word) {
	kind := ""
	switch {
	case name == "awk" || name == "gawk" || name == "mawk" || name == "nawk":
		kind = "awk"
	case perlName.MatchString(name):
		kind = "perl"
	case name == "jq" || name == "gojq":
		kind = "jq"
	case name == "envsubst":
		h.envsubst(args)
		return
	default:
		return
	}
	r := envReaders[kind]
	for _, a := range programTexts(kind, args) {
		code := a.text
		if kind == "jq" {
			code = jqCode(code)
		}
		for _, at := range r.mention.FindAllStringIndex(code, -1) {
			text := a.text[at[0]:]
			m := r.read.FindStringSubmatch(text)
			if kind == "perl" && (at[0] == 0 || a.text[at[0]-1] != '$') {
				m = nil
			}
			switch {
			case m == nil:
				h.unsure(name+" reads its environment by a name the call does not spell, which may hold a forge token", ClassSecret)
			case tokenVars[m[1]] || len(m) > 2 && tokenVars[m[2]]:
				h.deny(ClassSecret, name+" reads a forge token variable")
			}
		}
	}
}

// jqCode returns a jq program with what is not an environment read blanked,
// keeping every offset: a string's text (its interpolations stay code), and
// env as an object's key or as the shorthand {env} for .env.
func jqCode(src string) string {
	b := []byte(src)
	type scope struct {
		str   bool
		depth int
	}
	scopes := []scope{{}}
	for i := 0; i < len(b); i++ {
		top := &scopes[len(scopes)-1]
		c := b[i]
		if top.str {
			switch {
			case c == '\\' && i+1 < len(b) && b[i+1] == '(':
				b[i] = ' '
				i++
				scopes = append(scopes, scope{})
			case c == '\\':
				b[i] = ' '
				if i+1 < len(b) {
					i++
					b[i] = ' '
				}
			case c == '"':
				scopes = scopes[:len(scopes)-1]
			default:
				b[i] = ' '
			}
			continue
		}
		switch {
		case c == '"':
			scopes = append(scopes, scope{str: true})
		case c == '(':
			top.depth++
		case c == ')' && top.depth > 0:
			top.depth--
		case c == ')' && len(scopes) > 1:
			scopes = scopes[:len(scopes)-1]
		}
	}
	var open []byte
	for i := 0; i < len(b); i++ {
		switch c := b[i]; c {
		case '{', '[', '(':
			open = append(open, c)
		case '}', ']', ')':
			if len(open) > 0 {
				open = open[:len(open)-1]
			}
		}
		if !bytes.HasPrefix(b[i:], []byte("env")) || len(open) == 0 || open[len(open)-1] != '{' ||
			i > 0 && (b[i-1] == '.' || b[i-1] == '$' || isWordByte(b[i-1])) || i+3 < len(b) && isWordByte(b[i+3]) {
			continue
		}
		before := bytes.TrimRight(b[:i], " \t\r\n")
		after := bytes.TrimLeft(b[i+3:], " \t\r\n")
		if len(before) > 0 && (before[len(before)-1] == '{' || before[len(before)-1] == ',') &&
			len(after) > 0 && bytes.IndexByte([]byte(",}:"), after[0]) >= 0 {
			copy(b[i:i+3], "   ")
		}
	}
	return string(b)
}

func isWordByte(c byte) bool {
	return c == '_' || c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z'
}

// perlName is perl itself, with or without a version, and not the programs
// named after it (perldoc, perltidy).
var perlName = regexp.MustCompile(`^perl[0-9.]*$`)

// programTexts returns the arguments that are an awk, perl or jq program's
// own text: awk's -e and --source values, or else its first operand unless
// -f names a program file; perl's -e and -E values; jq's first operand
// unless -f names a filter file. Every other argument is an option's value
// or a file's name.
func programTexts(kind string, args []word) []word {
	var texts []word
	next := func(i int) []word {
		if i+1 < len(args) {
			return args[i+1 : i+2]
		}
		return nil
	}
	if kind == "jq" {
		for i := 0; i < len(args); i++ {
			t := args[i].text
			short := len(t) > 1 && t[0] == '-' && t[1] != '-'
			switch {
			case t == "--arg" || t == "--argjson" || t == "--slurpfile" || t == "--rawfile":
				i += 2
			case t == "--indent" || short && strings.IndexByte(t, 'L') == len(t)-1:
				i++ // -L's directory is the next word, unless it follows in this one
			case t == "--from-file" || short && strings.ContainsRune(t, 'f'):
				return nil
			case strings.HasPrefix(t, "-") && len(t) > 1:
			default:
				return args[i : i+1]
			}
		}
		return nil
	}
	if kind == "perl" {
		for i, a := range args {
			t := a.text
			if len(t) < 2 || t[0] != '-' || t[1] == '-' {
				continue
			}
			// A letter that takes the rest of its word as a value ends the bundle.
			for j := 1; j < len(t) && strings.IndexByte("iMmIxdDFCV", t[j]) < 0; j++ {
				if t[j] != 'e' && t[j] != 'E' {
					continue
				}
				if rest := t[j+1:]; rest != "" {
					texts = append(texts, word{rest, a.lit})
				} else {
					texts = append(texts, next(i)...)
				}
				break
			}
		}
		return texts
	}
	fromFile := false
	for i := 0; i < len(args); i++ {
		t := args[i].text
		source, attached := strings.CutPrefix(t, "--source=")
		switch {
		case t == "--":
			if len(texts) == 0 && !fromFile {
				texts = append(texts, next(i)...)
			}
			return texts
		case t == "-e" || t == "--source":
			texts = append(texts, next(i)...)
			i++
		case attached:
			texts = append(texts, word{source, args[i].lit})
		case t == "-f" || t == "--file" || t == "-E" || t == "--exec":
			fromFile = true
			i++
		case t == "-v" || t == "--assign" || t == "-F" || t == "--field-separator" || t == "-i" || t == "--include" ||
			t == "-l" || t == "--load":
			i++
		case strings.HasPrefix(t, "-f") && !strings.HasPrefix(t, "--"), strings.HasPrefix(t, "--file="):
			fromFile = true
		case strings.HasPrefix(t, "-") && len(t) > 1:
		default:
			if len(texts) == 0 && !fromFile {
				texts = append(texts, args[i])
			}
			return texts
		}
	}
	return texts
}

// variables are what a script says of its own.
type variables struct {
	// values are those it gives one literal value, and alone the ones of them
	// a top-level statement of nothing else assigns a text it spells.
	values, alone map[string]string
	// loops are those a for loop gives one spelled item after another.
	loops map[string][]string
	// opaque says the script runs text that may set any of them, changed
	// names those it may set by a name given in quotes, and splits holds the
	// characters it makes the shell split words at.
	opaque  bool
	changed map[string]bool
	splits  separators
}

func (v variables) any() bool { return len(v.values)+len(v.alone) > 0 }

// commandTables are the arrays a shell keeps its aliases and functions in, so
// that a value given to one gives a command name another meaning.
var commandTables = wordSet(`BASH_ALIASES aliases galiases saliases functions`)

const tableReason = "the command writes the table a shell reads its aliases or functions from, which may rename an act"

// namesTable reports a word that spells an element of one.
func namesTable(w word) bool {
	name, _, ok := strings.Cut(w.text, "[")
	return ok && commandTables[name]
}

// shellSets are the variables the shell sets or changes itself, whatever the
// script gave them.
var shellSets = wordSet(`_ PWD OLDPWD REPLY MAPFILE COPROC RANDOM SRANDOM SECONDS LINENO OPTARG OPTIND PIPESTATUS
DIRSTACK FUNCNAME GROUPS HISTCMD UID EUID PPID SHELLOPTS IFS`)

// namers are the builtins that set or unset a variable whose name they are
// given; printf and wait do with an option.
var namers = wordSet(`read mapfile readarray getopts unset let trap printf wait declare typeset local export readonly`)

// variablesOf reads a script's variables. One with a literal value is assigned
// exactly once anywhere, in a statement of the top level that surely runs
// before each use, and used only as a plain expansion. A name the script uses
// any other way (read K, for K in, unset K, printf -v K, an arithmetic
// assignment) may be set by that use, so it stays an expansion, as does every
// variable of a script that sources or evaluates other text by its own name.
func variablesOf(f *syntax.File) variables {
	out := variables{values: map[string]string{}, alone: map[string]string{}, changed: map[string]bool{}, splits: separatorsOf(f)}
	uses, quoted := map[string]int{}, map[string]bool{}
	reads := map[string][]syntax.Pos{}
	tainted := map[string]bool{}
	assigns, naming := false, false
	var names []*syntax.CallExpr
	var loops []*syntax.ForClause
	syntax.Walk(f, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.ForClause:
			loops = append(loops, n)
		case *syntax.Assign:
			assigns = true
		case *syntax.ParamExp:
			if n.Param != nil {
				reads[n.Param.Value] = append(reads[n.Param.Value], n.Pos())
				tainted[n.Param.Value] = tainted[n.Param.Value] || n.Exp != nil || n.Excl
			}
		case *syntax.Lit:
			for _, id := range identifier.FindAllString(n.Value, -1) {
				uses[id]++
			}
		case *syntax.SglQuoted:
			for _, id := range identifier.FindAllString(n.Value, -1) {
				quoted[id] = true
			}
		case *syntax.LetClause:
			naming = true
		case *syntax.DeclClause:
			naming = true
			for _, a := range n.Args {
				out.opaque = out.opaque || a.Name == nil && a.Value != nil && !toWord(a.Value).lit
			}
		case *syntax.CallExpr:
			if len(n.Args) > 0 {
				names = append(names, n)
			}
		}
		return true
	})
	for _, c := range names {
		if w := toWord(c.Args[0]); w.lit && evaluators[path.Base(w.text)] {
			out.opaque = true
			return out
		}
	}
	if !assigns && len(loops) == 0 {
		return out
	}
	var built []*syntax.Assign
	take := func(a *syntax.Assign, st *syntax.Stmt, alone, first bool, within uint) {
		if first {
			within = 0
		}
		if a.Name == nil || a.Append || a.Naked || a.Index != nil || a.Array != nil || a.Value == nil {
			return
		}
		name := a.Name.Value
		if tainted[name] || uses[name] != 1+len(reads[name]) ||
			slices.ContainsFunc(reads[name], func(p syntax.Pos) bool {
				return p.Offset() < st.End().Offset() || within > 0 && p.Offset() >= within
			}) {
			return
		}
		if w := toWord(a.Value); w.lit && alone {
			out.alone[name] = w.text
		}
		from := (&hits{vars: out}).within(a.Value)
		if home := strings.HasPrefix(from.text, "~"); !from.lit || shellSets[name] || strings.HasPrefix(name, "BASH") || home && !opensHome(a.Value, out.values) {
			return
		}
		out.values[name] = from.text
		built = append(built, a)
	}
	// walk follows a statement's && and || lists to the assignments in them.
	// One that runs only where others succeeded gives its value to the rest of
	// its own list, which ends at within, and to nothing after.
	var top *syntax.Stmt
	var walk func(st *syntax.Stmt, first bool, within uint)
	walk = func(st *syntax.Stmt, first bool, within uint) {
		if st.Background || st.Coprocess || st.Negated || len(st.Redirs) > 0 {
			return
		}
		switch c := st.Cmd.(type) {
		case *syntax.CallExpr:
			for _, a := range c.Assigns {
				if len(c.Args) == 0 {
					take(a, st, st == top, first, within)
				}
			}
		case *syntax.DeclClause:
			if plainDecl(c) {
				for _, a := range c.Args {
					take(a, st, false, first, within)
				}
			}
		case *syntax.BinaryCmd:
			switch c.Op {
			case syntax.OrStmt:
				walk(c.X, first, c.X.End().Offset())
			case syntax.AndStmt:
				if within == 0 {
					within = c.End().Offset()
				}
				walk(c.X, first, within)
				walk(c.Y, false, within)
			}
		}
	}
	for _, top = range f.Stmts {
		walk(top, true, 0)
	}
	h := &hits{vars: out}
	for _, c := range names {
		args := make([]word, 0, len(c.Args))
		for _, a := range c.Args {
			args = append(args, h.within(a))
		}
		if args = builtinArgs(args); len(args) == 0 || !args[0].lit {
			continue
		}
		out.opaque = out.opaque || evaluators[args[0].text]
		if !namers[args[0].text] {
			continue
		}
		naming = true
		out.opaque = out.opaque || setsAName(args) && slices.ContainsFunc(args[1:], func(a word) bool { return !a.lit })
	}
	for name := range quoted {
		out.changed[name] = out.changed[name] || naming
	}
	// A value is no surer than those it is built from.
	for _, a := range built {
		for _, n := range namesIn(a.Value) {
			out.changed[a.Name.Value] = out.changed[a.Name.Value] || out.changed[n]
		}
	}
	out.splits.any = out.splits.any || naming && quoted["IFS"]
	h.vars = out
	out.loops = map[string][]string{}
	for _, c := range loops {
		name, items := h.items(c)
		if items == nil || tainted[name] || uses[name] != 1+len(reads[name]) || setsMeaning(name) ||
			slices.ContainsFunc(reads[name], func(p syntax.Pos) bool {
				return p.Offset() < c.DoPos.Offset() || p.Offset() >= c.DonePos.Offset()
			}) || slices.ContainsFunc(names, func(c *syntax.CallExpr) bool { return h.runsItem(c, name, items) }) {
			continue
		}
		out.loops[name] = items
	}
	return out
}

// items gives a for loop's variable and the items the call spells for it, none
// where one is not a single word known from the call alone.
func (h *hits) items(c *syntax.ForClause) (string, []string) {
	it, ok := c.Loop.(*syntax.WordIter)
	if !ok || c.Select || it.Name == nil || len(it.Items) == 0 || len(it.Items) > maxItems {
		return "", nil
	}
	items := make([]string, 0, len(it.Items))
	for _, w := range it.Items {
		v := h.within(w)
		if !v.lit || h.doubts(w) || strings.HasPrefix(v.text, "~") && !opensHome(w, h.vars.values) {
			return "", nil
		}
		items = append(items, v.text)
	}
	return it.Name.Value, items
}

// setsMeaning reports a variable whose value changes what the shell or a
// program it runs does, beyond the words it is expanded in.
func setsMeaning(name string) bool {
	return shellSets[name] || strings.HasPrefix(name, "BASH") || movers[name] || configEnv(name) || repoEnv[name] || tokenVars[name] ||
		name == "PATH" || name == "ENV"
}

// runsItem reports a command whose own name an item may be, so that the shell
// may run a builtin by it: a name with a slash is always a program.
func (h *hits) runsItem(c *syntax.CallExpr, name string, items []string) bool {
	for _, a := range c.Args {
		if slices.Contains(namesIn(a), name) {
			at := *h
			at.vars.values = maps.Clone(h.vars.values)
			return slices.ContainsFunc(items, func(v string) bool {
				at.vars.values[name] = v
				return !strings.Contains(at.within(a).text, "/")
			})
		}
		if t := h.within(a).text; t != "builtin" && t != "command" && !strings.HasPrefix(t, "-") {
			return false
		}
	}
	return false
}

// setsAName reports whether a builtin of namers sets the variables its words
// name: printf and wait only with an option to.
func setsAName(args []word) bool {
	return args[0].text != "printf" && args[0].text != "wait" ||
		len(args) > 1 && (!args[1].lit || strings.HasPrefix(args[1].text, "-"))
}

// opensHome reports a value whose leading ~ is the home: one no quote keeps,
// or one a variable's value opens with.
func opensHome(w *syntax.Word, values map[string]string) bool {
	part := w.Parts[0]
	if l, ok := part.(*syntax.Lit); ok {
		return strings.HasPrefix(l.Value, "~")
	}
	if q, ok := part.(*syntax.DblQuoted); ok && len(q.Parts) > 0 {
		part = q.Parts[0]
	}
	p, ok := part.(*syntax.ParamExp)
	return ok && p.Param != nil && strings.HasPrefix(values[p.Param.Value], "~")
}

func namesIn(w *syntax.Word) []string {
	var out []string
	syntax.Walk(w, func(n syntax.Node) bool {
		if p, ok := n.(*syntax.ParamExp); ok && p.Param != nil {
			out = append(out, p.Param.Value)
		}
		return true
	})
	return out
}

// plainDecl reports a declaration that gives variables their values and no
// attribute, none of them one that changes what a later path means.
func plainDecl(n *syntax.DeclClause) bool {
	switch n.Variant.Value {
	case "export", "readonly", "declare", "typeset":
	default:
		return false
	}
	return len(n.Args) > 0 && !slices.ContainsFunc(n.Args, func(a *syntax.Assign) bool {
		return a.Name == nil || movers[a.Name.Value]
	})
}

var identifier = regexp.MustCompile(`[A-Za-z_][A-Za-z0-9_]*`)

// evaluators run text that can set a variable in the calling shell.
var evaluators = wordSet(`source . eval`)

// simpleParam names the variable a word is, when the word is nothing but a
// plain expansion of one, and says whether it is double-quoted.
func simpleParam(w *syntax.Word) (name string, quoted, ok bool) {
	if len(w.Parts) != 1 {
		return "", false, false
	}
	part := w.Parts[0]
	if q, isQ := part.(*syntax.DblQuoted); isQ && len(q.Parts) == 1 {
		part, quoted = q.Parts[0], true
	}
	p, isP := part.(*syntax.ParamExp)
	if !isP || !plainParam(p) {
		return "", false, false
	}
	return p.Param.Value, quoted, true
}

// plainParam reports an expansion that is a variable's value and no more.
func plainParam(p *syntax.ParamExp) bool {
	return p.Param != nil && !p.Excl && !p.Length && !p.Width && p.Index == nil && p.Slice == nil &&
		p.Repl == nil && p.Names == 0 && p.Exp == nil
}

// dirBuiltins move the shell itself.
var dirBuiltins = wordSet(`cd pushd popd`)

// movers change what a later path in the same command means.
var movers = wordSet(`cd pushd popd chdir ln link cp mv rsync tar gtar bsdtar unzip cpio install read
mapfile readarray source . mount HOME CDPATH OLDPWD PWD`)

// configEnv reports a variable git or a shell reads configuration or a
// program to run from.
func configEnv(name string) bool {
	return strings.HasPrefix(name, "GIT_CONFIG") || programEnv[name] ||
		strings.HasPrefix(name, "LD_") || strings.HasPrefix(name, "DYLD_")
}

var programEnv = wordSet(`GIT_EXEC_PATH GIT_EDITOR GIT_SEQUENCE_EDITOR GIT_PAGER GIT_EXTERNAL_DIFF
GIT_SSH GIT_SSH_COMMAND GIT_ASKPASS SSH_ASKPASS GIT_PROXY_COMMAND GIT_TEMPLATE_DIR EDITOR VISUAL PAGER
BASH_ENV PS4 PROMPT_COMMAND`)

// inert are program values that run nothing beyond themselves: an editor
// that accepts what it is given, a pager that prints it.
var inert = wordSet(`true false : cat less more`)

// inertible are the variables whose value is a program to run; one that
// names a file or directory is never inert, since a session could write it.
var inertible = wordSet(`GIT_EDITOR GIT_SEQUENCE_EDITOR GIT_PAGER EDITOR VISUAL PAGER GIT_ASKPASS SSH_ASKPASS`)

// inertValue reports an assignment to a program variable whose value is
// empty or inert.
func inertValue(name string, w *syntax.Word) bool {
	if !inertible[name] {
		return false
	}
	if w == nil {
		return true
	}
	v := toWord(w)
	return v.lit && (v.text == "" || inert[v.text])
}

// startsShell reports a command that may start a shell, which sources the
// file ENV names when interactive: a shell, a wrapper, or a name that is an
// expansion.
func startsShell(args []*syntax.Word) bool {
	if len(args) == 0 {
		return false
	}
	w := toWord(args[0])
	name := progName(w.text)
	_, wrapped := wrappers[name]
	return !w.lit || shells[name] || wrapped || runners[name]
}

func (h *hits) redirect(r *syntax.Redirect) {
	switch r.Op.String() {
	case "<<", "<<-", "<<<":
		return
	case "<", "<&":
		if r.Word != nil {
			for _, w := range h.readings([]*syntax.Word{r.Word}) {
				h.credential(w.words[0], "a redirect")
			}
		}
		return
	}
	if r.Word == nil {
		h.unsure("a redirect has no readable target", ClassSecret)
		return
	}
	for _, w := range h.readings([]*syntax.Word{r.Word}) {
		outer := h.mixed
		h.mixed = w.mixed
		h.writeTarget(w.words[0], "a redirect")
		h.mixed = outer
	}
}

func toWord(w *syntax.Word) word { return readWord(w, nil) }

// isTest reports the test command by its other name: a lone [, which is no
// pattern, closed by a lone ].
func isTest(args []*syntax.Word) bool {
	return len(args) > 1 && args[0].Lit() == "[" && args[len(args)-1].Lit() == "]"
}

// readWord is a word with its quoting undone, each variable value names given
// that value.
func readWord(w *syntax.Word, value func(p *syntax.ParamExp, quoted bool) (string, bool)) word {
	out := word{lit: true}
	var b strings.Builder
	part := func(p syntax.WordPart, quoted bool) {}
	part = func(p syntax.WordPart, quoted bool) {
		switch p := p.(type) {
		case *syntax.Lit:
			s, plain := unescape(p.Value, quoted)
			b.WriteString(s)
			out.lit = out.lit && plain
		case *syntax.SglQuoted:
			if !p.Dollar {
				b.WriteString(p.Value)
				return
			}
			s, ok := ansiC(p.Value)
			b.WriteString(s)
			out.lit = out.lit && ok
		case *syntax.DblQuoted:
			for _, q := range p.Parts {
				part(q, true)
			}
		case *syntax.ParamExp:
			if value != nil {
				if v, known := value(p, quoted); known {
					b.WriteString(v)
					return
				}
			}
			out.lit = false
			name := ""
			if p.Param != nil {
				name = p.Param.Value
			}
			b.WriteString("$" + name)
		default:
			out.lit = false
			b.WriteString("$()")
		}
	}
	for _, p := range w.Parts {
		part(p, false)
	}
	out.text = b.String()
	return out
}

// unescape removes shell quoting backslashes from a literal part and reports
// whether the text is free of unquoted globs and brace groups.
func unescape(s string, quoted bool) (string, bool) {
	var b strings.Builder
	plain := true
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\\' && i+1 < len(s) {
			n := s[i+1]
			if n == '\n' {
				i++
				continue
			}
			if !quoted || strings.IndexByte("\\\"$`", n) >= 0 {
				b.WriteByte(n)
				i++
				continue
			}
		}
		if !quoted && strings.IndexByte("*?[", c) >= 0 {
			plain = false
		}
		if !quoted && c == '{' {
			rest := s[i:]
			if end := strings.IndexByte(rest, '}'); end < 0 || strings.ContainsAny(rest[:end], ",") || strings.Contains(rest[:end], "..") {
				plain = false
			}
		}
		b.WriteByte(c)
	}
	return b.String(), plain
}

// ansiC decodes the $'...' escapes it can; any other escape is unreadable.
func ansiC(s string) (string, bool) {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] != '\\' || i+1 >= len(s) {
			b.WriteByte(s[i])
			continue
		}
		i++
		switch s[i] {
		case 'n':
			b.WriteByte('\n')
		case 't':
			b.WriteByte('\t')
		case '\\', '\'', '"', '?':
			b.WriteByte(s[i])
		case 'x':
			v, n := 0, 0
			for n < 2 && i+1 < len(s) {
				d := strings.IndexByte("0123456789abcdef", s[i+1]|0x20)
				if d < 0 {
					break
				}
				v, n, i = v*16+d, n+1, i+1
			}
			if n == 0 {
				return b.String(), false
			}
			b.WriteByte(byte(v))
		default:
			return b.String(), false
		}
	}
	return b.String(), true
}

// wrappers run the command that follows their own options. The value lists
// the options that take an argument; positional counts the operands before
// the command.
var wrappers = map[string]struct {
	valued     string
	positional int
}{
	"command": {"", 0}, "builtin": {"", 0}, "exec": {"-a", 0}, "nohup": {"", 0},
	"setsid": {"", 0}, "time": {"-f -o", 0}, "nice": {"-n --adjustment", 0}, "ionice": {"-c -n", 0},
	"timeout": {"-k -s --signal --kill-after", 1}, "stdbuf": {"-i -o -e", 0},
	"sudo": {"-u -g -C -h -p -r -t -T -U -D -R", 0}, "doas": {"-u -C", 0},
	"caffeinate": {"-t -w", 0}, "chronic": {"", 0}, "unbuffer": {"", 0},
	"xargs": {"-I -i -n -P -L -d -s -E -a --arg-file --delimiter --max-args --max-procs --replace", 0},
	"flock": {"-w -E", 1}, "strace": {"-o -e -p", 0},
	"env": {"-u -C -S --unset --chdir --split-string", 0}, "busybox": {"", 0},
}

// runners run a program or text given as arguments, in forms not unwrapped.
// startsShell reads this list too, so the container clients stay in it though
// their own case judges their commands first.
var runners = wordSet(`watch parallel nsenter setpriv unshare chroot runuser su script ssh mosh at
batch crontab systemd-run tmux screen expect entr mapfile readarray complete compgen ltrace gdb
chpst softlimit daemonize start-stop-daemon firejail bwrap docker podman kubectl docker-compose
podman-compose proot fakeroot
npx bunx pnpx dlx iex invoke-expression invoke-command icm start-process saps`)

// runsPackages run a package's or a container's program by a subcommand.
var runsPackages = wordSet(`npm pnpm yarn bun cargo gem twine poetry uv mix hatch flit helm`)

// containerClient is the subcommands by which a client runs a program: a
// verb, or a group and its verb. groups are the groups among them.
type containerClient struct{ runs, groups map[string]bool }

// subcommands builds a client from its running subcommands, one per comma.
func subcommands(list string) containerClient {
	c := containerClient{map[string]bool{}, map[string]bool{}}
	for _, s := range strings.Split(list, ",") {
		f := strings.Fields(s)
		c.runs[strings.Join(f, " ")] = true
		if len(f) > 1 {
			c.groups[f[0]] = true
		}
	}
	return c
}

// containerClients run a program in a container, a pod or a machine by a
// subcommand: at once, when a container made now is started, when a compose
// file's services come up, or when a cluster runs a job, a deployment or a
// manifest the call does not show.
var containerClients = func() map[string]containerClient {
	engine := subcommands(`run, exec, create, attach, debug, container run, container exec, container create,
		container attach, compose run, compose exec, compose up, compose create, machine ssh, service create,
		service update, stack deploy, kube play, play kube`)
	compose := subcommands(`run, exec, up, create`)
	return map[string]containerClient{
		"docker": engine, "podman": engine, "docker-compose": compose, "podman-compose": compose,
		"kubectl": subcommands(`run, exec, debug, attach, apply, replace, patch, edit, create job,
			create cronjob, create deployment`),
	}
}()

// containerValued are the options before a subcommand that take the next
// word as their value, and containerFlags those that take none.
var (
	containerValued = wordSet(`--config -c --context -H --host -l --log-level --tlscacert --tlscert --tlskey
--connection --url --identity --root --runroot --storage-driver --storage-opt --tmpdir --runtime -n --namespace
--kubeconfig -s --server --cluster --user --token --as --as-group --request-timeout --cache-dir
--certificate-authority --client-certificate --client-key --tls-server-name -f --file -p --project-name
--profile --env-file --project-directory --ansi --progress --parallel`)
	containerFlags = wordSet(`-D --debug --tls --tlsverify --insecure-skip-tls-verify --match-server-version
--warnings-as-errors --dry-run --compatibility`)
)

// container judges a container client's command by its subcommand, which
// follows the client's own options. An option the floor does not know may
// take the next word as its value, so the subcommand's place is lost and a
// running verb anywhere after it asks.
func (h *hits) container(name string, args []word) {
	ask := func() { h.unsure(name+" runs another program in a form the floor does not read", Kinds...) }
	client := containerClients[name]
	group := ""
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch {
		case !a.lit:
			ask()
			return
		// kubectl create makes whatever a file or a directory it is given holds.
		case name == "kubectl" && group == "create " && (strings.HasPrefix(a.text, "-f") || strings.HasPrefix(a.text, "-k") ||
			strings.HasPrefix(a.text, "--filename") || strings.HasPrefix(a.text, "--kustomize")):
			ask()
			return
		case strings.HasPrefix(a.text, "-"):
			switch {
			case strings.Contains(a.text, "=") || containerFlags[a.text]:
			case containerValued[a.text]:
				i++
			default:
				for _, r := range args[i+1:] {
					if !r.lit || client.runs[r.text] || client.groups[r.text] {
						ask()
						return
					}
				}
				return
			}
		case client.runs[group+a.text]:
			ask()
			return
		case group == "" && client.groups[a.text]:
			group = a.text + " "
		default:
			return
		}
	}
}

// mailers send a message to a person.
var mailers = wordSet(`mail mailx sendmail mutt neomutt msmtp swaks s-nail`)

// wrapperFlags are the long options wrappers take with no value.
var wrapperFlags = wordSet(`--preserve-status --foreground --verbose --ignore-environment --null
--no-run-if-empty --exit --interactive --portability --append --quiet --ignore --wait --ctty --fork
--help --version --debug --exclusive --shared --nonblock --unlock --close`)

var shells = wordSet(`sh bash dash zsh ksh mksh oksh loksh pdksh ash yash posh fish csh tcsh rc es
xonsh nu elvish pwsh powershell pwsh-preview`)

// powershells are the shells whose commands PowerShell's reader judges.
var powershells = wordSet(`pwsh powershell pwsh-preview`)

// progName is the name a command word runs by: its base name in lower case,
// without the .exe a Windows program's file carries.
func progName(text string) string {
	return strings.TrimSuffix(strings.ToLower(path.Base(text)), ".exe")
}

// fromInput are paths through which a shell reads text another command
// supplies, so the call never shows it.
func fromInput(p string) bool {
	return p == "-" || p == "/dev/stdin" || strings.HasPrefix(p, "/dev/fd/") ||
		strings.HasPrefix(p, "/proc/self/fd/") || strings.HasPrefix(p, "/proc/thread-self/fd/")
}

// command judges one simple command.
func (h *hits) command(w []word, depth int) {
	if len(w) == 0 {
		return
	}
	if depth > maxShellDepth {
		h.unsure("the command nests wrappers too deeply to read", Kinds...)
		return
	}
	if !w[0].lit {
		h.unsure("the command's name is an expansion", Kinds...)
		return
	}
	name := progName(w[0].text)
	args := w[1:]
	if _, ok := wrappers[name]; ok {
		h.wrapper(name, args, depth)
		return
	}
	switch {
	case powershells[name]:
		h.powershell(args, depth)
	case shells[name]:
		h.shellCall(args, depth)
	case mailers[name]:
		h.deny(ClassMessage, name+" sends mail")
	case name == "claude":
		if len(args) > 0 && args[0].text != "--version" && args[0].text != "--help" {
			h.ask(ClassSecret, "a claude command can set what a session may do")
		}
	case containerClients[name].runs != nil:
		h.container(name, args)
	case runners[name]:
		if len(args) > 0 {
			h.unsure(name+" runs another program in a form the floor does not read", Kinds...)
		}
	case runsPackages[name]:
		if len(args) > 0 && (args[0].text == "exec" || args[0].text == "x" || args[0].text == "dlx") {
			h.unsure(name+" runs another program in a form the floor does not read", Kinds...)
		}
		h.unknownRuns(name, args, depth)
	case name == "eval":
		src := make([]string, len(args))
		for i, a := range args {
			if !a.lit {
				h.unsure("eval runs text that is an expansion", Kinds...)
				return
			}
			src[i] = a.text
		}
		h.shell(strings.Join(src, " "), depth+1)
	case namers[name] && name != "trap" && slices.ContainsFunc(args, namesTable):
		h.unsure(tableReason, Kinds...)
	case name == "alias":
		if len(args) > 0 {
			h.unsure("a shell alias may rename an act", Kinds...)
		}
	case name == "trap":
		if len(args) > 0 && args[0].text == "--" {
			args = args[1:]
		}
		if len(args) > 1 && args[0].text != "-p" && args[0].text != "-l" {
			// It runs wherever the script then is.
			at := h.place
			if h.wanders {
				h.place = adriftPlace
			}
			h.shellText(args[0], depth)
			h.place = at
		}
	case name == "source" || name == ".":
		if len(args) > 0 && (!args[0].lit || fromInput(args[0].text)) {
			h.unsure(name+" reads its commands from input", Kinds...)
		}
	case name == "find" || name == "fd" || name == "fdfind":
		// Each -exec tail is judged once and skipped: a find inside it judges
		// its own, so nesting costs no more than its length.
		for i := 0; i < len(args); i++ {
			switch args[i].text {
			case "-delete", "-fprint", "-fprint0", "-fprintf", "-fls":
				h.unsure("find writes paths the command does not name", ClassSecret)
			case "-exec", "-execdir", "-ok", "-okdir", "-x", "-X", "--exec", "--exec-batch":
				sub := args[i+1:]
				for j, s := range sub {
					if s.text == ";" || s.text == "+" {
						sub = sub[:j]
						break
					}
				}
				h.appended(sub, depth)
				i += len(sub) + 1
			}
		}
	case name == "mise" || name == "rtx":
		h.mise(args, depth)
	case name == "git":
		h.git(args)
	case name == "gh":
		h.gh(args)
	case name == "hub":
		h.unsure("hub spells git and gh acts the floor does not read", Kinds...)
	case strings.HasPrefix(name, "git-"):
		h.git(append(lits(strings.TrimPrefix(name, "git-")), args...))
	case name == "printenv":
		h.printenv(args)
	case name == "set" && len(args) == 0:
		h.ask(ClassSecret, "set prints every variable, which may hold a forge token")
	case name == "security":
		if len(args) > 0 && (strings.HasSuffix(args[0].text, "-password") || args[0].text == "dump-keychain" || args[0].text == "export") {
			h.deny(ClassSecret, "security reaches the keychain that holds forge credentials")
		}
	case name == "secret-tool":
		if len(args) > 0 && args[0].text != "--help" && args[0].text != "--version" {
			h.deny(ClassSecret, "secret-tool reaches the keyring that holds forge credentials")
		}
	default:
		h.script(name, args)
		h.envReads(name, args)
		h.unknownRuns(name, args, depth)
	}
	h.files(w[0].text, name, args)
}

// held are the programs whose acts the floor reads by name, which a program
// it does not know may run as a wrapper does.
var held = func() map[string]bool {
	m := wordSet(`git gh hub security secret-tool printenv eval`)
	for _, set := range []map[string]bool{shells, mailers} {
		for k := range set {
			m[k] = true
		}
	}
	for k := range wrappers {
		m[k] = true
	}
	return m
}()

// unknownRuns judges a program the floor does not know that is given a held
// program and its arguments: it may run them, so an act they certainly name
// asks. What they name only uncertainly is dropped, since the same words are
// as often an operand (grep -r git src), save for text past the parsing limit.
func (h *hits) unknownRuns(name string, args []word, depth int) {
	for i, a := range args {
		if !a.lit || !held[progName(a.text)] {
			continue
		}
		from := len(h.out)
		before := h.limited
		h.limited = false
		h.command(args[i:], depth+1)
		if slices.ContainsFunc(h.out[from:], func(x Hit) bool { return x.Certain }) {
			h.demote(from, name+" may run "+progName(a.text)+" in a form the floor does not read")
		} else if !h.limited {
			h.out = h.out[:from]
		}
		h.limited = h.limited || before
		// A wrapper, a shell or eval reads the words after it itself; judging each
		// later one again here would multiply the work by the nesting.
		if _, wraps := wrappers[progName(a.text)]; wraps || shells[progName(a.text)] || progName(a.text) == "eval" {
			return
		}
	}
}

// wrapper strips a wrapper's own options and judges the command it runs.
func (h *hits) wrapper(name string, args []word, depth int) {
	spec := wrappers[name]
	i, pos := 0, 0
	viaShell := false // sudo -s and -i run the command through a shell
	envShell := false // env set ENV, which a shell it starts sources
	from := h.place
	defer func() { h.place = from }()
	for i < len(args) {
		a := args[i]
		if name == "flock" {
			if text, ok, at := flockCommand(args, i); ok {
				if at < len(args) {
					h.shellText(text, depth)
				} else {
					h.unsure("flock is told to run text that is missing", Kinds...)
				}
				return
			}
		}
		if name == "sudo" && a.lit && (a.text == "-s" || a.text == "-i" || a.text == "--shell" || a.text == "--login") {
			viaShell = true
		}
		if name == "sudo" && a.lit && len(a.text) > 2 && a.text[0] == '-' && a.text[1] != '-' {
			// A bundle such as -su root: s or i before a valued letter runs the
			// command through a shell; a valued letter last takes the next word.
			for j := 1; j < len(a.text); j++ {
				if a.text[j] == 's' || a.text[j] == 'i' {
					viaShell = true
				}
				if a.text[j] == 'D' || a.text[j] == 'R' {
					h.movesTo(name, args, i, j)
				}
				if strings.IndexByte("ugChprtTUDR", a.text[j]) >= 0 {
					if j == len(a.text)-1 {
						i++
					}
					break
				}
			}
			i++
			continue
		}
		switch {
		case a.text == "--":
			i++
			for pos < spec.positional && i < len(args) {
				pos, i = pos+1, i+1
			}
			goto run
		case strings.HasPrefix(a.text, "-") && len(a.text) > 1:
			if name == "env" && (envSplits(a.text) || strings.HasPrefix(a.text, "--s")) {
				h.unsure("env -S splits a string into a command", Kinds...)
				return
			}
			if name == "command" && (a.text == "-v" || a.text == "-V") {
				return
			}
			// The command runs from the directory, or under the root, the
			// wrapper moves to, which may be another repository.
			if wrapperMoves(name, a.text) {
				h.movesTo(name, args, i, 1)
			}
			switch {
			case takesValue(a.text, spec.valued):
				i++
			case strings.HasPrefix(a.text, "--") && !strings.Contains(a.text, "=") && !wrapperFlags[a.text], !a.lit:
				h.unsure(name+" takes an option the floor does not know", Kinds...)
			}
			i++
		case name == "env" && a.text == "-":
			// env - is env -i: an empty environment, then the command.
			i++
		// sudo, like env, takes VAR=value words before the command.
		case (name == "env" || name == "sudo") && strings.Contains(a.text, "=") && !strings.HasPrefix(a.text, "="):
			key, value, _ := strings.Cut(a.text, "=")
			if configEnv(key) && !(a.lit && inertible[key] && (value == "" || inert[value])) || strings.HasPrefix(key, "$") {
				h.unsure("an environment assignment injects configuration or a program", Kinds...)
			}
			envShell = envShell || key == "ENV"
			h.repoMoved = h.repoMoved || repoEnv[key]
			i++
		case pos < spec.positional:
			pos, i = pos+1, i+1
		default:
			goto run
		}
	}
run:
	if i >= len(args) {
		if name == "env" {
			h.ask(ClassSecret, "env prints the whole environment, which may hold a forge token")
		}
		return
	}
	if envShell {
		first := progName(args[i].text)
		if _, wrapped := wrappers[first]; !args[i].lit || shells[first] || wrapped {
			h.unsure("env sets ENV for a command that may start a shell", Kinds...)
		}
	}
	// An unlisted option's value could have been taken for the command.
	for _, a := range args[i+1:] {
		n := progName(a.text)
		if first := progName(args[i].text); (n == "git" || n == "gh") && first != n &&
			!shells[first] && wrappers[first].valued == "" && !readers[first] {
			h.unsure(name+" may run a later word as the command", Kinds...)
			break
		}
	}
	if name == "xargs" {
		h.appended(args[i:], depth)
		return
	}
	if viaShell {
		text := make([]string, 0, len(args)-i)
		for _, a := range args[i:] {
			if !a.lit {
				h.unsure("sudo runs text that is an expansion through a shell", Kinds...)
				return
			}
			text = append(text, a.text)
		}
		h.shell(strings.Join(text, " "), depth+1)
		return
	}
	h.command(args[i:], depth+1)
}

// wrapperMoves reports an option of env or sudo that changes the directory
// or the root its command runs from: env's -C in a short bundle before any
// letter that takes the rest as its value, or --chdir and sudo's --chroot
// by any prefix that names one.
func wrapperMoves(name, opt string) bool {
	if name != "env" && name != "sudo" {
		return false
	}
	if long, _, _ := strings.Cut(opt, "="); strings.HasPrefix(opt, "--") {
		return len(long) >= len("--c") && strings.HasPrefix("--chdir", long) ||
			name == "sudo" && len(long) >= len("--chr") && strings.HasPrefix("--chroot", long)
	}
	for _, c := range opt[1:] {
		switch {
		case name == "env" && c == 'C', name == "sudo" && (c == 'D' || c == 'R'):
			return true
		case c == 'u' || c == 'S':
			return false
		}
	}
	return false
}

// movesTo moves the place to the directory the option at args[i] of env or
// sudo names, its letter at the given one of its word: what follows the letter
// or the =, or the next word. Under another root no path is the one it spells.
func (h *hits) movesTo(name string, args []word, i, letter int) {
	h.moved, h.repoMoved = true, true
	opt := args[i]
	var dir word
	switch _, value, attached := strings.Cut(opt.text, "="); {
	case strings.HasPrefix(opt.text, "--chr"), name == "sudo" && opt.text[1] != '-' && opt.text[letter] == 'R':
	case strings.HasPrefix(opt.text, "--") && attached:
		dir = word{value, opt.lit}
	case !strings.HasPrefix(opt.text, "--") && len(opt.text) > letter+1:
		dir = word{opt.text[letter+1:], opt.lit}
	case i+1 < len(args):
		dir = args[i+1]
	}
	h.place = h.place.moved(dir)
}

// flockCommand reads flock's -c, -cTEXT, --command TEXT or --command=TEXT at
// args[i]: the text, whether the option is there, and the index past it.
func flockCommand(args []word, i int) (word, bool, int) {
	a := args[i]
	switch {
	case a.text == "-c" || a.text == "--command":
		if i+1 < len(args) {
			return args[i+1], true, i + 1
		}
		return word{}, true, len(args)
	case strings.HasPrefix(a.text, "--command="):
		return word{strings.TrimPrefix(a.text, "--command="), a.lit}, true, i
	case strings.HasPrefix(a.text, "-c") && len(a.text) > 2:
		return word{a.text[2:], a.lit}, true, i
	}
	return word{}, false, 0
}

// envSplits reports a short-option bundle of env's that holds -S, which runs
// the rest of its word, or the next, as a command line. u and C take the rest
// of the bundle as their value.
func envSplits(opt string) bool {
	if strings.HasPrefix(opt, "--") {
		return false
	}
	for _, c := range opt[1:] {
		switch c {
		case 'S':
			return true
		case 'u', 'C':
			return false
		}
	}
	return false
}

func takesValue(opt, valued string) bool {
	for _, v := range strings.Fields(valued) {
		if opt == v {
			return true
		}
	}
	return false
}

// appended judges a command that will receive arguments nobody can read.
func (h *hits) appended(w []word, depth int) {
	h.command(w, depth+1)
	if len(w) == 0 || !w[0].lit {
		return
	}
	switch n := progName(w[0].text); {
	case writers[n]:
		h.unsure("the command writes paths it receives as arguments", ClassSecret)
	case n == "git" || n == "gh" || shells[n] || n == "env":
		h.unsure("the command receives arguments the floor cannot read", Kinds...)
	}
}

func (h *hits) shellText(w word, depth int) {
	if !w.lit {
		h.unsure("a shell runs text that is an expansion", Kinds...)
		return
	}
	h.shell(w.text, depth+1)
}

// shellCall judges `sh`, `bash` and kin: -c text is read, a script file is
// judged by name, and a shell reading its commands from input is unreadable.
func (h *hits) shellCall(args []word, depth int) {
	for i := 0; i < len(args); i++ {
		a := args[i]
		if !a.lit {
			h.unsure("a shell is given an argument that is an expansion", Kinds...)
			return
		}
		switch {
		case a.text == "--command":
			if i+1 < len(args) {
				h.shellText(args[i+1], depth)
			}
			return
		case strings.HasPrefix(a.text, "--command="):
			h.shellText(word{strings.TrimPrefix(a.text, "--command="), true}, depth)
			return
		case a.text == "--version" || a.text == "--help":
			return
		case a.text == "-o" || a.text == "+o" || a.text == "-O" || a.text == "--rcfile" || a.text == "--init-file":
			i++
		case strings.HasPrefix(a.text, "--") && len(a.text) > 2, strings.HasPrefix(a.text, "+"):
		case strings.HasPrefix(a.text, "-") && len(a.text) > 1:
			if strings.ContainsRune(a.text, 'c') {
				for i++; i < len(args) && strings.HasPrefix(args[i].text, "-"); i++ {
				}
				if i < len(args) {
					h.shellText(args[i], depth)
				} else {
					h.unsure("a shell is told to run text that is missing", Kinds...)
				}
				return
			}
			if strings.ContainsRune(a.text, 's') {
				h.unsure("a shell reads its commands from input", Kinds...)
				return
			}
		case fromInput(a.text):
			h.unsure("a shell reads its commands from input", Kinds...)
			return
		default:
			h.script(strings.ToLower(path.Base(a.text)), args[i+1:])
			return
		}
	}
	h.unsure("a shell reads its commands from input", Kinds...)
}

// powershell reads PowerShell's -Command, given in any letter case or as any
// prefix of it; its text is judged as shell, which reads the external
// commands it runs. Encoded or file input is unreadable.
func (h *hits) powershell(args []word, depth int) {
	for i := 0; i < len(args); i++ {
		a := args[i]
		opt := strings.ToLower(a.text)
		switch {
		case !a.lit:
			h.unsure("PowerShell is given an argument that is an expansion", Kinds...)
			return
		case len(opt) > 1 && strings.HasPrefix("-command", opt):
			// PowerShell runs every word after -Command, joined.
			text := make([]string, 0, len(args)-i)
			for _, w := range args[i+1:] {
				if !w.lit {
					h.unsure("PowerShell runs text that is an expansion", Kinds...)
					return
				}
				text = append(text, w.text)
			}
			if len(text) == 0 || len(text) == 1 && fromInput(text[0]) {
				h.unsure("PowerShell is told to run text it reads from input, or none", Kinds...)
				return
			}
			h.powershellText(strings.Join(text, " "), depth+1)
			return
		case powershellValued[opt] || len(opt) >= len("-ex") && strings.HasPrefix("-executionpolicy", opt):
			i++
		case opt == "-version" || opt == "-v" || opt == "-help" || opt == "-h" || opt == "-?":
			return
		case strings.HasPrefix(opt, "-e") || strings.HasPrefix(opt, "-f") || fromInput(a.text) ||
			!strings.HasPrefix(opt, "-"):
			h.unsure("PowerShell runs input the call does not show", Kinds...)
			return
		}
	}
	h.unsure("PowerShell reads its commands from input", Kinds...)
}

// psEnvRead is PowerShell's read of one environment variable by name.
var psEnvRead = regexp.MustCompile(`(?i)\$\{?env:([A-Za-z_][A-Za-z0-9_]*)`)

// psEnvDrive is the env: drive, and psEnvDotNet .NET's environment reads:
// the other reaches into PowerShell's environment.
var (
	psEnvDrive  = regexp.MustCompile(`(?i)(?:^|[^$\{a-z0-9_])(env:)`)
	psEnvDotNet = regexp.MustCompile(`(?i)getenvironmentvariable`)
)

// drivesEnv reports an env: that names the drive. One inside a quoted
// string, after other words of that string, is prose: a commit message, a
// sentence. A comment opens no string, and a subexpression inside a
// double-quoted string is code until its parenthesis closes. One scan
// carries that state to every match.
func drivesEnv(src string) bool {
	type frame struct {
		quote byte
		open  int
		depth int
	}
	matches := psEnvDrive.FindAllStringSubmatchIndex(src, -1)
	if len(matches) == 0 {
		return false
	}
	var outer []frame
	cur := frame{}
	next := 0
	for i := 0; i < len(src) && next < len(matches); i++ {
		for next < len(matches) && matches[next][2] <= i {
			at := matches[next][2]
			if at == i && (cur.quote == 0 || strings.TrimSpace(src[cur.open:at]) == "") {
				return true
			}
			next++
		}
		c := src[i]
		switch {
		case cur.quote == '\'':
			if c == '\'' {
				cur.quote = 0
			}
		case cur.quote == '"' && c == '$' && i+1 < len(src) && src[i+1] == '(':
			outer = append(outer, cur)
			cur = frame{}
			i++
		case c == '`':
			i++ // a backtick escapes the next character
		case cur.quote == '"':
			if c == '"' {
				cur.quote = 0
			}
		case c == '\'' || c == '"':
			cur.quote, cur.open = c, i+1
		case c == '<' && i+1 < len(src) && src[i+1] == '#':
			end := strings.Index(src[i+2:], "#>")
			if end < 0 {
				return false
			}
			i += end + 3
		case c == '#' && (i == 0 || strings.IndexByte(" \t\r\n;|&({", src[i-1]) >= 0):
			end := strings.IndexByte(src[i:], '\n')
			if end < 0 {
				return false
			}
			i += end
		case c == '(':
			cur.depth++
		case c == ')' && cur.depth > 0:
			cur.depth--
		case c == ')' && len(outer) > 0:
			cur, outer = outer[len(outer)-1], outer[:len(outer)-1]
		}
	}
	return false
}

// powershellText judges PowerShell text: its reads of the environment, which
// shell syntax does not see, then the text as shell, which reads the external
// commands it runs. Names are matched in any letter case, as PowerShell does.
func (h *hits) powershellText(src string, depth int) {
	for _, m := range psEnvRead.FindAllStringSubmatch(src, -1) {
		if tokenVars[strings.ToUpper(m[1])] {
			h.deny(ClassSecret, "PowerShell reads a forge token variable")
		}
	}
	if psEnvDotNet.MatchString(src) || drivesEnv(src) {
		h.unsure("PowerShell reads its environment by a name the call does not spell, which may hold a forge token", ClassSecret)
	}
	if psDiverges.MatchString(src) && namesHeld(src) {
		h.unsure("PowerShell text holds a form the shell reader does not read as PowerShell does", Kinds...)
	}
	h.shell(src, depth)
}

// psDiverges is a form PowerShell reads otherwise than a POSIX shell: a
// backslash (a path separator, no escape), a backtick (PowerShell's escape),
// a .cmd or .bat program, or a dot that sources a command.
var psDiverges = regexp.MustCompile("(?i)[\\\\`]|\\.(cmd|bat)\\b|(?:^|[;|&({]\\s*)\\.\\s")

// psWord is a run PowerShell may take as a program's path.
var psWord = regexp.MustCompile(`[A-Za-z0-9_.\-]+`)

// namesHeld reports PowerShell text naming a held program, by any path and
// with or without a Windows program's extension.
func namesHeld(src string) bool {
	for _, w := range psWord.FindAllString(src, -1) {
		w = strings.ToLower(w)
		for _, ext := range []string{".exe", ".cmd", ".bat", ".ps1"} {
			w = strings.TrimSuffix(w, ext)
		}
		if held[w] {
			return true
		}
	}
	return false
}

// powershellValued are PowerShell options whose value is the next word.
var powershellValued = wordSet(`-ep -workingdirectory -wd -outputformat -of -o -inputformat -if -in
-configurationname -config -custompipename -settingsfile -windowstyle -w -configurationfile -psconsolefile`)

func (h *hits) mise(args []word, depth int) {
	for i, a := range args {
		switch a.text {
		case "exec", "x":
			for j := i + 1; j < len(args); j++ {
				if args[j].text == "--" {
					h.command(args[j+1:], depth+1)
					return
				}
				if args[j].text == "-c" || args[j].text == "--command" {
					if j+1 < len(args) {
						h.shellText(args[j+1], depth)
					}
					return
				}
			}
			h.unsure("mise runs a command in a form the floor does not read", Kinds...)
			return
		case "run", "r":
			return
		}
	}
}

// script judges a planwright script that performs a floor act itself.
func (h *hits) script(name string, args []word) {
	switch name {
	case "tower-force-push.sh":
		for i, a := range args {
			if a.text == "--branch" && i+1 < len(args) {
				h.otherBranch(args[i+1], "the tower's force-push helper")
				return
			}
		}
		h.unsure("the tower's force-push helper names no branch the floor can read", ClassBranch)
	case "merge-admitted.sh":
		if !h.mergeTurnedOn() {
			h.deny(ClassMerge, "the merge helper merges only under merge_policy policy-class with automatic merges not halted, which this session does not run under")
		}
	case "mc-config.sh":
		for _, a := range args {
			if a.text == "set" || a.text == "unset" || !a.lit {
				h.deny(ClassSecret, "mc-config writes the policy a session runs under")
				return
			}
		}
	}
}

// mergeTurnedOn reports a session whose merge settings let the merge helper
// merge: merge_policy policy-class, with auto_merge_halt unset or false. Any
// other auto_merge_halt value, an unreadable one included, halts it.
func (h *hits) mergeTurnedOn() bool {
	if h.policy["merge_policy"] != "policy-class" {
		return false
	}
	halt, set := h.policy["auto_merge_halt"]
	return !set || halt == "false"
}

// printenv prints the environment, where gh and git read a forge token.
func (h *hits) printenv(args []word) {
	named := false
	for _, a := range args {
		switch {
		case !a.lit:
			h.unsure("printenv prints a variable named by an expansion", ClassSecret)
		case tokenVars[a.text]:
			h.deny(ClassSecret, "printenv prints a forge token variable")
		case !strings.HasPrefix(a.text, "-"):
			named = true
		}
	}
	if !named {
		h.ask(ClassSecret, "printenv prints the whole environment, which may hold a forge token")
	}
}
