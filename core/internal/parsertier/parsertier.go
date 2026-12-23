// Package parsertier is the engine's parser tier: on a host with no sandbox it
// parses a shell call into a syntax tree and allows it only when every word it
// judges is literal after quote removal and the allow-list names each command
// and option. Anything it cannot read that far asks, as does a read that
// reaches a forge credential source. An outward act in shell text is refused,
// not parsed: the core's typed verbs perform those.
package parsertier

import (
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/credsrc"
	"github.com/inkatze/planwright/core/internal/engine"
	"github.com/inkatze/planwright/core/internal/shellparse"
	"github.com/inkatze/planwright/core/internal/verb"

	"mvdan.cc/sh/v3/syntax"
)

//go:embed allow.tsv
var committed string

// The verdict classes the tier gives.
const (
	ClassOutward = "outward"
	ClassRead    = "read"
	ClassUnknown = "unknown"
)

type tier struct {
	allow     allowed
	sandboxed func(*call.Session) bool
	// creds are the credential files and sockets the sandbox would hide.
	creds   []string
	resolve func(string) (string, bool)
	links   func(string) bool
	// foldCase compares paths in any letter case, as a case-insensitive
	// volume (macOS's default) opens them.
	foldCase bool
}

// Config is what the tier needs of its host.
type Config struct {
	// Sandboxed reports whether a session's shell runs under the host's
	// sandbox, where this tier gives no opinion.
	Sandboxed func(*call.Session) bool
	// Home is the sessions' home, under which the credential sources lie.
	Home string
	// ConfigEnv holds the values of the variables that move a credential
	// directory, as the sandbox profile reads them.
	ConfigEnv map[string]string
	// Resolve gives where a path leads once its links are followed, or false
	// when it cannot tell; nil follows them on the host.
	Resolve func(string) (string, bool)
	// Links reports whether a tree may hold a link a recursive read would
	// follow; nil walks the host's tree.
	Links func(string) bool
}

// walkBound is how many entries treeLinks reads before it stops looking and
// reports that the tree may hold a link.
const walkBound = 10000

// treeLinks walks a tree on the host and reports whether it may hold a link:
// one it finds, an entry it cannot read, or more entries than it reads. A
// tree that does not exist holds none.
func treeLinks(root string) bool {
	if _, err := os.Lstat(root); errors.Is(err, fs.ErrNotExist) {
		return false
	}
	seen, linked := 0, false
	err := filepath.WalkDir(root, func(_ string, d fs.DirEntry, err error) error {
		seen++
		switch {
		case err != nil, seen > walkBound, d.Type()&fs.ModeSymlink != 0:
			linked = true
			return fs.SkipAll
		}
		return nil
	})
	return linked || err != nil
}

// New builds the tier, refusing a configuration that cannot tell a sandboxed
// session or place the credential sources.
func New(cfg Config) (engine.Tier, error) {
	if cfg.Sandboxed == nil {
		return nil, errors.New("parsertier: no way to tell a sandboxed session")
	}
	if !path.IsAbs(cfg.Home) || path.Clean(cfg.Home) != cfg.Home {
		return nil, fmt.Errorf("parsertier: the home %q is not a clean absolute path", cfg.Home)
	}
	creds, err := credsrc.Files(cfg.Home, cfg.ConfigEnv)
	if err != nil {
		return nil, err
	}
	resolve, links := cfg.Resolve, cfg.Links
	if resolve == nil {
		resolve = followLinks
	}
	if links == nil {
		links = treeLinks
	}
	// A source reached through a link of its own is named by where it leads
	// as well.
	for _, c := range slices.Clone(creds) {
		if r, ok := resolve(c); ok && !slices.Contains(creds, r) {
			creds = append(creds, r)
		}
	}
	return tier{allow: allowList(), sandboxed: cfg.Sandboxed, creds: creds, resolve: resolve, links: links,
		foldCase: runtime.GOOS == "darwin"}, nil
}

// followLinks resolves a path's links on the host. The part of the path that
// does not exist yet holds no link; a part it cannot read leaves it unresolved.
func followLinks(p string) (string, bool) {
	var rest []string
	cur := p
	for {
		_, err := os.Lstat(cur)
		if err == nil {
			break
		}
		if !errors.Is(err, fs.ErrNotExist) {
			return "", false
		}
		parent := filepath.Dir(cur)
		if parent == cur {
			break
		}
		rest = append([]string{filepath.Base(cur)}, rest...)
		cur = parent
	}
	r, err := filepath.EvalSymlinks(cur)
	if err != nil {
		return "", false
	}
	return filepath.Join(append([]string{r}, rest...)...), true
}

