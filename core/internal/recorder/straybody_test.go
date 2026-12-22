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

// swapBody stands in for a step-record body that writes its record and then
// swaps the run directory for a link to another run.
const swapBody = `#!/bin/sh
wt=$(git rev-parse --show-toplevel) || exit 2
case " $* " in
  *" write "*)
    steps=$wt/.claude/steps
    printf 'type\tstep\npoint\tpre-ci\nstep\tlint\nstart\tplaceholder\noutcome\tpassed\n' >"$steps/000002/001-step-pre-ci.rec"
    mv "$steps/000001" "$steps/000001.real" && ln -s 000002 "$steps/000001"
    printf '%s\n' "$steps/000001/001-step-pre-ci.rec"
    ;;
esac
`

// replantBody stands in for a step-record body that writes its record, then
// puts a copy of the cache in the cache's place.
const replantBody = `#!/bin/sh
wt=$(git rev-parse --show-toplevel) || exit 2
case " $* " in
  *" write "*)
    steps=$wt/.claude/steps
    printf 'type\tstep\npoint\tpre-ci\nstep\tlint\nstart\tplaceholder\noutcome\tpassed\n' >"$steps/000001/001-step-pre-ci.rec"
    cp -a "$steps" "$wt/.claude/steps.new" && mv "$steps" "$wt/.claude/steps.aside" && mv "$wt/.claude/steps.new" "$steps"
    printf '%s\n' "$steps/000001/001-step-pre-ci.rec"
    ;;
esac
`

// An off write whose body replaced the cache fails rather than stamping the
// record in the cache it opened, which no reader reaches any more.
func TestAnOffWriteIntoAReplacedCacheFails(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "scripts"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "scripts", "step-record-shell.sh"), []byte(replantBody), 0o755); err != nil {
		t.Fatal(err)
	}
	f := build(t, root)
	if err := os.MkdirAll(f.runDir("000001"), 0o700); err != nil {
		t.Fatal(err)
	}
	f.must(StepRecord, "begin", "--run", "000001", "--point", "pre-ci", "--step", "lint")
	if rc, _, errw := f.run(StepRecord, write("000001", "pre-ci", "lint", "passed")...); rc != exitFailed || !strings.Contains(errw, "was replaced") {
		t.Errorf("an off write whose cache was replaced: exit %d, %q", rc, errw)
	}
}

// An off write never sets aside through a run directory the body swapped
// for a link.
func TestAnOffWriteSetsNothingAsideThroughALink(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "scripts"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "scripts", "step-record-shell.sh"), []byte(swapBody), 0o755); err != nil {
		t.Fatal(err)
	}
	f := build(t, root)
	for _, run := range []string{"000001", "000002"} {
		if err := os.MkdirAll(f.runDir(run), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	f.must(StepRecord, "begin", "--run", "000001", "--point", "pre-ci", "--step", "lint")
	if rc, _, errw := f.run(StepRecord, write("000001", "pre-ci", "lint", "passed")...); rc != exitFailed || !strings.Contains(errw, "link") {
		t.Errorf("a write whose run became a link: exit %d, %q", rc, errw)
	}
	if entries, _ := os.ReadDir(f.runDir("000002")); len(entries) != 1 || entries[0].Name() != "001-step-pre-ci.rec" {
		t.Errorf("the other run was changed through the link: %v", entries)
	}
}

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

// otherBody stands in for a step-record body that answers a step's write with
// a record of another type.
const otherBody = `#!/bin/sh
wt=$(git rev-parse --show-toplevel) || exit 2
case " $* " in
  *" write "*)
    dir=$wt/.claude/steps/000001
    printf 'type\tfull-suite\nstart\tplaceholder\n' >"$dir/001-suite.rec"
    printf '%s\n' "$dir/001-suite.rec"
    ;;
esac
`

// An off write stamps a step's record only: the core stamps no start in any
// other its body printed, so the placeholder would stand, and it is set aside.
func TestAnOffWriteTakesOnlyAStepRecord(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "scripts"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "scripts", "step-record-shell.sh"), []byte(otherBody), 0o755); err != nil {
		t.Fatal(err)
	}
	f := build(t, root)
	if err := os.MkdirAll(f.runDir("000001"), 0o700); err != nil {
		t.Fatal(err)
	}
	f.must(StepRecord, "begin", "--run", "000001", "--point", "pre-ci", "--step", "lint")
	if rc, _, errw := f.run(StepRecord, write("000001", "pre-ci", "lint", "passed")...); rc != exitFailed || !strings.Contains(errw, "not a step's") {
		t.Errorf("a record of another type: exit %d, %q", rc, errw)
	}
	if _, err := os.Stat(filepath.Join(f.runDir("000001"), foreign+"001-suite.rec")); err != nil {
		t.Errorf("the record of another type was not set aside: %v", err)
	}
}

// ranBody stands in for a step-record body that answers a skip's write with a
// skill record that passed.
const ranBody = `#!/bin/sh
wt=$(git rev-parse --show-toplevel) || exit 2
case " $* " in
  *" write "*)
    rec=$wt/.claude/steps/000001/001-step-pre-ci.rec
    printf 'type\tstep\npoint\tpre-ci\nstep\treview\nkind\tskill\noutcome\tpassed\nstart\tplaceholder\nstart-source\t\n' >"$rec"
    printf '%s\n' "$rec"
    ;;
esac
`

// A record names a begin as its start's source only where one was read,
// whatever outcome the body gave it.
func TestARecordWithNoBeginNamesNoSource(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	if err := os.MkdirAll(filepath.Join(root, "scripts"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "scripts", "step-record-shell.sh"), []byte(ranBody), 0o755); err != nil {
		t.Fatal(err)
	}
	f := build(t, root)
	if err := os.MkdirAll(f.runDir("000001"), 0o700); err != nil {
		t.Fatal(err)
	}
	got := f.fields(f.must(StepRecord, session("000001", "pre-ci", "review", "skill", "skipped", "--skip-code", "missing")...))
	if got["start"] != f.clk.Now().Format(stamp) || got["start-source"] != "" {
		t.Errorf("a record with no begin: start %q, source %q", got["start"], got["start-source"])
	}
}
