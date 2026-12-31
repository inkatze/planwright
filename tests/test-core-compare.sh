#!/bin/bash
# Tests for scripts/core-compare.sh, the side-by-side comparison and hook
# speed harness (core-rewrite REQ-H1.7, REQ-H1.8). The suite runs on every
# platform the CI run covers, so the speed cases here run on each of them.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-core-compare.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
# shellcheck source=tests/lib/poll-until.sh
. "$here/lib/poll-until.sh"
# Physical, as the harness resolves its default root, so the two compare equal
# in a checkout reached through a symlink.
REPO_ROOT=$(cd "$here/.." && pwd -P)
H="$REPO_ROOT/scripts/core-compare.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$H" ] || fail "scripts/core-compare.sh missing or not executable"
# An inherited bound would decide every run here (an invalid one fails the
# first fixture, a short one times the others out), so the library clears it.
# shellcheck disable=SC2016 # expanded by the inner shell
PLANWRIGHT_CORE_COMPARE_TIMEOUT=bad /bin/bash -c \
  '. "$1/lib/hermetic-env.sh"; [ -z "${PLANWRIGHT_CORE_COMPARE_TIMEOUT+set}" ]' _ "$here" \
  || fail "tests/lib/hermetic-env.sh does not clear PLANWRIGHT_CORE_COMPARE_TIMEOUT"
# shellcheck disable=SC2016 # expanded by the inner shell
PLANWRIGHT_CORE_COMPARE_MEASUREMENTS=bad /bin/bash -c \
  '. "$1/lib/hermetic-env.sh"; [ -z "${PLANWRIGHT_CORE_COMPARE_MEASUREMENTS+set}" ]' _ "$here" \
  || fail "tests/lib/hermetic-env.sh does not clear PLANWRIGHT_CORE_COMPARE_MEASUREMENTS"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-core-compare.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
# chmod first: a failing run can leave a side's locked directories in there.
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

