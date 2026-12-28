#!/bin/bash
# Tests for scripts/check-test-time.sh — the test wall-clock budget gate
# (guard-coverage Task 7; REQ-E1.1, REQ-H1.3; D-8).
#
# The gate reads the timing report scripts/run-tests.sh persists after a suite
# run and compares it against the committed budgets; it never re-runs the
# suite. The cases below pin the comparison (at-or-over trips, under passes,
# for the per-file and the mean-per-file budget alike), the CI-hard-fail versus
# local-loud-warn split, and the fail-closed arm (REQ-H1.3): a report that is
# missing, empty, malformed, stale, or short of an entry for a discovered test
# file exits non-zero rather than passing vacuously, and so does a budget file
# the gate cannot read.
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECKER="$REPO_ROOT/scripts/check-test-time.sh"

failures=0
assert() {
  if [ "$2" -eq "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected exit $2, got $3)" >&2
    failures=$((failures + 1))
  fi
}

assert_contains() {
  case "$2" in
    *"$3"*) echo "ok: $1" ;;
    *)
      echo "FAIL: $1 (output did not mention '$3'): $2" >&2
      failures=$((failures + 1))
      ;;
  esac
}

assert_not_contains() {
  case "$2" in
    *"$3"*)
      echo "FAIL: $1 (output mentioned '$3'): $2" >&2
      failures=$((failures + 1))
      ;;
    *) echo "ok: $1" ;;
  esac
}

if [ ! -f "$CHECKER" ]; then
  echo "FAIL: checker script missing at $CHECKER" >&2
  exit 1
fi

tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT

# The gate runs with the ambient CI variable cleared so every case below
# chooses its mode explicitly; the env-derived default has its own case.
unset GITHUB_ACTIONS GITHUB_STEP_SUMMARY

# A fixture suite of three discoverable test files. The gate only reads their
# names, so the bodies are placeholders.
suite="$tmp/suite"
mkdir -p "$suite"
for n in alpha beta gamma; do
  printf '#!/bin/bash\nexit 0\n' >"$suite/test-$n.sh"
done

# write_budget <path> <per-file> <mean-per-file> [<shard-wall>] — the
# planner's keys are fixed, its target under the shard ceiling.
write_budget() {
  printf -- '---\n# fixture budget\nper_file_seconds: %s\nsuite_mean_file_seconds: %s\nshard_wall_seconds: %s\n' "$2" "$3" "${4:-20}" >"$1"
  printf -- 'shard_target_seconds: 1\nshard_count_max: 4\nuntimed_warn_percent: 5\nsuite_slowdown_warn: 1.15\n' >>"$1"
}

# write_report <path> <wall> <name>=<seconds>... — a well-formed report.
write_report() {
  wr_path="$1"
  wr_wall="$2"
  shift 2
  {
    printf 'planwright-test-timing\t2\tclock=fixture\tjobs=1\tpool=1\n'
    for wr_entry in "$@"; do
      printf 'file\t%s\t%s\t0.000\n' "${wr_entry%%=*}" "${wr_entry#*=}"
    done
    printf 'suite\twall\t%s\n' "$wr_wall"
  } >"$wr_path"
}

run_check() {
  /bin/bash "$CHECKER" --suite "$suite" --report "$tmp/report.tsv" --budget "$tmp/budget.yml" "$@" 2>&1
}

write_budget "$tmp/budget.yml" 10 30

# ---------------------------------------------------------------------------
# 1. Under budget passes in both modes, and the clean line carries the count
#    (the only evidence the gate looked at every discovered file).
# ---------------------------------------------------------------------------
write_report "$tmp/report.tsv" 12.5 test-alpha.sh=1.250 test-beta.sh=9.999 test-gamma.sh=0.010
out="$(run_check --mode ci)"
assert "an under-budget report passes in CI mode" 0 $?
assert_contains "the clean run reports the file count" "$out" "clean (3 files"
out="$(run_check --mode local)"
assert "an under-budget report passes in local mode" 0 $?
assert_not_contains "a clean local run carries no warning" "$out" "WARNING"

# ---------------------------------------------------------------------------
# 2. Boundary: a per-file time exactly AT the budget trips (measured >= budget,
#    the check:instructions convention D-8 adopts); one just under does not.
# ---------------------------------------------------------------------------
write_report "$tmp/report.tsv" 12.5 test-alpha.sh=10.000 test-beta.sh=1 test-gamma.sh=0.010
out="$(run_check --mode ci)"
assert "a per-file time at the budget fails in CI" 1 $?
assert_contains "the failure names the offending file" "$out" "test-alpha.sh"
assert_contains "the failure names the per-file budget" "$out" "per-file budget"

write_report "$tmp/report.tsv" 12.5 test-alpha.sh=9.999 test-beta.sh=1 test-gamma.sh=0.010
run_check --mode ci >/dev/null
assert "a per-file time just under the budget passes" 0 $?

# ---------------------------------------------------------------------------
# 3. The mean-per-file budget is judged on the mean of the file rows, with the
#    same boundary, and a suite wall-clock of any size is not judged.
# ---------------------------------------------------------------------------
write_budget "$tmp/budget.yml" 10 3
write_report "$tmp/report.tsv" 9 test-alpha.sh=2 test-beta.sh=3 test-gamma.sh=4
out="$(run_check --mode ci)"
assert "a mean file time at the mean-per-file budget fails in CI" 1 $?
assert_contains "the failure names the mean and its budget" "$out" "mean file time 3s at or over the mean-per-file budget of 3s"

write_report "$tmp/report.tsv" 9 test-alpha.sh=2 test-beta.sh=3 test-gamma.sh=3.997
run_check --mode ci >/dev/null
assert "a mean file time just under the mean-per-file budget passes" 0 $?

write_report "$tmp/report.tsv" 900 test-alpha.sh=1 test-beta.sh=1 test-gamma.sh=1
out="$(run_check --mode ci)"
assert "a long suite wall-clock with a low mean passes" 0 $?
assert_contains "the wall-clock is still reported" "$out" "suite wall-clock 900s"
write_budget "$tmp/budget.yml" 10 30

# One report is an unsharded run: the per-shard ceiling does not apply to it.
write_report "$tmp/report.tsv" 25 test-alpha.sh=1 test-beta.sh=1 test-gamma.sh=1
out="$(run_check --mode ci)"
assert "one report over the shard ceiling passes" 0 $?
assert_not_contains "an unsharded run states no shard ceiling" "$out" "per-shard"
# A lone shard report (CI planning one shard) is still one runner's wait.
write_report "$tmp/report.tsv" 25 test-alpha.sh=1 test-beta.sh=1 test-gamma.sh=1
sed '1s/$/\tshard=1\/1/' "$tmp/report.tsv" >"$tmp/report.shard" && mv "$tmp/report.shard" "$tmp/report.tsv"
out="$(run_check --mode ci)"
assert "a lone shard report over the shard ceiling fails in CI" 1 $?
assert_contains "the lone shard is judged on the per-shard budget" "$out" "per-shard budget"

# ---------------------------------------------------------------------------
# 4. Every offender is reported, not just the first.
# ---------------------------------------------------------------------------
write_report "$tmp/report.tsv" 12 test-alpha.sh=11 test-beta.sh=1 test-gamma.sh=12
out="$(run_check --mode ci)"
assert "two per-file offenders fail" 1 $?
assert_contains "the first offender is named" "$out" "test-alpha.sh"
assert_contains "the second offender is named" "$out" "test-gamma.sh"

# ---------------------------------------------------------------------------
# 5. The CI-hard / local-warn split (D-8). Locally the same over-budget
#    report exits 0 but says so loudly, naming the offender and the fact that
#    CI would fail — a silent local pass is exactly the boiling-frog path the
#    hard-fail decision rejected.
# ---------------------------------------------------------------------------
out="$(run_check --mode local)"
assert "an over-budget report exits 0 in local mode" 0 $?
assert_contains "the local run warns loudly" "$out" "WARNING"
assert_contains "the local warning says CI would fail" "$out" "would fail in CI"
assert_contains "the local warning names the offender" "$out" "test-alpha.sh"

