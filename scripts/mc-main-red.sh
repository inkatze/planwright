#!/usr/bin/env bash
# mc-main-red.sh — the red-main alarm: a program repository whose main is red
# raises a failure to its mission control, naming the failed run and each
# failed job, so the fix is launched before any new pull-request work.
#
# `mc-main-red.sh --help` prints the contract: verbs, outputs, exit codes.
set -u
set -f
LC_ALL=C
export LC_ALL
unset CDPATH

prog=mc-main-red
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
for lib in echo-safety.sh mc-lib.sh; do
  if [ ! -r "$script_dir/$lib" ]; then
    printf '%s\n' "$prog: $lib is missing or unreadable (broken install)" >&2
    exit 2
  fi
done
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh" || exit 2
# shellcheck source=scripts/mc-lib.sh
. "$script_dir/mc-lib.sh" || exit 2

usage() {
  mc_usage_fail "usage: mc-main-red.sh [watch] [--program <p>]"
}

help_text() {
  cat <<'HELP'
mc-main-red.sh — the red-main alarm: a program repository whose main is red
raises a `main-red` event (a failure, so it wakes mission control and
reaches the operator), naming the failed run and each failed job. It changes
nothing it reads.

WHAT IS READ. Each of the program's repositories that is cloned here and
whose origin remote is on GitHub, once per repository however many checkouts
list it, through scripts/main-ci-state.sh: the newest decided push run of
ci.yml on main. A repository not cloned here, with no GitHub remote, or
whose clone's main (origin/main, else main) carries no
.github/workflows/ci.yml, is skipped.

THE EVENT. A red main raises one event per failed run, subject
<owner>:<name>:main, whose text names the repository, the run, its
conclusion, its head and its link, says to launch the fix before any new
pull-request work while green pull requests keep merging, and then lists
the failed jobs, as many as the event's length leaves room for. The
runs already raised are kept in <runtime>/main-red.seen, so a pass over the
same red run raises nothing; a new failing run while main is red is raised
again, and a green main forgets its runs. While the newest run is being run
again nothing is decided: its event stays raised and no new one is. A
repository whose state cannot be read is never taken for green: it is named
on stderr, the pass exits 1, and the runs already raised for it are kept, so
an outage never raises one twice. An event is recorded as raised only once
the store holds it, so a refused event is retried.

Usage:
  mc-main-red.sh [watch] [--program <p>]
      the watcher (also a run with no arguments under the runner, the
      program from PLANWRIGHT_MC_PROGRAM), printing on the pass that raises
        red<TAB><owner/name><TAB><run id><TAB><conclusion>
        failed<TAB><owner/name><TAB><run id><TAB><job>
      the second once per failed job, and nothing for a green main or a
      run already raised.

Exit codes: 0 done; 1 a failed read, store or event; 2 usage; 3 the program
is not configured.

Portable bash 3.2 / BSD tooling.
HELP
}

case ${1:-} in
  --help | -h)
    help_text
    exit 0
    ;;