run_h() {
  rc=0
  "$H" "$@" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

# put <file> <body>: an executable sh script.
put() {
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\n%s\n' "$2" >"$1"
  chmod +x "$1"
}

# cksum_of <text>: the comparison file's stdout cell for that text plus a newline.
cksum_of() {
  sum=$(printf '%s\n' "$1" | cksum)
  # shellcheck disable=SC2086 # cksum's two fields, split on blanks
  set -- $sum
  printf 'cksum:%s:%s' "$1" "$2"
}

# The shell original the script fixtures are held against: prints its
# argument count and arguments; with none, a usage error on stderr and exit 2.
original='if [ $# -eq 0 ]; then echo "usage: orig <word>..." >&2; exit 2; fi
echo "got $# $*"'

# slice <root> <name> <kind> <shell body> <core body>: a slice with two
# cases (one with arguments, one without) and a kinds file naming the usage
# error.
slice() {
  d=$1/core/compare/$2
  mkdir -p "$d/cases/words" "$d/cases/no-args"
  put "$1/fx/$2/shell.sh" "$4"
  put "$1/fx/$2/core.sh" "$5"
  printf 'kind=%s\nshell=fx/%s/shell.sh\ncore=fx/%s/core.sh\n' "$3" "$2" "$2" >"$d/slice.conf"
  printf 'alpha\nbeta gamma\n' >"$d/cases/words/args"
  : >"$d/cases/no-args/args"
  printf 'usage\t^usage:\n' >"$d/kinds"
}

# hook_slice <root> <name> <shell body> <core body>: a hook slice with the
# one case `words`, so the timed sleeps stay short.
hook_slice() {
  slice "$1" "$2" hook "$3" "$4"
  rm -r "$1/core/compare/$2/cases/no-args"
}

r=$tmp/root

# --- a core version that matches its shell original passes, and record
# writes the comparison file.
slice "$r" same script "$original" "$original"
run_h record --root "$r" "$r/core/compare/same"
[ "$rc" = 0 ] || fail "record, matching core: exit $rc: $(cat "$tmp/err")"
[ -f "$r/core/compare/same/comparison.tsv" ] || fail "record wrote no comparison.tsv"
grep -q "^words	0	none	$(cksum_of 'got 2 alpha beta gamma')	0	none	.*	same\$" "$r/core/compare/same/comparison.tsv" \
  || fail "comparison.tsv has no same row for the words case: $(cat "$r/core/compare/same/comparison.tsv")"
grep -q '^no-args	2	usage	.*	same$' "$r/core/compare/same/comparison.tsv" \
  || fail "comparison.tsv has no same row for the no-args case: $(cat "$r/core/compare/same/comparison.tsv")"
cp "$r/core/compare/same/comparison.tsv" "$tmp/first.tsv"
run_h record --root "$r" "$r/core/compare/same"
cmp -s "$tmp/first.tsv" "$r/core/compare/same/comparison.tsv" || fail "a second record changed comparison.tsv"
for f in "$r"/core/compare/same/.comparison.*; do
  [ ! -e "$f" ] || fail "record left a partial file behind: $f"
done
[ "$(find "$r/core/compare/same/comparison.tsv" -perm 0644)" = "$r/core/compare/same/comparison.tsv" ] \
  || fail "record wrote comparison.tsv with mode other than 0644: $(ls -l "$r/core/compare/same/comparison.tsv")"
run_h compare --root "$r" "$r/core/compare/same"
[ "$rc" = 0 ] || fail "compare, matching core: exit $rc: $(cat "$tmp/err")"
# The slice directory is a path from the working directory, not the root.
rc=0
(cd "$r/core" && "$H" compare --root "$r" compare/same) >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "compare, a slice path relative to the working directory: exit $rc: $(cat "$tmp/err")"
# No usable perl fails closed.
put "$tmp/noperl/perl" 'exit 1'
PATH="$tmp/noperl:$PATH" run_h compare --root "$r" "$r/core/compare/same"
[ "$rc" = 5 ] || fail "compare, a perl that cannot load its modules: exit $rc, want 5"
grep -q 'perl cannot load' "$tmp/err" || fail "compare, a perl that cannot load its modules: not reported: $(cat "$tmp/err")"

# --- a core version differing in output, error kind or exit code fails, and
# the report names the case and the field.
slice "$r" output script "$original" 'if [ $# -eq 0 ]; then echo "usage: orig <word>..." >&2; exit 2; fi
echo "got: $# $*"'
slice "$r" kind script "$original" 'if [ $# -eq 0 ]; then echo "error: no words" >&2; exit 2; fi
echo "got $# $*"'
slice "$r" exit script "$original" 'if [ $# -eq 0 ]; then echo "usage: orig <word>..." >&2; exit 3; fi
echo "got $# $*"'
for want in output:words:stdout kind:no-args:error-kind exit:no-args:exit; do
  IFS=: read -r s c field <<EOF
$want
EOF
  run_h record --root "$r" "$r/core/compare/$s"
  [ "$rc" = 1 ] || fail "record, core differing in $field: exit $rc, want 1"
  grep -q "$s/$c: differs in $field" "$tmp/err" \
    || fail "record, core differing in $field: report does not name the case and field: $(cat "$tmp/err")"
  grep -q "^$c	.*	differs:$field\$" "$r/core/compare/$s/comparison.tsv" \
    || fail "record, core differing in $field: comparison.tsv carries no verdict: $(cat "$r/core/compare/$s/comparison.tsv")"
  run_h compare --root "$r" "$r/core/compare/$s"
  [ "$rc" = 1 ] || fail "compare, core differing in $field: exit $rc, want 1"
done
grep -q '^no-args	2	usage	.*	2	other	.*	differs:error-kind$' "$r/core/compare/kind/comparison.tsv" \
  || fail "stderr matching no kinds pattern is not classed other: $(cat "$r/core/compare/kind/comparison.tsv")"
slice "$r" nokinds script "$original" "$original"
rm "$r/core/compare/nokinds/kinds"
run_h record --root "$r" "$r/core/compare/nokinds"
[ "$rc" = 0 ] || fail "record, a slice with no kinds file: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] || fail "record, a slice with no kinds file: unexpected stderr: $(cat "$tmp/err")"
grep -q '^no-args	2	other	.*	2	other	.*	same$' "$r/core/compare/nokinds/comparison.tsv" \
  || fail "with no kinds file, stderr is not classed other: $(cat "$r/core/compare/nokinds/comparison.tsv")"
# A kind name may hold digits and -, and stderr is matched with the run's
# directories already replaced by their placeholders.
# shellcheck disable=SC2016 # expanded by the fixture scripts, not here
slice "$r" atcwd script 'echo "$PWD: oops" >&2; exit 2' 'echo "$PWD: oops" >&2; exit 2; true'
printf 'at-cwd2\t^@CWD@: oops$\n' >"$r/core/compare/atcwd/kinds"
run_h record --root "$r" "$r/core/compare/atcwd"
[ "$rc" = 0 ] || fail "record, a kind matching a placeholder: exit $rc: $(cat "$tmp/err")"
grep -q '^words	2	at-cwd2	.*	2	at-cwd2	.*	same$' "$r/core/compare/atcwd/comparison.tsv" \
  || fail "stderr not matched with placeholders, or kind name refused: $(cat "$r/core/compare/atcwd/comparison.tsv")"

# --- the committed fixture slice's comparison file regenerates identically.
run_h compare --root "$REPO_ROOT" "$REPO_ROOT/tests/fixtures/core-compare/match"
[ "$rc" = 0 ] || fail "compare, committed fixture: exit $rc: $(cat "$tmp/err")"

# --- a comparison file that no longer regenerates identically, or is
# missing, fails compare.
sed 's/	same$/	differs:stdout/' "$tmp/first.tsv" >"$r/core/compare/same/comparison.tsv"
run_h compare --root "$r" "$r/core/compare/same"
[ "$rc" = 1 ] || fail "compare, stale comparison.tsv: exit $rc, want 1"
grep -q 'does not regenerate' "$tmp/err" || fail "compare, stale comparison.tsv: no stale report: $(cat "$tmp/err")"
rm "$r/core/compare/same/comparison.tsv"
run_h compare --root "$r" "$r/core/compare/same"
[ "$rc" = 1 ] || fail "compare, no comparison.tsv: exit $rc, want 1"
grep -q 'no committed comparison.tsv' "$tmp/err" || fail "compare, no comparison.tsv: not reported: $(cat "$tmp/err")"
cp "$tmp/first.tsv" "$r/core/compare/same/comparison.tsv"
# An unreadable comparison file is a malformed input, not a stale one.
chmod 000 "$r/core/compare/same/comparison.tsv"
if hermetic_access_denied r "$r/core/compare/same/comparison.tsv"; then
  run_h compare --root "$r" "$r/core/compare/same"
  [ "$rc" = 5 ] || fail "compare, an unreadable comparison.tsv: exit $rc, want 5"
fi
chmod 644 "$r/core/compare/same/comparison.tsv"
# record refuses a comparison.tsv that is a directory rather than writing
# into it.
slice "$r" tsvdir script "$original" "$original"
mkdir "$r/core/compare/tsvdir/comparison.tsv"
run_h record --root "$r" "$r/core/compare/tsvdir"
[ "$rc" = 5 ] || fail "record, a comparison.tsv that is a directory: exit $rc, want 5"
# compare refuses it too rather than calling it missing and naming record.
run_h compare --root "$r" "$r/core/compare/tsvdir"
[ "$rc" = 5 ] || fail "compare, a comparison.tsv that is a directory: exit $rc, want 5: $(cat "$tmp/err")"

# --- output naming the run's own directories is recorded with placeholders,
# so the file regenerates on any machine.
# shellcheck disable=SC2016 # expanded by the fixture scripts, not here
slice "$r" paths script 'echo "$PWD $HOME $PLANWRIGHT_ROOT $TMPDIR $LC_ALL"' 'echo "$PWD $HOME $PLANWRIGHT_ROOT $TMPDIR $LC_ALL"; true'
run_h record --root "$r" "$r/core/compare/paths"
[ "$rc" = 0 ] || fail "record, both sides printing their directories: exit $rc: $(cat "$tmp/err")"
grep -q "^words	0	none	$(cksum_of '@CWD@ @HOME@ @ROOT@ @HOME@ C')	" "$r/core/compare/paths/comparison.tsv" \
  || fail "directories are not replaced by placeholders, or TMPDIR and LC_ALL not set: $(cat "$r/core/compare/paths/comparison.tsv")"

# --- each run starts in a fresh working directory and home, so the core
# never sees what the shell side left there.
# shellcheck disable=SC2016 # expanded by the fixture scripts, not here
fresh='for p in "$HOME/mark" mark; do if [ -e "$p" ]; then echo stale; else echo fresh; fi; : >"$p"; done'
slice "$r" fresh script "$fresh" "$fresh; true"
rm -r "$r/core/compare/fresh/cases/no-args"
run_h record --root "$r" "$r/core/compare/fresh"
[ "$rc" = 0 ] || fail "record, sides leaving files in their home and directory: exit $rc: $(cat "$tmp/err")"
grep -q "^words	0	none	$(cksum_of 'fresh
fresh')	" "$r/core/compare/fresh/comparison.tsv" \
  || fail "a run's home or working directory is not fresh: $(cat "$r/core/compare/fresh/comparison.tsv")"

# --- the words after a side's command are fixed arguments, taken literally;
# the same command with other fixed arguments is a different side.
# shellcheck disable=SC2016 # expanded by the fixture scripts, not here
slice "$r" fixed script 'echo "$# $*"' 'echo "$# $*"; true'
printf 'kind=script\nshell=fx/fixed/shell.sh a *\ncore=fx/fixed/core.sh a *\n' >"$r/core/compare/fixed/slice.conf"
rm -r "$r/core/compare/fixed/cases/no-args"
run_h record --root "$r" "$r/core/compare/fixed"
[ "$rc" = 0 ] || fail "record, fixed arguments: exit $rc: $(cat "$tmp/err")"
grep -q "^words	0	none	$(cksum_of '4 a * alpha beta gamma')	" "$r/core/compare/fixed/comparison.tsv" \
  || fail "fixed arguments not passed literally: $(cat "$r/core/compare/fixed/comparison.tsv")"
printf 'kind=script\nshell=fx/fixed/shell.sh one\ncore=fx/fixed/shell.sh two\n' >"$r/core/compare/fixed/slice.conf"
run_h record --root "$r" "$r/core/compare/fixed"
[ "$rc" = 1 ] || fail "record, one command with two sets of fixed arguments: exit $rc, want 1: $(cat "$tmp/err")"

# --- a case's files/ are staged in its working directory, and only the
# variables pass names reach the sides.
# shellcheck disable=SC2016 # expanded by the fixture scripts, not here
slice "$r" staged script 'cat data.txt; echo "${PLANWRIGHT_CC_PASSED:-unset} ${CLAUDE_CC_PASSED:-unset} ${CC_SECRET:-unset}"' \
  'while IFS= read -r l; do echo "$l"; done <data.txt; echo "${PLANWRIGHT_CC_PASSED:-unset} ${CLAUDE_CC_PASSED:-unset} ${CC_SECRET:-unset}"'
printf 'pass=PLANWRIGHT_CC_PASSED CLAUDE_CC_PASSED\n' >>"$r/core/compare/staged/slice.conf"
mkdir -p "$r/core/compare/staged/cases/words/files"
printf 'staged\n' >"$r/core/compare/staged/cases/words/files/data.txt"
rm -r "$r/core/compare/staged/cases/no-args"
PLANWRIGHT_CC_PASSED=hello CLAUDE_CC_PASSED=claude CC_SECRET=leak run_h record --root "$r" "$r/core/compare/staged"
[ "$rc" = 0 ] || fail "record, staged files and passed variables: exit $rc: $(cat "$tmp/err")"
grep -q "^words	0	none	$(cksum_of 'staged
hello claude unset')	" "$r/core/compare/staged/comparison.tsv" \
  || fail "files/ not staged, or the environment not limited to pass: $(cat "$r/core/compare/staged/comparison.tsv")"
# A symlink inside files/ is staged as a link, never followed.
slice "$r" staged-link script 'if [ -L alias ]; then echo link; else echo followed; fi' \
  '[ -L alias ] && echo link || echo followed'
mkdir -p "$r/core/compare/staged-link/cases/words/files"
printf 'outside\n' >"$tmp/staged-link-target"
ln -s "$tmp/staged-link-target" "$r/core/compare/staged-link/cases/words/files/alias"
rm -r "$r/core/compare/staged-link/cases/no-args"
run_h record --root "$r" "$r/core/compare/staged-link"
[ "$rc" = 0 ] || fail "record, a symlink inside files/: exit $rc: $(cat "$tmp/err")"
grep -q "^words	0	none	$(cksum_of link)	" "$r/core/compare/staged-link/comparison.tsv" \
  || fail "a symlink inside files/ was not staged as a link: $(cat "$r/core/compare/staged-link/comparison.tsv")"

# --- a side running past the bound ends the case as a difference, at once.
slice "$r" hang script "$original" "sleep 5; $original"
rm -r "$r/core/compare/hang/cases/no-args"
SECONDS=0
PLANWRIGHT_CORE_COMPARE_TIMEOUT=1 run_h record --root "$r" "$r/core/compare/hang"
[ "$rc" = 1 ] || fail "record, a core past the bound: exit $rc, want 1"
grep -q 'differs:.*timeout$' "$r/core/compare/hang/comparison.tsv" \
  || fail "record, a core past the bound: no timeout verdict: $(cat "$r/core/compare/hang/comparison.tsv")"
PLANWRIGHT_CORE_COMPARE_TIMEOUT=1 run_h speed --root "$r" "$r/core/compare/hang"
[ "$rc" = 1 ] || fail "speed, a core past the bound: exit $rc, want 1"
[ "$SECONDS" -lt 10 ] || fail "a core past the bound kept the harness running ${SECONDS}s: the first timeout must end the case"
slice "$r" shellhang script "sleep 5; $original" "$original"
rm -r "$r/core/compare/shellhang/cases/no-args"
PLANWRIGHT_CORE_COMPARE_TIMEOUT=1 run_h record --root "$r" "$r/core/compare/shellhang"
[ "$rc" = 1 ] || fail "record, a shell original past the bound: exit $rc, want 1: $(cat "$tmp/err")"
grep -q '^words	timeout	.*	not-run	.*	differs:exit,timeout$' "$r/core/compare/shellhang/comparison.tsv" \
  || fail "record, a shell original past the bound: wrong row: $(cat "$r/core/compare/shellhang/comparison.tsv")"

# --- a signal to the harness stops the side it is running, at once, both
# from record and from check, whose slices run in subshells of their own.
sr=$tmp/sig
slice "$sr" sig script "$original" "echo \$\$ >'$tmp/hung.pid'; exec sleep 30"
rm -r "$sr/core/compare/sig/cases/no-args"
# signal_test <label> <signal> <want-exit> <harness args>...: the harness is
# started through perl, which resets the signals a background job or nohup
# would leave ignored (a shell cannot trap a signal ignored on entry).
signal_test() {
  label=$1 sig=$2 want=$3
  shift 3
  rm -f "$tmp/hung.pid"
  perl -e '$SIG{$_} = "DEFAULT" for qw(HUP INT QUIT TERM); exec @ARGV or die' "$H" "$@" >"$tmp/out" 2>"$tmp/err" &
  hp=$!
  if ! poll_until --what "the hung side's start ($label)" test -s "$tmp/hung.pid"; then
    kill -KILL "$hp"
    fail "signal, $label: the hung side never started"
  fi
  # A harness that ignored the signal is stopped after ten seconds rather
  # than holding the suite until the side's own sleep ends.
  (sleep 10 && kill -KILL "$hp") >/dev/null 2>&1 &
  watchdog=$!
  kill -s "$sig" "$hp"
  src=0
  wait "$hp" || src=$?
  kill "$watchdog" 2>/dev/null
  hung=$(cat "$tmp/hung.pid")
  if kill -0 "$hung" 2>/dev/null; then
    kill -KILL "$hung"
    fail "signal, $label: the hung side outlived the harness"
  fi
  [ "$src" = "$want" ] || fail "signal, $label: harness exit $src, want $want"
}
signal_test "record, TERM" TERM 143 record --root "$sr" "$sr/core/compare/sig"
signal_test "check, TERM" TERM 143 check --root "$sr"
signal_test "record, HUP" HUP 129 record --root "$sr" "$sr/core/compare/sig"
signal_test "record, INT" INT 130 record --root "$sr" "$sr/core/compare/sig"
signal_test "record, QUIT" QUIT 131 record --root "$sr" "$sr/core/compare/sig"
# The copy staging a case's files/ is stopped too.
put "$tmp/slowcp/cp" "echo \$\$ >'$tmp/hung.pid'; exec sleep 30"
PATH="$tmp/slowcp:$PATH" signal_test "record, TERM while staging" TERM 143 record --root "$r" "$r/core/compare/staged"

# --- whatever a side leaves running in its process group is stopped, when
# it exits and when it runs past the bound. A killed orphan stays visible
# until its new parent reaps it, so its exit is waited for.
slice "$r" bg script "$original" "sleep 30 >/dev/null 2>&1 & echo \$! >'$tmp/bg.pid'; $original"
rm -r "$r/core/compare/bg/cases/no-args"
run_h record --root "$r" "$r/core/compare/bg"
[ "$rc" = 0 ] || fail "record, a core leaving a background process: exit $rc: $(cat "$tmp/err")"
[ -s "$tmp/bg.pid" ] || fail "record: the core never started its background process"
if ! poll_until --what "the core's background process exit" pid_gone "$(cat "$tmp/bg.pid")"; then
  kill -KILL "$(cat "$tmp/bg.pid")"
  fail "record: a process the core left running outlived its run"
fi
slice "$r" bghang script "$original" "sleep 30 >/dev/null 2>&1 & echo \$! >'$tmp/bghang.pid'; wait"
rm -r "$r/core/compare/bghang/cases/no-args"
PLANWRIGHT_CORE_COMPARE_TIMEOUT=1 run_h record --root "$r" "$r/core/compare/bghang"
[ "$rc" = 1 ] || fail "record, a core waiting on a background process: exit $rc, want 1"
[ -s "$tmp/bghang.pid" ] || fail "record: the hung core never started its background process"
if ! poll_until --what "the hung core's background process exit" pid_gone "$(cat "$tmp/bghang.pid")"; then
  kill -KILL "$(cat "$tmp/bghang.pid")"
  fail "record: a process the core left running outlived the timeout"
fi

# --- directories a side leaves without write or search permission neither
# fail the next run nor outlive the harness.
lock='mkdir -p ro/x locked/y && chmod 555 ro && chmod 000 locked'
slice "$r" locked script "$lock; $original" "$lock; $original"
mkdir -p "$tmp/tmpd"
TMPDIR=$tmp/tmpd run_h record --root "$r" "$r/core/compare/locked"
[ "$rc" = 0 ] || fail "record, sides leaving locked directories: exit $rc: $(cat "$tmp/err")"
for f in "$tmp"/tmpd/*; do
  [ ! -e "$f" ] || fail "record, sides leaving locked directories: scratch left behind: $f"
done
# Nor does one left by a side a signal stopped, which the runner never clears.
lr=$tmp/siglocked
slice "$lr" held script "$original" "mkdir -p locked/y && chmod 000 locked; echo \$\$ >'$tmp/hung.pid'; exec sleep 30"
rm -r "$lr/core/compare/held/cases/no-args"
mkdir -p "$tmp/sigtmpd"
TMPDIR=$tmp/sigtmpd signal_test "record, TERM with a locked directory" TERM 143 record --root "$lr" "$lr/core/compare/held"
for f in "$tmp"/sigtmpd/*; do
  [ ! -e "$f" ] || fail "record, TERM with a locked directory: scratch left behind: $f"
done

# --- a side ended by a signal records 128 plus its number, as a shell would.
slice "$r" killed script 'exit 143' 'kill -TERM $$'
run_h record --root "$r" "$r/core/compare/killed"
[ "$rc" = 0 ] || fail "record, a core ended by TERM against a shell exiting 143: exit $rc: $(cat "$r/core/compare/killed/comparison.tsv")"
grep -q '^words	143	none	.*	143	none	.*	same$' "$r/core/compare/killed/comparison.tsv" \
  || fail "record, a core ended by TERM: wrong row: $(cat "$r/core/compare/killed/comparison.tsv")"

# --- the speed judgement: fail only when the core's median exceeds the
# shell median by more than the shell samples' interquartile range, here
# wider than the floor (median 11, spread 4).
printf '%s\n' 8 10 11 14 16 >"$tmp/shell.ms"
printf '%s\n' 14 15 15 15 16 >"$tmp/within.ms"
printf '%s\n' 15 16 16 16 17 >"$tmp/beyond.ms"
printf '%s\n' 5 5 6 6 6 >"$tmp/faster.ms"
run_h judge "$tmp/shell.ms" "$tmp/within.ms"
[ "$rc" = 0 ] || fail "judge, core within the spread: exit $rc: $(cat "$tmp/out" "$tmp/err")"
grep -q 'within' "$tmp/out" || fail "judge, core within the spread: no verdict: $(cat "$tmp/out")"
run_h judge "$tmp/shell.ms" "$tmp/beyond.ms"
[ "$rc" = 1 ] || fail "judge, core beyond the spread: exit $rc, want 1"
grep -q 'slower' "$tmp/out" || fail "judge, core beyond the spread: no verdict: $(cat "$tmp/out")"
run_h judge "$tmp/shell.ms" "$tmp/faster.ms"
[ "$rc" = 0 ] || fail "judge, faster core: exit $rc: $(cat "$tmp/out" "$tmp/err")"
grep -q 'faster' "$tmp/out" || fail "judge, faster core: no verdict: $(cat "$tmp/out")"
# An even count: the median averages the middle pair and a quartile rank
# falling on a whole number takes that sample (median 11.5, spread 5).
printf '%s\n' 15 8 13 10 >"$tmp/shell4.ms"
printf '%s\n' 16 17 >"$tmp/edge.ms"
printf '%s\n' 17 17 >"$tmp/over.ms"
run_h judge "$tmp/shell4.ms" "$tmp/edge.ms"
[ "$rc" = 0 ] || fail "judge, even count at the limit: exit $rc: $(cat "$tmp/out" "$tmp/err")"
grep -q 'shell-median	11.500	shell-spread	5.000	core-median	16.500	allowed	5.000	within' "$tmp/out" \
  || fail "judge, even count: wrong statistics: $(cat "$tmp/out")"
run_h judge "$tmp/shell4.ms" "$tmp/over.ms"
[ "$rc" = 1 ] || fail "judge, even count past the limit: exit $rc, want 1"
# A core median exactly at the limit (here the floor, 0.7 + 0.14) is within
# it, whatever the float sum.
printf '%s\n' 0.600 0.700 0.700 0.800 >"$tmp/shellf.ms"
printf '%s\n' 0.840 0.840 0.840 0.840 >"$tmp/atlimit.ms"
run_h judge "$tmp/shellf.ms" "$tmp/atlimit.ms"
[ "$rc" = 0 ] || fail "judge, core exactly at the limit: exit $rc: $(cat "$tmp/out")"
grep -q 'allowed	0.140	within' "$tmp/out" || fail "judge, core exactly at the limit: wrong row: $(cat "$tmp/out")"
# A shell spread narrower than the floor, 20% of the shell median, gives way
# to it: a runner's spread is narrower than what load shifts between the two
# sides.
printf '%s\n' 100 100 100 100 101 >"$tmp/tight.ms"
printf '%s\n' 119 120 120 120 121 >"$tmp/atfloor.ms"
printf '%s\n' 120 121 121 121 122 >"$tmp/pastfloor.ms"
run_h judge "$tmp/tight.ms" "$tmp/atfloor.ms"
[ "$rc" = 0 ] || fail "judge, core at the floor past a tight spread: exit $rc: $(cat "$tmp/out")"
grep -q 'shell-median	100.000	shell-spread	0.000	core-median	120.000	allowed	20.000	within' "$tmp/out" \
  || fail "judge, core at the floor: wrong row: $(cat "$tmp/out")"
run_h judge "$tmp/tight.ms" "$tmp/pastfloor.ms"
[ "$rc" = 1 ] || fail "judge, core past the floor: exit $rc, want 1: $(cat "$tmp/out")"
grep -q 'allowed	20.000	slower' "$tmp/out" || fail "judge, core past the floor: wrong row: $(cat "$tmp/out")"
for bad in x -1 1e3 .5 ''; do
  printf '%s\n' 10 "$bad" 11 >"$tmp/bad.ms"
  run_h judge "$tmp/shell.ms" "$tmp/bad.ms"
  [ "$rc" = 5 ] || fail "judge, malformed sample '$bad': exit $rc, want 5"
done
: >"$tmp/none.ms"
run_h judge "$tmp/none.ms" "$tmp/shell.ms"
[ "$rc" = 5 ] || fail "judge, no samples: exit $rc, want 5"
cp "$tmp/shell.ms" "$tmp/unread.ms"
chmod 000 "$tmp/unread.ms"
if hermetic_access_denied r "$tmp/unread.ms"; then
  run_h judge "$tmp/shell.ms" "$tmp/unread.ms"
  [ "$rc" = 5 ] || fail "judge, an unreadable sample file: exit $rc, want 5"
  grep -q "cannot read $tmp/unread.ms" "$tmp/err" || fail "judge, an unreadable sample file: not reported: $(cat "$tmp/err")"
fi

# --- the speed check, measured on this runner: a fixture hook slower than
# its shell original fails, and one whose status differs fails without being
# judged on its time. A faster one passes under check below.
hook_slice "$r" slow "$original" "sleep 0.02; $original"
run_h speed --root "$r" "$r/core/compare/slow"
[ "$rc" = 1 ] || fail "speed, slower hook: exit $rc, want 1: $(cat "$tmp/out" "$tmp/err")"
grep -q 'slow/words	.*slower' "$tmp/out" || fail "speed, slower hook: no slower row: $(cat "$tmp/out")"
# A case judged slower is measured again, three measurements in all, and
# fails only when each one is slower: a burst of load on a shared runner lands
# on one measurement, a slower core on every one.
[ "$(grep -c 'slow/words	.*slower' "$tmp/out")" = 3 ] || fail "speed, slower hook: not judged slower three times: $(cat "$tmp/out")"
: >"$tmp/burst.calls"
: >"$tmp/burst.shell"
# Both sides count their calls, so they differ only in the first
# measurement's sleep (its warm-up and timed runs: the first 22 calls).
hook_slice "$r" burst "echo >>'$tmp/burst.shell'; [ \$((\$(wc -l <'$tmp/burst.shell'))) -gt 0 ] || sleep 0.02; $original" \
  "echo >>'$tmp/burst.calls'; [ \$((\$(wc -l <'$tmp/burst.calls'))) -gt 22 ] || sleep 0.02; $original"
run_h speed --root "$r" "$r/core/compare/burst"
[ "$rc" = 0 ] || fail "speed, a core slower on its first measurement alone: exit $rc: $(cat "$tmp/out" "$tmp/err")"
grep -q 'burst/words	.*slower' "$tmp/out" || fail "speed, a burst: the first measurement was not judged slower: $(cat "$tmp/out")"
grep -Eq 'burst/words	.*	(within|faster)$' "$tmp/out" || fail "speed, a burst: no passing measurement: $(cat "$tmp/out")"
grep -q 'burst/words: slower on measurement 1 of 3, measuring again' "$tmp/err" \
  || fail "speed, a burst: the measuring again was not said: $(cat "$tmp/err")"
hook_slice "$r" broken "$original" 'exit 1'
run_h speed --root "$r" "$r/core/compare/broken"
[ "$rc" = 1 ] || fail "speed, a core failing fast: exit $rc, want 1: $(cat "$tmp/out" "$tmp/err")"
grep -q 'status differs' "$tmp/err" || fail "speed, a core failing fast: not reported: $(cat "$tmp/err")"
grep -q 'broken/words' "$tmp/out" && fail "speed, a core failing fast: its time was judged: $(cat "$tmp/out")"
# Each side runs the fixed run count plus the one warm-up, the two sides in
# turns; the verdict on two equal sides is noise, so only the order is
# checked, a measurement taken again repeating it whole.
hook_slice "$r" count "echo s >>'$tmp/order'; $original" "echo c >>'$tmp/order'; $original"
run_h speed --root "$r" "$r/core/compare/count"
want_order=''
i=0
while [ "$i" -lt 22 ]; do
  want_order="${want_order}sc"
  i=$((i + 1))
done
got_order=$(tr -d '\n' <"$tmp/order")
case $got_order in
  "$want_order" | "$want_order$want_order" | "$want_order$want_order$want_order") ;;
  *) fail "speed: the sides did not run 22 times each in turns: $got_order" ;;
esac
# A core that fails only after its first call is caught too.
hook_slice "$r" flaky "$original" "if [ -e '$tmp/flaky.ran' ]; then exit 1; fi; : >'$tmp/flaky.ran'; $original"
run_h speed --root "$r" "$r/core/compare/flaky"
[ "$rc" = 1 ] || fail "speed, a core failing after its first call: exit $rc, want 1"
grep -q 'status differs' "$tmp/err" || fail "speed, a core failing after its first call: not reported: $(cat "$tmp/err")"
# An awk failing while it holds the statuses to the shell's first fails
# closed rather than letting the case be timed.
hook_slice "$r" awkfail "$original" "$original"
put "$tmp/brokenawk/awk" "case \" \$* \" in *' -v w='*) exit 2 ;; esac; exec '$(command -v awk)' \"\$@\""
PATH="$tmp/brokenawk:$PATH" run_h speed --root "$r" "$r/core/compare/awkfail"
[ "$rc" = 5 ] || fail "speed, an awk failing on the status check: exit $rc, want 5: $(cat "$tmp/out" "$tmp/err")"
grep -q 'cannot read .*timings' "$tmp/err" || fail "speed, an awk failing on the status check: not reported: $(cat "$tmp/err")"
# So is one failing only on its first call, the discarded warm-up.
hook_slice "$r" warm "$original" "if [ ! -e '$tmp/warm.ran' ]; then : >'$tmp/warm.ran'; exit 3; fi; $original"
run_h speed --root "$r" "$r/core/compare/warm"
[ "$rc" = 1 ] || fail "speed, a core failing on its warm-up call: exit $rc, want 1"
grep -q 'status differs' "$tmp/err" || fail "speed, a core failing on its warm-up call: not reported: $(cat "$tmp/err")"

# --- check compares every slice under core/compare/ and times each hook
# slice; a slow script slice is never timed.
cr=$tmp/check
slice "$cr" same script "$original" "$original"
hook_slice "$cr" fast "sleep 0.02; $original" "$original"
slice "$cr" slowscript script "$original" "sleep 0.05; $original"
for s in same fast slowscript; do
  run_h record --root "$cr" "$cr/core/compare/$s"
  [ "$rc" = 0 ] || fail "record $s for check: exit $rc: $(cat "$tmp/err")"
done
run_h check --root "$cr"
[ "$rc" = 0 ] || fail "check, passing slices: exit $rc: $(cat "$tmp/out" "$tmp/err")"
grep -q '3 slice(s)' "$tmp/out" || fail "check, passing slices: no count: $(cat "$tmp/out")"
grep -q 'fast/words	.*faster' "$tmp/out" || fail "check: the hook slice was not timed: $(cat "$tmp/out")"
grep -q 'slowscript/' "$tmp/out" && fail "check: a script slice was timed: $(cat "$tmp/out")"
put "$cr/fx/fast/core.sh" "sleep 0.02; $original"
put "$cr/fx/fast/shell.sh" "$original"
# One measurement is enough to see check fail on it, and keeps the suite short.
PLANWRIGHT_CORE_COMPARE_MEASUREMENTS=1 run_h check --root "$cr"
[ "$rc" = 1 ] || fail "check, a slower hook slice: exit $rc, want 1"
[ "$(grep -c 'fast/words	.*slower' "$tmp/out")" = 1 ] || fail "check, a slower hook slice: not one slower row: $(cat "$tmp/out")"
rm -r "$cr/core/compare/fast"
printf 'stale\n' >"$cr/core/compare/same/comparison.tsv"
mkdir -p "$cr/core/compare/aaa-stray/cases/x"
run_h check --root "$cr"
[ "$rc" = 5 ] || fail "check, a directory with no slice.conf beside a stale slice: exit $rc, want 5"
grep -q 'aaa-stray: a directory with no slice.conf' "$tmp/err" || fail "check, no slice.conf: not reported: $(cat "$tmp/err")"
# A slice.conf that is a dangling symlink is named as a symlink, not as absent.
ln -s missing "$cr/core/compare/aaa-stray/slice.conf"
run_h check --root "$cr"
[ "$rc" = 5 ] || fail "check, a dangling slice.conf symlink: exit $rc, want 5"
grep -q 'aaa-stray: slice.conf is a symlink' "$tmp/err" || fail "check, a dangling slice.conf symlink: not named: $(cat "$tmp/err")"
# A slice whose own check fails closed outranks a stale slice sorting before
# it, so the highest code wins rather than the first.
rm -r "$cr/core/compare/aaa-stray"
mkdir -p "$cr/core/compare/zzz-bad/cases/x"
printf 'kind=daemon\n' >"$cr/core/compare/zzz-bad/slice.conf"
run_h check --root "$cr"
[ "$rc" = 5 ] || fail "check, a malformed slice after a stale one: exit $rc, want 5: $(cat "$tmp/err")"
grep -q 'zzz-bad/slice.conf: kind must be' "$tmp/err" || fail "check, a malformed slice: not reported: $(cat "$tmp/err")"
rm -r "$cr/core/compare/zzz-bad"
mkdir -p "$tmp/empty"
run_h check --root "$tmp/empty"
[ "$rc" = 0 ] || fail "check, no slices: exit $rc: $(cat "$tmp/err")"
grep -q '0 slice(s)' "$tmp/out" || fail "check, no slices: no count: $(cat "$tmp/out")"
# An unlistable core/compare/ fails rather than passing with zero slices
# (root reads it regardless, so the case needs another user).
if [ "$(id -u)" != 0 ]; then
  mkdir -p "$tmp/unlistable/core/compare/x"
  for mode in 0300 0600; do
    chmod "$mode" "$tmp/unlistable/core/compare"
    run_h check --root "$tmp/unlistable"
    chmod 0700 "$tmp/unlistable/core/compare"
    [ "$rc" = 5 ] || fail "check, a core/compare/ of mode $mode: exit $rc, want 5"
    grep -q 'cannot list' "$tmp/err" || fail "check, a core/compare/ of mode $mode: not reported: $(cat "$tmp/err")"
  done
fi
# So does a core/compare that is not a directory, or a dot-named slice.
mkdir -p "$tmp/notdir/core" "$tmp/dangling/core" "$tmp/dotslice/core/compare/.wip/cases/x" \
  "$tmp/dotdotslice/core/compare/..wip/cases/x"
: >"$tmp/notdir/core/compare"
ln -s gone "$tmp/dangling/core/compare"
for d in notdir dangling dotslice dotdotslice; do
  run_h check --root "$tmp/$d"
  [ "$rc" = 5 ] || fail "check, $d core/compare: exit $rc, want 5"
done
# An entry beside a passing slice that is not a directory of its own fails
# check rather than being skipped (a file, a dangling symlink) or followed (a
# symlink to a slice that would pass); one check names them all.
er=$tmp/entries
slice "$er" good script "$original" "$original"
run_h record --root "$er" "$er/core/compare/good"
[ "$rc" = 0 ] || fail "record good for the entry cases: exit $rc: $(cat "$tmp/err")"
mkdir -p "$tmp/entries-outside"
cp -R "$er/core/compare/good" "$tmp/entries-outside/linked"
: >"$er/core/compare/file"
ln -s gone "$er/core/compare/dangling"
ln -s "$tmp/entries-outside/linked" "$er/core/compare/linked"
run_h check --root "$er"
[ "$rc" = 5 ] || fail "check, entries that are no directory of their own: exit $rc, want 5: $(cat "$tmp/out" "$tmp/err")"
for want in 'file: not a directory' 'dangling: a symlink' 'linked: a symlink'; do
  grep -q "core/compare/$want" "$tmp/err" \
    || fail "check, the core/compare entry ${want%%:*}: not reported: $(cat "$tmp/err")"
done
# A hook slice whose comparison fails is not timed.
hr=$tmp/hookfail
hook_slice "$hr" hf "$original" 'echo different'
run_h record --root "$hr" "$hr/core/compare/hf"
run_h check --root "$hr"
[ "$rc" = 1 ] || fail "check, a hook slice that differs: exit $rc, want 1"
grep -q 'hf: speed not checked' "$tmp/err" || fail "check, a hook slice that differs: not reported: $(cat "$tmp/err")"
grep -q 'hf/words	' "$tmp/out" && fail "check, a hook slice that differs: it was timed: $(cat "$tmp/out")"
# A slice whose own check is stopped while the harness runs on is a harness
# failure, named, not the harness stopped: the runner's perl kills its
# parent, the slice's subshell.
kr=$tmp/killedcheck
slice "$kr" ok script "$original" "$original"
run_h record --root "$kr" "$kr/core/compare/ok"
put "$tmp/killperl/perl" "if [ \"\$1\" = -e ]; then kill -KILL \"\$PPID\"; exit 0; fi; exec '$(command -v perl)' \"\$@\""
PATH="$tmp/killperl:$PATH" run_h check --root "$kr"
[ "$rc" = 5 ] || fail "check, a slice whose check was stopped: exit $rc, want 5: $(cat "$tmp/err")"
grep -q 'core/compare/ok: its check was stopped (exit 137)' "$tmp/err" \
  || fail "check, a slice whose check was stopped: not reported: $(cat "$tmp/err")"
# A core/compare, or a core, that is a symlink is refused rather than listed,
# even when it leads to slices that pass: followed, a tree outside the root
# would run as its slices.
run_h check --root "$kr"
[ "$rc" = 0 ] || fail "check, the symlinked core/compare baseline: exit $rc, want 0: $(cat "$tmp/err")"
mkdir -p "$tmp/linkedcompare/core" "$tmp/linkedcore"
ln -s "$kr/core/compare" "$tmp/linkedcompare/core/compare"
ln -s "$kr/core" "$tmp/linkedcore/core"
cp -R "$kr/fx" "$tmp/linkedcompare/fx"
cp -R "$kr/fx" "$tmp/linkedcore/fx"
for want in linkedcompare/core/compare linkedcore/core; do
  run_h check --root "$tmp/${want%%/*}"
  [ "$rc" = 5 ] || fail "check, a $want that is a symlink: exit $rc, want 5: $(cat "$tmp/out" "$tmp/err")"
  grep -q "$want is a symlink" "$tmp/err" || fail "check, a $want that is a symlink: not reported: $(cat "$tmp/err")"
done

# --- a root of / or of no directory is refused.
run_h check --root /
[ "$rc" = 5 ] || fail "check, root /: exit $rc, want 5"
grep -q 'may not be /' "$tmp/err" || fail "check, root /: not reported: $(cat "$tmp/err")"
run_h check --root "$tmp/nonexistent"
[ "$rc" = 5 ] || fail "check, a root that is no directory: exit $rc, want 5"
grep -q -- "--root $tmp/nonexistent is not a directory" "$tmp/err" \
  || fail "check, a root that is no directory: the path is not named: $(cat "$tmp/err")"
# A root of - names a directory called -, never the previous directory, which
# cd would also print, giving a two-line root that checks nothing.
mkdir -p "$tmp/dashcwd/-"
rc=0
(cd "$tmp/dashcwd" && OLDPWD=$tmp/notdir "$H" check --root -) >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "check, root -: exit $rc, want 0: $(cat "$tmp/out" "$tmp/err")"
grep -q -- '/dashcwd/-, so there is no slice to check' "$tmp/err" \
  || fail "check, root -: not the directory called -: $(cat "$tmp/out" "$tmp/err")"

# --- the timeout must be a positive whole number of at most five digits.
for t in 0 01 abc -1 100000 ''; do
  PLANWRIGHT_CORE_COMPARE_TIMEOUT=$t run_h judge "$tmp/shell.ms" "$tmp/shell.ms"
  [ "$rc" = 5 ] || fail "timeout $t: exit $rc, want 5"
done
PLANWRIGHT_CORE_COMPARE_TIMEOUT=99999 run_h judge "$tmp/shell.ms" "$tmp/shell.ms"
[ "$rc" = 0 ] || fail "timeout 99999: exit $rc, want 0: $(cat "$tmp/err")"
# --- so must the measurement count, of one digit.
for m in 0 01 abc -1 10 ''; do
  PLANWRIGHT_CORE_COMPARE_MEASUREMENTS=$m run_h judge "$tmp/shell.ms" "$tmp/shell.ms"
  [ "$rc" = 5 ] || fail "measurements $m: exit $rc, want 5"
done
PLANWRIGHT_CORE_COMPARE_MEASUREMENTS=9 run_h judge "$tmp/shell.ms" "$tmp/shell.ms"
[ "$rc" = 0 ] || fail "measurements 9: exit $rc, want 0: $(cat "$tmp/err")"
run_h record --root "$r" "$tmp/shell.ms"
[ "$rc" = 5 ] || fail "record, a slice argument that is no directory: exit $rc, want 5"

# --- error kinds take the first kinds line that matches.
slice "$r" kinds2 script 'if [ $# -eq 0 ]; then echo "usage: an error" >&2; exit 2; fi
echo "got $# $*"' 'if [ $# -eq 0 ]; then echo "an error" >&2; exit 2; fi
echo "got $# $*"'
printf 'first\t^usage:\nsecond\terror\n' >"$r/core/compare/kinds2/kinds"
run_h record --root "$r" "$r/core/compare/kinds2"
grep -q '^no-args	2	first	.*	2	second	.*	differs:error-kind$' "$r/core/compare/kinds2/comparison.tsv" \
  || fail "kinds: not the first matching line: $(cat "$r/core/compare/kinds2/comparison.tsv")"

# --- a malformed slice fails closed.
m=$tmp/malformed
b=$m/core/compare/bad
# conf <line>...: rewrite the bad slice's slice.conf.
conf() { printf '%s\n' "$@" >"$b/slice.conf"; }
expect5() {
  run_h record --root "$m" "$b"
  [ "$rc" = 5 ] || fail "record, $1: exit $rc, want 5: $(cat "$tmp/err")"
}
slice "$m" bad script "$original" "$original"
ln -s shell.sh "$m/fx/bad/alias.sh"
put "$tmp/outside/x.sh" "$original"
ln -s "$tmp/outside" "$m/fx/linkdir"
printf '#!/nonexistent/interpreter\n' >"$m/fx/bad/noexec1.sh"
printf '#!/nonexistent/interpreter\n' >"$m/fx/bad/noexec2.sh"
chmod +x "$m/fx/bad/noexec1.sh" "$m/fx/bad/noexec2.sh"
printf 'echo plain\n' >"$m/fx/bad/plain.sh"
# Each refusal is named, so a later check failing on the same input cannot
# stand in for the one under test.
for p in ../fx/bad/shell.sh /bin/sh ./fx/bad/shell.sh fx/../fx/bad/shell.sh; do
  conf kind=script "shell=$p" core=fx/bad/core.sh
  expect5 "a path $p"
  grep -q 'must be a path inside the root' "$tmp/err" || fail "record, a path $p: wrong reason: $(cat "$tmp/err")"
done
conf kind=script shell=fx/bad/plain.sh core=fx/bad/core.sh
expect5 "a file that is not executable"
grep -q 'plain.sh is not an executable file' "$tmp/err" || fail "record, a file that is not executable: wrong reason: $(cat "$tmp/err")"
conf kind=script shell=fx/bad/alias.sh core=fx/bad/core.sh
expect5 "a command that is a symlink"
conf kind=script shell=fx/linkdir/x.sh core=fx/bad/core.sh
expect5 "a command reached through a symlinked directory outside the root"
grep -q 'resolves outside the root' "$tmp/err" || fail "record, a symlinked directory: wrong reason: $(cat "$tmp/err")"
conf kind=script shell=fx/bad/noexec1.sh core=fx/bad/noexec2.sh
expect5 "two sides that cannot start"
grep -q 'cannot run' "$tmp/err" || fail "record, sides that cannot start: not reported: $(cat "$tmp/err")"
conf kind=script shell=fx/bad/shell.sh core=fx/bad/noexec1.sh
expect5 "a core that cannot start"
grep -q 'cannot run' "$tmp/err" || fail "record, a core that cannot start: not reported: $(cat "$tmp/err")"
conf kind=script shell=fx/bad/shell.sh core=fx/bad/core.sh
mkdir "$b/cases/$(printf 'ok\nx')"
expect5 "a case name holding a newline"
grep -q 'case name ok?x is not' "$tmp/err" || fail "record, a case name holding a newline: not shown on one line: $(cat "$tmp/err")"
rm -r "$b/cases/$(printf 'ok\nx')"
conf kind=script shell=fx/bad/shell.sh
expect5 "no core key"
conf kind=script shell=fx/bad/shell.sh core=fx/bad/shell.sh
expect5 "shell and core naming the same command"
conf kind=daemon shell=fx/bad/shell.sh core=fx/bad/core.sh
expect5 "an unknown kind"
# The repeat names the same command, so only the repeat itself is wrong.
conf kind=script shell=fx/bad/shell.sh core=fx/bad/core.sh shell=fx/bad/shell.sh
expect5 "a repeated key"
grep -q 'shell is repeated' "$tmp/err" || fail "record, a repeated key: not reported: $(cat "$tmp/err")"
conf kind=script shell=fx/bad/shell.sh core=fx/bad/core.sh junk
expect5 "a line that is not key=value"
grep -q 'not a key=value line: junk' "$tmp/err" || fail "record, a line that is not key=value: not reported: $(cat "$tmp/err")"
conf kind=script shell=fx/bad/shell.sh core=fx/bad/core.sh pass=PLANWRIGHT_A-B
expect5 "pass holding a character outside a variable name"
grep -q 'pass is variable names separated by spaces' "$tmp/err" \
  || fail "record, pass holding a -: not reported: $(cat "$tmp/err")"
for v in PATH PLANWRIGHT_ROOT LD_PRELOAD BASH_ENV PLANWRIGHT_lower CLAUDE_; do
  conf kind=script shell=fx/bad/shell.sh core=fx/bad/core.sh "pass=PLANWRIGHT_OK $v"
  expect5 "pass naming $v"
done
conf kind=script shell=fx/bad/shell.sh core=fx/bad/core.sh
for k in other none Usage 1usage; do
  printf '%s\t^x\n' "$k" >"$b/kinds"
  expect5 "a kind named $k"
  grep -q "kinds: $k is not a kind name" "$tmp/err" || fail "record, a kind named $k: not reported: $(cat "$tmp/err")"
done
rm "$b/kinds"
mkdir "$b/kinds"
expect5 "a kinds that is a directory"
grep -q 'kinds: unreadable' "$tmp/err" || fail "record, a kinds that is a directory: not reported: $(cat "$tmp/err")"
rmdir "$b/kinds"
ln -s missing "$b/kinds"
expect5 "a kinds that is a dangling symlink"
grep -q 'kinds is a symlink' "$tmp/err" || fail "record, a dangling kinds: not reported: $(cat "$tmp/err")"
rm "$b/kinds"
printf 'usage\t(\n' >"$b/kinds"
expect5 "a kinds pattern that is not a valid ERE"
# A grep that repeats the bad pattern in its error, as busybox's does, does
# not carry the pattern's control bytes to stderr.
put "$tmp/noisygrep/grep" "printf \"grep: bad regex '%s'\\\\n\" \"\$3\" >&2; exit 2"
printf 'usage\tx\033[31m\n' >"$b/kinds"
PATH="$tmp/noisygrep:$PATH" expect5 "a kinds pattern grep rejects noisily"
grep -q "usage's pattern is not a valid ERE" "$tmp/err" || fail "record, a noisy grep: not reported: $(cat "$tmp/err")"
if LC_ALL=C grep -q "$(printf '\033')" "$tmp/err"; then
  fail "record, a noisy grep: a control byte from kinds reached stderr"
fi
# A grep that fails while matching a side's stderr fails closed rather than
# reading as no match (the pattern check, on the one-line file, passes).
# shellcheck disable=SC2016 # expanded by the stub, not here
put "$tmp/brokengrep/grep" 'case $4 in */one-line) exit 1 ;; esac; exit 2'
printf 'usage\t^usage:\n' >"$b/kinds"
PATH="$tmp/brokengrep:$PATH" expect5 "a grep failing on a side's stderr"
grep -q "grep failed matching the shell's stderr" "$tmp/err" \
  || fail "record, a grep failing on stderr: not reported: $(cat "$tmp/err")"