# The mode defaults from the environment: GITHUB_ACTIONS=true is the reference
# runner and hard-fails; anything else is local.
out="$(GITHUB_ACTIONS=true /bin/bash "$CHECKER" --suite "$suite" --report "$tmp/report.tsv" --budget "$tmp/budget.yml" 2>&1)"
assert "GITHUB_ACTIONS=true selects CI mode" 1 $?
out="$(/bin/bash "$CHECKER" --suite "$suite" --report "$tmp/report.tsv" --budget "$tmp/budget.yml" 2>&1)"
assert "without GITHUB_ACTIONS the default is local mode" 0 $?
assert_contains "the env-defaulted local run still warns" "$out" "WARNING"

out="$(run_check --mode nightly)"
assert "an unknown mode fails closed" 2 $?

# ---------------------------------------------------------------------------
# 6. Positive accounting (REQ-H1.3): a report short of an entry for a
#    discovered file fails closed in BOTH modes — this is structural, not a
#    budget verdict, so the local-warn split does not soften it.
# ---------------------------------------------------------------------------
write_report "$tmp/report.tsv" 3 test-alpha.sh=1 test-beta.sh=1
out="$(run_check --mode ci)"
assert "a report missing a discovered file fails closed in CI" 2 $?
assert_contains "the missing-entry failure names the file" "$out" "test-gamma.sh"
out="$(run_check --mode local)"
assert "a report missing a discovered file fails closed locally too" 2 $?
assert_contains "the local missing-entry failure names the file" "$out" "test-gamma.sh"

# An entry for a file the suite no longer has is a stale report: the gate
# would be judging a different suite than the one on disk.
write_report "$tmp/report.tsv" 4 test-alpha.sh=1 test-beta.sh=1 test-gamma.sh=1 test-delta.sh=1
out="$(run_check --mode ci)"
assert "a report naming an undiscovered file fails closed" 2 $?
assert_contains "the stale-entry failure names the extra file" "$out" "test-delta.sh"

# ---------------------------------------------------------------------------
# 7. Empty, malformed, and missing reports fail closed.
# ---------------------------------------------------------------------------
: >"$tmp/report.tsv"
out="$(run_check --mode ci)"
assert "an empty report fails closed" 2 $?
assert_contains "the empty-report failure says so" "$out" "empty"

rm -f "$tmp/report.tsv"
out="$(run_check --mode ci)"
assert "a missing report fails closed" 2 $?
assert_contains "the missing-report failure names the path" "$out" "report.tsv"
assert_contains "the missing-report failure points at the runner" "$out" "mise run test"

printf 'not a timing report\n' >"$tmp/report.tsv"
out="$(run_check --mode ci)"
assert "a report without the header fails closed" 2 $?
assert_contains "the header failure says so" "$out" "header"

write_report "$tmp/report.tsv" 3 test-alpha.sh=1 test-beta.sh=fast test-gamma.sh=1
out="$(run_check --mode ci)"
assert "a non-numeric time fails closed" 2 $?
assert_contains "the non-numeric failure names the row" "$out" "test-beta.sh"

write_report "$tmp/report.tsv" 3 test-alpha.sh=1 test-beta.sh=1 test-gamma.sh=1 test-alpha.sh=2
out="$(run_check --mode ci)"
assert "a duplicated file row fails closed" 2 $?
assert_contains "the duplicate failure names the file" "$out" "test-alpha.sh"

{
  printf 'planwright-test-timing\t2\tclock=fixture\tjobs=1\tpool=1\n'
  printf 'file\ttest-alpha.sh\t1\t0\nfile\ttest-beta.sh\t1\t0\nfile\ttest-gamma.sh\t1\t0\n'
} >"$tmp/report.tsv"
out="$(run_check --mode ci)"
assert "a report without the suite wall-clock row fails closed" 2 $?
assert_contains "the missing-wall failure says so" "$out" "wall"

{
  printf 'planwright-test-timing\t2\tclock=fixture\tjobs=1\tpool=1\n'
  printf 'file\ttest-alpha.sh\t1\t0\nfile\ttest-beta.sh\t1\t0\nfile\ttest-gamma.sh\t1\t0\n'
  printf 'suite\twall\t3\nbogus\trow\n'
} >"$tmp/report.tsv"
out="$(run_check --mode ci)"
assert "an unrecognised row fails closed" 2 $?

{
  printf 'planwright-test-timing\t2\tclock=fixture\tjobs=1\tpool=1\n'
  printf 'file\ttest-alpha.sh\t1\t0\nfile\ttest-beta.sh\t1\t0\nfile\ttest-gamma.sh\t1\t0\n'
  printf 'suite\twall\t3\nsuite\twall\t4\n'
} >"$tmp/report.tsv"
out="$(run_check --mode ci)"
assert "a duplicated wall-clock row fails closed" 2 $?

# The version-2 row carries the ticket wait beside the execution time. The
# wait is never budgeted, the pre-wait version-1 report is refused rather than
# misread, and a row missing its wait or carrying a non-numeric one is malformed.
{
  printf 'planwright-test-timing\t2\tclock=fixture\tjobs=1\tpool=1\n'
  printf 'file\ttest-alpha.sh\t1\t500\nfile\ttest-beta.sh\t1\t0\nfile\ttest-gamma.sh\t1\t0\n'
  printf 'suite\twall\t3\n'
} >"$tmp/report.tsv"
out="$(run_check --mode ci)"
assert "a wait far over the per-file budget does not trip it" 0 $?
{
  printf 'planwright-test-timing\t1\tclock=fixture\tjobs=1\n'
  printf 'file\ttest-alpha.sh\t1\nfile\ttest-beta.sh\t1\nfile\ttest-gamma.sh\t1\n'
  printf 'suite\twall\t3\n'
} >"$tmp/report.tsv"
out="$(run_check --mode ci)"
assert "a version-1 report fails closed" 2 $?
assert_contains "the version failure asks for a fresh run" "$out" "mise run test"
{
  printf 'planwright-test-timing\t2\tclock=fixture\tjobs=1\tpool=1\n'
  printf 'file\ttest-alpha.sh\t1\nfile\ttest-beta.sh\t1\t0\nfile\ttest-gamma.sh\t1\t0\n'
  printf 'suite\twall\t3\n'
} >"$tmp/report.tsv"
out="$(run_check --mode ci)"
assert "a file row without its wait fails closed" 2 $?
{
  printf 'planwright-test-timing\t2\tclock=fixture\tjobs=1\tpool=1\n'
  printf 'file\ttest-alpha.sh\t1\tlong\nfile\ttest-beta.sh\t1\t0\nfile\ttest-gamma.sh\t1\t0\n'
  printf 'suite\twall\t3\n'
} >"$tmp/report.tsv"
out="$(run_check --mode ci)"
assert "a non-numeric wait fails closed" 2 $?
assert_contains "the non-numeric wait failure names the row" "$out" "test-alpha.sh"

# ---------------------------------------------------------------------------
# 7b. Several reports, one per CI shard: judged as one suite. Their file rows
#     together must name every discovered file exactly once, every report
#     must be well formed with its own wall-clock row. The mean is taken over
#     every report's file rows, and the per-shard budget is judged on the
#     slowest report's wall-clock.
# ---------------------------------------------------------------------------
run_multi() {
  /bin/bash "$CHECKER" --suite "$suite" --budget "$tmp/budget.yml" --mode ci "$@" 2>&1
}
write_report "$tmp/r1.tsv" 5 test-alpha.sh=1 test-beta.sh=2
write_report "$tmp/r2.tsv" 8 test-gamma.sh=3
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv")"
assert "shard reports covering the suite pass together" 0 $?
assert_contains "the clean multi-report run counts every file" "$out" "clean (3 files"
assert_contains "the suite wall-clock judged is the reports' sum" "$out" "suite wall-clock 13s, summed over 2 reports"
assert_contains "the shard wall-clock judged is the slowest report's" "$out" "slowest shard wall-clock 8s (per-shard budget 20s)"
out="$(run_multi --report "$tmp/r2.tsv" --report "$tmp/r1.tsv")"
assert "report order does not matter" 0 $?
assert_contains "the slowest shard is judged whichever report comes first" "$out" "slowest shard wall-clock 8s"

