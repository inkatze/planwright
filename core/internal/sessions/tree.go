package sessions

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/gitargs"
	"github.com/inkatze/planwright/core/internal/proc"
)

// reclaimed is the folder of a program's home that keeps a removed worktree's
// files.
const reclaimed = "reclaimed"

// Trees reads and removes workers' worktrees.
type Trees struct {
	Host  proc.Host
	Clock clock.Clock
	// Env is the environment git runs in, less its GIT_* selectors.
	Env []string
	// Limit bounds the question asked of the remote.
	Limit time.Duration
}

// gitSettings keep git from running a command the repository names: the
// remote is asked over ordinary transports, with git's and ssh's own programs.
var gitSettings = []string{
	"GIT_ALLOW_PROTOCOL=file:https:ssh", "GIT_TERMINAL_PROMPT=0", "GIT_NO_LAZY_FETCH=1", "GIT_NO_REPLACE_OBJECTS=1",
	"GIT_OPTIONAL_LOCKS=0", "GIT_SSH_COMMAND=ssh -oBatchMode=yes",
}

func (t *Trees) git(ctx context.Context, dir string, args ...string) (string, error) {
	c := exec.CommandContext(ctx, "git", append([]string{"-c", "core.hooksPath=/dev/null"}, gitargs.Hardened(args...)...)...) //nolint:gosec // G204: git by name, with arguments this package fixes
	c.Dir = dir
	for _, v := range t.Env {
		if !strings.HasPrefix(v, "GIT_") || strings.HasPrefix(v, "GIT_CONFIG_NOSYSTEM=") {
			c.Env = append(c.Env, v)
		}
	}
	c.Env = append(c.Env, gitSettings...)
	// What git starts to ask a remote holds its streams open: it ends with git.
	c.SysProcAttr, c.WaitDelay = &syscall.SysProcAttr{Setpgid: true}, time.Second
	c.Cancel = func() error { return syscall.Kill(-c.Process.Pid, syscall.SIGKILL) }
	out, err := c.Output()
	return strings.TrimSuffix(string(out), "\n"), err
}

// place is a linked worktree: its directory, and the checkout it was made
// from.
type place struct {
	dir, common, repo string
}

// errUnreadable is a worktree that is there and that git will not read.
var errUnreadable = errors.New("sessions: git cannot read the worktree")

// find reads dir as a linked worktree, nil when it is anything else.
func (t *Trees) find(ctx context.Context, dir string) (*place, error) {
	at, err := filepath.EvalSymlinks(dir)
	if err != nil {
		return nil, err
	}
	out, err := t.git(ctx, at, "rev-parse", "--path-format=absolute", "--show-toplevel", "--absolute-git-dir", "--git-common-dir")
	if exit, refused := errors.AsType[*exec.ExitError](err); refused {
		if _, none := os.Lstat(filepath.Join(at, ".git")); errors.Is(none, fs.ErrNotExist) {
			return nil, nil //nolint:nilnil // no repository is an answer, not a failure
		}
		return nil, fmt.Errorf("%w: %s", errUnreadable, strings.TrimSpace(string(exit.Stderr)))
	}
	if err != nil {
		return nil, err
	}
	f := strings.Split(out, "\n")
	if len(f) != 3 || f[0] != at || f[1] == f[2] {
		return nil, nil //nolint:nilnil // the main checkout, or a directory inside one, is no worker's own worktree
	}
	name := filepath.Base(f[2])
	if name == ".git" {
		name = filepath.Base(filepath.Dir(f[2]))
	}
	return &place{dir: at, common: f[2], repo: strings.TrimSuffix(name, ".git")}, nil
}

// Look reads the evidence of the worktree at dir, nil when dir is no linked
// worktree of its own. since is when the worker was registered.
func (t *Trees) Look(ctx context.Context, dir string, since time.Time) (*Tree, error) {
	if _, err := os.Lstat(dir); errors.Is(err, fs.ErrNotExist) {
		return &Tree{Gone: true}, nil
	}
	p, err := t.find(ctx, dir)
	if errors.Is(err, errUnreadable) {
		return &Tree{}, nil
	}
	if err != nil || p == nil {
		return nil, err
	}
	out := &Tree{}
	// Its settings may name commands that either question would run.
	if t.plain(ctx, p.dir) {
		out.Clean, out.Pushed = t.clean(ctx, p.dir), t.pushed(ctx, p.dir)
	}
	out.Free = t.Free(ctx, p.dir, since)
	return out, nil
}

