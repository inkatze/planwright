// Package prepared gives tests their own copy of a directory that is costly to
// make, such as a store migrated from nothing.
package prepared

import (
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

type entry struct {
	rel  string
	mode fs.FileMode
	body []byte
}

var made = struct {
	sync.Mutex
	trees map[string][]entry
}{trees: map[string][]entry{}}

// Dir makes dir, which must not exist, a copy of the directory fill makes at
// the path it is given. fill runs once per test binary for each name, so the
// name must tell apart everything fill's result depends on, and it must not
// call Dir itself. A write-ahead log fill leaves behind is refused: its database
// is still open, or was not closed cleanly.
func Dir(tb testing.TB, name, dir string, fill func(at string) error) {
	tb.Helper()
	tree, err := treeOf(name, filepath.Join(tb.TempDir(), "prepared"), fill)
	if err != nil {
		tb.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Dir(dir), 0o700); err != nil {
		tb.Fatal(err)
	}
	for _, e := range tree {
		p := filepath.Join(dir, e.rel)
		if e.mode.IsDir() {
			err = os.Mkdir(p, 0o700)
		} else {
			err = os.WriteFile(p, e.body, 0o600)
		}
		if err == nil {
			// The umask does not reach a mode set this way.
			err = os.Chmod(p, e.mode)
		}
		if err != nil {
			tb.Fatal(err)
		}
	}
}

func treeOf(name, at string, fill func(string) error) ([]entry, error) {
	made.Lock()
	defer made.Unlock()
	if tree, ok := made.trees[name]; ok {
		return tree, nil
	}
	if err := fill(at); err != nil {
		return nil, err
	}
	var tree []entry
	src := os.DirFS(at)
	err := fs.WalkDir(src, ".", func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		e := entry{rel: p, mode: info.Mode()}
		if !d.IsDir() {
			if strings.HasSuffix(p, "-wal") {
				return fmt.Errorf("prepared: %s: a database still open, or not closed cleanly", p)
			}
			if e.body, err = fs.ReadFile(src, p); err != nil {
				return err
			}
		}
		tree = append(tree, e)
		return nil
	})
	if err != nil {
		return nil, err
	}
	made.trees[name] = tree
	return tree, nil
}
