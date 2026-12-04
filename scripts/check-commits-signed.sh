#!/bin/sh
# check-commits-signed.sh — every commit a head carries over its base branch has
# a signature GitHub verifies. Main refuses unsigned commits, and a release PR
# gets commits from workflows (release-please's, the core pin's) that nobody
# signs by hand, so a regression there shows up here before it blocks the merge.
#
# Usage: check-commits-signed.sh --repo <owner/name> --base <branch> --head <sha>
# Needs gh with a token that reads contents (GH_TOKEN). The comparison lists at
# most 100 commits; a longer range is reported as an error, not judged.
# Exit codes: 0 every commit verified; 1 one or more are not, listed on stderr;
# 2 usage or the comparison could not be read.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=check-commits-signed

usage() {
  printf '%s\n' "usage: $me --repo <owner/name> --base <branch> --head <sha>" >&2
  exit 2
}

repo='' base='' head=''
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case $1 in
    --repo) repo=$2 ;;
    --base) base=$2 ;;
    --head) head=$2 ;;
    *) usage ;;
  esac
  shift 2
done
[ -n "$repo" ] && [ -n "$base" ] && [ -n "$head" ] || usage
case $head in
  *[!0-9a-f]*) usage ;;
esac

scratch=$(mktemp -d "${TMPDIR:-/tmp}/check-commits-signed.XXXXXX") || exit 2
trap 'rm -rf "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

gh api "repos/$repo/compare/$base...$head?per_page=100" >"$scratch/compare" 2>"$scratch/err" || {
  cat "$scratch/err" >&2
  printf '%s\n' "$me: cannot compare $base with $head, so the signatures cannot be judged" >&2
  exit 2
}
total=$(jq -r '.total_commits // empty' "$scratch/compare") || total=''
listed=$(jq -r '.commits | length' "$scratch/compare") || listed=''
case $total:$listed in
  *[!0-9:]* | : | :* | *:)
    printf '%s\n' "$me: the comparison of $base with $head is not readable" >&2
    exit 2
    ;;
esac
[ "$total" -eq "$listed" ] || {
  printf '%s\n' "$me: $head is $total commits past $base but only $listed are listed" >&2
  exit 2
}
[ "$listed" -gt 0 ] || {
  printf '%s\n' "$me: $head carries no commit past $base, so there is nothing to judge" >&2
  exit 2
}

jq -r '.commits[] | select(.commit.verification.verified != true)
  | "\(.sha) \(.commit.verification.reason // "unknown"): \(.commit.message | split("\n")[0])"' \
  "$scratch/compare" >"$scratch/unsigned" || exit 2
if [ -s "$scratch/unsigned" ]; then
  printf '%s\n' "$me: commits on $head GitHub does not verify (main refuses them):" >&2
  cat "$scratch/unsigned" >&2
  exit 1
fi
printf '%s\n' "$me: all $listed commits on $head are verified"