esac
if [ $# -eq 0 ] && [ -n "${PLANWRIGHT_MC_PROGRAM:-}" ]; then
  set -- watch
fi
[ $# -ge 1 ] || usage
verb=$1
shift
[ "$verb" = watch ] || usage
program=""
while [ $# -gt 0 ]; do
  case $1 in
    --program)
      [ $# -ge 2 ] || usage
      program=$2
      shift 2
      ;;
    *) usage ;;
  esac
done
[ -n "$program" ] || program=${PLANWRIGHT_MC_PROGRAM:-}
[ -n "$program" ] || usage
mc_require_program "$program"

repos=$(/bin/bash "$script_dir/mc-program.sh" get "$program" repositories) \
  || mc_fail "the repositories of program $program do not resolve"
runtime=$(mc_runtime "$program") || mc_fail "cannot resolve the runtime directory"
seen="$runtime/main-red.seen"

# no_ci_workflow <repository>: whether the clone's main is known to carry no
# ci workflow, so there is no run to read and the forge would only answer
# that the workflow does not exist. A clone with no main ref yet is not known
# to lack one.
no_ci_workflow() {
  for ncw_ref in refs/remotes/origin/main refs/heads/main; do
    mc_untrusted_git -C "$1" rev-parse -q --verify "$ncw_ref^{commit}" >/dev/null 2>&1 || continue
    mc_untrusted_git -C "$1" cat-file -e "$ncw_ref:.github/workflows/ci.yml" 2>/dev/null && return 1
    return 0
  done
  return 1
}

# seen_of <slug>: the runs already raised for the repository.
seen_of() {
  [ -f "$seen" ] || return 0
  S=$1 awk -F '\t' '$1 == ENVIRON["S"]' "$seen"
}

rc=0
live=""
slugs=""
# Set when a repository's slug could not be read, so which seen runs are its
# is unknown and none is dropped.
keep_all=0
while IFS= read -r w_repo; do
  [ -n "$w_repo" ] && [ -d "$w_repo" ] || continue
  w_slug=$(mc_github_slug "$w_repo")
  case $? in
    0) ;;
    1) continue ;;
    *)
      printf '%s\n' "$prog: cannot read the origin remote of $(sanitize_printable "$w_repo")" >&2
      rc=1
      keep_all=1
      continue
      ;;
  esac
  # A forge slug names one repository whatever its case.
  w_key=$(printf '%s' "$w_slug" | tr '[:upper:]' '[:lower:]')
  case "
$slugs" in
    *"
$w_key
"*) continue ;;
  esac
  slugs="$slugs$w_key
"
  if no_ci_workflow "$w_repo"; then
    continue
  fi
  w_state=$(/bin/bash "$script_dir/main-ci-state.sh" --repo "$w_slug")
  w_rc=$?
  w_id=""
  w_conclusion=""
  w_sha=""
  if [ "$w_rc" -eq 4 ]; then
    IFS='	' read -r w_kind w_id w_conclusion w_sha <<EOF
$(printf '%s\n' "$w_state" | head -n 1)
EOF
    [ "$w_kind" = red ] && mc_valid_uint "$w_id" && [ -n "$w_conclusion" ] || w_rc=1
  fi
  case $w_rc in
    0) continue ;;
    4) ;;
    5)
      # The newest run is being run again: nothing is decided, so the runs
      # already raised stay raised and nothing new is.
      live="$live$(seen_of "$w_slug")
"
      continue
      ;;
    *)
      printf '%s\n' "$prog: whether main of $w_slug is red cannot be read" >&2
      rc=1
      live="$live$(seen_of "$w_slug")
"
      continue
      ;;
  esac
  w_run="$w_slug	$w_id"
  live="$live$w_run
"
  w_jobs=$(printf '%s\n' "$w_state" | awk -F '\t' '$1 == "failed" && $2 != "" { print $2 }')
  w_subject="${w_slug%%/*}:${w_slug#*/}:main"
  mc_valid_handle "$w_subject" || w_subject=$(mc_subject main-red "$w_slug")
  # The instruction comes before the job list: the event's cut falls on the
  # list, never on what to do.
  w_text="main of $w_slug is red: ci run $w_id ended in $w_conclusion at $(printf '%s' "$w_sha" | cut -c1-12), https://github.com/$w_slug/actions/runs/$w_id; launch the fix before any new pull-request work; green pull requests keep merging"
  if [ -n "$w_jobs" ]; then
    w_text="$w_text. Failed jobs: $(printf '%s\n' "$w_jobs" | awk 'NR > 1 { printf "; " } { printf "%s", $0 }')"
  fi
  w_raised=$(mc_announce "$program" "$seen" "$w_run" main-red "$w_subject" "$w_text") || {
    printf '%s\n' "$prog: the main-red event for $w_slug run $w_id was refused" >&2
    rc=1
    continue
  }
  [ -n "$w_raised" ] || continue
  printf 'red\t%s\t%s\t%s\n' "$w_slug" "$w_id" "$w_conclusion"
  [ -z "$w_jobs" ] || printf '%s\n' "$w_jobs" | S=$w_slug I=$w_id awk '{ print "failed\t" ENVIRON["S"] "\t" ENVIRON["I"] "\t" $0 }'
done <<EOF
$repos
EOF
if [ "$keep_all" -eq 0 ]; then
  mc_announce_prune "$seen" "$live" || rc=1
fi
exit "$rc"
