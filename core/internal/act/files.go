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
// elsewhere on the host to the forge. The file must be a regular file, not a
// link, whose resolved directory lies under a root, and no larger than
// MaxFileBytes.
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
		if !under(dir, roots) {
			return nil, fmt.Errorf("%s is not under the session's worktree or scratch", p)
		}
		f, err := os.OpenFile(filepath.Join(dir, filepath.Base(abs)), os.O_RDONLY|syscall.O_NOFOLLOW, 0) //nolint:gosec // G304: confined to the session's roots above, links refused
		if err != nil {
			return nil, err
		}
		defer f.Close()
		fi, err := f.Stat()
		if err != nil {
			return nil, err
		}
		if !fi.Mode().IsRegular() {
			return nil, fmt.Errorf("%s is not a regular file", p)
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

// under reports whether dir, already resolved, lies in one of roots.
func under(dir string, roots []string) bool {
	for _, r := range roots {
		r, err := filepath.EvalSymlinks(r)
		if err != nil {
			continue
		}
		rel, err := filepath.Rel(r, dir)
		if err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
			return true
		}
	}
	return false
}
