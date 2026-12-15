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
// one name, not a link, and no larger than MaxFileBytes. Each root is opened
// once, when the reader is made, and every read goes through it, so no
// directory swapped in later, at the root or below it, leads out of it.
func ReadUnder(roots []string) func(path string) ([]byte, error) {
	var held []heldRoot
	for _, candidate := range roots {
		resolved, err := filepath.EvalSymlinks(candidate)
		if err != nil {
			continue
		}
		r, err := os.OpenRoot(resolved)
		if err != nil {
			continue
		}
		// Held for the reader's life, which is the verb's.
		held = append(held, heldRoot{resolved, r})
	}
	return func(p string) ([]byte, error) {
		abs, err := filepath.Abs(p)
		if err != nil {
			return nil, err
		}
		dir, err := filepath.EvalSymlinks(filepath.Dir(abs))
		if err != nil {
			return nil, err
		}
		r, rel, ok := under(dir, held)
		if !ok {
			return nil, fmt.Errorf("%s is not under the session's worktree or scratch", p)
		}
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

// heldRoot is a root opened when the reader was made, with the resolved path
// it was opened at.
type heldRoot struct {
	path string
	root *os.Root
}

// under finds the held root whose path dir (already resolved) lies in, and
// dir's path relative to it.
func under(dir string, roots []heldRoot) (root *os.Root, rel string, ok bool) {
	for _, h := range roots {
		in, err := filepath.Rel(h.path, dir)
		if err == nil && in != ".." && !strings.HasPrefix(in, ".."+string(filepath.Separator)) {
			return h.root, in, true
		}
	}
	return nil, "", false
}
