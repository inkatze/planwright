package floor

import (
	"path"
	"slices"
	"strings"

	"mvdan.cc/sh/v3/syntax"
)

// maxDirs bounds the directories a place may be in; past it the place is lost.
const maxDirs = 8

// place is where a command runs: in one of dirs, "" being the directory the
// call starts in, or, when lost, perhaps in one the call does not spell. The
// zero place is that of a command that never runs.
type place struct {
	dirs []string
	lost bool
}

var (
	start       = place{dirs: []string{""}}
	adriftPlace = place{lost: true}
)

func (p place) or(q place) place {
	out := place{slices.Clone(p.dirs), p.lost || q.lost}
	for _, d := range q.dirs {
		if !slices.Contains(out.dirs, d) {
			out.dirs = append(out.dirs, d)
		}
	}
	if len(out.dirs) > maxDirs {
		return adriftPlace
	}
	return out
}

// relative reports a path that means another file in another directory.
func relative(p string) bool {
	return p != "" && !strings.ContainsRune("/~$", rune(p[0]))
}

// under is the path p names from dir.
func under(dir, p string) string {
	if dir == "" || !relative(p) {
		return p
	}
	return strings.TrimSuffix(dir, "/") + "/" + p
}

// moved is where a cd to a word lands from p. A climb may pass a link, and an
// expansion may name any directory, so each leaves the place lost. So does a
// bare name, which CDPATH may find elsewhere, beside where it most likely is.
func (p place) moved(to word) place {
	switch {
	case !to.lit || to.text == "" || to.text == "-" || to.text[0] == '+' || slices.Contains(strings.Split(to.text, "/"), ".."):
		return adriftPlace
	case !relative(to.text):
		return place{dirs: []string{to.text}}
	}
	out := place{lost: p.lost || to.text != "." && !strings.HasPrefix(to.text, "./")}
	for _, d := range p.dirs {
		if at := path.Clean(to.text); at != "." {
			d = under(d, at)
		}
		out = out.or(place{dirs: []string{d}})
	}
	return out
}

// tracker finds the place each statement of a script runs in.
type tracker struct {
	h  *hits
	at map[*syntax.Stmt]place
	// moves says the script changes directory at all, and adrift that it does
	// so where no statement shows it: in a function, by a variable cd reads, or
	// by a name it gave another meaning.
	moves, adrift bool
	// moving are the loops that hold a move, whose body may start where an
	// earlier round left.
	moving map[syntax.Node]bool
}

// cdReads are the variables that change where a cd lands.
var cdReads = wordSet(`HOME CDPATH OLDPWD PWD`)

// places maps each statement of f to where it runs, f itself running in h's
// place.
func (h *hits) places(f *syntax.File) map[*syntax.Stmt]place {
	t := &tracker{h: h, at: map[*syntax.Stmt]place{}, moving: map[syntax.Node]bool{}}
	var around []syntax.Node
	syntax.Walk(f, func(n syntax.Node) bool {
		if n == nil {
			around = around[:len(around)-1]
			return true
		}
		around = append(around, n)
		switch n := n.(type) {
		case *syntax.FuncDecl:
			t.adrift = t.adrift || n.Name != nil && (dirBuiltins[n.Name.Value] || n.Name.Value == "builtin" || n.Name.Value == "command")
		case *syntax.Assign:
			t.adrift = t.adrift || n.Name != nil && cdReads[n.Name.Value]
		case *syntax.CallExpr:
			if verb, _ := t.verb(n); verb == "" {
				break
			}
			t.moves = true
			for _, a := range around {
				switch a.(type) {
				case *syntax.FuncDecl:
					t.adrift = true
				case *syntax.WhileClause, *syntax.ForClause:
					t.moving[a] = true
				}
			}
		}
		return true
	})
	h.wanders = t.moves
	t.list(f.Stmts, h.place)
	return t.at
}

// verb is what a command does to the shell's own directory: cd or pushd, with
// its operands, "elsewhere" for a move the call does not spell, "" for none.
func (t *tracker) verb(c *syntax.CallExpr) (string, []word) {
	args := make([]word, 0, len(c.Args))
	for _, a := range c.Args {
		w := t.h.within(a)
		if t.h.doubts(a) {
			w.lit = false
		}
		args = append(args, w)
	}
	if args = builtinArgs(args); len(args) == 0 {
		return "", nil
	}
	switch args[0].text {
	case "cd", "pushd":
		return args[0].text, args[1:]
	case "popd", "source", ".", "eval":
		return "elsewhere", nil
	}
	return "", nil
}

