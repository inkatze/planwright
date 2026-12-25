#!/usr/bin/env bash
# check-test-time.sh — test wall-clock budget gate.
#
# The shell suite's wall-clock only ever grows, and nobody revisits a green
# gate: the observation that motivated this guard was a suite that had crept
# from seconds to minutes one harmless-looking fixture at a time. This gate
# makes that creep a reviewed decision instead of an accident, the way
# check-instructions.sh does for instruction size: explicit committed budgets,
# and a bump is a conscious edit in the PR that needs it.
#
# Three budgets, read from config/test-time-budget.yml: a per-file ceiling that
# applies to every test file alike, a ceiling on the mean file time over the
# whole suite, and a per-shard ceiling on the slowest shard of a sharded run.
# A measured time GREATER THAN OR EQUAL TO its budget trips, the same boundary
# convention check-instructions uses. The mean, unlike a suite total, does not
# grow with the file count: adding files is free, and only a suite that got
# slower per file trips it. The same file holds the shard planner's target
# (scripts/run-tests.sh --plan-shards), which this gate holds under the
# per-shard ceiling so the planner never aims at a failing shard.
#
# The gate never runs the suite. It reads the timing report scripts/run-tests.sh
# persists after each run (tests/.timing-report.tsv by default), so wiring it
# after `test` in the `check` aggregate costs one file read, not a second suite
# pass against ci.yml's job timeout. That makes the report's completeness the
# whole game, so the accounting is positive: every discovered tests/*.sh file
# must have exactly one entry, an entry for a file that no longer exists means
# the report describes a different suite than the one on disk, and a report
# that is missing, empty, or malformed is exit 2, never a pass. None of that
# is softened by the local mode below — it is structural, not a verdict.
#
# The report is version 2: each file row carries the file's execution time and,
# beside it, the time the file waited for a machine-wide test-pool ticket.
# Only the execution time is budgeted, so a busy machine cannot make a file
# look slow; the suite wall-clock row includes that waiting. A version-1
# report predates the wait column and is refused rather than misread.
#
# Several reports, one per CI shard (scripts/run-tests.sh --shard), are judged
# as one suite: --report repeats, the reports' file rows together must name
# every discovered file exactly once, and each report must be well formed with
# its own wall-clock row. The mean is taken over every file row of every
# report, so it reads the same whatever the shard count. The per-shard budget
# is judged on the slowest report's wall-clock, the longest the aggregate
# status waits on any one Linux runner (it also waits on the macOS and Alpine
# shards, which feed no report), and applies when there are several reports
# or a lone one is a shard's (its header names the shard).
#
# A file the duration table has no row for is weighed at the mean by the
# shard split and the planner, so a table missing more than
# untimed_warn_percent of the suite warns (never fails) that it needs a
# refresh; one timing under half of a report's files cannot give its runner's
# speed, which is exit 2. The table is read only for the default suite or with
# --durations.
#
# A pull request does not fail for a slow file it does not change. CI's shard
# runs such a file once more (scripts/retry-slow-tests.sh) and adds a `retry`
# row after its report's own rows, holding the second time, `failed`, or
# `not-run`; a file at or over the per-file budget with that row is reported with
# both, whatever the second. The row decides nothing else: the first time is the
# one ranked and counted in the mean. A slow file without it fails.
#
# CI hard-fails, local warns. The budgets are measured on the reference runner
# (GitHub Actions), and a dev box differs from it in core count, contention,
# and platform cost by factors that swamp any headroom: one contended local
# run measured a file at 75x its runner time. So on the runner an overrun
# fails `mise run check`; anywhere else the same overrun prints a loud warning
# naming the file and the fact that CI would fail, and exits 0. The mode
# derives from GITHUB_ACTIONS and can be forced with --mode.
#
# Runner speed (--speeds). CI's runners differ by about 1.7x, so each report's
# own speed (scripts/group-speeds.awk) is divided out of the mean: a slow
# runner does not trip it, a fast one does not hide slower files. That also
# divides out a slowdown every file shares, so the shards' average speed is
# compared with main's recent runs, in config/test-group-speeds.tsv, and from
# suite_slowdown_warn on it warns, in CI also in the run's summary
# (GITHUB_STEP_SUMMARY). It never fails: slow runners look the same in one run.
# A table it cannot read is exit 2.
#
# The ranked table this prints is also the baseline a budget is derived from:
# CI mode prints every file so the job log carries the whole distribution.
#
# Usage:
#   check-test-time.sh [--mode ci|local] [--suite <dir>] [--report <path>]...
#                      [--budget <path>] [--durations <path>] [--speeds <path>] [--all]
#   check-test-time.sh --help | -h
#
# Exit codes: 0 within budget (or local mode), 1 a budget tripped in CI mode,
# 2 usage, an unreadable budget or table, or a report the gate cannot trust.
#
# Portable bash 3.2 / BSD tooling; no fish/mise/tmux/Ansible.
set -u

