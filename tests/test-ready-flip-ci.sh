#!/bin/bash
# Suite for scripts/ready-flip.sh: the ci-rollup precondition (the wait, an
# empty rollup, transient failures, own contexts), the ready-guard as the
# currency floor, and the record write and the flip call.
#
# Hermetic: each case builds a throwaway origin (a bare repository) and a unit
# clone on a task branch, and a stub `gh` answers from files, reporting the
# PR head as whatever the bare origin holds for the branch, so a park or
# unpark push moves the "PR head" the way GitHub would. Nothing here reaches a
# real host.
# shellcheck disable=SC2119 # fixture takes optional arguments of its own, never the script's
unset CDPATH
REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
HELPER="$REPO_ROOT/scripts/ready-flip.sh"
STEP_RECORD="$REPO_ROOT/scripts/step-record.sh"

failures=0
passes=0
pass() {
  echo "ok: $1"
  passes=$((passes + 1))
}
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
check() { # <label> <command...>
  local label=$1
  shift
  if "$@"; then pass "$label"; else fail "$label"; fi
}
not() { ! "$@"; }

# shellcheck source=tests/lib/ready-flip-fixture.sh
. "$REPO_ROOT/tests/lib/ready-flip-fixture.sh"

echo "# CI: pending past the wait, an empty rollup, transient failures, own contexts"
fixture
set_policy unit-owner
echo pending >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a rollup still pending at the bound parks (exit 4)" [ "$CODE" = 4 ]
check "the wait polled to its bound" [ "$(rollups)" = 3 ]
fixture
set_policy unit-owner
echo pending-macos >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a queued macOS shard keeps the flip parked (exit 4)" [ "$CODE" = 4 ]
check "the flip is not made over a queued macOS shard" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
echo pending-macos >"$GHS/ci"
handp="$SANDBOX/handp-$RANDOM"
run_helper evaluate --spec specs/demo --task 1 --out "$handp"
check "the evaluation names the pending macOS shard" grep -q 'macos-suite (shard 2/4)' "$handp"
fixture
set_policy unit-owner
echo none >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "an empty rollup is not green (exit 4)" [ "$CODE" = 4 ]
fixture
set_policy unit-owner
echo 2 >"$GHS/rollup_fail_until"
run_helper flip --spec specs/demo --task 1
check "a transient host failure inside the wait is retried, then flips" [ "$CODE" = 0 ]
check "the failed reads were retried" [ "$(rollups)" = 4 ]
fixture
set_policy unit-owner
echo 9 >"$GHS/rollup_fail_until"
run_helper flip --spec specs/demo --task 1
check "a host failure past the wait counts as a failed precondition (exit 4)" [ "$CODE" = 4 ]
fixture
set_policy unit-owner
echo own-status-red >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "the planwright point statuses are excluded from the rollup judgement" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
echo own-status-only >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a point status alone is no positive green" [ "$CODE" = 4 ]
fixture
set_policy unit-owner
echo own-name-checkrun-red >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a check run named like a point status is judged, not excluded" [ "$CODE" = 4 ]
fixture
set_policy unit-owner
echo superseded-red >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a failed run superseded by a passing re-run of its check is green, the newer listed first" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
echo superseded-red-first >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "and with the older failure listed first" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
echo superseded-red >"$GHS/ci"
run_helper evaluate --spec specs/demo --task 1
check "the green count is one per check context, not per run" grep -q 'ci-rollup	pass	1 check(s) green' <<<"$OUT"
fixture
set_policy unit-owner
echo window-lock-red >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a red window-lock beside green checks never holds the flip" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
echo window-lock-red >"$GHS/ci"
run_helper evaluate --spec specs/demo --task 1
check "the evaluation names window-lock as the check the operator bypasses" grep -q 'ci-rollup	pass	1 check(s) green.*bypasses at merge: window-lock' <<<"$OUT"
fixture
set_policy unit-owner
echo window-lock-pending >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a window-lock still running holds the flip (exit 4)" [ "$CODE" = 4 ]
check "no flip is made over a window-lock still running" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
echo window-lock-and-red >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a red window-lock beside another red check still refuses (exit 4)" [ "$CODE" = 4 ]
fixture
set_policy unit-owner
echo window-lock-foreign >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a window-lock from another workflow still refuses (exit 4)" [ "$CODE" = 4 ]
fixture
set_policy unit-owner
echo window-lock-only >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a red window-lock alone is no positive green (exit 4)" [ "$CODE" = 4 ]
fixture
set_policy unit-owner
echo run-superseded >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a run's cancellations superseded by a later passing run never hold the flip" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
echo run-cancelled-alone >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a cancelled run with no successor is no positive green (exit 4)" [ "$CODE" = 4 ]
fixture
set_policy unit-owner
echo tied-red >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a failure started in the same second as a success of its check is not green" [ "$CODE" = 4 ]

