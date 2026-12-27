package main

import (
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/inkatze/planwright/core/internal/clock"
	"github.com/inkatze/planwright/core/internal/store"
)

// templates names the directories copied has filled.
var templates = struct {
	sync.Mutex
	filled map[string]bool
}{filled: map[string]bool{}}

// copied makes dir a copy of the directory fill fills, once per test run for
// each name, so a test has its own at the price of a copy.
func copied(t *testing.T, name, dir string, fill func(at string)) {
	t.Helper()
	from := filepath.Join(builds.dir, name)
	func() {
		templates.Lock()
		defer templates.Unlock()
		if !templates.filled[name] {
			fill(from)
			templates.filled[name] = true
		}
	}()
	err := filepath.WalkDir(from, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(from, p)
		if err != nil {
			return err
		}
		info, err := d.Info()
		if err != nil {
			return err
		}
		if d.IsDir() {
			return os.Mkdir(filepath.Join(dir, rel), info.Mode().Perm())
		}
		b, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		return os.WriteFile(filepath.Join(dir, rel), b, info.Mode().Perm())
	})
	if err != nil {
		t.Fatal(err)
	}
}

// freshStore puts at dir, unless something is there, what the first opening of
// a store at clk's reading leaves there, keep snapshots kept. Migrating an empty
// store costs a test more than all else it does over one.
func freshStore(t *testing.T, dir string, clk clock.Clock, keep int) {
	t.Helper()
	if _, err := os.Lstat(dir); err == nil {
		return
	}
	if err := os.MkdirAll(filepath.Dir(dir), 0o700); err != nil {
		t.Fatal(err)
	}
	copied(t, fmt.Sprintf("store-%d-%d", clk.Now().UnixNano(), keep), dir, func(at string) {
		s, err := store.Open(t.Context(), store.Options{Dir: at, BusyTimeout: time.Second, Snapshots: keep, Clock: clk})
		if err == nil {
			err = s.Close()
		}
		if err != nil {
			t.Fatal(err)
		}
	})
}

// feeding is held while stdin is one test's.
var feeding sync.Mutex

// feed runs a command with in as its standard input. The command takes stdin
// up as it begins to read, so tests side by side wait for each other only
// until then.
func feed(in io.Reader, command func()) {
	feeding.Lock()
	old := stdin
	taken := sync.OnceFunc(func() {
		stdin = old
		feeding.Unlock()
	})
	defer taken()
	stdin = &fed{Reader: in, taken: taken}
	command()
}

type fed struct {
	io.Reader
	taken func()
}

func (f *fed) Read(p []byte) (int, error) {
	f.taken()
	return f.Reader.Read(p)
}