LC_ALL=C
export LC_ALL

unset CDPATH

self_dir="$(cd "$(dirname "$0")" && pwd -P)"
repo_root="$(cd "$(dirname "$0")/.." && pwd -P)"

# Display sanitizer for untrusted content headed for the terminal (echo
# discipline, doctrine/security-posture.md): test-file names are PR-authored
# and every path argument is caller-supplied. The inline fallback keeps
# diagnostics safe when the shared helper cannot be sourced.
sanitize_printable() {
  _sp=$(printf '%s' "$1" | tr -d '\000-\037\177\200-\237' 2>/dev/null) || _sp=''
  if [ -z "$_sp" ] && [ $# -ge 2 ]; then
    _sp=$2
  fi
  printf '%s' "$_sp"
}
if [ -r "$self_dir/echo-safety.sh" ]; then
  # shellcheck source=scripts/echo-safety.sh
  . "$self_dir/echo-safety.sh"
fi

fail_closed() {
  echo "check-test-time: $1" >&2
  exit 2
}

usage() {
  cat <<'EOF'
check-test-time.sh — fail (in CI) or warn (locally) when the test suite's
measured wall-clock reaches a committed budget.

Usage:
  check-test-time.sh [--mode ci|local] [--suite <dir>] [--report <path>]...
                     [--budget <path>] [--durations <path>] [--speeds <path>] [--all]
  check-test-time.sh --help | -h

  --mode    ci: an overrun fails (exit 1). local: it warns loudly and exits 0.
            Default: ci when GITHUB_ACTIONS=true, local otherwise.
  --suite   the test directory whose *.sh files must all be in the report
            (default: <repo>/tests)
  --report  the timing report scripts/run-tests.sh wrote
            (default: <suite>/.timing-report.tsv); repeat it for the
            reports of a sharded run, which are judged as one suite
  --budget  the committed budgets (default: <repo>/config/test-time-budget.yml)
  --durations
            the duration table the shard split reads, checked for files it
            has no row for, and what --speeds measures against, so required
            with it (default: <repo>/config/test-durations.tsv when --suite is
            not given; none otherwise)
  --speeds  how fast main's recent shards ran, measured against --durations:
            divides each report's runner speed out of the mean and judges the
            shards' average speed (default: <repo>/config/test-group-speeds.tsv
            when --suite is not given; none otherwise)
  --all     print every file in the ranked table, not only the slowest few
            (CI mode always prints every file so the log carries the baseline)

Budgets: per_file_seconds applies to every file, except that one with a `retry`
row (scripts/retry-slow-tests.sh: a pull request does not change it) is reported
with what a second run gave instead of failing; suite_mean_file_seconds to
the mean of every file's time; shard_wall_seconds to the slowest report's
wall-clock, when there are several reports or a lone shard report. Measured >=
budget trips.
With --speeds the mean is judged with each report's runner speed divided out,
and a sharded run whose average speed over that of main's recent runs reaches
suite_slowdown_warn warns, in CI also in the run's summary, and never fails: one
run cannot tell a slowdown shared by all tests from a draw of slow runners.
shard_target_seconds and shard_count_max are the shard planner's
(scripts/run-tests.sh --plan-shards); the target must sit under
shard_wall_seconds. More than untimed_warn_percent of the suite missing from
the duration table warns, in both modes, and never fails; with --speeds, a
report with under half its files in that table cannot be measured, which is
exit 2.

Never re-runs the suite: run `mise run test` (or `mise run check`, which orders
this after it) to refresh the report.

Fail-closed, in both modes: a report that is missing, empty, or malformed, an
entry missing for a discovered test file, an entry for a file the suite no
longer has, a budget file the gate cannot parse, or, with --speeds, a missing
or malformed speed table or a missing duration table is exit 2, never a pass.

Bumping a budget: a budget is raised only as a conscious, reviewed edit to the
budget file in the PR that needs it, with the measured baseline and the
headroom recorded in the file's comment; the file's header states the rule.
Measure on the reference runner (this gate's CI-mode log), never on a shared
dev box, and split or slim the offending file before reaching for the bump.
EOF
}

mode=""
suite=""
reports=()
budget=""
durations=""
speeds=""
show_all=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --mode | --suite | --report | --budget | --durations | --speeds)
      [ "$#" -ge 2 ] || fail_closed "$1 needs a value (see --help)"
      case "$1" in
        --mode) mode="$2" ;;
        --suite) suite="$2" ;;
        --report) reports+=("$2") ;;
        --budget) budget="$2" ;;
        --durations) durations="$2" ;;
        --speeds) speeds="$2" ;;
      esac
      shift 2
      ;;
    --all)
      show_all=1
      shift
      ;;
    --help | -h)
      [ "$#" -eq 1 ] || fail_closed "--help takes no other arguments"
      usage
      exit 0
      ;;
    *)
      fail_closed "unknown option: $(sanitize_printable "$1" "(unprintable)") (see --help)"
      ;;
  esac
