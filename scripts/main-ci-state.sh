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
main stays red while the run of the fixing push is still running. A run
being run again is the exception: it is no longer among the completed runs,
so the run before it would decide in its place. While such a run is newer
than every decided one, main's state is undecided.

Usage:
  main-ci-state.sh [--repo <owner/name>] [--workflow <file>] [--branch <name>]
      --repo      the repository on GitHub (default: the one gh resolves
                  from the working directory)
      --workflow  the workflow's file name (default ci.yml)
      --branch    the branch (default main)
  It prints one state row, and under a red one a row per job that ended in
  failure, timed_out or cancelled (a job past its timeout can end as
  cancelled), every page of the run's jobs read:
      green<TAB><run id><TAB>success<TAB><head sha>
      red<TAB><run id><TAB><conclusion><TAB><head sha>
      failed<TAB><job><TAB><conclusion>
      rerunning<TAB><run id><TAB><head sha>
      none                    no decided run among the last hundred
  Forge text is printed with its control bytes dropped.

Exit codes: 0 green or none; 4 red; 5 undecided while the newest run is
being run again; 1 the state cannot be read (gh or jq missing, a failed or
malformed read: never taken for green, and nothing is printed); 2 usage.

Portable bash 3.2 / BSD tooling.
HELP
}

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

runs=$(bounded gh api "repos/$slug/actions/workflows/$workflow/runs?branch=$branch&event=push&per_page=100" 2>/dev/null </dev/null) \
  || fail "the $workflow runs on $branch cannot be read"
# The selection is repeated here, so an answer wider than the query asked for
# cannot let a pull-request run or another branch's run decide.
# shellcheck disable=SC2016 # a jq program
row=$(printf '%s\n' "$runs" | B=$branch jq -r "$JQ_CLEAN"'
  [.workflow_runs[]
    | select(.event == "push" and .head_branch == env.B)
    | if .status == "completed" then
        select(.conclusion == "success" or .conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "startup_failure")
      else select((.run_attempt // 1) > 1) | .conclusion = "rerunning" end]
  | if length == 0 then "none"
    else max_by([.created_at, .id]) | [(.id | clean), (.conclusion | clean), (.head_sha | clean)] | join("\t") end' 2>/dev/null) \
  || fail "the $workflow runs on $branch cannot be read (malformed answer)"

if [ "$row" = none ]; then
  printf 'none\n'
  exit 0
fi
IFS='	' read -r run_id conclusion head_sha <<EOF
$row
EOF
case $run_id in "" | 0* | *[!0-9]*) fail "a $workflow run id is malformed" ;; esac
case $head_sha in "" | *[!0-9a-f]*) fail "the head of $workflow run $run_id is malformed" ;; esac

if [ "$conclusion" = success ]; then
  printf 'green\t%s\t%s\t%s\n' "$run_id" "$conclusion" "$head_sha"
  exit 0
fi
if [ "$conclusion" = rerunning ]; then
  printf 'rerunning\t%s\t%s\n' "$run_id" "$head_sha"
  exit 5
fi

jobs=$(bounded gh api --paginate "repos/$slug/actions/runs/$run_id/jobs?per_page=100" 2>/dev/null </dev/null) \
  || fail "the jobs of $workflow run $run_id cannot be read"
# shellcheck disable=SC2016 # a jq program
failed=$(printf '%s\n' "$jobs" | jq -r "$JQ_CLEAN"' .jobs[]
  | select(.conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "cancelled")
  | ["failed", (.name | clean), (.conclusion | clean)] | join("\t")' 2>/dev/null) \
  || fail "the jobs of $workflow run $run_id cannot be read (malformed answer)"

printf 'red\t%s\t%s\t%s\n' "$run_id" "$conclusion" "$head_sha"
[ -z "$failed" ] || printf '%s\n' "$failed"
exit 4
