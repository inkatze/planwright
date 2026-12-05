#!/bin/bash
# Tests for scripts/core-compare.sh, the side-by-side comparison and hook
# speed harness (core-rewrite REQ-H1.7, REQ-H1.8). The suite runs on every
# platform of the CI matrix, so the speed cases here run on each of them.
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
REPO_ROOT=$(cd "$here/.." && pwd)
H="$REPO_ROOT/scripts/core-compare.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$H" ] || fail "scripts/core-compare.sh missing or not executable"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-core-compare.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT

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

# The shell original every script fixture is held against: prints its
# arguments; with none, a usage error on stderr and exit 2.
original='if [ $# -eq 0 ]; then echo "usage: orig <word>..." >&2; exit 2; fi
echo "got $*"'

# slice <root> <name> <kind> <core body>: a slice whose shell original is
# $original, with two cases (one with arguments, one without) and a kinds
# file naming the usage error.
slice() {
  d=$1/core/compare/$2
  mkdir -p "$d/cases/words" "$d/cases/no-args"
  put "$1/fx/$2/shell.sh" "$original"
  put "$1/fx/$2/core.sh" "$4"
  printf 'kind=%s\nshell=fx/%s/shell.sh\ncore=fx/%s/core.sh\n' "$3" "$2" "$2" >"$d/slice.conf"
  printf 'alpha\nbeta gamma\n' >"$d/cases/words/args"
  : >"$d/cases/no-args/args"
  printf 'usage\t^usage:\n' >"$d/kinds"
}

r=$tmp/root

# --- a core version that matches its shell original passes, and record
# writes the comparison file.
slice "$r" same script "$original"
run_h record --root "$r" "$r/core/compare/same"
[ "$rc" = 0 ] || fail "record, matching core: exit $rc: $(cat "$tmp/err")"
[ -f "$r/core/compare/same/comparison.tsv" ] || fail "record wrote no comparison.tsv"
grep -q '^words	0	none	' "$r/core/compare/same/comparison.tsv" \
  || fail "comparison.tsv has no row for the words case: $(cat "$r/core/compare/same/comparison.tsv")"
grep -q '^no-args	2	usage	.*	same$' "$r/core/compare/same/comparison.tsv" \
  || fail "comparison.tsv has no same row for the no-args case: $(cat "$r/core/compare/same/comparison.tsv")"
cp "$r/core/compare/same/comparison.tsv" "$tmp/first.tsv"
run_h record --root "$r" "$r/core/compare/same"
cmp -s "$tmp/first.tsv" "$r/core/compare/same/comparison.tsv" || fail "a second record changed comparison.tsv"
run_h compare --root "$r" "$r/core/compare/same"
[ "$rc" = 0 ] || fail "compare, matching core: exit $rc: $(cat "$tmp/err")"