done

if [ -z "$mode" ]; then
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    mode=ci
  else
    mode=local
  fi
fi
case "$mode" in
  ci | local) ;;
  *) fail_closed "unknown mode: $(sanitize_printable "$mode" "(unprintable)") (expected ci or local)" ;;
esac
[ "$mode" = ci ] && show_all=1

if [ -z "$suite" ]; then
  suite="$repo_root/tests"
  [ -n "$durations" ] || durations="$repo_root/config/test-durations.tsv"
  [ -n "$speeds" ] || speeds="$repo_root/config/test-group-speeds.tsv"
fi
[ "${#reports[@]}" -gt 0 ] || reports=("$suite/.timing-report.tsv")
[ -n "$budget" ] || budget="$repo_root/config/test-time-budget.yml"
safe_suite="$(sanitize_printable "$suite" "(unprintable path)")"
safe_report=""
for r in "${reports[@]}"; do
  [ -z "$safe_report" ] || safe_report="$safe_report, "
  safe_report="$safe_report$(sanitize_printable "$r" "(unprintable path)")"
done
safe_budget="$(sanitize_printable "$budget" "(unprintable path)")"

# --- Budgets ---------------------------------------------------------------
# A flat `key: value` file, read as data. Every line that is not a comment,
# blank, or the document marker must be one of the known keys with a
# positive number; anything else means the file is not the one this gate
# expects, and a budget it cannot trust is not a budget of zero.
[ -f "$budget" ] || fail_closed "budget file not found: $safe_budget"
[ -r "$budget" ] || fail_closed "budget file not readable: $safe_budget"

