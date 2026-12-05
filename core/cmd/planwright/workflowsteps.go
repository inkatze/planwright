package main

import (
	"bytes"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/inkatze/planwright/core/internal/wfstep"
)

const workflowDir = ".github/workflows"

// workflowStepsCmd judges the workflow steps the change from the base's merge
// base to the working tree touched: each must call a script under scripts/
// and hold no if, case, for or while. Untouched steps and unchanged files
// are not judged.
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
	*root = string(bytes.TrimSpace(top))
	mb, err := git(*root, "merge-base", "--end-of-options", *base, "HEAD")
	if err != nil {
		return fail(exitUsage, fmt.Errorf("no merge base with %s; fetch it or pass --base: %w", *base, err))
	}
	mb = bytes.TrimSpace(mb)
	listed, err := git(*root, "ls-tree", "--name-only", "-z", string(mb), "--", workflowDir+"/")
	if err != nil {
		return fail(exitFailed, err)
	}
	inBase := map[string]bool{}
	for _, p := range strings.Split(string(listed), "\x00") {
		inBase[p] = p != ""
	}
	entries, err := os.ReadDir(filepath.Join(*root, filepath.FromSlash(workflowDir)))
	if err != nil && !os.IsNotExist(err) {
		return fail(exitFailed, err)
	}
	files, findings, unread := 0, 0, 0
	for _, e := range entries {
		ext := filepath.Ext(e.Name())
		if !e.Type().IsRegular() || ext != ".yml" && ext != ".yaml" {
			continue
		}
		rel := workflowDir + "/" + e.Name()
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
		for _, f := range got {
			findings++
			fmt.Fprintf(out, "finding\t%s:%d\t%s\n", rel, f.Line, f.What)
		}
	}
	fmt.Fprintf(out, "workflow-steps\tbase\t%s\tchanged\t%d\tfindings\t%d\tunread\t%d\n", mb, files, findings, unread)
	if findings > 0 || unread > 0 {
		fmt.Fprintln(errw, "planwright: workflow-steps: a touched workflow step must call a script under scripts/ and hold no if, case, for or while; move its logic into a script")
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
		return nil, fmt.Errorf("git %s: %v: %s", args[0], err, strings.TrimSpace(stderr.String()))
	}
	return b, nil
}