printf 'usage\n' >"$b/kinds"
expect5 "a kinds line with no pattern"
printf '\t^usage:\n' >"$b/kinds"
expect5 "a kinds line with no kind name"
printf 'usage\t^usage:\n' >"$b/kinds"
cp -R "$b" "$m/core/compare/Bad"
run_h record --root "$m" "$m/core/compare/Bad"
[ "$rc" = 5 ] || fail "record, a slice directory name with an uppercase letter: exit $rc, want 5"
grep -q 'slice directory name Bad is not' "$tmp/err" || fail "record, slice name Bad: not reported: $(cat "$tmp/err")"
mv "$b/cases" "$m/cases.saved"
expect5 "no cases/ directory"
mkdir "$b/cases"
expect5 "an empty cases/ directory"
rmdir "$b/cases"
mv "$m/cases.saved" "$b/cases"
printf 'usage\t^usage:\n' >"$b/kinds"
printf 'kind=script\nbad\033[31mkey=1\n' >"$b/slice.conf"
expect5 "an unknown key"
grep -q 'unknown key bad' "$tmp/err" || fail "record, an unknown key: not reported: $(cat "$tmp/err")"
if LC_ALL=C grep -q "$(printf '\033')" "$tmp/err"; then
  fail "record, an unknown key: a control byte from slice.conf reached stderr"