write_report "$tmp/r2.tsv" 20 test-gamma.sh=3
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv")"
assert "one report's wall-clock at the per-shard budget fails in CI" 1 $?
assert_contains "the shard failure names the per-shard budget" "$out" "at or over the per-shard budget of 20s"
assert_not_contains "a mean under its budget is not called over it" "$out" "at or over the mean-per-file budget"
run_multi --report "$tmp/r2.tsv" --report "$tmp/r1.tsv" >/dev/null
assert "the report at the per-shard budget fails in CI when it comes first" 1 $?

write_budget "$tmp/budget.yml" 100 30
write_report "$tmp/r1.tsv" 12 test-alpha.sh=29 test-beta.sh=29
write_report "$tmp/r2.tsv" 18 test-gamma.sh=32
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv")"
assert "a mean over every report's files at the budget fails in CI" 1 $?
assert_contains "the pooled mean is judged, not one report's" "$out" "mean file time 30s at or over the mean-per-file budget of 30s"
assert_not_contains "a shard under its ceiling is not called over it" "$out" "at or over the per-shard budget"
write_budget "$tmp/budget.yml" 10 30
write_report "$tmp/r1.tsv" 5 test-alpha.sh=1 test-beta.sh=2

# Just under the per-shard ceiling passes, and fractional wall-clocks sum
# exactly.
write_report "$tmp/r1.tsv" 5.25 test-alpha.sh=1 test-beta.sh=2
write_report "$tmp/r2.tsv" 19.999 test-gamma.sh=3
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv")"
assert "one report's wall-clock just under the per-shard budget passes" 0 $?
assert_contains "fractional wall-clocks sum exactly" "$out" "suite wall-clock 25.249s, summed over 2 reports"
write_report "$tmp/r1.tsv" 5 test-alpha.sh=1 test-beta.sh=2

# Local mode warns on the per-shard ceiling rather than failing.
write_report "$tmp/r2.tsv" 20 test-gamma.sh=3
out="$(/bin/bash "$CHECKER" --suite "$suite" --budget "$tmp/budget.yml" --mode local \
  --report "$tmp/r1.tsv" --report "$tmp/r2.tsv" 2>&1)"
assert "a report at the per-shard budget only warns locally" 0 $?
assert_contains "the local warning names the per-shard budget" "$out" "WARNING: slowest shard wall-clock 20s at or over the per-shard budget of 20s"

write_report "$tmp/r2.tsv" 8 test-gamma.sh=3 test-beta.sh=2
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv")"
assert "a file in two reports fails closed" 2 $?
assert_contains "the cross-report duplicate names the file" "$out" "duplicate entry for test-beta.sh"

write_report "$tmp/r2.tsv" 8
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv")"
assert "a file in no report fails closed" 2 $?
assert_contains "the multi-report missing entry names the file" "$out" "test-gamma.sh"

{
  printf 'planwright-test-timing\t2\tclock=fixture\tjobs=1\tpool=1\n'
  printf 'file\ttest-gamma.sh\t3\t0\n'
} >"$tmp/r2.tsv"
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv")"
assert "a report without its own wall-clock row fails closed" 2 $?
assert_contains "the per-report missing wall names the report" "$out" "report 2 has no suite wall-clock row"

{
  printf 'planwright-test-timing\t2\tclock=fixture\tjobs=1\tpool=1\n'
  printf 'file\ttest-gamma.sh\t3\t0\nsuite\twall\t3\nsuite\twall\t4\n'
} >"$tmp/r2.tsv"
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv")"
assert "a duplicated wall-clock row within one report fails closed" 2 $?

printf 'not a timing report\n' >"$tmp/r2.tsv"
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv")"
assert "a second report without the header fails closed" 2 $?
assert_contains "the second report's header failure says so" "$out" "header"

: >"$tmp/r2.tsv"
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv")"
assert "an empty second report fails closed" 2 $?

out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/absent.tsv")"
assert "a missing second report fails closed" 2 $?
assert_contains "the missing second report is named" "$out" "absent.tsv"

out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r1.tsv")"
assert "the same report given twice fails closed" 2 $?
assert_contains "the repeated report is named as such" "$out" "given twice"
# An empty shard's report has no file rows to collide on, so only the
# repeated-path check catches it, under another spelling of the path too.
write_report "$tmp/r-none.tsv" 1
write_report "$tmp/r-all.tsv" 5 test-alpha.sh=1 test-beta.sh=2 test-gamma.sh=3
out="$(run_multi --report "$tmp/r-all.tsv" --report "$tmp/r-none.tsv" --report "$tmp/./r-none.tsv")"
assert "an empty report given twice fails closed" 2 $?
assert_contains "the repeated empty report is named as such" "$out" "given twice"

# A directory is not a report, even when the other reports cover the suite
# (one awk skips a directory operand with only a warning).
write_report "$tmp/r2.tsv" 8 test-gamma.sh=3
mkdir -p "$tmp/rdir"
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv" --report "$tmp/rdir" </dev/null)"
assert "a directory given as a report fails closed" 2 $?
assert_contains "the directory refusal says so" "$out" "not a regular file"

# A bad header names the report it is in.
printf 'not a timing report\n' >"$tmp/r2.tsv"
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv" </dev/null)"
assert_contains "the header failure names the report" "$out" "header of report 2"

# A relative report path shaped like an awk assignment is still read as a file.
mkdir -p "$tmp/eq"
write_report "$tmp/eq/r=1" 5 test-alpha.sh=1 test-beta.sh=2 test-gamma.sh=3
out="$(cd "$tmp/eq" && run_multi --report "r=1")"
assert "a report named like an awk assignment is read" 0 $?

# ---------------------------------------------------------------------------
# 8. The budget file: missing, unreadable keys, non-positive, duplicated, or
#    non-numeric values all fail closed. A budget the gate cannot trust is
#    not a budget of zero.
# ---------------------------------------------------------------------------
write_report "$tmp/report.tsv" 3 test-alpha.sh=1 test-beta.sh=1 test-gamma.sh=1

rm -f "$tmp/budget.yml"
out="$(run_check --mode ci)"
assert "a missing budget file fails closed" 2 $?
assert_contains "the missing-budget failure names the path" "$out" "budget.yml"

printf -- '---\nper_file_seconds: 10\n' >"$tmp/budget.yml"
out="$(run_check --mode ci)"
assert "a budget file missing a key fails closed" 2 $?
assert_contains "the missing-key failure names the key" "$out" "suite_mean_file_seconds"

printf -- '---\nper_file_seconds: 10\nsuite_mean_file_seconds: 30\n' >"$tmp/budget.yml"
out="$(run_check --mode ci)"
assert "a budget file without the per-shard key fails closed" 2 $?
assert_contains "the missing per-shard key is named" "$out" "shard_wall_seconds"

printf -- '---\nper_file_seconds: 10\nsuite_mean_file_seconds: 30\nshard_wall_seconds: 20\n' >"$tmp/budget.yml"
out="$(run_check --mode ci)"
assert "a budget file without the planner's keys fails closed" 2 $?
assert_contains "the missing planner key is named" "$out" "shard_target_seconds"

write_budget "$tmp/budget.yml" 10 30 20
sed 's/^shard_target_seconds: .*/shard_target_seconds: 20/' "$tmp/budget.yml" >"$tmp/budget.tmp" && mv "$tmp/budget.tmp" "$tmp/budget.yml"
out="$(run_check --mode ci)"
assert "a shard target at the per-shard budget fails closed" 2 $?
assert_contains "the target failure names both keys" "$out" "shard_target_seconds (20) is not under shard_wall_seconds (20)"

write_budget "$tmp/budget.yml" 10 30
sed 's/^shard_count_max: .*/shard_count_max: 0/' "$tmp/budget.yml" >"$tmp/budget.tmp" && mv "$tmp/budget.tmp" "$tmp/budget.yml"
out="$(run_check --mode ci)"
assert "a zero shard cap fails closed" 2 $?
assert_contains "the cap failure names the key" "$out" "shard_count_max"

write_budget "$tmp/budget.yml" 10 30 0
out="$(run_check --mode ci)"
assert "a zero per-shard budget fails closed" 2 $?
assert_contains "the zero per-shard budget failure names the key" "$out" "shard_wall_seconds"

