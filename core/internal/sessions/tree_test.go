package sessions

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
)

// repo is a checkout with a remote and a linked worktree on a pushed branch,
// all of the test's own making.
type repo struct {
	t                      *testing.T
	main, remote, worktree string
	env                    []string
}

const branch = "planwright/alpha/task-1"

func (r repo) git(dir string, args ...string) string {
	r.t.Helper()
	c := exec.CommandContext(r.t.Context(), "git", args...)
	c.Dir, c.Env = dir, r.env
	out, err := c.CombinedOutput()
	if err != nil {
		r.t.Fatalf("git %s: %v\n%s", strings.Join(args, " "), err, out)
	}
	return strings.TrimSpace(string(out))
}

func (r repo) write(name, text string) {
	r.t.Helper()
	p := filepath.Join(r.worktree, name)
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		r.t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(text), 0o644); err != nil {
		r.t.Fatal(err)
	}
}

func newRepo(t *testing.T) repo {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	r := repo{t: t, main: filepath.Join(root, "widgets"), remote: filepath.Join(root, "remote.git"), worktree: filepath.Join(root, "trees", "task-1"),
		env: []string{"PATH=" + os.Getenv("PATH"), "HOME=" + root, "GIT_CONFIG_NOSYSTEM=1", "GIT_AUTHOR_NAME=a", "GIT_AUTHOR_EMAIL=a@example.com",
			"GIT_COMMITTER_NAME=a", "GIT_COMMITTER_EMAIL=a@example.com"}}
	r.git(root, "init", "-q", "--bare", r.remote)
	r.git(root, "init", "-q", "-b", "main", r.main)
	if err := os.WriteFile(filepath.Join(r.main, ".gitignore"), []byte("cache/\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	r.git(r.main, "add", ".")
	r.git(r.main, "commit", "-q", "-m", "one")
	r.git(r.main, "remote", "add", "origin", r.remote)
	r.git(r.main, "worktree", "add", "-q", "-b", branch, r.worktree)
	r.write("tracked", "kept in git")
	r.git(r.worktree, "add", ".")
	r.git(r.worktree, "commit", "-q", "-m", "two")
	r.git(r.worktree, "push", "-q", "-u", "origin", branch)
	return r
}

// held is a host on which the pids given hold any directory open.
type held struct {
	proc.Host
	pids []int
	err  error
}

func (h held) Holding(context.Context, string, time.Time) ([]int, error) { return h.pids, h.err }

func (r repo) trees() *Trees {
	return &Trees{Host: held{}, Clock: clock.NewFake(epoch), Env: r.env, Limit: time.Minute}
}

// REQ-F1.5: a worktree is safe to remove only when it is clean, its remote
// branch is at its head and nothing holds it open.
func TestAWorktreesEvidenceIsReadFromGitAndTheRemote(t *testing.T) {
	r := newRepo(t)
	look := func(tr *Trees) Tree {
		t.Helper()
		got, err := tr.Look(t.Context(), r.worktree, epoch)
		if err != nil || got == nil {
			t.Fatalf("looked at %+v: %v", got, err)
		}
		return *got
	}
	safe := Tree{Clean: Yes, Pushed: Yes, Free: Yes}
	if got := look(r.trees()); got != safe {
		t.Errorf("a pushed worktree: %+v", got)
	}
	r.write("untracked", "x")
	r.write("cache/blob", "x")
	if got := look(r.trees()); got != safe {
		t.Errorf("untracked and ignored files are copied, not a change: %+v", got)
	}
	tr := r.trees()
	tr.Host = held{pids: []int{4242}}
	if got := look(tr); got.Free != No {
		t.Errorf("a held worktree: %+v", got)
	}
	tr.Host = held{err: proc.ErrUnclear}
	if got := look(tr); got.Free != Unknown {
		t.Errorf("a worktree whose holders are unclear: %+v", got)
	}
	r.write("tracked", "changed")
	if got := look(r.trees()); got.Clean != No {
		t.Errorf("a changed worktree: %+v", got)
	}
	r.git(r.worktree, "commit", "-q", "-a", "-m", "three")
	if got := look(r.trees()); got.Clean != Yes || got.Pushed != No {
		t.Errorf("an unpushed commit: %+v", got)
	}
	r.git(r.worktree, "push", "-q", "origin", branch)
	if got := look(r.trees()); got.Pushed != Yes {
		t.Errorf("after the push: %+v", got)
	}
}

// A remote that is gone, has no such branch or cannot be asked never reads as
// pushed.
func TestAnUnansweredRemoteIsNoProof(t *testing.T) {
	r := newRepo(t)
	pushed := func() Fact {
		t.Helper()
		got, err := r.trees().Look(t.Context(), r.worktree, epoch)
		if err != nil {
			t.Fatal(err)
		}
		return got.Pushed
	}
	r.git(r.main, "push", "-q", "origin", "main:refs/heads/"+branch, "--force")
	if got := pushed(); got != No {
		t.Errorf("a remote branch at another commit: %v", got)
	}
	r.git(r.main, "push", "-q", "origin", ":refs/heads/"+branch)
	if got := pushed(); got != No {
		t.Errorf("a remote with no such branch: %v", got)
	}
	r.git(r.main, "remote", "set-url", "origin", r.remote+".gone")
	if got := pushed(); got != Unknown {
		t.Errorf("a remote that does not answer: %v", got)
	}
	// A helper transport runs a command the repository's own settings name.
	mark := filepath.Join(t.TempDir(), "ran")
	r.git(r.main, "config", "protocol.ext.allow", "always")
	r.git(r.main, "remote", "set-url", "origin", "ext::sh -c touch% "+mark)
	if got := pushed(); got != Unknown {
		t.Errorf("a remote that is a command: %v", got)
	}
	r.git(r.main, "remote", "set-url", "origin", r.remote)
	r.git(r.main, "config", "remote.origin.uploadpack", "touch "+mark+"; git-upload-pack")
	pushed()
	if _, err := os.Stat(mark); !errors.Is(err, os.ErrNotExist) {
		t.Error("reading the remote ran a command the repository configured")
	}
	r.git(r.worktree, "checkout", "-q", "--detach")
	if got := pushed(); got != Unknown {
		t.Errorf("a detached head: %v", got)
	}
}

// Only a linked worktree is a worker's own. The checkout it was made from is
// never evidence of anything, and so is never removed.
func TestOnlyALinkedWorktreeIsAWorkers(t *testing.T) {
	r := newRepo(t)
	for name, dir := range map[string]string{"the main checkout": r.main, "a directory inside a worktree": filepath.Join(r.worktree, "sub"), "no repository": t.TempDir()} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		if got, err := r.trees().Look(t.Context(), dir, epoch); err != nil || got != nil {
			t.Errorf("%s: %+v, %v", name, got, err)
		}
		if _, err := r.trees().Remove(t.Context(), dir, t.TempDir()); err == nil {
			t.Errorf("removed %s", name)
		}
	}
	got, err := r.trees().Look(t.Context(), filepath.Join(r.main, "gone"), epoch)
	if err != nil || got == nil || !got.Gone {
		t.Errorf("a worktree already gone: %+v, %v", got, err)
	}
}

// REQ-F1.5: a removed worktree's untracked and ignored files are in the
// reclaim folder first.
func TestARemovedWorktreesFilesAreKept(t *testing.T) {
	r := newRepo(t)
	home := t.TempDir()
	want := map[string]string{"notes.md": "mine", "cache/deep/blob": "bytes", "a name\nwith a newline": "odd"}
	for name, text := range want {
		r.write(name, text)
	}
	if err := os.Symlink("/etc/hostname", filepath.Join(r.worktree, "link")); err != nil {
		t.Fatal(err)
	}
	kept, err := r.trees().Remove(t.Context(), r.worktree, home)
	if err != nil {
		t.Fatal(err)
	}
	if want := filepath.Join(home, "reclaimed", "widgets", branch); kept != want {
		t.Errorf("kept in %s, want %s", kept, want)
	}
	for name, text := range want {
		if b, err := os.ReadFile(filepath.Join(kept, name)); err != nil || string(b) != text {
			t.Errorf("%q reads %q, %v", name, b, err)
		}
	}
	if to, err := os.Readlink(filepath.Join(kept, "link")); err != nil || to != "/etc/hostname" {
		t.Errorf("a link is kept as a link: %q, %v", to, err)
	}
	if _, err := os.Stat(filepath.Join(kept, "tracked")); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("a tracked file was copied: %v", err)
	}
	if _, err := os.Stat(r.worktree); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("the worktree is still there: %v", err)
	}
	if got := r.git(r.main, "worktree", "list", "--porcelain"); strings.Contains(got, "task-1") {
		t.Errorf("git still lists the worktree:\n%s", got)
	}

	// The next worktree of the same branch keeps its files apart.
	r.git(r.main, "worktree", "add", "-q", r.worktree, branch)
	r.write("notes.md", "newer")
	second, err := r.trees().Remove(t.Context(), r.worktree, home)
	if err != nil || second == kept {
		t.Fatalf("kept in %s, %v", second, err)
	}
	if b, err := os.ReadFile(filepath.Join(kept, "notes.md")); err != nil || string(b) != "mine" {
		t.Errorf("the first copy reads %q, %v", b, err)
	}
}

