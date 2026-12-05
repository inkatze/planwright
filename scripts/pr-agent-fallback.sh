#!/usr/bin/env bash
# pr-agent-fallback.sh — the PR-Agent workflow's fallback gate: PR-Agent stands
# in for the hosted reviewer, so say whether this pull request needs its
# review. It does only when the hosted reviewer refused for quota or posted no
# review within its window.
#
# Usage: pr-agent-fallback.sh --pr <n> [--reviewer <login>]
#          [--window-seconds <n>] [--poll-seconds <n>] [--refusal <ERE>]
#   Needs gh signed in and GITHUB_REPOSITORY. Writes `needed=true` or
#   `needed=false` to $GITHUB_OUTPUT when set, else to stdout.
#   --reviewer  the hosted reviewer's login.
#   --refusal   what its quota refusal reads like: an extended regular
#               expression, matched without case against its newest comment
#               on the pull request, never against a review's body.
#   --window-seconds, --poll-seconds
#               how long the hosted reviewer has to post, and how often to
#               look. The window runs from the newest comment that asks for
#               the review (one naming the reviewer after an `@`), or from
#               this run's start when that is earlier or nobody asked.
#   A read that fails, or a --refusal that is no expression, answers needed
#   with a warning: an unread pull request is reviewed rather than skipped.
# Exit: 0 answered; 2 usage.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

die_usage() {
  printf 'pr-agent-fallback: %s\n' "$1" >&2
  printf '%s\n' 'usage: pr-agent-fallback.sh --pr <n> [--reviewer <login>] [--window-seconds <n>] [--poll-seconds <n>] [--refusal <ERE>]' >&2
  exit 2
}

pr='' reviewer='cubic-dev-ai[bot]' window=600 poll=30
# cubic's own words, read from its refusals on this repository's pull requests.
refusal='can.{1,3}t start this review|reached its [a-z ]*limit'
while [ "$#" -gt 0 ]; do
  case $1 in
    --pr | --reviewer | --window-seconds | --poll-seconds | --refusal)
      [ "$#" -ge 2 ] || die_usage "$1 needs a value"
      case $1 in
        --pr) pr=$2 ;;
        --reviewer) reviewer=$2 ;;
        --window-seconds) window=$2 ;;
        --poll-seconds) poll=$2 ;;
        --refusal) refusal=$2 ;;
      esac
      shift 2
      ;;
    *) die_usage "unknown argument" ;;
  esac
done
[[ $pr =~ ^[1-9][0-9]{0,9}$ ]] || die_usage '--pr must be a pull request number'
# The login is spliced into the jq programs below, so its shape is pinned.
[[ $reviewer =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,37}[A-Za-z0-9])?(\[bot\])?$ ]] || die_usage '--reviewer must be a login'
[[ $window =~ ^(0|[1-9][0-9]{0,5})$ ]] || die_usage '--window-seconds must be a number of seconds'
[[ $poll =~ ^[1-9][0-9]{0,3}$ ]] || die_usage '--poll-seconds must be a number of seconds above zero'
[ -n "$refusal" ] || die_usage '--refusal must not be empty'
[[ ${GITHUB_REPOSITORY:-} =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die_usage 'GITHUB_REPOSITORY must be <owner>/<repo>'

answer() { # answer <true|false> <notice|warning> <title> <text>
  printf '::%s title=%s::%s\n' "$2" "$3" "$4"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf 'needed=%s\n' "$1" >>"$GITHUB_OUTPUT"
  else
    printf 'needed=%s\n' "$1"
  fi
  exit 0
}
unread() { answer true warning 'PR-Agent gate unread' "$1, so PR-Agent reviews PR #$pr."; }

# grep exits 0 or 1 on a pattern it can read.
printf '\n' | grep -Eiq -e "$refusal" 2>&1
[ "$?" -le 1 ] || unread 'The refusal pattern is not an extended regular expression'

mention=$(printf '%s' "@${reviewer%\[bot\]}" | tr '[:upper:]' '[:lower:]')
# gh --jq takes no variables. Times leave as epoch seconds, so the shell
# compares numbers; a time that does not parse drops its row.
reviews_jq='.[] | select((.user.login // "") == "'"$reviewer"'")
  | (.submitted_at // "") | try fromdateiso8601 catch empty'
# shellcheck disable=SC2016 # a jq program
comments_jq='.[] | (.user.login // "") as $who
  | ((.created_at // "") | try fromdateiso8601 catch empty) as $at
  | ((.body // "") | gsub("[\t\r\n]+"; " ")) as $body
  | if $who == "'"$reviewer"'" then "reply\t\($at)\t\($body[0:4000])"
    elif ($body | ascii_downcase | contains("'"$mention"'")) then "ask\t\($at)"
    else empty end'

start=$(date +%s)
while :; do
  reviews=$(gh api --paginate "repos/$GITHUB_REPOSITORY/pulls/$pr/reviews?per_page=100" --jq "$reviews_jq" 2>&1) \
    || unread "The reviews of PR #$pr could not be read"
  comments=$(gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$pr/comments?per_page=100" --jq "$comments_jq" 2>&1) \
    || unread "The comments of PR #$pr could not be read"

  reviewed=0 asked=0 replied=0 reply=''
  while IFS= read -r at; do
    [[ $at =~ ^[0-9]+$ ]] || continue
    [ "$at" -le "$reviewed" ] || reviewed=$at
  done <<EOF
$reviews
EOF
  while IFS=$'\t' read -r kind at body; do
    [[ $at =~ ^[0-9]+$ ]] || continue
    case $kind in
      ask) [ "$at" -le "$asked" ] || asked=$at ;;
      reply) [ "$at" -lt "$replied" ] || {
        replied=$at
        reply=$body
      } ;;
    esac
  done <<EOF
$comments
EOF

  # Its newest comment decides a refusal, so one it has since answered past
  # (a later acknowledgement) is none; a review's body is never read.
  if [ "$replied" -gt "$reviewed" ] && printf '%s\n' "$reply" | grep -Eiq -e "$refusal"; then
    answer true notice 'PR-Agent needed' "$reviewer refused the review of PR #$pr for quota, so PR-Agent reviews it."
  fi
  # A review counts at whatever head it was made. A request newer than it
  # waits for the reply, which the test above reads when it is a refusal.
  if [ "$reviewed" -gt 0 ] && { [ "$asked" -le "$reviewed" ] || [ "$replied" -ge "$asked" ]; }; then
    answer false notice 'PR-Agent not needed' "$reviewer reviewed PR #$pr, so PR-Agent, its stand-in, runs no second review."
  fi

  from=$start
  [ "$asked" -eq 0 ] || [ "$asked" -ge "$start" ] || from=$asked
  left=$((from + window - $(date +%s)))
  if [ "$left" -le 0 ]; then
    [ "$reviewed" -eq 0 ] || answer false notice 'PR-Agent not needed' \
      "$reviewer reviewed PR #$pr and left a newer request unanswered for ${window}s, so the earlier review stands and PR-Agent runs none."
    answer true notice 'PR-Agent needed' "$reviewer posted no review of PR #$pr within ${window}s, so PR-Agent reviews it."
  fi
  [ "$left" -ge "$poll" ] || poll=$left
  sleep "$poll"
done