// Free says whether no process holds dir open. since is as Look has it.
func (t *Trees) Free(ctx context.Context, dir string, since time.Time) Fact {
	holders, err := t.Host.Holding(ctx, dir, since)
	if err != nil {
		return Unknown
	}
	return fact(len(holders) == 0)
}

// commands are the settings that have git run a command, or go through a
// proxy, when it reads a worktree or asks its remote, or that lift a check on
// what a credential helper is asked. Every http setting counts: some name files
// or lift checks, and none is needed here.
var commands = regexp.MustCompile(`^(filter\..*\.(clean|process)|credential\.(.*\.)?(helper|protectprotocol|sanitizeprompt)|core\.askpass|http\..*|alias\.remote-.*|remote\..*\.(vcs|proxy))$`)

// plain says that no setting of the repository's own is one of commands. The
// same setting in the operator's configuration is the operator's.
func (t *Trees) plain(ctx context.Context, dir string) bool {
	out, err := t.git(ctx, dir, "config", "--list", "--includes", "--show-scope", "--name-only", "-z")
	if err != nil {
		return false
	}
	f := strings.Split(strings.TrimSuffix(out, "\x00"), "\x00")
	for i := 0; i+1 < len(f); i += 2 {
		if (f[i] == "local" || f[i] == "worktree") && commands.MatchString(f[i+1]) {
			return false
		}
	}
	return len(f)%2 == 0
}

// clean says whether every tracked file is as committed. Work git's status
// leaves out, in a submodule or in a file marked to be left alone, is unclear.
func (t *Trees) clean(ctx context.Context, dir string) Fact {
	changes, err := t.git(ctx, dir, "status", "--porcelain", "--untracked-files=no")
	if err != nil {
		return Unknown
	}
	if changes != "" {
		return No
	}
	index, err := t.git(ctx, dir, "ls-files", "--stage", "-v", "-z")
	if err != nil {
		return Unknown
	}
	for entry := range strings.SplitSeq(strings.TrimSuffix(index, "\x00"), "\x00") {
		if entry == "" {
			continue
		}
		how, name, ok := strings.Cut(entry, "\t")
		if !ok {
			return Unknown
		}
		at := filepath.Join(dir, name)
		if strings.HasPrefix(how, "H 160000 ") {
			if inside, err := os.ReadDir(at); len(inside) > 0 || (err != nil && !errors.Is(err, fs.ErrNotExist)) {
				return Unknown
			}
		} else if !strings.HasPrefix(how, "H ") {
			if _, err := os.Lstat(at); !errors.Is(err, fs.ErrNotExist) {
				return Unknown
			}
		}
	}
	return Yes
}

func fact(yes bool) Fact {
	if yes {
		return Yes
	}
	return No
}

