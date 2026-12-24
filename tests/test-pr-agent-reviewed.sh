#!/bin/bash
# Tests for scripts/pr-agent-reviewed.sh, the PR-Agent workflow's once-per-head
# check: a head the workflow's own run marker already records as reviewed
# successfully is not reviewed again, so the flip after a draft's review fires
# no second paid run, and on the ready flip a head cubic already reviewed is
# not reviewed either. A stub gh answers from comments and reviews files;
# nothing here reaches a real host.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$here/../scripts/pr-agent-reviewed.sh"
failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }
command -v jq >/dev/null 2>&1 || {
  echo "FAIL: jq is required to run the script's jq program" >&2
  exit 1
}
[ -f "$SCRIPT" ] || {
  echo "FAIL: scripts/pr-agent-reviewed.sh is missing" >&2
  exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-pr-agent-reviewed.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
# The gh stub runs the --jq program over $GHS_COMMENTS, or $GHS_REVIEWS for
# the review list, as gh would over the API's answer; $GHS_FAIL, or
# $GHS_REVIEWS_FAIL for the review list alone, makes the read fail the way an
# API error does. $GHS_HINT goes to stderr first, as a gh notice does, with no
# newline after it, so a merged stream would join it to the answer.
cat >"$tmp/bin/gh" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$GHS_LOG"
printf '%s' "${GHS_HINT:-}" >&2
[ -z "${GHS_FAIL:-}" ] || { echo '{"message":"Bad credentials"}'; exit 1; }
src=$GHS_COMMENTS
case $* in
  *"/reviews"*)
    [ -z "${GHS_REVIEWS_FAIL:-}" ] || { echo '{"message":"Bad credentials"}'; exit 1; }
    src=${GHS_REVIEWS:-}
    ;;
esac
filter=''
while [ "$#" -gt 0 ]; do
  [ "$1" != --jq ] || filter=$2
  shift
done
jq -r "$filter" "$src"
STUB
chmod +x "$tmp/bin/gh"

H=1111111111111111111111111111111111111111
OTHER=2222222222222222222222222222222222222222
marker() { # marker <login> <head> <status>
  printf '{"user":{"login":"%s"},"body":"<!-- pr-agent-run: id=4475.1 head=%s status=%s -->\\nPR-Agent run 4475 reviewed: %s."}' "$1" "$2" "$3" "$3"
}
human() { printf '{"user":{"login":"alice"},"body":"looks fine"}'; }

run() { # run <comments json> [args...]; the review list is $REVIEWS, default none
  printf '%s\n' "$1" >"$tmp/comments.json"
  printf '%s\n' "${REVIEWS:-[]}" >"$tmp/reviews.json"
  shift
  : >"$tmp/out"
  : >"$tmp/log"
  OUT=$(env PATH="$tmp/bin:$PATH" GHS_COMMENTS="$tmp/comments.json" GHS_REVIEWS="$tmp/reviews.json" GHS_LOG="$tmp/log" \
    GITHUB_REPOSITORY=acme/widgets GITHUB_OUTPUT="$tmp/out" GHS_FAIL="${GHS_FAIL:-}" GHS_REVIEWS_FAIL="${GHS_REVIEWS_FAIL:-}" \
    GHS_HINT="${GHS_HINT:-}" \
    /bin/bash "$SCRIPT" "$@" 2>&1)
  CODE=$?
}
want() { # want <label> <reviewed value>
  if [ "$CODE" = 0 ] && [ "$(cat "$tmp/out")" = "reviewed=$2" ]; then
    ok "$1"
  else
    fail "$1 (exit $CODE, output '$(cat "$tmp/out")'): $OUT"
  fi
}

