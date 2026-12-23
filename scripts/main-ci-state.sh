#!/usr/bin/env bash
# main-ci-state.sh — whether a repository's main is red: the newest decided
# push run of its ci workflow on main, and each failed job of a failed one.
#
# `main-ci-state.sh --help` prints the contract: outputs and exit codes.
set -u
set -f
LC_ALL=C
export LC_ALL
unset CDPATH

prog=main-ci-state
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2

usage() {
  printf '%s\n' "usage: main-ci-state.sh [--repo <owner/name>] [--workflow <file>] [--branch <name>]" >&2
  exit 2
}
fail() {
  printf '%s\n' "$prog: $1" >&2
  exit 1
}

help_text() {
  cat <<'HELP'
main-ci-state.sh — whether a repository's main is red.

Main is red from the moment a push run of the ci workflow on main ends in
failure or a timeout, until a run of a later push to main ends in success.
The newest decided run decides: of main's completed push runs of the
workflow, the one created last whose conclusion is success (green) or
failure, timed_out or startup_failure (red). A cancelled, skipped or
neutral run decides nothing, and neither does a run still in progress, so
main stays red while the run of the fixing push is still running. Nor does
a success in which a step named `superseded` ran: the workflow's way to say
that it left part of the run's work to a newer push's. A run
that was run again is the exception: until the new attempt ends in one of
those conclusions the run has no result (being run again, or run again and
ended cancelled, skipped or neutral), and the run before it would decide in
its place. While such a run is newer than every decided one, main's state
is undecided.

Usage:
  main-ci-state.sh [--repo <owner/name>] [--workflow <file>] [--branch <name>]
      --repo      the repository on GitHub (default: the one gh resolves
                  from the working directory)
      --workflow  the workflow's file name (default ci.yml)
      --branch    the branch (default main)
  It prints one state row, and under a red one a row per job that ended in
  failure or timed_out, every page of the run's jobs read; where no job
  ended so, a row per cancelled job instead (a job past its timeout can end
  as cancelled, while one cancelled beside a failed job only followed it):
      green<TAB><run id><TAB>success<TAB><head sha>
      red<TAB><run id><TAB><conclusion><TAB><head sha>
      failed<TAB><job><TAB><conclusion>
      rerunning<TAB><run id><TAB><head sha>
      none                    no run among the last hundred decides
      absent                  the repository has no such workflow: the runs
                              read failed and its list of workflows, read
                              whole, does not hold the file
  Forge text is printed with its control bytes dropped.

Exit codes: 0 green, none or absent; 4 red; 5 undecided while the newest run
was run again and has no result yet; 1 the state cannot be read (gh or jq
missing, a failed or malformed read: never taken for green, and nothing is
printed); 2 usage.

Portable bash 3.2 / BSD tooling.
HELP
}

NL='
'
slug=""
workflow=ci.yml
branch=main
while [ $# -gt 0 ]; do
  case $1 in
    --help | -h)
      help_text
      exit 0
      ;;
    --repo | --workflow | --branch)
      [ $# -ge 2 ] || usage
      case $1 in
        --repo) slug=$2 ;;
        --workflow) workflow=$2 ;;
        --branch) branch=$2 ;;
      esac
      shift 2
      ;;
    *) usage ;;
  esac
done
# Each value lands in a request path or query, so it is held to plain names.
if [ -n "$slug" ]; then
  case $slug in
    */*/* | /* | */ | -* | */-* | *[!A-Za-z0-9._/-]*) usage ;;
    ./* | ../* | */. | */..) usage ;;
    ?*/?*) ;;
    *) usage ;;
  esac
else
  slug='{owner}/{repo}'