write_budget "$tmp/budget.yml" 10 30
printf -- 'shard_wall_seconds: 25\n' >>"$tmp/budget.yml"
out="$(run_check --mode ci)"
assert "a duplicated per-shard key fails closed" 2 $?

write_budget "$tmp/budget.yml" 10 30
sed 's/^untimed_warn_percent: .*/untimed_warn_percent: 150/' "$tmp/budget.yml" >"$tmp/budget.pct" && mv "$tmp/budget.pct" "$tmp/budget.yml"
out="$(run_check --mode ci)"
assert "an untimed share over 100 percent fails closed" 2 $?
assert_contains "the percent failure names the key" "$out" "untimed_warn_percent"

write_budget "$tmp/budget.yml" ten 30
out="$(run_check --mode ci)"
assert "a non-numeric budget fails closed" 2 $?
assert_contains "the non-numeric budget failure names the key" "$out" "per_file_seconds"

write_budget "$tmp/budget.yml" 10 0
out="$(run_check --mode ci)"
assert "a zero budget fails closed" 2 $?

write_budget "$tmp/budget.yml" 10 30
printf -- 'per_file_seconds: 20\n' >>"$tmp/budget.yml"
out="$(run_check --mode ci)"
assert "a duplicated budget key fails closed" 2 $?

# A decimal budget is honoured (the derivation may well land on one).
write_budget "$tmp/budget.yml" 1.5 30
write_report "$tmp/report.tsv" 3 test-alpha.sh=1.5 test-beta.sh=1 test-gamma.sh=1
run_check --mode ci >/dev/null
assert "a decimal budget compares at its boundary" 1 $?
write_report "$tmp/report.tsv" 3 test-alpha.sh=1.499 test-beta.sh=1 test-gamma.sh=1
run_check --mode ci >/dev/null
assert "a time under a decimal budget passes" 0 $?
write_budget "$tmp/budget.yml" 10 30

# ---------------------------------------------------------------------------
# 8b. The duration table: more than untimed_warn_percent of the suite missing
#     from it warns in both modes and never changes the verdict. It is read
#     for the default suite or with --durations only.
# ---------------------------------------------------------------------------
write_report "$tmp/report.tsv" 3 test-alpha.sh=1 test-beta.sh=1 test-gamma.sh=1
printf '# fixture table\ntest-alpha.sh\t1.0\ntest-beta.sh\tslow\n' >"$tmp/durations.tsv"
out="$(run_check --mode ci --durations "$tmp/durations.tsv")"
assert "a table missing most files still passes in CI" 0 $?
assert_contains "the untimed share warns with its count" "$out" "WARNING: 2 of 3 files have no row in"
assert_contains "the warning names the refresh task" "$out" "mise run test:refresh-durations"
printf 'test-alpha.sh\t1\ntest-beta.sh\t2\ntest-gamma.sh\t3\n' >"$tmp/durations.tsv"
out="$(run_check --mode ci --durations "$tmp/durations.tsv")"
assert "a full table passes" 0 $?
assert_not_contains "a full table does not warn" "$out" "WARNING"
out="$(run_check --mode ci --durations "$tmp/no-such-table.tsv")"
assert "a missing table still passes" 0 $?
assert_contains "a missing table warns" "$out" "no readable duration table"
out="$(run_check --mode ci)"
assert_not_contains "a fixture suite reads no table unless given one" "$out" "WARNING"

# ---------------------------------------------------------------------------
# 8c. Runner speed. Each group (shard) has one speed: the median of its files'
#     times over the duration table's. The mean is judged with that speed
#     divided out, so a slow runner does not trip it and a fast one does not
#     hide files that got slower; the groups' average speed is judged against
#     main's recent groups, which is what sees every test slowing alike.
#     The fixture: ten groups of six files, 10s each in the table, on an
#     ordinary mix of runners.
# ---------------------------------------------------------------------------
sp="$tmp/speed"
mkdir -p "$sp/suite"
mix="0.77 1 1.3 1 0.77 1 1.3 1 0.77 1"
: >"$sp/durations.tsv"
for g in 0 1 2 3 4 5 6 7 8 9; do
  for n in 1 2 3 4 5 6; do
    printf 'exit 0\n' >"$sp/suite/test-g$g-$n.sh"
    printf 'test-g%s-%s.sh\t10\n' "$g" "$n" >>"$sp/durations.tsv"
  done
done
{
  printf '# fixture\nruns\t3\n'
  for r in 1 2 3; do printf 'run\t%s\t%s\n' "$r" "$(printf '%s' "$mix" | tr ' ' '\t')"; done
} >"$sp/speeds.tsv"
write_budget "$sp/budget.yml" 120 10.5 400

# speed_run "<ten runner speeds>" <every-file factor> <files 1-2 factor>
speed_run() {
  sr_args=()
  sr_g=0
  for sr_s in $1; do
    awk -v g="$sr_g" -v s="$sr_s" -v all="$2" -v some="$3" 'BEGIN {
      printf "planwright-test-timing\t2\tclock=fixture\tjobs=4\tpool=4\tshard=%d/10\n", g + 1
      for (n = 1; n <= 6; n++) printf "file\ttest-g%d-%d.sh\t%.3f\t0.000\n", g, n, 10 * s * all * (n <= 2 ? some : 1)
      printf "suite\twall\t100\n"
    }' >"$sp/r$sr_g.tsv"
    sr_args+=(--report "$sp/r$sr_g.tsv")
    sr_g=$((sr_g + 1))
  done
  speed_check "${sr_args[@]}"
}
speed_check() {
  /bin/bash "$CHECKER" --mode ci --suite "$sp/suite" --budget "$sp/budget.yml" \
    --durations "$sp/durations.tsv" --speeds "$sp/speeds.tsv" "$@" 2>&1
}

out="$(speed_run "$mix" 1 1)"
assert "the same code on ordinary runners passes" 0 $?
assert_contains "the groups' average speed is reported" "$out" "groups ran at 1.000x main's recent average time"

# One runner at twice the usual time lifts the measured mean to 10.91s.
out="$(speed_run "0.77 2 1.3 1 0.77 1 1.3 1 0.77 1" 1 1)"
assert "one slow runner with the same code passes" 0 $?
assert_contains "the mean as measured is still shown" "$out" "10.91s as measured"

# A third of the files 1.5x slower, on fast runners: 8.983s as measured.
fast="0.77 0.77 0.77 0.77 0.77 0.77 0.77 0.77 0.77 0.77"
out="$(speed_run "$fast" 1 1.5)"
assert "slower core calls fail, even on fast runners" 1 $?
assert_contains "slower core calls trip the mean" "$out" "at or over the mean-per-file budget of 10.5s"

# Every shard slower alike warns, however far, and never fails.
printf 'an earlier step\n' >"$sp/summary"
out="$(GITHUB_STEP_SUMMARY="$sp/summary" speed_run "$mix" 3 1)"
assert "every test 3x slower passes" 0 $?
assert_contains "every test 3x slower warns" "$out" "WARNING: groups ran at 3.000x main's recent average time"
assert_contains "the run summary has the warning" "$(cat "$sp/summary")" "groups ran at 3.000x"
assert_contains "the run summary keeps what it held" "$(cat "$sp/summary")" "an earlier step"
out="$(speed_run "$mix" 1.3 1.5)"
assert "the warning does not hide slower files" 1 $?
assert_contains "slower files beside the warning trip the mean" "$out" "at or over the mean-per-file budget of 10.5s"
assert_contains "the warning shows beside a failure" "$out" "WARNING: groups ran at 1.300x"
out="$(speed_run "$mix" 1.15 1)"
assert "a slowdown at the warning figure passes" 0 $?
assert_contains "the warning starts at its figure" "$out" "WARNING: groups ran at 1.150x"
: >"$sp/summary"
out="$(GITHUB_STEP_SUMMARY="$sp/summary" speed_run "$mix" 1.14 1)"
assert "a smaller slowdown passes" 0 $?
assert_not_contains "a smaller slowdown does not warn" "$out" "WARNING: groups ran"
assert_not_contains "a run without the warning leaves the summary alone" "$(cat "$sp/summary")" "groups ran"

