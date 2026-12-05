#!/bin/bash
# read-check-rollup.sh — print a pull request's whole check rollup (every
# context on its head commit) as the JSON array `gh pr view --json
# statusCheckRollup` prints, read page by page past GitHub's 100-entry page.
#
# Usage: read-check-rollup.sh <owner/name | .> <number> <head sha>
#
# "." is the current directory's repository. Fails (exit 1, the reason on
# stderr, nothing on stdout) unless every page reads, names <head> and the same
# total, each page but the last holds entries and names a fresh cursor, and the
# entries add up to that total; a rollup past check-runs.jq's rollup_cap is
# refused on its first page with exit 3, which no retry turns into a read.
set -u
LC_ALL=C
export LC_ALL

# check-runs.jq's rollup_cap; change the two together.
MAX=1000

die() {
  printf 'read-check-rollup: %s\n' "$1" >&2
  exit 1
}

[ $# -eq 3 ] || die "usage: read-check-rollup.sh <owner/name | .> <number> <head sha>"
repo=$1 number=$2 head=$3
[[ $repo == . || $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die "usage: the repository is not owner/name"
[[ $number =~ ^[1-9][0-9]{0,9}$ ]] || die "usage: the pull request number is not a number"
[[ $head =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || die "usage: the head is not a full commit id"

if [ "$repo" = . ]; then
  # gh fills these placeholders from the current directory's repository, in
  # a typed field only.
  where=(-F 'owner={owner}' -F 'name={repo}')
else
  where=(-f "owner=${repo%%/*}" -f "name=${repo#*/}")
fi

# shellcheck disable=SC2016 # a GraphQL query
query='query($owner: String!, $name: String!, $number: Int!, $after: String) {
  repository(owner: $owner, name: $name) { pullRequest(number: $number) {
    commits(last: 1) { nodes { commit { oid statusCheckRollup { contexts(first: 100, after: $after) {
      totalCount pageInfo { hasNextPage endCursor }
      nodes { __typename
        ... on CheckRun { id name status conclusion startedAt completedAt detailsUrl
          checkSuite { workflowRun { workflow { name } } } }
        ... on StatusContext { id context state targetUrl createdAt } } } } } } } } } }'

# One page in, a header line (oid, total, more, node count, cursor or "-") and the
# page's entries in gh pr view's shape (gh prints Go's zero time for an unset
# time and an empty string for an unset text) out, each still carrying its node
# id as _id; no rollup prints none.
# shellcheck disable=SC2016 # a jq program
page_jq='
  def zero: . // "0001-01-01T00:00:00Z";
  if (.errors // null) != null then error("the answer carries errors") else . end
  | .data.repository.pullRequest.commits.nodes[0].commit as $c
  | ($c.statusCheckRollup.contexts // null) as $x
  | if $c == null or $x == null then "none"
    else
      ([$c.oid, ($x.totalCount | tostring), ($x.pageInfo.hasNextPage | tostring),
        ($x.nodes | length | tostring), ($x.pageInfo.endCursor // "-")] | join("\t")),
      ($x.nodes | map(
        if .__typename == "StatusContext" then
          {_id: .id, __typename, context, startedAt: (.createdAt | zero), state, targetUrl: (.targetUrl // "")}
        else
          {_id: .id, __typename: "CheckRun", completedAt: (.completedAt | zero), conclusion: (.conclusion // ""),
           detailsUrl: (.detailsUrl // ""), name, startedAt: (.startedAt | zero), status,
           workflowName: (.checkSuite.workflowRun.workflow.name // "")}
        end) | tojson)
    end'

pages=''
cursor=''
total=''
seen=0
n=0
while :; do
  n=$((n + 1))
  after=()
  [ -z "$cursor" ] || after=(-f "after=$cursor")
  raw=$(gh api graphql "${where[@]}" -F "number=$number" ${after[@]+"${after[@]}"} -f "query=$query" 2>/dev/null) \
    || die "page $n of the check rollup could not be read"
  parsed=$(printf '%s' "$raw" | jq -r "$page_jq" 2>/dev/null) || die "page $n of the check rollup is not a readable answer"
  header=${parsed%%$'\n'*}
  [ "$header" != none ] || die "the pull request's head has no check rollup on page $n"
  IFS=$'\t' read -r oid count more got next <<<"$header"
  [ "$oid" = "$head" ] || die "page $n reads commit ${oid:-none}, not the head $head"
  [[ $count =~ ^[0-9]+$ ]] || die "page $n gives no count"
  if [ -z "$total" ]; then
    total=$count
    if [ "$total" -gt "$MAX" ]; then
      printf 'read-check-rollup: the rollup holds %s entries, past the %s this walk reads\n' "$total" "$MAX" >&2
      exit 3
    fi
  fi
  [ "$count" = "$total" ] || die "the rollup's count changed from $total to $count while it was read"
  seen=$((seen + got))
  [ "$seen" -le "$total" ] || die "the pages hold more entries than the rollup's count of $total"
  pages=$pages${parsed#*$'\n'}$'\n'
  [ "$more" = true ] || break
  # Every page before the last must add entries, so the walk ends within the
  # rollup's count however the cursors run.
  [ "$got" -gt 0 ] || die "page $n names more entries but holds none"
  [ "$next" != - ] && [ "$next" != "$cursor" ] || die "page $n names more entries but no fresh cursor to read them"
  # A cursor reaches gh as a field value, never an option.
  [[ $next =~ ^[A-Za-z0-9+/=_-]+$ ]] || die "page $n's cursor is not a shape this walk sends"
  cursor=$next
done
[ "$seen" = "$total" ] || die "the walk read $seen entries of the rollup's $total"
# A list that shifted between page reads can repeat one entry where it drops
# another, the count unchanged; every entry's node id must then be its own.
printf '%s' "$pages" | jq -cs 'add // []
  | if any(.[]; (._id | type) != "string") or (map(._id) | unique | length) != length
    then error("an entry is missing or repeated") else map(del(._id)) end' 2>/dev/null \
  || die "the pages repeat an entry or name one without its id, so the list moved while it was read"