fi
case $workflow in "" | -* | . | .. | *[!A-Za-z0-9._-]*) usage ;; esac
case "/$branch/" in */./* | */../*) usage ;; esac
case $branch in "" | -* | *[!A-Za-z0-9._/-]*) usage ;; esac

command -v gh >/dev/null 2>&1 || fail "gh is not on PATH"
command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"
[ -r "$script_dir/bounded-run.sh" ] || fail "bounded-run.sh is missing or unreadable (broken install)"
bounded() { /bin/sh "$script_dir/bounded-run.sh" 30 "$@"; }

# A name with its control bytes (C0, DEL, C1) dropped, so forge text never
# reaches a terminal or a store raw, and no field carries a tab or newline.
# shellcheck disable=SC2016 # a jq program
JQ_CLEAN='def clean: tostring | explode | map(select(. >= 32 and . != 127 and (. < 128 or . > 159))) | implode;'

if ! runs=$(bounded gh api "repos/$slug/actions/workflows/$workflow/runs?branch=$branch&event=push&per_page=100" 2>/dev/null </dev/null); then
  # The read fails alike for an outage and for a workflow the repository does
  # not have. Only the repository's own list of workflows, read whole and
  # lacking this one, says it is the second.
  unreadable="the $workflow runs on $branch cannot be read"
  listed=$(bounded gh api --paginate "repos/$slug/actions/workflows?per_page=100" 2>/dev/null </dev/null) \
    || fail "$unreadable"
  # An answer with no page in it is no list.
  # shellcheck disable=SC2016 # a jq program
  known=$(printf '%s\n' "$listed" | W=".github/workflows/$workflow" jq -rs '
    if length == 0 then error("no page") else [.[].workflows[] | select(.path == env.W)] | length end' 2>/dev/null) \
    || fail "$unreadable"
  [ "$known" = 0 ] || fail "$unreadable"
  printf 'absent\n'
  exit 0
fi
# The selection is repeated here, so an answer wider than the query asked for
# cannot let a pull-request run or another branch's run decide.
# shellcheck disable=SC2016 # a jq program
rows=$(printf '%s\n' "$runs" | B=$branch jq -r "$JQ_CLEAN"'
  [.workflow_runs[]
    | select(.event == "push" and .head_branch == env.B)
    | if .status == "completed" and (.conclusion == "success" or .conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "startup_failure") then .
      else select((.run_attempt // 1) > 1) | .conclusion = "rerunning" end]
  | if length == 0 then "none"
    else sort_by([.created_at, .id]) | reverse[] | [(.id | clean), (.conclusion | clean), (.head_sha | clean)] | join("\t") end' 2>/dev/null) \
  || fail "the $workflow runs on $branch cannot be read (malformed answer)"

if [ "$rows" = none ]; then
  printf 'none\n'
  exit 0
fi
read_jobs() {
  jobs=$(bounded gh api --paginate "repos/$slug/actions/runs/$run_id/jobs?per_page=100" 2>/dev/null </dev/null) \
    || fail "the jobs of $workflow run $run_id cannot be read"
}
# Newest first: the first run that decides, passing over each superseded one.
while :; do
  IFS='	' read -r run_id conclusion head_sha <<EOF
$rows
EOF
  case $run_id in "" | 0* | *[!0-9]*) fail "a $workflow run id is malformed" ;; esac
  case $head_sha in *[!0-9a-f]*) fail "the head of $workflow run $run_id is malformed" ;; esac
  case ${#head_sha} in 40 | 64) ;; *) fail "the head of $workflow run $run_id is malformed" ;; esac
  [ "$conclusion" = success ] || break
  read_jobs
  superseded=$(printf '%s\n' "$jobs" | jq -rs 'if length == 0 then error("no page") else
    any(.[].jobs[] | .steps // [] | .[]; .name == "superseded" and .conclusion == "success") end' 2>/dev/null) \
    || fail "the jobs of $workflow run $run_id cannot be read (malformed answer)"
  if [ "$superseded" != true ]; then
    printf 'green\t%s\t%s\t%s\n' "$run_id" "$conclusion" "$head_sha"
    exit 0
  fi
  case $rows in
    *"$NL"*) rows=${rows#*"$NL"} ;;
    *)
      printf 'none\n'
      exit 0
      ;;
  esac
done
if [ "$conclusion" = rerunning ]; then
  printf 'rerunning\t%s\t%s\n' "$run_id" "$head_sha"
  exit 5
fi

read_jobs
# shellcheck disable=SC2016 # a jq program
failed=$(printf '%s\n' "$jobs" | jq -rs "$JQ_CLEAN"' [.[].jobs[]]
  | map(select(.conclusion == "failure" or .conclusion == "timed_out")) as $failed
  | (if ($failed | length) > 0 then $failed else map(select(.conclusion == "cancelled")) end)[]
  | ["failed", (.name | clean), (.conclusion | clean)] | join("\t")' 2>/dev/null) \
  || fail "the jobs of $workflow run $run_id cannot be read (malformed answer)"

printf 'red\t%s\t%s\t%s\n' "$run_id" "$conclusion" "$head_sha"
[ -z "$failed" ] || printf '%s\n' "$failed"
exit 4