# An unsharded report is one machine, not a draw of runners.
awk -F'\t' '$1 == "file"' "$sp"/r?.tsv >"$sp/rows"
{
  printf 'planwright-test-timing\t2\tclock=fixture\tjobs=4\tpool=4\n'
  awk -F'\t' '{ printf "file\t%s\t20\t0\n", $2 }' "$sp/rows"
  printf 'suite\twall\t100\n'
} >"$sp/one.tsv"
out="$(speed_check --report "$sp/one.tsv")"
assert "an unsharded run on a slow machine passes" 0 $?
assert_not_contains "an unsharded run is not judged on its machine's speed" "$out" "WARNING: groups ran"

# The speed data missing, cut short or unreadable is red and says so.
cp "$sp/speeds.tsv" "$sp/speeds.good"
cp "$sp/durations.tsv" "$sp/durations.good"
speed_bad() {
  out="$(speed_run "$mix" 1 1)"
  assert "$1 fails closed" 2 $?
  assert_contains "$1 is named" "$out" "$2"
  cp "$sp/speeds.good" "$sp/speeds.tsv"
  cp "$sp/durations.good" "$sp/durations.tsv"
}
rm -f "$sp/speeds.tsv"
speed_bad "a missing group speed table" "group speed table not readable"
sed '$d' "$sp/speeds.good" >"$sp/speeds.tsv"
speed_bad "a group speed table cut short" "announces 3 runs but lists 2"
sed 's/1\.3/fast/' "$sp/speeds.good" >"$sp/speeds.tsv"
speed_bad "a non-numeric group speed" "group speed table is malformed at line 3"
printf '# only a comment\n' >"$sp/speeds.tsv"
speed_bad "an empty group speed table" "names no run"
rm -f "$sp/durations.tsv"
speed_bad "a missing duration table" "duration table not readable"
sed '22,$d' "$sp/durations.good" >"$sp/durations.tsv"
speed_bad "a duration table cut short" "too few of report 5's files"
sed '21,$d' "$sp/durations.good" >"$sp/durations.tsv"
speed_bad "a table timing under half of a group" "too few of report 4's files to measure its speed (2 of 6)"
sed 's/^run	3	.*/run	3	0/' "$sp/speeds.good" >"$sp/speeds.tsv"
speed_bad "a group speed of zero" "group speed table is malformed at line 5"

# Files the table puts under a second say nothing about the runner's speed.
sed 's/^\(test-g0-[1-4]\.sh	\).*/\10.1/' "$sp/durations.good" >"$sp/durations.tsv"
out="$(speed_run "$mix" 1 1)"
assert "sub-second files do not move a group's speed" 0 $?
assert_contains "the group keeps its speed" "$out" "groups ran at 1.000x"
cp "$sp/durations.good" "$sp/durations.tsv"

grep -v suite_slowdown_warn "$sp/budget.yml" >"$sp/budget.new" && mv "$sp/budget.new" "$sp/budget.yml"
out="$(speed_run "$mix" 1 1)"
assert "a budget file without the slowdown figure fails closed" 2 $?
assert_contains "the missing slowdown figure is named" "$out" "suite_slowdown_warn"
cp "$sp/budget.yml" "$sp/budget.none"
for limit in 1 fast '1.15\nsuite_slowdown_warn: 1.15'; do
  { cat "$sp/budget.none" && printf 'suite_slowdown_warn: %b\n' "$limit"; } >"$sp/budget.yml"
  out="$(speed_run "$mix" 1 1)"
  assert "a slowdown figure of '$limit' fails closed" 2 $?
  assert_contains "the bad slowdown figure is named" "$out" "suite_slowdown_warn"
done

# The committed tables, read by default for the real suite: every file at its
# table time, on one shard. The budget is a wide one, so that a table refresh
# cannot fail this.
write_budget "$sp/wide.yml" 1000 1000 1000
awk -F'\t' -v tests="$REPO_ROOT/tests" '
  !/^#/ { t[$1] = $2 }
  END {
    printf "planwright-test-timing\t2\tclock=fixture\tjobs=4\tpool=4\tshard=1/1\n"
    while ((("ls " tests) | getline f) > 0) if (f ~ /\.sh$/) printf "file\t%s\t%s\t0\n", f, (f in t ? t[f] : 5)
    printf "suite\twall\t100\n"
  }' "$REPO_ROOT/config/test-durations.tsv" >"$sp/real.tsv"
out="$(/bin/bash "$CHECKER" --mode ci --budget "$sp/wide.yml" --report "$sp/real.tsv" 2>&1)"
assert "the committed speed and duration tables are read by default" 0 $?
assert_contains "the default run divides out the runner's speed" "$out" "as measured"

# ---------------------------------------------------------------------------
# 9. A suite that discovers zero test files, or does not exist, fails closed:
#    a report cannot be checked against nothing.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/nosuite"
out="$(/bin/bash "$CHECKER" --suite "$tmp/nosuite" --report "$tmp/report.tsv" --budget "$tmp/budget.yml" --mode ci 2>&1)"
assert "a suite with no test files fails closed" 2 $?
assert_contains "the zero-file failure says so" "$out" "no *.sh test files"
out="$(/bin/bash "$CHECKER" --suite "$tmp/absent" --report "$tmp/report.tsv" --budget "$tmp/budget.yml" --mode ci 2>&1)"
assert "a missing suite directory fails closed" 2 $?

# ---------------------------------------------------------------------------
# 10. The report is printed ranked slowest-first so the CI log doubles as
#     the baseline a budget is derived from; CI mode prints every file, local
#     mode the slowest few unless --all.
# ---------------------------------------------------------------------------
write_report "$tmp/report.tsv" 5 test-alpha.sh=0.5 test-beta.sh=3 test-gamma.sh=1
out="$(run_check --mode ci)"
assert "the ranked run passes" 0 $?
beta_pos="${out%%test-beta.sh*}"
gamma_pos="${out%%test-gamma.sh*}"
alpha_pos="${out%%test-alpha.sh*}"
if [ "${#beta_pos}" -lt "${#gamma_pos}" ] && [ "${#gamma_pos}" -lt "${#alpha_pos}" ]; then
  echo "ok: files are ranked slowest-first"
else
  echo "FAIL: files are not ranked slowest-first: $out" >&2
  failures=$((failures + 1))
fi
assert_contains "the ranking states the per-file budget" "$out" "per-file budget 10"
assert_contains "the ranking states the mean-per-file budget" "$out" "mean-per-file budget 30s"

# ---------------------------------------------------------------------------
# A slow file the pull request does not change (core-rewrite REQ-G1.4,
# REQ-G1.19): scripts/retry-slow-tests.sh ran it once more and added what came
# of it to the report as a `retry` row. It is reported with its first time and
# that, and fails nothing; a slow file with no such row fails as ever.
# ---------------------------------------------------------------------------
retried="$tmp/retried.tsv"
# write_retried <name>=<first>... -- <name>=<second>...
write_retried() {
  rt_first=()
  while [ "$1" != -- ]; do
    rt_first+=("$1")
    shift
  done
  shift
  write_report "$retried" 12 "${rt_first[@]}"
  for rt_entry in "$@"; do
    printf 'retry\t%s\t%s\n' "${rt_entry%%=*}" "${rt_entry#*=}" >>"$retried"
  done
}
run_retried() {
  /bin/bash "$CHECKER" --mode ci --suite "$suite" --budget "$tmp/budget.yml" --report "$retried" 2>&1
}
printf 'an earlier step\n' >"$tmp/summary"
write_retried test-alpha.sh=12 test-beta.sh=1 test-gamma.sh=1 -- test-alpha.sh=4
out="$(GITHUB_STEP_SUMMARY="$tmp/summary" run_retried)"
assert "a slow file that ran again does not fail" 0 $?
assert_contains "both its times are reported" "$out" "test-alpha.sh (12s, then 4s)"
assert_contains "the run summary has both times" "$(cat "$tmp/summary")" "test-alpha.sh (12s, then 4s)"
assert_contains "the clean line does not hide it" "$out" "1 over it, not changed by the pull request"
assert_contains "its second time does not enter the mean" "$out" "mean file time 4.667s over 3 files"

