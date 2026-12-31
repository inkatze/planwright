package ledger

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// The fixture index names tests that are there, and each verification entry
// the ledger carries: a renamed test would leave an entry pointing at nothing.
func TestTheFixtureIndexNamesRealTests(t *testing.T) {
	root := filepath.Join("..", "..", "..")
	read := func(parts ...string) string {
		t.Helper()
		b, err := os.ReadFile(filepath.Join(append([]string{root}, parts...)...))
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	_, index, ok := strings.Cut(read("docs", "core-rewrite", "request-ledger.md"), "\n## Fixture index\n")
	if !ok {
		t.Fatal("the page has no fixture index")
	}
	var tests strings.Builder
	for _, dir := range []string{"internal/ledger", "internal/store", "internal/service", "cmd/planwright"} {
		files, err := filepath.Glob(filepath.Join(root, "core", dir, "*_test.go"))
		if err != nil || len(files) == 0 {
			t.Fatalf("%s: %d test files, %v", dir, len(files), err)
		}
		for _, f := range files {
			b, err := os.ReadFile(f)
			if err != nil {
				t.Fatal(err)
			}
			tests.Write(b)
		}
	}
	for _, n := range regexp.MustCompile("`(Test[A-Za-z]+)`").FindAllStringSubmatch(index, -1) {
		if !strings.Contains(tests.String(), "func "+n[1]+"(") {
			t.Errorf("the index names %s, which is no test", n[1])
		}
	}
	for _, n := range regexp.MustCompile("`(tests/[a-z-]+\\.sh)`").FindAllStringSubmatch(index, -1) {
		read(n[1])
	}
	for _, id := range []string{"J1.1", "J1.2", "J1.3", "J1.4", "J1.5", "J1.6", "J1.7", "J1.8", "J1.9", "J1.10", "J1.11", "J1.12",
		"A1.11", "C1.10", "E1.16", "E1.18", "E1.19", "G1.7"} {
		if !regexp.MustCompile(`(?m)^\| REQ-` + regexp.QuoteMeta(id) + `, .*(?:Test|tests/)`).MatchString(index) {
			t.Errorf("the index names no test for REQ-%s", id)
		}
	}
}

// REQ-G1.7: the handover threshold and the prompt cache's lifetime cite the
// measurement they come from.
func TestTheHandoverSettingsCiteTheirMeasurement(t *testing.T) {
	const measured = "docs/research/token-spend-2026-11.md"
	root := filepath.Join("..", "..", "..")
	if _, err := os.Stat(filepath.Join(root, measured)); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(filepath.Join(root, "config", "defaults.yml"))
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(string(b), "\n")
	for _, key := range []string{"mission_control_handover_context", "prompt_cache_lifetime"} {
		cites := false
		for i, line := range lines {
			if !strings.HasPrefix(line, key+":") {
				continue
			}
			for i--; i >= 0 && strings.HasPrefix(lines[i], "#"); i-- {
				cites = cites || strings.Contains(lines[i], measured)
			}
		}
		if !cites {
			t.Errorf("%s cites no measurement", key)
		}
	}
}
