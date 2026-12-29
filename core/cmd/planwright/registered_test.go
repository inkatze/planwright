package main

import (
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/liveswitch"
	"github.com/inkatze/planwright/core/internal/rulings"
	"github.com/inkatze/planwright/core/internal/slicecode"
)

// sources calls each on every non-test file of the core, with the directory
// it is in as a path in the repository.
func sources(t *testing.T, each func(dir string, f *ast.File)) {
	t.Helper()
	root := repo(t)
	err := filepath.WalkDir(filepath.Join(root, "core"), func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(p, ".go") || strings.HasSuffix(p, "_test.go") {
			return err
		}
		f, err := parser.ParseFile(token.NewFileSet(), p, nil, parser.SkipObjectResolution)
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(root, filepath.Dir(p))
		if err != nil {
			return err
		}
		each(filepath.ToSlash(rel), f)
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

// declared are the slice names the core's packages declare, each with the
// package's directory: the Name of a registration, and a constant named for a
// slice.
func declared(dir string, f *ast.File) map[string]string {
	found := map[string]string{}
	take := func(e ast.Expr) {
		if lit, ok := e.(*ast.BasicLit); ok && lit.Kind == token.STRING {
			if name, err := strconv.Unquote(lit.Value); err == nil {
				found[name] = dir
			}
		}
	}
	ast.Inspect(f, func(n ast.Node) bool {
		switch n := n.(type) {
		case *ast.CompositeLit:
			if n.Type == nil || types.ExprString(n.Type) != "liveswitch.Slice" {
				return true
			}
			for _, el := range n.Elts {
				if kv, ok := el.(*ast.KeyValueExpr); ok && types.ExprString(kv.Key) == "Name" {
					take(kv.Value)
				}
			}
		case *ast.GenDecl:
			for _, s := range n.Specs {
				if v, ok := s.(*ast.ValueSpec); ok && n.Tok == token.CONST && len(v.Names) == 1 && len(v.Values) == 1 && strings.HasSuffix(v.Names[0].Name, "Slice") {
					take(v.Values[0])
				}
			}
		}
		return true
	})
	return found
}

// A slice a package declares is one the live-switch command knows, or its
// trial could never be judged.
func TestEverySliceDeclaredIsRegistered(t *testing.T) {
	t.Parallel()
	unknown := func(dir string, f *ast.File) (names []string) {
		for name := range declared(dir, f) {
			if !slices.ContainsFunc(registered, func(s liveswitch.Slice) bool { return s.Name == name }) {
				names = append(names, dir+": "+name)
			}
		}
		return names
	}
	n := 0
	sources(t, func(dir string, f *ast.File) {
		n += len(declared(dir, f))
		for _, name := range unknown(dir, f) {
			t.Errorf("%s is declared and not registered", name)
		}
	})
	if n < len(registered) {
		t.Errorf("found %d slices declared, fewer than are registered", n)
	}
	f, err := parser.ParseFile(token.NewFileSet(), "", "package x\nvar Slice = liveswitch.Slice{Name: \"stray\"}\nconst OtherSlice = \"stray-too\"\n", 0)
	if err != nil {
		t.Fatal(err)
	}
	if got := unknown("core/internal/x", f); len(got) != 2 {
		t.Errorf("the check finds %q in a package declaring two unregistered slices", got)
	}
}

// Every registered slice's version is recorded by the code that feeds its
// trial, or the window would judge a check nobody can name.
func TestEveryRegisteredSliceRecordsItsVersion(t *testing.T) {
	t.Parallel()
	recorded := map[string]bool{}
	sources(t, func(dir string, f *ast.File) {
		ast.Inspect(f, func(n ast.Node) bool {
			c, ok := n.(*ast.CallExpr)
			if !ok || len(c.Args) < 3 {
				return true
			}
			sel, ok := c.Fun.(*ast.SelectorExpr)
			if !ok || sel.Sel.Name != "Rebase" && sel.Sel.Name != "Trial" {
				return true
			}
			of, _ := strings.CutSuffix(types.ExprString(c.Args[1]), ".Name")
			if of == "Slice" {
				of = path.Base(dir) + ".Slice"
			}
			recorded[of] = true
			return true
		})
	})
	unrecorded := func(all []liveswitch.Slice) (names []string) {
		for _, s := range all {
			name := path.Base(s.Package) + ".Slice"
			if s.Name == "engine" {
				name = "EngineSlice"
			}
			if !recorded[name] {
				names = append(names, s.Name)
			}
		}
		return names
	}
	for _, name := range unrecorded(registered) {
		t.Errorf("slice %s: nothing records the version of its check", name)
	}
	stray := liveswitch.Slice{Name: "stray", Package: "core/internal/stray"}
	if got := unrecorded(append(slices.Clone(registered), stray)); !slices.Contains(got, "stray") {
		t.Errorf("the check finds %q beside a slice whose version nothing records", got)
	}
}

// REQ-H1.13: a registered digest, a judging package's too, is derived from
// every file of its package, so neither a narrower embed nor a digest kept by
// hand can stand in for it.
func TestARegisteredDigestIsItsPackagesFiles(t *testing.T) {
	t.Parallel()
	for _, s := range registered {
		for _, p := range append([]liveswitch.Package{{Path: s.Package, Code: s.Code}}, s.Judging...) {
			want := slicecode.Digest(os.DirFS(filepath.Join(repo(t), filepath.FromSlash(p.Path))))
			if p.Code == "" || p.Code != want {
				t.Errorf("slice %s registers %s as %q, want its files' digest %q", s.Name, p.Path, p.Code, want)
			}
		}
		for _, r := range s.RuleFiles {
			if _, err := os.Stat(filepath.Join(repo(t), filepath.FromSlash(r))); err != nil {
				t.Errorf("slice %s names a rule file that is not there: %v", s.Name, err)
			}
		}
	}
}

// REQ-H1.13, D-50: the packages that judge a slice's differences are named
// with it: a permission slice's are the floor, the hook and what the floor
// reads with, the step machine's the recorder that walks it, and no other
// slice has one outside its own.
func TestTheJudgingPackagesAreRegistered(t *testing.T) {
	t.Parallel()
	floorOnes := []string{"core/internal/floor", "core/internal/hook", "core/internal/call", "core/internal/credsrc", "core/internal/redact"}
	want := map[string][]string{"engine": floorOnes, "sandbox-profile": floorOnes, "step-machine": {"core/internal/recorder"}}
	for _, s := range registered {
		var got []string
		for _, p := range s.Judging {
			got = append(got, p.Path)
		}
		if !slices.Equal(got, want[s.Name]) {
			t.Errorf("slice %s is judged by %q, want %q", s.Name, got, want[s.Name])
		}
	}
}

// REQ-H1.14: an intended difference names a live requirement and carries a
// case it excuses and a near miss it does not.
func TestEachIntendedDifferenceHolds(t *testing.T) {
	t.Parallel()
	b, err := os.ReadFile(filepath.Join(repo(t), "specs", "core-rewrite", "requirements.md"))
	if err != nil {
		t.Fatal(err)
	}
	live := liveRequirements(string(b))
	if !live("REQ-H1.14") || live("REQ-H1.11") || live("REQ-H1.99") || live("") {
		t.Fatal("the check cannot tell a live requirement from a superseded or an unknown one")
	}
	for _, s := range registered {
		for _, d := range s.Intended {
			if err := d.Check(live); err != nil {
				t.Errorf("slice %s: %v", s.Name, err)
			}
		}
	}
}

// liveRequirements reads which requirements a spec's text states and none of
// it supersedes.
func liveRequirements(spec string) func(string) bool {
	stated, over := map[string]bool{}, map[string]bool{}
	for line := range strings.Lines(spec) {
		rest, ok := strings.CutPrefix(line, "- **REQ-")
		if !ok {
			continue
		}
		id, after, ok := strings.Cut(rest, "**")
		if !ok {
			continue
		}
		stated["REQ-"+id] = true
		if old, ok := strings.CutPrefix(strings.TrimSpace(after), "(supersedes REQ-"); ok {
			if old, _, ok := strings.Cut(old, ")"); ok {
				over["REQ-"+old] = true
			}
		}
	}
	return func(id string) bool { return stated[id] && !over[id] }
}

// zoned reads whether scripts/merge-class.sh refuses a path to every automatic
// merge class: its zones' globs, each matched on the whole path with a star
// spanning a slash, as the script matches them.
func zoned(t *testing.T) func(string) bool {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(repo(t), "scripts", "merge-class.sh"))
	if err != nil {
		t.Fatal(err)
	}
	var globs []*regexp.Regexp
	for _, m := range regexp.MustCompile(`(?m)^readonly (?:CORE|TRIAL)_ZONE='([^']+)'$`).FindAllStringSubmatch(string(b), -1) {
		for g := range strings.FieldsSeq(m[1]) {
			globs = append(globs, regexp.MustCompile("^"+strings.ReplaceAll(regexp.QuoteMeta(g), `\*`, ".*")+"$"))
		}
	}
	return func(p string) bool {
		return slices.ContainsFunc(globs, func(g *regexp.Regexp) bool { return g.MatchString(p) })
	}
}

// mechanism gives the core packages the live switches are built on: each one the
// command's files and the registrations import, the must-allow check, and all
// that those import.
func mechanism(t *testing.T) []string {
	t.Helper()
	const module = "github.com/inkatze/planwright/"
	imports := map[string][]string{}
	add := func(to string, f *ast.File) {
		for _, i := range f.Imports {
			p, err := strconv.Unquote(i.Path.Value)
			if err != nil {
				t.Fatal(err)
			}
			if p, ok := strings.CutPrefix(p, module); ok {
				imports[to] = append(imports[to], p)
			}
		}
	}
	sources(t, add)
	command, err := filepath.Glob("liveswitch*.go")
	if err != nil {
		t.Fatal(err)
	}
	registrations, err := filepath.Glob("registered*.go")
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range slices.Concat(command, registrations) {
		if strings.HasSuffix(name, "_test.go") {
			continue
		}
		f, err := parser.ParseFile(token.NewFileSet(), name, nil, parser.ImportsOnly)
		if err != nil {
			t.Fatal(err)
		}
		add("", f)
	}
	var reached []string
	for open := append([]string{"core/internal/mustallow"}, imports[""]...); len(open) > 0; {
		p := open[0]
		open = open[1:]
		if !slices.Contains(reached, p) {
			reached = append(reached, p)
			open = append(open, imports[p]...)
		}
	}
	return reached
}

// REQ-H1.13: only the operator merges what judges a trial: each package a
// registration names, tests included, its rules, the registrations, the
// mechanism with every package it is built on, the rulings file, and what hands
// a trial its two sides. A path no automatic class refuses fails.
func TestNoAutomaticMergeClassAdmitsWhatJudgesATrial(t *testing.T) {
	t.Parallel()
	refused := zoned(t)
	paths := []string{
		"core/cmd/planwright/registered.go", "core/cmd/planwright/registered_test.go", "core/cmd/planwright/liveswitch.go",
		"core/cmd/planwright/hook.go", "core/cmd/planwright/verbs.go", "core/internal/liveswitch/testdata/x",
		rulings.File, "scripts/merge-class.sh", "scripts/trial-restarts.sh",
		// Read at run time: the settings, the rule blocks, and the tables the
		// must-allow check judges by.
		"scripts/resolve-config-knob.sh", "scripts/config-get.sh", "scripts/echo-safety.sh",
		"scripts/rule-block.sh", "scripts/spec-parse.sh",
		"tests/fixtures/reserved-control-spellings", "tests/fixtures/tower-deny-acts.tsv",
		"tests/fixtures/worker-guard-corpus.tsv", "tests/fixtures/mission-control-guard-acts.tsv",
		// What opens the store and builds the mechanism over it.
		"core/cmd/planwright/recorder.go",
		// What hands the launch check's and the model tiers' trials the two
		// sides they compare.
		"core/cmd/planwright/launchcheck.go", "core/cmd/planwright/launchcheck_test.go",
		"core/cmd/planwright/tiers.go", "core/cmd/planwright/tiers_test.go",
		"scripts/launch-holds-lib.sh", "scripts/launch-holds.sh", "scripts/mission-control-launch.sh", "scripts/allocation-select.sh", "scripts/allocation-ladder.sh",
	}
	built := mechanism(t)
	for _, p := range []string{"liveswitch", "store", "rulings", "forge", "mustallow", "policy", "knobs"} {
		if !slices.Contains(built, "core/internal/"+p) {
			t.Errorf("the mechanism's packages are read as %q, without %s", built, p)
		}
	}
	for _, p := range built {
		paths = append(paths, p+"/x.go", p+"/x_test.go", p+"/x.tsv")
	}
	for _, s := range registered {
		for _, p := range append([]liveswitch.Package{{Path: s.Package}}, s.Judging...) {
			paths = append(paths, p.Path+"/x.go", p.Path+"/x_test.go", p.Path+"/x.tsv")
		}
		paths = append(paths, s.RuleFiles...)
	}
	for _, p := range paths {
		if !refused(p) {
			t.Errorf("an automatic merge class would admit a change to %s", p)
		}
	}
	for _, p := range []string{"core/internal/wfstep/wfstep.go", "docs/core-rewrite/live-switch.md", "core/internal/hooks.go"} {
		if refused(p) {
			t.Errorf("the check takes %s as refused", p)
		}
	}
}
