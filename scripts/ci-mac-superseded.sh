#!/bin/sh
# ci-mac-superseded.sh — the `check` job's macOS verdict on a main run whose
# macOS jobs did not all succeed: pass only when each one succeeded or was
# cancelled by a newer push to main, shown by main's tip having moved past
# this run's commit; that push's run carries the macOS coverage. A cancelled
# job on main's newest commit (a timeout can read as cancelled) fails, as
# does any other result.
#
# Usage: ci-mac-superseded.sh <commit> <main-tip> <result>...
#   <commit>    the run's commit (GITHUB_SHA)
#   <main-tip>  main's tip now, read by the caller (git ls-remote)
#   <result>    each macOS job's needs.<job>.result
# Exit codes: 0 every result success, or superseded; 1 not; 2 usage.
set -u
if [ "$#" -lt 3 ]; then
  echo "usage: ci-mac-superseded.sh <commit> <main-tip> <result>..." >&2
  exit 2
fi
commit=$1
tip=$2
shift 2

full_sha() {
  case $1 in
    *[!0-9a-f]*) return 1 ;;
  esac
  [ "${#1}" -eq 40 ]
}

cancelled=0
for r in "$@"; do
  case $r in
    success) ;;
    cancelled) cancelled=1 ;;
    *)
      printf '%s\n' "macOS: a job ended '$r', which no newer push excuses"
      exit 1
      ;;
  esac
done
[ "$cancelled" -eq 1 ] || exit 0

if ! full_sha "$commit" || ! full_sha "$tip"; then
  echo "macOS: a job was cancelled, and main's tip could not be read to tell whether a newer push superseded it"
  exit 1
fi
if [ "$tip" = "$commit" ]; then
  printf '%s\n' "macOS: a job was cancelled on main's newest commit ($commit), so no newer push superseded it"
  exit 1
fi
printf '%s\n' "macOS: superseded; main has moved on to $tip, whose run carries the macOS jobs"
exit 0
