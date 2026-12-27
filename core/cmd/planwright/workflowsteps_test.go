package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

const (
	logicStep  = "      - name: old\n        run: |\n          if true; then echo; fi\n"
	scriptStep = "      - run: scripts/new.sh\n"
)

func workflowFile(steps ...string) string {
	return "name: ci\n\"on\": [pull_request]\njobs:\n  lint:\n    runs-on: ubuntu-latest\n    steps:\n" + strings.Join(steps, "")
}

// change is a repository whose first commit holds ci.yml with an untouched
// logic step; it returns the repository and that commit.
func change(t *testing.T) (dir, base string) {
	t.Helper()
	dir = t.TempDir()
	newRepo(t, dir)
	write(t, dir, ".github/workflows/ci.yml", workflowFile(logicStep))
	gitT(t, dir, "add", ".")
	gitT(t, dir, "commit", "-q", "--no-verify", "-m", "base")
	return dir, strings.TrimSpace(gitT(t, dir, "rev-parse", "HEAD"))
}

// newRepo makes a git repository at dir. Its own config keeps git's automatic
// maintenance off, which can outlive the command that started it and change the
// directory while a test copies or removes it.
func newRepo(t *testing.T, dir string, args ...string) {
	t.Helper()
	gitT(t, filepath.Dir(dir), append(append([]string{"init", "-q"}, args...), dir)...)
	gitT(t, dir, "config", "maintenance.auto", "false")
}

func gitT(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.CommandContext(t.Context(), "git", append([]string{"-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"}, args...)...)
	cmd.Env = append(os.Environ(), "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL="+filepath.Join(dir, ".no-global-config"))
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %v: %v\n%s", args, err, out)
	}
	return string(out)
}

