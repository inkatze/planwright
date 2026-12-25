package main

import (
	"bytes"
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/inkatze/planwright/core/internal/measured"
)

const defaultsFile = "config/defaults.yml"

// defaultsCheckCmd holds a change that alters a shipped cost default to a
// measurement cited in the same change, from the base's merge base to the
// working tree.
func defaultsCheckCmd(args []string, out, errw io.Writer) int {
	const usage = "usage: planwright defaults-check [--root <dir>] [--base <rev>]"
	flags := flag.NewFlagSet("defaults-check", flag.ContinueOnError)
	flags.SetOutput(errw)
	root := flags.String("root", ".", "a directory in the repository")
	base := flags.String("base", "origin/main", "the revision the change is judged against")
	if flags.Parse(args) != nil || flags.NArg() > 0 || *root == "" || *base == "" || strings.HasPrefix(*base, "-") {
		fmt.Fprintln(errw, usage)
		return exitUsage
	}
	fail := func(rc int, err error) int {
		fmt.Fprintln(errw, "planwright: defaults-check:", err)
		return rc
	}
	top, mb, err := changeBase(*root, *base)
	if err != nil {
		return fail(exitUsage, err)
	}
	before, after, err := defaultsCopies(top, mb)
	if err != nil {
		return fail(exitFailed, err)
	}
	changes, err := measured.Changes(before, after)
	if err != nil {
		return fail(exitFailed, fmt.Errorf("%s: %w", defaultsFile, err))
	}
	cited, old := measured.Citations(after), measured.Citations(before)
	uncited := 0
	for _, c := range changes {
		why := "no measurement is cited for it"
		for _, file := range cited[c.Key] {
			if why = notCited(top, mb, file, slices.Contains(old[c.Key], file)); why == "" {
				break
			}
		}
		if why != "" {
			uncited++
			fmt.Fprintf(out, "uncited\t%s\t%q\t%q\t%s\n", c.Key, c.Before, c.After, why)
		}
	}
	fmt.Fprintf(out, "defaults-check\tbase\t%s\tchanged\t%d\tuncited\t%d\n", mb, len(changes), uncited)
	if uncited > 0 {
		fmt.Fprintf(errw, "planwright: defaults-check: a shipped cost default changes only with its measurement: commit the measured cost and what was caught, and name that file in %s on a line \"# Measured <key>: <file>\"\n", defaultsFile)
		return exitFailed
	}
	return exitOK
}

// defaultsCopies reads the defaults file at the merge base and in the
// working tree. Where the base has none, there is no default to change, so
// both are the working tree's.
func defaultsCopies(top, mb string) (before, after []byte, err error) {
	listed, err := git(top, "ls-tree", "--name-only", "-z", mb, "--", defaultsFile)
	if err != nil {
		return nil, nil, err
	}
	if len(listed) > 0 {
		if before, err = git(top, "cat-file", "blob", mb+":"+defaultsFile); err != nil {
			return nil, nil, err
		}
	}
	after, err = readRegular(top, defaultsFile)
	if len(listed) == 0 {
		if errors.Is(err, fs.ErrNotExist) {
			err = nil
		}
		return after, after, err
	}
	return before, after, err
}

func readRegular(top, rel string) ([]byte, error) {
	p := filepath.Join(top, filepath.FromSlash(rel))
	fi, err := os.Lstat(p)
	if err != nil {
		return nil, err
	}
	if !fi.Mode().IsRegular() {
		return nil, fmt.Errorf("%s is not a regular file", rel)
	}
	return os.ReadFile(p) //nolint:gosec // a file of the repository being checked
}

// notCited says why a file does not stand as this change's measurement, or
// nothing when it does. One the base already cited for the key counts only
// where the change updates it.
func notCited(top, mb, file string, before bool) string {
	quoted := fmt.Sprintf("%q", file)
	if !filepath.IsLocal(filepath.FromSlash(file)) || file == defaultsFile {
		return quoted + " is not a measurement in this repository"
	}
	if tracked, err := git(top, "--literal-pathspecs", "ls-files", "-z", "--", file); err != nil || string(tracked) != file+"\x00" {
		return quoted + " is not a committed file"
	}
	if b, err := readRegular(top, file); err != nil || len(bytes.TrimSpace(b)) == 0 {
		return quoted + " is not a file that says anything"
	}
	if before {
		if same, err := unchanged(top, mb, file); err != nil || same {
			return quoted + " was already cited, and this change does not update it"
		}
	}
	return ""
}
