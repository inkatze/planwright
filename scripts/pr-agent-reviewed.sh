#!/usr/bin/env bash
# pr-agent-reviewed.sh — the PR-Agent workflow's once-per-head check: say
# whether this workflow's own run marker already records a successful review
# of the head, so a second event on an unchanged head (the ready flip after a
# draft's review, a repeated request) pays for no second run. On the ready
# flip it also skips a head cubic already reviewed: PR-Agent is the backup to
# cubic, needed only when cubic refused or posted nothing for the head.
#
# Usage: pr-agent-reviewed.sh --pr <n> --head <sha> [--event <action>]
#   Needs gh signed in and GITHUB_REPOSITORY. Writes `reviewed=true` or
#   `reviewed=false` to $GITHUB_OUTPUT when set, else to stdout.
#   The marker is the newest `<!-- pr-agent-run: ... -->` comment that
#   github-actions[bot] posted (the workflow edits one in place); only its
#   head equal to --head with status success reads true. With --event
#   ready_for_review, a review of --head that scripts/cubic-review.jq counts
#   reads true too; any other event (a review request, the bot-review label)
#   reviews the head whatever cubic did. A failed read reads false, with a
#   warning: an unread marker or review list reviews rather than skips.
# Exit: 0 answered; 2 usage.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

die_usage() {
  printf 'pr-agent-reviewed: %s\n' "$1" >&2
  printf '%s\n' 'usage: pr-agent-reviewed.sh --pr <n> --head <sha> [--event <action>]' >&2
  exit 2
}

pr='' head='' event=''
while [ "$#" -gt 0 ]; do
  case $1 in
    --pr | --head | --event)
      [ "$#" -ge 2 ] || die_usage "$1 needs a value"
      case $1 in
        --pr) pr=$2 ;;
        --head) head=$2 ;;
        --event) event=$2 ;;
      esac
      shift 2
      ;;
    *) die_usage "unknown argument" ;;
  esac
done
[[ $pr =~ ^[1-9][0-9]{0,9}$ ]] || die_usage '--pr must be a pull request number'
[[ $head =~ ^[0-9a-f]{40}$ ]] || die_usage '--head must be a full commit'
[[ -z $event || $event =~ ^[a-z_]+$ ]] || die_usage '--event must be a pull_request action name'
[[ ${GITHUB_REPOSITORY:-} =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || die_usage 'GITHUB_REPOSITORY must be <owner>/<repo>'

answer() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf 'reviewed=%s\n' "$1" >>"$GITHUB_OUTPUT"
  else
    printf 'reviewed=%s\n' "$1"
  fi
}

# gh prints hints on stderr beside a good answer, so only stdout is parsed and
# stderr is kept for the warning.
errf=$(mktemp "${TMPDIR:-/tmp}/pr-agent-reviewed.XXXXXX") || errf=/dev/null
trap '[ "$errf" = /dev/null ] || rm -f "$errf"' EXIT

# stderr_text — the failed read's stderr as workflow-command text: one line,
# no control bytes, cut short, % escaped.
stderr_text() {
  local said
  said=$(tr '\n' ' ' <"$errf" | tr -d '\000-\037\177\200-\237' | sed 's/ *$//' | cut -c1-200)
  said=${said:-no error text}
  printf '%s' "${said//\%/%25}"
}

# The marker line is the one .github/workflows/pr-agent.yml writes.
# shellcheck disable=SC2016 # a jq program
if ! marks=$(gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$pr/comments?per_page=100" --jq '
  .[] | select(.user.login == "github-actions[bot]")
  | (.body // "") | split("\n")[0]
  | capture("^<!-- pr-agent-run: id=[0-9]+\\.[0-9]+ head=(?<head>[0-9a-f]*) status=(?<status>[a-z_]+) -->$")?
  | .head + " " + .status' 2>"$errf"); then
  printf '::warning title=PR-Agent run marker unread::The run markers of PR #%s could not be read, so this head is reviewed (stderr: %s).\n' "$pr" "$(stderr_text)"
  answer false
  exit 0
fi
last=$(printf '%s\n' "$marks" | grep -E '^[0-9a-f]* [a-z_]+$' | tail -n 1)
if [ "$last" = "$head success" ]; then
  printf '::notice title=PR-Agent already reviewed this head::Run marker on PR #%s records a successful review of %s, so no second run.\n' "$pr" "${head:0:12}"
  answer true
  exit 0
fi
if [ "$event" != ready_for_review ]; then
  answer false
  exit 0
fi

script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
if ! rule=$(cat -- "$script_dir/cubic-review.jq" 2>"$errf") \
  || ! commits=$(gh api --paginate "repos/$GITHUB_REPOSITORY/pulls/$pr/reviews?per_page=100" --jq "$rule cubic_reviewed_commits" 2>"$errf"); then
  printf '::warning title=cubic reviews unread::The reviews of PR #%s could not be read, so this head is reviewed (stderr: %s).\n' "$pr" "$(stderr_text)"
  answer false
  exit 0
fi
if printf '%s\n' "$commits" | grep -qx -- "$head"; then
  printf '::notice title=PR-Agent skipped: cubic reviewed this head::cubic reviewed %s on PR #%s, so the ready flip runs no PR-Agent review.\n' "${head:0:12}" "$pr"
  answer true
else
  answer false
fi