run "[]" --pr 42 --head "$H"
want "a pull request with no run marker is reviewed" false
run "[$(human)]" --pr 42 --head "$H"
want "a comment that is no marker counts for nothing" false
run "[$(marker 'github-actions[bot]' "$H" success)]" --pr 42 --head "$H"
want "a head the workflow already reviewed successfully is not reviewed again" true
case $OUT in *'::notice title=PR-Agent already reviewed this head::'*) ok "the skip is announced" ;; *) fail "the skip is not announced: $OUT" ;; esac
if grep -q 'repos/acme/widgets/issues/42/comments' "$tmp/log"; then ok "the pull request's own comments are read"; else fail "the comment read: $(cat "$tmp/log")"; fi
run "[$(marker 'github-actions[bot]' "$OTHER" success)]" --pr 42 --head "$H"
want "a marker for an older head leaves the new head to review" false
run "[$(marker 'github-actions[bot]' "$H" failure)]" --pr 42 --head "$H"
want "a failed run at the head is reviewed again" false
run "[$(marker 'github-actions[bot]' "$H" cancelled)]" --pr 42 --head "$H"
want "a cancelled run at the head is reviewed again" false
run "[$(marker alice "$H" success)]" --pr 42 --head "$H"
want "a marker a person wrote never stands in for the workflow's" false
run "[$(marker 'github-actions[bot]' "$H" success), $(marker 'github-actions[bot]' "$OTHER" success)]" --pr 42 --head "$H"
want "the newest of the workflow's markers decides" false
run "[$(marker 'github-actions[bot]' "$OTHER" success), $(marker 'github-actions[bot]' "$H" success)]" --pr 42 --head "$H"
want "and decides the other way round too" true
GHS_FAIL=1 run "[$(marker 'github-actions[bot]' "$H" success)]" --pr 42 --head "$H"
want "a failed read reviews the head rather than skip it" false
case $OUT in *'::warning'*) ok "the failed read is named" ;; *) fail "the failed read is silent: $OUT" ;; esac
case $OUT in *'(stderr: no error text)'*) ok "a failure with nothing on stderr says so" ;; *) fail "the silent failure reads: $OUT" ;; esac
HINT='A new release of gh is available'
GHS_HINT=$HINT run "[$(marker 'github-actions[bot]' "$H" success)]" --pr 42 --head "$H"
want "a hint gh prints on stderr leaves the run marker readable" true
GHS_HINT=$(printf 'HTTP 401: 100%% bad\n::error::forged') GHS_FAIL=1 run "[]" --pr 42 --head "$H"
want "a failed read with text on stderr reviews the head" false
case $OUT in
  *'so this head is reviewed (stderr: HTTP 401: 100%25 bad ::error::forged).'*) ok "the warning carries gh's stderr, kept to its own line" ;;
  *) fail "the warning lacks gh's stderr: $OUT" ;;
esac
GHS_HINT=$(printf 'bad\033[2J\2332J\302\2332Jend') GHS_FAIL=1 run "[]" --pr 42 --head "$H"
want "a failed read with control bytes on stderr reviews the head" false
if [ "$(printf '%s' "$OUT" | LC_ALL=C tr -cd '\000-\010\013-\037\177\200-\237' | wc -c)" -eq 0 ]; then
  case $OUT in *'(stderr: bad'*'end)'*) ok "the warning carries no control byte, C1 included" ;; *) fail "the control-byte warning reads: $OUT" ;; esac
else
  fail "the warning carries a control byte from gh's stderr"
fi