fi
# A case input present but unusable fails rather than running as if absent.
conf kind=script shell=fx/bad/shell.sh core=fx/bad/core.sh
mv "$b/cases/words/args" "$m/args.saved"
expect5 "a case with no args file"
ln -s missing "$b/cases/words/args"
expect5 "a case whose args is a dangling symlink"
rm "$b/cases/words/args"
mv "$m/args.saved" "$b/cases/words/args"
mkdir "$b/cases/words/stdin"
expect5 "a stdin that is a directory"
rmdir "$b/cases/words/stdin"
: >"$b/cases/words/files"
expect5 "a files/ that is not a directory"
grep -q 'words: files is not a directory' "$tmp/err" \
  || fail "record, a files/ that is not a directory: not reported: $(cat "$tmp/err")"
rm "$b/cases/words/files"
for f in stdin files; do
  ln -s missing "$b/cases/words/$f"
  expect5 "a case whose $f is a dangling symlink"
  rm "$b/cases/words/$f"
done
for c in .hidden ..hidden; do
  mkdir "$b/cases/$c"
  expect5 "a case named $c"
  rmdir "$b/cases/$c"
done
# A cases/ entry that is not a directory of its own fails the slice rather
# than being skipped (a file, a dangling symlink) or followed (a symlink to a
# case).
: >"$b/cases/stray"
expect5 "a cases/ entry that is a file"
grep -q 'case stray is not a directory' "$tmp/err" \
  || fail "record, a cases/ entry that is a file: not reported: $(cat "$tmp/err")"
