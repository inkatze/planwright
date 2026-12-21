package slicecode

import (
	"errors"
	"io/fs"
	"maps"
	"strings"
	"testing"
	"testing/fstest"
)

func files(pairs ...string) fstest.MapFS {
	m := fstest.MapFS{}
	for i := 0; i < len(pairs); i += 2 {
		m[pairs[i]] = &fstest.MapFile{Data: []byte(pairs[i+1])}
	}
	return m
}

// REQ-H1.11: the digest covers every file directly in the package, whatever
// its kind or platform, and leaves out the tests and what sits below.
func TestTheDigestCoversThePackagesOwnFiles(t *testing.T) {
	base := files("a.go", "one", "b.tsv", "two", "c_linux.go", "three")
	was := Digest(base)
	if !strings.HasPrefix(was, "sha256:") || len(was) != len("sha256:")+64 {
		t.Fatalf("the digest is %q", was)
	}
	with := func(pairs ...string) fstest.MapFS {
		m := maps.Clone(base)
		maps.Copy(m, files(pairs...))
		return m
	}
	fewer := maps.Clone(base)
	delete(fewer, "b.tsv")
	for name, changed := range map[string]fstest.MapFS{
		"a changed file":                   with("a.go", "one."),
		"a changed file of any kind":       with("b.tsv", "two."),
		"a changed file of any platform":   with("c_linux.go", "three."),
		"an added file":                    with("d.go", ""),
		"a removed file":                   fewer,
		"a renamed file":                   files("a.go", "one", "b2.tsv", "two", "c_linux.go", "three"),
		"bytes moved between two files":    files("a.go", "onetwo", "b.tsv", "", "c_linux.go", "three"),
		"one file spelling out the others": files("a.go", "one"+"b.tsv\x003\x00two"+"c_linux.go\x005\x00three"),
	} {
		if Digest(changed) == was {
			t.Errorf("%s left the digest as it was", name)
		}
	}
	for name, same := range map[string]fstest.MapFS{
		"a test file":              with("a_test.go", "x"),
		"a fixture":                with("testdata/case.txt", "x"),
		"a package in its own dir": with("inner/a.go", "x"),
	} {
		if Digest(same) != was {
			t.Errorf("%s changed the digest", name)
		}
	}
}

type unreadable struct{ fs.FS }

func (unreadable) Open(string) (fs.File, error) { return nil, errors.New("unreadable") }

func TestAnUnreadablePackageHasNoDigest(t *testing.T) {
	if got := Digest(unreadable{}); got != "" {
		t.Errorf("an unreadable package digests to %q", got)
	}
}