run "[$(marker 'github-actions[bot]' 111111111111 success)]" --pr 42 --head "$H"
want "a marker naming a prefix of the head is not the head" false
run "[$(marker 'github-actions[bot]' '' success)]" --pr 42 --head "$H"
want "a marker naming no commit is not the head" false
run "[{\"user\":{\"login\":\"github-actions[bot]\"},\"body\":\"see below\\n<!-- pr-agent-run: id=1.1 head=$H status=success -->\"}]" --pr 42 --head "$H"
want "a marker that is not the comment's first line is no marker" false
run "[{\"user\":{\"login\":\"github-actions[bot]\"},\"body\":null}, $(marker 'github-actions[bot]' "$H" success)]" --pr 42 --head "$H"
want "a comment with no body is passed over" true
# Pages arrive as separate arrays, which gh --paginate --jq answers one by one.
printf '%s\n%s\n' "[$(marker 'github-actions[bot]' "$OTHER" success)]" "[$(marker 'github-actions[bot]' "$H" success)]" >"$tmp/pages.json"
OUT=$(env PATH="$tmp/bin:$PATH" GHS_COMMENTS="$tmp/pages.json" GHS_LOG="$tmp/log" GITHUB_REPOSITORY=acme/widgets \
  GITHUB_OUTPUT="$tmp/out2" /bin/bash "$SCRIPT" --pr 42 --head "$H" 2>&1)
if [ "$(cat "$tmp/out2")" = "reviewed=true" ]; then ok "the newest marker on the last page decides"; else fail "a paged answer reads '$(cat "$tmp/out2")': $OUT"; fi
printf '[%s]\n' "$(marker 'github-actions[bot]' "$H" success)" >"$tmp/comments.json"
OUT=$(env -u GITHUB_OUTPUT PATH="$tmp/bin:$PATH" GHS_COMMENTS="$tmp/comments.json" GHS_LOG="$tmp/log" \
  GITHUB_REPOSITORY=acme/widgets /bin/bash "$SCRIPT" --pr 42 --head "$H" 2>&1)
case $OUT in *"reviewed=true"*) ok "with no GITHUB_OUTPUT the answer goes to stdout" ;; *) fail "no stdout answer: $OUT" ;; esac

# On the ready flip, a head cubic already reviewed is not reviewed again
# (PR-Agent stands in for cubic only when cubic refused for quota or limit,
# or posted nothing). The review request and the bot-review label stay
# as they were: they review the head whatever cubic did.
SUMMARY_START='<!-- cubic:review-summary:start -->'
SUMMARY_END='<!-- cubic:review-summary:end -->'
cubic_review() { # cubic_review <login> <commit> <summary> [footer]
  jq -cn --arg l "$1" --arg c "$2" --arg b "$SUMMARY_START
$3
$SUMMARY_END

<sub>${4:-View guided diff}</sub>" '{user: {login: $l}, commit_id: $c, body: $b}'
}
CUBIC='cubic-dev-ai[bot]'
FOUND='**0 issues found across 2 files (changes from recent commits).**'
REFUSAL="{\"user\":{\"login\":\"$CUBIC\"},\"body\":\"> @cubic-dev-ai review this PR\\n\\n@inkatze cubic can't start this review because your workspace has reached its free monthly review limit. Upgrade now to resume reviews.\"}"
want_notice() { # want_notice <label> <title>
  case $OUT in *"::notice title=$2::"*) ok "$1" ;; *) fail "$1: no '$2' notice: $OUT" ;; esac
}

REVIEWS="[$(cubic_review "$CUBIC" "$H" "$FOUND")]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "the ready flip skips a head cubic already reviewed" true
want_notice "and says why in one line" "PR-Agent skipped: cubic reviewed this head"
if grep -q 'repos/acme/widgets/pulls/42/reviews' "$tmp/log"; then ok "the pull request's own reviews are read"; else fail "the review read: $(cat "$tmp/log")"; fi
REVIEWS="[$(cubic_review "$CUBIC" "$OTHER" "$FOUND")]" run "[$REFUSAL]" --pr 42 --head "$H" --event ready_for_review
want "cubic's quota refusal for the head leaves the flip to review it" false
REVIEWS="[$(cubic_review "$CUBIC" "$H" '**cubic stopped: this workspace reached its monthly review limit.**')]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "a review at the head whose summary is a limit refusal reviews nothing" false
for refusal in 'Out of quota for this month.' 'Upgrade your plan to resume reviews.' "cubic can't start this review." 'cubic cannot start this review.'; do
  REVIEWS="[$(cubic_review "$CUBIC" "$H" "$refusal")]" run "[]" --pr 42 --head "$H" --event ready_for_review
  want "nor one whose summary reads '$refusal'" false
