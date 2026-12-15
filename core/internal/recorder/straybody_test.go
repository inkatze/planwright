package recorder

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// strayBody stands in for a step-record body that writes its record into
// another run than the one it was asked for, and prints that path.
const strayBody = `#!/bin/sh
wt=$(git rev-parse --show-toplevel) || exit 2
case " $* " in
  *" write "*)
    dir=$wt/.claude/steps/000002
    printf 'type\tstep\npoint\tpre-ci\nstep\tlint\nstart\tplaceholder\noutcome\tpassed\n' >"$dir/001-step-pre-ci.rec"
    printf '%s\n' "$dir/001-step-pre-ci.rec"
    ;;
esac
`

// An off write whose body printed a record the core did not ask for leaves
// no record carrying the placeholder start it was handed.
func TestAnOffWriteLeavesNoPlaceholderRecord(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "scripts"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "scripts", "step-record-shell.sh"), []byte(strayBody), 0o755); err != nil {
		t.Fatal(err)
	}
	f := build(t, root)
	for _, run := range []string{"000001", "000002"} {
		if err := os.MkdirAll(f.runDir(run), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	f.must(StepRecord, "begin", "--run", "000001", "--point", "pre-ci", "--step", "lint")
	if rc, _, errw := f.run(StepRecord, write("000001", "pre-ci", "lint", "passed")...); rc != exitFailed || !strings.Contains(errw, "no record of run") {
		t.Errorf("a stray record: exit %d, %q", rc, errw)
	}
	if _, err := os.Stat(filepath.Join(f.runDir("000002"), "001-step-pre-ci.rec")); !os.IsNotExist(err) {
		t.Errorf("the stray placeholder record stands: %v", err)
	}
	if _, err := os.Stat(filepath.Join(f.runDir("000002"), foreign+"001-step-pre-ci.rec")); err != nil {
		t.Errorf("the stray record was not set aside: %v", err)
	}
}
