package recorder

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/store"
)

// The mark taken after a verb is past every write the verb's body made, the
// same filesystem tick included.
func TestThePostVerbMarkIsPastTheBodysWrites(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	c := &call{Recorder: f.rec, st: f.st, worktree: f.wt}
	if _, err := c.cacheRoot(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = c.dir.Close() }()
	for i := range 50 {
		name := filepath.Join(run, fmt.Sprintf("%03d-step-pre-ci.rec", i+1))
		if err := c.dir.WriteFile(name, nil, 0o600); err != nil {
			t.Fatal(err)
		}
		if err := c.markPast(); err != nil {
			t.Fatal(err)
		}
		if info, err := c.dir.Lstat(name); err != nil || !info.ModTime().Before(c.since) {
			t.Fatalf("a write before the mark reads as after it: %v, mark %v", info.ModTime(), c.since)
		}
	}
}

// A record another call writes while this one reconciles is that call's,
// even when the filesystem's clock has moved past the reconcile's first
// reading.
func TestAWriteDuringTheReconcileIsAnotherCalls(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	f.resolve(run, "pre-ci", command("lint"))
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	f.must(StepRecord, write(run, "pre-ci", "lint", "passed")...)
	later := f.must(StepRecord, "new-run")
	if err := os.WriteFile(filepath.Join(f.runDir(run), "001-step-pre-ci.rec"), []byte("edited\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	c := &call{Recorder: f.rec, st: f.st, worktree: f.wt}
	if _, err := c.cacheRoot(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = c.dir.Close() }()
	if err := c.mark(); err != nil {
		t.Fatal(err)
	}
	other := filepath.Join(later, "001-step-pre-ci.rec")
	c.putFile = func(name string, body []byte) error {
		for i := 0; ; i++ {
			if i == tickTries {
				return errors.New("the filesystem's clock did not move")
			}
			at, err := c.fsNow()
			if err != nil {
				return err
			}
			if at.After(c.until) {
				break
			}
		}
		if err := c.dir.WriteFile(other, []byte("type\tstep\n"), 0o600); err != nil {
			return err
		}
		return put(c.dir, name, body)
	}
	if err := c.reconcile(t.Context()); err != nil {
		t.Fatal(err)
	}
	if _, err := c.dir.Lstat(other); err != nil {
		t.Errorf("another call's record written during the reconcile was set aside: %v", err)
	}
}

// A record dated past the reconcile's reading with no fresh reading to judge
// it by fails the reconcile; it is not set aside as this call's leftover.
func TestARecordTheClockCannotJudgeIsNotSetAside(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	f.resolve(run, "pre-ci", command("lint"))
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	f.must(StepRecord, write(run, "pre-ci", "lint", "passed")...)
	later := f.must(StepRecord, "new-run")
	if err := os.WriteFile(filepath.Join(f.runDir(run), "001-step-pre-ci.rec"), []byte("edited\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	c := &call{Recorder: f.rec, st: f.st, worktree: f.wt}
	if _, err := c.cacheRoot(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = c.dir.Close() }()
	if err := c.mark(); err != nil {
		t.Fatal(err)
	}
	cache := filepath.Join(f.wt, ".claude", "steps")
	t.Cleanup(func() { _ = os.Chmod(cache, 0o700) })
	other := filepath.Join(later, "001-step-pre-ci.rec")
	ahead := time.Date(2100, 1, 1, 0, 0, 0, 0, time.UTC)
	c.putFile = func(name string, body []byte) error {
		if err := c.dir.WriteFile(other, []byte("type\tstep\n"), 0o600); err != nil {
			return err
		}
		if err := os.Chtimes(filepath.Join(cache, other), ahead, ahead); err != nil {
			return err
		}
		// The clock's reading makes a file in the cache, which can no longer
		// take one.
		if err := os.Chmod(cache, 0o500); err != nil {
			return err
		}
		return put(c.dir, name, body)
	}
	if err := c.reconcile(t.Context()); err == nil {
		t.Error("a reconcile with no reading to judge a record by succeeded")
	}
	if _, err := c.dir.Lstat(other); err != nil {
		t.Errorf("a record the clock could not judge was set aside: %v", err)
	}
}

// An entry another call set aside after this one listed it is gone, not a
// failure: nothing is left to judge or set aside.
func TestAnEntryGoneBeforeItIsJudgedIsPassedOver(t *testing.T) {
	t.Parallel()
	f, _ := live(t)
	c := &call{Recorder: f.rec, st: f.st, worktree: f.wt}
	if _, err := c.cacheRoot(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = c.dir.Close() }()
	if err := c.mark(); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"000099", filepath.Join("000099", "001-step-pre-ci.rec")} {
		if fresh, err := c.newer(name); err != nil || !fresh {
			t.Errorf("%s, gone: spared %v, %v", name, fresh, err)
		}
	}
}

// An entry another call set aside between this call's judging it and its own
// set-aside is already aside, not a failure; any other rename failure still
// fails.
func TestAnEntryAnotherCallSetAsideFirstIsLeftAside(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	r, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = r.Close() }()
	name := "001-step-pre-ci.rec"
	if err := os.WriteFile(filepath.Join(dir, foreign+name), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := setAside(r, ".", name); err != nil {
		t.Errorf("an entry already set aside by another call: %v", err)
	}
	if entries, _ := os.ReadDir(dir); len(entries) != 1 {
		t.Errorf("the set-aside left more than the other call's copy: %v", entries)
	}

	held := filepath.Join(dir, "held")
	if err := os.Mkdir(held, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(held, name), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(held, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(held, 0o700) })
	if err := setAside(r, "held", name); err == nil {
		t.Error("a rename the directory refuses did not fail")
	}
}

// The live mark is found wherever the call stands in a worktree the machine
// decided in: a --worktree relative to the call's directory, a directory
// reached through a link, and one below a planted .git.
func TestTheLiveMarkIsFoundFromAnywhereInTheWorktree(t *testing.T) {
	t.Parallel()
	f, _ := live(t)
	f.rec.Store = func(context.Context) (*store.Store, error) { return nil, errors.New("no store") }
	planted := filepath.Join(f.wt, "sub", "deeper")
	if err := os.MkdirAll(filepath.Join(f.wt, "sub", ".git"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(planted, 0o700); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(t.TempDir(), "link")
	if err := os.Symlink(planted, link); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name string
		dir  string
		args []string
	}{
		{"a --worktree relative to the call's directory", filepath.Dir(f.wt), []string{"--worktree", filepath.Base(f.wt), "new-run"}},
		{"a directory below a planted .git", planted, []string{"new-run"}},
		{"a directory reached through a link", link, []string{"new-run"}},
	} {
		f.rec.Dir = tc.dir
		if rc, out, errw := f.run(StepRecord, tc.args...); rc != exitFailed || out != "" || !strings.Contains(errw, "cannot be read") {
			t.Errorf("%s: exit %d, %q, %q", tc.name, rc, out, errw)
		}
	}
}
