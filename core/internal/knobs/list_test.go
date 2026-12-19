package knobs

import (
	"path/filepath"
	"reflect"
	"testing"
)

const listProbe = `case " $* " in *" --union "*) u=union ;; *) u=single ;; esac
printf '%s %s [%s] [%s] %s\n' "$(pwd -P)" "$u" "${PLANWRIGHT_REPO_ROOT-unset}" "${PLANWRIGHT_LOCAL_CONFIG-unset}" "${PLANWRIGHT_CONFIG_DEFAULTS-unset}"
`

const committedProbe = `[ "$(pwd -P)" = "$(cd "$PLANWRIGHT_REPO_ROOT" && pwd -P)" ] && [ "$PLANWRIGHT_REPO_ROOT" = "$PLANWRIGHT_REPO_ROOT_CHECKED" ] || exit 9
[ -e "$PLANWRIGHT_REPO_ROOT/.git" ] && exit 8
printf '%s [%s] %s\n' "$(cat "$PLANWRIGHT_REPO_ROOT/.claude/planwright.yml")" "$PLANWRIGHT_LOCAL_CONFIG" "${PLANWRIGHT_CONFIG_DEFAULTS-unset}"
`

// core-rewrite REQ-C1.8: a list read for a session reads the core and adopter
// layers and the repository layer a ref commits, never a checkout's working
// tree or the caller's inherited overlay variables.
func TestAListIsReadFromTheLayerARefCommits(t *testing.T) {
	t.Setenv("PLANWRIGHT_REPO_ROOT", "/another/program")
	t.Setenv("PLANWRIGHT_LOCAL_CONFIG", "/another/program/.claude/planwright.local.yml")
	t.Setenv("PLANWRIGHT_CONFIG_DEFAULTS", "/another/defaults.yml")
	got, err := ListCommitted(t.Context(), root(t, committedProbe), []byte("committed"), "operator_facing_paths")
	if want := []string{"committed", "[]", "unset"}; err != nil || !reflect.DeepEqual(got, want) {
		t.Errorf("ListCommitted: %q, %v; want %q", got, err, want)
	}
	dir := root(t, listProbe)
	cwd, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Chdir(cwd)
	got, err = ListCommitted(t.Context(), dir, nil, "operator_facing_paths")
	if want := []string{cwd, "union", "[none]", "[]", "unset"}; err != nil || !reflect.DeepEqual(got, want) {
		t.Errorf("no committed layer: %q, %v; want %q", got, err, want)
	}
	got, err = BaseList(t.Context(), dir, "ready_base_state_checks")
	if want := []string{cwd, "single", "[none]", "[]", "unset"}; err != nil || !reflect.DeepEqual(got, want) {
		t.Errorf("BaseList: %q, %v; want %q", got, err, want)
	}
	if got, err := ListCommitted(t.Context(), root(t, "exit 4"), []byte("x"), "operator_facing_paths"); err == nil {
		t.Errorf("a failed lookup read %q", got)
	}
}