rm "$b/cases/stray"
for target in gone words; do
  ln -s "$target" "$b/cases/stray"
  expect5 "a cases/ entry that is a symlink to $target"
  grep -q 'case stray is a symlink' "$tmp/err" \
    || fail "record, a cases/ entry that is a symlink to $target: not reported: $(cat "$tmp/err")"
  rm "$b/cases/stray"
done
if [ "$(id -u)" != 0 ]; then
  chmod 0600 "$b/cases/words"
  expect5 "a case directory that cannot be entered"
  chmod 0700 "$b/cases/words"
  grep -q 'cannot enter case words' "$tmp/err" \
    || fail "record, a case directory that cannot be entered: not reported: $(cat "$tmp/err")"
  chmod 0600 "$b"
  expect5 "a slice directory that cannot be entered"
  chmod 0700 "$b"
  grep -q "cannot enter $b" "$tmp/err" \
    || fail "record, a slice directory that cannot be entered: not reported: $(cat "$tmp/err")"
fi
chmod 0500 "$b"
if hermetic_access_denied w "$b"; then
  expect5 "a slice directory that cannot be written"
  grep -q 'cannot write in' "$tmp/err" \
    || fail "record, a slice directory that cannot be written: not reported: $(cat "$tmp/err")"
fi
chmod 0700 "$b"
# A write that fails once the partial file exists, after writing part of it,
# leaves none behind and the committed file as it was.
printf 'committed\n' >"$b/comparison.tsv"
# shellcheck disable=SC2016 # expanded by the stub, not here
put "$tmp/failcp/cp" 'printf partial >"$2"; exit 1'
PATH="$tmp/failcp:$PATH" expect5 "a comparison.tsv whose copy fails"
grep -q 'cannot write .*comparison.tsv' "$tmp/err" || fail "record, a failing copy: not reported: $(cat "$tmp/err")"
for f in "$b"/.comparison.*; do
  [ ! -e "$f" ] || fail "record, a failing copy: a partial file was left: $f"
