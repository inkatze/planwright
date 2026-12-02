package floor

import (
	"path"
	"regexp"
	"strings"

	"mvdan.cc/sh/v3/syntax"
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
	// moved is set once the command may change what a path means: its
	// directory, its home, or the links on disk.
	moved bool
	// tier, policy and branch are the session's, for the acts a tier or a
	// policy value decides.
	tier   string
	policy map[string]string
	branch string
	// src is the shell text being read, for what a write puts in a file.
	src string
	// unseen is set while judging a redirect whose text the command does not
	// show, so a spec file it writes asks.
	unseen bool
	// shadowed are the command names the script defines as functions.
	shadowed map[string]bool
	// redefines is set when the script sources or evaluates text or defines an
	// alias, any of which can give a command name another meaning.
	redefines bool
}

func (h *hits) deny(c Class, reason string) { h.out = append(h.out, Hit{c, true, reason}) }
func (h *hits) ask(c Class, reason string)  { h.out = append(h.out, Hit{c, false, reason}) }

// shell judges every command in src, nested ones included.
func (h *hits) shell(src string, depth int) {
	if depth > maxShellDepth {
		h.ask(ClassUnresolved, "the command nests shells too deeply to read")
		return
	}
	f, err := syntax.NewParser(syntax.Variant(syntax.LangBash)).Parse(strings.NewReader(src), "")
	if err != nil {
		h.ask(ClassUnresolved, "the command does not parse as shell")
		return
	}
	h.src += "\n" + src
	h.tierText(src)
	syntax.Walk(f, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.CallExpr:
			for _, a := range n.Assigns {
				h.moved = h.moved || (a.Name != nil && movers[a.Name.Value])
			}
			for _, a := range n.Args {
				w := toWord(a)
				h.moved = h.moved || movers[strings.ToLower(path.Base(w.text))] ||
					strings.HasPrefix(w.text, "--chdir") || w.text == "-C"
			}
			args := pastPrefixes(n.Args)
			if len(args) > 0 {
				if w := toWord(args[0]); !w.lit || evaluators[path.Base(w.text)] || path.Base(w.text) == "alias" {
					h.redefines = true
				}
			}
			// A PATH the script sets can make a bare name a file it wrote.
			for _, a := range n.Assigns {
				h.redefines = h.redefines || a.Name != nil && a.Name.Value == "PATH"
			}
			for _, a := range n.Args {
				h.redefines = h.redefines || strings.HasPrefix(toWord(a).text, "PATH=")
			}
			if len(args) > 0 {
				switch name := path.Base(toWord(args[0]).text); {
				case name == "hash" || name == "enable":
					// Each binds a command name directly, to a file or a builtin.
					h.redefines = true
				case pathSetters[name]:
					// The variable may stand alone or come attached to a short
					// option or a bundle (printf -vPATH, read -raPATH).
					for _, a := range args[1:] {
						t := toWord(a).text
						h.redefines = h.redefines || t == "PATH" ||
							len(t) > 1 && t[0] == '-' && t[1] != '-' && strings.HasSuffix(t, "PATH")
					}
				}
			}
		case *syntax.WordIter:
			h.redefines = h.redefines || n.Name != nil && n.Name.Value == "PATH"
		case *syntax.DeclClause:
			h.moved = true
			for _, a := range n.Args {
				h.redefines = h.redefines || a.Name != nil && a.Name.Value == "PATH"
			}
		case *syntax.FuncDecl:
			if n.Name != nil {
				if h.shadowed == nil {
					h.shadowed = map[string]bool{}
				}
				h.shadowed[n.Name.Value] = true
			}
		}
		return true
	})
	vars := knownVars(f)
	syntax.Walk(f, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.Stmt:
			// Every redirect belongs to a statement; whether that statement
			// shows the text it writes decides how a spec file it writes is judged.
			shown := h.shownText(n)
			if c, ok := n.Cmd.(*syntax.CallExpr); shown && ok && len(n.Redirs) > 0 {
				// The sign-off check reads the words as the shell joins them.
				words := make([]string, 0, len(c.Args))
				for _, a := range c.Args[1:] {
					words = append(words, toWord(a).text)
				}
				h.src += "\n" + strings.Join(words, " ")
			}
			for _, r := range n.Redirs {
				h.unseen = !shown
				h.redirect(r)
				h.unseen = false
			}
		case *syntax.CallExpr:
			for _, a := range n.Assigns {
				if a.Name != nil && (configEnv(a.Name.Value) && !inertValue(a.Name.Value, a.Value) || a.Name.Value == "ENV" && startsShell(n.Args)) {
					h.ask(ClassUnresolved, "an environment assignment injects configuration or a program")
				}
			}
			words := make([]word, 0, len(n.Args))
			for _, w := range n.Args {
				if name, quoted, ok := simpleParam(w); ok {
					// Unquoted, the shell splits the value and expands its globs.
					if v, known := vars[name]; known && (quoted || !strings.ContainsAny(v, " \t\n*?[")) {
						words = append(words, word{v, true})
						continue
					}
				}
				words = append(words, toWord(w))
			}
			texts := make([]string, len(words))
			for i, w := range words {
				texts[i] = w.text
			}
			// Quoting can split a path the rule matches in the source text.
			h.tierText(strings.Join(texts, " "))
			h.command(words, depth)
		case *syntax.DeclClause:
			for _, a := range n.Args {
				if a.Name != nil && (configEnv(a.Name.Value) && !inertValue(a.Name.Value, a.Value) || a.Name.Value == "ENV") {
					h.ask(ClassUnresolved, "an exported variable injects configuration or a program")
				}
			}
		}
		return true
	})
}

