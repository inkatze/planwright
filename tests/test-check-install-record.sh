#!/bin/bash
# Tests for scripts/check-install-record.sh: the fresh-machine install record
# under docs/ exists and names its machine and date (core-rewrite REQ-B1.16).
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-check-install-record.sh

# shellcheck disable=SC2015 # fail exits, so its arm runs only when a check failed
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
C="$REPO_ROOT/scripts/check-install-record.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-check-install-record.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT
[ -x "$C" ] || fail "scripts/check-install-record.sh is missing or not executable"

# record <dir> <machine line> <date line>
record() {
  mkdir -p "$1/docs/core-rewrite"
  printf '# Install record\n\n%s\n%s\n\nThe run.\n' "$2" "$3" >"$1/docs/core-rewrite/install-record.md"
}
run_c() {
  rc=0
  "$C" --root "$1" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

record "$tmp/ok" '**Machine:** a Linux x86_64 workstation' '**Date:** 2026-12-14'
run_c "$tmp/ok"
[ "$rc" = 0 ] || fail "a complete record failed ($rc): $(cat "$tmp/err")"

mkdir -p "$tmp/none/docs"
run_c "$tmp/none"
[ "$rc" = 1 ] && grep -q 'install-record.md' "$tmp/err" || fail "a missing record passed ($rc)"

record "$tmp/nomachine" '**Machine:**' '**Date:** 2026-12-14'
run_c "$tmp/nomachine"
[ "$rc" = 1 ] && grep -q 'machine' "$tmp/err" || fail "a record naming no machine passed ($rc): $(cat "$tmp/err")"

record "$tmp/nodate" '**Machine:** a Linux workstation' 'no date here'
run_c "$tmp/nodate"
[ "$rc" = 1 ] && grep -q 'date' "$tmp/err" || fail "a record with no date passed ($rc): $(cat "$tmp/err")"

record "$tmp/baddate" '**Machine:** a Linux workstation' '**Date:** last week'
run_c "$tmp/baddate"
[ "$rc" = 1 ] || fail "a record with a malformed date passed ($rc)"

rc=0
"$C" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "the shipped record fails: $(cat "$tmp/err")"

echo "PASS: test-check-install-record"