per_file=""
suite_mean=""
shard_wall=""
shard_target=""
shard_max=""
untimed_warn=""
slowdown_warn=""
is_positive_number() {
  case "$1" in
    '' | *[!0-9.]* | .* | *. | *.*.*) return 1 ;;
  esac
  awk -v v="$1" 'BEGIN { exit !(v + 0 > 0) }'
}
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    '' | '#'* | '---'*) continue ;;
  esac
  case "$line" in
    *[!' 	']*) ;;
    *) continue ;;
  esac
  key="${line%%:*}"
  val="${line#*:}"
  [ "$key" != "$line" ] || fail_closed "budget file line is not 'key: value': $(sanitize_printable "$line" "(unprintable)")"
  val="${val%%#*}"
  val="${val#"${val%%[! 	]*}"}"
  val="${val%"${val##*[! 	]}"}"
  case "$key" in
    per_file_seconds)
      [ -z "$per_file" ] || fail_closed "budget file sets per_file_seconds twice"
      is_positive_number "$val" || fail_closed "per_file_seconds is not a positive number: $(sanitize_printable "$val" "(unprintable)")"
      per_file="$val"
      ;;
    suite_mean_file_seconds)
      [ -z "$suite_mean" ] || fail_closed "budget file sets suite_mean_file_seconds twice"
      is_positive_number "$val" || fail_closed "suite_mean_file_seconds is not a positive number: $(sanitize_printable "$val" "(unprintable)")"
      suite_mean="$val"
      ;;
    shard_target_seconds)
      [ -z "$shard_target" ] || fail_closed "budget file sets shard_target_seconds twice"
      is_positive_number "$val" || fail_closed "shard_target_seconds is not a positive number: $(sanitize_printable "$val" "(unprintable)")"
      shard_target="$val"
      ;;
    shard_count_max)
      [ -z "$shard_max" ] || fail_closed "budget file sets shard_count_max twice"
      case "$val" in
        [1-9] | [1-9][0-9]) ;;
        *) fail_closed "shard_count_max is not a whole number from 1 to 99: $(sanitize_printable "$val" "(unprintable)")" ;;
      esac
      shard_max="$val"
      ;;
    untimed_warn_percent)
      [ -z "$untimed_warn" ] || fail_closed "budget file sets untimed_warn_percent twice"
      if ! is_positive_number "$val" || ! awk -v p="$val" 'BEGIN { exit !(p + 0 <= 100) }'; then
        fail_closed "untimed_warn_percent is not a positive number up to 100: $(sanitize_printable "$val" "(unprintable)")"
      fi
      untimed_warn="$val"
      ;;
    suite_slowdown_warn)
      [ -z "$slowdown_warn" ] || fail_closed "budget file sets suite_slowdown_warn twice"
      if ! is_positive_number "$val" || ! awk -v m="$val" 'BEGIN { exit !(m + 0 > 1) }'; then
        fail_closed "suite_slowdown_warn is not a number over 1: $(sanitize_printable "$val" "(unprintable)")"
      fi
      slowdown_warn="$val"
      ;;
    shard_wall_seconds)
      [ -z "$shard_wall" ] || fail_closed "budget file sets shard_wall_seconds twice"
      is_positive_number "$val" || fail_closed "shard_wall_seconds is not a positive number: $(sanitize_printable "$val" "(unprintable)")"
      shard_wall="$val"
      ;;
    *)
      fail_closed "budget file has an unknown key: $(sanitize_printable "$key" "(unprintable)")"
      ;;
  esac
done <"$budget"
[ -n "$per_file" ] || fail_closed "budget file sets no per_file_seconds: $safe_budget"
[ -n "$suite_mean" ] || fail_closed "budget file sets no suite_mean_file_seconds: $safe_budget"
[ -n "$shard_wall" ] || fail_closed "budget file sets no shard_wall_seconds: $safe_budget"
[ -n "$shard_target" ] || fail_closed "budget file sets no shard_target_seconds: $safe_budget"
[ -n "$shard_max" ] || fail_closed "budget file sets no shard_count_max: $safe_budget"
[ -n "$untimed_warn" ] || fail_closed "budget file sets no untimed_warn_percent: $safe_budget"
[ -n "$slowdown_warn" ] || fail_closed "budget file sets no suite_slowdown_warn: $safe_budget"
awk -v t="$shard_target" -v w="$shard_wall" 'BEGIN { exit !(t + 0 < w + 0) }' \
  || fail_closed "shard_target_seconds ($shard_target) is not under shard_wall_seconds ($shard_wall): the planner would aim every shard at a failing wall-clock"

# --- Discovery -------------------------------------------------------------
# The same glob scripts/run-tests.sh dispatches, so "every discovered file"
# here is exactly the set that ran.
[ -d "$suite" ] || fail_closed "suite directory not found: $safe_suite"
files=("$suite"/*.sh)
if [ "${#files[@]}" -eq 0 ] || [ ! -e "${files[0]}" ]; then
  fail_closed "no *.sh test files in $safe_suite — nothing to check a report against"
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/check-test-time.XXXXXX")" \
  || fail_closed "could not create a temporary directory"
trap 'rm -rf "$work"' EXIT

newline='
'
tab="$(printf '\t')"
: >"$work/discovered"
for f in "${files[@]}"; do
  name="${f##*/}"
  # The report is tab-delimited and the discovered list newline-delimited; a
  # name carrying either could not be matched, and silently dropping it is
  # the hole this gate exists to refuse.
  case "$name" in
    *"$newline"* | *"$tab"*)
      fail_closed "test filename contains a newline or tab, refusing: $(sanitize_printable "$name" "(unprintable filename)")"
      ;;
  esac
  printf '%s\n' "$name" >>"$work/discovered"