echo "# the bot review: the flip waits for PR-Agent's run on the draft head"
fixture
set_policy unit-owner
runs_pr_agent
echo green >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "with PR-Agent in the repository, a head it never reviewed parks (exit 4)" [ "$CODE" = 4 ]
check "no flip is made before PR-Agent's run" [ "$(calls 'pr ready')" = 0 ]
check "the park waits through the bound for the run" [ "$(rollups)" = 3 ]
fixture
set_policy unit-owner
runs_pr_agent
echo green >"$GHS/ci"
run_helper evaluate --spec specs/demo --task 1
check "the evaluation names the missing run and the request that starts it" \
  grep -q 'ci-rollup	fail	no PR-Agent run has finished on .*; request a review (scripts/request-reviewer.sh)' <<<"$OUT"
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-pending >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a PR-Agent run still going on the draft holds the flip (exit 4)" [ "$CODE" = 4 ]
check "no flip is made while PR-Agent runs" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-pending >"$GHS/ci"
echo 3 >"$GHS/ci_green_from"
echo pr-agent-green >"$GHS/ci_then"
run_helper flip --spec specs/demo --task 1
check "the flip waits until PR-Agent's run finishes, then flips" [ "$CODE" = 0 ]
check "it polled through the running review, flipping on the read that saw it finish (plus the guard's own read)" [ "$(rollups)" = 4 ]
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-failed >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a failed PR-Agent run on the draft refuses the flip (exit 4)" [ "$CODE" = 4 ]
check "at once, with no wait for a run that already finished" [ "$(rollups)" = 1 ]
fixture
set_policy unit-owner
runs_pr_agent
echo run-superseded >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "dropping a superseded run's cancellations does not stand in for the review (exit 4)" [ "$CODE" = 4 ]
check "and the flip waits through the bound for PR-Agent's run" [ "$(rollups)" = 3 ]
fixture
set_policy unit-owner
mkdir -p "$F/wt/.github/workflows"
printf 'jobs:\n  review:\n    steps:\n      - env:\n          PR_AGENT_IMAGE: pragent/pr-agent@sha256:0\n' >"$F/wt/.github/workflows/pr-agent.yml"
echo green >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "only the pinned head's workflows decide: an uncommitted one owes no review" [ "$CODE" = 0 ]
rm -rf "$F/wt/.github"
fixture
set_policy unit-owner
echo green >"$GHS/ci"
# A git whose grep cannot read the tree (exit 128): the wait must stay.
real_git=$(command -v git)
# shellcheck disable=SC2016 # the shim's own positional parameters
printf '#!/bin/sh\n[ "$1" != grep ] || exit 128\nexec %s "$@"\n' "$real_git" >"$STUBBIN/git"
chmod +x "$STUBBIN/git"
run_helper flip --spec specs/demo --task 1
rm -f "$STUBBIN/git"
check "an unreadable tree keeps the review wait, so the flip parks (exit 4)" [ "$CODE" = 4 ]
check "and no flip is made" [ "$(calls 'pr ready')" = 0 ]
check "the park is the check rollup's, where the review wait lives" grep -q 'pending ready-flip: ci-rollup' <<<"$(bullet)"
check "after polling the whole bound for the review" [ "$(rollups)" = 3 ]
fixture
set_policy unit-owner
runs_pr_agent
echo green >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "the flip parks on the check rollup, where the review wait lives" grep -q 'pending ready-flip: ci-rollup' <<<"$(bullet)"
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-green >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a finished green PR-Agent run on the head lets the flip through" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-skipped >"$GHS/ci"
printf '%s' ',"labels":[{"name":"Skip-PR-Agent"}],"author":{"login":"octo","is_bot":false},"isCrossRepository":false' >"$GHS/pr_extra"
run_helper flip --spec specs/demo --task 1
check "a skipped PR-Agent run with the skip-pr-agent label, in any case, is the opt-out" [ "$CODE" = 0 ]
check "the rollup read asks for the fields the opt-out is judged from" grep -q 'statusCheckRollup,labels,author,isCrossRepository' "$GHS/log"
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-skipped >"$GHS/ci"
printf '%s' ',"labels":[],"author":{"login":"app/dependabot","is_bot":true},"isCrossRepository":false' >"$GHS/pr_extra"
run_helper flip --spec specs/demo --task 1
check "a skipped PR-Agent run on a dependabot pull request is the opt-out" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-skipped >"$GHS/ci"
printf '%s' ',"labels":[],"author":{"login":"octo","is_bot":false},"isCrossRepository":true' >"$GHS/pr_extra"
run_helper flip --spec specs/demo --task 1
check "a skipped PR-Agent run on a head from another repository is the opt-out" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-skipped >"$GHS/ci"
printf '%s' ',"labels":[{"name":"documentation"}],"author":{"login":"octo","is_bot":false},"isCrossRepository":false' >"$GHS/pr_extra"
run_helper flip --spec specs/demo --task 1
check "a skipped PR-Agent run with no opt-out does not let the flip through" [ "$CODE" != 0 ]
check "and no flip is made" [ "$(calls 'pr ready')" = 0 ]
check "it parks on the check rollup, where the review wait lives, as with none" grep -q 'pending ready-flip: ci-rollup' <<<"$(bullet)"
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-skipped >"$GHS/ci"
printf '%s' ',"labels":[],"author":{"login":"dependabot","is_bot":false},"isCrossRepository":false' >"$GHS/pr_extra"
run_helper flip --spec specs/demo --task 1
check "a person whose login reads dependabot is no opt-out" [ "$(calls 'pr ready')" = 0 ]
check "and the flip parks on the review wait" grep -q 'pending ready-flip: ci-rollup' <<<"$(bullet)"
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-skipped >"$GHS/ci"
printf '%s' ',"labels":[],"author":{"login":"app/renovate","is_bot":true},"isCrossRepository":false' >"$GHS/pr_extra"
run_helper flip --spec specs/demo --task 1
check "a bot other than dependabot is no opt-out" [ "$(calls 'pr ready')" = 0 ]
check "and the flip parks on the review wait" grep -q 'pending ready-flip: ci-rollup' <<<"$(bullet)"
# Another label on a reviewed head leaves a newer, skipped PR-Agent run.
NO_OPTOUT=',"labels":[{"name":"documentation"}],"author":{"login":"octo","is_bot":false},"isCrossRepository":false'
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-skipped-after-SUCCESS >"$GHS/ci"
printf '%s' "$NO_OPTOUT" >"$GHS/pr_extra"
run_helper flip --spec specs/demo --task 1
check "another label's skipped run does not supersede the head's successful review" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-skipped-after-FAILURE >"$GHS/ci"
printf '%s' "$NO_OPTOUT" >"$GHS/pr_extra"
run_helper flip --spec specs/demo --task 1
check "another label's skipped run after a failed review is no review (exit 4)" [ "$CODE" = 4 ]
check "and no flip is made" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-skipped-after-FAILURE >"$GHS/ci"
printf '%s' ',"labels":[{"name":"skip-pr-agent"}],"author":{"login":"octo","is_bot":false},"isCrossRepository":false' >"$GHS/pr_extra"
run_helper flip --spec specs/demo --task 1
check "the opt-out's skipped run still supersedes a failed review" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
echo green >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a repository without PR-Agent flips on green as before" [ "$CODE" = 0 ]

