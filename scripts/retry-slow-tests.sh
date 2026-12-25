#!/bin/bash
# retry-slow-tests.sh — run once more each test file at or over the per-file
# limit (per_file_seconds in config/test-time-budget.yml) that a change does
# not touch, and add its second time to the timing report the first run left,
# as `retry<TAB><name><TAB><seconds>`. scripts/check-test-time.sh reports a
# file with such a row instead of failing it.
#
# A file the change touches gets no row, and neither does any file when the
# change or the second run cannot be read: it is then judged on its first
# time. The second run's verdict decides nothing, since the first one passed.
#
# Usage: retry-slow-tests.sh --base <rev> --report <path>
#   --base    the change is what HEAD adds since its merge base with <rev>
#   --report  the report scripts/run-tests.sh wrote, replaced in one step
# Exit codes: 0 done, or nothing added, with the cause on stderr; 2 usage.
set -u
unset CDPATH
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
LC_ALL=C
export LC_ALL

repo_root="$(cd "$(dirname "$0")/.." && pwd -P)" || exit 2
if [ ! -r "$repo_root/scripts/echo-safety.sh" ]; then
  echo "retry-slow-tests: scripts/echo-safety.sh cannot be read; each slow file is judged on its first time" >&2
  exit 0
fi
# shellcheck source=scripts/echo-safety.sh
. "$repo_root/scripts/echo-safety.sh"

say() { printf 'retry-slow-tests: %s\n' "$(sanitize_printable "$1" "(unprintable)")" >&2; }
leave() {
  say "$1; each slow file is judged on its first time"
  exit 0
}
usage() {
  echo "usage: retry-slow-tests.sh --base <rev> --report <path>" >&2
  exit 2
}

base=""
report=""
while [ "$#" -gt 0 ]; do
  [ "$#" -ge 2 ] || usage
  case "$1" in
    --base) base=$2 ;;
    --report) report=$2 ;;
    *) usage ;;
  esac
  shift 2
done
case "$base" in
  '' | -*) usage ;;
esac
[ -n "$report" ] || usage

limit="$(awk '
  $1 == "per_file_seconds:" { n++; v = $2 }
  END { if (n != 1 || v !~ /^[0-9]+(\.[0-9]+)?$/ || v + 0 <= 0) exit 1; print v }
' <"$repo_root/config/test-time-budget.yml")" || leave "the per-file limit cannot be read"

work="$(mktemp -d "${TMPDIR:-/tmp}/retry-slow-tests.XXXXXX")" || leave "no scratch directory"
staged=""
trap 'rm -rf "$work"; [ -z "$staged" ] || rm -f "$staged"' EXIT

awk -F'\t' -v limit="$limit" '$1 == "file" && $3 + 0 >= limit + 0 { print $2 }' <"$report" >"$work/slow" \
  || leave "the report cannot be read"
if [ ! -s "$work/slow" ]; then
  say "no file is at or over ${limit}s"
  exit 0
fi

if ! merge_base="$(git -C "$repo_root" merge-base "$base" HEAD)" \
  || ! git -C "$repo_root" diff --name-only --no-renames -z "$merge_base" HEAD -- tests >"$work/changed"; then
  leave "what the change touches cannot be read"
fi
touched() {
  while IFS= read -r -d '' path; do
    [ "$path" != "tests/$1" ] || return 0
  done <"$work/changed"
  return 1
}
only=()
while IFS= read -r name; do
  if touched "$name"; then
    say "$name is over ${limit}s and the change touches it: not run again"
  else
    only+=(--only "$name")
  fi
done <"$work/slow"
[ "${#only[@]}" -gt 0 ] || exit 0

# Bounded, so a file that hangs cannot take the rest of the job's time.
deadline="$(awk -v limit="$limit" 'BEGIN { printf "%d", 2 * limit + 0.999 }')"
(cd "$repo_root" && PLANWRIGHT_TEST_TIMING_REPORT="$work/second.tsv" PLANWRIGHT_TEST_FILE_DEADLINE="$deadline" \
  mise run test -- "${only[@]}") || say "a second run failed (above); the first passed and stands"

[ -f "$work/second.tsv" ] || leave "the second run left no report"
awk -F'\t' -v OFS='\t' '
  FILENAME == ARGV[1] { slow[$0] = 1; next }
  $1 == "file" && ($2 in slow) && $3 ~ /^[0-9]+(\.[0-9]+)?$/ { print "retry", $2, $3 }
' "$work/slow" "$work/second.tsv" >"$work/rows" || leave "the second report cannot be read"
[ -s "$work/rows" ] || leave "the second run timed no file"
if ! staged="$(mktemp "$report.XXXXXX")" || ! cat "$report" "$work/rows" >"$staged" || ! mv -f "$staged" "$report"; then
  leave "the second times cannot be written"
fi
staged=""
