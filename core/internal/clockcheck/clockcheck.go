// Package clockcheck finds Go code that reads the real clock where it must
// take the core's clock instead: any test, and any of the core's code outside
// the clock package. It reads source only, so a read hidden behind another
// package's function, or made through a clock.Real held in a variable, is out
// of its sight.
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

const clockPkg = "github.com/inkatze/planwright/core/internal/clock"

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
	test := strings.HasSuffix(rel, "_test.go")
	if !test && path.Dir(rel) == "internal/clock" {
		return nil, nil
	}
	watched := map[string]map[string]bool{}
	var out []Finding
	add := func(p token.Pos, what string) {
		out = append(out, Finding{Pos: fset.Position(p).String(), What: what})
	}
	// clockName is the clock package's name in this file, "" for Real
	// written bare (the package's own tests, or a dot import).
	clockName, bareReal := "", path.Dir(rel) == "internal/clock"
	for _, imp := range f.Imports {
		p, err := strconv.Unquote(imp.Path.Value)
		if err != nil {
			return nil, err
		}
		if p == clockPkg {
			switch {
			case imp.Name == nil:
				clockName = path.Base(p)
			case imp.Name.Name == ".":
				bareReal = true
			default:
				clockName = imp.Name.Name
			}
		}
		names := reads[p]
		if p == clockPkg && test {
			names = map[string]bool{"Real": true}
		}
		if names == nil {
			continue
		}
		local := path.Base(p)
		if imp.Name != nil {
			local = imp.Name.Name
		}
		switch local {
		case "_":
			continue
		case ".":
			add(imp.Pos(), fmt.Sprintf("imports %s into its own scope, so its clock reads cannot be told apart", p))
			continue
		}
		watched[local] = names
	}
	// isReal reports whether e is the Real type or a value of it written as a
	// literal; a Real held in a variable needs type information to see.
	isReal := func(e ast.Expr) bool {
		for {
			p, ok := e.(*ast.ParenExpr)
			if !ok {
				break
			}
			e = p.X
		}
		if lit, ok := e.(*ast.CompositeLit); ok {
			e = lit.Type
		}
		switch t := e.(type) {
		case *ast.SelectorExpr:
			x, ok := t.X.(*ast.Ident)
			return ok && clockName != "" && x.Name == clockName && t.Sel.Name == "Real"
		case *ast.Ident:
			return bareReal && t.Name == "Real"
		}
		return false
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
		}
		return true
	})
	return out, nil
}

// Scan judges every Go file under root the go tool would build, skipping
// testdata, vendor, and the directories it ignores by a leading dot or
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
