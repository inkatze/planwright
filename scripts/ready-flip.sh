#!/bin/bash
# ready-flip.sh — mark a unit's draft PR ready under `ready_flip_policy:
# unit-owner` (or, with --for-merge, as the merge helper's flip of a PR its
# class admitted), or park the pending flip when a precondition fails
# (doctrine/human-gates.md; the policy and its preconditions are the
# human-gates spec's REQ-C1.2 to REQ-C1.4).
# Emits: markdown
#
# Usage:
#   ready-flip.sh reconcile --spec <dir> --task <id>... [--worktree <dir>]
#   ready-flip.sh evaluate  --spec <dir> --task <id>... [--pr <n>]
#       [--worktree <dir>] [--out <file>] [--for-merge]
#   ready-flip.sh flip      --spec <dir> --task <id>... [--pr <n>]
#       [--worktree <dir>] [--expect-head <sha>] [--preconditions <file>]
#       [--for-merge]
#   ready-flip.sh awaiting  --spec <dir> --task <id>... --base <branch>
#       [--worktree <dir>]
#   ready-flip.sh park      --spec <dir> --task <id>... --reason <name>
#       [--base <branch>] [--worktree <dir>]
#   ready-flip.sh evaluate|flip --flight [--pr <n>] [--worktree <dir>]
#       [--out <file>] [--expect-head <sha>] [--preconditions <file>]
#
#   --spec      the bundle directory, relative to the unit checkout
#               (specs/<spec>); its tasks.md must be format-version 2 or 3
#   --task      one task id of the unit; repeat it for a bundle
#   --worktree  the unit checkout; default the enclosing git top level. It
#               must sit on a planwright/<spec>/task-<ids> branch.
#   --flight    the unit is a flight (a mission-control launch included): its
#               checkout sits on a planwright/flight/<name> branch and keeps no
#               ledger, so awaiting-input is skipped, nothing is reconciled or
#               parked, and a failed precondition exits 4 with the branch
#               untouched. Takes no --spec, --task or --for-merge.
#
#   reconcile   remove this helper's own parking segment for the unit's tasks
#               from `## Awaiting input`, commit and push that in one commit
#               when anything changed, and print the resulting head. No host
#               call.
#   evaluate    reconcile, then evaluate every precondition on the head and
#               write the precondition record (below) to --out, else stdout.
#               Never flips, comments, or parks. scripts/merge-class.sh runs
#               it with --for-merge, which evaluates a PR already ready too,
#               and scripts/merge-admitted.sh hands the record to `flip` so
#               the bounded CI wait runs once.
#   flip        read ready_flip_policy (anything but unit-owner refuses, with
#               no host call), reconcile, evaluate, then write the PR record
#               comment and only then call `gh pr ready`. A failed
#               precondition, a failed record write, or a failed flip call
#               parks instead; the flip call's failure also appends a
#               follow-up comment, since the record already claims the flip.
#               --expect-head refuses when reconciling left another head (the
#               head the pre-ready-flip point ended on). --preconditions
#               takes an all-pass record `evaluate` wrote for this same head
#               and skips only the CI wait: every predicate still runs, the
#               rollup as one read with no polling, so a hand-in never stands
#               in for a check. The PR's head on the host is re-read before the
#               record and again before the flip call; a moved head parks.
#               --for-merge is the merge helper's own flip of a PR its class
#               admitted: it reads merge_policy in place of ready_flip_policy
#               and refuses unless that is policy-class.
#   awaiting    the awaiting-input precondition alone, read from the checkout
#               and the fetched <branch>, as one record line. No host call,
#               no commit: the merge helper's re-read before its merge call.
#   park        park the unit with `<name> failed` on the current head, the
#               segment composed with the bullets the fetched <branch> carries
#               for the unit; a <branch> that cannot be fetched or read refuses
#               (exit 5) rather than park without them. The merge helper's park
#               after a failed merge, and scripts/request-reviewer.sh's after a
#               failed re-draft (`redraft-pr-<n>`).
#
# The unit-PR flip, as /execute-task runs it after its post-pr point when
# ready_flip_policy resolves unit-owner: `reconcile`; then the pre-ready-flip
# point on the head it printed, its commit status posted per
# doctrine/custom-steps.md (*The flip points*), a halted or failed step or a
# failed post ending the attempt with no flip; then
# `flip --expect-head <the head the point ended on>`; the handoff reports the
# exit below. Under human /execute-task never calls it for the unit's own
# flip (the merge helper's --for-merge flip is that helper's, under
# merge_policy: policy-class), and a standalone review-skill
# run never calls it.
#
# Preconditions, all on the pinned head:
#   awaiting-input    no live segment in the unit's Awaiting-input bullets,
#                     read from the checkout and from the fetched base ref; a
#                     segment opening with `pending ready-flip:` is this
#                     helper's park and is ignored, any other segment (or an
#                     indented continuation line) is live
#   review-converged  the newest unit run with a `convergence` completion
#                     record (scripts/step-record.sh) has no halted or failed
#                     step at `convergence` or `post-pr`, no unretired
#                     `limited` record of any run ends on the pinned head
#                     (step-record.sh lookup limited), and its last
#                     completion there names a head every later commit of
#                     which touches only the Awaiting-input section of tasks.md
#   ci-rollup         the PR head's check rollup is a positive green (at least
#                     one success, nothing failing or pending) within
#                     ready_flip_ci_wait, over scripts/check-runs.jq's
#                     selection (only the latest run of each check counts,
#                     but a skipped PR-Agent run never replaces one that
#                     succeeded; a matrix job's superseded placeholder
#                     cancellation and ready_base_state_checks are left
#                     out), the
#                     planwright/pre-ready-flip and
#                     planwright/pre-spec-ready-flip statuses excluded; a host
#                     read that fails is retried within the same bound. Where
#                     the head's workflows run the PR-Agent image, that green
#                     includes a finished PR-Agent check on the head, or
#                     cubic's review of it, as scripts/bot-review.sh judges
#                     them: the review runs on the draft, on a review request
#                     or the bot-review label, and the flip waits for it
#                     (docs/CONTRIBUTING.md, *The bot review*). A run started
#                     by a comment leaves its check on another commit, so it
#                     counts for scripts/mc-readiness.sh and not here: start
#                     one that leaves a check on the head. A failed evidence
#                     read is no review
#   ready-guard       scripts/ready-guard.sh defers `gh pr ready <n>`: the
#                     shipped currency and mergeability floor, called directly
#                     because the flip runs below any hook
#   core-readiness    only once the core's readiness computation is live
#                     (docs/core-rewrite/readiness.md): its verdict on the
#                     pinned head is ready. While its switch is off it is
#                     asked with the shell's review-converged and ci-rollup
#                     results, for its shadow record, and changes nothing.
#                     Once it has decided in this checkout, or its mark cannot
#                     be looked for, a call that cannot run fails this
#                     predicate. The defects it reports go to
#                     stderr, never into the record.
# The local predicates run first; when one fails the CI and ready-guard reads
# are skipped, so a known park costs no CI wait. core-readiness is asked
# whatever they returned.
#
# The park: one bullet per task, `- **Task <id>** — <segments>`, segments
# joined by `; `, this helper's own segment last and reading
# `pending ready-flip: <predicates> failed on <head12>`. A re-run replaces its
# own segment; a bullet the base carries for the task and the checkout lacks
# is composed in first, so the branch never conflicts with it. One commit
# touching only tasks.md, stamped with the Planwright-Task trailers, pushed.
# A park that cannot be committed restores the file and is named instead; one
# committed but not pushed is named as such, and the next run pushes it
# before it pins a head. Reconciling also re-reads the fetched base and drops
# a segment the base once carried for that task and has since cleared (one a
# park composed in); a segment the unit wrote itself stays unless the base
# once carried the same text for the same task. A bullet with neither is
# never rewritten.
#
# The precondition record (evaluate's output, flip's --preconditions input):
#   head<TAB><sha>
#   pred<TAB><name><TAB>pass|fail|skip<TAB><evidence>
#
# Exit: 0 reconciled / all preconditions hold / flipped; 2 usage; 3 skipped
# cleanly (no PR, no gh, PR not open or already ready, policy not unit-owner,
# or with --for-merge merge_policy not policy-class);
# 4 not flipped, park written and pushed (for evaluate and awaiting, which
# never park: a precondition failed; for park, parked; for a flight, a
# precondition failed and nothing was written); 5 not flipped and no
# park pushed (the park could not
# be written or pushed, the PR head moved off the checked head, reconcile
# failed, an unreadable policy, an unsupported bundle, a wrong branch or a
# fork PR). A head someone else moved gets no park, since one could not be
# pushed on top of it; the handoff says to sync and re-run.
#
# Environment: PLANWRIGHT_READY_FLIP_POLL_SECONDS (default 15) is the CI poll
# interval; at 0 the wait makes PLANWRIGHT_READY_FLIP_MAX_POLLS reads
# (default 1) instead of deriving the count from the bound.
#
# No model in the decision path: every predicate is a comparison.
set -u
unset CDPATH
# LC_ALL=C below is for this script's own parsing only: git hooks run under the
# caller's locale (C.UTF-8 when it sets none), since a C locale breaks UTF-8
# file names in the hooked tools.
if [ -n "${LC_ALL:-}" ]; then
  hook_lc_all=$LC_ALL
elif [ -n "${LC_CTYPE:-}${LANG:-}" ]; then
  hook_lc_all=
else
  hook_lc_all=C.UTF-8
