#!/bin/bash
# Tests for scripts/mc-readiness.sh collect: a pull request's checks are read
# past GitHub's 100-entry page and judged by their latest runs, and a check
# list that cannot be read whole is still refused.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-readiness-checks-paginate.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

# shellcheck source=tests/lib/mc-readiness-fixture.sh
. "$here/lib/mc-readiness-fixture.sh"
# shellcheck source=tests/lib/mc-readiness-collect-fixture.sh
. "$here/lib/mc-readiness-collect-fixture.sh"
# shellcheck source=tests/lib/rollup-pages.sh
. "$here/lib/rollup-pages.sh"

: >"$tmp/no-cond"
# A pull request with nothing else holding it: no review threads, no PR-Agent
# marker, a body, so only its checks decide the walk.
printf '%s\n' '{"data": {"repository": {"pullRequest": {"author": {"login": "me"}, "timelineItems": {"nodes": []}, "reviewThreads": {"pageInfo": {"hasNextPage": false}, "nodes": []}}}}}' >"$tmp/threads.json"
printf '[]\n' >"$tmp/comments.json"
# The ready-guard's read: a pull request already ready is no flip to gate.
printf '{"baseRefName":"main","headRefOid":"%s","isDraft":false,"mergeable":"MERGEABLE","url":"https://github.com/acme/web/pull/7"}\n' "$head" >"$tmp/guardview.json"
# forge <entries>: the pull request view carrying that rollup, as gh pr view
# prints it, and the same rollup as the GraphQL pages the walk reads.
forge() {
  jq --argjson r "$1" '.statusCheckRollup = $r' "$tmp/pr.json" >"$tmp/pr.json.new" && mv "$tmp/pr.json.new" "$tmp/pr.json"
  rollup_pages "$tmp" "$head" "$1"
}
jq '.labels = [] | .files = [{"path": "src/app.c"}]' "$tmp/pr.json" >"$tmp/pr.json.new" && mv "$tmp/pr.json.new" "$tmp/pr.json"
collect() { # collect <label>: collect into c, then walk it with no conditions
  : >"$tmp/gh.calls"
  PATH="$tmp/bin:$PATH" mc_run mc-readiness.sh collect --program alpha --repo acme/web --pr 7 --worktree "$repo" --out "$tmp/collected"
  expect_rc "collect $1" 0
  c=$(cat "$tmp/collected" 2>/dev/null)
  mc_run mc-readiness.sh walk --evidence "$tmp/collected" --conditions "$tmp/no-cond"
}
verdict() { # verdict <label> <ready | not-ready>: the walk's first line
  if [ "$(printf '%s\n' "$OUT" | head -n 1)" = "$2${tab}$head" ]; then
    ok "$1"
  else
    fail "$1: expected $2, got: $OUT"
  fi
}
walked() { grep -q 'contexts(first' "$tmp/gh.calls"; }

# The control: a short all-green rollup reads ready without a walk.
forge "$(rollup_entries 3)"
collect "over three green checks"
verdict "a short all-green rollup is ready (the control)" ready
if walked; then fail "a short rollup was walked"; else ok "a short rollup is not walked"; fi

# 140 entries, every check's latest run green, an earlier run of one red: gh's
# read comes back at a full page (or past it), so the rollup is walked whole.
# The red run is superseded by a later green run of the same check.
green=$(rollup_entries 140 | jq -c '.[139] = (.[0] | .conclusion = "FAILURE" | .startedAt = "2026-12-04T09:00:00Z")')
forge "$green"
collect "over 140 checks whose latest runs pass"
verdict "a rollup past the first page whose latest runs all pass is ready" ready
hasnt "and is not truncated" "truncated${tab}checks"
expect_no_out "nor refused as capped" "the checks read hit its cap"
has "every check is collected" "check${tab}c139${tab}SUCCESS"
if walked; then ok "a full page is walked"; else fail "a full page was not walked"; fi

# The same with the view cut at exactly one page, as an older gh prints it.
jq '.statusCheckRollup |= .[:100]' "$tmp/pr.json" >"$tmp/pr.json.new" && mv "$tmp/pr.json.new" "$tmp/pr.json"
collect "when the view holds only the first page"
verdict "the walk reads what the view left out" ready
has "a check past the first page is collected" "check${tab}c139${tab}SUCCESS"

# A check failed past the first page: its latest run is red.
forge "$(rollup_entries 140 | jq -c '.[120].conclusion = "FAILURE"')"
jq '.statusCheckRollup |= .[:100]' "$tmp/pr.json" >"$tmp/pr.json.new" && mv "$tmp/pr.json.new" "$tmp/pr.json"
collect "over 140 checks, one red past the first page"
verdict "a red check past the first page is not ready" not-ready
expect_out "and is named" "fail${tab}check${tab}c121 is FAILURE"

# A page read fails: the walk fails closed, the view's read standing as capped.
forge "$green"
: >"$tmp/rollup-page-2.fail"
collect "when a page read fails"
has "a failed page read leaves the checks truncated" "truncated${tab}checks"
verdict "and the walk refuses it" not-ready
expect_out "naming the capped read" "fail${tab}truncated${tab}the checks read hit its cap"

# A head that moved during the walk: the pages name another commit.
forge "$green"
rollup_pages "$tmp" 1111111111111111111111111111111111111111 "$green"
collect "when the walk reads another head"
has "a walk of another head leaves the checks truncated" "truncated${tab}checks"
verdict "and the walk refuses it" not-ready

# The walk comes back short of the forge's count.
forge "$green"
rollup_pages "$tmp" "$head" "$green" 150
collect "when the walk comes back short of the count"
has "a walk short of its count leaves the checks truncated" "truncated${tab}checks"

# A superseded matrix placeholder in a walked rollup is dropped as in a short one.
# shellcheck disable=SC2016 # GitHub's unexpanded matrix name, verbatim
placeholder='test (shard ${{ matrix.shard }}/${{ strategy.job-total }})'
superseded=$(rollup_entries 120 | jq -c --arg p "$placeholder" '. + [
  {__typename: "CheckRun", name: $p, workflowName: "ci", status: "COMPLETED", conclusion: "CANCELLED", startedAt: "2026-12-04T09:00:00Z", completedAt: "2026-12-04T09:01:00Z", detailsUrl: "https://github.com/acme/web/actions/runs/601/job/1"},
  {__typename: "CheckRun", name: "test (shard 1/2)", workflowName: "ci", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-04T10:00:00Z", completedAt: "2026-12-04T10:01:00Z", detailsUrl: "https://github.com/acme/web/actions/runs/780/job/2"}]')
forge "$superseded"
collect "over a walked rollup with a superseded placeholder"
verdict "a superseded placeholder past the page does not hold it" ready
hasnt "and is dropped" "check${tab}${placeholder}"

if [ "$failures" -ne 0 ]; then
  echo "test-mc-readiness-checks-paginate: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-readiness-checks-paginate: all passed"
