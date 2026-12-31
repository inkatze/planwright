#!/bin/bash
# Suite for the run evidence of scripts/bot-review.sh: a PR-Agent run whose
# check is not on the head. scripts/mc-readiness.sh judges it, and
# scripts/ready-flip.sh, asked about the same pull request, never takes it.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-bot-review-run.sh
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

# shellcheck source=tests/lib/bot-review-fixture.sh
. "$here/lib/bot-review-fixture.sh"

# The workflow runs no second review of a head its marker names with success.
NEW_HEAD="push a new head, as a further run skips this one, then add the bot-review label"
advised() { # advised <label> <step>: the readiness check names the step
  case $R_OUT in *"$2"*) ok "$1: the readiness check names the step" ;; *) fail "$1: the readiness check lacks '$2': $R_OUT" ;; esac
}
unadvised() { # unadvised <label>: neither answer of the last ask asks for a new head, as a further run reviews this one
  case $R_OUT$F_OUT in *"push a new head"*) fail "$1: a new head is asked for: $R_OUT $F_OUT" ;; *) ok "$1: no new head is asked for" ;; esac
}
unawaited() { # unawaited <label>: neither answer of the last ask waits for a run, as this one has ended
  case $R_OUT$F_OUT in *"ask again once run"*) fail "$1: a wait is advised: $R_OUT $F_OUT" ;; *) ok "$1: no wait is advised" ;; esac
}

comment_run
walk_only "a run started by a comment, its review posted, no check on the head" yes
forge_reset
both "no review at all" no "no PR-Agent run"

comment_run
comments "$(review "$BOT" "$POSTED")" "$(marker alice 4475.1 "$head" success)"
walk_only "a person's comment in the marker's shape" no "was last written by alice, not the PR-Agent workflow"
comment_run
comments "$(review "$BOT" "$POSTED")" "$(marker "$BOT" 4475.1 "$head" success "$BOT")"
walk_only "a marker the workflow edited in place" yes
comment_run
comments "$(review "$BOT" "$POSTED")" "$(marker "$BOT" 4475.1 "$head" success alice)"
walk_only "the workflow's marker, edited by a person" no "was last written by alice, not the PR-Agent workflow"
advised "the workflow's marker, edited by a person" "$NEW_HEAD"
comment_run
comments "$(review "$BOT" "$POSTED")" "$(marker alice 4475.1 "$head" success "$BOT")"
walk_only "a person's marker, edited by the workflow" no "was last written by alice, not the PR-Agent workflow"
# The latest marker of an attempt speaks for it, whoever wrote it last.
for later in "$head failure" "$head success" "$OLD success"; do
  comment_run
  # shellcheck disable=SC2086 # two words
  comments "$(review "$BOT" "$POSTED")" "$(marker "$BOT" 4475.1 "$head" success)" "$(later_marker $later alice)"
  walk_only "a good marker with a later one of ${later#* } on ${later%% *}, edited by a person" no "was last written by alice, not the PR-Agent workflow"
done
comment_run
comments "$(review "$BOT" "$POSTED")" "$(marker "$BOT" 4475.1 "$head" success)" "$(later_marker "$head" failure "$BOT")"
walk_only "a good marker with a later failed one" no "reports failure"
comment_run
comments "$(review alice "$POSTED" "$BOT")" "$(marker "$BOT" 4475.1 "$head" success)"
walk_only "a person's review, edited by the workflow" no "run 4475.1 posted no review"
comment_run
comments "$(comment "$BOT" "$POSTED" '<!-- pr-agent:review:full -->
')" "$(marker "$BOT" 4475.1 "$head" success)"
walk_only "a review holding no text" no "run 4475.1 posted no review"
comment_run
comments "$(review "$BOT" "$POSTED" alice)" "$(marker "$BOT" 4475.1 "$head" success)"
walk_only "the workflow's review, edited by a person" no "run 4475.1 posted no review"
comment_run
comments "$(review alice "$POSTED")" "$(marker "$BOT" 4475.1 "$head" success)"
walk_only "a person's comment in the review's shape" no "run 4475.1 posted no review"
comment_run
comments "$(review "$BOT" "$POSTED")" "$(marker "$BOT" 4475.1 "$OLD" success)"
walk_only "a review of an older head" no "names 111111111111, not the head"
unadvised "a review of an older head"
comment_run
jq -c --arg h "$head" '.data.repository.pullRequest.comments.nodes = [{author: {login: "alice", __typename: "User"}, editor: null,
  createdAt: "2026-12-24T10:09:00Z", lastEditedAt: null,
  body: ("<!-- pr-agent-run: id=" + ("1" * 200000) + ".1 head=" + $h + " status=success -->")}]' "$forge/comments.json" >"$tmp/long.json"
