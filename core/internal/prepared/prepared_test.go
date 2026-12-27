package prepared

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Each caller gets the filled directory, modes included, as its own: a change
// to one copy reaches no other, and the second caller does not fill it again.
func TestDirGivesEachCallerItsOwnCopy(t *testing.T) {
	fills := 0
	fill := func(at string) error {
		fills++
		sub := filepath.Join(at, "sub")
		return errors.Join(os.MkdirAll(sub, 0o700), os.Chmod(sub, 0o750),
			os.WriteFile(filepath.Join(sub, "f"), []byte("made"), 0o400))
	}
	name := t.TempDir()
	for range 2 {
		dir := filepath.Join(t.TempDir(), "parent", "copy")
		Dir(t, name, dir, fill)
		p := filepath.Join(dir, "sub", "f")
		b, err := os.ReadFile(p)
		if err != nil || string(b) != "made" {
			t.Fatalf("the copy holds %q, %v", b, err)
		}
		for path, want := range map[string]fs.FileMode{dir: 0o700, filepath.Dir(p): 0o750, p: 0o400} {
			fi, err := os.Stat(path)
			if err != nil {
				t.Fatal(err)
			}
			if fi.Mode().Perm() != want {
				t.Errorf("%s is %o, want %o", path, fi.Mode().Perm(), want)
			}
		}
		// Written in place, so a copy sharing the file with another would show it.
		if err := errors.Join(os.Chmod(p, 0o600), os.WriteFile(p, []byte("changed"), 0o600)); err != nil {
			t.Fatal(err)
		}
	}
	if fills != 1 {
		t.Errorf("filled %d times, want once", fills)
	}
}

func TestEachNameHasItsOwnTree(t *testing.T) {
	name := t.TempDir()
	for _, want := range []string{"a", "b"} {
		dir := filepath.Join(t.TempDir(), "copy")
		Dir(t, name+want, dir, func(at string) error {
			return errors.Join(os.Mkdir(at, 0o700), os.WriteFile(filepath.Join(at, "f"), []byte(want), 0o600))
		})
		if b, err := os.ReadFile(filepath.Join(dir, "f")); err != nil || string(b) != want {
			t.Errorf("the copy named %s holds %q, %v", want, b, err)
		}
	}
}

func TestAnOpenDatabaseIsRefused(t *testing.T) {
	_, err := treeOf(t.Name(), t.TempDir(), func(at string) error {
		return os.WriteFile(filepath.Join(at, "core.db-wal"), []byte("pending"), 0o600)
	})
	if err == nil || !strings.Contains(err.Error(), "still open") {
		t.Errorf("a write-ahead log left behind gave %v", err)
	}
}

// A fill that fails is not kept: the next caller fills again.
func TestAFailedFillIsNotKept(t *testing.T) {
	failed := errors.New("no")
	name := t.TempDir()
	at := filepath.Join(name, "at")
	if _, err := treeOf(name, at, func(string) error { return failed }); !errors.Is(err, failed) {
		t.Fatalf("a failed fill gave %v", err)
	}
	tree, err := treeOf(name, at, func(at string) error { return os.Mkdir(at, 0o700) })
	if err != nil || len(tree) != 1 {
		t.Errorf("the next fill gave %v, %v", tree, err)
	}
}
