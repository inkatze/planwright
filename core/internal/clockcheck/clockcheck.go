// Package clockcheck finds Go code that reads the real clock where it must
// take the core's clock instead: any test, and any of the core's code outside
// the clock package. It reads source only, so a read hidden behind another
// package's function, or made through a clock.Real held in a variable, behind
// a type alias or embedded in a struct, is out of its sight.
package clockcheck

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
)

// Finding is one real clock read: its position, the path from the scanned
// root, and what it reads.
type Finding struct {
	Pos  string
	What string
}

const (
	clockDir = "internal/clock"
	clockPkg = "github.com/inkatze/planwright/core/" + clockDir
)

// realOnly is what a test may not name from the clock package.
var realOnly = map[string]bool{"Real": true}

// reads names, per package, the functions that read or wait on the real
// clock.
var reads = map[string]map[string]bool{
	"time": {
		"Now": true, "Since": true, "Until": true, "Sleep": true, "After": true,
		"AfterFunc": true, "Tick": true, "NewTimer": true, "NewTicker": true,
	},
	"context": {
		"WithTimeout": true, "WithDeadline": true, "WithTimeoutCause": true, "WithDeadlineCause": true,
	},
}

// Check judges one file, rel being its slash path from the module root.
func Check(rel string, src []byte) ([]Finding, error) {
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, rel, src, parser.SkipObjectResolution)
	if err != nil {
		return nil, err
	}
	test, inClock := strings.HasSuffix(rel, "_test.go"), path.Dir(rel) == clockDir
	if !test && inClock {
		return nil, nil
	}
	watched := map[string]map[string]bool{}
	var out []Finding
	add := func(p token.Pos, what string) {
		out = append(out, Finding{Pos: fset.Position(p).String(), What: what})
	}
	// clockName is the clock package's local name in this file, "" when it
	// is not imported by name; bareReal is set where Real is written
	// unqualified, in the clock package itself or under a dot import.
	clockName, bareReal := "", inClock
	for _, imp := range f.Imports {
		p, err := strconv.Unquote(imp.Path.Value)
		if err != nil {
			return nil, err
		}
		local := path.Base(p)
		if imp.Name != nil {
			local = imp.Name.Name
		}
		names := reads[p]
		if p == clockPkg {
			if local == "." {
				bareReal = true
			} else {
				clockName = local
			}
			if test {
				names = realOnly
			}
		}
		switch {
		case names == nil, local == "_":
			continue
		case local == ".":
			add(imp.Pos(), fmt.Sprintf("imports %s into its own scope, so its clock reads cannot be told apart", p))
			continue
		}
		watched[local] = names
	}
	named := clockNames{clockName, bareReal}.names
	// isReal reports whether e is the Real type, a pointer to it, or a value
	// of it written in place: a literal, its address, new(Real), a conversion
	// to Real or a pointer to it, or one to Clock. A Real held in a variable, behind an alias or
	// embedded in a struct needs type information to see.
	isReal := func(e ast.Expr) bool {
		for {
			switch t := e.(type) {
			case *ast.ParenExpr:
				e = t.X
			case *ast.StarExpr:
				e = t.X
			case *ast.UnaryExpr:
				if t.Op != token.AND {
					return false
				}
				e = t.X
			case *ast.CompositeLit:
				e = t.Type
			case *ast.CallExpr:
				fun := bare(t.Fun)
				switch {
				case named(fun, "Real"):
					return true
				case len(t.Args) != 1:
					return false
				case named(fun, "Clock"):
					e = t.Args[0]
				case isNew(t.Fun):
					e = t.Args[0]
				default:
					return false
				}
			default:
				return named(e, "Real")
			}
		}
	}
	ast.Inspect(f, func(n ast.Node) bool {
		sel, ok := n.(*ast.SelectorExpr)
		if !ok {
			return true
		}
		if x, ok := sel.X.(*ast.Ident); ok && watched[x.Name][sel.Sel.Name] {
			add(sel.Pos(), x.Name+"."+sel.Sel.Name+" reads the real clock")
		} else if isReal(sel.X) {
			add(sel.Pos(), "Real."+sel.Sel.Name+" reads the real clock")
			// The read is named once: the Real inside it is not a second.
			return false
		}
		return true
	})
	return out, nil
}

// Scan judges every Go file under root, build constraints regardless,
// skipping testdata, vendor, and directories named with a leading dot or
// underscore.
func Scan(root string) ([]Finding, error) {
	var out []Finding
	err := filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		name := d.Name()
		if d.IsDir() {
			if p != root && (name == "testdata" || name == "vendor" || strings.HasPrefix(name, ".") || strings.HasPrefix(name, "_")) {
				return filepath.SkipDir
			}
			return nil
		}
		if !strings.HasSuffix(name, ".go") {
			return nil
		}
		rel, err := filepath.Rel(root, p)
		if err != nil {
			return err
		}
		//nolint:gosec // G122, G304: a Go file in the source tree the caller named, read to be parsed, never written.
		src, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		got, err := Check(filepath.ToSlash(rel), src)
		if err != nil {
			return err
		}
		out = append(out, got...)
		return nil
	})
	if err != nil {
		return nil, err
	}
	return out, nil
}

func isNew(e ast.Expr) bool {
	id, ok := e.(*ast.Ident)
	return ok && id.Name == "new"
}

// bare strips the parentheses and stars around e.
func bare(e ast.Expr) ast.Expr {
	for {
		switch t := e.(type) {
		case *ast.ParenExpr:
			e = t.X
		case *ast.StarExpr:
			e = t.X
		default:
			return e
		}
	}
}

// clockNames is how a file writes the clock package's types: through local,
// its name there, or bare, unqualified.
type clockNames struct {
	local string
	bare  bool
}

// names reports whether e names the clock package's type called name.
func (c clockNames) names(e ast.Expr, name string) bool {
	switch t := e.(type) {
	case *ast.SelectorExpr:
		x, ok := t.X.(*ast.Ident)
		return ok && c.local != "" && x.Name == c.local && t.Sel.Name == name
	case *ast.Ident:
		return c.bare && t.Name == name
	}
	return false
}
