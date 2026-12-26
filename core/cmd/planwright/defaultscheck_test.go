package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const tierKey = "allocation_model_step_polish"

// defaultsRepo is a repository whose first commit ships a tier, cites a
// measurement of it and holds that file; it returns the repository and that
// commit.
func defaultsRepo(t *testing.T) (dir, base string) {
	t.Helper()
	dir = t.TempDir()
	gitT(t, dir, "init", "-q")
	defaults(t, dir, "# Measured "+tierKey+": docs/old.md", "sonnet")
	write(t, dir, "docs/old.md", "figures\n")
	gitT(t, dir, "add", ".")
	gitT(t, dir, "commit", "-q", "--no-verify", "-m", "base")
	return dir, strings.TrimSpace(gitT(t, dir, "rev-parse", "HEAD"))
}

func defaults(t *testing.T, dir, comment, tier string) {
	t.Helper()
	write(t, dir, defaultsFile, comment+"\n"+tierKey+": "+tier+"\ncommit_on_draft: true\n")
}

func defaultsCheck(t *testing.T, dir, base string) (rc int, out, errw string) {
	t.Helper()
	var o, e bytes.Buffer
	rc = run(t.Context(), []string{"defaults-check", "--root", dir, "--base", base}, fixed, &o, &e)
	return rc, o.String(), e.String()
}

// REQ-G1.6: a shipped default changed with no measurement cited in the change
// fails, committed or not; one citing a committed file passes.
func TestDefaultsCheckHoldsAnUncitedChange(t *testing.T) {
	t.Parallel()
	const old = "# Measured " + tierKey + ": docs/old.md"
	for name, c := range map[string]struct {
		comment string
		edit    func(dir string)
		want    int
		why     string
	}{
		"no citation":             {comment: "# Cheaper.", want: exitFailed, why: "no measurement"},
		"the old citation":        {comment: old, want: exitFailed, why: "docs/old.md"},
		"another key's":           {comment: "# Measured fleet_model_drain: docs/new.md", want: exitFailed, why: "no measurement"},
		"a missing file":          {comment: "# Measured " + tierKey + ": docs/none.md", want: exitFailed, why: "docs/none.md"},
		"an uncommitted file":     {comment: "# Measured " + tierKey + ": docs/new.md", edit: func(dir string) { gitT(t, dir, "rm", "-q", "--cached", "docs/new.md") }, want: exitFailed, why: "docs/new.md"},
		"an empty file":           {comment: "# Measured " + tierKey + ": docs/new.md", edit: func(dir string) { write(t, dir, "docs/new.md", "\n") }, want: exitFailed, why: "docs/new.md"},
		"the defaults themselves": {comment: "# Measured " + tierKey + ": " + defaultsFile, want: exitFailed, why: defaultsFile},
		"a file outside":          {comment: "# Measured " + tierKey + ": ../x.md", want: exitFailed, why: "../x.md"},
		"a directory":             {comment: "# Measured " + tierKey + ": docs", want: exitFailed, why: "docs"},
		"a new citation":          {comment: "# Measured " + tierKey + ": docs/new.md", want: exitOK},
		"the old file, updated":   {comment: old, edit: func(dir string) { write(t, dir, "docs/old.md", "new figures\n") }, want: exitOK},
	} {
		t.Run(name, func(t *testing.T) {
			dir, base := defaultsRepo(t)
			defaults(t, dir, c.comment, "haiku")
			write(t, dir, "docs/new.md", "figures\n")
			gitT(t, dir, "add", ".")
			if c.edit != nil {
				c.edit(dir)
			}
			check := func(when string) {
				rc, out, errw := defaultsCheck(t, dir, base)
				if rc != c.want || !strings.Contains(out, "changed\t1") {
					t.Errorf("%s: exit %d, want %d\n%s%s", when, rc, c.want, out, errw)
				}
				if c.want != exitOK && (!strings.Contains(out, "uncited\t"+tierKey+"\t\"sonnet\"\t\"haiku\"") || !strings.Contains(out, c.why)) {
					t.Errorf("%s: the finding lacks the key, both values or %q\n%s", when, c.why, out)
				}
			}
			check("uncommitted")
			if name != "an uncommitted file" {
				gitT(t, dir, "commit", "-q", "--no-verify", "-am", "change")
				check("committed")
			}
		})
	}
}

// A change to no cost default passes; a repository that ships no defaults
// has none to judge.
func TestDefaultsCheckPassesOtherChanges(t *testing.T) {
	t.Parallel()
	dir, base := defaultsRepo(t)
	write(t, dir, defaultsFile, "# No citation.\n"+tierKey+": sonnet\ncommit_on_draft: false\n")
	if rc, out, errw := defaultsCheck(t, dir, base); rc != exitOK || !strings.Contains(out, "changed\t0") {
		t.Errorf("another setting: exit %d\n%s%s", rc, out, errw)
	}
	defaults(t, dir, "# A reworded comment.", "sonnet")
	if rc, out, errw := defaultsCheck(t, dir, base); rc != exitOK || !strings.Contains(out, "changed\t0") {
		t.Errorf("a comment beside a listed setting: exit %d\n%s%s", rc, out, errw)
	}
	dir, base = change(t)
	if rc, out, errw := defaultsCheck(t, dir, base); rc != exitOK {
		t.Errorf("no defaults file: exit %d\n%s%s", rc, out, errw)
	}
	defaults(t, dir, "# New.", "haiku")
	if rc, out, errw := defaultsCheck(t, dir, base); rc != exitOK {
		t.Errorf("a first defaults file: exit %d\n%s%s", rc, out, errw)
	}
}

// Defaults the check cannot read fail it, as does a base that does not
// resolve.
func TestDefaultsCheckFailsClosed(t *testing.T) {
	t.Parallel()
	dir, base := defaultsRepo(t)
	file := filepath.Join(dir, filepath.FromSlash(defaultsFile))
	write(t, dir, defaultsFile, tierKey+": sonnet\n"+tierKey+": haiku\n")
	if rc, _, errw := defaultsCheck(t, dir, base); rc != exitFailed || !strings.Contains(errw, tierKey) {
		t.Errorf("a key given twice: exit %d\n%s", rc, errw)
	}
	if err := os.Remove(file); err != nil {
		t.Fatal(err)
	}
	if rc, _, errw := defaultsCheck(t, dir, base); rc != exitFailed || errw == "" {
		t.Errorf("a removed file: exit %d", rc)
	}
	if err := os.Symlink("../docs/old.md", file); err != nil {
		t.Fatal(err)
	}
	if rc, _, errw := defaultsCheck(t, dir, base); rc != exitFailed || !strings.Contains(errw, "regular") {
		t.Errorf("a symlink: exit %d\n%s", rc, errw)
	}
	for _, bad := range []string{"no-such-branch", "--output=x"} {
		if rc, _, errw := defaultsCheck(t, dir, bad); rc != exitUsage || errw == "" {
			t.Errorf("base %q: exit %d", bad, rc)
		}
	}
}