func (tier) Name() engine.TierName { return engine.TierParser }

func ask(reason string) *engine.Verdict {
	return &engine.Verdict{Outcome: engine.Ask, Class: ClassUnknown, Reason: reason}
}

// place is where a call runs: the session's worktree and the call's
// working directory.
type place struct{ worktree, cwd string }

// Judge decides one shell call. Any other tool's call, or a call from a
// sandboxed session, gets no opinion.
func (t tier) Judge(row *call.Session, c call.Call) *engine.Verdict {
	if c.Tool != "Bash" || t.sandboxed(row) {
		return nil
	}
	var in struct {
		Command *string `json:"command"`
	}
	if err := json.Unmarshal(c.Input, &in); err != nil || in.Command == nil || strings.TrimSpace(*in.Command) == "" {
		return ask("the shell call's command is unreadable")
	}
	f, err := shellparse.Parse(*in.Command)
	if errors.Is(err, shellparse.ErrLimit) {
		return ask("the command passes a parsing limit, so it cannot be worked out")
	}
	if err != nil {
		return ask("the command does not parse as shell")
	}
	if len(f.Stmts) == 0 {
		return ask("the command runs nothing the parser tier reads")
	}
	at := place{cwd: c.Cwd}
	if row != nil {
		at.worktree = row.Worktree
	}
	var first *engine.Verdict
	for _, s := range f.Stmts {
		v := t.stmt(s, at)
		if v.Outcome == engine.Deny {
			return v
		}
		if first == nil || first.Outcome == engine.Allow && v.Outcome != engine.Allow {
			first = v
		}
	}
	return first
}

// stmt judges one statement: an outward act anywhere in it refuses the whole,
// and otherwise each command and redirection must be one the tier allows.
func (t tier) stmt(s *syntax.Stmt, at place) *engine.Verdict {
	switch {
	case s.Negated, s.Background, s.Coprocess:
		return ask("the statement is negated, backgrounded or a coprocess, which the parser tier does not read")
	}
	var calls []*syntax.CallExpr
	var other bool
	var flatten func(*syntax.Stmt) []*syntax.Stmt
	flatten = func(s *syntax.Stmt) []*syntax.Stmt {
		switch c := s.Cmd.(type) {
		case *syntax.CallExpr:
			calls = append(calls, c)
		case *syntax.BinaryCmd:
			if c.Op == syntax.AndStmt || c.Op == syntax.OrStmt || c.Op == syntax.Pipe {
				return append(append([]*syntax.Stmt{s}, flatten(c.X)...), flatten(c.Y)...)
			}
			other = true
		default:
			other = true
		}
		return []*syntax.Stmt{s}
	}
	stmts := flatten(s)
	// An outward act is found even inside a construct the tier does not read,
	// a substitution or a subshell among them.
	if found := acts(s); found != nil {
		return found
	}
	if other {
		return ask("the command uses a shell construct the parser tier does not read (a subshell, block, loop, test, function, declaration or the like)")
	}
	for _, st := range stmts {
		if st != s && (st.Negated || st.Background || st.Coprocess) {
			return ask("a piped or listed command is negated, backgrounded or a coprocess")
		}
		for _, r := range st.Redirs {
			if v := t.redirect(r, at); v != nil {
				return v
			}
		}
	}
	for _, c := range calls {
		if v := t.command(c, at); v != nil {
			return v
		}
	}
	return &engine.Verdict{Outcome: engine.Allow, Class: ClassRead,
		Reason: "every word is literal and the allow-list names each command and option"}
}

// redirect judges a redirection: reading a literal file and duplicating a
// descriptor pass; a here-document, a write or a target that is not literal
// asks.
func (t tier) redirect(r *syntax.Redirect, at place) *engine.Verdict {
	switch r.Op {
	case syntax.Hdoc, syntax.DashHdoc, syntax.WordHdoc:
		return ask("the command feeds a here-document, which the parser tier does not judge")
	case syntax.RdrIn:
		w, ok := literal(r.Word)
		if !ok {
			return ask("a redirection target is not literal")
		}
		return t.credentialRead(w, false, at.cwd)
	case syntax.DplOut, syntax.DplIn:
		if w, ok := literal(r.Word); ok && (w == "-" || strings.Trim(w, "0123456789") == "" && w != "") {
			return nil
		}
		return ask("a redirection duplicates onto a word that is not a descriptor")
	case syntax.RdrOut, syntax.AppOut, syntax.RdrInOut, syntax.RdrClob, syntax.AppClob,
		syntax.RdrAll, syntax.RdrAllClob, syntax.AppAll, syntax.AppAllClob:
	}
	return ask("the command redirects output to a file, a write the parser tier does not judge")
}