mv "$tmp/long.json" "$forge/comments.json"
walk_only "a marker's line with an id no run has" no "no PR-Agent run"
case $R_OUT$F_OUT in *11111111111111111111*) fail "the overlong id reached an answer" ;; *) ok "and neither names it" ;; esac
comment_run
jq -c --arg h "$head" '.data.repository.pullRequest.comments.nodes |= [range(3000) as $n | {author: {login: "alice", __typename: "User"}, editor: null,
  createdAt: "2026-12-24T10:09:00Z", lastEditedAt: null, body: "<!-- pr-agent-run: id=\($n + 1).1 head=\($h) status=success -->"}]
  + map(select(.body | startswith("<!-- pr-agent-run") | not)) + [.[] | select(.body | startswith("<!-- pr-agent-run")) | .body |= sub("success"; "failure")]' \
  "$forge/comments.json" >"$tmp/many.json"
mv "$tmp/many.json" "$forge/comments.json"
walk_only "more markers than an answer can name" no "2980 more run markers by others"
advised "more markers than an answer can name" "run marker 4475.1 reports failure"
comment_run
comments "$(review "$BOT" "$POSTED")" "$(marker "$BOT" 4475.1 "${head:0:12}" success)"
walk_only "a marker naming only part of the head" no "not the head"
comment_run
comments "$(marker "$BOT" 4475.1 "$head" success)"
walk_only "a run that posted no review" no "run 4475.1 posted no review"
advised "a run that posted no review" "$NEW_HEAD"
unawaited "a run that posted no review"
comment_run
comments "$(review "$BOT" 2026-12-24T09:59:59Z)" "$(marker "$BOT" 4475.1 "$head" success)"
walk_only "another run's review, posted while this one was queued" no "run 4475.1 posted no review"
comment_run
comments "$(review "$BOT" 2026-12-24T10:09:01Z)" "$(marker "$BOT" 4475.1 "$head" success)"
walk_only "another run's review, posted after this one's marker" no "run 4475.1 posted no review"
comment_run
comments "$(review "$BOT" "$POSTED")" "$(marker "$BOT" 4475.1 "$head" failure)"
walk_only "a run that failed" no "reports failure"
unadvised "a run that failed"
comment_run
attempt 4475 1 PR-Agent completed neutral
walk_only "a run that finished neutral" yes
comment_run
attempt 4475 1 PR-Agent in_progress ''
walk_only "a run still going" no "attempt 4475.1 is IN_PROGRESS"
advised "a run still going" "ask again once run 4475.1 has finished and can be read"
comment_run
attempt 4475 1 PR-Agent queued ''
walk_only "a run still queued" no "attempt 4475.1 is QUEUED"
advised "a run still queued" "ask again once run 4475.1 has finished and can be read"
comment_run
attempt 4475 1 PR-Agent completed skipped
walk_only "a skipped attempt" no "attempt 4475.1 is SKIPPED"
# Only a comment's run speaks for a head its check is not on.
for event in pull_request pull_request_target workflow_dispatch; do
  comment_run
  attempt 4475 1 PR-Agent completed success "$event"
  walk_only "a run started by $event, re-run after the head moved" no "attempt 4475.1 was started by $event, not by a comment"