fixture
set_policy unit-owner
echo capped >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a check list at its cap of 100 that cannot be walked past it is a failed precondition" [ "$CODE" = 4 ]

# A check read at a full page of 100 is walked whole past it
# (scripts/read-check-rollup.sh), the latest run of each check judged as before.
# shellcheck source=tests/lib/rollup-pages.sh
. "$REPO_ROOT/tests/lib/rollup-pages.sh"
walked() { # walked <entries array>: gh's read cut at its first page, the pages whole
  mkdir -p "$GHS/rollup"
  rollup_pages "$GHS/rollup" "$(git --git-dir="$F/origin.git" rev-parse "refs/heads/$BRANCH")" "$1"
  printf '%s' "$1" | jq -c '.[:100]' >"$GHS/roll.json"
  echo file >"$GHS/ci"
}
fixture
set_policy unit-owner
walked "$(rollup_entries 140 | jq -c '. + [(.[0] | .conclusion = "FAILURE" | .startedAt = "2026-12-04T09:00:00Z")]')"
run_helper flip --spec specs/demo --task 1
check "140 checks whose latest runs pass, walked past the page, flip" [ "$CODE" = 0 ]
check "and the flip is made" [ "$(calls 'pr ready')" = 1 ]
fixture
set_policy unit-owner
walked "$(rollup_entries 140 | jq -c '.[120].conclusion = "FAILURE"')"
run_helper flip --spec specs/demo --task 1
check "a check red past the first page is a failed precondition" [ "$CODE" = 4 ]
check "and no flip is made" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
walked "$(rollup_entries 140)"
: >"$GHS/rollup/rollup-page-2.fail"
run_helper flip --spec specs/demo --task 1
check "a failed page read is a failed precondition (fail closed)" [ "$CODE" = 4 ]
check "and no flip is made on a failed page read" [ "$(calls 'pr ready')" = 0 ]
overcap() { # a full first page whose walk reports more checks than it reads
  fixture
  set_policy unit-owner
  walked "$(rollup_entries 140)"
  rollup_pages "$GHS/rollup" "$(git --git-dir="$F/origin.git" rev-parse "refs/heads/$BRANCH")" "$(rollup_entries 140)" 1001
}
overcap
run_helper flip --spec specs/demo --task 1
check "a rollup past the walk's bound is a failed precondition" [ "$CODE" = 4 ]
check "at once, with no wait on a list no retry reads whole (one view, one page read)" [ "$(rollups)" = 2 ]
overcap
run_helper evaluate --spec specs/demo --task 1
check "named as more checks than a walk reads" grep -q 'ci-rollup	fail	the check list on .* holds more checks than a walk reads' <<<"$OUT"
fixture
set_policy unit-owner
echo 0123456789012345678901234567890123456789 >"$GHS/head_override"
run_helper flip --spec specs/demo --task 1
check "a rollup that keeps naming another head is refused unparked (exit 5)" [ "$CODE" = 5 ]
check "no flip on a moved head" [ "$(calls 'pr ready')" = 0 ]