func write(t *testing.T, dir, rel, body string) {
	t.Helper()
	p := filepath.Join(dir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
}

func steps(t *testing.T, dir, base string) (rc int, out, errw string) {
	t.Helper()
	var o, e bytes.Buffer
	rc = run(t.Context(), []string{"workflow-steps", "--root", dir, "--base", base}, fixed, &o, &e)
	return rc, o.String(), e.String()
}

// REQ-A1.9: a change adding a step that calls a script passes over an
// untouched step holding logic, committed or not.
func TestWorkflowStepsJudgesOnlyTheChange(t *testing.T) {
	t.Parallel()
	dir, base := change(t)
	write(t, dir, ".github/workflows/ci.yml", workflowFile(logicStep, scriptStep))
	if rc, out, errw := steps(t, dir, base); rc != exitOK || !strings.Contains(out, "findings\t0") {
		t.Errorf("an added script step: exit %d\n%s%s", rc, out, errw)
	}
	gitT(t, dir, "commit", "-q", "--no-verify", "-am", "add")
	if rc, out, errw := steps(t, dir, base); rc != exitOK {
		t.Errorf("committed: exit %d\n%s%s", rc, out, errw)
	}
}

// REQ-A1.9: an edited step holding logic fails, named by file and line, as
// does a new workflow's step calling something other than a script.
func TestWorkflowStepsFailsATouchedStep(t *testing.T) {
	t.Parallel()
	dir, base := change(t)
	write(t, dir, ".github/workflows/ci.yml", workflowFile(strings.Replace(logicStep, "old", "renamed", 1)))
	rc, out, _ := steps(t, dir, base)
	if rc != exitFailed || !strings.Contains(out, "finding\t.github/workflows/ci.yml:7\tholds an if") {
		t.Errorf("an edited logic step: exit %d\n%s", rc, out)
	}
	write(t, dir, ".github/workflows/ci.yml", workflowFile(logicStep))
	write(t, dir, ".github/workflows/new.yaml", workflowFile("      - run: mise run check\n"))
	rc, out, _ = steps(t, dir, base)
	if rc != exitFailed || !strings.Contains(out, "finding\t.github/workflows/new.yaml:7\tcalls \"mise\"") {
		t.Errorf("a new workflow: exit %d\n%s", rc, out)
	}
}

// REQ-A1.9: a composite action's steps are CI steps, judged as a workflow's
// are; an action the change leaves alone is not read.
func TestWorkflowStepsJudgesCompositeActions(t *testing.T) {
	t.Parallel()
	dir, base := change(t)
	action := "name: x\nruns:\n  using: composite\n  steps:\n    - shell: bash\n      run: |\n        if true; then echo; fi\n"
	write(t, dir, ".github/actions/x/action.yml", action)
	rc, out, _ := steps(t, dir, base)
	if rc != exitFailed || !strings.Contains(out, "finding\t.github/actions/x/action.yml:5\tholds an if") {
		t.Errorf("a new action: exit %d\n%s", rc, out)
	}
	gitT(t, dir, "add", ".")
	gitT(t, dir, "commit", "-q", "--no-verify", "-m", "action")
	if rc, out, errw := steps(t, dir, strings.TrimSpace(gitT(t, dir, "rev-parse", "HEAD"))); rc != exitOK {
		t.Errorf("an untouched action: exit %d\n%s%s", rc, out, errw)
	}
}

// A CI file the check cannot judge by its name or kind fails rather than
// being skipped, and a name is never printed raw.
func TestWorkflowStepsRefusesNamesItCannotJudge(t *testing.T) {
	t.Parallel()
	dir, base := change(t)
	write(t, dir, ".github/workflows/x\n::error::spoof\n.yml", workflowFile(scriptStep))
	rc, out, _ := steps(t, dir, base)
	if rc != exitFailed || strings.Contains(out, "\n::error") || !strings.Contains(out, "unread\t\".github/workflows/x\\n::error::spoof\\n.yml\"") {
		t.Errorf("a name with a newline: exit %d\n%s", rc, out)
	}
	dir, base = change(t)
	write(t, dir, ".github/workflows/upper.YML", workflowFile(strings.Replace(logicStep, "old", "renamed", 1)))
	if rc, out, _ := steps(t, dir, base); rc != exitFailed || !strings.Contains(out, "finding\t.github/workflows/upper.YML:7") {
		t.Errorf("an upper-case extension: exit %d\n%s", rc, out)
	}
	for _, rel := range []string{".github/workflows/upper.YAML", ".github/actions/x/ACTION.YML", ".github/actions/y/action.yaml"} {
		dir, base = change(t)
		write(t, dir, rel, workflowFile(strings.Replace(logicStep, "old", "renamed", 1)))
		if rc, out, _ := steps(t, dir, base); rc != exitFailed || !strings.Contains(out, "finding\t"+rel+":7") {
			t.Errorf("%s: exit %d\n%s", rel, rc, out)
		}
	}
	dir, base = change(t)
	if err := os.Symlink("ci.yml", filepath.Join(dir, ".github", "workflows", "linked.yml")); err != nil {
		t.Fatal(err)
	}
	if rc, out, _ := steps(t, dir, base); rc != exitFailed || !strings.Contains(out, "unread\t.github/workflows/linked.yml\tnot a regular file") {
		t.Errorf("a symlinked workflow: exit %d\n%s", rc, out)
	}
}

// A symlinked directory where composite actions live is not walked past
// silently, and a CI file the check cannot judge but the change leaves as it
// was is not counted against it.
func TestWorkflowStepsSymlinks(t *testing.T) {
	t.Parallel()
	for name, link := range map[string]string{"the actions directory": ".github/actions", "an action's directory": ".github/actions/x"} {
		dir, base := change(t)
		write(t, dir, "elsewhere/action.yml", "name: x\nruns:\n  using: composite\n  steps:\n    - shell: bash\n      run: if true; then echo; fi\n")
		if err := os.MkdirAll(filepath.Dir(filepath.Join(dir, link)), 0o755); err != nil {
			t.Fatal(err)
		}
		target, _ := filepath.Rel(filepath.Dir(filepath.Join(dir, link)), filepath.Join(dir, "elsewhere"))
		if err := os.Symlink(target, filepath.Join(dir, link)); err != nil {
			t.Fatal(err)
		}
		if rc, out, _ := steps(t, dir, base); rc != exitFailed || !strings.Contains(out, "unread\t"+link+"\t") {
			t.Errorf("%s symlinked: exit %d\n%s", name, rc, out)
		}
		gitT(t, dir, "add", ".")
		gitT(t, dir, "commit", "-q", "--no-verify", "-m", "link")
		if rc, out, _ := steps(t, dir, strings.TrimSpace(gitT(t, dir, "rev-parse", "HEAD"))); rc != exitOK || !strings.Contains(out, "changed\t0") {
			t.Errorf("%s symlinked, unchanged: exit %d\n%s", name, rc, out)
		}
	}
	dir, _ := change(t)
	if err := os.Symlink("ci.yml", filepath.Join(dir, ".github", "workflows", "linked.yml")); err != nil {
		t.Fatal(err)
	}
	gitT(t, dir, "add", ".")
	gitT(t, dir, "commit", "-q", "--no-verify", "-m", "link")
	if rc, out, _ := steps(t, dir, strings.TrimSpace(gitT(t, dir, "rev-parse", "HEAD"))); rc != exitOK || !strings.Contains(out, "changed\t0") {
		t.Errorf("an unchanged symlinked workflow: exit %d\n%s", rc, out)
	}
}

// A base copy the check cannot read is said, since every step of the file is
// then judged; a file the check cannot read gets its own hint.
func TestWorkflowStepsSaysWhatItCouldNotRead(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	newRepo(t, dir)
	write(t, dir, ".github/workflows/ci.yml", "\t"+workflowFile(logicStep))
	gitT(t, dir, "add", ".")
	gitT(t, dir, "commit", "-q", "--no-verify", "-m", "base")
	base := strings.TrimSpace(gitT(t, dir, "rev-parse", "HEAD"))
	write(t, dir, ".github/workflows/ci.yml", workflowFile(logicStep))
	rc, out, _ := steps(t, dir, base)
	if rc != exitFailed || !strings.Contains(out, "note\t.github/workflows/ci.yml\tthe base copy is unreadable") {
		t.Errorf("an unreadable base: exit %d\n%s", rc, out)
	}
	write(t, dir, ".github/workflows/ci.yml", "\t- run: scripts/a.sh\n")
	if rc, _, errw := steps(t, dir, base); rc != exitFailed || !strings.Contains(errw, "cannot read") || strings.Contains(errw, "move the step's logic") {
		t.Errorf("an unreadable file: exit %d\n%s", rc, errw)
	}
}

// A root below the repository's top judges the repository's workflows, not
// an empty directory's.
func TestWorkflowStepsReadsFromTheTop(t *testing.T) {
	t.Parallel()
	dir, base := change(t)
	write(t, dir, ".github/workflows/ci.yml", workflowFile(strings.Replace(logicStep, "old", "renamed", 1)))
	write(t, dir, "sub/keep", "")
	if rc, out, _ := steps(t, filepath.Join(dir, "sub"), base); rc != exitFailed || !strings.Contains(out, "finding\t.github/workflows/ci.yml:7") {
		t.Errorf("a root below the top: exit %d\n%s", rc, out)
	}
	// The top's path is read exactly: a space ending it is part of it.
	spaced := filepath.Join(t.TempDir(), "repo ")
	if err := os.Rename(dir, spaced); err != nil {
		t.Fatal(err)
	}
	if rc, out, errw := steps(t, spaced, base); rc != exitFailed || !strings.Contains(out, "finding\t.github/workflows/ci.yml:7") {
		t.Errorf("a top ending in a space: exit %d\n%s%s", rc, out, errw)
	}
}

// A changed workflow the check cannot read fails it; a base that does not
// resolve, or reads as an option, refuses.
func TestWorkflowStepsFailsClosed(t *testing.T) {
	t.Parallel()
	dir, base := change(t)
	write(t, dir, ".github/workflows/ci.yml", workflowFile("\t- run: scripts/a.sh\n"))
	if rc, out, _ := steps(t, dir, base); rc != exitFailed || !strings.Contains(out, "unread\t.github/workflows/ci.yml\t") {
		t.Errorf("an unreadable workflow: exit %d\n%s", rc, out)
	}
	for _, bad := range []string{"no-such-branch", "--output=x"} {
		if rc, _, errw := steps(t, dir, bad); rc != exitUsage || errw == "" {
			t.Errorf("base %q: exit %d", bad, rc)
		}
	}
	if rc, _, _ := steps(t, t.TempDir(), "HEAD"); rc != exitUsage {
		t.Errorf("outside a repository: exit %d", rc)
	}
}

// git reads the repository under the root, whatever an inherited GIT_DIR
// names, as when the check runs from a git hook.
func TestWorkflowStepsIgnoresAnInheritedGitDir(t *testing.T) {
	dir, base := change(t)
	write(t, dir, ".github/workflows/ci.yml", workflowFile(strings.Replace(logicStep, "old", "renamed", 1)))
	other := t.TempDir()
	newRepo(t, other)
	write(t, other, "other", "")
	gitT(t, other, "add", ".")
	gitT(t, other, "commit", "-q", "--no-verify", "-m", "other")
	t.Setenv("GIT_DIR", filepath.Join(other, ".git"))
	if rc, out, errw := steps(t, dir, base); rc != exitFailed || !strings.Contains(out, "finding\t.github/workflows/ci.yml:7") {
		t.Errorf("an inherited GIT_DIR: exit %d\n%s%s", rc, out, errw)
	}
}
