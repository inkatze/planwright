# shellcheck shell=bash
# shellcheck disable=SC2034,SC2329 # read and called by the sourcing test
# Shared fixture for the bot-review tests: one fixture forge that answers
# scripts/mc-readiness.sh and scripts/ready-flip.sh alike, and both(), which
# holds the two to the same verdict on the same pull request (walk_only() for a
# run started by a comment, which only the first takes). The sourcing test
# sets here and repo_root, and defines failures, fail and ok, before sourcing.

: "${here:?set here before sourcing}" "${repo_root:?set repo_root before sourcing}"

# shellcheck source=tests/lib/mc-readiness-fixture.sh
. "$here/lib/mc-readiness-fixture.sh"

grep '^ready_flip_ci_wait:' "$repo_root/config/defaults.yml" >>"$core/config/defaults.yml"
branch=planwright/flight/demo
gitr() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
gitr checkout -q -b "$branch"
mkdir -p "$repo/.github/workflows"
wf="$repo/.github/workflows/pr-agent.yml"

# workflow <types> <filter>: the head's PR-Agent workflow, committed, with a
# convergence record for the new head.
workflow() {
  {
    printf '"on":\n  pull_request:\n    types: [%s]\njobs:\n  review:\n' "$1"
    [ -z "$2" ] || printf '    if: %s\n' "$2"
    printf '    env:\n      PR_AGENT_IMAGE: pragent/pr-agent@sha256:0\n'
  } >"$wf"
  gitr add .github/workflows
  gitr commit -q -m 'ci: the bot review'
  head=$(gitr rev-parse HEAD)
  run=$(/bin/bash "$repo_root/scripts/step-record.sh" --worktree "$repo" new-run)
  /bin/bash "$repo_root/scripts/step-record.sh" --worktree "$repo" write --completion --run "$run" \
    --point convergence --head "$head" >"$tmp/record.out" || fail "the fixture convergence record"
}
LABEL_FILTER="contains(' ready_for_review: review_requested: labeled:bot-review ', format(' {0}:{1} ', github.event.action, github.event.label.name))"
workflow 'ready_for_review, review_requested, labeled' "$LABEL_FILTER"

# The forge: JSON files under $forge, each answer run through the caller's
# --jq when it gives one. A missing file is a failed read, and one with a
# .partial beside it fails after it answered. Each call is logged to $tmp/calls.
# A comment's last edit is answered only to a query that asks for it.
forge="$tmp/forge"
mkdir -p "$forge" "$tmp/bin"
cat >"$tmp/bin/gh" <<EOF
#!/bin/sh
jqp=. prev=''
for a in "\$@"; do
  [ "\$prev" != --jq ] || jqp=\$a
  prev=\$a
done
printf '%s\n' "\$*" >>"$tmp/calls"
answer() {
  [ ! -f "$forge/\$1.partial" ] || { jq -r "\$jqp" "$forge/\$1"; exit 1; }
  [ -f "$forge/\$1" ] && exec jq -r "\$jqp" "$forge/\$1"
  echo 'HTTP 502' >&2
  exit 1
}
case "\$1 \$2" in
  'pr view') answer pr.json ;;
  'api graphql')
    case "\$*" in *' editor { __typename login } '*) ;; *) jqp="del(.data.repository.pullRequest.comments.nodes[]?.editor) | (\$jqp)" ;; esac
    case "\$*" in *' lastEditedAt '*) ;; *) jqp="del(.data.repository.pullRequest.comments.nodes[]?.lastEditedAt) | (\$jqp)" ;; esac
    case "\$*" in
    *' -F owner={owner} -F name={repo} -F number=7 '*'comments(first: 100'*) answer comments.json ;;
    *' -f owner=acme -f name=web -F number=7 '*'comments(first: 100'*) answer comments.json ;;
    *'comments(first: 100'*) exit 1 ;;
  esac; answer threads.json ;;
