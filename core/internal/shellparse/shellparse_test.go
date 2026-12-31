package shellparse

import (
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Text is parsed up to a parsing limit and refused past it.
func TestTextPastTheLimitIsNotParsed(t *testing.T) {
	for _, text := range []string{
		"echo $((1 - 2))",
		"echo '$((1 - 2'",
		"let a=1+2-3",
		"a && b; c | d",
		"if a; then b; fi; while c; do d; done; time e",
		"i\\\nf a; then b; fi; echo c-d-e",
		"echo $(a) $(b) $(c)",
		"echo a # b\n# c\n# d",
	} {
		if _, err := parse(text, 3); err != nil {
			t.Errorf("%q within the limit: %v", text, err)
		}
		if f, err := parse(text, 2); !errors.Is(err, ErrLimit) || f != nil {
			t.Errorf("%q past the limit came back parsed: %v", text, err)
		}
	}
}

// Each kind of text the parsing limit counts is counted.
func TestTheLimitCountsEachOfItsKinds(t *testing.T) {
	is := func(text string, want int) {
		t.Helper()
		if n := count(text, 9); n != want {
			t.Errorf("%q counts %d, want %d", text, n, want)
		}
	}
	for _, mark := range []string{"(", "{", "[", "`", "&", "|", "#", "\x00"} {
		is("a"+mark+"b", 1)
	}
	for _, op := range []string{"!", "~", "+", "-", "*", "%", "/", "^", "<", ">", ",", "?", ":", "="} {
		is("a"+op+"b", 0)
		is("(a"+op+"b", 2)
	}
	for _, word := range []string{"if", "elif", "else", "while", "until", "for", "select", "case", "time", "coproc", "function"} {
		is("a "+word+" b", 1)
		is("a"+word+"b", 0)
	}
	for _, open := range []string{"(", "{", "[", "\x00", "\\\n", "\\\r\n"} {
		is(open+"a-b", 2)
	}
	is("let a-b", 1)
}

// An ordinary flat script is within the parsing limit.
func TestAFlatScriptIsWithinTheLimit(t *testing.T) {
	if _, err := parse(strings.Repeat("cp -r a/b c/d > /tmp/x\n", 100), 0); err != nil {
		t.Error(err)
	}
}

// Text within the limit that is no shell is the parser's own error.
func TestTextThatDoesNotParseIsNoLimit(t *testing.T) {
	if _, err := Parse("echo ("); err == nil || errors.Is(err, ErrLimit) {
		t.Errorf("got %v, want the parser's own error", err)
	}
}

// Every parse in the core goes through this package, so none runs without the
// limit.
func TestNothingElseBuildsAShellParser(t *testing.T) {
	core := filepath.Join("..", "..")
	read := 0
	err := filepath.WalkDir(core, func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !strings.HasSuffix(path, ".go") || strings.HasSuffix(path, "_test.go") {
			return err
		}
		b, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		read++
		if filepath.Base(filepath.Dir(path)) != "shellparse" && strings.Contains(string(b), "syntax.NewParser(") {
			t.Errorf("%s builds its own shell parser", path)
		}
		return nil
	})
	if err != nil || read < 2 {
		t.Errorf("read %d files: %v", read, err)
	}
}