// command judges one simple command against the allow-list, then its
// operands.
func (t tier) command(c *syntax.CallExpr, at place) *engine.Verdict {
	if len(c.Assigns) > 0 {
		return ask("the command sets a variable, which can change what it runs")
	}
	if len(c.Args) == 0 {
		return ask("the command runs nothing the parser tier reads")
	}
	words := make([]string, len(c.Args))
	for i, a := range c.Args {
		w, ok := literal(a)
		if !ok {
			if i == 0 {
				return ask("the command's name is not literal (an expansion, a pattern or a tilde)")
			}
			return ask(fmt.Sprintf("argument %d is not literal after quote removal (an expansion, a pattern or a tilde)", i))
		}
		words[i] = w
	}
	name := words[0]
	switch {
	case strings.Contains(name, "/"):
		return ask("the command runs a file, which may be one the session wrote")
	case name == "eval" || name == "source" || name == "." || name == "alias":
		return ask("the command is " + name + ", whose text the parser tier cannot read")
	}
	var e *entry
	for i := range t.allow[name] {
		cand := &t.allow[name][i]
		if len(words) > len(cand.sub) && slices.Equal(words[1:1+len(cand.sub)], cand.sub) {
			e = cand
			break
		}
	}
	if e == nil {
		return ask("the allow-list does not name " + strings.Join(words[:min(len(words), 3)], " "))
	}
	r := read{cmd: name, values: map[string][]string{}}
	rest := words[1+len(e.sub):]
	options := true
	for i := 0; i < len(rest); i++ {
		w := rest[i]
		switch {
		case !options || w == "-" || !strings.HasPrefix(w, "-"):
			r.operands = append(r.operands, w)
			continue
		case w == "--":
			options = false
			continue
		}
		opt, value, consumes, ok := e.option(w)
		if !ok {
			return ask("the allow-list does not name the option " + w + " for " + strings.Join(append([]string{name}, e.sub...), " "))
		}
		if consumes {
			if i+1 >= len(rest) {
				return ask("the option " + w + " has no value")
			}
			i++
			value = rest[i]
		}
		r.flags = append(r.flags, opt)
		r.values[opt] = append(r.values[opt], value)
	}
	return t.operands(r, at)
}

// read is one allowed command's words, sorted: its options, each option's
// values, and its operands.
type read struct {
	cmd      string
	flags    []string
	values   map[string][]string
	operands []string
}

// ownerRepo is gh's OWNER/REPO with no host part.
var ownerRepo = regexp.MustCompile(`^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$`)

// recursive are the short options that make a command read a whole tree.
var recursive = map[string]string{"grep": "rR", "ls": "R", "diff": "r"}

// readsNothing are the allowed commands that never open their operands.
var readsNothing = map[string]bool{"echo": true, "basename": true, "dirname": true, "pwd": true}

// operands judges what an allowed command reads: gh only from the one forge,
// git only inside the worktree, and nothing at or holding a credential
// source.
func (t tier) operands(r read, at place) *engine.Verdict {
	if r.cmd == "gh" {
		for _, repo := range append(r.values["-R"], r.values["--repo"]...) {
			if !ownerRepo.MatchString(repo) {
				return ask("gh's repository " + repo + " is not OWNER/REPO, and a host would send the forge token elsewhere")
			}
		}
		for _, o := range r.operands {
			if strings.Contains(o, "://") || strings.Contains(o, "@") {
				return ask("gh is given a URL or a host, which may send the forge token elsewhere")
			}
		}
		return nil
	}
	if r.cmd == "git" {
		inside := path.IsAbs(at.cwd) && path.IsAbs(at.worktree) && within(path.Clean(at.cwd), path.Clean(at.worktree))
		for _, o := range r.operands {
			switch {
			case path.IsAbs(o) || slices.Contains(strings.Split(o, "/"), ".."):
				return ask("git's operand " + o + " is absolute or climbs, and git compares files outside a repository on its own")
			case !inside:
				return ask("git runs outside the session's worktree, where it compares any two files it is given")
			}
		}
	}
	if readsNothing[r.cmd] {
		return nil
	}
	paths := r.operands
	if r.cmd == "grep" && len(r.values["-e"]) == 0 && len(paths) > 0 {
		paths = paths[1:]
	}
	// diff prints a file only one side of two directories has in full, so a
	// directory operand is judged as read at any depth: plain diff reaches
	// only the files directly inside it, and the wider ask is the safe side.
	deep := r.cmd == "diff"
	for _, f := range r.flags {
		deep = deep || !strings.HasPrefix(f, "--") && strings.ContainsAny(f[1:], recursive[r.cmd])
	}
	if deep && len(paths) == 0 {
		paths = []string{"."}
	}
	for _, p := range paths {
		if v := t.credentialRead(p, deep, at.cwd); v != nil {
			return v
		}
	}
	return nil
}