// knownVars are the variables a script gives one literal value: assigned
// exactly once anywhere in it, in a statement of the top-level list that does
// nothing else, and read only as a plain expansion after that statement. A
// name the script uses any other way (read K, for K in, unset K, printf -v K,
// an arithmetic assignment) may be set by that use, so it stays an expansion,
// as does every variable of a script that sources or evaluates other text.
func knownVars(f *syntax.File) map[string]string {
	count, uses := map[string]int{}, map[string]int{}
	reads := map[string][]syntax.Pos{}
	tainted := map[string]bool{}
	opaque := false
	syntax.Walk(f, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.Assign:
			if n.Name != nil {
				count[n.Name.Value]++
			}
		case *syntax.ParamExp:
			if n.Param != nil {
				reads[n.Param.Value] = append(reads[n.Param.Value], n.Pos())
				tainted[n.Param.Value] = tainted[n.Param.Value] || n.Exp != nil || n.Excl
			}
		case *syntax.Lit:
			for _, id := range identifier.FindAllString(n.Value, -1) {
				uses[id]++
			}
		case *syntax.CallExpr:
			if len(n.Args) > 0 {
				if w := toWord(n.Args[0]); w.lit && evaluators[path.Base(w.text)] {
					opaque = true
				}
			}
		}
		return true
	})
	out := map[string]string{}
	if opaque {
		return out
	}
	for _, st := range f.Stmts {
		c, ok := st.Cmd.(*syntax.CallExpr)
		if !ok || len(c.Args) > 0 || st.Background || st.Coprocess || st.Negated || len(st.Redirs) > 0 {
			continue
		}
		for _, a := range c.Assigns {
			name := ""
			if a.Name != nil {
				name = a.Name.Value
			}
			if name == "" || a.Append || a.Naked || a.Index != nil || a.Array != nil || a.Value == nil ||
				count[name] != 1 || tainted[name] || uses[name] != 1+len(reads[name]) {
				continue
			}
			after := true
			for _, p := range reads[name] {
				after = after && p.Offset() >= st.End().Offset()
			}
			if w := toWord(a.Value); w.lit && after {
				out[name] = w.text
			}
		}
	}
	return out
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
	if !isP || p.Param == nil || p.Excl || p.Length || p.Width || p.Index != nil || p.Slice != nil ||
		p.Repl != nil || p.Names != 0 || p.Exp != nil {
		return "", false, false
	}
	return p.Param.Value, quoted, true
}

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
	name := strings.ToLower(path.Base(w.text))
	_, wrapped := wrappers[name]
	return !w.lit || shells[name] || wrapped || runners[name]
}