done
for benign in '**1 issue found across 2 files.** The new rate limit on uploads has no test.' '**0 issues found.** Upgrades the parser and sets a per-user quota.'; do
  REVIEWS="[$(cubic_review "$CUBIC" "$H" "$benign")]" run "[]" --pr 42 --head "$H" --event ready_for_review
  want "a real review whose summary reads '$benign' still counts" true
done
REVIEWS="[$(cubic_review "$CUBIC" "$H" "$FOUND" 'You are at about 91% of the monthly reviewed-line limit, so conserve quota.')]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "a quota warning in the footer of a real review still counts it" true
run "[]" --pr 42 --head "$H" --event ready_for_review
want "nothing from cubic leaves the flip to review the head" false
REVIEWS="[$(cubic_review "$CUBIC" "$OTHER" "$FOUND")]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "a cubic review of an older head only leaves the new head to review" false
REVIEWS="[$(cubic_review "$CUBIC" "$OTHER" "$FOUND"), $(cubic_review "$CUBIC" "$H" "$FOUND")]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "a cubic review of the head among older ones counts" true
REVIEWS="[$(cubic_review "$CUBIC" "$OTHER" "$FOUND")]" run "[$(marker 'github-actions[bot]' "$H" success)]" --pr 42 --head "$H" --event ready_for_review
want "a head PR-Agent already reviewed is still skipped on the flip" true
want_notice "under its own notice" "PR-Agent already reviewed this head"
if grep -q '/reviews' "$tmp/log"; then fail "a marker at the head still read the review list"; else ok "and the marker answers before any review read"; fi
REVIEWS="[$(cubic_review alice "$H" "$FOUND")]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "a review in cubic's shape by a person never stands in for cubic" false
REVIEWS="[$(cubic_review 'copilot-pull-request-reviewer[bot]' "$H" "$FOUND")]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "nor one by another bot" false
REVIEWS="[{\"user\":{\"login\":\"$CUBIC\"},\"commit_id\":\"$H\",\"body\":\"\"}]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "a cubic review at the head with no review summary reviews nothing" false
REVIEWS="[{\"user\":{\"login\":\"$CUBIC\"},\"commit_id\":\"$H\",\"body\":null}]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "nor one with no body" false
REVIEWS="[$(cubic_review "$CUBIC" "$H" ' ')]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "nor one whose summary markers hold nothing" false
REVIEWS="[$(cubic_review "$CUBIC" "${H:0:12}" "$FOUND")]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "a cubic review naming a prefix of the head is not the head" false
# Pages arrive as separate arrays, which gh --paginate --jq answers one by one.
printf '%s\n%s\n' "[$(cubic_review "$CUBIC" "$H" "$FOUND")]" "[$(cubic_review "$CUBIC" "$OTHER" "$FOUND")]" >"$tmp/review-pages.json"
printf '[]\n' >"$tmp/comments.json"
OUT=$(env PATH="$tmp/bin:$PATH" GHS_COMMENTS="$tmp/comments.json" GHS_REVIEWS="$tmp/review-pages.json" GHS_LOG="$tmp/log" \
  GITHUB_REPOSITORY=acme/widgets GITHUB_OUTPUT="$tmp/out3" /bin/bash "$SCRIPT" --pr 42 --head "$H" --event ready_for_review 2>&1)
