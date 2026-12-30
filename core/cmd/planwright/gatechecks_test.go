package main

import (
	"io/fs"
	"os"
	"path"
	"regexp"
	"slices"
	"strings"
	"testing"
	"testing/fstest"
)

// gateCheckNames are the ways to call the per-file test-time rule or the
// defaults check: a script, a gate task, the verb, its function or its package.
var gateCheckNames = []string{
	"retry-slow-tests.sh", "check-test-time.sh", "check:test-time",
	"check:measured-defaults", "defaults-check", "defaultsCheckCmd", `internal/measured"`,
}

var gateCheck = regexp.MustCompile(`\b(` + strings.ReplaceAll(regexp.QuoteMeta(strings.Join(gateCheckNames, "\n")), "\n", "|") + `)`)

// gateCheckHomes are the files that hold the two checks: the scripts, the verb
// and a script that writes a table's heading naming one.
var gateCheckHomes = []string{
	"scripts/retry-slow-tests.sh", "scripts/check-test-time.sh", "scripts/refresh-test-group-speeds.sh",
	"core/cmd/planwright/defaultscheck.go",
}

// gateCheckDispatch is what names the verb in main.go, each once: its place in
// the usage line and its case.
var gateCheckDispatch = []string{
	"| defaults-check |",
	"\tcase \"defaults-check\":\n\t\treturn defaultsCheckCmd(args[1:], out, errw)\n",
}

// gateCheckTops are where a hook, a script or a verb lives.
var gateCheckTops = []string{"hooks", "githooks", "lefthook.yml", "scripts", "core"}

// gateCheckCalls lists the lines of the hooks, the scripts and the core,
// comments and tests aside, that name either check outside its homes, and how
// many files it read under each.
func gateCheckCalls(t *testing.T, tree fs.FS) (calls []string, read map[string]int) {
	t.Helper()
	read = map[string]int{}
	for _, top := range gateCheckTops {
		err := fs.WalkDir(tree, top, func(p string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if d.IsDir() && d.Name() == "testdata" {
				return fs.SkipDir
			}
			if !d.Type().IsRegular() || strings.HasSuffix(p, "_test.go") || strings.Contains(path.Base(p), ".test.") || slices.Contains(gateCheckHomes, p) {
				return nil
			}
			b, err := fs.ReadFile(tree, p)
			if err != nil {
				return err
			}
			read[top]++
			text := string(b)
			if p == "core/cmd/planwright/main.go" {
				for _, own := range gateCheckDispatch {
					text = strings.Replace(text, own, "", 1)
				}
			}
			// The expression is slow over every line of the tree under the race
			// detector, and few files hold a name at all.
			if !slices.ContainsFunc(gateCheckNames, func(name string) bool { return strings.Contains(text, name) }) {
				return nil
			}
			for line := range strings.SplitSeq(text, "\n") {
				line = strings.TrimSpace(line)
				if !strings.HasPrefix(line, "#") && !strings.HasPrefix(line, "//") && gateCheck.MatchString(line) {
					calls = append(calls, p+": "+line)
				}
			}
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	return calls, read
}

// REQ-H1.16: the per-file test-time rule and the defaults check have no live
// switch, unlike the task's launch check and model tiers.
func TestTheTwoGateChecksHaveNoSwitch(t *testing.T) {
	t.Parallel()
	var names []string
	for _, s := range registered {
		if s.GoLive == "15.1" {
			names = append(names, s.Name)
		}
		if s.Package == "core/internal/measured" || gateCheck.MatchString(s.Name) || strings.Contains(s.Name, "test-time") {
			t.Errorf("%s is registered for a check that has no switch", s.Name)
		}
	}
	slices.Sort(names)
	if want := []string{"launch-check", "launch-rules", "model-tiers"}; !slices.Equal(names, want) {
		t.Errorf("the task registers %q, want %q", names, want)
	}
}

// REQ-H1.16: no hook, core verb or launch script calls either check by itself.
func TestNothingCallsTheTwoGateChecks(t *testing.T) {
	t.Parallel()
	calls, read := gateCheckCalls(t, os.DirFS(repo(t)))
	for _, c := range calls {
		t.Errorf("a call to a check that belongs to the gate: %s", c)
	}
	for _, top := range gateCheckTops {
		if read[top] == 0 {
			t.Errorf("no file of %s was read", top)
		}
	}
}

// The search finds a call in each place, and no comment, test or home.
func TestTheSearchFindsACallToAGateCheck(t *testing.T) {
	t.Parallel()
	file := func(s string) *fstest.MapFile { return &fstest.MapFile{Data: []byte(s + "\n")} }
	calls, _ := gateCheckCalls(t, fstest.MapFS{
		"hooks/hooks.json":                         file(`"command": "\"${CLAUDE_PLUGIN_ROOT}\"/scripts/check-test-time.sh"`),
		"githooks/pre-push":                        file("bash scripts/check-test-time.sh"),
		"lefthook.yml":                             file("      run: mise run check:test-time"),
		"scripts/mission-control-launch.sh":        file(`"$core" defaults-check --root .`),
		"scripts/offload-dispatch.sh":              file("  mise run check:measured-defaults"),
		"scripts/launch-holds.sh":                  file("  # scripts/retry-slow-tests.sh"),
		"scripts/measure-test-time.sh":             file("measure-test-time.sh"),
		"scripts/check-test-time.sh":               file("check-test-time.sh --help"),
		"core/cmd/planwright/launchcheck.go":       file("	return defaultsCheckCmd(nil, out, errw)"),
		"core/cmd/planwright/hook.go":              file("	check := defaultsCheckCmd"),
		"core/cmd/planwright/main.go":              file(strings.Join(gateCheckDispatch, "\n") + "	case \"hook\":\n		return defaultsCheckCmd(args[1:], out, errw)"),
		"core/internal/admission/admission.go":     file(`	"github.com/inkatze/planwright/core/internal/measured"`),
		"core/cmd/planwright/launchcheck_test.go":  file("defaultsCheckCmd(nil, out, errw)"),
		"core/cmd/planwright/testdata/call.golden": file("defaults-check"),
	})
	want := []string{
		`hooks/hooks.json: "command": "\"${CLAUDE_PLUGIN_ROOT}\"/scripts/check-test-time.sh"`,
		"githooks/pre-push: bash scripts/check-test-time.sh",
		"lefthook.yml: run: mise run check:test-time",
		`scripts/mission-control-launch.sh: "$core" defaults-check --root .`,
		"scripts/offload-dispatch.sh: mise run check:measured-defaults",
		"core/cmd/planwright/hook.go: check := defaultsCheckCmd",
		"core/cmd/planwright/launchcheck.go: return defaultsCheckCmd(nil, out, errw)",
		"core/cmd/planwright/main.go: return defaultsCheckCmd(args[1:], out, errw)",
		`core/internal/admission/admission.go: "github.com/inkatze/planwright/core/internal/measured"`,
	}
	if !slices.Equal(calls, want) {
		t.Errorf("got %q\nwant %q", calls, want)
	}
}
