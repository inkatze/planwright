package sessions

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// The fixture index names tests that are there: a renamed test would leave a
// verification entry pointing at nothing.
func TestTheFixtureIndexNamesRealTests(t *testing.T) {
	root := repoRoot(t)
	page, err := os.ReadFile(filepath.Join(root, "docs", "core-rewrite", "sessions.md"))
	if err != nil {
		t.Fatal(err)
	}
	var tests strings.Builder
	for _, dir := range []string{"core/internal/sessions", "core/internal/store", "core/cmd/planwright"} {
		files, err := filepath.Glob(filepath.Join(root, dir, "*_test.go"))
		if err != nil {
			t.Fatal(err)
		}
		for _, f := range files {
			b, err := os.ReadFile(f)
			if err != nil {
				t.Fatal(err)
			}
			tests.Write(b)
		}
	}
	named := regexp.MustCompile("`(Test[A-Za-z]+)`").FindAllStringSubmatch(string(page), -1)
	if len(named) == 0 {
		t.Fatal("the page names no test")
	}
	for _, n := range named {
		if !strings.Contains(tests.String(), "func "+n[1]+"(") {
			t.Errorf("the index names %s, which is no test", n[1])
		}
	}
	for _, id := range []string{"D1.1", "D1.2", "D1.4", "D1.5", "D1.6"} {
		if !strings.Contains(string(page), "REQ-"+id) {
			t.Errorf("the index has no entry for control-plane REQ-%s", id)
		}
	}
}