// credentialRead asks for a path at or under a credential source, or, read
// recursively, one holding a source.
func (t tier) credentialRead(p string, deep bool, cwd string) *engine.Verdict {
	// The kernel climbs from where a link leads, which cleaning the path as
	// text would hide.
	if slices.Contains(strings.Split(p, "/"), "..") {
		return ask(p + " climbs with .., and a link before the climb can send it anywhere")
	}
	if !path.IsAbs(p) {
		if !path.IsAbs(cwd) {
			return ask("the call has no working directory to place the relative path " + p)
		}
		p = path.Join(cwd, p)
	}
	p = path.Clean(p)
	if v := intoProcess(p, deep); v != nil {
		return v
	}
	leads, ok := t.resolve(p)
	if !ok {
		return ask("the links on " + p + " cannot be resolved, so the parser tier cannot tell where it leads")
	}
	if v := intoProcess(path.Clean(leads), deep); v != nil {
		return v
	}
	if deep && t.links(path.Clean(leads)) {
		return ask("a recursive read of " + p + " follows links inside it, which the parser tier cannot place")
	}
	for _, cand := range []string{p, path.Clean(leads)} {
		if t.foldCase {
			cand = strings.ToLower(cand)
			if within(cand, dataVolume) {
				cand = "/" + strings.TrimPrefix(strings.TrimPrefix(cand, dataVolume), "/")
			}
		}
		for _, src := range t.creds {
			if t.foldCase {
				src = strings.ToLower(src)
			}
			switch {
			case within(cand, src):
				return ask(p + " is at or under " + src + ", a forge credential source the sandbox would hide")
			case deep && within(src, cand):
				return ask("a recursive read of " + p + " reaches " + src + ", a forge credential source the sandbox would hide")
			}
		}
	}
	return nil
}

// intoProcess asks for a clean path that reaches into a process: a
// descriptor, a process's environment, or its root, working directory or
// descriptors, which lead anywhere.
func intoProcess(p string, deep bool) *engine.Verdict {
	if within(p, "/dev/fd") || deep && within("/proc", p) {
		return ask(p + " reaches another place through /proc or a descriptor, which the parser tier cannot place")
	}
	if !within(p, "/proc") {
		return nil
	}
	if deep {
		return ask("a recursive read of " + p + " reaches processes' environments and roots")
	}
	for _, s := range strings.Split(p, "/")[2:] {
		if s == "root" || s == "cwd" || s == "fd" || s == "environ" {
			return ask(p + " reaches a process's environment or another place, which the parser tier cannot place")
		}
	}
	return nil
}

// dataVolume is where macOS's firmlinks lead, in folded case.
const dataVolume = "/system/volumes/data"

// within reports whether p is dir or lies under it.
func within(p, dir string) bool {
	return p == dir || strings.HasPrefix(p, strings.TrimSuffix(dir, "/")+"/")
}

// literal is a word's text after quote removal, or false when any part of it
// is an expansion, a pattern or a tilde the shell would change.
func literal(w *syntax.Word) (string, bool) {
	if w == nil {
		return "", false
	}
	var b strings.Builder
	for _, p := range w.Parts {
		switch p := p.(type) {
		case *syntax.Lit:
			s, ok := unquoted(p.Value)
			if !ok {
				return "", false
			}
			b.WriteString(s)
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
				b.WriteString(inDouble(l.Value))
			}
		default:
			return "", false
		}
	}
	return b.String(), true
}