echo "# the ready-guard is the currency floor"
fixture
set_policy unit-owner
echo 3 >"$GHS/behind"
run_helper flip --spec specs/demo --task 1
check "a behind PR parks (exit 4)" [ "$CODE" = 4 ]
check "the park names ready-guard" grep -q 'pending ready-flip: ready-guard' <<<"$(bullet)"
check "no flip when the guard denies" [ "$(calls 'pr ready')" = 0 ]

echo "# the record write and the flip call"
fixture
set_policy unit-owner
echo 1 >"$GHS/comment_rc"
run_helper flip --spec specs/demo --task 1
check "a failing record write parks (exit 4)" [ "$CODE" = 4 ]
check "a failing record write yields no flip call" [ "$(calls 'pr ready')" = 0 ]
check "the park names record-write" grep -q 'pending ready-flip: record-write' <<<"$(bullet)"
fixture
set_policy unit-owner
echo 1 >"$GHS/ready_rc"
run_helper flip --spec specs/demo --task 1
check "a failing flip call parks (exit 4)" [ "$CODE" = 4 ]
check "the record and a follow-up comment were both written" [ "$(calls 'pr comment')" = 2 ]
check "the follow-up names the failed flip" grep -qi 'flip was not made.*gh exit 1' "$GHS/comment.2"
check "the follow-up says the flip was parked" grep -q 'parked under' "$GHS/comment.2"
check "the follow-up passes the markdown lint" lint_emitted markdown ready-flip.sh "$GHS/comment.2"
check "the park names flip-call" grep -q 'pending ready-flip: flip-call' <<<"$(bullet)"

echo "ready-flip-ci: $passes passed, $failures failed"
[ "$failures" = 0 ]
