package main

import (
	"bytes"
	"errors"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"unicode"

	"github.com/inkatze/planwright/core/internal/wfstep"
)

const (
	workflowDir = ".github/workflows"
	actionDir   = ".github/actions"
)

// ciFile is a CI file by its slash path from the root, with why it cannot be
// judged when it cannot.
type ciFile struct {
	rel, unjudged string
}

// ciFiles lists the workflow files directly in workflowDir and the composite
// action files anywhere under actionDir. Names match in any case, so a file
// GitHub might run is never skipped for its spelling.
func ciFiles(root string) ([]ciFile, error) {
	var out []ciFile
	add := func(rel string, d fs.DirEntry) {
		f := ciFile{rel: rel}
		switch {
		case strings.IndexFunc(rel, unicode.IsControl) >= 0:
			f.unjudged = "a name holding a control character"
		case !d.Type().IsRegular():
			f.unjudged = "not a regular file"
		}
		out = append(out, f)
	}
	entries, err := os.ReadDir(filepath.Join(root, filepath.FromSlash(workflowDir)))
	if err != nil && !os.IsNotExist(err) {
		return nil, err
	}
	for _, e := range entries {
		ext := filepath.Ext(e.Name())
		if !e.IsDir() && (strings.EqualFold(ext, ".yml") || strings.EqualFold(ext, ".yaml")) {
			add(workflowDir+"/"+e.Name(), e)
		}
	}
	actions := filepath.Join(root, filepath.FromSlash(actionDir))
	// A symlink is not followed, here or below, so it is not judged.
	if fi, err := os.Lstat(actions); err == nil && fi.Mode()&fs.ModeSymlink != 0 {
		add(actionDir, fs.FileInfoToDirEntry(fi))
		return out, nil
	}
	err = filepath.WalkDir(actions, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			if p == actions && os.IsNotExist(err) {
				return filepath.SkipDir
			}
			return err
		}
		if name := d.Name(); !d.IsDir() && (strings.EqualFold(name, "action.yml") || strings.EqualFold(name, "action.yaml") || d.Type()&fs.ModeSymlink != 0) {
			rel, err := filepath.Rel(root, p)
			if err != nil {
				return err
			}
			add(filepath.ToSlash(rel), d)
		}
		return nil
	})
	return out, err
}

