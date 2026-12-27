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
echo pending-shard >"$GHS/ci"
run_helper flip --spec specs/demo --task 1
check "a queued suite shard keeps the flip parked (exit 4)" [ "$CODE" = 4 ]
check "the flip is not made over a queued suite shard" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
echo pending-shard >"$GHS/ci"
handp="$SANDBOX/handp-$RANDOM"
run_helper evaluate --spec specs/demo --task 1 --out "$handp"
check "the evaluation names the pending suite shard" grep -q 'alpine-suite (shard 2/4)' "$handp"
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

# cubic's review of the head stands in for the PR-Agent run: PR-Agent is
# cubic's backup, owed only when cubic refused or left the head unreviewed
# (scripts/cubic-review.jq). A review list that cannot be read never counts.
cubic_review() { # cubic_review <commit> <summary>: one review of cubic's, as JSON
  printf '{"user":{"login":"cubic-dev-ai[bot]"},"commit_id":"%s","body":"<!-- cubic:review-summary:start -->\\n%s\\n<!-- cubic:review-summary:end -->"}' "$1" "$2"
}
fixture
set_policy unit-owner
runs_pr_agent
echo green >"$GHS/ci"
printf '[%s]\n' "$(cubic_review @HEAD@ '**0 issues found across 2 files.**')" >"$GHS/reviews"
run_helper flip --spec specs/demo --task 1
check "a head cubic reviewed flips with no PR-Agent run" [ "$CODE" = 0 ]
check "the flip is made" [ "$(calls 'pr ready')" = 1 ]
check "cubic's reviews of the pull request are read" grep -q 'CALL api --paginate repos/{owner}/{repo}/pulls/42/reviews' "$GHS/log"
fixture
set_policy unit-owner
runs_pr_agent
echo green >"$GHS/ci"
printf '[%s]\n' "$(cubic_review @HEAD@ '**0 issues found across 2 files.**')" >"$GHS/reviews"
: >"$GHS/reviews_fail"
run_helper evaluate --spec specs/demo --task 1
check "an unreadable review list refuses the flip, never counting as cubic's review" \
  grep -q 'ci-rollup	fail	no PR-Agent run has finished on .*; request a review (scripts/request-reviewer.sh)' <<<"$OUT"
check "after trying the read" grep -q '/pulls/42/reviews' "$GHS/log"
fixture
set_policy unit-owner
runs_pr_agent
echo green >"$GHS/ci"
printf '[%s]\n' "$(cubic_review @HEAD@ '**0 issues found across 2 files.**')" >"$GHS/reviews"
echo 20 >"$GHS/reviews_stall"
started=$SECONDS
RF_GH_TIMEOUT=1 run_helper evaluate --spec specs/demo --task 1
check "a stalled review read is cut at the per-read bound and answers not reviewed" \
  grep -q 'ci-rollup	fail	no PR-Agent run has finished on .*; request a review (scripts/request-reviewer.sh)' <<<"$OUT"
check "and is named as unread" \
  grep -q "ci-rollup	fail	no PR-Agent run has finished on .*the pull request's reviews could not be read" <<<"$OUT"
check "and the stall does not hold the evaluation past the bound" [ $((SECONDS - started)) -lt 15 ]
fixture
set_policy unit-owner
runs_pr_agent
echo green >"$GHS/ci"
printf '[%s]\n' "$(cubic_review 1111111111111111111111111111111111111111 '**0 issues found across 2 files.**')" >"$GHS/reviews"
run_helper flip --spec specs/demo --task 1
check "a cubic review of an older head only leaves the head owing PR-Agent's run (exit 4)" [ "$CODE" = 4 ]
check "and no flip is made" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
runs_pr_agent
echo green >"$GHS/ci"
printf '[%s]\n' "$(cubic_review @HEAD@ '**cubic reached this workspace review limit.**')" >"$GHS/reviews"
run_helper flip --spec specs/demo --task 1
check "a refusal posted as cubic's review of the head is no review (exit 4)" [ "$CODE" = 4 ]
fixture
set_policy unit-owner
runs_pr_agent
echo pr-agent-failed >"$GHS/ci"
printf '[%s]\n' "$(cubic_review @HEAD@ '**0 issues found across 2 files.**')" >"$GHS/reviews"
run_helper flip --spec specs/demo --task 1
check "cubic's review never clears a failed PR-Agent run (exit 4)" [ "$CODE" = 4 ]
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
check "a check list of 100 with no count from the forge is a failed precondition" [ "$CODE" = 4 ]
check "and no flip is made on it" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
echo capped >"$GHS/ci"
echo 100 >"$GHS/rollup_total"
run_helper flip --spec specs/demo --task 1
check "a check list of 100 the forge also counts flips" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
echo reruns-green >"$GHS/ci"
echo 120 >"$GHS/rollup_total"
run_helper flip --spec specs/demo --task 1
check "120 entries whose latest runs passed, counted whole, flip" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
echo reruns-red >"$GHS/ci"
echo 120 >"$GHS/rollup_total"
run_helper flip --spec specs/demo --task 1
check "a latest run failing past entry 100 is a failed precondition" [ "$CODE" = 4 ]
check "and no flip is made past a red latest run" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
echo reruns-pending >"$GHS/ci"
echo 120 >"$GHS/rollup_total"
run_helper flip --spec specs/demo --task 1
check "a latest run pending past entry 100 holds the flip" [ "$CODE" = 4 ]
check "and no flip is made past a pending latest run" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
echo reruns-green >"$GHS/ci"
echo 150 >"$GHS/rollup_total"
run_helper flip --spec specs/demo --task 1
check "a list shorter than the forge's count is a failed precondition" [ "$CODE" = 4 ]
check "and no flip is made on a partial list" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
echo reruns-green >"$GHS/ci"
echo 150 >"$GHS/rollup_total"
run_helper evaluate --spec specs/demo --task 1
check "the evaluation says the list could not be read whole, at the end of the wait" \
  grep -q 'ci-rollup	fail	.*could not be read whole.* at the end of the' <<<"$OUT"
