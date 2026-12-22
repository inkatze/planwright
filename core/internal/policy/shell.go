package policy

import (
	"bytes"
	"encoding/json"
	"slices"
	"strings"

	"mvdan.cc/sh/v3/syntax"

	"github.com/inkatze/planwright/core/internal/call"
	"github.com/inkatze/planwright/core/internal/verb"
)

// shell matches a shell call: one command text, every command in it a plain
// list of literal words joined by && or newlines, each one a class allows.
func (p *Policy) shell(row *call.Session, c call.Call) (string, bool) {
	text, ok := command(c.Input)
	if !ok {
		return "", false
	}
	f, err := syntax.NewParser(syntax.Variant(syntax.LangBash)).Parse(strings.NewReader(text), "")
	if err != nil {
		return "", false
	}
	var lines [][]string
	for _, st := range f.Stmts {
		if !plain(st, &lines) {
			return "", false
		}
	}
	if len(lines) == 0 {
		return "", false
	}
	var names []string
	for _, words := range lines {
		name, ok := p.command(row, c, words)
		if !ok {
			return "", false
		}
		if !slices.Contains(names, name) {
			names = append(names, name)
		}
	}
	return strings.Join(names, ","), true
}

// command reads the one command text a shell call carries. A second key
// that a tool could read as the command, in any letter case, matches
// nothing: the tool may run the one not read here.
func command(input json.RawMessage) (string, bool) {
	dec := json.NewDecoder(bytes.NewReader(input))
	if tok, err := dec.Token(); err != nil || tok != json.Delim('{') {
		return "", false
	}
	var text string
	found := 0
	for dec.More() {
		tok, err := dec.Token()
		key, isKey := tok.(string)
		if err != nil || !isKey {
			return "", false
		}
		var v json.RawMessage
		if err := dec.Decode(&v); err != nil {
			return "", false
		}
		if strings.EqualFold(key, "command") {
			found++
			if key != "command" || json.Unmarshal(v, &text) != nil {
				return "", false
			}
		}
	}
	if tok, err := dec.Token(); err != nil || tok != json.Delim('}') || dec.More() || found != 1 {
		return "", false
	}
	return text, true
}

// plain collects the words of each command a statement runs, or reports a
// statement ended by ; (the documented joins are && and newlines) or one
// that is more than literal commands joined by &&.
func plain(st *syntax.Stmt, out *[][]string) bool {
	if st.Negated || st.Background || st.Coprocess || st.Disown || len(st.Redirs) > 0 || st.Semicolon.IsValid() {
		return false
	}
	switch cmd := st.Cmd.(type) {
	case *syntax.CallExpr:
		if len(cmd.Assigns) > 0 || len(cmd.Args) == 0 {
			return false
		}
		words := make([]string, 0, len(cmd.Args))
		for _, w := range cmd.Args {
			s, ok := literal(w)
			if !ok {
				return false
			}
			words = append(words, s)
		}
		*out = append(*out, words)
		return true
	case *syntax.BinaryCmd:
		return cmd.Op == syntax.AndStmt && plain(cmd.X, out) && plain(cmd.Y, out)
	}
	return false
}

// literal reads a word the shell passes as written: no expansion, glob,
// brace, tilde or escape.
func literal(w *syntax.Word) (string, bool) {
	var b strings.Builder
	for _, part := range w.Parts {
		switch p := part.(type) {
		case *syntax.Lit:
			if strings.ContainsAny(p.Value, "*?[]{}~\\") {
				return "", false
			}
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
			for _, in := range p.Parts {
				lit, ok := in.(*syntax.Lit)
				if !ok || strings.ContainsAny(lit.Value, "\\") {
					return "", false
				}
				b.WriteString(lit.Value)
			}
		default:
			return "", false
		}
	}
	return b.String(), true
}

// command finds the class that allows one command's words.
func (p *Policy) command(row *call.Session, c call.Call, words []string) (string, bool) {
	for _, cl := range p.Classes {
		for _, cmd := range cl.Commands {
			if cmd.match(row, c.Cwd, words) {
				return cl.Name, true
			}
		}
		if p.verb(cl, row, c, words) {
			return cl.Name, true
		}
	}
	return "", false
}

func (cmd Command) match(row *call.Session, cwd string, words []string) bool {
	if len(words) < len(cmd.Argv) || !slices.Equal(words[:len(cmd.Argv)], cmd.Argv) {
		return false
	}
	if cmd.Within == WritesWorktree && (row.Worktree == "" || !under(row.Worktree, cwd)) {
		return false
	}
	rest := words[len(cmd.Argv):]
	if cmd.Argv[0] == "git" && slices.ContainsFunc(rest, gitRefused) {
		return false
	}
	if cmd.Args == "unchecked" {
		return true
	}
	options := true
	for i := 0; i < len(rest); i++ {
		w := rest[i]
		switch {
		case options && w == "--":
			options = false
		case options && len(w) > 1 && w[0] == '-':
			takes, ok := cmd.option(w)
			// git and gh read some valued options' values only when attached,
			// so an option-led word after one given bare is an option.
			if !ok || takes && (i+1 >= len(rest) || strings.HasPrefix(rest[i+1], "-")) {
				return false
			}
			if takes {
				i++
			}
		case cmd.Args != "any":
			return false
		}
	}
	return true
}

// gitOutput are git's options that write a file or run a configured
// command; no git class may allow one.
var gitOutput = []string{"--output", "--output-directory", "--ext-diff", "--textconv"}

// gitRefused reports a word git may read as one of gitOutput, an abbreviation
// included, since git's option parser takes an unambiguous prefix.
func gitRefused(w string) bool {
	name, _, _ := strings.Cut(w, "=")
	return len(name) > 2 && strings.HasPrefix(name, "--") &&
		slices.ContainsFunc(gitOutput, func(o string) bool { return strings.HasPrefix(o, name) })
}

// option reports whether w is one of the command's options, and whether it
// takes the next word as its value.
func (cmd Command) option(w string) (takes, ok bool) {
	for _, o := range cmd.Options {
		name, valued := strings.CutSuffix(o, "=")
		switch {
		case w == name:
			return valued, true
		case !valued:
		case strings.HasPrefix(w, name+"="):
			return false, true
		case len(name) == 2 && name[1] != '-' && strings.HasPrefix(w, name):
			return false, true
		}
	}
	return false, false
}

// verb matches a typed verb the class names, read as the verb itself reads
// it and held to the session's row. A thread reply matches only on a thread
// every poster of which is an automated reviewer.
func (p *Policy) verb(cl Class, row *call.Session, c call.Call, words []string) bool {
	if p.root == "" || len(words) < 3 || words[0] != p.root+"/libexec/planwright" || words[1] != "verb" || !slices.Contains(cl.Verbs, words[2]) {
		return false
	}
	a, r := verb.Parse(words[2], words[3:])
	if r != nil || verb.Validate(row, a) != nil {
		return false
	}
	if words[2] == verb.ThreadReply {
		return len(c.Posters) > 0 && !slices.ContainsFunc(c.Posters, func(l string) bool { return !verb.Automated(l) })
	}
	return true
}
