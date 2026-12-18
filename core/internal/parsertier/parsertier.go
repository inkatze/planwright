// Package parsertier is the engine's parser tier: on a host with no sandbox it
// parses a shell call into a syntax tree and allows it only when every word it
// judges is literal after quote removal and the allow-list names each command
// and option. Anything it cannot read that far asks. An outward act in shell
// text is refused, not parsed: the core's typed verbs perform those.
package parsertier

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"regexp"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/engine"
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
}

// New builds the tier. sandboxed reports whether a session's shell runs under
// the host's sandbox, where this tier gives no opinion.
func New(sandboxed func(*call.Session) bool) engine.Tier {
	return tier{allow: allowList(), sandboxed: sandboxed}
}

func (tier) Name() engine.TierName { return engine.TierParser }

func ask(reason string) *engine.Verdict {
	return &engine.Verdict{Outcome: engine.Ask, Class: ClassUnknown, Reason: reason}
}

// Judge decides one shell call. Any other tool's call, or a call from a
// sandboxed session, gets no opinion.
func (t tier) Judge(row *call.Session, c call.Call) *engine.Verdict {
	if c.Tool != "Bash" || t.sandboxed == nil || t.sandboxed(row) {
		return nil
	}
	var in struct {
		Command *string `json:"command"`
	}
	if err := json.Unmarshal(c.Input, &in); err != nil || in.Command == nil || strings.TrimSpace(*in.Command) == "" {
		return ask("the shell call's command is unreadable")
	}
	f, err := syntax.NewParser(syntax.Variant(syntax.LangBash)).Parse(strings.NewReader(*in.Command), "")
	if err != nil {
		return ask("the command does not parse as shell")
	}
	if len(f.Stmts) == 0 {
		return ask("the command runs nothing the parser tier reads")
	}
	var first *engine.Verdict
	for _, s := range f.Stmts {
		v := t.stmt(s)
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
func (t tier) stmt(s *syntax.Stmt) *engine.Verdict {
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
	var found *engine.Verdict
	syntax.Walk(s, func(n syntax.Node) bool {
		if c, ok := n.(*syntax.CallExpr); ok && found == nil {
			found = outward(c)
		}
		return found == nil
	})
	if found != nil {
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
			if v := redirect(r); v != nil {
				return v
			}
		}
	}
	for _, c := range calls {
		if v := t.command(c); v != nil {
			return v
		}
	}
	return &engine.Verdict{Outcome: engine.Allow, Class: ClassRead,
		Reason: "every word is literal and the allow-list names each command and option"}
}

// redirect judges a redirection: reading a literal file and duplicating a
// descriptor pass; a here-document, a write or a target that is not literal
// asks.
func redirect(r *syntax.Redirect) *engine.Verdict {
	switch r.Op {
	case syntax.Hdoc, syntax.DashHdoc, syntax.WordHdoc:
		return ask("the command feeds a here-document, which the parser tier does not judge")
	case syntax.RdrIn:
		if _, ok := literal(r.Word); !ok {
			return ask("a redirection target is not literal")
		}
		return nil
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

// command judges one simple command against the allow-list.
func (t tier) command(c *syntax.CallExpr) *engine.Verdict {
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
	rest := words[1+len(e.sub):]
	for i := 0; i < len(rest); i++ {
		w := rest[i]
		switch {
		case w == "--":
			return nil
		case !strings.HasPrefix(w, "-") || w == "-":
			continue
		}
		takes, ok := e.opts[w]
		if ok && takes {
			if i+1 >= len(rest) {
				return ask("the option " + w + " has no value")
			}
			i++
			continue
		}
		if ok {
			continue
		}
		if n, _, eq := strings.Cut(w, "="); eq && strings.HasPrefix(n, "--") && e.opts[n] {
			continue
		}
		return ask("the allow-list does not name the option " + w + " for " + strings.Join(append([]string{name}, e.sub...), " "))
	}
	return nil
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
	"gh pr create": verb.PRWrite, "gh pr edit": verb.PRWrite, "gh pr close": verb.PRWrite, "gh pr reopen": verb.PRWrite,
	"gh pr ready": verb.ReadyFlip, "gh pr merge": verb.MergeAdmit, "gh pr review": verb.PRReview,
	"gh pr comment": verb.Message, "gh issue comment": verb.Message,
	"gh issue create": "", "gh issue edit": "", "gh issue close": "", "gh issue reopen": "",
	"gh release create": verb.ReleaseCreate, "gh release edit": "", "gh release upload": "", "gh release delete": "",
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
var gitValued = []string{"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--super-prefix", "--config-env"}

// outward finds an outward act in a command: a push or mail from git, a
// write from gh. It reads past words it cannot read only where they cannot
// be the act's own words, and asks where they could be.
func outward(c *syntax.CallExpr) *engine.Verdict {
	if len(c.Args) == 0 {
		return nil
	}
	name, ok := literal(c.Args[0])
	if !ok {
		return nil
	}
	word := func(i int) (string, bool) { return literal(c.Args[i]) }
	switch name {
	case "git":
		for i := 1; i < len(c.Args); i++ {
			w, ok := word(i)
			switch {
			case !ok:
				return ask("git's subcommand is not literal, so the parser tier cannot tell whether it pushes")
			case slices.Contains(gitValued, w):
				i++
			case strings.HasPrefix(w, "-"):
			default:
				if v, out := outwardActs["git "+w]; out {
					return refuse("git "+w, v)
				}
				return nil
			}
		}
	case "gh":
		if len(c.Args) < 3 {
			return nil
		}
		group, ok1 := word(1)
		act, ok2 := word(2)
		if !ok1 || !ok2 {
			return ask("gh's subcommand is not literal, so the parser tier cannot tell whether it writes")
		}
		if v, out := outwardActs["gh "+group+" "+act]; out {
			return refuse("gh "+group+" "+act, v)
		}
		if group == "api" {
			return ghAPI(c)
		}
	}
	return nil
}

// ghAPI refuses a gh api call that writes: a method other than GET, or a
// field or input, which makes it a POST.
func ghAPI(c *syntax.CallExpr) *engine.Verdict {
	for i := 2; i < len(c.Args); i++ {
		w, ok := literal(c.Args[i])
		if !ok {
			return ask("a gh api argument is not literal, so the parser tier cannot tell whether it writes")
		}
		method := ""
		switch {
		case w == "-X" || w == "--method":
			if i+1 < len(c.Args) {
				method, ok = literal(c.Args[i+1])
				if !ok {
					return ask("gh api's method is not literal")
				}
			}
		case strings.HasPrefix(w, "--method="):
			method = strings.TrimPrefix(w, "--method=")
		case strings.HasPrefix(w, "-X") && len(w) > 2:
			method = w[2:]
		case slices.Contains([]string{"-f", "-F", "--field", "--raw-field", "--input"}, w),
			strings.HasPrefix(w, "--field="), strings.HasPrefix(w, "--raw-field="), strings.HasPrefix(w, "--input="):
			return refuse("gh api with a field", "")
		}
		if method != "" && !strings.EqualFold(method, "GET") {
			return refuse("gh api "+method, "")
		}
	}
	return nil
}

// entry is one allow-list line: the subcommand words and the options, each
// marked when it takes a value.
type entry struct {
	sub  []string
	opts map[string]bool
}

type allowed map[string][]entry

var (
	wordShape   = regexp.MustCompile(`^[a-z][a-z0-9._-]*$`)
	optionShape = regexp.MustCompile(`^--?[A-Za-z0-9][A-Za-z0-9-]*:?$`)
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
		e := entry{opts: map[string]bool{}}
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
				name, takes := strings.CutSuffix(o, ":")
				e.opts[name] = takes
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
