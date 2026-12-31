#!/bin/bash
# bot-review.sh: the one source of the bot-review evidence that
# scripts/mc-readiness.sh and scripts/ready-flip.sh judge a head by: what the
# forge holds, whether it is a finished review of the head, and what starts
# one when it is not. `bot-review.sh --help` prints the contract.
set -u
set -f
LC_ALL=C
export LC_ALL
unset CDPATH

help_text() {
  cat <<'HELP'
bot-review.sh: whether a bot reviewed a pull request's head, for the two
ready checks (scripts/mc-readiness.sh, scripts/ready-flip.sh). The second reads
with --only cubic, so a run started by a comment counts for the first alone.

Usage:
  bot-review.sh read --repo <owner/name> --pr <n> --head <sha>
                     [--read-seconds <n>] [--only cubic]
      print the evidence rows the forge holds beside the check rollup. Each
      read ends after --read-seconds (default 0, no bound); one that fails
      prints botunread in place of its rows, never part of them, except an
      attempt's, which prints no row. --repo also takes gh's own
      {owner}/{repo}, the checkout's repository. --only cubic reads cubic's
      reviews alone, and no comment or run.
        botmark<TAB><login><TAB><run>.<attempt><TAB><head><TAB><status><TAB><time><TAB><author>
            one per run marker comment (`<!-- pr-agent-run: ... -->`, the
            line .github/workflows/pr-agent.yml writes; change them together)
        botattempt<TAB><run>.<attempt><TAB><workflow><TAB><started><TAB><conclusion><TAB><event>
            the attempt behind a marker github-actions[bot] wrote for the
            head: when its job began to run, how the whole attempt ended, and
            the event that started the run
        botreview<TAB><login><TAB><time>
            one per comment in the shape of a PR-Agent review that holds text
            A comment's <login> is its author, or its last editor when it is
            a comment of github-actions[bot] that was edited; its <time> is
            when it was last written.
        cubicreview<TAB><commit>
            one per review of cubic's that scripts/cubic-review.jq counts
        botunread<TAB>comments|reviews
  bot-review.sh judge --evidence <file>
      judge those rows with the head's own, `head<TAB><sha>`,
      `optout<TAB>pr-agent`, `require<TAB>pr-agent[<TAB><starts>]` and
      `check<TAB><name><TAB><state>[<TAB>status|renamed]`
      (scripts/check-runs.jq, bot_review_rows). The first line is one of
        reviewed<TAB>check|marker|cubic   exit 0
        unsettled<TAB><name> is <state>   exit 4: a PR-Agent check of the head
                                          has not finished, or failed
        unreviewed<TAB><why>              exit 4: <why> names each piece of
                                          evidence refused, empty for none;
                                          markers the workflow did not write
                                          are counted past the first 20
      and, unless reviewed, `advice<TAB><step>`: what starts the review here.
  bot-review.sh starts
      read the text of the head's PR-Agent workflows on stdin and print what
      starts a review on a draft: label (the bot-review label), request (a
      review request), or - when neither is named.

A HEAD IS REVIEWED by any one of
  - a check run named PR-Agent on it that finished SUCCESS or NEUTRAL, or
    SKIPPED with the opt-out row. The check decides alone, whatever the
    comments say. A commit status of that name is no run, and neither is a
    check whose name reads so only once its control characters are cleaned;
  - a run a comment started (event issue_comment), whose check sits on another
    commit, on a head with no PR-Agent check of its own unless the opt-out
    row is there: the latest marker github-actions[bot] wrote for the attempt
    names the full head with status success, the attempt is a PR-Agent one
    that finished SUCCESS or NEUTRAL, and github-actions[bot] wrote a PR-Agent
    review comment holding text between the start of the attempt's job and the marker;
  - cubic's review of the full head.

Exit: 0 done, or reviewed; 1 the evidence file cannot be read; 2 usage or a
broken install; 4 not reviewed.
HELP
}

usage() {
  printf '%s\n' 'usage: bot-review.sh read --repo <owner/name> --pr <n> --head <sha> [--read-seconds <n>] [--only cubic] | judge --evidence <file> | starts; bot-review.sh --help for each verb' >&2
  exit 2
}

