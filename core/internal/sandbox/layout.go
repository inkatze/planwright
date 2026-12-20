package sandbox

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

// maxPointer bounds a git pointer file read: a path and its label.
const maxPointer = 4096

// Discover reads where the repository holding dir keeps its work tree and
// git directories, from the files git itself keeps, running no git: the
// nearest directory at or above dir holding a .git entry, its own and the
// shared git directory, and every other linked work tree. Paths are resolved
// through their links. What it cannot read it leaves empty, as it leaves the
// kind, the home, the scratch and the core's data home for the caller.
func Discover(dir string) Session { return discover(dir, true) }

// DiscoverGitDirs is Discover reading no sibling's pointer file: each other
// linked work tree's git directory is listed, as Discover lists it, with
// its work tree left empty. A judge of writes needs only the git
// directories, and reading every sibling's pointer on each call costs a file
// per worktree.
func DiscoverGitDirs(dir string) Session { return discover(dir, false) }

func discover(dir string, worktrees bool) Session {
	var s Session
	dir, err := filepath.EvalSymlinks(dir)
	if err != nil || !filepath.IsAbs(dir) {
		return s
	}
	for s.Worktree == "" {
		fi, err := os.Lstat(filepath.Join(dir, ".git"))
		switch {
		case err != nil && dir == filepath.Dir(dir):
			return s
		case err != nil:
			dir = filepath.Dir(dir)
		case fi.IsDir():
			s.Worktree, s.GitDir = dir, filepath.Join(dir, ".git")
		case fi.Mode().IsRegular():
			gd, ok := pointer(filepath.Join(dir, ".git"), "gitdir: ", dir)
			if !ok {
				return Session{}
			}
			s.Worktree, s.GitDir = dir, gd
		default:
			return Session{}
		}
	}
	s.CommonDir = s.GitDir
	if cd, ok := pointer(filepath.Join(s.GitDir, "commondir"), "", s.GitDir); ok {
		s.CommonDir = cd
	}
	entries, err := os.ReadDir(filepath.Join(s.CommonDir, "worktrees"))
	if err != nil {
		return s
	}
	for _, e := range entries {
		gd := filepath.Join(s.CommonDir, "worktrees", e.Name())
		if gd == s.GitDir || !e.IsDir() {
			continue
		}
		if !worktrees {
			s.Siblings = append(s.Siblings, Sibling{GitDir: gd})
			continue
		}
		// A sibling whose pointer cannot be read keeps its git directory in
		// the list, as the hook's layout does, so the profile denies what
		// the shadow judged denied.
		sib := Sibling{GitDir: gd}
		if dotGit, ok := pointer(filepath.Join(gd, "gitdir"), "", gd); ok {
			sib.Worktree = filepath.Dir(dotGit)
		}
		s.Siblings = append(s.Siblings, sib)
	}
	return s
}

// pointer reads a one-line git pointer file: label, then a path relative to
// base when not absolute, resolved through its links as far as it exists.
func pointer(file, label, base string) (string, bool) {
	// O_NONBLOCK: a FIFO the session left in a pointer's place opens at once,
	// to be refused below, rather than hold the hook or a launch for a writer.
	f, err := os.OpenFile(file, os.O_RDONLY|syscall.O_NONBLOCK, 0) //nolint:gosec // G304: a pointer file git keeps in the repository being read.
	if err != nil {
		return "", false
	}
	defer f.Close()
	if fi, err := f.Stat(); err != nil || !fi.Mode().IsRegular() {
		return "", false
	}
	buf := make([]byte, maxPointer+1)
	n, _ := f.Read(buf)
	line, _, _ := bytes.Cut(buf[:n], []byte("\n"))
	if n > maxPointer {
		return "", false
	}
	p, ok := strings.CutPrefix(strings.TrimSuffix(string(line), "\r"), label)
	if !ok || p == "" {
		return "", false
	}
	if !filepath.IsAbs(p) {
		p = filepath.Join(base, p)
	}
	p = filepath.Clean(p)
	if landed, err := filepath.EvalSymlinks(p); err == nil {
		p = landed
	}
	return p, true
}
