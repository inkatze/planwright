package recorder

import (
	"path/filepath"
	"slices"
	"testing"
)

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
	env := c.gitEnv()
	for _, want := range []string{"HOME=/h", "GIT_ALLOW_PROTOCOL=none", "GIT_NO_REPLACE_OBJECTS=1", "GIT_CONFIG_KEY_0=core.fsmonitor"} {
		if !slices.Contains(env, want) {
			t.Errorf("the core's git environment lacks %s: %v", want, env)
		}
	}
	if slices.Contains(env, "GIT_CONFIG_KEY_0=safe.directory") {
		t.Errorf("the caller's git settings reached the core's git: %v", env)
	}
}
