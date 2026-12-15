package act

import (
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

// MaxFileBytes is the largest body, notes or comments file a verb reads.
const MaxFileBytes = 256 << 10

// ReadUnder reads a file the call names only from under roots (the session's
// worktree and its scratch), so a call cannot post a key or a token from
// elsewhere on the host to the forge. The file must be a regular file with
// one name, not a link, opened through the root so no directory swapped in
// meanwhile leads out of it, and no larger than MaxFileBytes.
func ReadUnder(roots []string) func(path string) ([]byte, error) {
	return func(p string) ([]byte, error) {
		abs, err := filepath.Abs(p)
		if err != nil {
			return nil, err
		}
		dir, err := filepath.EvalSymlinks(filepath.Dir(abs))
		if err != nil {
			return nil, err
		}
		root, rel, ok := under(dir, roots)
		if !ok {
			return nil, fmt.Errorf("%s is not under the session's worktree or scratch", p)
		}
		r, err := os.OpenRoot(root)
		if err != nil {
			return nil, err
		}
		defer r.Close()
		name := filepath.Join(rel, filepath.Base(abs))
		// The root follows a last-component link that stays inside it, whatever
		// the open's flags, so the name is read without following first.
		named, err := r.Lstat(name)
		if err != nil {
			return nil, err
		}
		if named.Mode()&os.ModeSymlink != 0 {
			return nil, fmt.Errorf("%s is a link", p)
		}
		// O_NONBLOCK: opening a FIFO returns at once, to be refused below.
		f, err := r.OpenFile(name, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
		if err != nil {
			return nil, err
		}
		defer f.Close()
		fi, err := f.Stat()
		if err != nil {
			return nil, err
		}
		if !os.SameFile(named, fi) {
			return nil, fmt.Errorf("%s changed while it was opened", p)
		}
		if !fi.Mode().IsRegular() {
			return nil, fmt.Errorf("%s is not a regular file", p)
		}
		// A second name may be a hard link to a file outside the roots.
		if st, ok := fi.Sys().(*syscall.Stat_t); !ok || st.Nlink != 1 {
			return nil, fmt.Errorf("%s has more than one name", p)
		}
		b, err := io.ReadAll(io.LimitReader(f, MaxFileBytes+1))
		if err != nil {
			return nil, err
		}
		if len(b) > MaxFileBytes {
			return nil, fmt.Errorf("%s is larger than %d bytes", p, MaxFileBytes)
		}
		return b, nil
	}
}

// under finds the root, resolved, that dir (already resolved) lies in, and
// dir's path relative to it.
func under(dir string, roots []string) (root, rel string, ok bool) {
	for _, candidate := range roots {
		resolved, err := filepath.EvalSymlinks(candidate)
		if err != nil {
			continue
		}
		in, err := filepath.Rel(resolved, dir)
		if err == nil && in != ".." && !strings.HasPrefix(in, ".."+string(filepath.Separator)) {
			return resolved, in, true
		}
	}
	return "", "", false
}