var remoteName = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9._-]*$`)

// standing is a worktree with what it has checked out: its branch, that
// branch's head and the address of the remote it is pushed to.
type standing struct {
	*place
	branch, head, url string
}

// stands reads what the worktree at dir has checked out, nil when dir is gone
// or no linked worktree of its own.
func (t *Trees) stands(ctx context.Context, dir string) (*standing, error) {
	p, err := t.find(ctx, dir)
	if errors.Is(err, fs.ErrNotExist) || (err == nil && p == nil) {
		return nil, nil //nolint:nilnil // no worktree is an answer, not a failure
	}
	if err != nil {
		return nil, err
	}
	s := &standing{place: p}
	if s.head, err = t.git(ctx, p.dir, "rev-parse", "--verify", "HEAD^{commit}"); err != nil {
		return nil, err
	}
	remote := "origin"
	if s.branch, err = t.git(ctx, p.dir, "symbolic-ref", "--quiet", "--short", "HEAD"); err == nil {
		remote = t.remoteOf(ctx, p.dir, s.branch)
	}
	if s.url, err = t.git(ctx, p.dir, "config", "--get", "remote."+remote+".url"); err != nil {
		s.url = ""
	}
	return s, nil
}

// remoteOf names the remote a branch is pushed to.
func (t *Trees) remoteOf(ctx context.Context, dir, branch string) string {
	if remote, err := t.git(ctx, dir, "config", "--get", "branch."+branch+".remote"); err == nil {
		return remote
	}
	return "origin"
}

// pushed asks the remote itself whether its branch is at the local head.
func (t *Trees) pushed(ctx context.Context, dir string) Fact {
	head, err := t.git(ctx, dir, "rev-parse", "--verify", "HEAD^{commit}")
	if err != nil {
		return Unknown
	}
	name, err := t.git(ctx, dir, "symbolic-ref", "--quiet", "--short", "HEAD")
	if err != nil {
		return Unknown
	}
	remote := t.remoteOf(ctx, dir, name)
	if !remoteName.MatchString(remote) {
		return Unknown
	}
	ctx, stop := clock.Within(ctx, t.Clock, t.Limit)
	defer stop()
	ref := "refs/heads/" + name
	out, err := t.git(ctx, dir, "ls-remote", "--upload-pack=git-upload-pack", remote, ref)
	if err != nil {
		return Unknown
	}
	for line := range strings.Lines(out) {
		if oid, at, ok := strings.Cut(strings.TrimSpace(line), "\t"); ok && at == ref {
			return fact(oid == head)
		}
	}
	return No
}

// Remove copies the worktree's untracked and ignored files into the reclaim
// folder of the home given, then removes the worktree, and gives the folder.
// Nothing is removed unless every file was copied and none changed meanwhile,
// a tracked one included.
func (t *Trees) Remove(ctx context.Context, dir, home string) (kept string, err error) {
	p, err := t.find(ctx, dir)
	if err != nil {
		return "", err
	}
	if p == nil {
		return "", fmt.Errorf("sessions: %s is not a linked worktree", dir)
	}
	name, err := t.git(ctx, p.dir, "symbolic-ref", "--quiet", "--short", "HEAD")
	if err != nil {
		return "", fmt.Errorf("sessions: %s is on no branch", dir)
	}
	if !t.plain(ctx, p.dir) {
		return "", fmt.Errorf("sessions: the settings of %s name commands git would run", dir)
	}
	before, err := t.files(ctx, p.dir)
	if err != nil {
		return "", err
	}
	kept, drop, err := copyOut(ctx, p, name, home, before)
	if err != nil {
		return "", err
	}
	after, err := t.files(ctx, p.dir)
	if err == nil && !sameFiles(before, after) {
		err = fmt.Errorf("sessions: %s changed while its files were copied", dir)
	}
	if err == nil && t.clean(ctx, p.dir) != Yes {
		err = fmt.Errorf("sessions: a tracked file of %s is not shown to be as committed", dir)
	}
	// From here the time running out ends nothing half done.
	ctx = context.WithoutCancel(ctx)
	if err == nil {
		_, err = t.git(ctx, p.dir, "--git-dir="+p.common, "worktree", "remove", "--force", p.dir)
		if exit, refused := errors.AsType[*exec.ExitError](err); refused {
			err = fmt.Errorf("sessions: git did not remove %s: %s", dir, strings.TrimSpace(string(exit.Stderr)))
		}
	}
	if err != nil {
		// A removal that stopped part way may have deleted what was copied.
		if now, again := t.files(ctx, p.dir); again == nil && sameFiles(before, now) {
			return "", errors.Join(err, drop())
		}
		return "", fmt.Errorf("%w; a copy of the files git did not track is in %s", err, kept)
	}
	return kept, nil
}

// file is one untracked or ignored file, by its path in the worktree.
type file struct {
	path string
	info fs.FileInfo
}

func sameFiles(a, b []file) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i].path != b[i].path || !os.SameFile(a[i].info, b[i].info) || a[i].info.Size() != b[i].info.Size() || !a[i].info.ModTime().Equal(b[i].info.ModTime()) {
			return false
		}
	}
	return true
}

// files lists the worktree's untracked and ignored files, in git's order.
func (t *Trees) files(ctx context.Context, dir string) ([]file, error) {
	out, err := t.git(ctx, dir, "ls-files", "--others", "-z")
	if err != nil {
		return nil, fmt.Errorf("sessions: listing the files git does not track: %w", err)
	}
	var found []file
	for rel := range strings.SplitSeq(out, "\x00") {
		if rel == "" {
			continue
		}
		if nested, is := strings.CutSuffix(rel, "/"); is {
			return nil, fmt.Errorf("sessions: %s holds a repository of its own", nested)
		}
		if !filepath.IsLocal(rel) {
			return nil, fmt.Errorf("sessions: git lists %q, outside the worktree", rel)
		}
		info, err := os.Lstat(filepath.Join(dir, rel))
		if err != nil {
			return nil, err
		}
		found = append(found, file{rel, info})
	}
	return found, nil
}

// copyOut copies files into a folder of their own under the home's reclaim
// folder, and gives the folder and what takes the copies back. The copies are
// reached through the home alone, so a link planted below it leads nowhere.
func copyOut(ctx context.Context, p *place, branch, home string, all []file) (kept string, drop func() error, err error) {
	rel := filepath.Join(reclaimed, p.repo, branch)
	if !filepath.IsLocal(rel) || p.repo == "" {
		return "", nil, fmt.Errorf("sessions: %q and %q name no folder", p.repo, branch)
	}
	if err := os.MkdirAll(home, 0o700); err != nil {
		return "", nil, err
	}
	root, err := os.OpenRoot(home)
	if err != nil {
		return "", nil, err
	}
	defer func() { err = errors.Join(err, root.Close()) }()
	if err := root.MkdirAll(filepath.Dir(rel), 0o700); err != nil {
		return "", nil, err
	}
	// "~" is in no branch's name, so a later copy's folder is no branch's.
	at := rel
	for n := 2; ; n++ {
		err := root.Mkdir(at, 0o700)
		if err == nil {
			break
		}
		if !errors.Is(err, fs.ErrExist) {
			return "", nil, err
		}
		at = fmt.Sprintf("%s~%d", rel, n)
	}
	kept = filepath.Join(home, at)
	drop = func() (err error) {
		root, err := os.OpenRoot(home)
		if err != nil {
			return err
		}
		return errors.Join(root.RemoveAll(at), root.Close())
	}
	source, err := os.OpenRoot(p.dir)
	if err == nil {
		for _, f := range all {
			if err = ctx.Err(); err == nil {
				err = copyFile(source, root, f, filepath.Join(at, f.path))
			}
			if err != nil {
				err = fmt.Errorf("sessions: copying %q: %w", f.path, err)
				break
			}
		}
		err = errors.Join(err, source.Close())
	}
	if err != nil {
		return "", nil, errors.Join(err, root.RemoveAll(at))
	}
	return kept, drop, nil
}

func copyFile(from, to *os.Root, f file, name string) error {
	if err := to.MkdirAll(filepath.Dir(name), 0o700); err != nil {
		return err
	}
	switch mode := f.info.Mode(); {
	case mode&fs.ModeSymlink != 0:
		target, err := from.Readlink(f.path)
		if err != nil {
			return err
		}
		return to.Symlink(target, name)
	case !mode.IsRegular():
		// A socket or a pipe holds nothing to keep.
		return nil
	}
	// A pipe put in the file's place would hold a plain open for ever.
	in, err := from.OpenFile(f.path, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return err
	}
	defer in.Close()
	if now, err := in.Stat(); err != nil || !os.SameFile(now, f.info) {
		return errors.Join(err, errors.New("another file took its place"))
	}
	out, err := to.OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, f.info.Mode().Perm()|0o600)
	if err != nil {
		return err
	}
	n, err := io.Copy(out, io.LimitReader(in, f.info.Size()+1))
	if err := errors.Join(err, out.Sync(), out.Close()); err != nil {
		return err
	}
	if n != f.info.Size() {
		return fmt.Errorf("%d bytes were copied of %d", n, f.info.Size())
	}
	return nil
}