// move is where a command leaves the shell when it succeeds.
func (t *tracker) move(c *syntax.CallExpr, in place) place {
	verb, args := t.verb(c)
	switch verb {
	case "":
		return in
	case "elsewhere":
		return in.or(adriftPlace)
	}
	for len(args) > 0 && args[0].lit && len(args[0].text) > 1 && args[0].text[0] == '-' {
		last := args[0].text == "--"
		args = args[1:]
		if last {
			break
		}
	}
	switch {
	case t.adrift || len(args) > 1:
		return adriftPlace
	case len(args) == 1:
		return in.moved(args[0])
	case verb == "cd":
		return place{dirs: []string{"~"}}
	}
	return adriftPlace
}

// list gives where the shell is after statements run one after another, each
// whether or not the one before it succeeded.
func (t *tracker) list(stmts []*syntax.Stmt, in place) place {
	for _, s := range stmts {
		ok, bad := t.stmt(s, in)
		in = ok.or(bad)
	}
	return in
}

// stmt gives where the shell is after s succeeds and after it fails.
func (t *tracker) stmt(s *syntax.Stmt, in place) (ok, bad place) {
	in.lost = in.lost || t.adrift
	t.at[s] = in
	t.substitutions(s, in)
	ok, bad = t.command(s.Cmd, in)
	switch {
	case s.Background || s.Coprocess:
		return in, place{}
	case s.Negated:
		return bad, ok
	}
	return ok, bad
}

func (t *tracker) command(c syntax.Command, in place) (ok, bad place) {
	switch c := c.(type) {
	case *syntax.CallExpr:
		return t.move(c, in), in
	case *syntax.BinaryCmd:
		switch c.Op {
		case syntax.AndStmt:
			lok, lbad := t.stmt(c.X, in)
			rok, rbad := t.stmt(c.Y, lok)
			return rok, lbad.or(rbad)
		case syntax.OrStmt:
			lok, lbad := t.stmt(c.X, in)
			rok, rbad := t.stmt(c.Y, lbad)
			return lok.or(rok), rbad
		}
		// Each side of a pipe runs in a shell of its own, save that some shells
		// run the last one themselves.
		t.stmt(c.X, in)
		ok, bad := t.stmt(c.Y, in)
		return in.or(ok), in.or(bad)
	case *syntax.Subshell:
		t.list(c.Stmts, in)
	case *syntax.Block:
		out := t.list(c.Stmts, in)
		return out, out
	case *syntax.IfClause:
		out := t.branch(c, in)
		return out, out
	case *syntax.WhileClause:
		in.lost = in.lost || t.moving[c]
		out := t.list(c.Do, t.list(c.Cond, in)).or(in)
		return out, out
	case *syntax.ForClause:
		in.lost = in.lost || t.moving[c]
		out := t.list(c.Do, in).or(in)
		return out, out
	case *syntax.CaseClause:
		out := in
		for _, i := range c.Items {
			// A branch may fall through into the next one.
			out = out.or(t.list(i.Stmts, out))
		}
		return out, out
	case *syntax.FuncDecl:
		// It runs wherever it is called from.
		in.lost = in.lost || t.moves
		t.stmt(c.Body, in)
	case *syntax.TimeClause:
		if c.Stmt != nil {
			return t.stmt(c.Stmt, in)
		}
	case *syntax.CoprocClause:
		t.stmt(c.Stmt, in)
	}
	return in, in
}

func (t *tracker) branch(c *syntax.IfClause, in place) place {
	if len(c.Cond) == 0 {
		return t.list(c.Then, in) // an else
	}
	last := len(c.Cond) - 1
	ok, bad := t.stmt(c.Cond[last], t.list(c.Cond[:last], in))
	out := t.list(c.Then, ok)
	if c.Else == nil {
		return out.or(bad)
	}
	return out.or(t.branch(c.Else, bad))
}

// substitutions places the commands in s's own words, each in a shell of its
// own that starts where s runs.
func (t *tracker) substitutions(s *syntax.Stmt, in place) {
	syntax.Walk(s, func(n syntax.Node) bool {
		switch n := n.(type) {
		case *syntax.Stmt:
			return n == s
		case *syntax.CmdSubst:
			t.list(n.Stmts, in)
			return false
		case *syntax.ProcSubst:
			t.list(n.Stmts, in)
			return false
		}
		return true
	})
}