fi
hook_git() {
  if [ -n "$hook_lc_all" ]; then
    env LC_ALL="$hook_lc_all" git "$@"
  else
    env -u LC_ALL git "$@"
  fi
}
LC_ALL=C
export LC_ALL

SCRIPTS=$(cd "$(dirname "$0")" && pwd) || exit 2
if [ ! -f "$SCRIPTS/echo-safety.sh" ] || [ ! -r "$SCRIPTS/echo-safety.sh" ]; then
  printf '%s\n' "ready-flip.sh: echo-safety.sh is missing or unreadable (broken install)" >&2
  exit 2
fi
# shellcheck source=scripts/echo-safety.sh
. "$SCRIPTS/echo-safety.sh" || exit 2
# shellcheck source=scripts/spec-parse.sh
. "$SCRIPTS/spec-parse.sh"
CHECK_RUNS_JQ=$(cat -- "$SCRIPTS/check-runs.jq" 2>/dev/null) || {
  printf '%s\n' "ready-flip.sh: check-runs.jq is missing or unreadable (broken install)" >&2
  exit 2
}
readonly CHECK_RUNS_JQ
for part in bot-review.sh cubic-review.jq; do
  [ -f "$SCRIPTS/$part" ] && [ -r "$SCRIPTS/$part" ] || {
    printf '%s\n' "ready-flip.sh: $part is missing or unreadable (broken install)" >&2
    exit 2
  }
done
BASE_STATE_CHECKS=$(/bin/sh "$SCRIPTS/base-state-checks.sh" 2>/dev/null) || BASE_STATE_CHECKS='[]'
readonly BASE_STATE_CHECKS=${BASE_STATE_CHECKS:-[]}

readonly LEAD='pending ready-flip:'
readonly DASH='—'
readonly EXCLUDED_CONTEXTS='["planwright/pre-ready-flip","planwright/pre-spec-ready-flip"]'

say() { printf 'ready-flip: %s\n' "$*"; }
usage() {
  printf 'ready-flip: %s\n' "$1" >&2
  echo 'usage: ready-flip.sh reconcile|evaluate|flip --spec <dir> --task <id>... [options]' >&2
  echo '       ready-flip.sh evaluate|flip --flight [options]' >&2
  exit 2
}

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/ready-flip.XXXXXX") || exit 5
trap 'rm -rf "$SCRATCH"' EXIT

# --- arguments ---------------------------------------------------------------

MODE=${1:-}
case $MODE in
  reconcile | evaluate | flip | awaiting | park) shift ;;
  *) usage 'the first argument must be reconcile, evaluate, flip, awaiting, or park' ;;
esac
SPEC='' WT='' PR='' OUTF='' HANDIN='' EXPECT='' BASE_ARG='' REASON='' FOR_MERGE=0 FLIGHT=0 IDS=()
while [ "$#" -gt 0 ]; do
  case $1 in
    --spec | --task | --pr | --worktree | --out | --preconditions | --expect-head | --base | --reason)
      [ "$#" -ge 2 ] || usage "$1 needs a value"
      case $1 in
        --spec) SPEC=$2 ;;
        --task) IDS[${#IDS[@]}]=$2 ;;
        --pr) PR=$2 ;;
        --worktree) WT=$2 ;;
        --out) OUTF=$2 ;;
        --preconditions) HANDIN=$2 ;;
        --expect-head) EXPECT=$2 ;;
        --base) BASE_ARG=$2 ;;
        --reason) REASON=$2 ;;
      esac
      shift 2
      ;;
    --for-merge)
      FOR_MERGE=1
      shift
      ;;
    --flight)
      FLIGHT=1
      shift
      ;;
    *) usage "unknown argument '$(sanitize_printable "$1" '?')'" ;;
  esac
done
if [ "$FLIGHT" = 1 ]; then
  case $MODE in
    evaluate | flip) ;;
    *) usage "--flight belongs to evaluate and flip: a flight keeps no ledger to $MODE" ;;
  esac
  [ -z "$SPEC" ] && [ "${#IDS[@]}" = 0 ] || usage '--flight takes no --spec or --task'
  [ "$FOR_MERGE" = 0 ] || usage '--flight takes no --for-merge'
else
  [ -n "$SPEC" ] || usage '--spec is required'
  [ "${#IDS[@]}" -gt 0 ] || usage 'at least one --task is required'
  [[ $SPEC =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*(/[A-Za-z0-9_][A-Za-z0-9._-]*)*$ ]] \
    || usage '--spec must be a relative path inside the checkout'
fi
case "/$SPEC/" in */../* | */./*) usage '--spec must not climb out of the checkout' ;; esac
# Guarded: bash 3.2 under set -u calls an empty array unbound, as a flight's is.
for id in ${IDS[@]+"${IDS[@]}"}; do
  [[ $id =~ ^[0-9]+(\.[0-9]+)?$ ]] || usage "task id '$(sanitize_printable "$id" '?')' is malformed"
done
[ -z "$PR" ] || [[ $PR =~ ^[1-9][0-9]{0,9}$ ]] || usage '--pr must be a pull request number'
[ -z "$EXPECT" ] || [[ $EXPECT =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || usage '--expect-head must be a full commit id'
[ "$MODE" = flip ] || [ -z "$EXPECT$HANDIN" ] || usage '--expect-head and --preconditions belong to flip'
[ "$MODE" = evaluate ] || [ -z "$OUTF" ] || usage '--out belongs to evaluate'
case $MODE in
  reconcile | awaiting | park) [ -z "$PR" ] || usage "$MODE reads no PR" ;;
esac
case $MODE in
  awaiting | park) ;;
  *) [ -z "$BASE_ARG" ] || usage '--base belongs to awaiting and park' ;;
esac
[ "$MODE" = park ] || [ -z "$REASON" ] || usage '--reason belongs to park'
case $MODE in
  evaluate | flip) ;;
  *) [ "$FOR_MERGE" = 0 ] || usage '--for-merge belongs to evaluate and flip' ;;
esac
[ "$MODE" != awaiting ] || [ -n "$BASE_ARG" ] || usage 'awaiting needs --base'
[ "$MODE" != park ] || [[ $REASON =~ ^[a-z][a-z0-9-]{0,39}$ ]] || usage 'park needs --reason, a lower-case predicate name (digits allowed after the first letter)'
# The base reaches git as an argument, so no option shape.
[ -z "$BASE_ARG" ] || { [[ $BASE_ARG =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ ]] && git check-ref-format --branch "$BASE_ARG" >/dev/null 2>&1; } \
  || usage '--base must be a branch name'

refuse() { # <message> — not flipped, nothing parked
  say "not flipped: $1"
  exit 5
}

# File arguments name paths from the caller's directory, not the checkout's.
case $OUTF in '' | /*) ;; *) OUTF="$PWD/$OUTF" ;; esac
case $HANDIN in '' | /*) ;; *) HANDIN="$PWD/$HANDIN" ;; esac
[ -n "$WT" ] || WT=.
# A leading dash would read as cd's option (or `cd -`, the previous dir).
case $WT in -*) WT="./$WT" ;; esac
cd "$WT" 2>/dev/null || refuse 'the worktree cannot be entered'
# Git reports paths from the top level, so every path here is relative to it.
WT=$(git rev-parse --show-toplevel 2>/dev/null) || refuse 'not inside a git checkout'
cd "$WT" 2>/dev/null || refuse 'the worktree cannot be entered'
BRANCH=$(git symbolic-ref --short -q HEAD 2>/dev/null) || BRANCH=''
if [ "$FLIGHT" = 1 ]; then
  TASKS=''
  [[ $BRANCH =~ ^planwright/flight/[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] \
    || refuse 'the checkout is not on a planwright flight branch'
else
  TASKS="$SPEC/tasks.md"
  [ -f "$TASKS" ] && [ ! -L "$TASKS" ] || refuse "$(sanitize_printable "$TASKS") is not a regular file"
  TASKS_FV=$(spec_parse_header_value "$TASKS" Format-version 2>/dev/null) || TASKS_FV=''
  TASKS_ARM=$(spec_parse_format_arm "$TASKS_FV") \
    || refuse 'the bundle has a missing, unparseable, or undefined Format-version'
  [ "$TASKS_ARM" = 2 ] \
    || refuse 'only a format-version 2 or 3 bundle can be parked by this helper; park the flip by hand'
  SPEC_NAME=${SPEC##*/}
  [[ $SPEC_NAME =~ ^[a-z0-9][a-z0-9-]*$ ]] || refuse 'the spec directory name is not a spec identifier'
  [[ $BRANCH =~ ^planwright/[a-z0-9][a-z0-9-]*/task-[0-9]+(\.[0-9]+)?(-[0-9]+(\.[0-9]+)?)?$ ]] \
    || refuse 'the checkout is not on a planwright task branch'