write_retried test-alpha.sh=12 test-beta.sh=1 test-gamma.sh=1 -- test-alpha.sh=13.5
out="$(run_retried)"
assert "a second time over the budget does not fail either" 0 $?
assert_contains "the second slow time is reported" "$out" "test-alpha.sh (12s, then 13.5s)"

# A retry that failed, or could not be run, is named and fails nothing.
write_retried test-alpha.sh=12 test-beta.sh=11 test-gamma.sh=1 -- test-alpha.sh=failed test-beta.sh=not-run
: >"$tmp/summary"
out="$(GITHUB_STEP_SUMMARY="$tmp/summary" run_retried)"
assert "a retry that failed and one that could not be run fail nothing" 0 $?
assert_contains "the report names both" "$out" "test-alpha.sh (12s, then failed) test-beta.sh (11s, could not be run again)"
assert_contains "so does the run summary" "$(cat "$tmp/summary")" "test-alpha.sh (12s, then failed) test-beta.sh (11s, could not be run again)"
assert_contains "the table marks the one that failed" "$out" "test-alpha.sh  >= per-file budget, failed when run again"
assert_contains "and the one that could not be run" "$out" "test-beta.sh  >= per-file budget, could not be run again"

write_retried test-alpha.sh=12 test-beta.sh=11 test-gamma.sh=1 -- test-alpha.sh=4
out="$(run_retried)"
assert "a slow file that did not run again fails beside one that did" 1 $?
assert_contains "the failure names the file that did not run again" "$out" "per-file budget of 10s: test-beta.sh (11s)"
assert_not_contains "the failure does not name the one that did" "$out" "FAIL: file(s) at or over the per-file budget of 10s: test-alpha.sh"
assert_contains "the one that did is still reported" "$out" "test-alpha.sh (12s, then 4s)"

write_budget "$tmp/budget.yml" 10 4
write_retried test-alpha.sh=12 test-beta.sh=1 test-gamma.sh=1 -- test-alpha.sh=4
out="$(run_retried)"
assert "the mean still fails beside a file that ran again" 1 $?
write_budget "$tmp/budget.yml" 10 30
write_report "$tmp/r1.tsv" 20 test-alpha.sh=12 test-beta.sh=2
printf 'retry\ttest-alpha.sh\t4\n' >>"$tmp/r1.tsv"
write_report "$tmp/r2.tsv" 8 test-gamma.sh=3
out="$(run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv")"
assert "so does the slowest shard" 1 $?
assert_contains "the failure names the shard alone" "$out" "FAIL: slowest shard wall-clock 20s"

# A retry row the gate cannot place is a report it cannot trust.
write_retried test-alpha.sh=12 test-beta.sh=1 test-gamma.sh=1 -- test-delta.sh=4
out="$(run_retried)"
assert "a retry of a file the report does not hold fails closed" 2 $?
assert_contains "the message names that file" "$out" "test-delta.sh"
write_retried test-alpha.sh=12 test-beta.sh=1 test-gamma.sh=1 -- test-alpha.sh=4 test-alpha.sh=5
run_retried >/dev/null
assert "a file retried twice fails closed" 2 $?
write_retried test-alpha.sh=12 test-beta.sh=1 test-gamma.sh=1 -- test-alpha.sh=soon
run_retried >/dev/null
assert "a retry with neither a number nor a known word fails closed" 2 $?
write_report "$tmp/r1.tsv" 5 test-alpha.sh=12 test-beta.sh=2
write_report "$tmp/r2.tsv" 8 test-gamma.sh=3
printf 'retry\ttest-alpha.sh\t4\n' >>"$tmp/r2.tsv"
run_multi --report "$tmp/r1.tsv" --report "$tmp/r2.tsv" >/dev/null
assert "a retry in another shard's report fails closed" 2 $?

# Argument handling.
out="$(run_check --mode ci --bogus)"
assert "an unknown option fails closed" 2 $?
assert_contains "the unknown-option failure names it" "$out" "--bogus"
out="$(/bin/bash "$CHECKER" --help 2>&1)"
assert "--help exits clean" 0 $?
assert_contains "--help records the bump-consciously rule" "$out" "bump"
assert_contains "--help records the CI/local split" "$out" "warns"

# ---------------------------------------------------------------------------
# 11. The committed budget file and the real suite: a synthetic report that
#     names every real tests/*.sh file with a tiny time passes against the
#     committed budgets, proving the budget file parses and the discovery
#     covers the whole suite. (The real report is not asserted here: it is
#     written by the suite run this test is part of.)
# ---------------------------------------------------------------------------
{
  printf 'planwright-test-timing\t2\tclock=fixture\tjobs=1\tpool=1\n'
  for f in "$REPO_ROOT"/tests/*.sh; do
    printf 'file\t%s\t0.001\t0.000\n' "${f##*/}"
  done
  printf 'suite\twall\t0.5\n'
} >"$tmp/real-report.tsv"
out="$(/bin/bash "$CHECKER" --suite "$REPO_ROOT/tests" --report "$tmp/real-report.tsv" --budget "$REPO_ROOT/config/test-time-budget.yml" --mode ci 2>&1)"
assert "the committed budget file parses against the real suite" 0 $?
real_count="$(printf '%s' "$out" | sed -n 's/.*clean (\([0-9]*\) files.*/\1/p')"
if [ -n "$real_count" ] && [ "$real_count" -ge 100 ]; then
  echo "ok: discovery reached the whole real suite ($real_count files)"
else
  echo "FAIL: discovery covered implausibly few real files (got '$real_count')" >&2
  failures=$((failures + 1))
fi
if grep -qi 'bump' "$REPO_ROOT/config/test-time-budget.yml" && grep -qi 'warn' "$REPO_ROOT/config/test-time-budget.yml"; then
  echo "ok: the budget file's header documents the bump rule and the CI/local split"
else
  echo "FAIL: config/test-time-budget.yml does not document the bump rule and the CI/local split" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# 12. Wiring: the gate is a mise task in the check aggregate, ordered after
#     the suite through a depends edge, so it reads a fresh report and never
#     runs the suite itself.
# ---------------------------------------------------------------------------
if grep -q '^\[tasks\."check:test-time"\]' "$REPO_ROOT/mise.toml"; then
  echo "ok: check:test-time is defined as a mise task"
else
  echo "FAIL: mise.toml defines no check:test-time task" >&2
  failures=$((failures + 1))
fi
if grep -q '^  "check:test-time",' "$REPO_ROOT/mise.toml"; then
  echo "ok: check:test-time is wired into the check aggregate"
else
  echo "FAIL: check:test-time is not in the check aggregate's depends list" >&2
  failures=$((failures + 1))
fi
if awk '/^\[tasks\."check:test-time"\]/{f=1;next} /^\[/{f=0} f && /^depends = \["test"\]/{found=1} END{exit !found}' "$REPO_ROOT/mise.toml"; then
  echo "ok: check:test-time depends on test"
else
  echo "FAIL: the check:test-time task does not declare depends = [\"test\"]" >&2
  failures=$((failures + 1))
fi
# The Go lint, vulnerability scan, fuzz, race and coverage runs load the
# machine, so under `mise run check` they wait for the suite, whose timing
# tests a loaded machine would slow.
for task in lint:go scan:go-vuln check:go-fuzz check:go-race check:go-coverage; do
  if awk -v t="[tasks.\"$task\"]" '$0 == t {f=1;next} /^\[/{f=0} f && /^wait_for = \[.*"test"/{found=1} END{exit !found}' "$REPO_ROOT/mise.toml"; then
    echo "ok: $task waits for the test suite"
  else
    echo "FAIL: the $task task's wait_for does not name test" >&2
    failures=$((failures + 1))
  fi
done
if grep -q '^tests/\.timing-report\.tsv$' "$REPO_ROOT/.gitignore"; then
  echo "ok: the timing report path is gitignored"
else
  echo "FAIL: .gitignore does not ignore tests/.timing-report.tsv" >&2
  failures=$((failures + 1))
fi

