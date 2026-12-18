#!/bin/bash
# Tests for scripts/check-safety-hooks.sh: a hook that declares a floor-kind
# gate must be on the defaults file's safety-hook list (core-rewrite
# REQ-B1.18).
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-check-safety-hooks.sh

# shellcheck disable=SC2015 # fail exits, so its arm runs only when a check failed
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
C="$REPO_ROOT/scripts/check-safety-hooks.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-check-safety-hooks.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT
[ -x "$C" ] || fail "scripts/check-safety-hooks.sh is missing or not executable"

# fixture <dir> <list> <declaration...>: a tree whose defaults file carries
# <list> and whose scripts/hook-<n>.sh each carry one declaration line.
fixture() {
  d=$1 list=$2
  shift 2
  mkdir -p "$d/scripts" "$d/config"
  printf 'core_safety_hooks: %s\n' "$list" >"$d/config/defaults.yml"
  n=0
  for decl in "$@"; do
    n=$((n + 1))
    printf '#!/bin/sh\n# %s\nexit 0\n' "$decl" >"$d/scripts/hook-$n.sh"
  done
}

run_c() {
  rc=0
  "$C" --root "$1" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

# A declared hook on the list passes.
fixture "$tmp/ok" "merge-guard other" "planwright-floor-gate: merge-guard merge" "planwright-floor-gate: other message secret-or-self-edit"
run_c "$tmp/ok"
[ "$rc" = 0 ] || fail "a listed declaration failed ($rc): $(cat "$tmp/err")"

# A hook that declares a floor-kind gate and is missing from the list fails.
fixture "$tmp/missing" "other" "planwright-floor-gate: merge-guard merge" "planwright-floor-gate: other message"
run_c "$tmp/missing"
[ "$rc" = 1 ] || fail "a declaration missing from the list passed ($rc)"
grep -q 'merge-guard' "$tmp/err" && grep -q 'scripts/hook-1.sh' "$tmp/err" || fail "the finding names no hook or file: $(cat "$tmp/err")"

# A declaration naming no floor kind, or no hook, fails.
fixture "$tmp/badkind" "merge-guard" "planwright-floor-gate: merge-guard merges"
run_c "$tmp/badkind"
[ "$rc" = 1 ] && grep -q 'merges' "$tmp/err" || fail "an unknown kind passed ($rc): $(cat "$tmp/err")"
fixture "$tmp/nokind" "merge-guard" "planwright-floor-gate: merge-guard"
run_c "$tmp/nokind"
[ "$rc" = 1 ] || fail "a declaration with no kind passed ($rc)"

# A list entry no hook declares is stale and fails.
fixture "$tmp/stale" "merge-guard gone" "planwright-floor-gate: merge-guard merge"
run_c "$tmp/stale"
[ "$rc" = 1 ] && grep -q 'gone' "$tmp/err" || fail "a stale list entry passed ($rc): $(cat "$tmp/err")"

# A defaults file without the list fails.
fixture "$tmp/nolist" "x" "planwright-floor-gate: x merge"
printf 'other_key: 1\n' >"$tmp/nolist/config/defaults.yml"
run_c "$tmp/nolist"
[ "$rc" = 1 ] && grep -q 'carries no core_safety_hooks list' "$tmp/err" || fail "a missing list passed ($rc): $(cat "$tmp/err")"

# A declared hook name outside lowercase letters, digits and hyphens fails.
fixture "$tmp/badname" "Merge" "planwright-floor-gate: Merge merge"
run_c "$tmp/badname"
[ "$rc" = 1 ] && grep -q "hook name is lowercase" "$tmp/err" || fail "an uppercase hook name passed ($rc): $(cat "$tmp/err")"

# A check whose list reader is missing is an unreadable tree (2), never a
# finding (1), in a POSIX shell too, where a failed `.` exits on the spot.
mkdir -p "$tmp/lone"
cp "$C" "$tmp/lone/check-safety-hooks.sh"
rc=0
bash --posix "$tmp/lone/check-safety-hooks.sh" --root "$tmp/ok" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "a missing list reader exited $rc, want 2: $(cat "$tmp/err")"

# The shipped tree passes.
rc=0
"$C" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "the shipped tree fails: $(cat "$tmp/err")"

echo "PASS: test-check-safety-hooks"
