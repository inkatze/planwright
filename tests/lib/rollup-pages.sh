# shellcheck shell=bash
# Check-rollup page fixtures for the suites that drive
# scripts/read-check-rollup.sh through a gh stub (sourced, never executed).
# rollup_pages writes a rollup, given in the shape `gh pr view --json
# statusCheckRollup` prints, as the GraphQL pages the walker reads; a stub
# answers the walker's page reads with tests/lib/rollup-page-serve.sh over the
# same directory.

# rollup_pages <dir> <head> <entries> [<totalCount>]: write
# <dir>/rollup-page-<n>.json, a page of 100 contexts each, page n's end cursor
# `c<n>`. <entries> is a JSON array in gh pr view's shape; <totalCount> defaults
# to its length. Earlier pages and failure markers in <dir> are removed first.
rollup_pages() {
  local dir=$1 head=$2 entries=$3 total=${4:-} n=0 count
  rm -f "$dir"/rollup-page-*.json "$dir"/rollup-page-*.fail
  count=$(printf '%s' "$entries" | jq 'length') || return 1
  [ -n "$total" ] || total=$count
  while :; do
    n=$((n + 1))
    # shellcheck disable=SC2016 # a jq program
    printf '%s' "$entries" | jq -c --arg head "$head" --argjson n "$n" --argjson total "$total" '
      def unset: if . == null or (tostring | startswith("0001-")) then null else . end;
      def node($i): if .context != null or .__typename == "StatusContext"
        then {id: "SC_\($i)", __typename: "StatusContext", context, state, targetUrl: (.targetUrl // null), createdAt: (.startedAt | unset)}
        else {id: "CR_\($i)", __typename: "CheckRun", name, status: (.status // "COMPLETED"),
          conclusion: (if (.conclusion // "") == "" then null else .conclusion end),
          startedAt: (.startedAt | unset), completedAt: (.completedAt | unset), detailsUrl: (.detailsUrl // null),
          checkSuite: {workflowRun: (if (.workflowName // "") == "" then null else {workflow: {name: .workflowName}} end)}} end;
      (length > $n * 100) as $more
      | {data: {repository: {pullRequest: {commits: {nodes: [{commit: {oid: $head, statusCheckRollup: {contexts: {
          totalCount: $total, pageInfo: {hasNextPage: $more, endCursor: (if $more then "c\($n)" else null end)},
          nodes: [to_entries[($n - 1) * 100:$n * 100][] | .key as $i | .value | node($i)]}}}}]}}}}}' >"$dir/rollup-page-$n.json" || return 1
    [ $((n * 100)) -lt "$count" ] || break
  done
}

# rollup_entries <n> [<conclusion>]: n finished ci check runs c1..c<n>, by
# default all SUCCESS, as a JSON array in gh pr view's shape.
rollup_entries() {
  jq -cn --argjson n "$1" --arg c "${2:-SUCCESS}" '[range(1; $n + 1)
    | {__typename: "CheckRun", name: "c\(.)", workflowName: "ci", status: "COMPLETED", conclusion: $c,
       startedAt: "2026-12-04T10:00:00Z", completedAt: "2026-12-04T10:01:00Z",
       detailsUrl: "https://github.com/acme/web/actions/runs/111/job/\(.)"}]'
}