// shownText reports a statement whose output is text the call itself shows:
// echo or printf with literal arguments, or cat with only options reading a
// here-document or a literal here-string. A name the script defines as a
// function shows nothing.
func (h *hits) shownText(st *syntax.Stmt) bool {
	c, ok := st.Cmd.(*syntax.CallExpr)
	if !ok || len(c.Args) == 0 {
		return false
	}
	for _, a := range c.Args {
		if !toWord(a).lit {
			return false
		}
	}
	raw := toWord(c.Args[0]).text
	name := path.Base(raw)
	// Only the real command: a bare name or one under the system directories,
	// never a file the session may have written, a function or an alias.
	if raw != name && raw != "/bin/"+name && raw != "/usr/bin/"+name || h.shadowed[name] || h.redefines {
		return false
	}
	switch name {
	case "echo", "printf":
		// Only words the shell writes as they read: no escape, no format, no
		// quoting spliced into a word.
		for _, a := range c.Args {
			if !plainWord(a) {
				return false
			}
		}
		return true
	case "cat":
		for _, a := range c.Args[1:] {
			if !strings.HasPrefix(toWord(a).text, "-") {
				return false
			}
		}
		// cat reads the one stdin the statement gives it; with more than one,
		// the last wins, so only a single quoted heredoc or literal here-string
		// is text the call shows.
		var in *syntax.Redirect
		for _, r := range st.Redirs {
			switch r.Op.String() {
			case "<", "<<", "<<-", "<<<", "<&", "<>":
				if r.N == nil || r.N.Value == "0" {
					if in != nil {
						return false
					}
					in = r
				}
			}
		}
		switch {
		case in == nil:
		case in.Op.String() == "<<" || in.Op.String() == "<<-":
			// Unquoted, the delimiter lets the shell expand the body.
			return quotedWord(in.Word)
		case in.Op.String() == "<<<":
			return in.Word != nil && toWord(in.Word).lit && !translated(in.Word)
		}
	}
	return false
}

// translated reports a word with a $"..." part, which the shell replaces
// with its message-catalog translation.
func translated(w *syntax.Word) bool {
	for _, p := range w.Parts {
		if q, ok := p.(*syntax.DblQuoted); ok && q.Dollar {
			return true
		}
	}
	return false
}

// pastPrefixes drops leading command and builtin words, with their options:
// each runs the next word as the builtin it names.
func pastPrefixes(args []*syntax.Word) []*syntax.Word {
	for len(args) > 0 {
		if name := path.Base(toWord(args[0]).text); name != "command" && name != "builtin" {
			return args
		}
		args = args[1:]
		for len(args) > 0 && strings.HasPrefix(toWord(args[0]).text, "-") {
			args = args[1:]
		}
	}
	return args
}

// pathSetters are builtins that can set a variable they are given by name.
var pathSetters = wordSet(`read printf mapfile readarray getopts unset`)

// plainWord reports a word that is one literal, unquoted or quoted whole,
// holding no backslash and no %.
func plainWord(w *syntax.Word) bool {
	if len(w.Parts) != 1 {
		return false
	}
	text := ""
	switch p := w.Parts[0].(type) {
	case *syntax.Lit:
		text = p.Value
	case *syntax.SglQuoted:
		if p.Dollar {
			return false
		}
		text = p.Value
	case *syntax.DblQuoted:
		// $"..." is translated through a message catalog before it is written.
		if p.Dollar || len(p.Parts) > 1 {
			return false
		}
		if len(p.Parts) == 1 {
			l, ok := p.Parts[0].(*syntax.Lit)
			if !ok {
				return false
			}
			text = l.Value
		}
	default:
		return false
	}
	return !strings.ContainsAny(text, `\\%`)
}

