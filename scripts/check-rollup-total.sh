#!/bin/sh
# check-rollup-total.sh <owner>/<name> <commit sha> — print how many entries
# the commit's check rollup holds (every check run and status, superseded runs
# included), as the forge counts them.
#
# The readiness readers (scripts/ready-guard.sh, scripts/ready-flip.sh,
# scripts/mc-readiness.sh) take the rollup from `gh pr view`, which pages it
# past 100 entries on current gh releases but returns the first 100 on older
# ones, with nothing in the answer to tell the two apart. A reader holding 100
# entries or more compares its list's length to this count and takes the list
# as whole only when they match; anything else fails closed.
#
# Exit 0 with a non-negative integer on stdout; 1 when the forge cannot be
# read or answers no count; 2 on a usage error.
set -u

case $# in 2) ;; *)
  printf 'usage: check-rollup-total.sh <owner>/<name> <commit sha>\n' >&2
  exit 2
  ;;
esac
case $1 in
  */*/* | /* | */ | *[!A-Za-z0-9._/-]*)
    printf 'check-rollup-total: not an <owner>/<name>: %s\n' "$1" >&2
    exit 2
    ;;
  ?*/?*) ;;
  *)
    printf 'check-rollup-total: not an <owner>/<name>: %s\n' "$1" >&2
    exit 2
    ;;
esac
case $2 in
  *[!0-9a-f]* | '')
    printf 'check-rollup-total: not a commit sha: %s\n' "$2" >&2
    exit 2
    ;;
esac
case ${#2} in 40 | 64) ;; *)
  printf 'check-rollup-total: not a commit sha: %s\n' "$2" >&2
  exit 2
  ;;
esac

# A commit with no checks at all has a null rollup, which counts as zero.
# shellcheck disable=SC2016 # a GraphQL query and a jq program
total=$(gh api graphql -f owner="${1%%/*}" -f name="${1#*/}" -f sha="$2" -f query='
  query($owner: String!, $name: String!, $sha: GitObjectID!) {
    repository(owner: $owner, name: $name) { object(oid: $sha) { ... on Commit {
      statusCheckRollup { contexts(first: 1) { totalCount } } } } } }' \
  --jq '.data.repository.object | if . == null then empty
    elif .statusCheckRollup == null then 0
    else .statusCheckRollup.contexts.totalCount // empty end') || exit 1
case $total in
  '' | *[!0-9]*) exit 1 ;;
esac
printf '%s\n' "$total"