if [ "$(cat "$tmp/out3")" = "reviewed=true" ]; then ok "a cubic review of the head on any page counts"; else fail "a paged review list reads '$(cat "$tmp/out3")': $OUT"; fi
GHS_HINT=$HINT REVIEWS="[$(cubic_review "$CUBIC" "$H" "$FOUND")]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "a hint gh prints on stderr leaves cubic's review readable" true
for ev in review_requested labeled; do
  REVIEWS="[$(cubic_review "$CUBIC" "$H" "$FOUND")]" run "[]" --pr 42 --head "$H" --event "$ev"
  want "a $ev event reviews a head cubic reviewed, as before" false
  if grep -q '/reviews' "$tmp/log"; then fail "a $ev event read the review list"; else ok "and a $ev event never reads the review list"; fi
done
REVIEWS="[$(cubic_review "$CUBIC" "$H" "$FOUND")]" run "[]" --pr 42 --head "$H"
want "with no event named the check is the once-per-head one alone" false
GHS_HINT=$HINT GHS_REVIEWS_FAIL=1 REVIEWS="[$(cubic_review "$CUBIC" "$H" "$FOUND")]" run "[]" --pr 42 --head "$H" --event ready_for_review
want "a failed review read reviews the head rather than skip it" false
case $OUT in *'::warning title=cubic reviews unread::'*"(stderr: $HINT)"*) ok "the failed review read is named, with gh's stderr" ;; *) fail "the failed review read is silent: $OUT" ;; esac
run "[]" --pr 42 --head "$H" --event 'ready for review'
if [ "$CODE" = 2 ]; then ok "an event that is no action name is a usage error"; else fail "a bad --event exits $CODE"; fi

# The marker line the workflow writes is the one this check reads.
WORKFLOW="$here/../.github/workflows/pr-agent.yml"
# shellcheck disable=SC2016 # the workflow's literal text
line=$(sed -n 's/^ *marker="\(<!-- pr-agent-run: id=\$GITHUB_RUN_ID\.\$GITHUB_RUN_ATTEMPT head=\$HEAD_SHA status=\$STATUS -->\)"$/\1/p' "$WORKFLOW")
# shellcheck disable=SC2016 # the workflow's variable names, matched literally
if [ -n "$line" ]; then
  written=${line//'$GITHUB_RUN_ID'/77}
  written=${written//'$GITHUB_RUN_ATTEMPT'/1}
  written=${written//'$HEAD_SHA'/$H}
  written=${written//'$STATUS'/success}
  run "[{\"user\":{\"login\":\"github-actions[bot]\"},\"body\":\"$written\\nPR-Agent run 77 reviewed it.\"}]" --pr 42 --head "$H"
  want "the marker the workflow writes reads as reviewed" true
else
  fail "the workflow's run marker line was not found in the shape this check reads"
fi

run "[]" --pr 42 --head abc
if [ "$CODE" = 2 ]; then ok "a head that is no full commit is a usage error"; else fail "a short head exits $CODE"; fi
run "[]" --pr x --head "$H"
if [ "$CODE" = 2 ]; then ok "a pull request that is no number is a usage error"; else fail "a bad --pr exits $CODE"; fi
run "[]" --pr 42
if [ "$CODE" = 2 ]; then ok "a missing --head is a usage error"; else fail "a missing --head exits $CODE"; fi
run "[]" --pr 42 --head "$H" --extra
if [ "$CODE" = 2 ]; then ok "an unknown argument is a usage error"; else fail "an unknown argument exits $CODE"; fi
OUT=$(env PATH="$tmp/bin:$PATH" GHS_COMMENTS="$tmp/comments.json" GHS_LOG="$tmp/log" GITHUB_REPOSITORY='a b/c' \
  /bin/bash "$SCRIPT" --pr 42 --head "$H" 2>&1)
CODE=$?
if [ "$CODE" = 2 ]; then ok "a malformed GITHUB_REPOSITORY is a usage error"; else fail "a malformed GITHUB_REPOSITORY exits $CODE"; fi

if [ "$failures" -ne 0 ]; then
  echo "test-pr-agent-reviewed: $failures failure(s)" >&2
  exit 1
fi
echo "test-pr-agent-reviewed: all passed"
