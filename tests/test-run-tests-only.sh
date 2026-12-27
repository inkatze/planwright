#!/bin/bash
# Tests for scripts/run-tests.sh --only <name>: it runs the named files of the
# suite and no other, under the runner's own terms (report, verdicts, exit
# codes), and refuses a name the suite does not have rather than running less
# than was asked.
set -u
unset CDPATH

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUNNER="$REPO_ROOT/scripts/run-tests.sh"

failures=0
assert_eq() {
  if [ "$2" = "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected '$2', got '$3')" >&2
    failures=$((failures + 1))
  fi
}
assert_contains() {
  case "$3" in
    *"$2"*) echo "ok: $1" ;;
    *)
      echo "FAIL: $1 (missing '$2' in output; got: $3)" >&2
      failures=$((failures + 1))
      ;;
  esac
}

tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-run-tests-only.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
export PLANWRIGHT_TEST_SLOT_DIR="$tmp/pool"

# Each fixture file appends its own name to ORDER_LOG; test-bad.sh fails.
mkdir -p "$tmp/s"
for n in test-a.sh "test-b c.sh" test-d.sh test-bad.sh; do
  cat >"$tmp/s/$n" <<'EOF'
#!/bin/bash
printf '%s\n' "${0##*/}" >>"$ORDER_LOG"
[ "${0##*/}" != test-bad.sh ]
EOF
done

# run_only <arg>... leaves the files run in $ran, the exit code in $rc and
# the output in $out.
run_only() {
  : >"$tmp/order.log"
  rm -f "$tmp/report.tsv"
  out="$(ORDER_LOG="$tmp/order.log" PLANWRIGHT_TEST_JOBS=1 PLANWRIGHT_TEST_DURATIONS="" \
    PLANWRIGHT_TEST_TIMING_REPORT="$tmp/report.tsv" \
    /bin/bash "$RUNNER" "$@" "$tmp/s" 2>&1)"
  rc=$?
  ran="$(sort "$tmp/order.log" | tr '\n' '|')"
}

run_only --only test-a.sh
assert_eq "one named file passes" 0 "$rc"
assert_eq "only the named file runs" "test-a.sh|" "$ran"
assert_eq "the report holds the named file alone" "test-a.sh" \
  "$(awk -F'\t' '$1 == "file" { print $2 }' "$tmp/report.tsv")"

run_only --only test-d.sh --only "test-b c.sh"
assert_eq "two named files pass" 0 "$rc"
assert_eq "both named files run, a space in a name included" "test-b c.sh|test-d.sh|" "$ran"

run_only --only test-a.sh --only test-a.sh
assert_eq "a file named twice runs once" "test-a.sh|" "$ran"

run_only --only test-a.sh --only test-bad.sh
assert_eq "a failing named file fails the run" 1 "$rc"
assert_contains "the failing file is named" "=== FAIL: test-bad.sh ===" "$out"

for bad in test-gone.sh ../s/test-a.sh 'test-*.sh' ''; do
  run_only --only test-a.sh --only "$bad"
  assert_eq "the name '$bad', which the suite does not have, is a usage error" 2 "$rc"
  assert_eq "the refusal of '$bad' is one line naming it" \
    "run-tests: --only names no test file of the suite: '${bad:-(unprintable)}'" "${out%% (usage:*}"
  assert_eq "nothing runs beside the name '$bad'" "" "$ran"
done

run_only --only test-a.sh --shard 1/2
assert_eq "--only does not combine with --shard" 2 "$rc"
run_only --only test-a.sh --plan-shards
assert_eq "--only does not combine with --plan-shards" 2 "$rc"
out="$(/bin/bash "$RUNNER" --only 2>&1)"
assert_eq "--only without a name is a usage error" 2 "$?"
assert_contains "the usage line names the option" "--only <name>" "$out"

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed" >&2
  exit 1
fi
echo "all checks passed"