fi
REMOTE=$(git config "branch.$BRANCH.remote" 2>/dev/null) || REMOTE=origin
[[ $REMOTE =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || refuse 'the branch remote is not a plain remote name'

# --- the Awaiting-input section ------------------------------------------------

# The unit's bullets are found through the shared parked-map parse
# (scripts/spec-parse.sh), never a private one; these programs only split a
# bullet's payload into segments and edit the lines that parse located.
# shellcheck disable=SC2016
LIVE_AWK='
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function body_of(r) {
  r = trim(r)
  if (index(r, DASH) == 1) r = substr(r, length(DASH) + 1)
  else if (substr(r, 1, 1) == ":" || substr(r, 1, 1) == "-") r = substr(r, 2)
  return r
}
function live_of(r,   n, parts, i, s, out) {
  n = split(body_of(r), parts, ";")
  out = ""
  for (i = 1; i <= n; i++) {
    s = trim(parts[i])
    if (s == "" || index(s, LEAD) == 1) continue
    out = (out == "" ? s : out "; " s)
  }
  return out
}
function own_of(r,   n, parts, i) {
  n = split(body_of(r), parts, ";")
  for (i = 1; i <= n; i++) if (index(trim(parts[i]), LEAD) == 1) return 1
  return 0
}
BEGIN { n = split(IDS, u, " "); for (i = 1; i <= n; i++) UNIT[u[i]] = 1 }
NR == FNR {
  if ($1 == "ref" && $3 == "awaiting-input" && ($2 in UNIT)) { ID[$4] = $2; P[$4] = $5 }
  next
}
(FNR - 1) in ID { C[FNR - 1] = ($0 ~ /^[ \t]+[^ \t]/) }
END { for (l in ID) printf "%s\t%d\t%s\t%d\t%d\n", ID[l], l, live_of(P[l]), C[l] + 0, own_of(P[l]) }
'

# unit_refs <tasks file> — `<id>\t<line>\t<live segments>\t<continued 0|1>\t
# <own segment 0|1>` for each unit bullet under `## Awaiting input`. Live
# segments are the bullet's `; `-joined segments minus this helper's own; an
# indented line under the bullet (continued) counts as live too.
unit_refs() {
  local map
  map=$(spec_parse_parked_map "$1" 2>/dev/null) || return 1
  printf '%s\n' "$map" | awk -F '\t' -v IDS="${IDS[*]}" -v LEAD="$LEAD" -v DASH="$DASH" \
    "$LIVE_AWK" - "$1"
}

# shellcheck disable=SC2016
EDIT_AWK='
BEGIN {
  DROP = "\001drop"
  n = split(IDS, U, " ")
  while ((getline l < REFS) > 0) {
    split(l, f, "\t")
    AT[f[2]] = f[1]; LIVE[f[2]] = f[3]; CONT[f[2]] = f[4]; OWN[f[2]] = f[5]; HAS[f[1]] = 1
  }
  if (DROPS != "") while ((getline l < DROPS) > 0) {
    t = index(l, "\t")
    if (t > 0) { STALE[substr(l, 1, t - 1), substr(l, t + 1)] = 1; DROPANY[substr(l, 1, t - 1)] = 1 }
  }
  if (BASEREFS != "") while ((getline l < BASEREFS) > 0) {
    split(l, f, "\t")
    if (f[3] != "") BLIVE[f[1]] = f[3]
  }
  nb = 0
  if (SEG != "") for (i = 1; i <= n; i++) if (!(U[i] in HAS)) {
    p = (U[i] in BLIVE) ? BLIVE[U[i]] "; " SEG : SEG
    NEWB[++nb] = "- **Task " U[i] "** " DASH " " p
  }
  remaining = BULLETS + nb
}
{
  h = $0
  sub(/\r$/, "", h)
  if (H && !E && h ~ /^## /) E = FNR
  if (!H && h ~ /^## Awaiting input[ \t]*$/) H = FNR
  if ((FNR in AT) && (SEG != "" || OWN[FNR] || (FNR in DROPANY))) {
    changed = 1
    p = LIVE[FNR]
    if (FNR in DROPANY) {
      ns = split(p, segs, "; ")
      p = ""
      for (s = 1; s <= ns; s++) if (!((FNR, segs[s]) in STALE)) p = (p == "" ? segs[s] : p "; " segs[s])
    }
    if (SEG != "") p = (p == "" ? SEG : p "; " SEG)
    if (p == "" && !CONT[FNR]) { remaining--; out[FNR] = DROP; next }
    out[FNR] = "- **Task " AT[FNR] "**" (p == "" ? "" : " " DASH " " p)
    next
  }
  out[FNR] = $0
}
END {
  m = FNR
  if (!H) exit (nb > 0 ? 3 : 4)
  if (!changed && nb == 0) exit 4
  if (!E) E = m + 1
  content = 0; ph = 0; last = 0; first = 0
  for (k = H + 1; k < E; k++) {
    t = out[k]
    if (t == DROP) { if (!first) first = k; continue }
    if (t ~ /^\(none yet\)[ \t\r]*$/) { ph = 1; last = k; continue }
    if (t !~ /^[ \t\r]*$/) { content = 1; last = k }
  }
  needph = (remaining == 0 && !content && !ph)
  pre = 0
  if (!last) { last = (H + 1 < E && out[H + 1] ~ /^[ \t\r]*$/) ? H + 1 : H; pre = (last == H) }
  for (k = 1; k <= m; k++) {
    t = out[k]
    if (t == DROP) { if (k == first && needph) print "(none yet)" }
    else if (k > H && k < E && remaining > 0 && t ~ /^\(none yet\)[ \t\r]*$/) { }
    else print t
    if (k == last && nb > 0) {
      if (pre) print ""
      for (j = 1; j <= nb; j++) print NEWB[j]
    }
  }
}
'

# edit_tasks <file> <segment> [<base refs>] — the file with each unit
# bullet's own segment dropped and <segment>, when non-empty, appended; a unit
# task with no bullet gains one, composed from the base's live segments first
# so the branch never conflicts with the base's bullet. The section's
# `(none yet)` placeholder goes once it holds a bullet and comes back when it
# holds nothing. Exit 4: nothing to change, so the file is left byte-for-byte
# alone; 3: a bullet is due but the section is missing.
edit_tasks() {
  local refs="$SCRATCH/refs.edit" bullets
  unit_refs "$1" >"$refs" || return 1
  bullets=$(spec_parse_parked_map "$1" 2>/dev/null | awk -F '\t' '$3 == "awaiting-input" { n++ } END { print n + 0 }') \
    || return 1
  awk -v IDS="${IDS[*]}" -v SEG="$2" -v DASH="$DASH" -v BULLETS="$bullets" \
    -v REFS="$refs" -v BASEREFS="${3:-}" -v DROPS="${4:-}" "$EDIT_AWK" "$1"
}

# stale_base_segments <base ref> <out> — write `<line>\t<segment>` for each
# live segment of a unit bullet in the checkout that the base once carried
# for the same task (a park composed it in) and its current tip no longer
# does: someone cleared it there. A segment the base never carried for this
# task stays. Nothing is written when the base cannot be read.
stale_base_segments() {
  local ref=$1 out=$2 id line live seg
  : >"$out"
  git show "$ref:$TASKS" >"$SCRATCH/stale.base" 2>/dev/null || : >"$SCRATCH/stale.base"
  unit_refs "$SCRATCH/stale.base" >"$SCRATCH/stale.baserefs" 2>/dev/null || return 0
  unit_refs "$TASKS" >"$SCRATCH/stale.local" || return 0
  while IFS=$'\t' read -r id line live _; do
    [ -n "$live" ] || continue
    while IFS= read -r seg; do
      [ -n "$seg" ] || continue
      # Still on the base for this task: not stale.
      segment_held "$id" "$seg" <"$SCRATCH/stale.baserefs" && continue
      base_carried "$ref" "$id" "$seg" || continue
      printf '%s\t%s\n' "$line" "$seg" >>"$out"
    done <<<"${live//; /$'\n'}"
  done <"$SCRATCH/stale.local"
}

# segment_held <id> <segment> — 0 when task <id>'s row of the unit_refs
# output on stdin holds <segment>. Both travel through the environment
# because awk -v would unescape a backslash in the segment.
segment_held() {
  HELD_ID=$1 HELD_SEG=$2 awk -F '\t' '$1 == ENVIRON["HELD_ID"] { n = split($3, p, "; "); for (i = 1; i <= n; i++) if (p[i] == ENVIRON["HELD_SEG"]) f = 1 } END { exit !f }'
}

# base_carried <base ref> <id> <segment> — 0 when some commit of the base's
# tasks.md history (or its parent) carried <segment> in task <id>'s own
# Awaiting-input bullet. The text search only nominates commits: matching the
# text anywhere in the file would take a segment the unit wrote itself for
# one the base once held under another task, and drop it.
base_carried() {
  local c v
  for c in $(git log --format=%H -S"$3" "$1" -- "$TASKS" 2>/dev/null); do
    for v in "$c" "$c^"; do
      git show "$v:$TASKS" >"$SCRATCH/carried.base" 2>/dev/null || continue
      unit_refs "$SCRATCH/carried.base" 2>/dev/null | segment_held "$2" "$3" && return 0
    done
  done
  return 1
}

# base_ref — the fetched remote-tracking ref of the PR base (or, with no PR
# read yet, the remote's default branch); empty when none can be fetched.
base_ref() {
  local b=$PR_BASE
  if [ -z "$b" ]; then
    b=$(git symbolic-ref -q --short "refs/remotes/$REMOTE/HEAD" 2>/dev/null) || b=''
    b=${b#"$REMOTE"/}
  fi
  [[ $b =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ ]] || return 0
  git fetch -q "$REMOTE" "+refs/heads/$b:refs/remotes/$REMOTE/$b" >/dev/null 2>&1
  git rev-parse --verify -q "refs/remotes/$REMOTE/$b" >/dev/null && printf 'refs/remotes/%s/%s' "$REMOTE" "$b"
}

# strip_section <file> — the file without the Awaiting-input section's body.
strip_section() {
  awk '
    insec && /^## / { insec = 0 }
    !insec { print }
    /^## Awaiting input[ \t\r]*$/ { insec = 1 }
  ' "$1"
}

tasks_clean() {
  git diff --quiet HEAD -- "$TASKS" 2>/dev/null && git diff --cached --quiet -- "$TASKS" 2>/dev/null
}

# commit_tasks <subject> — commit the edited tasks.md alone and push it. On a
# failed commit the edit is reverted, so the tree is left as it was.
COMMIT_ERR=''
commit_tasks() {
  local msg="$SCRATCH/msg" refs=() id
  for id in "${IDS[@]}"; do refs[${#refs[@]}]="$SPEC_NAME/$id"; done
  if ! printf '%s\n' "$1" | /bin/sh "$SCRIPTS/planwright-commit-trailers.sh" "${refs[@]}" >"$msg" 2>/dev/null; then
    git checkout -q -- "$TASKS" 2>/dev/null
    COMMIT_ERR='the commit trailers could not be stamped'
    return 1
  fi
  if ! hook_git commit -q -F "$msg" -- "$TASKS" >/dev/null 2>&1; then
    git checkout -q -- "$TASKS" 2>/dev/null
    COMMIT_ERR='the commit failed'
    return 1
  fi
  push_branch || {
    COMMIT_ERR="the commit was made but the push failed, so $(git rev-parse --short HEAD) is local only"
    return 1
  }
}

push_branch() { hook_git push -q "$REMOTE" "$BRANCH" >/dev/null 2>&1; }

# unpushed — 0 when the branch holds commits its remote-tracking ref lacks,
# such as a park whose push failed last run. A branch the remote does not
# hold at all is left alone; its PR could not exist.
unpushed() {
  git rev-parse --verify -q "refs/remotes/$REMOTE/$BRANCH" >/dev/null || return 1
  [ "$(git rev-list --count "refs/remotes/$REMOTE/$BRANCH..HEAD" 2>/dev/null)" != 0 ]
}

# write_tasks — put the edited file in place; a failed or short write restores
# the committed file, so a truncated tasks.md is never committed.
write_tasks() {
  if ! cat "$SCRATCH/tasks.new" >"$TASKS" 2>/dev/null || ! cmp -s "$SCRATCH/tasks.new" "$TASKS"; then
    git checkout -q -- "$TASKS" 2>/dev/null
    COMMIT_ERR="$TASKS could not be written"
    return 1
  fi
}

unit_label() {
  if [ "${#IDS[@]}" = 1 ]; then printf 'task %s' "${IDS[0]}"; else printf 'tasks %s' "${IDS[*]}"; fi
}

# reconcile — drop this helper's own segment and push before any head is
# pinned. 0 when the section is clean of it and the branch is pushed.
reconcile() {
  local rc
  [ "$FLIGHT" = 0 ] || {
    sync_branch
    return
  }
  tasks_clean || {
    COMMIT_ERR="$TASKS has uncommitted changes"
    return 1
  }
  local ref drops=''
  ref=$(base_ref)
  if [ -n "$ref" ]; then
    drops="$SCRATCH/drops"
    stale_base_segments "$ref" "$drops"
  fi
  edit_tasks "$TASKS" '' '' "$drops" >"$SCRATCH/tasks.new"
  rc=$?
  case $rc in
    0)
      write_tasks || return 1
      commit_tasks "chore($SPEC_NAME): reconcile the Awaiting-input entry of $(unit_label)" || return 1
      ;;
    4) ;;
    *)
      COMMIT_ERR='tasks.md could not be parsed'
      return 1
      ;;
  esac
  sync_branch
}

# sync_branch — push commits the remote lacks; 0 when it holds the head.
sync_branch() {
  # Refreshed by an explicit refspec, so a narrowed fetch config still leaves
  # a tracking ref to compare against; a failed fetch keeps the old one.
  git fetch -q "$REMOTE" "+refs/heads/$BRANCH:refs/remotes/$REMOTE/$BRANCH" >/dev/null 2>&1
  if unpushed && ! push_branch; then
    COMMIT_ERR='the branch has commits its remote lacks and the push failed'
    return 1
  fi
}

# --- the host ------------------------------------------------------------------

duration_seconds() { # <value> — a resolver-validated duration, rounded up
  awk -v v="$1" 'BEGIN {
    u = v; sub(/^[0-9.]+/, "", u); x = substr(v, 1, length(v) - length(u)) + 0
    m = (u == "ms") ? 0.001 : (u == "m") ? 60 : (u == "h") ? 3600 : (u == "d") ? 86400 : 1
    s = x * m; c = int(s); if (c < s) c++; if (c < 1) c = 1; print c
  }'
}

POLL=${PLANWRIGHT_READY_FLIP_POLL_SECONDS:-15}
[[ $POLL =~ ^[0-9]{1,4}$ ]] || POLL=15
# Base 10 explicitly: bash arithmetic reads a leading zero as octal.
POLL=$((10#$POLL))
ATTEMPTS=1
LOOKUP_CAP=1
WAIT_TEXT=''
WAIT_SECS=0
read_wait() {
  local v s
  v=$(/bin/sh "$SCRIPTS/resolve-policy-knob.sh" ready_flip_ci_wait 2>/dev/null) || return 1
  WAIT_TEXT=$v
  s=$(duration_seconds "$v")
  WAIT_SECS=$s
  if [ "$POLL" = 0 ]; then
    ATTEMPTS=${PLANWRIGHT_READY_FLIP_MAX_POLLS:-1}
    [[ $ATTEMPTS =~ ^[1-9][0-9]{0,3}$ ]] || ATTEMPTS=1
    LOOKUP_CAP=$ATTEMPTS
  else
    # A read at 0s, one per interval, and a last one at the deadline.
    ATTEMPTS=$(((s + POLL - 1) / POLL + 1))
    # Each lookup retry naps a full interval, so the lookup gets one try per
    # interval the wait spans and its naps stay inside the wait.
    LOOKUP_CAP=$(((s + POLL - 1) / POLL))
  fi
}

nap() { [ "$POLL" = 0 ] || sleep "$POLL"; }

PR_BASE=''
REPO_SLUG=''
BASE_BULLETS=''
BASE_UNREAD=0
# The lookup retries a few times rather than for the whole CI wait: an
# unauthenticated or unauthorized gh fails the same way every time.
readonly LOOKUP_ATTEMPTS=3
# lookup_pr — 0 with PR and PR_BASE set; 3 a clean skip (message printed);
# 1 a host read that kept failing.
lookup_pr() {
  local i=0 raw err rc tries=$LOOKUP_ATTEMPTS
  [ "$LOOKUP_CAP" -ge "$tries" ] || tries=$LOOKUP_CAP
  while [ "$i" -lt "$tries" ]; do
    i=$((i + 1))
    raw=$(gh pr view "${PR:-$BRANCH}" --json number,isDraft,state,baseRefName,headRefName,isCrossRepository,url 2>"$SCRATCH/err")
    rc=$?
    err=$(cat "$SCRATCH/err")
    if [ "$rc" = 0 ] && [ -n "$raw" ]; then
      break
    fi
    case $err in
      *'no pull requests found'* | *'Could not resolve to a PullRequest'* | *'no open pull requests'*)
        say "skipped: no pull request for $BRANCH, so there is nothing to flip"
        return 3
        ;;
    esac
    raw=''
    [ "$i" -ge "$tries" ] || nap
  done
  [ -n "$raw" ] || return 1
  local num draft state base head fork url
  num=$(printf '%s' "$raw" | jq -r '.number // empty' 2>/dev/null)
  url=$(printf '%s' "$raw" | jq -r '.url // empty' 2>/dev/null)
  # The repository the core reads the PR from; one it cannot be told stays
  # empty, which the core's call reads as not asked.
  REPO_SLUG=${url#https://*/}
  REPO_SLUG=${REPO_SLUG%/pull/*}
  [[ $url == https://*/"$REPO_SLUG"/pull/* && $REPO_SLUG =~ ^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$ ]] || REPO_SLUG=''
  draft=$(printf '%s' "$raw" | jq -r '.isDraft' 2>/dev/null)
  state=$(printf '%s' "$raw" | jq -r '.state // empty' 2>/dev/null)
  base=$(printf '%s' "$raw" | jq -r '.baseRefName // empty' 2>/dev/null)
  head=$(printf '%s' "$raw" | jq -r '.headRefName // empty' 2>/dev/null)
  fork=$(printf '%s' "$raw" | jq -r '.isCrossRepository' 2>/dev/null)
  # The class evaluates a PR the unit already flipped; a flip still skips it.
  if [ "$MODE" = evaluate ] && [ "$FOR_MERGE" = 1 ]; then draft=true; fi
  [[ $num =~ ^[1-9][0-9]{0,9}$ ]] || return 1
  [ "$head" = "$BRANCH" ] || refuse "PR #$num is not this checkout's branch"
  [ "$fork" = false ] || refuse "PR #$num is not from this repository's own branch"
  # The host names the base; it reaches git as an argument, so no option shape.
  [[ $base =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ ]] || return 1
  git check-ref-format --branch "$base" >/dev/null 2>&1 || return 1
  PR=$num
  PR_BASE=$base
  if [ "$state" != OPEN ]; then
    say "skipped: PR #$PR is not open"
    return 3
  fi
  if [ "$draft" != true ]; then
    say "skipped: PR #$PR is already ready for review"
    return 3
  fi
}

# --- the preconditions ---------------------------------------------------------

declare -a P_NAME=() P_RES=() P_EVD=()
set_pred() { # <name> <pass|fail|skip> <evidence>
  local i=0
  while [ "$i" -lt "${#P_NAME[@]}" ]; do
    if [ "${P_NAME[$i]}" = "$1" ]; then
      P_RES[i]=$2
      P_EVD[i]=$3
      return
    fi
    i=$((i + 1))
  done
  P_NAME[i]=$1
  P_RES[i]=$2
  P_EVD[i]=$3
}
failed_preds() {
  local i=0 out=''
  while [ "$i" -lt "${#P_NAME[@]}" ]; do
    [ "${P_RES[$i]}" != fail ] || out="${out:+$out, }${P_NAME[$i]}"
    i=$((i + 1))
  done
  printf '%s' "$out"
}

pred_awaiting() {
  local where='' b
  if [ "$FLIGHT" = 1 ]; then
    set_pred awaiting-input skip 'a flight keeps no ledger'
    return
  fi
  unit_refs "$TASKS" >"$SCRATCH/live.local" || {
    set_pred awaiting-input fail 'the checkout tasks.md could not be read'
    return
  }
  BASE_BULLETS="$SCRATCH/live.base"
  : >"$BASE_BULLETS"
  # An explicit refspec, so a single-branch clone's narrowed fetch config
  # cannot leave a stale base ref behind.
  if ! git fetch -q "$REMOTE" "+refs/heads/$PR_BASE:refs/remotes/$REMOTE/$PR_BASE" >/dev/null 2>&1 \
    || ! git rev-parse --verify -q "refs/remotes/$REMOTE/$PR_BASE" >/dev/null; then
    BASE_UNREAD=1
    set_pred awaiting-input fail "the base ref $REMOTE/$PR_BASE could not be fetched"
    return
  fi
  if git cat-file -e "refs/remotes/$REMOTE/$PR_BASE:$TASKS" 2>/dev/null; then
    git show "refs/remotes/$REMOTE/$PR_BASE:$TASKS" >"$SCRATCH/base.tasks" 2>/dev/null || {
      BASE_UNREAD=1
      set_pred awaiting-input fail "tasks.md on $REMOTE/$PR_BASE could not be read"
      return
    }
    unit_refs "$SCRATCH/base.tasks" >"$BASE_BULLETS" || {
      : >"$BASE_BULLETS"
      BASE_UNREAD=1
      set_pred awaiting-input fail "tasks.md on $REMOTE/$PR_BASE could not be parsed"
      return
    }
  fi
  for b in local base; do
    if awk -F '\t' '$3 != "" || $4 == 1 { found = 1 } END { exit !found }' "$SCRATCH/live.$b"; then
      where="${where:+$where and }$([ "$b" = local ] && echo 'the checkout' || echo "$REMOTE/$PR_BASE")"
    fi
  done
  if [ -n "$where" ]; then
    set_pred awaiting-input fail "a live Awaiting-input entry for $(unit_label) in $where"
  else
    set_pred awaiting-input pass "no live entry for $(unit_label) in the checkout or $REMOTE/$PR_BASE"
  fi
}

# park_only <commit> — 0 when the commit changes only the Awaiting-input
# section of this unit's tasks.md.
park_only() {
  local c=$1 parents files
  parents=$(git rev-list --parents -n 1 "$c" 2>/dev/null | wc -w | tr -d ' ')
  [ "$parents" = 2 ] || return 1
  files=$(git diff-tree --no-commit-id --name-only -r "$c" 2>/dev/null)
  [ "$files" = "$TASKS" ] || return 1
  git show "$c^:$TASKS" >"$SCRATCH/pa" 2>/dev/null || return 1
  git show "$c:$TASKS" >"$SCRATCH/pb" 2>/dev/null || return 1
  [ "$(strip_section "$SCRATCH/pa")" = "$(strip_section "$SCRATCH/pb")" ]
}

# Why review-converged failed, where the core is told more than that it did:
# unread (the step records could not be read, so there is no result to
# compare) or, for a flight, moved@<reviewed head>..<head> (nothing is wrong
# but the commits between).
REVIEW_WHY=''
pred_review() {
  local rec rh bad run c lim n=0
  REVIEW_WHY=''
  if ! /bin/sh "$SCRIPTS/step-record.sh" --worktree "$WT" list >"$SCRATCH/records" 2>/dev/null; then
    REVIEW_WHY=unread
    set_pred review-converged fail 'the step records could not be read'
    return
  fi
  rec=$(awk -F '\t' '
    function close_rec() {
      if (type != "") { N++; T[N] = type; R[N] = run; Q[N] = seq + 0; P[N] = point; H[N] = head; O[N] = outcome }
      type = run = seq = point = head = outcome = ""
    }
    /^record\t/ { close_rec(); next }
    /^$/ { close_rec(); next }
    $1 == "type" { type = $2 }
    $1 == "run" { run = $2 }
    $1 == "seq" { seq = $2 }
    $1 == "point" { point = $2 }
    $1 == "head" { head = $2 }
    $1 == "outcome" { outcome = $2 }
    END {
      close_rec()
      best = ""
      for (i = 1; i <= N; i++) if (T[i] == "completion" && P[i] == "convergence" && R[i] > best) best = R[i]
      if (best == "") exit
      bad = 0; hs = -1; hh = ""
      for (i = 1; i <= N; i++) {
        if (R[i] != best || (P[i] != "convergence" && P[i] != "post-pr")) continue
        if (T[i] == "step" && (O[i] == "halted" || O[i] == "failed")) bad = 1
        if (T[i] == "completion" && Q[i] > hs) { hs = Q[i]; hh = H[i] }
      }
      printf "%s\t%s\t%d\n", best, hh, bad
    }
  ' "$SCRATCH/records")
  if [ -z "$rec" ]; then
    set_pred review-converged fail 'no convergence record in this worktree names a reviewed head'
    return
  fi
  run=${rec%%$'\t'*}
  rh=${rec#*$'\t'}
  bad=${rh#*$'\t'}
  rh=${rh%%$'\t'*}
  if ! [[ $run =~ ^[0-9]{6}$ ]]; then
    set_pred review-converged fail 'the newest review record names no valid run'
    return
  fi
  if [ "$bad" != 0 ]; then
    set_pred review-converged fail "a review step halted or failed in run $run"
    return
  fi
  lim=$(/bin/sh "$SCRIPTS/step-record.sh" --worktree "$WT" lookup limited --head "$HEAD_SHA" 2>/dev/null)
  case $? in
    3) ;;
    0)
      lim=${lim%%$'\n'*}
      lim=${lim#record$'\t'}
      set_pred review-converged fail "an unretired limited record ends on ${HEAD_SHA:0:12} (${lim%%$'\t'*})"
      return
      ;;
    *)
      REVIEW_WHY=unread
      set_pred review-converged fail 'the step records could not be read'
      return
      ;;
  esac
  if ! [[ $rh =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] \
    || ! git merge-base --is-ancestor "$rh" "$HEAD_SHA" 2>/dev/null; then
    set_pred review-converged fail "the reviewed head of run $run is not in this branch's history"
    return
  fi
  for c in $(git rev-list "$rh..$HEAD_SHA" 2>/dev/null); do
    if [ "$FLIGHT" = 1 ]; then
      REVIEW_WHY=moved@$rh..$HEAD_SHA
      set_pred review-converged fail "the head has commits since the reviewed head ${rh:0:12}"
      return
    fi
    park_only "$c" || {
      set_pred review-converged fail "commits since the reviewed head ${rh:0:12} change more than the Awaiting-input section"
      return
    }
    n=$((n + 1))
  done
  set_pred review-converged pass "run $run converged on ${rh:0:12}; $n park-only commit(s) since"
}

# Judges the latest run of each check context (scripts/check-runs.jq, which
# pred_ci prepends), over a list rollup_whole has found whole. Takes
# --argjson ex and base_state. Whether a bot reviewed the head is
# bot_reviewed's, never this program's.
# shellcheck disable=SC2016
ROLLUP_JQ='
  if ((.statusCheckRollup // []) | type) != "array" then empty else
  [ (.statusCheckRollup // []) | latest_check_runs[]
    | select((.__typename == "StatusContext" and ((.context // "") as $n | any($ex[]; . == $n))) | not)
    | (.name // .context // "-" | tostring) as $n
    | if .__typename == "StatusContext" then
        (if .state == "SUCCESS" then "green" elif (.state == "PENDING" or .state == "EXPECTED") then "pending \($n)" else "failing" end)
      else
        (if .status != "COMPLETED" then "pending \($n)" elif .conclusion == "SUCCESS" then "green"
         elif (.conclusion == "NEUTRAL" or .conclusion == "SKIPPED") then "neutral" else "failing" end)
      end ] as $v
  | ([(.statusCheckRollup // []) | bypassed_check_runs[] | (.name // "-" | tostring)] | join(", ")) as $bypass
  | if any($v[]; . == "failing") then "failing"
    elif any($v[]; startswith("pending")) then
      "pending " + ([$v[] | select(startswith("pending ")) | ltrimstr("pending ")] | join(", "))
    elif any($v[]; . == "green") then "green \([$v[] | select(. == "green")] | length)|\($bypass)"
    else "none" end end'

# gh_read_secs: the per-read bound on a forge read inside the CI wait, the
# ready-guard's own (PLANWRIGHT_READY_GUARD_GH_TIMEOUT, default 10 seconds),
# so a stalled read is read again within the wait instead of holding it past
# its deadline.
gh_read_secs() {
  local secs=${PLANWRIGHT_READY_GUARD_GH_TIMEOUT:-10}
  case $secs in '' | *[!0-9]* | 0 | 0?*) secs=10 ;; esac
  [ "${#secs}" -le 4 ] || secs=10
  printf '%s' "$secs"
}

# bot_reviewed <pr view json> <starts>: whether scripts/bot-review.sh finds a
# bot review of the pinned head, asked over the checks first, so a review they
# show costs no further read, then with cubic's reviews. Runs started by a
# comment are never read here: their check is on no head of the pull request,
# and a flip waits for one that is. When not, BOT_WHY and BOT_ADVICE say why and
# what starts one, and BOT_READ is 1 once it read more than the checks. Only an
# exit 0 whose first line says reviewed is a review, as a broken install can
# exit 0 with nothing said.
BOT_WHY='' BOT_ADVICE='' BOT_READ=0
bot_reviewed() {
  local said rows="$SCRATCH/bot-review"
  BOT_WHY='' BOT_ADVICE='request a review (scripts/request-reviewer.sh)' BOT_READ=0
  { printf 'head\t%s\nrequire\tpr-agent\t%s\n' "$HEAD_SHA" "$2" \
    && printf '%s' "$1" | jq -r --argjson base_state "$BASE_STATE_CHECKS" "$CHECK_RUNS_JQ
bot_review_rows" 2>/dev/null; } >"$rows" || return 1
  if said=$(/bin/bash "$SCRIPTS/bot-review.sh" judge --evidence "$rows" 2>/dev/null) && [[ $said == reviewed$'\t'* ]]; then
    return 0
  fi
  BOT_READ=1
  /bin/bash "$SCRIPTS/bot-review.sh" read --repo '{owner}/{repo}' --pr "$PR" --head "$HEAD_SHA" \
    --only cubic --read-seconds "$(gh_read_secs)" >>"$rows" 2>/dev/null || return 1
  if said=$(/bin/bash "$SCRIPTS/bot-review.sh" judge --evidence "$rows" 2>/dev/null) && [[ $said == reviewed$'\t'* ]]; then
    return 0
  fi
  BOT_WHY=$(sanitize_printable "$(printf '%s\n' "$said" | awk -F '\t' '$1 == "unreviewed" { print $2; exit }')" '')
  said=$(printf '%s\n' "$said" | awk -F '\t' '$1 == "advice" { print $2; exit }')
  [ -z "$said" ] || BOT_ADVICE=$said
  return 1
}

# rollup_whole <pr view json> — whether its check list is the head's whole
# rollup. gh pages the rollup past 100 entries on current releases and stops
# at 100 on older ones, so a list of 100 or more is whole only when the
# forge's own count of the head's entries (scripts/rollup-total.sh, for
# the repository the view's url names) matches its length. The count read is
# bounded per read (gh_read_secs).
rollup_whole() {
  local n url repo total
  n=$(printf '%s' "$1" | jq -r '(.statusCheckRollup // []) | if type == "array" then length else 0 end' 2>/dev/null) || return 1
  case $n in '' | *[!0-9]*) return 1 ;; esac
  [ "$n" -ge 100 ] || return 0
  url=$(printf '%s' "$1" | jq -r '.url // ""' 2>/dev/null) || return 1
  repo=${url#https://github.com/}
  repo=${repo%/pull/*}
  case $url in "https://github.com/$repo/pull/"*) ;; *) return 1 ;; esac
  total=$(/bin/sh "$SCRIPTS/bounded-run.sh" -k 2 "$(gh_read_secs)" /bin/sh "$SCRIPTS/rollup-total.sh" "$repo" "$HEAD_SHA" 2>/dev/null </dev/null) || return 1
  [ "$total" = "$n" ]
}

# read_view: the pull request as pred_ci judges it.
read_view() { gh pr view "$PR" --json headRefOid,statusCheckRollup,labels,author,isCrossRepository,url 2>/dev/null; }

# rollup_verdict <pr view json>: ROLLUP_JQ's word on its checks, `truncated`
# for a list that is not the head's whole one, nothing when it cannot be read.
rollup_verdict() {
  if ! rollup_whole "$1"; then
    printf '%s\n' truncated
    return
  fi
  printf '%s' "$1" | jq -r --argjson ex "$EXCLUDED_CONTEXTS" --argjson base_state "$BASE_STATE_CHECKS" "$CHECK_RUNS_JQ
$ROLLUP_JQ" 2>/dev/null
}

# Set when the host keeps reporting another head: someone else moved the
# branch, so a park could not be pushed on top of it and none is attempted.
HEAD_MOVED=0
# The last rollup verdict's first word, for the core's shadow comparison.
CI_VERDICT=''

# view_head <pr view json>: the head it names, nothing when it names none.
view_head() { printf '%s' "$1" | jq -r '.headRefOid // empty' 2>/dev/null; }

# settle_head: pred_ci's raw names another head, its oid. Goes through the
# lag-tolerant re-read and leaves both at a fresh read when the host only
# lagged; 1 when the other head persists, a branch someone else moved.
settle_head() {
  pr_head_pinned
  case $? in
    0) raw=$(read_view) || raw='' ;;
    1)
      HEAD_MOVED=1 CI_VERDICT=''
      set_pred ci-rollup fail "the PR head is $(printf '%s' "${oid:0:12}" | tr -cd '0-9a-f'), not the pinned head ${HEAD_SHA:0:12}"
      return 1
      ;;
    *) ;; # unreadable: the stale read stands and the attempt counts as not settled
  esac
  oid=$(view_head "$raw") || oid=''
}

# verdict_after_review: pred_ci's verdict from a read made after the review's,
# as a check can turn red while that one is read. A read that settles nothing
# is made again a few times, so one failure does not refuse the head, and the
# checks read before the review never stand in for it. 1 as settle_head's.
verdict_after_review() {
  local i=0
  while [ "$i" -lt "$LOOKUP_ATTEMPTS" ]; do
    [ "$i" = 0 ] || nap
    i=$((i + 1))
    raw=$(read_view) || raw=''
    oid=$(view_head "$raw") || oid=''
    [ -z "$oid" ] || [ "$oid" = "$HEAD_SHA" ] || settle_head || return
    if [ "$oid" = "$HEAD_SHA" ]; then
      verdict=$(rollup_verdict "$raw") || verdict=''
    else
      verdict=${oid:+moved}
    fi
    case $verdict in '' | moved | truncated) ;; *) break ;; esac
  done
  return 0
}

pred_ci() {
  local i=0 raw oid verdict bypass greens last='the check rollup could not be read' deadline=$((SECONDS + WAIT_SECS)) bot=false file starts=-
  # The pinned head's own workflows decide, as the readiness check's do. Only
  # a clean no-match (exit 1) drops the wait: an unreadable tree keeps it.
  git grep -qE '^[^#]*pragent/pr-agent' "$HEAD_SHA" -- '.github/workflows/*.yml' 2>/dev/null
  if [ "$?" != 1 ]; then
    bot=true
    # Plain names, whatever the user's git settings, so each reads back.
    starts=$(git -c core.quotePath=false grep --no-color -lE '^[^#]*pragent/pr-agent' "$HEAD_SHA" -- '.github/workflows/*.yml' 2>/dev/null \
      | while IFS= read -r file; do git show "$file" 2>/dev/null; done \
      | /bin/bash "$SCRIPTS/bot-review.sh" starts 2>/dev/null) || starts=-
  fi
  # The read count bounds the wait, and so does the clock: every nap here ends
  # by the deadline. A re-read that naps on its own can overrun it by its
  # pauses, and a read of the bot-review evidence by that read's own bound.
  while :; do
    i=$((i + 1))
    raw=$(read_view) || raw=''
    if [ -n "$raw" ] && oid=$(view_head "$raw") && [ -n "$oid" ]; then
      [ "$oid" = "$HEAD_SHA" ] || settle_head || return
      if [ -z "$oid" ]; then
        verdict=''
      elif [ "$oid" != "$HEAD_SHA" ]; then
        verdict=moved
      else
        verdict=$(rollup_verdict "$raw") || verdict=''
        case $bot:$verdict in
          true:green\ * | true:none)
            if ! bot_reviewed "$raw" "$starts"; then
              verdict=unreviewed
            elif [ "$BOT_READ" = 1 ]; then
              verdict_after_review || return
            fi
            ;;
        esac
      fi
      CI_VERDICT=${verdict%% *}
      case $verdict in
        green\ *)
          # The verdict is `green <count>|<bypassed checks>`.
          bypass=${verdict#*|}
          greens=${verdict#green }
          greens=${greens%%|*}
          set_pred ci-rollup pass "$greens check(s) green on ${HEAD_SHA:0:12}${bypass:+; the operator bypasses at merge: $bypass}"
          return
          ;;
        failing)
          set_pred ci-rollup fail "a check failed on ${HEAD_SHA:0:12}"
          return
          ;;
        # A check registering between the two reads, or a failed count read,
        # clears on a later read, so it is waited on like an unread rollup.
        truncated) last="the check list on ${HEAD_SHA:0:12} could not be read whole (100 or more entries, and GitHub's count of them did not match or could not be read), so a check past the part read is unknown" ;;
        moved) last="the PR head did not settle on the pinned head ${HEAD_SHA:0:12}" ;;
        pending\ *) last="checks still pending: ${verdict#pending }" ;;
        # Waited on like a pending check: a request already made shows up.
        unreviewed) last="no PR-Agent run has finished on ${HEAD_SHA:0:12}${BOT_WHY:+ ($BOT_WHY)}; one started by a comment leaves no check there, so it does not count; $BOT_ADVICE on the draft and flip once its run finishes" ;;
        none) last='no check has reported a success' ;;
        *) last='the check rollup could not be read' ;;
      esac
    else
      last='the check rollup could not be read'
    fi
    [ "$i" -lt "$ATTEMPTS" ] || break
    if [ "$POLL" = 0 ]; then
      continue
    elif [ "$SECONDS" -ge "$deadline" ]; then
      break
    fi
    sleep "$((deadline - SECONDS < POLL ? deadline - SECONDS : POLL))"
  done
  set_pred ci-rollup fail "$last at the end of the ${WAIT_TEXT:-bounded} wait"
}

GUARD_REASON=''
pred_guard() {
  local payload out
  payload=$(jq -nc --arg c "gh pr ready $PR" --arg w "$WT" \
    '{tool_name:"Bash", tool_input:{command:$c}, cwd:$w}' 2>/dev/null) || payload=''
  if [ -z "$payload" ] || ! out=$(printf '%s' "$payload" | /bin/bash "$SCRIPTS/ready-guard.sh" bash 2>/dev/null); then
    set_pred ready-guard fail 'the ready-guard could not run'
    return
  fi
  if [ -z "$(printf '%s' "$out" | tr -d '[:space:]')" ]; then
    set_pred ready-guard pass 'currency and mergeability check passed'
  else
    GUARD_REASON=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null)
    set_pred ready-guard fail 'the currency and mergeability check refused'
  fi
}

# read_handin — 0 when the handed-in record is for HEAD_SHA and passes all.
read_handin() {
  [ -f "$HANDIN" ] && [ ! -L "$HANDIN" ] || return 1
  awk -F '\t' -v h="$HEAD_SHA" -v flight="$FLIGHT" '
    $1 == "head" { head = ($2 == h) ; seen = 1; next }
    $1 == "pred" && NF >= 3 {
      if ($3 != "pass" && !(flight == 1 && $2 == "awaiting-input" && $3 == "skip")) bad = 1
      n[$2] = 1
      next
    }
    { bad = 1 }
    END {
      if (!seen || !head || bad) exit 1
      if (!("ci-rollup" in n) || !("review-converged" in n) || !("ready-guard" in n) || !("awaiting-input" in n)) exit 1
    }
  ' "$HANDIN" || return 1
}

# A valid hand-in skips only the CI *wait*: every predicate is still checked
# on the current head, the rollup by one read with no polling, so a forged or
# stale hand-in can never stand in for host-side evidence.
evaluate_all() {
  evaluate_shell
  pred_core
  # On stderr, so evaluate's record on stdout stays a record.
  local line
  while IFS= read -r line; do
    [ -z "$line" ] || printf 'ready-flip: readiness defect: %s\n' "$(sanitize_printable "$line" '?')" >&2
  done <<<"$CORE_DEFECTS"
  [ "$(pred_result core-readiness)" != fail ] \
    || printf 'ready-flip: core-readiness: %s\n' "$(pred_evidence core-readiness)" >&2
}

pred_evidence() {
  local i=0
  while [ "$i" -lt "${#P_NAME[@]}" ]; do
    [ "${P_NAME[$i]}" != "$1" ] || {
      printf '%s' "${P_EVD[$i]}"
      return
    }
    i=$((i + 1))
  done
}

# pred_result <name> — a predicate's result, empty when it was not set.
pred_result() {
  local i=0
  while [ "$i" -lt "${#P_NAME[@]}" ]; do
    [ "${P_NAME[$i]}" != "$1" ] || {
      printf '%s' "${P_RES[$i]}"
      return
    }
    i=$((i + 1))
  done
}

# ci_field <CI_VERDICT>: the rollup as the core's ci field, empty for one that
# was not read. A missing PR-Agent run is the shell's own rule, not the core's.
ci_field() {
  case $1 in
    green | unreviewed) printf 'pass' ;;
    failing | pending | none) printf 'fail' ;;
  esac
}

# ask_core <cadence> <ci> [--reread]: the core's answer, an empty result not
# sent. Never barred from fetching, whatever the caller inherited: the
# launcher fetches only with no verified core on the host, the one case the
# store, and a live switch in it, cannot otherwise be read.
ask_core() {
  local args=()
  [ -z "$1" ] || args+=(--field "cadence=$1")
  [ -z "$2" ] || args+=(--field "ci=$2")
  [ -z "${3:-}" ] || args+=("$3")
  unset PLANWRIGHT_CORE_NO_FETCH
  "$SCRIPTS/../libexec/planwright" readiness judge --repo "$REPO_SLUG" --pr "$PR" ${args[@]+"${args[@]}"} 2>"$SCRATCH/core.err" </dev/null
}

# reread_ci: the rollup read once more, as the ci field, or `moved` when the
# pull request is on another head by now. It runs in a subshell of its caller,
# so no predicate of the evaluation changes.
reread_ci() {
  CI_VERDICT='' HEAD_MOVED=0 ATTEMPTS=1 POLL=0
  pred_ci
  if [ "$HEAD_MOVED" = 1 ]; then printf 'moved'; else ci_field "$CI_VERDICT"; fi
}

# pred_core — the core's readiness computation, asked with the shell's own
# results on the fields both judge. While it has never decided in this
# checkout (no mark under the git directory) nothing it answers short of a
# live verdict counts; once it has, or its mark cannot be looked for, a call
# that cannot run is a failure.
CORE_DEFECTS=''
pred_core() {
  local common mark=0 out rc cadence ci='' first verdict cond why fresh
  common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=''
  # Any entry is the mark, a dangling link included, as the core reads it,
  # and a mark directory that cannot be searched may hold one.
  if [ -n "$common" ] && { [ -e "$common/planwright-core/readiness-live" ] || [ -L "$common/planwright-core/readiness-live" ] \
    || { [ -d "$common/planwright-core" ] && [ ! -x "$common/planwright-core" ]; }; }; then
    mark=1
  fi
  cadence=$(pred_result review-converged)
  case $REVIEW_WHY in unread) cadence='' ;; moved@*) cadence=$REVIEW_WHY ;; esac
  [ "$(pred_result ci-rollup)" = skip ] || ci=$(ci_field "$CI_VERDICT")
  out='' rc=1
  if [ -n "$REPO_SLUG" ] && [ -x "$SCRIPTS/../libexec/planwright" ]; then
    out=$(ask_core "$cadence" "$ci" ${ci:+--reread})
    rc=$?
    # A core that knows neither the flag nor a moved cadence refuses the call
    # as a usage error before it reads its switch, which may be live: it is
    # asked again in the form every core with this verb knows.
    case $rc:$ci:$cadence in
      2:?*:* | 2::moved@*)
        case $cadence in moved@*) cadence=fail ;; esac
        out=$(ask_core "$cadence" "$ci")
        rc=$?
        ;;
    esac
  fi
  first=${out%%$'\n'*}
  if [ "$rc" = 0 ] && [ "$first" = "switch"$'\t'"off" ]; then
    # A check that finished between the two reads is no difference, so the
    # core compares a second reading, and none once the head has moved. The
    # switch was read as off, so whatever this call answers decides nothing.
    if [ "$out" = "$first"$'\n'"again"$'\t'"ci" ]; then
      fresh=$(reread_ci 2>/dev/null)
      [ "$fresh" = moved ] || (ask_core "$cadence" "${fresh:-$ci}") >/dev/null
    fi
    return
  fi
  if [ "$rc" != 0 ] || [ "$first" != "switch"$'\t'"live" ]; then
    [ "$mark" = 0 ] || set_pred core-readiness fail 'the core readiness computation decided in this checkout before, or its mark cannot be looked for, and could not run now'
    return
  fi
  verdict=$(printf '%s\n' "$out" | awk -F '\t' '$1 == "verdict" { print $2 "\t" $4; exit }')
  CORE_DEFECTS=$(printf '%s\n' "$out" | awk -F '\t' '$1 == "defect" { print $2 ": " $3 }')
  cond=$(printf '%s\n' "$out" | awk -F '\t' '$1 == "cond" && $3 == "fail" { s = s (s == "" ? "" : ", ") $2 } END { print s }')
  # A computation that could not run names no head; its reason leads.
  why=$(printf '%s\n' "$out" | awk -F '\t' '$1 == "cond" && $2 == "core" && $3 == "fail" { print $4; exit }')
  if [ -n "$why" ]; then
    set_pred core-readiness fail "the core could not judge ${HEAD_SHA:0:12}: $(sanitize_printable "$why" '?')"
  elif [ "${verdict#*$'\t'}" != "$HEAD_SHA" ]; then
    set_pred core-readiness fail "the core judged another head than ${HEAD_SHA:0:12}"
  elif [ "${verdict%%$'\t'*}" = ready ]; then
    set_pred core-readiness pass "the core judged ${HEAD_SHA:0:12} ready"
  else
    set_pred core-readiness fail "the core judged ${HEAD_SHA:0:12} not ready: $(sanitize_printable "${cond:-no condition named}" '?')"
  fi
}

evaluate_shell() {
  local reuse=0 attempts=$ATTEMPTS poll=$POLL
  if [ -n "$HANDIN" ]; then
    if read_handin; then
      reuse=1
    else
      say "the handed-in preconditions are not for head ${HEAD_SHA:0:12}; evaluating afresh"
    fi
  fi
  pred_awaiting
  pred_review
  if [ -n "$(failed_preds)" ]; then
    set_pred ci-rollup skip 'not read: a local precondition failed'
    set_pred ready-guard skip 'not run: a local precondition failed'
    return
  fi
  if [ "$reuse" = 1 ]; then
    ATTEMPTS=1 POLL=0
    pred_ci
    ATTEMPTS=$attempts POLL=$poll
  else
    pred_ci
  fi
  if [ -n "$(failed_preds)" ]; then
    set_pred ready-guard skip 'not run: the check rollup is not green'
    return
  fi
  pred_guard
}

# park <predicates> — write the parking segment; 0 written, 1 not.
park() {
  local seg="$LEAD $1 failed on ${HEAD_SHA:0:12}"
  tasks_clean || {
    COMMIT_ERR="$TASKS has uncommitted changes"
    return 1
  }
  edit_tasks "$TASKS" "$seg" "${BASE_BULLETS:-}" >"$SCRATCH/tasks.new"
  case $? in
    0) ;;
    3)
      COMMIT_ERR="$TASKS has no ## Awaiting input section"
      return 1
      ;;
    4) return 0 ;;
    *)
      COMMIT_ERR='tasks.md could not be parsed'
      return 1
      ;;
  esac
  write_tasks || return 1
  commit_tasks "chore($SPEC_NAME): park the ready-flip of $(unit_label)"
}

# pr_head_pinned — 0 when the host reports the pinned head for the PR, 1 when
# every read reports another (a host lagging a push settles within a few
# reads), 2 when none could be read.
pr_head_pinned() {
  local i=0 oid seen=0
  while [ "$i" -lt "$LOOKUP_ATTEMPTS" ]; do
    i=$((i + 1))
    oid=$(gh pr view "$PR" --json headRefOid --jq .headRefOid 2>/dev/null) || oid=''
    if [ -n "$oid" ]; then
      [ "$oid" != "$HEAD_SHA" ] || return 0
      seen=1
    fi
    [ "$i" -ge "$LOOKUP_ATTEMPTS" ] || nap
  done
  [ "$seen" = 1 ] && return 1
  return 2
}

# not_pinned_text <pr_head_pinned status> — the handoff and comment wording.
not_pinned_text() {
  if [ "$1" = 1 ]; then echo 'the PR head moved off the checked head'; else echo 'the PR head could not be re-read'; fi
}

park_and_exit() { # <predicates>
  if [ "$HEAD_MOVED" = 1 ]; then
    say "not flipped: $1 failed on ${HEAD_SHA:0:12} because someone else moved the branch; no park was written, since it could not be pushed on top. Sync the branch and re-run."
    exit 5
  fi
  if [ "$FLIGHT" = 1 ]; then
    say "not flipped: $1 failed on ${HEAD_SHA:0:12}; a flight keeps no ledger, so nothing was parked"
    [ -z "$GUARD_REASON" ] || say "ready-guard: $(sanitize_printable "$GUARD_REASON")"
    exit 4
  fi
  if park "$1"; then
    say "not flipped: $1 failed on ${HEAD_SHA:0:12}; parked under ## Awaiting input in $TASKS"
    [ -z "$GUARD_REASON" ] || say "ready-guard: $(sanitize_printable "$GUARD_REASON")"
    exit 4
  fi
  say "not flipped: $1 failed on ${HEAD_SHA:0:12}, and the park was not written: $COMMIT_ERR"
  [ -z "$GUARD_REASON" ] || say "ready-guard: $(sanitize_printable "$GUARD_REASON")"
  exit 5
}

print_record() {
  local i=0
  printf 'head\t%s\n' "$HEAD_SHA"
  while [ "$i" -lt "${#P_NAME[@]}" ]; do
    printf 'pred\t%s\t%s\t%s\n' "${P_NAME[$i]}" "${P_RES[$i]}" "${P_EVD[$i]}"
    i=$((i + 1))
  done
}

# The backticks below are markdown for the PR comment, never expansions.
# shellcheck disable=SC2016
record_body() { # <policy knob> <value>
  local i=0
  printf '<!-- planwright:ready-flip -->\n'
  printf '**Ready-flip record.** `%s` is `%s`; flipping head `%s` once every precondition below held on it.\n\n' "$1" "$2" "$HEAD_SHA"
  printf '| Precondition | Result | Evidence |\n| --- | --- | --- |\n'
  while [ "$i" -lt "${#P_NAME[@]}" ]; do
    printf '| %s | %s | %s |\n' "${P_NAME[$i]}" "${P_RES[$i]}" "$(printf '%s' "${P_EVD[$i]}" | tr '|' '/')"
    i=$((i + 1))
  done
}

# --- the modes -----------------------------------------------------------------

if [ "$MODE" = reconcile ]; then
  reconcile || refuse "the Awaiting-input section could not be reconciled: $COMMIT_ERR"
  say "reconciled; head $(git rev-parse HEAD)"
  exit 0
fi

if [ "$MODE" = awaiting ] || [ "$MODE" = park ]; then
  PR_BASE=$BASE_ARG
  HEAD_SHA=$(git rev-parse HEAD) || refuse 'HEAD does not resolve'
  if [ "$MODE" = awaiting ]; then
    pred_awaiting
    print_record | grep '^pred'
    [ -z "$(failed_preds)" ] || exit 4
    exit 0
  fi
  # Only for the base's bullets, which the park composes with: a base that
  # cannot be read would let the park drop a bullet the base carries.
  pred_awaiting
  [ "$BASE_UNREAD" = 0 ] || refuse "the base $BASE_ARG could not be read, so a park could not compose with its Awaiting-input bullets"
  park "$REASON" || {
    say "not parked: $COMMIT_ERR"
    exit 5
  }
  say "parked: $REASON failed on ${HEAD_SHA:0:12}, under ## Awaiting input in $TASKS"
  exit 4
fi

POLICY='' KNOB=ready_flip_policy WANT=unit-owner
[ "$FOR_MERGE" = 0 ] || KNOB=merge_policy WANT=policy-class
if [ "$MODE" = flip ]; then
  POLICY=$(/bin/sh "$SCRIPTS/resolve-policy-knob.sh" "$KNOB" 2>/dev/null) \
    || refuse "$KNOB could not be resolved, so the flip is refused"
  if [ "$POLICY" != "$WANT" ]; then
    if [ "$FOR_MERGE" = 1 ]; then
      say "skipped: merge_policy is $(sanitize_printable "$POLICY" '?'), so no merge-helper flip runs; the operator's approval act merges this PR"
    else
      say "skipped: ready_flip_policy is $(sanitize_printable "$POLICY" '?'), so a person marks this PR ready"
    fi
    exit 3
  fi
fi

if ! command -v gh >/dev/null 2>&1; then
  say 'skipped: gh is not installed, so no pull request can be read'
  exit 3
fi
command -v jq >/dev/null 2>&1 || refuse 'jq is required to read the host answers'
read_wait || refuse 'ready_flip_ci_wait could not be resolved'

lookup_pr
case $? in
  0) ;;
  3) exit 3 ;;
  *)
    HEAD_SHA=$(git rev-parse HEAD)
    [ "$MODE" = flip ] || refuse 'the pull request could not be read'
    park_and_exit pr-lookup
    ;;
esac

reconcile || refuse "the Awaiting-input section could not be reconciled: $COMMIT_ERR"
HEAD_SHA=$(git rev-parse HEAD)
if [ -n "$EXPECT" ] && [ "$EXPECT" != "$HEAD_SHA" ]; then
  refuse "reconciling left head ${HEAD_SHA:0:12}, not the expected ${EXPECT:0:12}"
fi

evaluate_all
FAILED=$(failed_preds)

if [ "$MODE" = evaluate ]; then
  if [ -n "$OUTF" ]; then
    print_record >"$OUTF" || refuse 'the precondition record could not be written'
  else
    print_record
  fi
  [ -z "$FAILED" ] || exit 4
  exit 0
fi

[ -z "$FAILED" ] || park_and_exit "$FAILED"

pr_head_pinned
pin=$?
if [ "$pin" != 0 ]; then
  [ "$pin" != 1 ] || HEAD_MOVED=1
  park_and_exit head-check
fi
record_body "$KNOB" "$POLICY" >"$SCRATCH/record.md"
gh pr comment "$PR" --body-file "$SCRATCH/record.md" >/dev/null 2>&1 || park_and_exit record-write
pr_head_pinned
pin=$?
if [ "$pin" = 0 ]; then
  gh pr ready "$PR" >/dev/null 2>&1
  rc=$?
  why="gh exit $rc"
else
  rc=1
  why=$(not_pinned_text "$pin")
  [ "$pin" != 1 ] || HEAD_MOVED=1
fi
if [ "$rc" = 0 ]; then
  say "flipped PR #$PR ready at $HEAD_SHA"
  exit 0
fi
# The record already claims the flip, so the follow-up says what became of it.
outcome=5
if [ "$HEAD_MOVED" = 1 ]; then
  parked='no park was written, since the branch moved under it; sync the branch and re-run'
elif [ "$FLIGHT" = 1 ]; then
  outcome=4
  parked='a flight keeps no ledger, so nothing was parked'
elif park flip-call; then
  outcome=4
  # shellcheck disable=SC2016 # markdown backticks for the comment
  parked='the flip is parked under `## Awaiting input`'
else
  parked="the park could not be written either ($COMMIT_ERR)"
fi
printf '**Ready-flip follow-up.** The flip was not made after the record above (%s), so PR #%s stays draft; %s.\n' \
  "$why" "$PR" "$parked" >"$SCRATCH/follow.md"
gh pr comment "$PR" --body-file "$SCRATCH/follow.md" >/dev/null 2>&1 \
  || say 'the follow-up comment could not be written either'
say "not flipped after the record ($why); $parked"
exit "$outcome"
