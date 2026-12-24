package sessions

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/proc"
)

func (r repo) look() Tree {
	r.t.Helper()
	got, err := r.trees().Look(r.t.Context(), r.worktree, epoch)
	if err != nil || got == nil {
		r.t.Fatalf("looked at %+v: %v", got, err)
	}
	return *got
}

// REQ-F1.5: work git's own status leaves out is never read as none.
func TestWorkStatusHidesIsNotClean(t *testing.T) {
	for name, hide := range map[string]func(repo){
		"in a submodule": func(r repo) {
			r.git(r.remote, "symbolic-ref", "HEAD", "refs/heads/"+branch)
			r.git(r.worktree, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", r.remote, "dep")
			r.git(r.worktree, "commit", "-q", "-m", "dep")
			r.git(r.worktree, "push", "-q", "origin", branch)
			r.write("dep/scratch", "mine")
		},
		"behind skip-worktree": func(r repo) {
			r.git(r.worktree, "update-index", "--skip-worktree", "tracked")
			r.write("tracked", "edited")
		},
		"behind assume-unchanged": func(r repo) {
			r.git(r.worktree, "update-index", "--assume-unchanged", "tracked")
			r.write("tracked", "edited")
		},
	} {
		t.Run(name, func(t *testing.T) {
			r := newRepo(t)
			hide(r)
			if got := r.look(); got.Clean == Yes {
				t.Errorf("read as clean: %+v", got)
			}
			if _, err := r.trees().Remove(t.Context(), r.worktree, t.TempDir()); err == nil || !present(r.worktree) {
				t.Errorf("the worktree was removed: %v", err)
			}
		})
	}
	// A sparse checkout's absent files hold nothing.
	r := newRepo(t)
	r.git(r.worktree, "update-index", "--skip-worktree", "tracked")
	if err := os.Remove(filepath.Join(r.worktree, "tracked")); err != nil {
		t.Fatal(err)
	}
	if got := r.look(); got.Clean != Yes {
		t.Errorf("a file left out of the checkout: %+v", got)
	}
}

// REQ-F1.5: a worktree git cannot read is unclear, not no worktree.
func TestAWorktreeGitCannotReadIsUnclear(t *testing.T) {
	r := newRepo(t)
	if err := os.WriteFile(filepath.Join(r.main, ".git", "config"), []byte("[broken"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := r.look(); got != (Tree{}) {
		t.Errorf("read as %+v", got)
	}
}

// changing is a context that makes a change once, when it is first asked
// whether it ended after the listing: while the files are being copied.
type changing struct {
	context.Context
	once func()
}

func (c changing) Err() error { c.once(); return c.Context.Err() }

// REQ-F1.5: a tracked file changed while the loose ones are copied keeps the
// worktree.
func TestAnEditDuringTheCopyKeepsTheWorktree(t *testing.T) {
	r := newRepo(t)
	r.write("notes.md", "mine")
	home, edited := t.TempDir(), false
	ctx := changing{t.Context(), func() {
		if found, _ := filepath.Glob(filepath.Join(home, reclaimed, "widgets", "*", "*", "*")); len(found) > 0 && !edited {
			edited = true
			r.write("tracked", "edited")
		}
	}}
	if _, err := r.trees().Remove(ctx, r.worktree, home); err == nil || !edited {
		t.Errorf("edited %t, removed with %v", edited, err)
	}
	if b, err := os.ReadFile(filepath.Join(r.worktree, "tracked")); err != nil || string(b) != "edited" {
		t.Errorf("the edit reads %q, %v", b, err)
	}
	if found, _ := filepath.Glob(filepath.Join(home, reclaimed, "widgets", "*", "*", "*")); len(found) != 0 {
		t.Errorf("a copy was left behind: %v", found)
	}
}

// A copy whose time ran out is taken back, so that passes cut short do not
// pile copies up.
func TestACopyOutOfTimeIsTakenBack(t *testing.T) {
	r := newRepo(t)
	r.write("a", "1")
	r.write("b", "2")
	home := t.TempDir()
	ended, end := context.WithCancel(t.Context())
	ctx := changing{ended, func() {
		if found, _ := filepath.Glob(filepath.Join(home, reclaimed, "widgets", "*", "*", "*", "a")); len(found) > 0 {
			end()
		}
	}}
	defer end()
	if _, err := r.trees().Remove(ctx, r.worktree, home); !errors.Is(err, context.Canceled) {
		t.Errorf("removed with %v", err)
	}
	if found, _ := filepath.Glob(filepath.Join(home, reclaimed, "widgets", "*", "*", "*")); len(found) != 0 || !present(r.worktree) {
		t.Errorf("a copy was left behind: %v", found)
	}
}

// A listed file swapped for a pipe is refused, where opening it would wait
// for a writer.
func TestAFileSwappedForAPipeIsRefused(t *testing.T) {
	r := newRepo(t)
	r.write("notes.md", "mine")
	path := filepath.Join(r.worktree, "notes.md")
	all, err := r.trees().files(t.Context(), r.worktree)
	if err != nil {
		t.Fatal(err)
	}
	if err := errors.Join(os.Remove(path), syscall.Mkfifo(path, 0o600)); err != nil {
		t.Fatal(err)
	}
	if _, _, err := copyOut(t.Context(), &place{dir: r.worktree, repo: "widgets"}, branch, t.TempDir(), all); err == nil {
		t.Error("a pipe was copied")
	}
}

// Reading a worktree runs no command its repository's settings name.
func TestARepositorysCommandsAreNotRun(t *testing.T) {
	mark := filepath.Join(t.TempDir(), "ran")
	for name, set := range map[string][]string{
		"a remote's helper":   {"alias.remote-ssh", "!touch " + mark},
		"a remote's proxy":    {"remote.origin.proxy", "http://127.0.0.1:1"},
		"a remote's own git":  {"remote.origin.vcs", "ext"},
		"a lifted check":      {"credential.protectProtocol", "false"},
		"another lifted one":  {"credential.sanitizePrompt", "false"},
		"a filter":            {"filter.x.clean", "touch " + mark + "; cat"},
		"a credential helper": {"credential.helper", "!touch " + mark},
		"an askpass program":  {"core.askPass", "touch " + mark},
		"a proxy":             {"http.proxy", "http://127.0.0.1:1"},
	} {
		r := newRepo(t)
		r.git(r.main, append([]string{"config"}, set...)...)
		if name == "a remote's helper" {
			r.git(r.main, "remote", "set-url", "origin", "ssh::x")
		}
		r.write(".gitattributes", "* filter=x\n")
		later := epoch.AddDate(0, 0, 1)
		if err := os.Chtimes(filepath.Join(r.worktree, "tracked"), later, later); err != nil {
			t.Fatal(err)
		}
		if got := r.look(); got.Clean == Yes || got.Pushed == Yes {
			t.Errorf("%s: read as %+v", name, got)
		}
		if present(mark) {
			t.Errorf("%s was run", name)
		}
	}
}

// A remote that never answers is given up at the limit, with what git started
// to ask it.
func TestARemoteThatHangsIsGivenUp(t *testing.T) {
	r := newRepo(t)
	bin := t.TempDir()
	fifo := filepath.Join(bin, "never")
	if err := syscall.Mkfifo(fifo, 0o600); err != nil {
		t.Fatal(err)
	}
	// It holds git's streams open and waits for a writer that never comes.
	if err := os.WriteFile(filepath.Join(bin, "ssh"), []byte("#!/bin/sh\necho $$ >'"+bin+"/asking'\nmv '"+bin+"/asking' '"+bin+"/asked'\nread -r _ <'"+fifo+"'\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	r.git(r.main, "remote", "set-url", "origin", "ssh://nobody@example.invalid/x")
	tr := r.trees()
	tr.Env = append([]string{"PATH=" + bin + ":" + os.Getenv("PATH")}, r.env[1:]...)
	at := clock.NewFake(epoch)
	tr.Clock = at
	got := make(chan Fact)
	go func() { got <- tr.pushed(t.Context(), r.worktree) }()
	for !present(filepath.Join(bin, "asked")) {
		if err := exec.CommandContext(t.Context(), "true").Run(); err != nil {
			t.Fatal(err)
		}
	}
	said, err := os.ReadFile(filepath.Join(bin, "asked"))
	if err != nil {
		t.Fatal(err)
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(said)))
	if err != nil {
		t.Fatal(err)
	}
	asking, err := proc.System{}.Read(pid)
	if err != nil {
		t.Fatal(err)
	}
	at.Advance(tr.Limit)
	if f := <-got; f != Unknown {
		t.Errorf("a remote that hangs reads as %v", f)
	}
	ended(asking.ID)
}
