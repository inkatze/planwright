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

// A cache swapped for a link after the call opened it is never written
// through: every write, mark and set-aside stays in the directory the call
// opened, and a run directory that is a link is refused.
func TestTheCacheStaysTheOneTheCallOpened(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	c := &call{Recorder: f.rec, st: f.st, worktree: f.wt}
	if _, err := c.cacheRoot(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = c.dir.Close() }()
	cache := filepath.Join(f.wt, ".claude", "steps")
	away := t.TempDir()
	// A mark's file is removed as soon as it is read, so only a directory
	// nothing can be created in shows that no mark went through the link.
	if err := os.Chmod(away, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(away, 0o700) })
	if err := os.Rename(cache, cache+".real"); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(away, cache); err != nil {
		t.Fatal(err)
	}
	name := filepath.Join(run, "001-step-pre-ci.rec")
	if err := c.put(name, []byte("type\tstep\n")); err != nil {
		t.Fatal(err)
	}
	if err := c.mark(); err != nil {
		t.Fatal(err)
	}
	if err := setAside(c.dir, run, "001-step-pre-ci.rec"); err != nil {
		t.Fatal(err)
	}
	if entries, _ := os.ReadDir(away); len(entries) != 0 {
		t.Errorf("the core wrote through the swapped-in link: %v", entries)
	}
	if _, err := os.Stat(filepath.Join(cache+".real", run, foreign+"001-step-pre-ci.rec")); err != nil {
		t.Errorf("the write did not stay in the opened cache: %v", err)
	}
	if err := os.Symlink(run, filepath.Join(cache+".real", "000009")); err != nil {
		t.Fatal(err)
	}
	if err := c.put(filepath.Join("000009", "001-step-pre-ci.rec"), nil); err == nil || !strings.Contains(err.Error(), "link") {
		t.Errorf("a put into a linked run directory: %v", err)
	}
}

// The record cache is never made through a link leading out of the
// worktree, one swapped in after the call located the worktree included.
func TestTheCacheIsNeverMadeThroughALink(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	away := t.TempDir()
	if err := os.Symlink(away, filepath.Join(f.wt, ".claude")); err != nil {
		t.Fatal(err)
	}
	c := &call{Recorder: f.rec, worktree: f.wt}
	if err := c.makeCache(); err == nil {
		t.Error("the cache was made through a link")
	}
	if entries, _ := os.ReadDir(away); len(entries) != 0 {
		t.Errorf("the cache was made outside the worktree: %v", entries)
	}
}

// With no record cache yet, an off begin names no run there and a stamp-free
// off write is the body's to answer.
func TestAnOffCallWithNoCache(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	if _, err := os.Lstat(filepath.Join(f.wt, ".claude", "steps")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("the fixture already has a cache: %v", err)
	}
	f.refused([]string{"--run: no such run"}, StepRecord, "begin", "--run", "000001", "--point", "pre-ci", "--step", "lint")
	replaced := false
	f.rec.Replace = func(string, []string, []string) error {
		replaced = true
		return errors.New("stopped here")
	}
	f.run(StepRecord, write("000001", "pre-ci", "lint", "passed")...)
	if !replaced {
		t.Error("a stamp-free write with no cache was not handed to the body")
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
