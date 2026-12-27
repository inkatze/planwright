#!/bin/bash
# retry-slow-tests.sh — run once more, alone, each test file at or over the
# per-file limit (per_file_seconds in config/test-time-budget.yml) that a change
# does not touch, and add what came of it to the timing report the first run
# left, as `retry<TAB><name><TAB><result>`: the second time in seconds, `failed`,
# or `not-run`. scripts/check-test-time.sh reports a file with such a row
# instead of failing it, whatever the result, since the first run passed.
#
# A file the change touches gets no row, so it fails the gate. Where the change
# cannot be read, every file counts as touched.
#
# Usage: retry-slow-tests.sh --base <rev> --report <path>
#   --base    the change is what HEAD adds since its merge base with <rev>
#   --report  the report scripts/run-tests.sh wrote, replaced in one step
# Exit codes: 0 done, or nothing run again, with the cause on stderr; 2 usage.
set -u
unset CDPATH
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
LC_ALL=C
export LC_ALL

repo_root="$(cd "$(dirname "$0")/.." && pwd -P)" || exit 2
# The fallback keeps the messages safe where the shared helper cannot be read.
sanitize_printable() {
  _sp=$(printf '%s' "$1" | tr -d '\000-\037\177\200-\237' 2>/dev/null) || _sp=''
  printf '%s' "${_sp:-${2-}}"
}
if [ -r "$repo_root/scripts/echo-safety.sh" ]; then
  # shellcheck source=scripts/echo-safety.sh
  . "$repo_root/scripts/echo-safety.sh"
fi

say() { printf 'retry-slow-tests: %s\n' "$(sanitize_printable "$1" "(unprintable)")" >&2; }
leave() {
  say "$1; no slow file is run again"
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

slow="$(awk -F'\t' -v limit="$limit" '$1 == "file" && $3 + 0 >= limit + 0 { print $2 }' <"$report")" \
  || leave "the report cannot be read"
if [ -z "$slow" ]; then
  say "no file is at or over ${limit}s"
  exit 0
fi

unread="what the change touches cannot be read, so every file counts as touched"
merge_base="$(git -C "$repo_root" merge-base "$base" HEAD)" || leave "$unread"
untouched=()
while IFS= read -r name; do
  git -C "$repo_root" --literal-pathspecs diff --quiet --no-renames "$merge_base" HEAD -- "tests/$name"
  case $? in
    0) untouched+=("$name") ;;
    1) say "$name is over ${limit}s and the change touches it: not run again" ;;
    *) leave "$unread" ;;
  esac
done < <(printf '%s\n' "$slow")
[ "${#untouched[@]}" -gt 0 ] || exit 0

staged=""
work="$(mktemp -d "${TMPDIR:-/tmp}/retry-slow-tests.XXXXXX")" || work=""
trap '[ -z "$work" ] || rm -rf "$work"; [ -z "$staged" ] || rm -f "$staged"' EXIT

# Each run is bounded, and none begins past the bound, so files that hang
# cannot take the rest of the job's time.
bound="$(awk -v limit="$limit" 'BEGIN { printf "%d", 2 * limit + 0.999 }')"
began="$(date +%s)"
# run_again <name> sets $result.
run_again() {
  result=not-run
  [ -n "$work" ] && [ $(($(date +%s) - began)) -lt "$bound" ] || return 0
  rm -f "$work/second.tsv"
  (cd "$repo_root" && PLANWRIGHT_TEST_TIMING_REPORT="$work/second.tsv" PLANWRIGHT_TEST_FILE_DEADLINE="$bound" \
    mise run test -- --only "$1") </dev/null
  ra_rc=$?
  [ -f "$work/second.tsv" ] || return 0
  ra_time="$(NAME="$1" awk -F'\t' '$1 == "file" && $2 == ENVIRON["NAME"] && $3 ~ /^[0-9]+(\.[0-9]+)?$/ { print $3; exit }' \
    <"$work/second.tsv")"
  [ -n "$ra_time" ] || return 0
  result=$ra_time
  [ "$ra_rc" -eq 0 ] || result=failed
}
rows=""
for name in "${untouched[@]}"; do
  run_again "$name"
  case "$result" in
    not-run) say "$name could not be run again" ;;
    failed) say "$name failed when run again (above); its first run passed and stands" ;;
    *) say "$name took ${result}s when run again" ;;
  esac
  rows="${rows}retry	$name	$result
"
done
if ! staged="$(mktemp "$report.XXXXXX")" || ! { cat "$report" && printf '%s' "$rows"; } >"$staged" || ! mv -f "$staged" "$report"; then
  say "the report cannot be added to, so each of these files fails its limit"
  exit 0
fi
staged=""
