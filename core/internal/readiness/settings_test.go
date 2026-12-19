package readiness

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/inkatze/planwright/core/internal/call"
)

// planwright is this repository, whose resolver the settings read through.
func planwright(t *testing.T) string {
	t.Helper()
	r, err := filepath.Abs(filepath.Join("..", "..", ".."))
	if err != nil {
		t.Fatal(err)
	}
	return r
}

// checkout is a git checkout whose working tree's repository layer lists
// paths, uncommitted.
func checkout(t *testing.T, list string) string {
	t.Helper()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if out, err := exec.CommandContext(t.Context(), "git", "init", "-q", dir).CombinedOutput(); err != nil {
		t.Fatalf("git init: %v: %s", err, out)
	}
	if err := os.MkdirAll(filepath.Join(dir, ".claude"), 0o755); err != nil {
		t.Fatal(err)
	}
	body := "operator_facing_paths: " + list + "\nhosted_review_checks: PR-Agent\n"
	if err := os.WriteFile(filepath.Join(dir, ".claude", "planwright.yml"), []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	return dir
}

// committed is a repository layer as the base ref holds it.
func committed(list string) []byte {
	return []byte("operator_facing_paths: " + list + "\nhosted_review_checks: PR-Agent\n")
}

// core-rewrite REQ-C1.8: a session reads its own program's settings, whatever
// overlay variables it inherited and whatever directory it calls from.
func TestASessionReadsItsOwnProgramsSettings(t *testing.T) {
	root := planwright(t)
	theirs := checkout(t, "docs/*")
	row := &call.Session{ID: "w", Type: call.HeadlessWorker, Program: "mine", Worktree: checkout(t, "docs/*")}
	want := []string{"skills/*"}
	for name, env := range map[string]map[string]string{
		"no overlay variable": {},
		"another program's overlay variables": {
			"PLANWRIGHT_REPO_ROOT":       theirs,
			"PLANWRIGHT_LOCAL_CONFIG":    filepath.Join(theirs, ".claude", "planwright.yml"),
			"PLANWRIGHT_ADOPTER_OVERLAY": filepath.Join(theirs, ".claude"),
			"PLANWRIGHT_CONFIG_DEFAULTS": filepath.Join(theirs, ".claude", "planwright.yml"),
		},
		"a malformed overlay variable": {"PLANWRIGHT_REPO_ROOT": "\x01nowhere", "PLANWRIGHT_LOCAL_CONFIG": "relative"},
	} {
		for k, v := range env {
			t.Setenv(k, v)
		}
		t.Chdir(theirs)
		cfg, err := Settings(t.Context(), root, row, committed("skills/*"))
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if !reflect.DeepEqual(cfg.OperatorFacingPaths, want) || !reflect.DeepEqual(cfg.HostedReviewChecks, []string{"PR-Agent"}) {
			t.Errorf("%s: %+v", name, cfg)
		}
		for k := range env {
			t.Setenv(k, "")
			os.Unsetenv(k)
		}
	}
}

// The repository layer is the one the base ref commits: an edit in the judged
// worktree, the session's own, never changes what it is judged by, and a base
// ref that commits none reads the core and adopter layers alone.
func TestTheJudgedWorktreeCannotChooseItsSettings(t *testing.T) {
	root := planwright(t)
	row := &call.Session{ID: "w", Type: call.HeadlessWorker, Worktree: checkout(t, "nothing-listed")}
	t.Chdir(row.Worktree)
	cfg, err := Settings(t.Context(), root, row, committed("skills/*"))
	if err != nil || !reflect.DeepEqual(cfg.OperatorFacingPaths, []string{"skills/*"}) {
		t.Errorf("the worktree's edit was read: %+v, %v", cfg, err)
	}
	cfg, err = Settings(t.Context(), root, row, nil)
	if err != nil || len(cfg.OperatorFacingPaths) != 0 || len(cfg.HostedReviewChecks) != 0 {
		t.Errorf("no committed layer: %+v, %v", cfg, err)
	}
}

// A value the row carries, resolved for the session at its launch, stands;
// with no row, or none naming a worktree, nothing is read.
func TestTheRowsOwnValuesStand(t *testing.T) {
	root := planwright(t)
	row := &call.Session{ID: "w", Type: call.HeadlessWorker, Worktree: checkout(t, "skills/*"),
		Policy: map[string]string{"operator_facing_paths": "README.md docs/*"}}
	cfg, err := Settings(t.Context(), root, row, committed("skills/*"))
	if err != nil || !reflect.DeepEqual(cfg.OperatorFacingPaths, []string{"README.md", "docs/*"}) {
		t.Errorf("the row's value: %+v, %v", cfg, err)
	}
	for _, r := range []*call.Session{nil, {ID: "w", Type: call.HeadlessWorker}} {
		if _, err := Settings(t.Context(), root, r, nil); !errors.Is(err, ErrNoRow) {
			t.Errorf("row %+v: %v", r, err)
		}
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := Settings(ctx, root, row, nil); err == nil {
		t.Error("a cancelled read gave settings")
	}
}