// quotedWord reports a word with any quoting: a here-document whose
// delimiter is quoted keeps its body as written.
func quotedWord(w *syntax.Word) bool {
	if w == nil {
		return false
	}
	for _, p := range w.Parts {
		switch p := p.(type) {
		case *syntax.SglQuoted, *syntax.DblQuoted:
			return true
		case *syntax.Lit:
			if strings.Contains(p.Value, `\`) {
				return true
			}
		}
	}
	return false
}

func (h *hits) redirect(r *syntax.Redirect) {
	if r.Word != nil {
		h.tierText(toWord(r.Word).text)
	}
	switch r.Op.String() {
	case "<", "<<", "<<-", "<<<", "<&":
		return
	}
	if r.Word == nil {
		h.ask(ClassUnresolved, "a redirect has no readable target")
		return
	}
	h.writeTarget(toWord(r.Word), "a redirect")
}

func toWord(w *syntax.Word) word {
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
	"sudo": {"-u -g -C -h -p -r -t -T -U", 0}, "doas": {"-u -C", 0},
	"caffeinate": {"-t -w", 0}, "chronic": {"", 0}, "unbuffer": {"", 0},
	"xargs": {"-I -i -n -P -L -d -s -E -a --arg-file --delimiter --max-args --max-procs --replace", 0},
	"flock": {"-w -E", 1}, "strace": {"-o -e -p", 0},
	"env": {"-u -C -S --unset --chdir --split-string", 0}, "busybox": {"", 0},
}

// runners run a program or text given as arguments, in forms not unwrapped.
// startsShell reads this list too, so docker and podman stay in it though
// the publishers case judges their commands first.
var runners = wordSet(`watch parallel nsenter setpriv unshare chroot runuser su script ssh mosh at
batch crontab systemd-run tmux screen expect entr mapfile readarray complete compgen ltrace gdb
chpst softlimit daemonize start-stop-daemon firejail bwrap docker podman kubectl proot fakeroot
npx bunx pnpx dlx`)

// publishers ship an artifact when given one of the publish verbs.
var publishers = wordSet(`npm pnpm yarn bun cargo gem twine poetry uv mix docker podman hatch flit helm`)

var publishVerbs = wordSet(`publish push upload hex.publish`)

// mailers send a message to a person.
var mailers = wordSet(`mail mailx sendmail mutt neomutt msmtp swaks s-nail`)

// wrapperFlags are the long options wrappers take with no value.
var wrapperFlags = wordSet(`--preserve-status --foreground --verbose --ignore-environment --null
--no-run-if-empty --exit --interactive --portability --append --quiet --ignore --wait --ctty --fork
--help --version --debug --exclusive --shared --nonblock --unlock --close`)

var shells = wordSet(`sh bash dash zsh ksh mksh oksh loksh pdksh ash yash posh fish csh tcsh rc es
xonsh nu elvish pwsh powershell`)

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
		h.ask(ClassUnresolved, "the command nests wrappers too deeply to read")
		return
	}
	if !w[0].lit {
		h.ask(ClassUnresolved, "the command's name is an expansion")
		return
	}
	name := strings.ToLower(path.Base(w[0].text))
	args := w[1:]
	if _, ok := wrappers[name]; ok {
		h.wrapper(name, args, depth)
		return
	}
	switch {
	case name == "pwsh" || name == "powershell":
		h.powershell(args, depth)
	case shells[name]:
		h.shellCall(args, depth)
	case mailers[name]:
		h.deny(ClassMessage, name+" sends mail")
	case name == "claude":
		if len(args) > 0 && args[0].text != "--version" && args[0].text != "--help" {
			h.ask(ClassSelfPermission, "a claude command can set what a session may do")
		}
	case publishers[name]:
		for _, a := range args {
			if publishVerbs[a.text] || !a.lit {
				h.ask(ClassRelease, name+" can publish a release")
				break
			}
		}
		if len(args) > 0 && (args[0].text == "exec" || args[0].text == "x" || args[0].text == "dlx" || args[0].text == "run") &&
			(name == "docker" || name == "podman" || args[0].text != "run") {
			h.ask(ClassUnresolved, name+" runs another program in a form the floor does not read")
		}
	case runners[name]:
		if len(args) > 0 {
			h.ask(ClassUnresolved, name+" runs another program in a form the floor does not read")
		}
	case name == "eval":
		src := make([]string, len(args))
		for i, a := range args {
			if !a.lit {
				h.ask(ClassUnresolved, "eval runs text that is an expansion")
				return
			}
			src[i] = a.text
		}
		h.shell(strings.Join(src, " "), depth+1)
	case name == "alias":
		if len(args) > 0 {
			h.ask(ClassUnresolved, "a shell alias may rename a reserved act")
		}
	case name == "trap":
		if len(args) > 0 && args[0].text == "--" {
			args = args[1:]
		}
		if len(args) > 1 && args[0].text != "-p" && args[0].text != "-l" {
			h.shellText(args[0], depth)
		}
	case name == "source" || name == ".":
		if len(args) > 0 && (!args[0].lit || fromInput(args[0].text)) {
			h.ask(ClassUnresolved, name+" reads its commands from input")
		}
	case name == "find" || name == "fd" || name == "fdfind":
		for i, a := range args {
			switch a.text {
			case "-delete", "-fprint", "-fprint0", "-fprintf", "-fls":
				h.ask(ClassUnresolved, "find writes paths the command does not name")
			case "-exec", "-execdir", "-ok", "-okdir", "-x", "-X", "--exec", "--exec-batch":
				sub := args[i+1:]
				for j, s := range sub {
					if s.text == ";" || s.text == "+" {
						sub = sub[:j]
						break
					}
				}
				h.appended(sub, depth)
			}
		}
	case name == "mise" || name == "rtx":
		h.mise(args, depth)
	case name == "git":
		h.git(args)
	case name == "gh":
		h.gh(args)
	case name == "hub":
		h.ask(ClassUnresolved, "hub spells git and gh acts the floor does not read")
	case name == "bfg" || name == "git-filter-repo" || name == "git-filter-branch":
		h.deny(ClassHistoryPurge, name+" rewrites history")
	case strings.HasPrefix(name, "git-"):
		h.git(append(lits(strings.TrimPrefix(name, "git-")), args...))
	default:
		h.script(name, args)
	}
	h.files(w[0].text, name, args)
}

// wrapper strips a wrapper's own options and judges the command it runs.
func (h *hits) wrapper(name string, args []word, depth int) {
	h.tierWrapper()
	spec := wrappers[name]
	i, pos := 0, 0
	viaShell := false // sudo -s and -i run the command through a shell
	envShell := false // env set ENV, which a shell it starts sources
	for i < len(args) {
		a := args[i]
		if name == "flock" {
			if text, ok, at := flockCommand(args, i); ok {
				if at < len(args) {
					h.shellText(text, depth)
				} else {
					h.ask(ClassUnresolved, "flock is told to run text that is missing")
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
				if strings.IndexByte("ugChprtTUD", a.text[j]) >= 0 {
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
			if name == "env" && (strings.HasPrefix(a.text, "-S") || strings.HasPrefix(a.text, "--split-string")) {
				h.ask(ClassUnresolved, "env -S splits a string into a command")
				return
			}
			if name == "command" && (a.text == "-v" || a.text == "-V") {
				return
			}
			switch {
			case takesValue(a.text, spec.valued):
				i++
			case strings.HasPrefix(a.text, "--") && !strings.Contains(a.text, "=") && !wrapperFlags[a.text], !a.lit:
				h.ask(ClassUnresolved, name+" takes an option the floor does not know")
			}
			i++
		case name == "env" && a.text == "-":
			// env - is env -i: an empty environment, then the command.
			i++
		// sudo, like env, takes VAR=value words before the command.
		case (name == "env" || name == "sudo") && strings.Contains(a.text, "=") && !strings.HasPrefix(a.text, "="):
			key, value, _ := strings.Cut(a.text, "=")
			if configEnv(key) && !(a.lit && inertible[key] && (value == "" || inert[value])) || strings.HasPrefix(key, "$") {
				h.ask(ClassUnresolved, "an environment assignment injects configuration or a program")
			}
			envShell = envShell || key == "ENV"
			i++
		case pos < spec.positional:
			pos, i = pos+1, i+1
		default:
			goto run
		}
	}
run:
	if i >= len(args) {
		return
	}
	if envShell {
		first := strings.ToLower(path.Base(args[i].text))
		if _, wrapped := wrappers[first]; !args[i].lit || shells[first] || wrapped {
			h.ask(ClassUnresolved, "env sets ENV for a command that may start a shell")
		}
	}
	// An unlisted option's value could have been taken for the command.
	for _, a := range args[i+1:] {
		n := strings.ToLower(path.Base(a.text))
		if first := strings.ToLower(path.Base(args[i].text)); (n == "git" || n == "gh") && first != n &&
			!shells[first] && wrappers[first].valued == "" && !readers[first] {
			h.ask(ClassUnresolved, name+" may run a later word as the command")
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
				h.ask(ClassUnresolved, "sudo runs text that is an expansion through a shell")
				return
			}
			text = append(text, a.text)
		}
		h.shell(strings.Join(text, " "), depth+1)
		return
	}
	h.command(args[i:], depth+1)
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
	switch n := path.Base(w[0].text); {
	case writers[n]:
		h.ask(ClassUnresolved, "the command writes paths it receives as arguments")
	case n == "git" || n == "gh" || shells[n] || n == "env":
		h.ask(ClassUnresolved, "the command receives arguments the floor cannot read")
	}
}

func (h *hits) shellText(w word, depth int) {
	if !w.lit {
		h.ask(ClassUnresolved, "a shell runs text that is an expansion")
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
			h.ask(ClassUnresolved, "a shell is given an argument that is an expansion")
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
					h.ask(ClassUnresolved, "a shell is told to run text that is missing")
				}
				return
			}
			if strings.ContainsRune(a.text, 's') {
				h.ask(ClassUnresolved, "a shell reads its commands from input")
				return
			}
		case fromInput(a.text):
			h.ask(ClassUnresolved, "a shell reads its commands from input")
			return
		default:
			h.script(strings.ToLower(path.Base(a.text)), args[i+1:])
			return
		}
	}
	h.ask(ClassUnresolved, "a shell reads its commands from input")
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
			h.ask(ClassUnresolved, "PowerShell is given an argument that is an expansion")
			return
		case len(opt) > 1 && strings.HasPrefix("-command", opt):
			// PowerShell runs every word after -Command, joined.
			text := make([]string, 0, len(args)-i)
			for _, w := range args[i+1:] {
				if !w.lit {
					h.ask(ClassUnresolved, "PowerShell runs text that is an expansion")
					return
				}
				text = append(text, w.text)
			}
			if len(text) == 0 || len(text) == 1 && fromInput(text[0]) {
				h.ask(ClassUnresolved, "PowerShell is told to run text it reads from input, or none")
				return
			}
			h.shell(strings.Join(text, " "), depth+1)
			return
		case powershellValued[opt] || len(opt) >= len("-ex") && strings.HasPrefix("-executionpolicy", opt):
			i++
		case opt == "-version" || opt == "-v" || opt == "-help" || opt == "-h" || opt == "-?":
			return
		case strings.HasPrefix(opt, "-e") || strings.HasPrefix(opt, "-f") || fromInput(a.text) ||
			!strings.HasPrefix(opt, "-"):
			h.ask(ClassUnresolved, "PowerShell runs input the call does not show")
			return
		}
	}
	h.ask(ClassUnresolved, "PowerShell reads its commands from input")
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
			h.ask(ClassUnresolved, "mise runs a command in a form the floor does not read")
			return
		case "run", "r":
			if i+1 < len(args) && strings.HasPrefix(args[i+1].text, "release") {
				h.ask(ClassRelease, "the release task can publish a release")
			}
			return
		}
	}
}

// script judges a planwright script that performs a reserved act itself.
func (h *hits) script(name string, args []word) {
	switch name {
	case "tower-force-push.sh":
		h.ask(ClassForcePush, "the tower's force-push helper runs on the operator's request")
	case "worker-branch-sync.sh":
		for _, a := range args {
			if a.text == "push" || !a.lit {
				h.ask(ClassForcePush, "the branch-sync push publishes a rewrite")
				return
			}
		}
	case "merge-admitted.sh":
		h.deny(ClassMerge, "the merge helper stays refused at every tier and value until it is ruled on")
	case "mc-config.sh":
		for _, a := range args {
			if a.text == "set" || a.text == "unset" || !a.lit {
				h.deny(ClassSelfPermission, "mc-config writes the policy a session runs under")
				return
			}
		}
	case "kickoff-spec-push.sh":
		h.ask(ClassSpecSignoff, "the kickoff push publishes a signed spec")
	}
}
