#!/bin/bash
# Tests for scripts/pr-agent-fallback.sh, the PR-Agent workflow's fallback
# gate: PR-Agent is the hosted reviewer's stand-in, so a pull request the
# hosted reviewer already reviewed pays for no second review, and one it
# refused for quota, or left unanswered for its window, gets PR-Agent's. A
# stub gh answers from fixture files; nothing here reaches a real host.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$here/../scripts/pr-agent-fallback.sh"
WORKFLOW="$here/../.github/workflows/pr-agent.yml"
failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }
command -v jq >/dev/null 2>&1 || {
  echo "FAIL: jq is required to run the script's jq programs" >&2
  exit 1
}
[ -f "$SCRIPT" ] || {
  echo "FAIL: scripts/pr-agent-fallback.sh is missing" >&2
  exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-pr-agent-fallback.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
# The gh stub runs the --jq program over the fixture of the endpoint asked
# for, as gh would over the API's answer. The nth read of an endpoint takes
# <endpoint>.<n>.json when it exists, so a fixture can change between polls;
# $GHS_FAIL names an endpoint whose read fails the way an API error does.
cat >"$tmp/bin/gh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$GHS_DIR/log"
filter='' kind=''
while [ "$#" -gt 0 ]; do
  case $1 in
    --jq) filter=$2 ;;
    */pulls/*/reviews\?*) kind=reviews ;;
    */issues/*/comments\?*) kind=comments ;;
  esac
  shift
done
[ -n "$kind" ] || { echo "stub gh: unexpected call" >&2; exit 1; }
[ "${GHS_FAIL:-}" != "$kind" ] || { echo '{"message":"Bad credentials"}'; exit 1; }
n=$(($(cat "$GHS_DIR/n.$kind" 2>/dev/null || echo 0) + 1))
echo "$n" >"$GHS_DIR/n.$kind"
file="$GHS_DIR/$kind.$n.json"
[ -f "$file" ] || file="$GHS_DIR/$kind.json"
jq -r "$filter" "$file"
STUB
chmod +x "$tmp/bin/gh"

BOT='cubic-dev-ai[bot]'
# Times relative to now, in the shape the API prints them.
ago() { jq -rn --argjson s "$1" 'now - $s | floor | todateiso8601'; }
review() { # review <login> <seconds ago>
  printf '{"user":{"login":"%s"},"state":"COMMENTED","submitted_at":"%s","body":"<!-- cubic:review-summary:start -->\\n**0 issues found**"}' "$1" "$(ago "$2")"
}
comment() { # comment <login> <seconds ago> <body, JSON-escaped>
  printf '{"user":{"login":"%s"},"created_at":"%s","body":"%s"}' "$1" "$(ago "$2")" "$3"
}
ask() { comment alice "$1" '@cubic-dev-ai review this PR'; }
ack() { comment "$BOT" "$1" '> @cubic-dev-ai review this PR\n\n@alice I have started the AI code review. It will take a few minutes to complete.'; }
# The refusal cubic posts, as read from this repository's pull requests.
refusal() { comment "$BOT" "$1" "> @cubic-dev-ai review this PR\\n\\n@alice cubic can't start this review because your workspace has reached its free monthly review limit. cubic has reviewed 40,041 of the 40,000 allowed lines of code this month. [Upgrade now](https://www.cubic.dev/settings?tab=billing) to resume reviews."; }

run() { # run <reviews json> <comments json> [args...]
  rm -rf "$tmp/gh"
  mkdir -p "$tmp/gh"
  printf '%s\n' "$1" >"$tmp/gh/reviews.json"
  printf '%s\n' "$2" >"$tmp/gh/comments.json"
  shift 2
  [ -z "${LATER_REVIEWS:-}" ] || printf '%s\n' "$LATER_REVIEWS" >"$tmp/gh/reviews.2.json"
  [ -z "${LATER_COMMENTS:-}" ] || printf '%s\n' "$LATER_COMMENTS" >"$tmp/gh/comments.2.json"
  : >"$tmp/out"
  : >"$tmp/gh/log"
  began=$SECONDS
  OUT=$(env PATH="$tmp/bin:$PATH" GHS_DIR="$tmp/gh" GHS_FAIL="${GHS_FAIL:-}" \
    GITHUB_REPOSITORY=acme/widgets GITHUB_OUTPUT="$tmp/out" \
    /bin/bash "$SCRIPT" "$@" 2>&1)
  CODE=$?
  TOOK=$((SECONDS - began))
}
want() { # want <label> <needed value>
  if [ "$CODE" = 0 ] && [ "$(cat "$tmp/out")" = "needed=$2" ]; then
    ok "$1"
  else
    fail "$1 (exit $CODE, output '$(cat "$tmp/out")'): $OUT"
  fi
}
quick() { # quick <label>: the answer came without waiting out the window
  if [ "$TOOK" -lt 10 ]; then ok "$1"; else fail "$1: took ${TOOK}s"; fi
}
reads() { grep -c "/$1?" "$tmp/gh/log"; }

# The defect: the hosted reviewer has reviewed, and PR-Agent ran anyway.
run "[$(review "$BOT" 300)]" "[$(ask 600), $(ack 595)]" --pr 42
want "a pull request the hosted reviewer reviewed needs no PR-Agent review" false
quick "and the answer does not wait for the window"
case $OUT in *'::notice title=PR-Agent not needed::'*) ok "the skip is announced" ;; *) fail "the skip is not announced: $OUT" ;; esac
if grep -q 'repos/acme/widgets/pulls/42/reviews' "$tmp/gh/log" && grep -q 'repos/acme/widgets/issues/42/comments' "$tmp/gh/log"; then
  ok "the pull request's own reviews and comments are read"
else
  fail "the reads: $(cat "$tmp/gh/log")"
fi
run "[$(review "$BOT" 300)]" "[]" --pr 42
want "a review with no request comment on the pull request counts too" false
run "[$(review alice 300), $(review 'github-actions[bot]' 200)]" "[$(ask 9000)]" --pr 42
want "another account's review never stands in for the hosted reviewer's" true

# A quota refusal is the hosted reviewer's own reply to the newest request.
# Short windows below bound the wait a regression would fall into.
run "[]" "[$(ask 60), $(refusal 55)]" --pr 42 --window-seconds 75 --poll-seconds 1
want "a quota refusal needs PR-Agent" true
quick "and the refusal is acted on at once"
case $OUT in *'::notice title=PR-Agent needed::'*refus*) ok "the refusal is named" ;; *) fail "the refusal is not named: $OUT" ;; esac
run "[$(review "$BOT" 3600)]" "[$(ask 3900), $(ack 3895), $(ask 60), $(refusal 55)]" --pr 42
want "a refusal newer than the last review needs PR-Agent" true
run "[$(review "$BOT" 300)]" "[$(ask 3900), $(refusal 3895), $(ask 600), $(ack 595)]" --pr 42
want "a review newer than an old refusal needs none" false
run "[]" "[$(ask 3900), $(refusal 3895), $(ask 20), $(ack 15)]" --pr 42 --window-seconds 0
want "an old refusal the hosted reviewer has since answered past is no refusal" true
case $OUT in *refus*) fail "an answered-past refusal is still named as one: $OUT" ;; *) ok "and the reason given is the window, not the refusal" ;; esac
run "[]" "[$(comment alice 60 "cubic can't start this review because the workspace reached its limit"), $(ask 9000)]" --pr 42 --window-seconds 0
case $OUT in *refus*) fail "a person quoting the refusal reads as one: $OUT" ;; *) ok "only the hosted reviewer's own comment is a refusal" ;; esac
run "[$(review "$BOT" 300)]" "[$(comment "$BOT" 200 "Heads up: you have reached your flex budget.")]" --pr 42
want "a budget note that is no refusal leaves the review standing" false

# No review: wait out the window, counted from the request.
run "[]" "[]" --pr 42 --window-seconds 0
want "no review and no window left needs PR-Agent" true
run "[]" "[$(ask 20), $(ack 15)]" --pr 42 --window-seconds 0
want "an acknowledgement is neither a review nor a refusal" true
run "[]" "[$(ask 9000), $(ack 8995)]" --pr 42 --window-seconds 600
want "a request older than the window has had its window" true
quick "and waits no further"
if [ "$(reads reviews)" = 1 ]; then ok "a spent window reads once"; else fail "a spent window read $(reads reviews) times"; fi
run "[]" "[]" --pr 42 --window-seconds 2 --poll-seconds 1
want "an unanswered window ends in PR-Agent" true
if [ "$(reads reviews)" -ge 2 ]; then ok "the window is polled until it ends"; else fail "the window was read $(reads reviews) time(s)"; fi
LATER_REVIEWS="[$(review "$BOT" 0)]" run "[]" "[$(ask 5), $(ack 3)]" --pr 42 --window-seconds 30 --poll-seconds 1
want "a review that lands inside the window needs no PR-Agent review" false
quick "and ends the wait"
LATER_COMMENTS="[$(ask 5), $(refusal 0)]" run "[]" "[$(ask 5)]" --pr 42 --window-seconds 30 --poll-seconds 1
want "a refusal that lands inside the window needs PR-Agent" true
quick "and ends the wait too"

# A new request after a review: the reply to it decides.
LATER_COMMENTS="[$(ask 5), $(refusal 0)]" run "[$(review "$BOT" 3600)]" "[$(ask 5)]" --pr 42 --window-seconds 30 --poll-seconds 1
want "a refusal of a re-request is waited for and needs PR-Agent" true
LATER_COMMENTS="[$(ask 5), $(ack 0)]" run "[$(review "$BOT" 3600)]" "[$(ask 5)]" --pr 42 --window-seconds 30 --poll-seconds 1
want "an acknowledged re-request needs none" false
quick "and is not waited on past the acknowledgement"
run "[$(review "$BOT" 3600)]" "[$(ask 5)]" --pr 42 --window-seconds 2 --poll-seconds 1
want "a re-request left unanswered keeps the earlier review" false

# A read that fails reviews rather than skips.
GHS_FAIL=reviews run "[$(review "$BOT" 300)]" "[]" --pr 42
want "a failed read of the reviews needs PR-Agent" true
case $OUT in *'::warning'*) ok "the failed read is named" ;; *) fail "the failed read is silent: $OUT" ;; esac
GHS_FAIL=comments run "[$(review "$BOT" 300)]" "[]" --pr 42
want "a failed read of the comments needs PR-Agent" true
run "[$(review "$BOT" 300)]" "[]" --pr 42 --refusal '(['
want "a refusal pattern that is no expression needs PR-Agent" true
case $OUT in *'::warning'*) ok "the bad pattern is named" ;; *) fail "the bad pattern is silent: $OUT" ;; esac

# The knobs.
run "[$(review 'other-reviewer[bot]' 300)]" "[]" --pr 42 --reviewer 'other-reviewer[bot]'
want "the hosted reviewer's login is a setting" false
run "[]" "[$(comment "$BOT" 5 'no more reviews today')]" --pr 42 --refusal 'no more reviews' --window-seconds 15 --poll-seconds 1
want "the refusal pattern is a setting" true
case $OUT in *refus*) ok "and its match is named a refusal" ;; *) fail "the configured pattern was not matched: $OUT" ;; esac
run "[{\"user\":{\"login\":\"$BOT\"},\"state\":\"PENDING\",\"submitted_at\":null}]" "[$(ask 9000)]" --pr 42
want "a review not yet submitted is no review" true
run "[{\"user\":null,\"submitted_at\":\"$(ago 5)\"}, $(review "$BOT" 300)]" "[{\"user\":null,\"created_at\":\"$(ago 5)\",\"body\":null}]" --pr 42
want "an entry with no author or body is passed over" false
# Pages arrive as separate arrays, which gh --paginate --jq answers one by one.
rm -rf "$tmp/gh"
mkdir -p "$tmp/gh"
printf '%s\n%s\n' "[$(review alice 400)]" "[$(review "$BOT" 300)]" >"$tmp/gh/reviews.json"
printf '%s\n%s\n' "[$(ask 600)]" "[$(ack 595)]" >"$tmp/gh/comments.json"
OUT=$(env PATH="$tmp/bin:$PATH" GHS_DIR="$tmp/gh" GITHUB_REPOSITORY=acme/widgets GITHUB_OUTPUT="$tmp/out2" \
  /bin/bash "$SCRIPT" --pr 42 2>&1)
if [ "$(cat "$tmp/out2")" = "needed=false" ]; then ok "a review on a later page is found"; else fail "a paged answer reads '$(cat "$tmp/out2")': $OUT"; fi
OUT=$(env -u GITHUB_OUTPUT PATH="$tmp/bin:$PATH" GHS_DIR="$tmp/gh" GITHUB_REPOSITORY=acme/widgets \
  /bin/bash "$SCRIPT" --pr 42 2>&1)
case $OUT in *"needed=false"*) ok "with no GITHUB_OUTPUT the answer goes to stdout" ;; *) fail "no stdout answer: $OUT" ;; esac

run "[]" "[]" --pr x
if [ "$CODE" = 2 ]; then ok "a pull request that is no number is a usage error"; else fail "a bad --pr exits $CODE"; fi
run "[]" "[]"
if [ "$CODE" = 2 ]; then ok "a missing --pr is a usage error"; else fail "a missing --pr exits $CODE"; fi
run "[]" "[]" --pr 42 --window-seconds soon
if [ "$CODE" = 2 ]; then ok "a window that is no number is a usage error"; else fail "a bad window exits $CODE"; fi
run "[]" "[]" --pr 42 --poll-seconds 0
if [ "$CODE" = 2 ]; then ok "a poll interval of zero is a usage error"; else fail "a zero poll exits $CODE"; fi
run "[]" "[]" --pr 42 --reviewer 'a"b'
if [ "$CODE" = 2 ]; then ok "a reviewer that is no login is a usage error"; else fail "a bad reviewer exits $CODE"; fi
run "[]" "[]" --pr 42 --refusal ''
if [ "$CODE" = 2 ]; then ok "an empty refusal pattern is a usage error"; else fail "an empty pattern exits $CODE"; fi
run "[]" "[]" --pr 42 --extra
if [ "$CODE" = 2 ]; then ok "an unknown argument is a usage error"; else fail "an unknown argument exits $CODE"; fi
if [ ! -s "$tmp/gh/log" ]; then ok "a usage error reads nothing"; else fail "a usage error still read: $(cat "$tmp/gh/log")"; fi
OUT=$(env PATH="$tmp/bin:$PATH" GHS_DIR="$tmp/gh" GITHUB_REPOSITORY='a b/c' /bin/bash "$SCRIPT" --pr 42 2>&1)
CODE=$?
if [ "$CODE" = 2 ]; then ok "a malformed GITHUB_REPOSITORY is a usage error"; else fail "a malformed GITHUB_REPOSITORY exits $CODE"; fi

# The workflow acts on the answer: the gate runs after the once-per-head check
# and before the review, and a `false` skips the review and its run marker
# while the job, the check the ready gates read, still succeeds.
step() { awk -v n="      - name: $1" '/^      - name: / { on = ($0 == n) } on' "$WORKFLOW"; }
gate=$(step "Skip a review the hosted reviewer covered")
missing=""
# shellcheck disable=SC2016 # the workflow's literal text
for want in '        id: fallback' \
  "if: env.HAS_KEY == 'true' && steps.prior.outputs.reviewed != 'true' && vars.PR_AGENT_FALLBACK_ONLY != 'false'" \
  '/bin/bash scripts/pr-agent-fallback.sh --pr "$PR"' '--reviewer "$REVIEWER"' '--window-seconds "$WINDOW"' \
  'GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}' 'PR: ${{ github.event.pull_request.number }}' \
  "REVIEWER: \${{ vars.PR_AGENT_FALLBACK_REVIEWER || 'cubic-dev-ai[bot]' }}" \
  "WINDOW: \${{ vars.PR_AGENT_FALLBACK_WINDOW_SECONDS || '600' }}"; do
  case "$gate" in *"$want"*) ;; *) missing="$missing [gate step: $want]" ;; esac
done
step Review | grep -qxF "        if: env.HAS_KEY == 'true' && steps.prior.outputs.reviewed != 'true' && steps.fallback.outputs.needed != 'false'" \
  || missing="$missing [the Review step waits on the gate]"
# shellcheck disable=SC2016 # the workflow's literal text
step "Record the run for /bot-review" | grep -qxF "        if: \${{ !cancelled() && env.HAS_KEY == 'true' && steps.head.outputs.sha != '' && steps.prior.outputs.reviewed != 'true' && steps.fallback.outputs.needed != 'false' }}" \
  || missing="$missing [the run marker waits on the gate]"
order=$(grep -n -e '^      - name: Skip a head already reviewed$' -e '^      - name: Skip a review the hosted reviewer covered$' \
  -e '^      - name: Review$' "$WORKFLOW" | cut -d: -f2- | tr -d ' -' | tr '\n' ',')
[ "$order" = "name:Skipaheadalreadyreviewed,name:Skipareviewthehostedreviewercovered,name:Review," ] \
  || missing="$missing [step order: $order]"
# The wait is bounded three ways, each inside the next: the default window,
# the gate step's limit, and the job's limit less the Review step's.
gate_min=$(printf '%s\n' "$gate" | sed -n 's/^        timeout-minutes: \([0-9][0-9]*\)$/\1/p')
review_min=$(step Review | sed -n 's/^        timeout-minutes: \([0-9][0-9]*\)$/\1/p')
job_min=$(sed -n 's/^    timeout-minutes: \([0-9][0-9]*\)$/\1/p' "$WORKFLOW")
window=$(printf '%s\n' "$gate" | sed -n "s/.*vars.PR_AGENT_FALLBACK_WINDOW_SECONDS || '\([0-9][0-9]*\)'.*/\1/p")
if [ -z "$missing" ] && [ -n "$gate_min" ] && [ -n "$review_min" ] && [ -n "$job_min" ] && [ -n "$window" ] \
  && [ $((gate_min * 60)) -ge $((window + 120)) ] && [ $((gate_min + review_min)) -lt "$job_min" ]; then
  ok "the workflow gates the review and its run marker on the answer, inside its time limits"
else
  fail "the workflow's gate: missing$missing; gate ${gate_min:-?} min, review ${review_min:-?} min, job ${job_min:-?} min, window ${window:-?}s"
fi

if [ "$failures" -ne 0 ]; then
  echo "test-pr-agent-fallback: $failures failure(s)" >&2
  exit 1
fi
echo "test-pr-agent-fallback: all passed"