done
advised "such a run" "$NEW_HEAD"
unawaited "such a run"
comment_run
attempt 4475 1 PR-Agent completed success pull_request
checks "$BUILD" "$(agent_check COMPLETED SUCCESS)"
both "a run started by pull_request on the head itself, with its check and marker" yes
# An attempt of several jobs ends as the whole attempt did.
comment_run
jobs PR-Agent=success notify=success
walk_only "a run whose jobs all finished green" yes
comment_run
attempt 4475 1 PR-Agent completed failure
jobs PR-Agent=success notify=failure
walk_only "a run whose other job failed" no "attempt 4475.1 is FAILURE"
comment_run
attempt 4475 1 PR-Agent completed cancelled
jobs PR-Agent=success notify=cancelled
walk_only "a run whose other job was cancelled" no "attempt 4475.1 is CANCELLED"
comment_run
attempt 4475 1 PR-Agent in_progress ''
jobs PR-Agent=success notify=
walk_only "a run whose other job still runs" no "attempt 4475.1 is IN_PROGRESS"
comment_run
attempt 4475 1 PR-Agent completed failure
jobs 'PR-Agent (a)=success' 'PR-Agent (b)=failure'
walk_only "a matrix with a red leg" no "attempt 4475.1 is FAILURE"
comment_run
attempt 4475 1 PR-Agent completed failure
jobs gate=success review=failure
walk_only "a run with no job of that name, its first one green" no "attempt 4475.1 is FAILURE"
# The review job's start opens the span its review is looked for in.
comment_run
jobs gate=success PR-Agent=success=2026-12-24T10:08:30Z
walk_only "another run's review, posted while only this run's first job ran" no "run 4475.1 posted no review"
comment_run
# shellcheck disable=SC2016 # a jq program's own text
jobs 'PR-Agent=success=2026-12-24T10:00:00Z" as $x | "2026-12-24T10:00:00Z'
walk_only "a job start that is no time" no "attempt 4475.1 was not read"
comment_run
jobs
walk_only "a run with no jobs" no "attempt 4475.1 was not read"
comment_run
attempt 4475 1 ci completed success
walk_only "another workflow's run" no "belongs to ci, not PR-Agent"
comment_run
rm -rf "$forge/attempt-4475"
walk_only "an attempt that cannot be read" no "attempt 4475.1 was not read"
advised "an attempt that cannot be read" "ask again once run 4475.1 has finished and can be read"
comment_run
: >"$forge/attempt-4475/attempts/1.json.partial"
walk_only "an attempt in a read that then fails" no "attempt 4475.1 was not read"
comment_run
printf 'not json\n' >"$forge/attempt-4475/attempts/1.json"
walk_only "an attempt record that does not parse" no "attempt 4475.1 was not read"
comment_run
: >"$forge/comments.json.partial"
walk_only "a good run's comments in a read that then fails" no "the pull request's comments could not be read"
comment_run
rm -f "$forge/comments.json"
walk_only "comments that cannot be read" no "the pull request's comments could not be read"
comment_run
checks "$BUILD" "$(agent_check COMPLETED SKIPPED)"
OWN_CHECK="no run marker counts beside the PR-Agent check on the head itself"
walk_only "a good comment run beside a skipped PR-Agent check" no "$OWN_CHECK"
advised "a good comment run beside a skipped PR-Agent check" "$NEW_HEAD"
for middle in FAILURE CANCELLED; do
  comment_run
  checks "$BUILD" "$(agent_check COMPLETED SUCCESS 2026-12-24T10:00:00Z)" "$(agent_check COMPLETED "$middle" 2026-12-24T11:00:00Z)" \
    "$(agent_check COMPLETED SKIPPED 2026-12-24T12:00:00Z)"
  walk_only "a good marker with a success, a $middle and a skip on the head" no "$OWN_CHECK"
done
comment_run
checks "$BUILD" "$(agent_check COMPLETED FAILURE)"
both "a good comment run beside a red PR-Agent check" no

if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all bot-review run tests passed"
