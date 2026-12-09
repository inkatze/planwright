package redact

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// The secret scan reads these tests' sample keys as keys wherever a marker
// is spelled whole, and .gitleaksignore says each current fixture spells it
// as two adjacent strings: one spelled whole would be a new finding the
// next time its line changes.
func TestFixturesSplitTheirKeyMarkers(t *testing.T) {
	whole := regexp.MustCompile("-----" + "BEGIN [A-Z ]*PRIVATE KEY-----")
	files, err := filepath.Glob("*_test.go")
	if err != nil {
		t.Fatal(err)
	}
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		for n, line := range strings.Split(string(b), "\n") {
			if whole.MatchString(line) {
				t.Errorf("%s:%d spells a private-key marker whole", f, n+1)
			}
		}
	}
}