fixture
set_policy unit-owner
echo reruns-green >"$GHS/ci"
echo 119 >"$GHS/rollup_total"
run_helper flip --spec specs/demo --task 1
check "a list longer than the forge's count is a failed precondition" [ "$CODE" = 4 ]
check "and no flip is made on a list the count does not match" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
echo reruns-green >"$GHS/ci"
echo 121 >"$GHS/rollup_total_first"
echo 120 >"$GHS/rollup_total"
run_helper flip --spec specs/demo --task 1
check "a count that moved between the two reads is read again within the wait, then flips" [ "$CODE" = 0 ]
check "the count is read for the repository the pull request's url names and the pinned head" \
  grep -Eq "^CALL api graphql -f owner=acme -f name=widgets -f sha=$(git --git-dir="$F/origin.git" rev-parse "refs/heads/$BRANCH")" "$GHS/log"
fixture
set_policy unit-owner
echo reruns-green >"$GHS/ci"
echo 121 >"$GHS/rollup_total_first"
echo 120 >"$GHS/rollup_total"
echo 20 >"$GHS/rollup_total_stall"
started=$SECONDS
RF_GH_TIMEOUT=1 run_helper flip --spec specs/demo --task 1
check "a stalled count read is cut at the per-read bound and read again, then flips" [ "$CODE" = 0 ]
check "and the stall does not hold the flip past the bound" [ $((SECONDS - started)) -lt 15 ]
fixture
set_policy unit-owner
echo reruns-green >"$GHS/ci"
echo 120 >"$GHS/rollup_total"
echo 120 >"$GHS/rollup_total_first"
printf '%s' ',"url":"https://example.com/acme/widgets/pull/42"' >"$GHS/pr_extra"
run_helper flip --spec specs/demo --task 1
check "a pull request url off github.com is not counted, so a long list is a failed precondition" [ "$CODE" = 4 ]
fixture
set_policy unit-owner
echo 0123456789012345678901234567890123456789 >"$GHS/head_override"
run_helper flip --spec specs/demo --task 1
check "a rollup that keeps naming another head is refused unparked (exit 5)" [ "$CODE" = 5 ]
check "no flip on a moved head" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
runs_pr_agent
echo green >"$GHS/ci"
printf '[%s]\n' "$(cubic_review @HEAD@ '**0 issues found across 2 files.**')" >"$GHS/reviews"
echo 0123456789012345678901234567890123456789 >"$GHS/head_after_reviews"
was=$(gitf rev-parse HEAD)
run_polled 0 1 flip --spec specs/demo --task 1
check "a head that moved while the review was read is refused unparked (exit 5)" [ "$CODE" = 5 ]
check "the refusal says the branch moved" grep -q 'someone else moved the branch' <<<"$OUT"
check "no park is committed over it" [ "$(gitf rev-parse HEAD)" = "$was" ]
check "no flip on a head that moved then" [ "$(calls 'pr ready')" = 0 ]
fixture
set_policy unit-owner
runs_pr_agent
echo green >"$GHS/ci"
printf '[%s]\n' "$(cubic_review @HEAD@ '**0 issues found across 2 files.**')" >"$GHS/reviews"
echo 2 >"$GHS/head_lag_at"
run_polled 0 1 flip --spec specs/demo --task 1
check "a host that lags on the read after the review is read again, then flips" [ "$CODE" = 0 ]
fixture
set_policy unit-owner
runs_pr_agent
echo green >"$GHS/ci"
printf '[%s]\n' "$(cubic_review @HEAD@ '**0 issues found across 2 files.**')" >"$GHS/reviews"
echo 2 3 4 5 6 7 >"$GHS/head_lag_at"
run_polled 0 1 evaluate --spec specs/demo --task 1
check "one that lags on every read then: not ready (exit 4)" [ "$CODE" = 4 ]
check "and the evaluation says the head did not settle" grep -q 'the PR head did not settle on the pinned head' <<<"$OUT"
# after_review <reads that fail>: one attempt on a head cubic reviewed.
after_review() {
  fixture
  set_policy unit-owner
  runs_pr_agent
  echo green >"$GHS/ci"
  printf '[%s]\n' "$(cubic_review @HEAD@ '**0 issues found across 2 files.**')" >"$GHS/reviews"
  echo "$1" >"$GHS/rollup_fail_at"
  run_polled 0 1 flip --spec specs/demo --task 1
}
after_review 2
check "a read that fails once after the review is made again, then flips" [ "$CODE" = 0 ]
after_review '2 3 4'
check "one that keeps failing parks (exit 4)" [ "$CODE" = 4 ]
check "and no flip is made on the checks read before the review" [ "$(calls 'pr ready')" = 0 ]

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
