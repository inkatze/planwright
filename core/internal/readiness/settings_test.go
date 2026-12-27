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

// committed is a repository layer as the default branch holds it.
func committed(list string) Layer {
	return held([]byte("operator_facing_paths: " + list + "\nhosted_review_checks: PR-Agent\n"))
}

// held is a layer already read.
func held(b []byte) Layer {
	return func(context.Context) ([]byte, error) { return b, nil }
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

// The repository layer is the one the default branch commits: an edit in the
// judged worktree, the session's own, never changes what it is judged by, and
// a branch that commits none reads the core and adopter layers alone.
func TestTheJudgedWorktreeCannotChooseItsSettings(t *testing.T) {
	root := planwright(t)
	row := &call.Session{ID: "w", Type: call.HeadlessWorker, Worktree: checkout(t, "nothing-listed")}
	t.Chdir(row.Worktree)
	cfg, err := Settings(t.Context(), root, row, committed("skills/*"))
	if err != nil || !reflect.DeepEqual(cfg.OperatorFacingPaths, []string{"skills/*"}) {
		t.Errorf("the worktree's edit was read: %+v, %v", cfg, err)
	}
	cfg, err = Settings(t.Context(), root, row, held(nil))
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
		if _, err := Settings(t.Context(), root, r, held(nil)); !errors.Is(err, ErrNoRow) {
			t.Errorf("row %+v: %v", r, err)
		}
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := Settings(ctx, root, row, held(nil)); err == nil {
		t.Error("a cancelled read gave settings")
	}
}

// The layer is read from the forge once, whatever the row carries, and one that
// cannot be read fails unless the row carries both lists: then only the spec
// root is unknown.
func TestTheLayerIsReadOnce(t *testing.T) {
	root := planwright(t)
	reads := 0
	counted := func(context.Context) ([]byte, error) {
		reads++
		return []byte("operator_facing_paths: skills/*\nhosted_review_checks: PR-Agent\n"), nil
	}
	both := &call.Session{ID: "w", Type: call.HeadlessWorker, Worktree: "/wt",
		Policy: map[string]string{OperatorFacingKey: "docs/*", HostedReviewKey: "cubic"}}
	if cfg, err := Settings(t.Context(), root, both, counted); err != nil || reads != 1 || !reflect.DeepEqual(cfg.HostedReviewChecks, []string{"cubic"}) {
		t.Errorf("the row carries both: %+v, %v, %d reads", cfg, err, reads)
	}
	reads = 0
	one := &call.Session{ID: "w", Type: call.HeadlessWorker, Worktree: "/wt", Policy: map[string]string{OperatorFacingKey: "docs/*"}}
	if cfg, err := Settings(t.Context(), root, one, counted); err != nil || reads != 1 || !reflect.DeepEqual(cfg.HostedReviewChecks, []string{"PR-Agent"}) ||
		!reflect.DeepEqual(cfg.OperatorFacingPaths, []string{"docs/*"}) {
		t.Errorf("the row lacks one: %+v, %v, %d reads", cfg, err, reads)
	}
	reads = 0
	none := &call.Session{ID: "w", Type: call.HeadlessWorker, Worktree: "/wt"}
	if _, err := Settings(t.Context(), root, none, counted); err != nil || reads != 1 {
		t.Errorf("the row lacks both: %v, %d reads", err, reads)
	}
	down := func(context.Context) ([]byte, error) { return nil, errors.New("down") }
	if _, err := Settings(t.Context(), root, none, down); err == nil {
		t.Error("a layer that cannot be read gave settings")
	}
	if cfg, err := Settings(t.Context(), root, both, down); err != nil || cfg.SpecRoot != "" || !reflect.DeepEqual(cfg.OperatorFacingPaths, []string{"docs/*"}) {
		t.Errorf("the row carries both and the layer cannot be read: %+v, %v", cfg, err)
	}
}

// core-rewrite REQ-C1.6: the spec root is the one the default branch commits,
// specs when it commits none, and none at all when it is not a directory of
// the repository.
func TestTheSpecRootIsTheRepositorysOwn(t *testing.T) {
	root := planwright(t)
	row := &call.Session{ID: "w", Type: call.HeadlessWorker, Worktree: checkout(t, "docs/*")}
	for value, want := range map[string]string{
		"":                       "specs",
		"spec_root: ''":          "specs",
		"spec_root: docs/specs":  "docs/specs",
		"spec_root: ./specs/":    "specs",
		"spec_root: .":           ".",
		"spec_root: /srv/specs":  "",
		"spec_root: ~/specs":     "",
		"spec_root: ../specs":    "",
		"spec_root: specs/../..": "",
		"spec_root: sp\x01ecs":   "",
	} {
		cfg, err := Settings(t.Context(), root, row, held([]byte("hosted_review_checks: PR-Agent\n"+value+"\n")))
		if err != nil || cfg.SpecRoot != want {
			t.Errorf("%q: %q, %v; want %q", value, cfg.SpecRoot, err, want)
		}
	}
	if cfg, err := Settings(t.Context(), root, row, held(nil)); err != nil || cfg.SpecRoot != "specs" {
		t.Errorf("no committed layer: %+v, %v", cfg, err)
	}
}