done
[ "$(cat "$b/comparison.tsv")" = committed ] \
  || fail "record, a failing copy: the committed comparison.tsv changed: $(cat "$b/comparison.tsv")"
rm "$b/comparison.tsv"
mv "$b/slice.conf" "$m/slice.conf.saved"
expect5 "a slice directory with no slice.conf"
grep -q 'bad: no readable slice.conf' "$tmp/err" || fail "record, no slice.conf: not reported: $(cat "$tmp/err")"
mv "$m/slice.conf.saved" "$b/slice.conf"
# An unreadable one is named as that input, not as a failed write or run.
chmod 000 "$b/cases/words/args"
if hermetic_access_denied r "$b/cases/words/args"; then
  expect5 "an args file that cannot be read"
  grep -q 'no readable args file' "$tmp/err" || fail "record, an unreadable args: not named: $(cat "$tmp/err")"
fi
chmod 644 "$b/cases/words/args"
: >"$b/cases/words/stdin"
chmod 000 "$b/cases/words/stdin"
if hermetic_access_denied r "$b/cases/words/stdin"; then
  expect5 "a stdin that cannot be read"
  grep -q 'stdin is not a readable file' "$tmp/err" || fail "record, an unreadable stdin: not named: $(cat "$tmp/err")"
fi
rm -f "$b/cases/words/stdin"
# Every slice input is refused as a symbolic link, even one to a usable
# target beside it, as cases and slices are: followed, a link could print a
# host file into the comparison or copy a tree from outside the root.
conf kind=script shell=fx/bad/shell.sh core=fx/bad/core.sh
: >"$b/cases/words/stdin"
mkdir "$b/cases/words/files"
run_h record --root "$m" "$b"
[ "$rc" = 0 ] || fail "record, the symlinked inputs' baseline: exit $rc, want 0: $(cat "$tmp/err")"
# linked <cmd> <path> <label> <named>: <path> moved aside and replaced by a
# symlink to it, so only the link is wrong; <cmd> wants exit 5 naming it.
linked() {
  mv "$2" "$2.real"
  ln -s "${2##*/}.real" "$2"
  run_h "$1" --root "$m" "$b"
  [ "$rc" = 5 ] || fail "$1, $3 that is a symlink: exit $rc, want 5: $(cat "$tmp/err")"
  grep -q "$4 is a symlink" "$tmp/err" || fail "$1, $3 that is a symlink: not reported: $(cat "$tmp/err")"
  rm "$2"
  mv "$2.real" "$2"
}
linked record "$b/slice.conf" "a slice.conf" "bad: slice.conf"
linked record "$b/kinds" "a kinds" "bad: kinds"
linked record "$b/cases" "a cases/" "bad: cases"
linked record "$b/cases/words/args" "an args" "bad/words: args"
linked record "$b/cases/words/stdin" "a stdin" "bad/words: stdin"
linked record "$b/cases/words/files" "a files/" "bad/words: files"
linked record "$b/comparison.tsv" "a comparison.tsv" "bad: comparison.tsv"
linked compare "$b/comparison.tsv" "a comparison.tsv" "bad: comparison.tsv"
linked speed "$b/cases/no-args/args" "an args" "bad/no-args: args"
# A named slice directory that is itself a symlink is refused, as check
# refuses one, even with a trailing / or /. (which would test as its target):
# followed, a tree from anywhere would run as the slice and take its write.
ln -s bad "$m/core/compare/bad-link"
for c in record compare speed; do
  for arg in "$m/core/compare/bad-link" "$m/core/compare/bad-link/" "$m/core/compare/bad-link/." "$m/core/compare/bad-link/./"; do
    run_h "$c" --root "$m" "$arg"
    [ "$rc" = 5 ] || fail "$c, a slice directory $arg that is a symlink: exit $rc, want 5: $(cat "$tmp/err")"
    grep -q 'core/compare/bad-link is a symlink' "$tmp/err" \
      || fail "$c, a slice directory $arg that is a symlink: not reported: $(cat "$tmp/err")"
  done
