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
#   --reviewer  the hosted reviewer's login; default cubic-dev-ai[bot].
#   --refusal   what its quota refusal reads like: an extended regular
#               expression, matched without case against its own words in
#               its newest comment on the pull request (a quoted line and a
#               review's body are never read); the default is set below.
#   --window-seconds, --poll-seconds
#               how long the hosted reviewer has to post (default 600) and
#               how often to look (default 30). The window runs from the
#               newest comment naming the reviewer after an `@` when that
#               comment predates this run, else from this run's start.
#   A read or a wait that fails, or a --refusal that is no usable expression,
#   answers needed with a warning: a pull request left unread is reviewed.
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
# `.{1,3}` spans a straight or a typographic apostrophe, read as bytes.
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
[[ $reviewer =~ ^[A-Za-z0-9]([A-Za-z0-9_-]{0,37}[A-Za-z0-9])?(\[bot\])?$ ]] || die_usage '--reviewer must be a login'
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

# A pattern that matches an empty line would call every comment a refusal.
printf '\n' | grep -Eiq -e "$refusal" 2>/dev/null
case $? in
  1) ;;
  0) unread 'The refusal pattern matches an empty comment' ;;
  *) unread 'The refusal pattern is not an extended regular expression' ;;
esac

login=$(printf '%s' "$reviewer" | tr '[:upper:]' '[:lower:]')
mention="@${login%\[bot\]}"
# gh --jq takes no variables. Times leave as epoch seconds, so the shell
# compares numbers; a time that does not parse drops its row. A reply leaves
# without its quoted lines: the reviewer quotes the request it answers, and
# those words are the asker's, not its own.
reviews_jq='.[] | select((.user.login // "" | ascii_downcase) == "'"$login"'")
  | (.submitted_at // "") | try fromdateiso8601 catch empty'
# shellcheck disable=SC2016 # a jq program
comments_jq='.[] | (.user.login // "" | ascii_downcase) as $who
  | ((.created_at // "") | try fromdateiso8601 catch empty) as $at
  | (.body // "") as $body
  | if $who == "'"$login"'" then
      "reply\t\($at)\t" + ([$body | split("\n")[] | select(test("^[ \t]*>") | not)]
        | join(" ") | gsub("[ \t\r]+"; " ") | .[0:4000])
    elif ($body | test("'"$mention"'($|[^A-Za-z0-9_-])"; "i")) then "ask\t\($at)"
    else empty end'

start=$(date +%s)
while :; do
  reviews=$(gh api --paginate "repos/$GITHUB_REPOSITORY/pulls/$pr/reviews?per_page=100" --jq "$reviews_jq" 2>&1) \
    || unread "The reviews of PR #$pr could not be read"
  comments=$(gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$pr/comments?per_page=100" --jq "$comments_jq" 2>&1) \
    || unread "The comments of PR #$pr could not be read"

  # Of rows at the same second the later one stands, so `reply` is the
  # newest comment as the host orders them.
  reviewed_at=0 asked_at=0 replied_at=0 reply=''
  while IFS= read -r at; do
    [[ $at =~ ^[0-9]+$ ]] || continue
    [ "$at" -lt "$reviewed_at" ] || reviewed_at=$at
  done <<EOF
$reviews
EOF
  while IFS=$'\t' read -r kind at body; do
    [[ $at =~ ^[0-9]+$ ]] || continue
    case $kind in
      ask) [ "$at" -lt "$asked_at" ] || asked_at=$at ;;
      reply)
        [ "$at" -lt "$replied_at" ] || {
          replied_at=$at
          reply=$body
        }
        ;;
    esac
  done <<EOF
$comments
EOF

  # Its newest comment decides a refusal, so one it has since answered past
  # (a later acknowledgement) is none.
  refused=0
  if [ "$replied_at" -gt "$reviewed_at" ] && printf '%s\n' "$reply" | grep -Eiq -e "$refusal"; then
    refused=1
  fi
  # A request newer than its newest comment is still unanswered: the answer
  # may be a refusal or a start, so neither verdict below is given yet.
  answered=1
  [ "$replied_at" -ge "$asked_at" ] || answered=0

  if [ "$refused" = 1 ] && [ "$answered" = 1 ]; then
    answer true notice 'PR-Agent needed' "$reviewer refused the review of PR #$pr for quota, so PR-Agent reviews it."
  fi
  # A review counts at whatever head it was made.
  if [ "$refused" = 0 ] && [ "$reviewed_at" -gt 0 ] && { [ "$asked_at" -le "$reviewed_at" ] || [ "$answered" = 1 ]; }; then
    answer false notice 'PR-Agent not needed' "$reviewer reviewed PR #$pr, so PR-Agent, its stand-in, runs no second review."
  fi

  from=$start
  [ "$asked_at" -eq 0 ] || [ "$asked_at" -ge "$start" ] || from=$asked_at
  left=$((from + window - $(date +%s)))
  if [ "$left" -le 0 ]; then
    [ "$refused" = 0 ] || answer true notice 'PR-Agent needed' \
      "$reviewer last refused the review of PR #$pr for quota and left a newer request unanswered for ${window}s, so PR-Agent reviews it."
    [ "$reviewed_at" -eq 0 ] || answer false notice 'PR-Agent not needed' \
      "$reviewer reviewed PR #$pr and left a newer request unanswered for ${window}s, so the earlier review stands and PR-Agent runs none."
    answer true notice 'PR-Agent needed' "$reviewer posted no review of PR #$pr within ${window}s, so PR-Agent reviews it."
  fi
  nap=$poll
  [ "$left" -ge "$poll" ] || nap=$left
  # A wait that cannot sleep would re-read the host in a tight loop.
  sleep "$nap" || unread 'The wait for the hosted reviewer could not sleep'
done
