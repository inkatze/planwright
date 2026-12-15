package recorder

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/inkatze/planwright/core/internal/store"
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

// With no store to stamp from, a stamp-free off write is the body's whole,
// stamped by nothing of the core's.
func TestAnOffWriteWithNoStoreIsTheBodys(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	run := f.must(StepRecord, "new-run")
	f.rec.Store = func(context.Context) (*store.Store, error) { return nil, errors.New("no store") }
	rc, out, errw := f.run(StepRecord, write(run, "pre-ci", "lint", "passed")...)
	if rc != exitRefused || out != "" || !strings.Contains(errw, "--start") {
		t.Errorf("a stamp-free write with no store: exit %d, %q, %q", rc, out, errw)
	}
}
