package gitargs

import (
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

var gitExec = regexp.MustCompile(`exec\.Command(Context)?\((ctx, |[a-zA-Z.()]+, )?"git"`)

// Every git the core runs itself, outside its tests, carries the settings.
func TestEveryCoreGitIsHardened(t *testing.T) {
	core, err := filepath.Abs(filepath.Join("..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	seen := 0
	err = filepath.WalkDir(core, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(p, ".go") || strings.HasSuffix(p, "_test.go") {
			return err
		}
		b, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		for i, line := range strings.Split(string(b), "\n") {
			if gitExec.MatchString(line) {
				seen++
				if !strings.Contains(line, "Hardened(") {
					t.Errorf("%s:%d runs git without gitargs.Hardened", p, i+1)
				}
			}
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if seen == 0 {
		t.Fatal("no git call found, so the scan proves nothing")
	}
}

func run(t *testing.T, dir string, args ...string) {
	t.Helper()
	cmd := exec.CommandContext(t.Context(), "git", args...)
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL="+filepath.Join(dir, "no-global"), "HOME="+dir)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("git %v: %v: %s", args, err, out)
	}
}

// fsmonitorRepo builds a repository whose submodule's git directory sits
// where a session could write it, its config (and the repository's own when
// own is set) naming an fsmonitor command that leaves a marker when any git
// runs it.
func fsmonitorRepo(t *testing.T, own bool) (repo, marker string) {
	t.Helper()
	root := t.TempDir()
	repo, marker = filepath.Join(root, "repo"), filepath.Join(root, "ran")
	hook := filepath.Join(root, "monitor.sh")
	if err := os.WriteFile(hook, []byte("#!/bin/sh\ntouch "+marker+"\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	run(t, root, "init", "-q", repo)
	run(t, repo, "config", "user.email", "t@example.com")
	run(t, repo, "config", "user.name", "t")
	sub := filepath.Join(repo, "sub")
	run(t, root, "init", "-q", sub)
	run(t, sub, "config", "user.email", "t@example.com")
	run(t, sub, "config", "user.name", "t")
	run(t, sub, "commit", "-q", "--allow-empty", "-m", "x")
	run(t, repo, "add", "sub")
	run(t, repo, "commit", "-q", "-m", "gitlink")
	gd := filepath.Join(root, "writable", "gd")
	if err := os.MkdirAll(filepath.Dir(gd), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(filepath.Join(sub, ".git"), gd); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(sub, ".git"), []byte("gitdir: "+gd+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	run(t, sub, "config", "core.fsmonitor", hook)
	if own {
		run(t, repo, "config", "core.fsmonitor", hook)
	}
	return repo, marker
}

// The core's own git runs no fsmonitor command, the repository's or a
// submodule's, and looks into no submodule.
func TestHardenedGitRunsNoMonitor(t *testing.T) {
	for _, own := range []bool{true, false} {
		t.Run(map[bool]string{true: "repository", false: "submodule only"}[own], func(t *testing.T) {
			hardenedRunsNoMonitor(t, own)
		})
	}
}

func hardenedRunsNoMonitor(t *testing.T, own bool) {
	t.Helper()
	repo, marker := fsmonitorRepo(t, own)
	ran := func(args []string) bool {
		t.Helper()
		_ = os.Remove(marker)
		run(t, repo, args...)
		_, err := os.Stat(marker)
		return err == nil
	}
	if !ran([]string{"status", "--porcelain"}) {
		t.Fatal("the fixture's monitor never ran under plain git, so the test proves nothing")
	}
	for _, args := range [][]string{
		{"status", "--porcelain"},
		{"diff", "--quiet", "HEAD"},
	} {
		if ran(Hardened(args...)) {
			t.Errorf("hardened git %v ran an fsmonitor command", args)
		}
	}
}