// workflowStepsCmd judges the CI steps, in workflows and composite actions,
// the change from the base's merge base to the working tree touched, by
// wfstep's rule. Untouched steps and unchanged files are not judged.
func workflowStepsCmd(args []string, out, errw io.Writer) int {
	const usage = "usage: planwright workflow-steps [--root <dir>] [--base <rev>]"
	fs := flag.NewFlagSet("workflow-steps", flag.ContinueOnError)
	fs.SetOutput(errw)
	root := fs.String("root", ".", "a directory in the repository")
	base := fs.String("base", "origin/main", "the revision the change is judged against")
	if fs.Parse(args) != nil || fs.NArg() > 0 || *root == "" || *base == "" || strings.HasPrefix(*base, "-") {
		fmt.Fprintln(errw, usage)
		return exitUsage
	}
	fail := func(rc int, err error) int {
		fmt.Fprintln(errw, "planwright: workflow-steps:", err)
		return rc
	}
	// Paths are read from the repository's top, wherever under it root is.
	top, err := git(*root, "rev-parse", "--show-toplevel")
	if err != nil {
		return fail(exitUsage, err)
	}
	*root = string(bytes.TrimSuffix(top, []byte("\n")))
	mb, err := git(*root, "merge-base", "--end-of-options", *base, "HEAD")
	if err != nil {
		return fail(exitUsage, fmt.Errorf("no merge base with %s; fetch it or pass --base: %w", *base, err))
	}
	mb = bytes.TrimSpace(mb)
	listed, err := git(*root, "ls-tree", "-r", "--name-only", "-z", string(mb), "--", workflowDir, actionDir)
	if err != nil {
		return fail(exitFailed, err)
	}
	inBase := map[string]bool{}
	for _, p := range strings.Split(string(listed), "\x00") {
		inBase[p] = p != ""
	}
	cis, err := ciFiles(*root)
	if err != nil {
		return fail(exitFailed, err)
	}
	files, findings, unread := 0, 0, 0
	for _, ci := range cis {
		rel := ci.rel
		if ci.unjudged != "" && inBase[rel] {
			same, err := unchanged(*root, string(mb), rel)
			if err != nil {
				return fail(exitFailed, err)
			}
			if same {
				continue
			}
		}
		if ci.unjudged != "" {
			files++
			unread++
			if strings.IndexFunc(rel, unicode.IsControl) >= 0 {
				rel = strconv.Quote(rel)
			}
			fmt.Fprintf(out, "unread\t%s\t%s\n", rel, ci.unjudged)
			continue
		}
		head, err := os.ReadFile(filepath.Join(*root, filepath.FromSlash(rel)))
		if err != nil {
			return fail(exitFailed, err)
		}
		var before []byte
		if inBase[rel] {
			if before, err = git(*root, "cat-file", "blob", string(mb)+":"+rel); err != nil {
				return fail(exitFailed, err)
			}
		}
		if before != nil && bytes.Equal(head, before) {
			continue
		}
		files++
		got, err := wfstep.Check(head, before)
		if err != nil {
			unread++
			fmt.Fprintf(out, "unread\t%s\t%v\n", rel, err)
			continue
		}
		if before != nil {
			if _, err := wfstep.Steps(before); err != nil {
				fmt.Fprintf(out, "note\t%s\tthe base copy is unreadable (%v), so every step is judged\n", rel, err)
			}
		}
		for _, f := range got {
			findings++
			fmt.Fprintf(out, "finding\t%s:%d\t%s\n", rel, f.Line, f.What)
		}
	}
	fmt.Fprintf(out, "workflow-steps\tbase\t%s\tchanged\t%d\tfindings\t%d\tunread\t%d\n", mb, files, findings, unread)
	if findings > 0 {
		fmt.Fprintln(errw, "planwright: workflow-steps: every command a touched step's run block runs must be a script under scripts/, with no shell logic around it; move the step's logic into a script")
	}
	if unread > 0 {
		fmt.Fprintln(errw, "planwright: workflow-steps: the check cannot read a changed CI file; write it in the block-style YAML the unread line names, as a regular file")
	}
	if findings > 0 || unread > 0 {
		return exitFailed
	}
	return exitOK
}

// repoVars point git at another repository than the one under -C; none may
// reach these calls from the environment.
var repoVars = map[string]bool{
	"GIT_DIR": true, "GIT_WORK_TREE": true, "GIT_INDEX_FILE": true, "GIT_OBJECT_DIRECTORY": true,
	"GIT_ALTERNATE_OBJECT_DIRECTORIES": true, "GIT_COMMON_DIR": true, "GIT_NAMESPACE": true, "GIT_PREFIX": true,
	"GIT_CONFIG_PARAMETERS": true, "GIT_CONFIG_COUNT": true,
}

func git(root string, args ...string) ([]byte, error) {
	cmd := exec.Command("git", append([]string{"-C", root}, args...)...)
	for _, kv := range os.Environ() {
		if k, _, _ := strings.Cut(kv, "="); !repoVars[k] {
			cmd.Env = append(cmd.Env, kv)
		}
	}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	b, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("git %s: %w: %s", args[0], err, strings.TrimSpace(stderr.String()))
	}
	return b, nil
}

// unchanged reports whether the working tree holds rel as the merge base
// does, its kind included.
func unchanged(root, mb, rel string) (bool, error) {
	_, err := git(root, "--literal-pathspecs", "diff", "--quiet", "--no-ext-diff", "--no-textconv", mb, "--", rel)
	var exit *exec.ExitError
	if errors.As(err, &exit) && exit.ExitCode() == 1 {
		return false, nil
	}
	return err == nil, err
}
