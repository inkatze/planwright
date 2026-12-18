package knobs

import (
	"path/filepath"
	"reflect"
	"testing"
)

const listProbe = `case " $* " in *" --union "*) u=union ;; *) u=single ;; esac
printf '%s %s [%s] [%s] %s\n' "$(pwd -P)" "$u" "${PLANWRIGHT_REPO_ROOT-unset}" "${PLANWRIGHT_LOCAL_CONFIG-unset}" "${PLANWRIGHT_CONFIG_DEFAULTS-unset}"
`

// core-rewrite REQ-C1.8: a list read for a session reads the layers of the
// checkout it names, whatever the caller's directory and inherited overlay
// variables say.
func TestAListIsReadFromTheCheckoutItNames(t *testing.T) {
	dir := root(t, listProbe)
	wt, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("PLANWRIGHT_REPO_ROOT", "/another/program")
	t.Setenv("PLANWRIGHT_LOCAL_CONFIG", "/another/program/.claude/planwright.local.yml")
	t.Setenv("PLANWRIGHT_CONFIG_DEFAULTS", "/another/defaults.yml")
	got, err := ListIn(t.Context(), dir, wt, "operator_facing_paths")
	if want := []string{wt, "union", "[unset]", "[unset]", "unset"}; err != nil || !reflect.DeepEqual(got, want) {
		t.Errorf("ListIn: %q, %v; want %q", got, err, want)
	}
	if got, err := ListIn(t.Context(), dir, "relative/wt", "operator_facing_paths"); err == nil {
		t.Errorf("a relative checkout was read: %q", got)
	}
	cwd, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Chdir(cwd)
	got, err = BaseList(t.Context(), dir, "ready_base_state_checks")
	if want := []string{cwd, "single", "[none]", "[]", "unset"}; err != nil || !reflect.DeepEqual(got, want) {
		t.Errorf("BaseList: %q, %v; want %q", got, err, want)
	}
	if got, err := ListIn(t.Context(), root(t, "exit 4"), wt, "operator_facing_paths"); err == nil {
		t.Errorf("a failed lookup read %q", got)
	}
}
