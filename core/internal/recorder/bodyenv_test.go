package recorder

import (
	"errors"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// The body the core hands a call over to for good gets the same environment
// as one it runs and reads back.
func TestTheReplacedBodyGetsTheScrubbedEnvironment(t *testing.T) {
	t.Parallel()
	f := build(t, repoRoot(t))
	f.rec.Env = append(slices.Clone(f.env), "GIT_DIR=/elsewhere/.git", "GIT_WORK_TREE=/elsewhere")
	var got []string
	f.rec.Replace = func(_ string, _, env []string) error {
		got = env
		return errors.New("stopped here")
	}
	f.run(StepRecord, "list")
	if got == nil || slices.ContainsFunc(got, func(e string) bool { return strings.HasPrefix(e, "GIT_DIR=") || strings.HasPrefix(e, "GIT_WORK_TREE=") }) {
		t.Errorf("the replaced body's environment: %v", got)
	}
}

// The retained body writes where the core judges: whatever repository the
// caller's GIT_* variables point at, the record is the located worktree's.
// The core's own git carries its hardening, never the caller's settings.
func TestTheBodyWritesWhereTheCoreJudges(t *testing.T) {
	t.Parallel()
	f, run := live(t)
	other := build(t, repoRoot(t))
	f.resolve(run, "pre-ci", command("lint"))
	f.must(StepRecord, "begin", "--run", run, "--point", "pre-ci", "--step", "lint")
	f.rec.Env = append(slices.Clone(f.env), "GIT_DIR="+filepath.Join(other.wt, ".git"), "GIT_WORK_TREE="+other.wt)
	path := f.must(StepRecord, write(run, "pre-ci", "lint", "passed")...)
	if filepath.Dir(path) != f.runDir(run) {
		t.Errorf("the body wrote %s, outside the located worktree's run", path)
	}
	sr, err := f.st.StepRun(t.Context(), f.wt, run)
	if err != nil || len(sr.Records) != 1 {
		t.Fatalf("the store's records: %+v, %v", sr, err)
	}
	c := &call{Recorder: &Recorder{Env: []string{"GIT_CONFIG_COUNT=1", "GIT_CONFIG_KEY_0=safe.directory", "GIT_CONFIG_VALUE_0=*", "HOME=/h"}}}
	want := []string{
		"HOME=/h",
		"GIT_NO_REPLACE_OBJECTS=1", "GIT_NO_LAZY_FETCH=1", "GIT_ALLOW_PROTOCOL=none",
		"GIT_CONFIG_COUNT=3",
		"GIT_CONFIG_KEY_0=core.fsmonitor", "GIT_CONFIG_VALUE_0=false",
		"GIT_CONFIG_KEY_1=core.hooksPath", "GIT_CONFIG_VALUE_1=/dev/null",
		"GIT_CONFIG_KEY_2=protocol.allow", "GIT_CONFIG_VALUE_2=never",
	}
	if env := c.gitEnv(); !slices.Equal(env, want) {
		t.Errorf("the core's git environment:\n got %v\nwant %v", env, want)
	}
}

// The body loses only what would point its git at another repository.
func TestTheBodyKeepsAllButTheGitLocation(t *testing.T) {
	t.Parallel()
	c := &call{Recorder: &Recorder{Env: []string{
		"GIT_DIR=/o/.git", "GIT_WORK_TREE=/o", "GIT_INDEX_FILE=/o/index", "GIT_COMMON_DIR=/o/.git",
		"GIT_OBJECT_DIRECTORY=/o/objects", "GIT_ALTERNATE_OBJECT_DIRECTORIES=/o/alt",
		"HOME=/h", "GIT_CONFIG_COUNT=1", "GIT_DIRECTORY_OF_NOTHING=x",
	}}}
	want := []string{"HOME=/h", "GIT_CONFIG_COUNT=1", "GIT_DIRECTORY_OF_NOTHING=x"}
	if env := c.bodyEnv(); !slices.Equal(env, want) {
		t.Errorf("the body's environment:\n got %v\nwant %v", env, want)
	}
}
