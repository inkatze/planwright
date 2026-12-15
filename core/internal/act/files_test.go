package act

import (
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

// A body, notes or comments file is read only from under the roots the
// session works in, as a regular file no larger than the cap: a key or a
// forge token elsewhere on the host is never posted to the forge.
func TestTheFileReaderReadsOnlyUnderItsRoots(t *testing.T) {
	root, outside := t.TempDir(), t.TempDir()
	write := func(dir, name, body string) string {
		p := filepath.Join(dir, name)
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		return p
	}
	body := write(root, "body.md", "the body")
	secret := write(outside, "id_ed25519", "a key")
	if err := os.Symlink(secret, filepath.Join(root, "link")); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(root, "dir"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(root, "outlink")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("body.md", filepath.Join(root, "inlink")); err != nil {
		t.Fatal(err)
	}
	big := write(root, "big", strings.Repeat("x", MaxFileBytes+1))
	read := ReadUnder([]string{root})

	got, err := read(body)
	if err != nil || string(got) != "the body" {
		t.Fatalf("a file under the root: %q, %v", got, err)
	}
	t.Chdir(root)
	if got, err := read("body.md"); err != nil || string(got) != "the body" {
		t.Errorf("a relative path under the root: %q, %v", got, err)
	}
	if err := os.Mkdir(filepath.Join(root, "sub"), 0o700); err != nil {
		t.Fatal(err)
	}
	nested := write(filepath.Join(root, "sub"), "body.md", "the nested body")
	if got, err := read(nested); err != nil || string(got) != "the nested body" {
		t.Errorf("a file in a directory under the root: %q, %v", got, err)
	}
	for name, p := range map[string]string{
		"a file outside the roots":          secret,
		"a symlink out of the root":         filepath.Join(root, "link"),
		"a path through a linked directory": filepath.Join(root, "outlink", "id_ed25519"),
		"a dot-dot path out of the root":    filepath.Join(root, "..", filepath.Base(outside), "id_ed25519"),
		"a directory":                       filepath.Join(root, "dir"),
		"a file over the cap":               big,
		"a missing file":                    filepath.Join(root, "absent"),
	} {
		if got, err := read(p); err == nil {
			t.Errorf("%s was read (%d bytes)", name, len(got))
		}
	}
	// Linux refuses a last-component link at the open on its own; the root on
	// other systems follows one that stays inside it, so the reader's own
	// refusal is what is held to here.
	if got, err := read(filepath.Join(root, "inlink")); err == nil || !strings.Contains(err.Error(), "is a link") {
		t.Errorf("a symlink inside the root: %q, %v", got, err)
	}
	// A hard link names the outside file's own inode, and a FIFO would block
	// the read until a writer came.
	if err := os.Link(secret, filepath.Join(root, "hard")); err != nil {
		t.Fatal(err)
	}
	if got, err := read(filepath.Join(root, "hard")); err == nil {
		t.Errorf("a hard link to a file outside was read (%d bytes)", len(got))
	}
	if err := syscall.Mkfifo(filepath.Join(root, "fifo"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := read(filepath.Join(root, "fifo")); err == nil {
		t.Error("a FIFO was read")
	}
	if _, err := ReadUnder(nil)(body); err == nil {
		t.Error("a reader with no roots read a file")
	}
}

// The reader holds each root as it was when the reader was made: a
// directory swapped in at the root's path afterwards is not read, and the
// held one still is.
func TestTheFileReaderHoldsItsRoot(t *testing.T) {
	parent := t.TempDir()
	root := filepath.Join(parent, "root")
	if err := os.Mkdir(root, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "body.md"), []byte("the body"), 0o600); err != nil {
		t.Fatal(err)
	}
	read := ReadUnder([]string{root})
	if err := os.Rename(root, filepath.Join(parent, "was")); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(root, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "body.md"), []byte("swapped in"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got, err := read(filepath.Join(root, "body.md")); err != nil || string(got) != "the body" {
		t.Errorf("the reader read %q, %v, not the body under the root it holds", got, err)
	}
}