done
rm "$m/core/compare/bad-link"
rm -r "$b/cases/words/stdin" "$b/cases/words/files" "$b/comparison.tsv"

# --- usage.
run_h
[ "$rc" = 2 ] || fail "no arguments: exit $rc, want 2"
run_h frobnicate
[ "$rc" = 2 ] || fail "unknown command: exit $rc, want 2"
run_h record
[ "$rc" = 2 ] || fail "record with no slice: exit $rc, want 2"
run_h record --root
[ "$rc" = 2 ] || fail "record --root with no value: exit $rc, want 2"
run_h record --bogus "$r/core/compare/same"
[ "$rc" = 2 ] || fail "record with an unknown option: exit $rc, want 2"
run_h record --root "$r" "$r/core/compare/same" "$r/core/compare/same"
[ "$rc" = 2 ] || fail "record with two slices: exit $rc, want 2"
run_h check --root "$r" "$r/core/compare/same"
[ "$rc" = 2 ] || fail "check with a slice argument: exit $rc, want 2"
run_h judge "$tmp/shell.ms"
[ "$rc" = 2 ] || fail "judge with one file: exit $rc, want 2"
run_h --help
[ "$rc" = 0 ] || fail "--help: exit $rc, want 0"
grep -q '^usage: core-compare.sh record' "$tmp/out" || fail "--help: no usage on stdout: $(cat "$tmp/out")"

