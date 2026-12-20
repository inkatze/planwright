#!/bin/bash
# This repository's own comparison slices (core/compare/) pass under
# scripts/core-compare.sh check, each core side reached through the launcher
# with a core built from this tree staged as its fixture release. Apart from
# tests/test-core-compare.sh because the build alone takes most of a file's
# time budget on a cold Go cache.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-core-compare-slices.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
# shellcheck source=tests/lib/core-fixture-release.sh
. "$here/lib/core-fixture-release.sh"
REPO_ROOT=$(cd "$here/.." && pwd -P)
H="$REPO_ROOT/scripts/core-compare.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-core-compare-slices.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

stage_core_fixture "$REPO_ROOT" "$tmp/core" || fail "the core could not be staged as a fixture release"

# The harness gives every case a fresh HOME, under which a host's gitleaks may
# not run (a mise shim, say), so the step-record slice's screened text would
# depend on the host. The built-in rules screen it the same everywhere.
PLANWRIGHT_SECRET_SCREEN_TOOL=none
export PLANWRIGHT_SECRET_SCREEN_TOOL

# With no --root the harness checks the tree it lives in.
rc=0
"$H" check >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "check, this repository: exit $rc: $(cat "$tmp/out" "$tmp/err")"
if [ -d "$REPO_ROOT/core/compare" ]; then
  grep -q ': [1-9][0-9]* slice(s) pass$' "$tmp/out" \
    || fail "check, this repository: no slice was compared: $(cat "$tmp/out")"
else
  grep -q "no core/compare/ directory under $REPO_ROOT" "$tmp/err" \
    || fail "check, this repository: not checked from its root: $(cat "$tmp/err")"
fi

echo "PASS: test-core-compare-slices"
