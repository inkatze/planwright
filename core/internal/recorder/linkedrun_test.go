package recorder

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// An off write, a skip included, never writes through a linked run
// directory.
func TestAnOffWriteRefusesALinkedRun(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	run := f.must(StepRecord, "new-run")
	away := filepath.Join(t.TempDir(), "away")
	if err := os.MkdirAll(away, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(f.runDir(run)); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(away, f.runDir(run)); err != nil {
		t.Fatal(err)
	}
	rc, _, errw := f.run(StepRecord, write(run, "pre-ci", "fmt", "skipped", "--skip-code", "not-applicable", "--skip-reason", "none here")...)
	if rc != exitRefused || !strings.Contains(errw, "link") {
		t.Errorf("a skip into a linked run: exit %d, %q", rc, errw)
	}
	if entries, _ := os.ReadDir(away); len(entries) != 0 {
		t.Errorf("the write went through the link: %v", entries)
	}
}