readonly WORKFLOW_BOT='github-actions[bot]'
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2

# GraphQL gives a comment's last editor beside its author, and the judge goes
# by both. Anyone can write a marker's line, so its ids are held to the length
# of a real one: the judge's answer names them, and has to stay short.
# shellcheck disable=SC2016 # a GraphQL query
COMMENT_QUERY='
  query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
    repository(owner: $owner, name: $name) { pullRequest(number: $number) {
      comments(first: 100, after: $endCursor) { pageInfo { hasNextPage endCursor }
        nodes { author { __typename login } editor { __typename login } createdAt lastEditedAt body } } } } }'
# shellcheck disable=SC2016 # a jq program
COMMENT_ROWS='
  def clean: (. // "") | tostring | gsub("[\t\r\n]"; " ");
  def login: (.login // "-") + (if .__typename == "Bot" and .login != null then "[bot]" else "" end);
  .data.repository.pullRequest.comments.nodes[]
  | (.author | login | clean) as $author
  | (if .lastEditedAt != null and $author == $bot then (.editor | login | clean) else $author end) as $who
  | ((.lastEditedAt // .createdAt // "") | clean) as $at | ((.body // "") | tostring) as $body
  | (($body | split("\n")[0]
      | capture("^<!-- pr-agent-run: id=(?<id>[0-9]{1,20}\\.[0-9]{1,6}) head=(?<head>[0-9a-f]*) status=(?<status>[a-z_]+) -->$")?) as $m
      | "botmark\t" + $who + "\t" + $m.id + "\t" + $m.head + "\t" + $m.status + "\t" + $at + "\t" + $author),
    (if ($body | contains("<!-- pr-agent:review:")) and ($body | gsub("<!--[^>]*-->"; "") | test("[^\\s]"))
     then "botreview\t" + $who + "\t" + $at else empty end)'
# The start is the job's: a run held behind another is triggered long before its
# job starts, and the other posts its review in between. The end is the
# attempt's own, as one job can finish green beside another that did not.
ATTEMPT_START='
  ((.jobs | map(select((.name // "") | test("^PR-Agent( |$)"))) + .)[0] // error("no job"))
  | (.started_at // "") | tostring | gsub("[\t\r\n]"; " ")'
# shellcheck disable=SC2016 # a jq program
ATTEMPT_ROW='
  def clean: tostring | gsub("[\t\r\n]"; " ");
  ((.name // "-") | clean) + "\t" + $started + "\t"
  + (if (.conclusion // "") != "" then .conclusion else (.status // "pending") end | ascii_upcase | clean) + "\t"
  + ((.event // "-") | clean)'

read_evidence() {
  local rule rows at run start row field=-f
  # Only gh's own placeholders need its typed flag, which would turn an
  # all-digit name into a number.
  [ "$repo" != '{owner}/{repo}' ] || field=-F
  rule=$(cat -- "$script_dir/cubic-review.jq") || {
    printf '%s\n' 'bot-review: cubic-review.jq is missing or unreadable (broken install)' >&2
    exit 2
  }
  if [ "$only" = cubic ]; then
    :
  elif rows=$(forge graphql --paginate "$field" owner="${repo%%/*}" "$field" name="${repo#*/}" -F number="$pr" \
    -f query="$COMMENT_QUERY" --jq "\"$WORKFLOW_BOT\" as \$bot | $COMMENT_ROWS"); then
    [ -z "$rows" ] || printf '%s\n' "$rows"
    while IFS= read -r at; do
      [ -n "$at" ] || continue
      run="repos/$repo/actions/runs/${at%.*}/attempts/${at#*.}"
      start=$(forge "$run/jobs?per_page=100" --jq "$ATTEMPT_START") || continue
      # Spliced into the program as text, so it takes a time's characters only.
      case $start in *[!0-9TZ:.+-]*) continue ;; esac
      row=$(forge "$run" --jq "\"$start\" as \$started | $ATTEMPT_ROW") && [ -n "$row" ] \
        && printf 'botattempt\t%s\t%s\n' "$at" "$row"
    done <<EOF
$(printf '%s\n' "$rows" | awk -F '\t' -v h="$head" -v bot="$WORKFLOW_BOT" '$1 == "botmark" && $2 == bot && $4 "" == h "" && !seen[$3]++ { print $3 }')
EOF
  else
    printf 'botunread\tcomments\n'
  fi
  if rows=$(forge --paginate "repos/$repo/pulls/$pr/reviews?per_page=100" --jq "$rule cubic_reviewed_commits | \"cubicreview\\t\" + ."); then
    [ -z "$rows" ] || printf '%s\n' "$rows"
  else
    printf 'botunread\treviews\n'
  fi
}

forge() { /bin/sh "$script_dir/bounded-run.sh" -k 2 "$secs" gh api "$@" 2>/dev/null </dev/null; }

judge() {
  awk -F '\t' -v bot="$WORKFLOW_BOT" '
function done(s) { return s == "SUCCESS" || s == "NEUTRAL" }
function pr_agent(n) { return n ~ /^PR-Agent( |$)/ }
function because(r) { why = why (why == "" ? "" : "; ") r }
# posted(from, to): whether the workflow posted a review in that span.
function posted(from, to,    i) {
  for (i = 1; i <= nrev; i++) if (rev[i] "" >= from "" && rev[i] "" <= to "") return 1
  return 0
}
# run_of_head(): 1 when a marker proves a finished run reviewed the head. Only
# the latest marker of each author and attempt counts, whoever edited it, so an
# edited one never leaves an older one to speak. Each refused one is named, so a
# refusal says what was seen, but of those the workflow did not write, which
# anyone can add to, only the first 20: the answer has to stay short.
function run_of_head(    i, n, k, m, a, at, latest, order, r, others) {
  for (i = 1; i <= nmark; i++) {
    split(mark[i], m, "\t")
    k = m[6] "\t" m[2]
    if (!(k in at)) order[++n] = k
    if (!(k in at) || m[5] >= at[k]) { at[k] = m[5]; latest[k] = mark[i] }
  }
  for (i = 1; i <= n; i++) {
    split(latest[order[i]], m, "\t")
    # Joined to "", so awk compares two all-digit ids as text, not as numbers.
    if (m[1] != bot) r = "marker " m[2] " was last written by " m[1] ", not the PR-Agent workflow"
    else if (m[3] "" != head "") r = "marker " m[2] " names " (m[3] == "" ? "no commit" : substr(m[3], 1, 12)) ", not the head"
    else if (m[4] != "success") r = "marker " m[2] " reports " m[4]
    else if (!(m[2] in attempt)) r = "attempt " m[2] " was not read"
    else {
      split(attempt[m[2]], a, "\t")
      if (!pr_agent(a[1])) r = "attempt " m[2] " belongs to " a[1] ", not PR-Agent"
      else if (a[4] != "issue_comment") r = "attempt " m[2] " was started by " (a[4] == "" ? "no event read" : a[4]) ", not by a comment"
      else if (a[2] == "") r = "attempt " m[2] " has no start time read"
      else if (!done(a[3])) r = "attempt " m[2] " is " a[3]
      else if (!posted(a[2], m[5])) r = m[2] " posted no review"
      else return 1
    }
    if (m[6] == bot || ++others <= 20) because("run " r)
    # The workflow reviews no head its own marker names with success
    # (scripts/pr-agent-reviewed.sh).
    if ((m[1] == bot || m[6] == bot) && m[3] "" == head "" && m[4] == "success") {
      barred = 1
      if (m[1] == bot && (!(m[2] in attempt) || a[3] ~ /^(IN_PROGRESS|QUEUED|PENDING|WAITING|REQUESTED)$/)) again = m[2]
    }
  }
  if (others > 20) because((others - 20) " more run markers by others")
  return 0
}
$1 == "head" { head = $2 }
$1 == "optout" && $2 == "pr-agent" { optout = 1 }
$1 == "require" && $2 == "pr-agent" { starts = $3 }
$1 == "check" && $4 == "" && pr_agent($2) { name[++ncheck] = $2; state[ncheck] = $3 }
$1 == "botmark" { mark[++nmark] = $2 "\t" $3 "\t" $4 "\t" $5 "\t" $6 "\t" ($7 == "" ? $2 : $7) }
$1 == "botattempt" { attempt[$2] = $3 "\t" $4 "\t" $5 "\t" $6 }
$1 == "botreview" && $2 == bot && $3 != "" { rev[++nrev] = $3 }
$1 == "cubicreview" { cubic[$2] = 1 }
$1 == "botunread" { unread[++nunread] = $2 }
END {
  if (head == "") because("no head was read")
  else {
    for (i = 1; i <= ncheck; i++) {
      if (done(state[i]) || (state[i] == "SKIPPED" && optout)) by = "check"
      else if (state[i] == "SKIPPED") skipped = 1
      else open = name[i] " is " state[i]
    }
    # A check of its own already speaks for the head, so no marker does.
    if (by == "" && run_of_head()) {
      if (!ncheck || optout) by = "marker"
      else {
        because("no run marker counts beside the PR-Agent check on the head itself")
        barred = 1
      }
    }
    if (by == "" && (head in cubic)) by = "cubic"
    if (by != "") { print "reviewed\t" by; exit 0 }
  }
  if (open != "") print "unsettled\t" open
  else {
    if (skipped) because("its PR-Agent check was skipped with no opt-out (neither the skip-pr-agent label, a dependabot author nor a head from another repository)")
    for (i = 1; i <= nunread; i++) because("the pull request\047s " unread[i] " could not be read")
    print "unreviewed\t" why
  }
  step = barred ? "push a new head, as a further run skips this one, then " : ""
  if (again != "") step = "ask again once run " again " has finished and can be read; if it is still refused, " step
  # A request can be accepted and never land, so the label leads where the
  # workflow takes it: adding it always fires the event.
  if (starts == "label") step = step "add the bot-review label (gh pr edit --add-label bot-review; remove it first if the pull request carries it)"
  else step = step "request a review (scripts/request-reviewer.sh)"
  print "advice\t" step
  exit 4
}' "$1"
}

starts() {
  awk '
    /^[[:space:]]*#/ { next }
    index($0, "labeled:bot-review") { label = 1 }
    /(^|[^A-Za-z_])review_requested([^A-Za-z_]|$)/ { request = 1 }
    END { print (label ? "label" : request ? "request" : "-") }'
}

case ${1:-} in
  --help | -h)
    help_text
    exit 0
    ;;
  read | judge | starts) verb=$1 ;;
  *) usage ;;
esac
shift
repo='' pr='' head='' secs=0 only=all evidence=''
while [ "$#" -gt 0 ]; do
  [ "$#" -ge 2 ] || usage
  case $verb:$1 in
    read:--repo) repo=$2 ;;
    read:--pr) pr=$2 ;;
    read:--head) head=$2 ;;
    read:--read-seconds) secs=$2 ;;
    read:--only)
      [ "$2" = cubic ] || usage
      only=$2
      ;;
    judge:--evidence) evidence=$2 ;;
    *) usage ;;
  esac
  shift 2
done

case $verb in
  read)
    [ "$repo" = '{owner}/{repo}' ] || [[ $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || usage
    [[ $pr =~ ^[1-9][0-9]{0,9}$ ]] || usage
    [[ $head =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || usage
    [[ $secs =~ ^(0|[1-9][0-9]{0,3})$ ]] || usage
    read_evidence
    exit 0
    ;;
  judge)
    [ -n "$evidence" ] || usage
    # Never read as an awk assignment, as a bare `name=value` operand is.
    case $evidence in /*) ;; *) evidence=./$evidence ;; esac
    [ -f "$evidence" ] && [ -r "$evidence" ] || {
      printf '%s\n' 'bot-review: the evidence file cannot be read' >&2
      exit 1
    }
    judge "$evidence"
    ;;
  starts) starts ;;
esac