esac
for a in "\$@"; do
  case \$a in
    # Asked for the reviews, the forge moves on to pr.after when a test sets it.
    */pulls/7/reviews*)
      [ ! -f "$forge/pr.after" ] || mv "$forge/pr.after" "$forge/pr.json"
      answer reviews.json
      ;;
    */actions/runs/*/attempts/*/jobs*) a=\${a##*/runs/} && answer "attempt-\${a%/jobs*}.json" ;;
    */actions/runs/*/attempts/*)
      run=\$(jq -ce .run "$forge/attempt-\${a##*/runs/}.json") || exit 1
      printf '%s\n' "\$run" | jq -r "\$jqp"
      exit ;;
    # The REST comment list holds the same pull request.
    */issues/7/comments*)
      jq -c '[.data.repository.pullRequest.comments.nodes[] | {user: {login: (.author.login + (if .author.__typename == "Bot" then "[bot]" else "" end))},
        updated_at: (.lastEditedAt // .createdAt), body}]' "$forge/comments.json" | jq -r "\$jqp"
      exit ;;
    */compare/*) echo 0; exit 0 ;;
  esac
done
exit 1
EOF
chmod +x "$tmp/bin/gh"
printf '%s\n' '{"data":{"repository":{"pullRequest":{"author":{"login":"me"},"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}}' >"$forge/threads.json"
: >"$tmp/no-cond"

OLD=1111111111111111111111111111111111111111
BUILD='{"__typename":"CheckRun","name":"build","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS"}'
agent_check() { # agent_check <status> <conclusion> [<started>]
  printf '{"__typename":"CheckRun","name":"PR-Agent","workflowName":"PR-Agent","status":"%s","conclusion":"%s"%s}' "$1" "$2" "${3:+,\"startedAt\":\"$3\"}"
}
comment() { # comment <login> <time> <body> [<login that last edited it>]
  jq -nc --arg l "$1" --arg t "$2" --arg b "$3" --arg e "${4:-}" '
    def actor: {login: rtrimstr("[bot]"), __typename: (if endswith("[bot]") then "Bot" else "User" end)};
    {author: ($l | actor), createdAt: $t, body: $b}
    + (if $e == "" then {editor: null, lastEditedAt: null} else {editor: ($e | actor), lastEditedAt: $t} end)'
}
marker() { # marker <login> <run>.<attempt> <head> <status> [<last editor>]
  comment "$1" 2026-12-24T10:09:00Z "<!-- pr-agent-run: id=$2 head=$3 status=$4 -->
PR-Agent run reviewed it." "${5:-}"
}
later_marker() { # later_marker <head> <status> <last editor>: the workflow's second marker of attempt 4475.1, edited last
  marker "$BOT" 4475.1 "$1" "$2" "$3" | jq -c '.lastEditedAt = "2026-12-24T10:20:00Z"'
}
review() { # review <login> <time> [<last editor>]: a review comment PR-Agent posts
  comment "$1" "$2" '## PR Reviewer Guide
<!-- pr-agent:review:full -->
No major issues detected.' "${3:-}"
}
cubic() { # cubic <login> <commit> <summary>
  jq -nc --arg l "$1" --arg c "$2" --arg s "$3" '{user: {login: $l}, commit_id: $c,
    body: ("<!-- cubic:review-summary:start -->\n" + $s + "\n<!-- cubic:review-summary:end -->")}'
}
attempt() { # attempt <run> <attempt> <workflow> <status> <conclusion> [<event>]: its one job ends as it does
  mkdir -p "$forge/attempt-$1/attempts"
  # Triggered at 09:50 and held until its job started at 10:00.
  jq -nc --arg n "$3" --arg s "$4" --arg c "$5" --arg e "${6:-issue_comment}" '
    {status: $s, conclusion: (if $c == "" then null else $c end)} as $end
    | {run: ({name: $n, event: $e, run_started_at: "2026-12-24T09:50:00Z"} + $end),
       jobs: [{name: $n, workflow_name: $n, started_at: "2026-12-24T10:00:00Z"} + $end]}' >"$forge/attempt-$1/attempts/$2.json"
}
jobs() { # jobs [<name>=<conclusion>[=<started>]...]: the jobs of attempt 4475.1, each started at 10:00 unless it says; an empty conclusion still runs
  printf '%s\n' "$@" | jq -Rsc 'split("\n") | map(select(. != "") | split("=") | {name: .[0], workflow_name: "PR-Agent",
    started_at: (.[2] // "2026-12-24T10:00:00Z"), status: (if .[1] == "" then "in_progress" else "completed" end),
    conclusion: (if .[1] == "" then null else .[1] end)})' >"$tmp/jobs.json"
  jq -c --slurpfile j "$tmp/jobs.json" '.jobs = $j[0]' "$forge/attempt-4475/attempts/1.json" >"$tmp/jobs.new" \
    && mv "$tmp/jobs.new" "$forge/attempt-4475/attempts/1.json"
}
BOT='github-actions[bot]'
CB='cubic-dev-ai[bot]'
POSTED=2026-12-24T10:08:00Z

checks() { # checks <entry>...
  # The url names no https repository, so the flip never asks the core.
  roll=$(printf '%s\n' "$@" | jq -sc .)
  jq -nc --arg h "$head" --arg b "$branch" --argjson r "$roll" '{number: 7, isDraft: true, state: "OPEN",
    baseRefName: "main", headRefName: $b, headRefOid: $h, isCrossRepository: false, mergeable: "MERGEABLE",
    url: "fixture:acme/web/pull/7", labels: [], author: {login: "octo", is_bot: false},
    files: [{path: "src/app.c", changeType: "MODIFIED"}], changedFiles: 1, body: "x", statusCheckRollup: $r}' >"$forge/pr.json"
}
comments() { # comments [<comment>...]
  printf '%s\n' "$@" | jq -sc '{data: {repository: {pullRequest: {comments: {pageInfo: {hasNextPage: false}, nodes: .}}}}}' >"$forge/comments.json"
}
reviews() { printf '%s\n' "$@" | jq -sc . >"$forge/reviews.json"; }
# forge_reset: a green draft whose head no bot reviewed.
forge_reset() {
  rm -rf "$forge"/attempt-*
  rm -f "$forge"/*.partial
  comments
  printf '[]\n' >"$forge/reviews.json"
  checks "$BUILD"
}
# comment_run: a run a review comment started. Its check is on another commit,
# so its marker, its attempt and its posted review speak for the head.
comment_run() {
  forge_reset
  comments "$(review "$BOT" "$POSTED")" "$(marker "$BOT" 4475.1 "$head" success)"
  attempt 4475 1 PR-Agent completed success
}

# ask <scripts dir>: both ready checks over the forge as it stands. Sets R and
# F, yes when the readiness walk and the flip's check rollup each pass the
# head, and R_OUT and F_OUT. The walk judges the draft with its cadence and
# guard settled, so checks and the bot review alone decide it.
ask_readiness() { # ask_readiness <scripts dir>
  rm -f "$tmp/ev" "$tmp/ev.walk"
  (PATH="$tmp/bin:$PATH" mc_env /bin/bash "$1/mc-readiness.sh" collect --program alpha --repo acme/web --pr 7 \
    --worktree "$repo" --out "$tmp/ev") || return
  awk -F '\t' -v h="$head" '$1 != "cadence" && $1 != "guard" { print } END { print "cadence\taudited\t" h }' "$tmp/ev" >"$tmp/ev.walk"
  (mc_env /bin/bash "$1/mc-readiness.sh" walk --evidence "$tmp/ev.walk" --conditions "$tmp/no-cond")
}
ask_flip() { # ask_flip <scripts dir>
  (PATH="$tmp/bin:$PATH" mc_env env PLANWRIGHT_READY_FLIP_POLL_SECONDS=0 PLANWRIGHT_READY_FLIP_MAX_POLLS=1 \
    PLANWRIGHT_READY_GUARD_RETRY_DELAY=0 /bin/bash "$1/ready-flip.sh" evaluate --flight --pr 7)
}
ask() {
  ask_readiness "$1" >"$tmp/r.out" 2>&1 &
  ask_flip "$1" >"$tmp/f.out" 2>&1
  wait
  R_OUT=$(cat "$tmp/r.out") F_OUT=$(cat "$tmp/f.out")
  R=unread
  case $R_OUT in
    "ready$tab"*) R=yes ;;
    "not-ready$tab"* | "request-review$tab"*) R=no ;;
  esac
  F=unread
  case $F_OUT in
    *"pred${tab}ci-rollup${tab}pass"*) F=yes ;;
    *"pred${tab}ci-rollup${tab}fail"*) F=no ;;
  esac
}
# walk_only <label> <yes|no> [<reason>]: what the readiness check answers to a
# run whose check is not on the head, and why. The flip takes no such run, and
# names the step that puts a check there.
walk_only() {
  ask "$repo_root/scripts"
  if [ "$R" = "$2" ] && [ "$F" = no ]; then
    ok "$1: the readiness check answers $2, and the flip no"
  else
    fail "$1: want $2 and no, the readiness check answers $R and the flip $F"
    printf '%s\n' "----- mc-readiness -----" "$R_OUT" "----- ready-flip -----" "$F_OUT" "------------------" >&2
  fi
  case $F_OUT in
    *"one started by a comment leaves no check there, so it does not count; add the bot-review label"*) ok "$1: the flip names what it waits for" ;;
    *) fail "$1: the flip lacks what it waits for: $F_OUT" ;;
  esac
  [ -n "${3:-}" ] || return 0
  case $R_OUT in *"$3"*) ok "$1: the readiness check says why" ;; *) fail "$1: the readiness check lacks '$3': $R_OUT" ;; esac
}
# both <label> <yes|no> [<reason both name>]
both() {
  ask "$repo_root/scripts"
  if [ "$R" = "$F" ] && [ "$R" = "$2" ]; then
    ok "$1: both answer $2"
  else
    fail "$1: want $2, the readiness check answers $R and the flip $F"
    printf '%s\n' "----- mc-readiness -----" "$R_OUT" "----- ready-flip -----" "$F_OUT" "------------------" >&2
  fi
  [ -n "${3:-}" ] || return 0
  case $R_OUT in *"$3"*) ok "$1: the readiness check says why" ;; *) fail "$1: the readiness check lacks '$3': $R_OUT" ;; esac
  case $F_OUT in *"$3"*) ok "$1: the flip says why" ;; *) fail "$1: the flip lacks '$3': $F_OUT" ;; esac
}