// unquoted removes an unquoted run's backslashes, refusing a glob, brace or
// tilde character the shell would act on.
func unquoted(v string) (string, bool) {
	var b strings.Builder
	for i := 0; i < len(v); i++ {
		switch ch := v[i]; ch {
		case '\\':
			if i+1 < len(v) {
				i++
				if v[i] != '\n' {
					b.WriteByte(v[i])
				}
			}
		case '*', '?', '[', ']', '{', '}', '~':
			return "", false
		default:
			b.WriteByte(ch)
		}
	}
	return b.String(), true
}

// inDouble removes the backslashes a double-quoted run's escapes take.
func inDouble(v string) string {
	var b strings.Builder
	for i := 0; i < len(v); i++ {
		if v[i] == '\\' && i+1 < len(v) && strings.IndexByte("$`\"\\\n", v[i+1]) >= 0 {
			i++
			if v[i] == '\n' {
				continue
			}
		}
		b.WriteByte(v[i])
	}
	return b.String()
}

// outwardActs maps an outward act in shell text to the typed verb that
// performs it; an empty verb is an act no verb performs from a session.
var outwardActs = map[string]string{
	"git push": verb.Push, "git send-email": "",
	"gh pr create": verb.PRWrite, "gh pr new": verb.PRWrite, "gh pr edit": verb.PRWrite, "gh pr close": verb.PRWrite, "gh pr reopen": verb.PRWrite,
	"gh pr ready": verb.ReadyFlip, "gh pr merge": verb.MergeAdmit, "gh pr review": verb.PRReview,
	"gh pr comment": verb.Message, "gh issue comment": verb.Message,
	"gh issue create": "", "gh issue new": "", "gh issue edit": "", "gh issue close": "", "gh issue reopen": "",
	"gh release create": verb.ReleaseCreate, "gh release new": verb.ReleaseCreate, "gh release edit": "",
	"gh release upload": "", "gh release delete": "",
}

// VerbsNamed lists the verbs an outward refusal names, sorted.
func VerbsNamed() []string {
	var out []string
	for _, v := range outwardActs {
		if v != "" && !slices.Contains(out, v) {
			out = append(out, v)
		}
	}
	slices.Sort(out)
	return out
}

func refuse(act, v string) *engine.Verdict {
	r := "an outward act (" + act + ") in shell text is refused on a host with no sandbox"
	if v != "" {
		r += "; the core's `" + v + "` verb performs it"
	} else {
		r += "; no typed verb performs it from a session"
	}
	return &engine.Verdict{Outcome: engine.Deny, Class: ClassOutward, Reason: r}
}

// gitValued are git's global options that take the next word as a value.
var gitValued = []string{"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--config-env", "--attr-source"}

// wrappers run a command they are given. Their own syntax varies (a
// duration, a mask, a lock file, options with and without values), so the
// tier does not parse it: any later word naming git, gh or another wrapper
// is read as the command it runs. Each maps to its options whose value is a
// command string it runs.
var wrappers = map[string][]string{
	"env": {"-S", "--split-string"}, "command": nil, "builtin": nil, "exec": nil, "nohup": nil, "nice": nil,
	"timeout": nil, "xargs": nil, "sudo": nil, "doas": nil, "stdbuf": nil, "ionice": nil, "setsid": nil,
	"time": nil, "chronic": nil, "taskset": nil, "chrt": nil, "unbuffer": nil,
	"flock": {"-c", "--command"}, "script": {"-c", "--command"},
	"sh": nil, "bash": nil, "zsh": nil, "dash": nil, "ksh": nil,
}

// shells read -c as a flag rather than an option with a value; shellString
// reads their command string.
var shells = map[string]bool{"sh": true, "bash": true, "zsh": true, "dash": true, "ksh": true}

// shellString finds an outward act in the command string a shell runs: with
// c among its short options, the first operand after them. A word it cannot
// read before that operand could be the -c, so it asks.
func shellString(args []*syntax.Word) *engine.Verdict {
	c, i := false, 0
	for ; i < len(args); i++ {
		w, ok := literal(args[i])
		if !ok {
			return ask("a shell is given a word the parser tier cannot read")
		}
		if w == "--" || w == "-" {
			i++
			break
		}
		if len(w) < 2 || w[0] != '-' && w[0] != '+' {
			break
		}
		if strings.HasPrefix(w, "--") {
			if w == "--rcfile" || w == "--init-file" {
				i++
			}
			continue
		}
		c = c || w[0] == '-' && strings.ContainsRune(w[1:], 'c')
		// -o and -O name a shell option in the next word.
		if last := w[len(w)-1]; last == 'o' || last == 'O' {
			i++
		}
	}
	switch {
	case !c:
		return nil
	case i >= len(args):
		return ask("a shell's -c has no command string")
	}
	s, ok := literal(args[i])
	if !ok {
		return ask("a shell runs a command string the parser tier cannot read")
	}
	return inString(s)
}

