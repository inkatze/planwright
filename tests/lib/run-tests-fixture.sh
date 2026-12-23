# shellcheck shell=bash
# Shared by the scripts/run-tests.sh suites that check its verdicts
# (tests/test-run-tests.sh), what it keeps a file from reaching
# (tests/test-run-tests-isolation.sh, tests/test-run-tests-pinning.sh) and a
# broken scratch directory (tests/test-run-tests-scratch-fault.sh): the
# assertions, the scratch directory with its EXIT trap, and the all-pass
# fixture suite.
set -u
unset CDPATH
# Knobs an outer run may carry: a nested run below that inherited one would
# write its report, order its queue or size itself by the outer setting. A
# worker called directly (--run-one) would wait for a ticket in the outer
# run's pool, where the calling file already holds one.
unset PLANWRIGHT_TEST_TIMING_REPORT PLANWRIGHT_TEST_DURATIONS PLANWRIGHT_TEST_JOBS \
  PLANWRIGHT_TEST_SLOTS PLANWRIGHT_TEST_FORCE_SERIAL PLANWRIGHT_TEST_PIN_ENV \
  PLANWRIGHT_TEST_POOL_DIR PLANWRIGHT_TEST_POOL_SLOTS

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUNNER="$REPO_ROOT/scripts/run-tests.sh"

failures=0
assert() {
  if [ "$2" -eq "$3" ]; then
    printf '%s\n' "ok: $1"
  else
    printf '%s\n' "FAIL: $1 (expected exit $2, got $3)" >&2
    failures=$((failures + 1))
  fi
}
assert_contains() {
  case "$3" in
    *"$2"*) printf '%s\n' "ok: $1" ;;
    *)
      printf '%s\n' "FAIL: $1 (missing '$2' in output; got: $3)" >&2
      failures=$((failures + 1))
      ;;
  esac
}
assert_not_contains() {
  case "$3" in
    *"$2"*)
      printf '%s\n' "FAIL: $1 (unexpected '$2' in output; got: $3)" >&2
      failures=$((failures + 1))
      ;;
    *) printf '%s\n' "ok: $1" ;;
  esac
}

if [ ! -f "$RUNNER" ]; then
  printf '%s\n' "FAIL: runner script missing at $RUNNER" >&2
  exit 1
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/run-tests-fixture.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
# Run standalone, these runs would otherwise queue on the machine's real pool
# (under the suite they carry the nested mark and run unpooled anyway).
export PLANWRIGHT_TEST_SLOT_DIR="$tmp/pool"

# Fixture suite A: all tests pass.
mkdir -p "$tmp/pass"
cat >"$tmp/pass/test-alpha.sh" <<'EOF'
#!/bin/bash
echo "alpha ran"
EOF
cat >"$tmp/pass/test-beta.sh" <<'EOF'
#!/bin/bash
echo "beta ran"
EOF
