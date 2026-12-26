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
	"slices"
	"strconv"
	"strings"
	"unicode"

	"github.com/inkatze/planwright/core/internal/gitargs"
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
		case hasControl(rel):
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
	flags := flag.NewFlagSet("workflow-steps", flag.ContinueOnError)
	flags.SetOutput(errw)
	root := flags.String("root", ".", "a directory in the repository")
	base := flags.String("base", "origin/main", "the revision the change is judged against")
	if flags.Parse(args) != nil || flags.NArg() > 0 || *root == "" || *base == "" || strings.HasPrefix(*base, "-") {
		fmt.Fprintln(errw, usage)
		return exitUsage
	}
	fail := func(rc int, err error) int {
		fmt.Fprintln(errw, "planwright: workflow-steps:", err)
		return rc
	}
	top, mb, err := changeBase(*root, *base)
	if err != nil {
		return fail(exitUsage, err)
	}
	*root = top
	listed, err := git(*root, "ls-tree", "-r", "--name-only", "-z", mb, "--", workflowDir, actionDir)
	if err != nil {
		return fail(exitFailed, err)
	}
	inBase := map[string]bool{}
	for p := range strings.SplitSeq(string(listed), "\x00") {
		inBase[p] = p != ""
	}
	cis, err := ciFiles(*root)
	if err != nil {
		return fail(exitFailed, err)
	}
	j := judge{root: *root, mb: mb, inBase: inBase, out: out}
	for _, ci := range cis {
		if err := j.file(ci); err != nil {
			return fail(exitFailed, err)
		}
	}
	files, findings, unread := j.files, j.findings, j.unread
	fmt.Fprintf(out, "workflow-steps\tbase\t%s\tchanged\t%d\tfindings\t%d\tunread\t%d\n", mb, files, findings, unread)
	if findings > 0 {
		fmt.Fprintln(errw, "planwright: workflow-steps: every command a touched step's run block runs must be a script under scripts/, with no if, case, loop or other shell construct; move the step's logic into a script")
	}
	if unread > 0 {
		fmt.Fprintln(errw, "planwright: workflow-steps: the check cannot read a changed CI file; write it in the block-style YAML the unread line names, as a regular file")
	}
	if findings > 0 || unread > 0 {
		return exitFailed
	}
	return exitOK
}

// changeBase is the repository's top, wherever under it root is, and the
// commit the change since base starts from.
func changeBase(root, base string) (top, mb string, err error) {
	b, err := git(root, "rev-parse", "--show-toplevel")
	if err != nil {
		return "", "", err
	}
	top = string(bytes.TrimSuffix(b, []byte("\n")))
	b, err = git(top, "merge-base", "--end-of-options", base, "HEAD")
	if err != nil {
		return "", "", fmt.Errorf("no merge base with %s; fetch it or pass --base: %w", base, err)
	}
	return top, string(bytes.TrimSpace(b)), nil
}

// judge tallies the CI files a change touched and what judging them found.
type judge struct {
	root, mb                string
	inBase                  map[string]bool
	out                     io.Writer
	files, findings, unread int
}

func (j *judge) unreadAs(rel string, why any) {
	j.files++
	j.unread++
	fmt.Fprintf(j.out, "unread\t%s\t%v\n", rel, why)
}

// file judges one CI file against the merge base; an error is one the
// check could not get past, not a finding.
func (j *judge) file(ci ciFile) error {
	rel := ci.rel
	if ci.unjudged != "" {
		if j.inBase[rel] {
			if same, err := unchanged(j.root, j.mb, rel); err != nil || same {
				return err
			}
		}
		if hasControl(rel) {
			rel = strconv.Quote(rel)
		}
		j.unreadAs(rel, ci.unjudged)
		return nil
	}
	head, err := os.ReadFile(filepath.Join(j.root, filepath.FromSlash(rel)))
	if err != nil {
		return err
	}
	var before []byte
	if j.inBase[rel] {
		if before, err = git(j.root, "cat-file", "blob", j.mb+":"+rel); err != nil {
			return err
		}
		if bytes.Equal(head, before) {
			return nil
		}
	}
	got, err := wfstep.Check(head, before)
	if err != nil {
		j.unreadAs(rel, err)
		return nil
	}
	j.files++
	if before != nil {
		if _, err := wfstep.Steps(before); err != nil {
			fmt.Fprintf(j.out, "note\t%s\tthe base copy is unreadable (%v), so every step is judged\n", rel, err)
		}
	}
	for _, f := range got {
		j.findings++
		fmt.Fprintf(j.out, "finding\t%s:%d\t%s\n", rel, f.Line, f.What)
	}
	return nil
}

func hasControl(s string) bool { return strings.IndexFunc(s, unicode.IsControl) >= 0 }

// repoVars steer git away from the repository under -C, or inject config
// into it; none may reach these calls from the environment.
var repoVars = map[string]bool{
	"GIT_DIR": true, "GIT_WORK_TREE": true, "GIT_INDEX_FILE": true, "GIT_OBJECT_DIRECTORY": true,
	"GIT_ALTERNATE_OBJECT_DIRECTORIES": true, "GIT_COMMON_DIR": true, "GIT_NAMESPACE": true, "GIT_PREFIX": true,
	"GIT_CONFIG_PARAMETERS": true, "GIT_CONFIG_COUNT": true,
}

func withoutRepoVars() []string {
	return slices.DeleteFunc(os.Environ(), func(kv string) bool {
		k, _, _ := strings.Cut(kv, "=")
		return repoVars[k]
	})
}

func git(root string, args ...string) ([]byte, error) {
	//nolint:gosec,noctx // G204: git under the root the operator named, with this file's own arguments; a check run, never cancelled.
	cmd := exec.Command("git", gitargs.Hardened(append([]string{"-C", root}, args...)...)...)
	cmd.Env = withoutRepoVars()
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
