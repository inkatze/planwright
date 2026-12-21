#!/bin/sh
# ci-mac-results.sh — the `check` job's macOS verdict on a push to main: pass
# when every macOS job succeeded, or when each one that did not was cancelled
# by a newer push to main, shown by main's tip on origin having moved past
# this run's commit (GITHUB_SHA); that push's run carries the macOS work. A
# cancelled job on main's newest commit (a timeout can read as cancelled)
# fails, as does one in a re-run (GITHUB_RUN_ATTEMPT not 1) or on a release
# commit, whose macOS jobs ci.yml keeps out of the shared group, any other
# result, and a tip or subject that cannot be read.
#
# Usage: ci-mac-results.sh <job>=<result>...
# Exit codes: 0 pass; 1 fail; 2 usage.
set -u
if [ "$#" -eq 0 ]; then
  echo "usage: ci-mac-results.sh <job>=<result>..." >&2
  exit 2
fi

full_sha() {
  case $1 in
    *[!0-9a-f]*) return 1 ;;
  esac
  [ "${#1}" -eq 40 ]
}

bad=0
cancelled=0
for a in "$@"; do
  case $a in
    ?*=*) ;;
    *)
      echo "usage: ci-mac-results.sh <job>=<result>..." >&2
      exit 2
      ;;
  esac
  r=${a#*=}
  printf '%s: %s\n' "${a%%=*}" "$r"
  case $r in
    success) ;;
    cancelled) cancelled=1 ;;
    *) bad=1 ;;
  esac
done
[ "$bad" -eq 0 ] || exit 1
[ "$cancelled" -eq 1 ] || exit 0

commit=${GITHUB_SHA-}
if [ "${GITHUB_RUN_ATTEMPT-}" != 1 ]; then
  printf '%s\n' "macOS: a job was cancelled in a re-run (attempt ${GITHUB_RUN_ATTEMPT-unset}), whose macOS jobs no newer push can cancel"
  exit 1
fi
full_sha "$commit" && subject=$(git log -1 --format=%s "$commit") || subject=""
case $subject in
  '')
    echo "macOS: a job was cancelled, and this run's commit subject could not be read to tell whether it is a release commit"
    exit 1
    ;;
  'chore: release '*)
    printf '%s\n' "macOS: a job was cancelled on a release commit ($commit), whose macOS jobs no newer push can cancel"
    exit 1
    ;;
esac
tip=$(git ls-remote --exit-code origin refs/heads/main) || tip=""
tip=${tip%%[!0-9a-f]*}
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