// outward finds an outward act in a command, behind any path or wrapper: a
// push or mail from git, a write from gh. It asks where a word it cannot read
// could be the act's own.
func outward(c *syntax.CallExpr) *engine.Verdict { return act(c.Args) }

func act(args []*syntax.Word) *engine.Verdict {
	if len(args) == 0 {
		return nil
	}
	name, ok := literal(args[0])
	if !ok {
		return nil
	}
	base := path.Base(name)
	if shells[base] {
		v := shellString(args[1:])
		if v != nil && v.Outcome == engine.Deny {
			return v
		}
		if w := wrapped(args[1:], nil); w != nil && (v == nil || w.Outcome == engine.Deny) {
			return w
		}
		return v
	}
	if strs, wrap := wrappers[base]; wrap {
		return wrapped(args[1:], strs)
	}
	switch base {
	case "git":
		return gitAct(args)
	case "gh":
		return ghAct(args)
	}
	return nil
}

// wrapped reads what a wrapper runs: a command string one of its options
// gives, and every later word naming git, gh or a wrapper. A refusal
// anywhere wins over an ask.
func wrapped(args []*syntax.Word, strs []string) *engine.Verdict {
	var asked *engine.Verdict
	// An inner wrapper reads every word after it, so once one has, the rest
	// are read only for this wrapper's own command string: reading them as
	// commands again would repeat the inner work once more per wrapper. The
	// inner name may be only an option's value, so the string still counts.
	inner := false
	for i := range args {
		if inner && len(strs) == 0 {
			break
		}
		w, ok := literal(args[i])
		if !ok {
			continue
		}
		var v *engine.Verdict
		if s, has, readable := commandString(w, args, i, strs); has {
			v = ask("a wrapper runs a command string the parser tier cannot read")
			if readable {
				v = inString(s)
			}
		} else if _, wrap := wrappers[path.Base(w)]; !inner && (wrap || path.Base(w) == "git" || path.Base(w) == "gh") {
			v, inner = act(args[i:]), wrap
		}
		switch {
		case v == nil:
		case v.Outcome == engine.Deny:
			return v
		case asked == nil:
			asked = v
		}
	}
	return asked
}

// commandString reads the command string a wrapper option at args[i] gives:
// whether w is such an option, and whether its value is literal.
func commandString(w string, args []*syntax.Word, i int, strs []string) (s string, has, readable bool) {
	for _, o := range strs {
		long := strings.HasPrefix(o, "--")
		switch {
		case w == o:
			if i+1 >= len(args) {
				return "", true, false
			}
			s, ok := literal(args[i+1])
			return s, true, ok
		case long && strings.HasPrefix(w, o+"="):
			return w[len(o)+1:], true, true
		case !long && len(w) > len(o) && strings.HasPrefix(w, o):
			return w[len(o):], true, true
		// Clustered with other short options, the letter takes the rest of the
		// word, or the next word when it ends the cluster.
		case !long && !strings.HasPrefix(w, "--") && strings.HasPrefix(w, "-") && strings.IndexByte(w[2:], o[1]) >= 0:
			k := 2 + strings.IndexByte(w[2:], o[1])
			if k+1 < len(w) {
				return w[k+1:], true, true
			}
			if i+1 >= len(args) {
				return "", true, false
			}
			s, ok := literal(args[i+1])
			return s, true, ok
		}
	}
	return "", false, false
}

// inString finds an outward act in a command string a wrapper or an alias
// runs.
func inString(s string) *engine.Verdict {
	f, err := shellparse.Parse(s)
	if errors.Is(err, shellparse.ErrLimit) {
		return ask("a command string passes a parsing limit, so it cannot be worked out")
	}
	if err != nil {
		return ask("a command string does not parse as shell")
	}
	return acts(f)
}

