#!/bin/sh
# ci-mac-results.sh — whether a push to main's macOS jobs still have a turn,
# and the `check` job's verdict on them.
#
# With --turn, print `mac_turn=<turn>` for $GITHUB_OUTPUT, the reason on
# stderr: `superseded` when main's tip on origin has moved past this run's
# commit (GITHUB_SHA), so a newer push's run carries the macOS work; `newest`
# when main is still at it; `kept` on a re-run (GITHUB_RUN_ATTEMPT not 1) or a
# release commit, whose macOS jobs ci.yml keeps out of the shared group; and
# `unknown` when the subject or the tip cannot be read. ci.yml lets only
# `newest` join the group a newer push cancels, and skips only `superseded`.
#
# With results, pass when every macOS job succeeded, or when each one that did
# not was cancelled or skipped on a superseded commit. A job cancelled (a
# timeout can read as cancelled) or skipped on any other turn fails, as does
# any other result.
#
# With --superseded, only say that the run decides nothing: ci.yml's step named
# `superseded` calls it, and scripts/main-ci-state.sh reads that step's having
# run, never this line.
#
# Usage: ci-mac-results.sh --turn | --superseded | <job>=<result>...
# Exit codes: 0 pass, or the turn or note printed; 1 fail; 2 usage.
set -u
usage() {
  echo "usage: ci-mac-results.sh --turn | --superseded | <job>=<result>..." >&2
  exit 2
}
[ "$#" -gt 0 ] || usage

full_sha() {
  case $1 in
    *[!0-9a-f]*) return 1 ;;
  esac
  [ "${#1}" -eq 40 ]
}

# read_turn — set turn and why (see the header).
read_turn() {
  commit=${GITHUB_SHA-}
  if [ "${GITHUB_RUN_ATTEMPT-}" != 1 ]; then
    turn=kept
    why="this is a re-run (attempt ${GITHUB_RUN_ATTEMPT-unset}), whose macOS jobs no newer push takes over"
    return 0
  fi
  full_sha "$commit" && subject=$(git log -1 --format=%s "$commit") || subject=""
  case $subject in
    '')
      turn=unknown
      why="this run's commit subject could not be read to tell whether it is a release commit"
      return 0
      ;;
    'chore: release '*)
      turn=kept
      why="this is a release commit ($commit), whose macOS jobs no newer push takes over"
      return 0
      ;;
  esac
  tip=$(git ls-remote --exit-code origin refs/heads/main) || tip=""
  tip=${tip%%[!0-9a-f]*}
  if ! full_sha "$tip"; then
    turn=unknown
    why="main's tip could not be read to tell whether a newer push superseded this run"
  elif [ "$tip" = "$commit" ]; then
    turn=newest
    why="this is main's newest commit ($commit), so no newer push superseded it"
  else
    turn=superseded
    why="main has moved on to $tip, whose run carries the macOS jobs"
  fi
}

if [ "$1" = --turn ]; then
  [ "$#" -eq 1 ] || usage
  read_turn
  printf 'macOS turn: %s; %s\n' "$turn" "$why" >&2
  printf 'mac_turn=%s\n' "$turn"
  exit 0
fi
if [ "$1" = --superseded ]; then
  [ "$#" -eq 1 ] || usage
  echo "a newer push took over this commit's macOS jobs, so this run does not decide main's state"
  exit 0
fi

bad=0
unrun=0
for a in "$@"; do
  case $a in
    ?*=*) ;;
    *) usage ;;
  esac
  r=${a#*=}
  printf '%s: %s\n' "${a%%=*}" "$r"
  case $r in
    success) ;;
    cancelled | skipped) unrun=1 ;;
    *) bad=1 ;;
  esac
done
[ "$bad" -eq 0 ] || exit 1
[ "$unrun" -eq 1 ] || exit 0

read_turn
if [ "$turn" != superseded ]; then
  printf '%s\n' "macOS: a job was cancelled or skipped, but $why"
  exit 1
fi
printf '%s\n' "macOS: superseded; $why"
exit 0