// A removal git stopped part way names the copy it leaves.
func TestAHalfDoneRemovalNamesTheCopy(t *testing.T) {
	if os.Getuid() == 0 {
		t.Skip("nothing refuses root a deletion")
	}
	r := newRepo(t)
	r.write("cache/blob", "bytes")
	shut := filepath.Join(r.worktree, "cache")
	if err := os.Chmod(shut, 0o500); err != nil { //nolint:gosec // G302: a directory nothing may be deleted from
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(shut, 0o700) }) //nolint:gosec // G302: as above, given back
	home := t.TempDir()
	_, err := r.trees().Remove(t.Context(), r.worktree, home)
	at := filepath.Join(home, "reclaimed", "widgets", branch)
	if err == nil || !strings.Contains(err.Error(), at) {
		t.Errorf("the removal said %v, want it to name %s", err, at)
	}
	if b, err := os.ReadFile(filepath.Join(at, "cache", "blob")); err != nil || string(b) != "bytes" {
		t.Errorf("the copy reads %q, %v", b, err)
	}
}

// What stops a removal leaves the worktree whole and no copy behind.
func TestARefusedRemovalLeavesTheWorktree(t *testing.T) {
	for name, spoil := range map[string]func(repo){
		"a nested repository": func(r repo) { r.git(r.worktree, "init", "-q", "nested") },
		"a locked worktree":   func(r repo) { r.git(r.main, "worktree", "lock", r.worktree) },
	} {
		r := newRepo(t)
		r.write("notes.md", "mine")
		spoil(r)
		home := t.TempDir()
		if kept, err := r.trees().Remove(t.Context(), r.worktree, home); err == nil {
			t.Errorf("%s: removed, kept in %s", name, kept)
		}
		if b, err := os.ReadFile(filepath.Join(r.worktree, "notes.md")); err != nil || string(b) != "mine" {
			t.Errorf("%s: the worktree's file reads %q, %v", name, b, err)
		}
		found, err := filepath.Glob(filepath.Join(home, "reclaimed", "widgets", "*", "*", "*"))
		if err != nil || len(found) != 0 {
			t.Errorf("%s: a copy was left behind: %v, %v", name, found, err)
		}
	}
	// A reclaim folder reached through a link could put the copies anywhere.
	r := newRepo(t)
	home, elsewhere := t.TempDir(), t.TempDir()
	r.write("notes.md", "mine")
	if err := os.Symlink(elsewhere, filepath.Join(home, "reclaimed")); err != nil {
		t.Fatal(err)
	}
	if kept, err := r.trees().Remove(t.Context(), r.worktree, home); err == nil {
		t.Errorf("copied through a link to %s", kept)
	}
}