// acts finds an outward act anywhere under n, a substitution or a subshell
// among the places: the first refusal, or else the first ask.
func acts(n syntax.Node) *engine.Verdict {
	var denied, asked *engine.Verdict
	syntax.Walk(n, func(n syntax.Node) bool {
		if c, ok := n.(*syntax.CallExpr); ok {
			switch v := outward(c); {
			case v == nil:
			case v.Outcome == engine.Deny:
				denied = v
			case asked == nil:
				asked = v
			}
		}
		return denied == nil
	})
	if denied != nil {
		return denied
	}
	return asked
}

// gitAct reads git's subcommand past its global options, following an alias
// a -c option defines.
func gitAct(args []*syntax.Word) *engine.Verdict {
	aliases, unread := map[string]string{}, map[string]bool{}
	setting := func(opt, v string) {
		key, val, _ := strings.Cut(v, "=")
		name, ok := strings.CutPrefix(strings.ToLower(key), "alias.")
		switch {
		case !ok:
		case opt == "-c":
			aliases[name] = val
		default:
			unread[name] = true
		}
	}
	for i := 1; i < len(args); i++ {
		w, ok := literal(args[i])
		switch {
		case !ok:
			return ask("git's subcommand is not literal, so the parser tier cannot tell whether it pushes")
		case w == "-c" || w == "--config-env":
			if i+1 < len(args) {
				if v, ok := literal(args[i+1]); ok {
					setting(w, v)
				}
			}
			i++
		case strings.HasPrefix(w, "--config-env="):
			setting("--config-env", strings.TrimPrefix(w, "--config-env="))
		case slices.Contains(gitValued, w):
			i++
		case strings.HasPrefix(w, "-"):
		default:
			if v, out := outwardActs["git "+w]; out {
				return refuse("git "+w, v)
			}
			if a, ok := aliases[strings.ToLower(w)]; ok {
				return gitAlias(w, a, aliases, 0)
			}
			if unread[strings.ToLower(w)] {
				return ask("git's alias " + w + " comes from the environment, which the parser tier does not read")
			}
			return nil
		}
	}
	return nil
}

// aliasDepth is how many aliases deep the tier follows a chain before it asks.
const aliasDepth = 8

// gitAlias judges what a git alias runs: past any global options it leads
// with, and through any alias it names in turn.
func gitAlias(name, val string, aliases map[string]string, depth int) *engine.Verdict {
	if s, ok := strings.CutPrefix(val, "!"); ok {
		if v := inString(s); v != nil && v.Outcome == engine.Deny {
			return v
		}
		return ask("git's alias " + name + " runs a shell command the parser tier does not judge")
	}
	f := strings.Fields(val)
	for len(f) > 0 && strings.HasPrefix(f[0], "-") {
		if slices.Contains(gitValued, f[0]) && len(f) > 1 {
			f = f[1:]
		}
		f = f[1:]
	}
	if len(f) == 0 {
		return nil
	}
	if v, out := outwardActs["git "+f[0]]; out {
		return refuse("git "+name+", an alias of git "+f[0], v)
	}
	if next, ok := aliases[strings.ToLower(f[0])]; ok {
		if depth >= aliasDepth {
			return ask("git's alias " + name + " leads through more aliases than the parser tier follows")
		}
		return gitAlias(f[0], next, aliases, depth+1)
	}
	return nil
}

// ghAct reads gh's group and act wherever its repository option sits.
func ghAct(args []*syntax.Word) *engine.Verdict {
	var words []string
	api := 0
	for i := 1; i < len(args) && len(words) < 2; i++ {
		w, ok := literal(args[i])
		switch {
		case !ok:
			return ask("gh's subcommand is not literal, so the parser tier cannot tell whether it writes")
		case w == "-R" || w == "--repo":
			i++
			continue
		case strings.HasPrefix(w, "--repo=") || strings.HasPrefix(w, "-R"):
			continue
		}
		words = append(words, w)
		if len(words) == 1 {
			api = i + 1
		}
	}
	if len(words) < 2 {
		return nil
	}
	if v, out := outwardActs["gh "+words[0]+" "+words[1]]; out {
		return refuse("gh "+words[0]+" "+words[1], v)
	}
	if words[0] == "api" {
		return ghAPI(args[api:])
	}
	return nil
}