# --- a case of several calls: the transcript names each call and its exit,
# hands a lock token on, and holds no time or token of the run.
calls="$tmp/calls"
mkdir -p "$calls/root/scripts" "$calls/cwd"
cat >"$calls/root/scripts/side.sh" <<'EOF'
#!/bin/sh
mkdir -p "$PLANWRIGHT_FLEET_STATE_DIR"
case $1 in
  lock) echo detached-77-1 ;;
  unlock) [ "$2" = detached-77-1 ] ;;
  add) printf '%s\t%s\n' "$(date +%s)" "$2" >>"$PLANWRIGHT_FLEET_STATE_DIR/registry" ;;
  count) echo $# ;;
esac
EOF
chmod +x "$calls/root/scripts/side.sh"
printf '# a comment\nlock\nunlock @TOKEN@\nunlock other\nadd w1\ncount @EMPTY@ *\n' >"$calls/stdin"
rc=0
(cd "$calls/cwd" && PLANWRIGHT_ROOT="$calls/root" "$REPO_ROOT/scripts/core-compare-calls.sh" scripts/side.sh) \
  <"$calls/stdin" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "a case of several calls: exit $rc: $(cat "$tmp/err")"
printf '%s\n' '> lock' '@TOKEN@' 'exit 0' '> unlock @TOKEN@' 'exit 0' '> unlock other' 'exit 1' \
  '> add w1' 'exit 0' '> count @EMPTY@ *' '3' 'exit 0' '-- registry' '@TIME@	w1' >"$tmp/want"
cmp -s "$tmp/want" "$tmp/out" || fail "a case of several calls: $(diff "$tmp/want" "$tmp/out")"
for bad in '' '--repo' 'scripts/absent.sh' 'scripts/side.sh extra'; do
  rc=0
  # shellcheck disable=SC2086 # the words are the arguments
  (cd "$calls/cwd" && PLANWRIGHT_ROOT="$calls/root" "$REPO_ROOT/scripts/core-compare-calls.sh" $bad) \
    <"$calls/stdin" >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 2 ] || fail "the call driver given '$bad': exit $rc, want 2"
done

echo "PASS: test-core-compare"