done

# --- Report ----------------------------------------------------------------
# Each operand reaches awk as a file: a relative one is prefixed with ./ so a
# name shaped like `name=value` is not taken as an assignment, nor `-` as
# standard input.
operands=()
for r in "${reports[@]}"; do
  safe_r="$(sanitize_printable "$r" "(unprintable path)")"
  [ -e "$r" ] || fail_closed "timing report not found: $safe_r — run \`mise run test\` first (\`mise run check\` orders this gate after it)"
  [ -f "$r" ] || fail_closed "timing report is not a regular file: $safe_r"
  [ -r "$r" ] || fail_closed "timing report not readable: $safe_r"
  [ -s "$r" ] || fail_closed "timing report is empty: $safe_r — run \`mise run test\` first"
  for o in ${operands[@]+"${operands[@]}"}; do
    [ ! "$o" -ef "$r" ] || fail_closed "timing report given twice: $safe_r"
  done
  case "$r" in
    /*) operands+=("$r") ;;
    *) operands+=("./$r") ;;
  esac
done

# One awk pass validates the reports against the discovered set and emits
# either `E<TAB>message` (the gate fails closed on the first) or the rows
# (`R<TAB>name<TAB>seconds[<TAB>retry result]`), the slowest wall-clock (`W<TAB>seconds`), the
# wall-clocks' sum (`T<TAB>seconds`), and the mean file time (`M<TAB>seconds`).
# With several reports a message names the report by its position.
awk -F'\t' -v discovered="$work/discovered" -v nreports="${#operands[@]}" '
  BEGIN {
    while ((getline n < discovered) > 0) want[n] = 1
    close(discovered)
    num = "^[0-9]+(\\.[0-9]+)?$"
    wall = ""
    total = 0
    k = 0
    err = 0
  }
  err { next }
  FNR == 1 {
    k++
    where = (nreports > 1 ? " of report " k : "")
    fwall[k] = ""
  }
  FNR == 1 {
    if ($1 != "planwright-test-timing" || $2 != "2") {
      print "E\t" (nreports > 1 ? "header of report " k : "report header") " is not a planwright-test-timing version 2 header (re-run `mise run test` to refresh it)"
      err = 1
    }
    for (i = 3; i <= NF; i++) if ($i ~ /^shard=[0-9]+\/[0-9]+$/) shardrep = 1
    next
  }
  $1 == "file" {
    if (NF != 4 || $2 == "") {
      print "E\tmalformed file row at line " FNR where
      err = 1
      next
    }
    if ($3 !~ num || $4 !~ num) {
      print "E\tnon-numeric time for " $2 " at line " FNR where
      err = 1
      next
    }
    if ($2 in seen) {
      print "E\tduplicate entry for " $2 " at line " FNR where
      err = 1
      next
    }
    seen[$2] = $3
    holds[k, $2] = 1
    if (!($2 in want)) extra[$2] = 1
    next
  }
  $1 == "retry" {
    if (NF != 3 || ($3 !~ num && $3 != "failed" && $3 != "not-run") || !((k, $2) in holds) || ($2 in again)) {
      print "E\tretry row at line " FNR where " is malformed, repeated, or names a file without a row of its own above it: " $2
      err = 1
      next
    }
    again[$2] = $3
    next
  }
  $1 == "suite" && $2 == "wall" {
    if (NF != 3 || $3 !~ num) {
      print "E\tmalformed suite wall-clock row at line " FNR where
      err = 1
      next
    }
    if (fwall[k] != "") {
      print "E\tduplicate suite wall-clock row at line " FNR where
      err = 1
      next
    }
    fwall[k] = $3
    total += $3
    if (wall == "" || $3 + 0 > wall + 0) wall = $3
    next
  }
  {
    print "E\tunrecognised report row at line " FNR where
    err = 1
  }
  END {
    if (err) exit 0
    for (i = 1; i <= k; i++) {
      if (fwall[i] == "") {
        print "E\treport" (nreports > 1 ? " " i : "") " has no suite wall-clock row"
        exit 0
      }
    }
    missing = ""
    for (n in want) if (!(n in seen)) missing = missing " " n
    if (missing != "") { print "E\treport has no timing entry for discovered file(s):" missing; exit 0 }
    stale = ""
    for (n in extra) stale = stale " " n
    if (stale != "") { print "E\treport is stale: it names file(s) the suite no longer has:" stale; exit 0 }
    files = 0
    ftotal = 0
    for (n in seen) { print "R\t" n "\t" seen[n] ((n in again) ? "\t" again[n] : ""); files++; ftotal += seen[n] }
    print "W\t" wall
    print "S\t" (shardrep ? 1 : 0)
    mean = sprintf("%.3f", files ? ftotal / files : 0)
    sub(/\.?0+$/, "", mean)
    print "M\t" (mean == "" ? 0 : mean)
    total = sprintf("%.3f", total)
    sub(/\.?0+$/, "", total)
    print "T\t" total
  }
' "${operands[@]}" >"$work/parsed" || fail_closed "could not read the timing report: $safe_report"

if IFS= read -r first <"$work/parsed" && [ "${first%%"$tab"*}" = "E" ]; then
  fail_closed "$(sanitize_printable "${first#E"$tab"}" "(unprintable)") in $safe_report"
fi
[ -s "$work/parsed" ] || fail_closed "timing report yielded no rows: $safe_report"

wall="$(awk -F'\t' '$1 == "W" { print $2 }' "$work/parsed")"
total="$(awk -F'\t' '$1 == "T" { print $2 }' "$work/parsed")"
mean="$(awk -F'\t' '$1 == "M" { print $2 }' "$work/parsed")"
# One report from an unsharded run gets no shard ceiling; a lone shard report
# (CI planning one shard) is still one runner's wait, so it does.
sharded=0
[ "${#operands[@]}" -eq 1 ] || sharded=1
[ "$(awk -F'\t' '$1 == "S" { print $2 }' "$work/parsed")" != 1 ] || sharded=1
grep "^R$tab" "$work/parsed" | sort -t "$tab" -k3,3nr >"$work/ranked" \
  || fail_closed "could not rank the report"
count="$(wc -l <"$work/ranked" | tr -d ' ')"

# --- Runner speed ----------------------------------------------------------
raw_mean="$mean"
slowdown=""
if [ -n "$speeds" ]; then
  refresh_hint="refresh both with: mise run test:refresh-durations"
  safe_speeds="$(sanitize_printable "$speeds" "(unprintable path)")"
  [ -f "$speeds" ] && [ -r "$speeds" ] || fail_closed "group speed table not readable: $safe_speeds; $refresh_hint"
  [ -f "$durations" ] && [ -r "$durations" ] \
    || fail_closed "duration table not readable: $(sanitize_printable "$durations" "(none given)"); each group's speed is measured against it; $refresh_hint"
  # Main's average speed, every shard of every run counting alike.
  usual="$(awk -F'\t' '
    /^#/ || /^$/ { next }
    $1 == "runs" && NF == 2 && $2 ~ /^[0-9]+$/ && want == "" { want = $2 + 0; next }
    $1 == "run" && NF >= 3 {
      runs++
      for (i = 3; i <= NF; i++) {
        if ($i !~ /^[0-9]+(\.[0-9]+)?$/ || $i + 0 <= 0) { bad = NR; exit }
        sum += $i
        n++
      }
      next
    }
    { bad = NR; exit }
    END {
      if (bad) print "E\tis malformed at line " bad
      else if (!runs) print "E\tnames no run"
      else if (want != runs) print "E\tannounces " want + 0 " runs but lists " runs
      else printf "%.6f\n", sum / n
    }' <"$speeds")" || fail_closed "could not read the group speed table: $safe_speeds"
  case "$usual" in
    E"$tab"*) fail_closed "the group speed table ${usual#E"$tab"}: $safe_speeds; $refresh_hint" ;;
  esac
  case "$durations" in
    /*) gs_durations="$durations" ;;
    *) gs_durations="./$durations" ;;
  esac
  GS_DURATIONS="$gs_durations" awk -f "$self_dir/group-speeds.awk" "${operands[@]}" >"$work/groups" \
    || fail_closed "could not measure the groups' speeds"
  # Speeds are relative to main's average from here on, so 1 is usual.
  verdict="$(awk -F'\t' -v usual="$usual" '
    $2 == 0 { next }
    $6 == "-" || $6 + 0 <= 0 || $4 * 2 < $3 {
      printf "E\tthe duration table times too few of report %d\047s files to measure its speed (%d of %d)\n", $1, $4, $3
      bad = 1
      exit
    }
    { v = $6 / usual; list = list sprintf(" %.2f", v); speed += v; n++; files += $2; total += $5 / v }
    END {
      if (bad || !n) exit
      mean = sprintf("%.3f", total / files)
      sub(/\.?0+$/, "", mean)
      printf "%s\t%.3f\t%s\n", (mean == "" ? 0 : mean), speed / n, list
    }' "$work/groups")" || fail_closed "could not judge the groups' speeds"
  case "$verdict" in
    '') fail_closed "could not judge the groups' speeds" ;;
    E"$tab"*) fail_closed "${verdict#E"$tab"}; $refresh_hint" ;;
  esac
  IFS="$tab" read -r mean slowdown speed_list <<EOF
$verdict
EOF
fi

# --- Verdict ---------------------------------------------------------------
# Ranked slowest-first; overruns are always at the top, so a truncated local
# table never hides one. The table goes through the sanitizer as a whole
# (names are PR-authored), keeping tabs and newlines.
limit=10
[ "$show_all" -eq 1 ] && limit="$count"
shard_desc=""
[ "$sharded" -eq 0 ] || shard_desc=", per-shard budget ${shard_wall}s"
echo "check-test-time: $count files ranked slowest-first (per-file budget ${per_file}s, mean-per-file budget ${suite_mean}s$shard_desc, mode $mode)"
awk -F'\t' -v per_file="$per_file" -v limit="$limit" '
  function again(r) {
    if (r == "") return ""
    if (r == "not-run") return ", could not be run again"
    return ", " (r == "failed" ? r : r "s") " when run again"
  }
  {
    n++
    over = ($3 + 0 >= per_file + 0)
    if (n <= limit || over) printf "  %10ss  %s%s\n", $3, $2, (over ? "  >= per-file budget" again($4) : "")
  }
  END { if (n > limit) printf "  (%d more under budget; --all lists them)\n", n - limit }
' "$work/ranked" | tr -d '\000-\010\013\014\016-\037\177'
if [ -z "$slowdown" ]; then
  echo "  mean file time ${mean}s over $count files (mean-per-file budget ${suite_mean}s)"
else
  echo "  mean file time ${mean}s over $count files with each group's runner speed divided out, ${raw_mean}s as measured (mean-per-file budget ${suite_mean}s)"
  echo "  groups ran at ${slowdown}x main's recent average time (suite_slowdown_warn $slowdown_warn); in report order:$speed_list"
fi
if [ "$sharded" -eq 0 ]; then
  echo "  suite wall-clock ${total}s"
else
  echo "  suite wall-clock ${total}s, summed over ${#operands[@]} reports"
  echo "  slowest shard wall-clock ${wall}s (per-shard budget ${shard_wall}s)"
fi

# Advisory only: the table's part in the verdict is the runner speed above.
if [ -n "$durations" ]; then
  safe_durations="$(sanitize_printable "$durations" "(unprintable path)")"
  if [ -f "$durations" ] && [ -r "$durations" ]; then
    untimed="$(RT_DURATIONS="$durations" awk -F'\t' '
      BEGIN {
        table = ENVIRON["RT_DURATIONS"]
        while ((getline line < table) > 0) {
          if (line ~ /^#/ || split(line, f, "\t") != 2) continue
          if (f[2] ~ /^[0-9]+(\.[0-9]+)?$/) timed[f[1]] = 1
        }
        close(table)
      }
      !($0 in timed) { n++ }
      END { print n + 0 }
    ' "$work/discovered")"
    if awk -v u="$untimed" -v c="$count" -v p="$untimed_warn" 'BEGIN { exit !(u * 100 > c * p) }'; then
      echo "check-test-time: WARNING: $untimed of $count files have no row in $safe_durations (over untimed_warn_percent ${untimed_warn}%); the shard split and planner weigh each at the mean, so refresh it: mise run test:refresh-durations" >&2
    fi
  else
    echo "check-test-time: WARNING: no readable duration table at $safe_durations; the shard split and planner weigh every file alike" >&2
  fi
fi

# announce <text> — a warning that fails nothing, in CI also in the run's summary.
announce() {
  echo "check-test-time: $1" >&2
  if [ "$mode" = ci ] && [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf 'check-test-time: %s\n' "$1" >>"$GITHUB_STEP_SUMMARY"
  fi
}
offenders="$(awk -F'\t' -v per_file="$per_file" '$3 + 0 >= per_file + 0 && $4 == "" { printf " %s (%ss)", $2, $3 }' "$work/ranked" | tr -d '\000-\010\013\014\016-\037\177')"
retried="$(awk -F'\t' -v per_file="$per_file" '$3 + 0 >= per_file + 0 && $4 != "" { printf " %s (%ss, %s)", $2, $3, ($4 == "not-run" ? "could not be run again" : "then " ($4 == "failed" ? $4 : $4 "s")) }' "$work/ranked" | tr -d '\000-\010\013\014\016-\037\177')"
[ -z "$retried" ] \
  || announce "WARNING: file(s) at or over the per-file budget of ${per_file}s that the pull request does not change, reported and not failed:$retried"
mean_over=0
awk -v m="$mean" -v t="$suite_mean" 'BEGIN { exit !(m + 0 >= t + 0) }' && mean_over=1
shard_over=0
if [ "$sharded" -eq 1 ]; then
  awk -v w="$wall" -v t="$shard_wall" 'BEGIN { exit !(w + 0 >= t + 0) }' && shard_over=1
fi
if [ -n "$slowdown" ] && [ "$sharded" -eq 1 ] \
  && awk -v s="$slowdown" -v w="$slowdown_warn" 'BEGIN { exit !(s + 0 >= w + 0) }'; then
  announce "WARNING: groups ran at ${slowdown}x main's recent average time (warns from ${slowdown_warn}x, never fails): slow runners do this, and so does a slowdown shared by all tests, which repeats on every run"
fi

if [ -z "$offenders" ] && [ "$mean_over" -eq 0 ] && [ "$shard_over" -eq 0 ]; then
  slowest="$(head -n 1 "$work/ranked" | cut -f3)"
  over="$(awk -F'\t' -v per_file="$per_file" '$3 + 0 >= per_file + 0 { n++ } END { if (n) printf " (%d over it, not changed by the pull request)", n }' "$work/ranked")"
  shard_clean=""
  [ "$sharded" -eq 0 ] || shard_clean="; slowest shard ${wall}s of per-shard budget ${shard_wall}s"
  echo "check-test-time: clean ($count files; slowest ${slowest}s of per-file budget ${per_file}s$over; mean ${mean}s of mean-per-file budget ${suite_mean}s$shard_clean)"
  exit 0
fi

reason=""
[ -n "$offenders" ] && reason="file(s) at or over the per-file budget of ${per_file}s:$offenders"
if [ "$mean_over" -eq 1 ]; then
  [ -z "$reason" ] || reason="$reason; "
  reason="${reason}mean file time ${mean}s at or over the mean-per-file budget of ${suite_mean}s"
fi
if [ "$shard_over" -eq 1 ]; then
  [ -z "$reason" ] || reason="$reason; "
  reason="${reason}slowest shard wall-clock ${wall}s at or over the per-shard budget of ${shard_wall}s"
fi
if [ "$mode" = ci ]; then
  echo "check-test-time: FAIL: $reason" >&2
  echo "check-test-time: split or slim the file before bumping; a bump is a reviewed edit to $safe_budget with its derivation (see --help)" >&2
  exit 1
fi
echo "check-test-time: WARNING: $reason" >&2
echo "check-test-time: WARNING: this would fail in CI (GitHub Actions is the reference runner the budgets are measured on); local numbers are not the baseline, so measure there before bumping" >&2
exit 0
