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