# --- a core version differing in output, error kind or exit code fails, and
# the report names the case and the field.
slice "$r" output script 'if [ $# -eq 0 ]; then echo "usage: orig <word>..." >&2; exit 2; fi
echo "got: $*"'
slice "$r" kind script 'if [ $# -eq 0 ]; then echo "error: no words" >&2; exit 2; fi
echo "got $*"'
slice "$r" exit script 'if [ $# -eq 0 ]; then echo "usage: orig <word>..." >&2; exit 3; fi
echo "got $*"'
for case in output:words:stdout kind:no-args:error-kind exit:no-args:exit; do
  s=${case%%:*}
  rest=${case#*:}
  run_h record --root "$r" "$r/core/compare/$s"
  [ "$rc" = 1 ] || fail "record, core differing in $s: exit $rc, want 1"
  grep -q "$s/${rest%%:*}: differs in ${rest#*:}" "$tmp/err" \
    || fail "record, core differing in $s: report does not name the case and field: $(cat "$tmp/err")"
  grep -q "differs:${rest#*:}\$" "$r/core/compare/$s/comparison.tsv" \
    || fail "record, core differing in $s: comparison.tsv carries no verdict: $(cat "$r/core/compare/$s/comparison.tsv")"
  run_h compare --root "$r" "$r/core/compare/$s"
  [ "$rc" = 1 ] || fail "compare, core differing in $s: exit $rc, want 1"
done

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
cp "$tmp/first.tsv" "$r/core/compare/same/comparison.tsv"

# --- output naming the run's own directories compares equal: both sides see
# the same placeholders, so the file regenerates on any machine.
# shellcheck disable=SC2016 # expanded by the fixture script, not here
slice "$r" paths script 'echo "$PWD $HOME"'
run_h record --root "$r" "$r/core/compare/paths"
[ "$rc" = 1 ] || fail "record, path-printing core: exit $rc, want 1 (the original prints words)"
# shellcheck disable=SC2016 # expanded by the fixture script, not here
put "$r/fx/paths/shell.sh" 'echo "$PWD $HOME"'
run_h record --root "$r" "$r/core/compare/paths"
[ "$rc" = 0 ] || fail "record, both sides printing their directories: exit $rc: $(cat "$tmp/err")"

# --- the speed judgement: fail only when the core's median exceeds the
# shell median by more than the shell samples' interquartile range.
printf '%s\n' 10 10 11 12 14 >"$tmp/shell.ms"
printf '%s\n' 12 13 13 13 13 >"$tmp/within.ms"
printf '%s\n' 13 14 14 14 15 >"$tmp/beyond.ms"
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
printf '%s\n' 10 x 11 >"$tmp/bad.ms"
run_h judge "$tmp/shell.ms" "$tmp/bad.ms"
[ "$rc" = 5 ] || fail "judge, malformed samples: exit $rc, want 5"

# --- the speed check, measured on this runner: a fixture hook slower than
# its shell original fails, a faster one passes. Hook fixtures keep one case,
# so the sleeps stay short.
slice "$r" slow hook "sleep 0.05; $original"
put "$r/fx/slow/shell.sh" "$original"
rm -r "$r/core/compare/slow/cases/no-args"
run_h speed --root "$r" "$r/core/compare/slow"
[ "$rc" = 1 ] || fail "speed, slower hook: exit $rc, want 1: $(cat "$tmp/out" "$tmp/err")"
grep -q 'slow/words	.*slower' "$tmp/out" || fail "speed, slower hook: no slower row: $(cat "$tmp/out")"
slice "$r" fast hook "$original"
put "$r/fx/fast/shell.sh" "sleep 0.05; $original"
rm -r "$r/core/compare/fast/cases/no-args"
run_h speed --root "$r" "$r/core/compare/fast"
[ "$rc" = 0 ] || fail "speed, faster hook: exit $rc: $(cat "$tmp/out" "$tmp/err")"
grep -q 'fast/words	.*faster' "$tmp/out" || fail "speed, faster hook: no faster row: $(cat "$tmp/out")"

# --- check runs every slice under core/compare/: the comparison for each,
# and the speed check for each hook slice.
c=$tmp/check
slice "$c" same script "$original"
slice "$c" fast hook "$original"
put "$c/fx/fast/shell.sh" "sleep 0.05; $original"
rm -r "$c/core/compare/fast/cases/no-args"
for s in same fast; do
  run_h record --root "$c" "$c/core/compare/$s"
  [ "$rc" = 0 ] || fail "record $s for check: exit $rc: $(cat "$tmp/err")"
done
run_h check --root "$c"
[ "$rc" = 0 ] || fail "check, passing slices: exit $rc: $(cat "$tmp/out" "$tmp/err")"
grep -q '2 slice(s)' "$tmp/out" || fail "check, passing slices: no count: $(cat "$tmp/out")"
put "$c/fx/fast/core.sh" "sleep 0.05; $original"
put "$c/fx/fast/shell.sh" "$original"
run_h check --root "$c"
[ "$rc" = 1 ] || fail "check, a slower hook slice: exit $rc, want 1"
mkdir -p "$tmp/empty"
run_h check --root "$tmp/empty"
[ "$rc" = 0 ] || fail "check, no slices: exit $rc: $(cat "$tmp/err")"
grep -q '0 slice(s)' "$tmp/out" || fail "check, no slices: no count: $(cat "$tmp/out")"

# --- this repository's own slices pass.
run_h check
[ "$rc" = 0 ] || fail "check, this repository: exit $rc: $(cat "$tmp/out" "$tmp/err")"

# --- a malformed slice fails closed, and usage errors exit 2.
m=$tmp/malformed
slice "$m" bad script "$original"
printf 'kind=script\nshell=../fx/bad/shell.sh\ncore=fx/bad/core.sh\n' >"$m/core/compare/bad/slice.conf"
run_h record --root "$m" "$m/core/compare/bad"
[ "$rc" = 5 ] || fail "record, a path leaving the root: exit $rc, want 5"
printf 'kind=script\nshell=fx/bad/shell.sh\n' >"$m/core/compare/bad/slice.conf"
run_h record --root "$m" "$m/core/compare/bad"
[ "$rc" = 5 ] || fail "record, no core key: exit $rc, want 5"
printf 'kind=daemon\nshell=fx/bad/shell.sh\ncore=fx/bad/core.sh\n' >"$m/core/compare/bad/slice.conf"
run_h record --root "$m" "$m/core/compare/bad"
[ "$rc" = 5 ] || fail "record, an unknown kind: exit $rc, want 5"
printf 'kind=script\nshell=fx/bad/shell.sh\ncore=fx/bad/core.sh\nshell=fx/bad/core.sh\n' >"$m/core/compare/bad/slice.conf"
run_h record --root "$m" "$m/core/compare/bad"
[ "$rc" = 5 ] || fail "record, a repeated key: exit $rc, want 5"
printf 'kind=script\nbad\033[31mkey=1\n' >"$m/core/compare/bad/slice.conf"
run_h record --root "$m" "$m/core/compare/bad"
[ "$rc" = 5 ] || fail "record, an unknown key: exit $rc, want 5"
grep -q 'unknown key bad' "$tmp/err" || fail "record, an unknown key: not reported: $(cat "$tmp/err")"
if LC_ALL=C grep -q "$(printf '\033')" "$tmp/err"; then
  fail "record, an unknown key: a control byte from slice.conf reached stderr"
fi
run_h
[ "$rc" = 2 ] || fail "no arguments: exit $rc, want 2"
run_h frobnicate
[ "$rc" = 2 ] || fail "unknown command: exit $rc, want 2"
run_h record
[ "$rc" = 2 ] || fail "record with no slice: exit $rc, want 2"

echo "PASS: test-core-compare"