# ---------------------------------------------------------------------------
# 13. CI wiring: a plan job sets the shard count, the suite runs in that many
#     shard jobs, and the gate runs in the
#     aggregate job whose id `check` is the status branch protection and the
#     ready-flip tooling read. That job must run whatever the jobs it needs
#     did unless its run was cancelled, fail unless they all passed, and judge
#     every shard's report at once.
# ---------------------------------------------------------------------------
ci="$REPO_ROOT/.github/workflows/ci.yml"
job_block() {
  awk -v want="  $1:" '
    $0 == want { f = 1; next }
    f && /^  [A-Za-z0-9_-]+:[ \t]*$/ { exit }
    f && !/^[ \t]*#/ { print }
  ' "$ci"
}
check_block="$(job_block check)"
test_block="$(job_block test)"
plan_block="$(job_block plan)"
lint_block="$(job_block lint)"
core_block="$(job_block core)"
core_race_block="$(job_block core-race)"
# The check job's gate step runs scripts/ci-check-gate.sh, which
# tests/test-ci-scripts.sh runs over every result; here each job the check job
# needs is held to be one that script requires.
gate_script="$(cat "$REPO_ROOT/scripts/ci-check-gate.sh")"
# The expected strings are workflow text, so `$` and `${{` in them are literal.
# shellcheck disable=SC2016
{
  assert_contains "the core job runs the core's Go gate" "$core_block" "run: /bin/sh scripts/ci-core.sh check:go"
  assert_contains "the core-race job runs the race detector" "$core_race_block" "run: /bin/sh scripts/ci-core.sh check:go-race"
  assert_contains "the core job's checkout keeps no token" "$core_block" "persist-credentials: false"
  assert_contains "the core-race job's checkout keeps no token" "$core_race_block" "persist-credentials: false"
  assert_contains "the core job warms its Go cache from an older key" "$core_block" "restore-keys: core-go-"
  assert_contains "the core-race job warms its Go cache from an older key" "$core_race_block" "restore-keys: core-race-go-"
  # An exact key hit never saves again, so each key names the Go sources too,
  # or the build, fuzz and lint caches would stop refreshing.
  assert_contains "the core job's cache key names the Go sources" "$core_block" \
    "key: core-go-\${{ hashFiles('core/go.sum', 'mise.toml') }}-\${{ hashFiles('core/**/*.go', 'core/.golangci.yml') }}"
  assert_contains "the core-race job's cache key names the Go sources" "$core_race_block" \
    "key: core-race-go-\${{ hashFiles('core/go.sum', 'mise.toml') }}-\${{ hashFiles('core/**/*.go') }}"
  assert_contains "the core job keeps a failed fuzz run's inputs" "$core_block" "path: core/**/testdata/fuzz/**"
  assert_contains "the core job uploads them only when it failed" "$core_block" "if: failure()"
  assert_contains "the check job reads the core job's result" "$check_block" 'CORE_RESULT: ${{ needs.core.result }}'
  assert_contains "the check job reads the core-race job's result" "$check_block" \
    'CORE_RACE_RESULT: ${{ needs.core-race.result }}'
  assert_contains "ci.yml has an aggregate check job needing lint, the core jobs, plan, test, every platform job, and the core build and smoke" "$check_block" \
    "needs: [lint, core, core-race, plan, test, macos-suite, macos-smoke, alpine-suite, alpine-smoke, core-dist, core-smoke]"
  assert_contains "the check job runs the gate script" "$check_block" "run: /bin/sh scripts/ci-check-gate.sh"
  assert_contains "the gate fails unless every result it reads is success" "$gate_script" '[ "$r" = success ] || exit 1'
  assert_contains "the check job fails unless the core job passed" "$gate_script" '"${CORE_RESULT-}"'
  assert_contains "the check job fails unless the core-race job passed" "$gate_script" '"${CORE_RACE_RESULT-}"'
  assert_contains "the check job runs whatever its needs did, unless its run was cancelled" "$check_block" 'if: ${{ !cancelled() }}'
  assert_contains "the check job fails unless lint passed" "$gate_script" '"${LINT_RESULT-}"'
  assert_contains "the check job fails unless the plan passed" "$gate_script" '"${PLAN_RESULT-}"'
  assert_contains "the check job fails unless every shard passed" "$gate_script" '"${TEST_RESULT-}"'
  assert_contains "the plan job runs the planner" "$plan_block" 'shards=$(/bin/bash scripts/run-tests.sh --plan-shards)'
  assert_contains "the plan job hands the list on" "$plan_block" 'shards: ${{ steps.plan.outputs.shards }}'
  assert_contains "the test job waits for the plan" "$test_block" "needs: plan"
  assert_contains "the matrix is the planned list" "$test_block" 'shard: ${{ fromJSON(needs.plan.outputs.shards) }}'
  assert_contains "the check job reads every shard's report" "$check_block" "pattern: timing-report-*"
  assert_contains "the check job runs the gate over the reports" "$check_block" \
    '/bin/bash scripts/check-test-time.sh "$@"'
  assert_contains "the check job passes each report as --report" "$check_block" 'set -- "$@" --report "$r"'
  assert_contains "the test job runs one shard of the suite" "$test_block" 'mise run test -- --shard "$SHARD/$SHARDS"'
  assert_contains "the shard count comes from the matrix" "$test_block" 'SHARDS: ${{ strategy.job-total }}'
  assert_contains "each shard runs slow files the pull request does not change once more" "$test_block" \
    '/bin/bash scripts/retry-slow-tests.sh --base "origin/$BASE_REF"'
  assert_contains "the second times join the shard's own report" "$test_block" '--report "$RUNNER_TEMP/timing-report.tsv"'
  assert_contains "a push to main runs no file again" "$test_block" "if: github.event_name == 'pull_request'"
  assert_contains "each shard logs its runner's speed" "$test_block" 'run: /bin/sh scripts/ci-runner-speed.sh'
  assert_contains "each shard uploads its timing report" "$test_block" 'name: timing-report-${{ matrix.shard }}'
  assert_contains "the lint job runs every gate but the suite and the core jobs' gates" "$lint_block" "mise run check:non-test"
}