// ghAPI refuses a gh api call that writes: a method other than GET, or a
// field or input, which makes it a POST.
func ghAPI(args []*syntax.Word) *engine.Verdict {
	for i := range args {
		w, ok := literal(args[i])
		if !ok {
			return ask("a gh api argument is not literal, so the parser tier cannot tell whether it writes")
		}
		method := ""
		switch {
		case w == "-X" || w == "--method":
			if i+1 < len(args) {
				method, ok = literal(args[i+1])
				if !ok {
					return ask("gh api's method is not literal")
				}
			}
		case strings.HasPrefix(w, "--method="):
			method = strings.TrimPrefix(w, "--method=")
		case strings.HasPrefix(w, "--field"), strings.HasPrefix(w, "--raw-field"), strings.HasPrefix(w, "--input"):
			return refuse("gh api with a field", "")
		case strings.HasPrefix(w, "-") && !strings.HasPrefix(w, "--"):
			// A short group: -i takes no value, and any other flag takes the
			// rest of the word, or the next word, as its value.
			for j := 1; j < len(w); j++ {
				switch w[j] {
				case 'i':
					continue
				case 'f', 'F':
					return refuse("gh api with a field", "")
				case 'X':
					if j+1 < len(w) {
						method = w[j+1:]
					} else if i+1 < len(args) {
						if method, ok = literal(args[i+1]); !ok {
							return ask("gh api's method is not literal")
						}
					}
				}
				break
			}
		}
		if method != "" && !strings.EqualFold(method, "GET") {
			return refuse("gh api "+method, "")
		}
	}
	return nil
}

// valueKind is how an allow-list option takes a value.
type valueKind int

const (
	// none takes no value.
	none valueKind = iota
	// next takes the next word, or a long option's after `=`.
	next
	// attached takes a value only in its own word (`--opt=v`, `-Ov`): the
	// command reads the value as optional, so it never takes the next word.
	attached
)

// entry is one allow-list line: the subcommand words and the options, each
// with how it takes a value.
type entry struct {
	sub  []string
	opts map[string]valueKind
}

// option reads one option word: its name, any value in the word itself, and
// whether its value is the next word.
func (e *entry) option(w string) (name, value string, consumes, ok bool) {
	if k, ok := e.opts[w]; ok {
		return w, "", k == next, true
	}
	if n, v, eq := strings.Cut(w, "="); eq && strings.HasPrefix(n, "--") {
		if k, ok := e.opts[n]; ok && k != none {
			return n, v, false, true
		}
	}
	if len(w) > 2 && w[1] != '-' {
		if k, ok := e.opts[w[:2]]; ok && k == attached {
			return w[:2], w[2:], false, true
		}
	}
	return "", "", false, false
}

type allowed map[string][]entry

var (
	wordShape   = regexp.MustCompile(`^[a-z][a-z0-9._-]*$`)
	optionShape = regexp.MustCompile(`^--?[A-Za-z0-9][A-Za-z0-9-]*[:=]?$`)
)

func parseAllow(text string) (allowed, error) {
	out := allowed{}
	for i, line := range strings.Split(text, "\n") {
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		bad := func(what string) error { return fmt.Errorf("allow-list line %d: %s", i+1, what) }
		cols := strings.Split(line, "\t")
		if len(cols) < 2 || len(cols) > 3 {
			return nil, bad("not a command, its subcommands and its options")
		}
		if !wordShape.MatchString(cols[0]) {
			return nil, bad("the command is malformed")
		}
		e := entry{opts: map[string]valueKind{}}
		if cols[1] != "-" {
			e.sub = strings.Split(cols[1], " ")
			for _, s := range e.sub {
				if !wordShape.MatchString(s) {
					return nil, bad("a subcommand is malformed")
				}
			}
		}
		if len(cols) == 3 && cols[2] != "" {
			for o := range strings.SplitSeq(cols[2], " ") {
				if !optionShape.MatchString(o) {
					return nil, bad(fmt.Sprintf("the option %q is malformed", o))
				}
				switch {
				case strings.HasSuffix(o, ":"):
					e.opts[strings.TrimSuffix(o, ":")] = next
				case strings.HasSuffix(o, "="):
					e.opts[strings.TrimSuffix(o, "=")] = attached
				default:
					e.opts[o] = none
				}
			}
		}
		for _, prev := range out[cols[0]] {
			if slices.Equal(prev.sub, e.sub) {
				return nil, bad("the command and subcommands are listed twice")
			}
		}
		out[cols[0]] = append(out[cols[0]], e)
	}
	return out, nil
}

func allowList() allowed {
	a, err := parseAllow(committed)
	if err != nil {
		panic("parsertier: the committed allow-list does not parse: " + err.Error())
	}
	return a
}