# ---------------------------------------------------------------------------
# 14. The macOS and Alpine suites run sharded like the test job, and `check`
#     joins them: a failed, cancelled, or skipped Alpine shard fails it on
#     every run, and a macOS shard or the macOS install smoke on a push to
#     main, the only event macOS runs on. macOS takes the runner and the
#     shard list scripts/ci-mac-plan.sh prints; Alpine takes the planned
#     list.
# ---------------------------------------------------------------------------
macos_block="$(job_block macos-suite)"
smoke_block="$(job_block macos-smoke)"
alpine_block="$(job_block alpine-suite)"
alpine_smoke_block="$(job_block alpine-smoke)"
# shellcheck disable=SC2016
{
  assert_contains "the check job reads the macOS suite's result" "$check_block" 'MACOS_SUITE_RESULT: ${{ needs.macos-suite.result }}'
  assert_contains "the check job reads the macOS smoke's result" "$check_block" 'MACOS_SMOKE_RESULT: ${{ needs.macos-smoke.result }}'
  assert_contains "the check job reads the Alpine suite's result" "$check_block" 'ALPINE_RESULT: ${{ needs.alpine-suite.result }}'
  assert_contains "the check job reads the Alpine smoke's result" "$check_block" 'ALPINE_SMOKE_RESULT: ${{ needs.alpine-smoke.result }}'
  assert_contains "the check job fails unless the Alpine smoke passed" "$gate_script" '"${ALPINE_SMOKE_RESULT-}"'
  assert_contains "the check job reads the core smoke's result" "$check_block" 'CORE_SMOKE_RESULT: ${{ needs.core-smoke.result }}'
  assert_contains "the check job fails unless the core smoke passed" "$gate_script" '"${CORE_SMOKE_RESULT-}"'
  assert_contains "the core smoke runs on the build it is handed" "$(job_block core-smoke)" 'needs: core-dist'
  assert_contains "the check job reads the core build's result" "$check_block" 'CORE_DIST_RESULT: ${{ needs.core-dist.result }}'
  assert_contains "the check job fails unless the core build passed" "$gate_script" '"${CORE_DIST_RESULT-}"'
  assert_contains "the core smoke covers glibc" "$(job_block core-smoke)" '"$GLIBC_IMAGE" /bin/sh scripts/core-install-smoke.sh /release'
  assert_contains "the core smoke covers musl and busybox" "$(job_block core-smoke)" '"$MUSL_IMAGE" /bin/sh scripts/core-install-smoke.sh /release'
  assert_not_contains "the Alpine install smoke does not wait on the core build" "$alpine_smoke_block" 'core-dist'
  assert_contains "the check job fails unless the Alpine suite passed" "$gate_script" '"${ALPINE_RESULT-}"'
  # tests/test-ci-scripts.sh holds the verdict script to passing only success,
  # or a cancel or skip caused by a newer push to main.
  assert_contains "on a push to main the check job judges the macOS suite and smoke" "$check_block" \
    '/bin/sh scripts/ci-mac-results.sh "macos-suite=$MACOS_SUITE_RESULT"'
  assert_contains "the macOS verdict reads the smoke's result too" "$check_block" \
    '"macos-smoke=$MACOS_SMOKE_RESULT"'
  assert_contains "the macOS suite runs on a push to main only" "$macos_block" "if: \${{ github.event_name == 'push' && needs.plan.outputs.mac_turn != 'superseded' }}"
  assert_contains "the macOS smoke runs on a push to main only" "$smoke_block" "if: \${{ github.event_name == 'push' && needs.core-dist.outputs.mac_turn != 'superseded' }}"
  assert_contains "the macOS shard list comes from the plan's runner choice" "$macos_block" \
    'shard: ${{ fromJSON(needs.plan.outputs.mac_shards) }}'
  assert_contains "the plan job hands on the macOS runner and its shards" "$plan_block" \
    'mac_shards: ${{ steps.mac.outputs.shards }}'
  assert_contains "the plan job runs the macOS plan script" "$plan_block" \
    'run: /bin/sh scripts/ci-mac-plan.sh >>"$GITHUB_OUTPUT"'
  assert_contains "the macOS plan reads the event" "$plan_block" 'EVENT: ${{ github.event_name }}'
  assert_contains "the macOS plan reads the repository variable" "$plan_block" 'SWITCH: ${{ vars.PLANWRIGHT_MAC_RUNNER }}'
  assert_not_contains "no pull request is routed to the self-hosted runner" "$plan_block" 'pull_request'
  mac_ro="$(printf '%s\n' "$macos_block" | grep '^    runs-on: ')"
  assert_contains "the macOS suite falls back to GitHub's hosted macOS" "$mac_ro" "|| 'macos-latest' }}"
  assert_contains "the macOS smoke runs where the suite does" "$(printf '%s\n' "$smoke_block" | grep '^    runs-on: ')" "$mac_ro"
  assert_contains "the macOS shard count comes from the matrix" "$macos_block" 'SHARDS: ${{ strategy.job-total }}'
  assert_contains "each macOS job runs one shard" "$macos_block" '"$mise_bin" run test -- --shard "$SHARD/$SHARDS"'
  assert_contains "every macOS shard requires the BSD awk" "$macos_block" 'PLANWRIGHT_TEST_REQUIRE_BSD_AWK: "1"'
  assert_contains "every macOS shard narrows PATH to the system tools" "$macos_block" 'PATH="$allow:/usr/bin:/bin:/usr/sbin:/sbin"'
  assert_not_contains "no macOS shard runs the install smoke" "$macos_block" "install-smoke.sh"
  assert_contains "the macOS install smoke runs once, in its own job" "$smoke_block" "/bin/sh scripts/install-smoke.sh"
  assert_not_contains "the macOS smoke job runs no suite" "$smoke_block" "run test"
  assert_contains "the Alpine suite waits for the plan" "$alpine_block" "needs: plan"
  assert_contains "the Alpine matrix is the planned list" "$alpine_block" 'shard: ${{ fromJSON(needs.plan.outputs.shards) }}'
  assert_contains "the Alpine shard count comes from the matrix" "$alpine_block" 'SHARDS: ${{ strategy.job-total }}'
  assert_contains "each Alpine job runs one shard as the suite user" "$alpine_block" \
    "su suite -c \"mise run test -- --shard \$SHARD/\$SHARDS\""
  assert_not_contains "no Alpine shard runs the install smoke" "$alpine_block" "install-smoke.sh"
  assert_contains "the Alpine smoke runs once, in its own job, as the unprivileged user" "$alpine_smoke_block" \
    "su suite -c '/bin/sh scripts/install-smoke.sh'"
  assert_not_contains "the Alpine smoke job is not sharded" "$alpine_smoke_block" "matrix:"
  suite_image="$(printf '%s\n' "$alpine_block" | grep -m1 'image: alpine')"
  assert_contains "the Alpine suite names an Alpine image" "$suite_image" 'image: alpine:'
  assert_contains "the Alpine suite's image is pinned by digest" "$suite_image" '@sha256:'
  assert_contains "the Alpine smoke runs on the suite's pinned image" "$alpine_smoke_block" "$suite_image"
  assert_contains "the Alpine smoke asserts dash is /bin/sh" "$alpine_smoke_block" 'test "$(readlink -f /bin/sh)" = /usr/bin/dash'
  assert_contains "the Alpine smoke asserts awk is busybox" "$alpine_smoke_block" \
    'test "$(readlink -f "$(command -v awk)")" = /bin/busybox'
  assert_contains "the Alpine smoke asserts sed is busybox" "$alpine_smoke_block" \
    'test "$(readlink -f "$(command -v sed)")" = /bin/busybox'
}

# mac_plan <name> <event> <switch> <runner> <shards>: what the plan script
# hands $GITHUB_OUTPUT, exiting 0.
mac_plan() {
  rc=0
  got="$(EVENT="$2" SWITCH="$3" GITHUB_REPOSITORY=acme/widgets GITHUB_STEP_SUMMARY="$tmp/mac-summary" \
    /bin/sh "$REPO_ROOT/scripts/ci-mac-plan.sh" 2>"$tmp/mac-err")" || rc=$?
  if [ "$rc" -eq 0 ] && [ "$got" = "runner=$4
shards=$5" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (exit $rc, got '$got'): $(cat "$tmp/mac-err")" >&2
    failures=$((failures + 1))
  fi
}
ten='[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]'
mac_plan "a push runs ten shards on hosted macOS" push '' hosted "$ten"
assert_contains "the run summary names the runner and its shards" "$(cat "$tmp/mac-summary")" \
  "macOS jobs: hosted runner, $ten shards"
mac_plan "an unknown runner choice stays on hosted macOS" push offload hosted "$ten"
mac_plan "only a push reaches the self-hosted runner" pull_request self-hosted hosted "$ten"
mac_plan "the self-hosted runner takes four shards" push self-hosted self-hosted '[1, 2, 3, 4]'

# mac_plan_fails <name> <summary file> [<arg>]: a plan that cannot be made
# fails its step and hands on no output.
mac_plan_fails() {
  name=$1
  summary=$2
  shift 2
  rc=0
  got="$(EVENT=push SWITCH='' GITHUB_REPOSITORY=acme/widgets GITHUB_STEP_SUMMARY="$summary" \
    /bin/sh "$REPO_ROOT/scripts/ci-mac-plan.sh" "$@" 2>"$tmp/mac-err")" || rc=$?
  if [ "$rc" -ne 0 ] && [ -z "$got" ]; then
    echo "ok: $name"
  else
    echo "FAIL: $name (exit $rc, got '$got'): $(cat "$tmp/mac-err")" >&2
    failures=$((failures + 1))
  fi
}
mac_plan_fails "a run summary that cannot be written fails the macOS plan" "$tmp/no-such-dir/summary"
mac_plan_fails "an argument fails the macOS plan" "$tmp/mac-summary" extra

# scripts/refresh-test-durations-ci.sh picks the Linux shard jobs by the
# `test (shard ` name prefix, so the platform shards are named by their job id.
for job in macos-suite alpine-suite; do
  # shellcheck disable=SC2016
  assert_contains "$job's shards are named by the job id" "$(job_block "$job")" \
    "    name: $job (shard \${{ matrix.shard }}/\${{ strategy.job-total }})"
done

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all check-test-time tests passed"
