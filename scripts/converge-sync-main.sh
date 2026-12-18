#!/usr/bin/env bash
# converge-sync-main.sh — merge `origin/main` into the current worker branch,
# once at the top of each `/execute-task` convergence pass, so the head the
# convergence steps verify is `main`-current (a stacked PR's worker passes
# --base to sync the base branch its launch record names instead)
# (merge-currency-guard Task 3; D-4; REQ-B1.1, REQ-B1.2, REQ-B1.3, REQ-B1.6,
# REQ-D1.3, REQ-K1.1).
#
# WHEN IT MERGES (REQ-B1.7, REQ-B1.8, D-12). The `converge_sync_main` knob
# picks the mode. `always` merges whenever `origin/main` moved. `on-need`, the
# shipped default, fetches and merges only on a need: the branch conflicts with
# the fetched `origin/main` (probed with `git merge-tree --write-tree`, which
# touches no working tree, index or ref, so a probe that cannot run or answer
# merges rather than skips), the caller passes `--need <reason>`, or
# `ready_guard_behind_base` is `refuse`. With none it merges nothing, leaves
# the head and prints a skip record. Being behind is not itself a need.
#
# NOT the head `/execute-task`'s own full-CI step ran on: that step runs before
# the Convergence section this sync opens, and the skill has no loop that
# re-runs it afterwards. The merged head is covered by whatever wider-suite runs
# the convergence steps perform, so a pass that applies no fix can leave it with
# no suite run at all. That gap is a known contract drift against D-4's premise,
# recorded for the spec owner in the 2026-08-26 `converge-sync-ci-ordering`
# observation rather than decided here.
#
# Why this exists as a script and not as skill prose: REQ-B1.5. `/execute-task`
# invokes it in one line, its instruction body does not grow a paragraph, and
# the mechanism stays testable in isolation.
#
# WHAT IT MAY NOT DO. `git pull` is forbidden outright (REQ-B1.2): a global
# `branch.autosetuprebase=always` silently rewrites it into a rebase, and
# rebase — like amend, squash, and force-push — rewrites published history
# (doctrine/human-gates.md, The floor) and breaks the content anchor
# (doctrine/spec-format.md). So the sync is always an
# explicit fetch followed by an explicit merge, and `merge.ff` is pinned to its
# default at the call site so an ambient `merge.ff=only` cannot turn a routine
# non-fast-forward sync into a failure that looks like a conflict.
#
# WHAT IT LEAVES BEHIND ON FAILURE. Every non-zero path leaves a tree the next
# invocation can retry from unchanged (REQ-B1.3): the dirty-tree and
# fetch-failure paths never start a merge, and the conflict path aborts the one
# it started. That is what makes the caller's halt-and-resume idempotent rather
# than wedged on a lingering MERGE_HEAD. The exceptions are an abort that
# itself fails, which gets its own reason precisely because it is the one state
# a resume cannot assume is clean, and a conflict under `resolve`, left on
# purpose for the worker (see POLICY).
#
# WHY EACH FAILURE GETS ITS OWN REASON (REQ-B1.6, REQ-K1.1). The caller halts
# the unit to `Awaiting input` with whatever this prints, and the three causes
# need three different human actions: an unreachable remote is retried, a
# conflict is resolved by landing `origin/main`, a dirty tree is committed or
# discarded first. Collapsing any of them into a misreported "merge conflict"
# sends the human after the wrong thing.
#
# POLICY (human-gates D-7; REQ-E1.1, REQ-E1.2). The script is a spelling of
# the base-merge act the policy guard governs on `git merge` and `git pull`,
# which the guard cannot see inside a script, so it makes these checks itself:
# the knobs are read from the repository's primary checkout (a worker's edit to
# its own overlay governs nothing until it merges); the target must be on a
# unit branch outside the protected set, or on a spec's amendment branch
# (planwright/<spec>/amendment-<n>) the session's launch names, in a linked
# worktree (amendment_named); and that branch must be the session's
# (the branch at CLAUDE_PROJECT_DIR, else at the caller's own directory, when
# that directory belongs to the same repository). Unlike the guard, which
# takes the remote's default branch as the base, the source stays the literal
# `origin main` (see the fetch below). `worker_base_merge: deny` skips the
# merge, the operator syncing instead; being behind the base is not itself a
# reason to halt a unit, so the skip is a success. `worker_merge_conflict_policy`
# decides a conflict: `halt` aborts as below; `resolve` leaves the conflicted
# merge for the worker, and `--commit-resolution` then commits it stamped with
# the sign-off trailer and a `Base-merge resolution:` body line the checklist
# renders as the PR-body flag. `--commit-resolution` commits only the merge
# this script left, while both knobs still allow it, and only with conflicted
# paths changed: the fetched commit and the index's other merged entries are
# recorded in the git dir at the conflict and checked again at the commit.
# `--commit-merge` commits only a clean merge of the fetched base's tip in
# progress that no resolve-mode sync left, while `worker_base_merge` allows it.
#
# Usage: converge-sync-main.sh [--need <reason>] [--base <branch>] [<repo-dir>]
#                                                (default: the current directory)
#        --base <branch> syncs a stacked PR's base branch instead of main: only the
#        branch this session's launch record (stack_base, scripts/worker-session-record.sh)
#        names, else exit 2
#        converge-sync-main.sh [--base <branch>] --commit-resolution <spec>/<id>
#          [--commit-resolution <spec>/<id> ...] [<repo-dir>]
#        (the same --base the conflicted sync was given)
#        converge-sync-main.sh [--base <branch>] --commit-merge [<repo-dir>]
#        commits the clean `git merge --no-commit --no-ff origin/<base>` a
#        worker made, as the sync commits its own (base content kept, below)
#
# BASE CONTENT KEPT. Every merge commit this script makes or commits (its own,
# a resolution, a --commit-merge) carries each file whose merge result is the
# base's own version (one the branch did not also change) exactly as the base
# has it, though the repository's commit hooks still run, or parks (13) with
# the commit as the hooks left it: see keep_base.
#
# Output: tagged TSV records on stdout, a record's message (where it has one)
# last and meant for a human:
#   sync<TAB><up-to-date|fast-forward|merged|denied><TAB><head-sha>
#   sync<TAB>skipped<TAB><head-sha><TAB><msg>   on-need, no need held: nothing
#                                       merged, exit 0; the message names how
#                                       far behind and why no need held
#   need<TAB><conflict|recorded|ready-guard|probe-failed><TAB><text>
#                                       the need that made an on-need sync
#                                       merge; a recorded need's text is the
#                                       caller's, one printable line
#   park<TAB><reason><TAB><message>     the unit parks under Awaiting input
#                                       with this message (exits 3-6, 9 and
#                                       13, and exit 11 for a quoted name)
#   repair<TAB>abort-failed<TAB><msg>   no park: the tree needs hand repair
#   resolve<TAB><target-sha><TAB><msg>  the conflict is left for the worker;
#                                       the message names the paths and step
#   resolution<TAB><head-sha><TAB><PS-id>
#   kept<TAB><head-sha><TAB><msg>       before the sync or resolution record:
#                                       the hooks rewrote files the base
#                                       brought, and the commit was replaced
#                                       with them put back; the message names
#                                       them
# Failures also print `converge-sync-main: <reason>: <message>` on stderr.
#
# Exit codes:
#   0  synced (already current, fast-forwarded, merged, skipped for want of a
#      need, or denied by policy), or the resolution or merge committed
#   2  usage — bad arguments, a target that is not a git work tree, a --base
#      the session's launch record does not name for this branch, or a
#      missing `git`/`tr` or sibling script, a HEAD that cannot be read before
#      the merge, or a git whose merge-tree cannot check a --commit-merge
#      (reason `environment`)
#   3  dirty-tree — tracked-file changes, or a merge/rebase/cherry-pick already
#      in progress; no fetch is attempted
#   4  fetch-failed — `git fetch origin main` (with --base, the named base)
#      failed (unreachable remote, no `origin`, no such branch on the
#      remote, auth failure), or an ssh command
#      refused before the fetch for quoting or escaping up to its binary
#   5  merge-conflict — an unresolvable merge under `halt`, aborted; the tree
#      is clean
#   6  merge-failed — a merge refused for a non-conflict reason (an untracked
#      file in the way, a config refusal); aborted if it had started
#   7  abort-failed — the merge failed AND `git merge --abort` failed; the tree
#      is NOT clean and a resume must not assume it is
#   8  merge-conflict-left — a conflict under `resolve`, left in progress for
#      the worker to resolve and commit with --commit-resolution
#   9  policy-unreadable — a knob or the protected set could not be read; no
#      fetch is attempted
#   10 off-branch — a detached HEAD, a branch that is neither a unit branch
#      nor an amendment branch the session's launch names, or is protected,
#      or one that is not the session's; nothing is touched
#   11 resolution-refused — --commit-resolution with no resolve-mode merge of
#      this script's in progress, a recorded source origin/main does not
#      contain, either knob no longer allowing it, an unmerged path, a leftover
#      conflict marker, or a staged change outside the conflicted paths;
#      nothing is committed. A conflicted name git still quotes is refused
#      with a park record, since only a human can resolve it
#   12 resolution-failed — stamping or committing the resolution failed; the
#      merge is left in progress
#   11 merge-commit-refused — --commit-merge with no merge in progress, one
#      joining other than the fetched base's tip alone, a merge a
#      resolve-mode sync left, worker_base_merge deny, a conflict, an unstaged
#      change, or an index other than what the merge yields; nothing committed
#   12 merge-commit-failed — the --commit-merge commit failed (a hook refused
#      it); the merge is left in progress
#   13 base-keep-failed — the merge is committed, but files the base brought
#      that the hooks rewrote could not be checked or put back, or a hook
#      moved HEAD past the merge commit (park record, git's first error line)
#
# Portable bash 3.2 / BSD tooling; no fish/mise/tmux dependency (REQ-K1.5).
# No LLM and no model/API call anywhere in the decision path (REQ-D1.4): the
# logic is deterministic shell over local git state and one fetch.
set -u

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
unset CDPATH
# Every check below reads the repository at the target directory, never one an
# inherited selector names.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_NAMESPACE GIT_PREFIX

# A headless worker that hits a credential prompt would hang the whole
# convergence loop with no output. Failing the fetch fast, with a reason the
# caller can act on, is the better of the two. Credential helpers still work;
# only interactive terminal prompting is disabled.
GIT_TERMINAL_PROMPT=0
export GIT_TERMINAL_PROMPT

# die <exit-code> <reason> <message> — the single failure surface. The reason
# token is what the caller greps for and what keeps the causes distinct
# (REQ-B1.6); the message is what a human reads (REQ-K1.1).
# printf, not echo: git's own stderr rides these messages and can carry
# backslashes, which some echo implementations would interpret.
die() {
  printf 'converge-sync-main: %s: %s\n' "$2" "$3" >&2
  exit "$1"
}

# park <exit-code> <reason> <message> — a failure the caller parks the unit on,
# with the message as the parking text. The record is one line of three
# fields, so a tab in the message becomes a space.
park() {
  printf 'park\t%s\t%s\n' "$2" "$(printf '%s' "$3" | tr '\t\n' '  ')"
  die "$@"
}

# scrub — strip control bytes from anything git or the filesystem hands back
# before it reaches a terminal, so a hostile branch name or path cannot smuggle
# escape sequences into the caller's output. TAB and LF are the only C0 bytes
# kept, because the output format is built from them; every other one goes,
# carriage return included — it needs no escape byte to overwrite the rendered
# line and forge a different message on top of a real one.
scrub() {
  tr -d '\000-\010\013-\037\177'
}

# Scratch files and directories, removed on every exit, a park's included.
scratch_paths=()
trap 'rm -rf ${scratch_paths[@]+"${scratch_paths[@]}"}' EXIT

USAGE='usage: converge-sync-main.sh [--need <reason>] [--base <branch>] [--commit-resolution <spec>/<id> ... | --commit-merge] [<repo-dir>]'
mode=sync
task_refs=()
need_arg=''
base_arg=''
while [ "$#" -gt 0 ]; do
  case $1 in
    --need)
      [ "$#" -ge 2 ] || die 2 usage "--need needs a reason; $USAGE"
      need_arg=$2
      shift 2
      ;;
    --base)
      [ "$#" -ge 2 ] && [ -n "$2" ] || die 2 usage "--base needs a branch name; $USAGE"
      [ -z "$base_arg" ] || die 2 usage "--base is given once; $USAGE"
      base_arg=$2
      shift 2
      ;;
    --commit-resolution)
      [ "$#" -ge 2 ] || die 2 usage "--commit-resolution needs a <spec>/<id>; $USAGE"
      [ "$mode" != merge-commit ] || die 2 usage "--commit-merge and --commit-resolution are exclusive; $USAGE"
      mode=commit
      task_refs[${#task_refs[@]}]=$2
      shift 2
      ;;
    --commit-merge)
      [ "$mode" != commit ] || die 2 usage "--commit-merge and --commit-resolution are exclusive; $USAGE"
      mode=merge-commit
      shift
      ;;
    --)
      shift
      break
      ;;
    -*) die 2 usage "unknown option; $USAGE" ;;
    *) break ;;
  esac
done
if [ "$#" -gt 1 ]; then
  die 2 usage "too many arguments; $USAGE"
fi

# Probe the binaries before anything reads git state. Without this an absent
# `git` surfaces through the work-tree check below as "not a git work tree",
# which sends the human to inspect a directory that is fine; and an absent `tr`
# empties `scrub`'s output, dropping the path out of the very message meant to
# identify the problem. `die` is safe to use even here: it is printf and exit,
# and reaches for neither of the binaries being probed.
for bin in git tr; do
  command -v "$bin" >/dev/null 2>&1 \
    || die 2 environment "$bin is not on PATH; the sync cannot run"
done

# The target is echoed back in two failure messages, so it gets the same
# newline collapse the git-stderr paths below use: a message a human reads on a
# halt is one line, whatever the path it names contains.
repo="${1:-.}"
repo_shown=$(printf '%s' "$repo" | tr '\n' ' ' | scrub)
[ -d "$repo" ] || die 2 usage "target directory not found: $repo_shown"

# `--is-inside-work-tree` prints `false` inside a bare repo's git dir, where
# there is nothing to merge into, so the value is checked rather than just the
# exit status.
inside=$(git -C "$repo" rev-parse --is-inside-work-tree 2>/dev/null || true)
[ "$inside" = true ] \
  || die 2 usage "not a git work tree: $repo_shown"
# Every path below is read from the top level, whatever directory was named.
repo=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null) && [ -n "$repo" ] \
  || die 2 usage "the top level of the work tree at $repo_shown could not be read"

# --- policy: the branch and the knobs, before anything is fetched -----------

# Absolute, because the siblings run after a `cd` into another checkout, where
# a relative path would name that checkout's copies.
script_dir=$(cd -- "$(dirname -- "$0")" 2>/dev/null && pwd -P) \
  || die 2 environment "the directory holding this script could not be resolved"
for sib in resolve-policy-knob.sh protected-branch.sh planwright-commit-trailers.sh echo-safety.sh; do
  [ -f "$script_dir/$sib" ] && [ -r "$script_dir/$sib" ] \
    || die 2 environment "$sib is missing beside this script (broken install)"
done
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh"

# The trailer helper owns the task-ref grammar; a dry stamp checks it before
# anything else runs.
if [ "${#task_refs[@]}" -gt 0 ]; then
  printf 'probe\n' | /bin/sh "$script_dir/planwright-commit-trailers.sh" "${task_refs[@]}" >/dev/null 2>&1 \
    || die 2 usage "--commit-resolution takes <spec>/<id>, and one given is malformed; $USAGE"
fi

common_dir() { # <dir> — the absolute git common dir, or empty
  git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true
}
common=$(common_dir "$repo")
case $common in
  /*/.git) policy_root=${common%/.git} ;;
  *) park 9 policy-unreadable "the primary checkout of this repository could not be found from its git common dir, and the policy is read only there" ;;
esac

# read_knob <knob> <legal...> — sets KNOB, or parks.
read_knob() {
  local k=$1 v legal
  shift
  v=$(cd -- "$policy_root" && PLANWRIGHT_REPO_ROOT=$policy_root /bin/sh "$script_dir/resolve-policy-knob.sh" "$k" </dev/null) \
    || park 9 policy-unreadable "the policy knob $k could not be resolved, so the base sync does not run; repair the value, then resume"
  for legal in "$@"; do
    if [ "$v" = "$legal" ]; then
      KNOB=$v
      return 0
    fi
  done
  park 9 policy-unreadable "the policy knob $k resolved to a value this script does not recognize; set it to one of: $*"
}

# path_list <names> — newline-separated names as one scrubbed line ending in a
# space, ten at most.
path_list() {
  local n
  n=$(printf '%s\n' "$1" | grep -c . || true)
  printf '%s\n' "$1" | head -10 | tr '\n' ' ' | scrub
  [ "$n" -le 10 ] || printf '(and %s more) ' "$((n - 10))"
}

# The launchers' unit-branch grammar, flight names carrying their id. The
# policy guard also admits an id-less flight name, but keep this one narrow:
# the guard does not screen this script's caller by tier, so widening it here
# would widen what a tower could sync.
is_unit_branch() {
  local re_task='^planwright/[a-z0-9][a-z0-9-]*/task-[0-9]+[a-z]?(\.[0-9]+[a-z]?)?(-[0-9]+[a-z]?(\.[0-9]+[a-z]?)?)?$'
  local re_flight='^planwright/flight/[a-z0-9][a-z0-9-]*-[0-9a-f]{8}$'
  case $1 in planwright/flight/task-*) return 1 ;; esac
  [[ $1 =~ $re_task ]] || [[ $1 =~ $re_flight ]]
}

# read_record — the session's launch-time record (never live config, which the
# worker can change): this user's own regular file of at most 4096 bytes (the
# bound every record reader shares, MAX_RECORD_SIZE in
# scripts/worker-session-record.sh), outside the worktree. Sets rec_unit,
# rec_base and rec_spec to its unit_branch, stack_base and spec_branch values,
# rec_dup when one of the first two repeats and rec_spec_dup when the third
# does; an unusable record sets none.
read_record() {
  local rec=${PLANWRIGHT_WORKER_SESSION_RECORD:-} rec_top rec_dir rec_size rline rec_seen=" "
  rec_unit='' rec_base='' rec_spec='' rec_dup='' rec_spec_dup=''
  rec_top=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null || true)
  [ -n "$rec_top" ] && [ -f "$rec" ] && [ ! -L "$rec" ] && [ -O "$rec" ] && [ -r "$rec" ] || return 0
  case $rec in
    /*) ;;
    *) return 0 ;;
  esac
  # Both sides resolved the same way: git's top level is already physical,
  # while a record path may go through a symlinked directory (macOS /var).
  rec_dir=$(cd -P -- "${rec%/*}/" 2>/dev/null && pwd -P) || return 0
  rec_top=$(cd -P -- "$rec_top" 2>/dev/null && pwd -P) || return 0
  case $rec_dir in
    "$rec_top" | "$rec_top"/*) return 0 ;;
    /*) ;;
    *) return 0 ;;
  esac
  rec_size=$(wc -c <"$rec" 2>/dev/null) || return 0
  rec_size=${rec_size// /}
  case $rec_size in
    '' | *[!0-9]*) return 0 ;;
  esac
  [ "$rec_size" -le 4096 ] || return 0
  while IFS= read -r rline || [ -n "$rline" ]; do
    case $rline in
      unit_branch=*)
        case $rec_seen in *" u "*) rec_dup=1 ;; esac
        rec_seen="$rec_seen""u "
        rec_unit=${rline#*=}
        ;;
      stack_base=*)
        case $rec_seen in *" b "*) rec_dup=1 ;; esac
        rec_seen="$rec_seen""b "
        rec_base=${rline#*=}
        ;;
      spec_branch=*)
        case $rec_seen in *" s "*) rec_spec_dup=1 ;; esac
        rec_seen="$rec_seen""s "
        rec_spec=${rline#*=}
        ;;
    esac
  done <"$rec"
}

# amendment_named <branch> — 0 when the branch is a spec's amendment branch
# (planwright/<spec>/amendment-<n>) this session's launch names, read as
# scripts/policy-guard.sh admits the plain base merge there (kickoff_scope_names,
# record_spec_branch; they change together): the launch scope is the spec's
# kickoff (kickoff-<spec>) or that amendment's own (kickoff-<spec>-a<n>, then
# nothing, one lowercase letter, or -<word> of lowercase letters and digits),
# or the launch record's one spec_branch is the branch. 1 for an amendment
# branch no launch names; 2 for any other branch. The guard's check that no
# other spec's kickoff shares an amendment scope is not repeated: it still
# gates the push, and this merge publishes nothing.
amendment_named() {
  local re='^planwright/([a-z0-9][a-z0-9-]*)/amendment-([0-9]+)$' spec n scope=${PLANWRIGHT_WORKER_SCOPE:-} rest sn
  [[ $1 =~ $re ]] || return 2
  spec=${BASH_REMATCH[1]} n=${BASH_REMATCH[2]}
  [ "${#spec}" -le 64 ] && [ "$spec" != flight ] || return 2
  [ "$scope" != "kickoff-$spec" ] || return 0
  case $scope in
    "kickoff-$spec-a"[0-9]*)
      rest=${scope#"kickoff-$spec-a"}
      sn=${rest%%[!0-9]*}
      rest=${rest#"$sn"}
      case $rest in
        '' | [a-z]) [ "$sn" != "$n" ] || return 0 ;;
        -?*)
          case ${rest#-} in
            *[!a-z0-9]*) ;;
            *) [ "$sn" != "$n" ] || return 0 ;;
          esac
          ;;
      esac
      ;;
  esac
  read_record
  [ -z "$rec_spec_dup" ] && [ "$rec_spec" = "$1" ]
}

branch=$(git -C "$repo" symbolic-ref --quiet --short HEAD 2>/dev/null || true)
[ -n "$branch" ] \
  || die 10 off-branch "no branch is checked out (a detached HEAD), so there is no unit branch to sync"
branch_shown=$(printf '%s' "$branch" | scrub)
if ! is_unit_branch "$branch"; then
  arc=0
  amendment_named "$branch" || arc=$?
  case $arc in
    0) ;;
    1) die 10 off-branch "$branch_shown is an amendment branch this session's launch does not name (a launch scope kickoff-<spec> or kickoff-<spec>-a<n>, or the launch record's spec_branch); the sync merges only into the session's own branch" ;;
    *) die 10 off-branch "$branch_shown is not a unit branch (planwright/<spec>/task-<id> or planwright/flight/<id>) or an amendment branch this session's launch names (planwright/<spec>/amendment-<n>); the sync merges only into one" ;;
  esac
  # As the guard asks of a spec branch: checked out in a linked worktree.
  [ "$(git -C "$repo" rev-parse --path-format=absolute --git-dir 2>/dev/null)" != "$common" ] \
    || die 10 off-branch "$branch_shown is checked out in the repository's primary checkout; the sync merges into an amendment branch only in the session's own linked worktree"
fi
prc=0
(cd -- "$policy_root" && PLANWRIGHT_REPO_ROOT=$policy_root /bin/sh "$script_dir/protected-branch.sh" "$branch" </dev/null >/dev/null 2>&1) || prc=$?
case $prc in
  0) ;;
  1) die 10 off-branch "$branch_shown is in the protected set; an agent session merges only into its own unit branch" ;;
  *) park 9 policy-unreadable "the protected set could not be read (exit $prc), so the base sync does not run" ;;
esac
# The session's unit branch is the one its project directory has checked out:
# CLAUDE_PROJECT_DIR where the caller has it (hooks do; a Bash tool command
# does not), else the caller's own directory. A directory in another
# repository says nothing about this one.
pdir=${CLAUDE_PROJECT_DIR:-$PWD}
if [ -d "$pdir" ] && [ "$(common_dir "$pdir")" = "$common" ]; then
  pbranch=$(git -C "$pdir" symbolic-ref --quiet --short HEAD 2>/dev/null || true)
  [ "$pbranch" = "$branch" ] \
    || die 10 off-branch "$branch_shown is not this session's unit branch ($(printf '%s' "${pbranch:-none}" | scrub)); run the sync in your own worktree"
fi

# The base this sync merges: main, or with --base the stacked PR's base branch,
# which only this session's launch record (read_record) may name: it must name
# this unit branch, and carry exactly one stack_base equal to origin/<branch>.
base_br=main
if [ -n "$base_arg" ]; then
  base_ok=1
  case $base_arg in
    -* | /* | */ | *//* | *..* | *[!A-Za-z0-9._/+@-]* | *.lock | *.lock/* | */.* | .* | *. | HEAD | @) base_ok=0 ;;
  esac
  [ "${#base_arg}" -le 255 ] || base_ok=0
  read_record
  [ "$base_ok" = 1 ] && [ -z "$rec_dup" ] && [ "$rec_unit" = "$branch" ] && [ "$rec_base" = "origin/$base_arg" ] \
    || die 2 usage "--base $(printf '%s' "$base_arg" | tr '\n' ' ' | scrub) is not the stacked base this session's launch record names for $branch_shown; only that branch (and main, with no --base) can be synced"
  base_br=$base_arg
fi
base_ref=origin/$base_br

# The resolve record: the fetched commit's sha, then the conflicted names; and
# beside it the index's merged entries outside them, as the conflict left
# them, so the resolution commit can carry nothing else.
resolve_state=$(git -C "$repo" rev-parse --path-format=absolute --git-path planwright-sync-resolve 2>/dev/null || true)
[ -n "$resolve_state" ] || die 2 environment "the git dir of $repo_shown could not be read"

# merged_entries <names-file> — the index's stage-0 entries outside the names
# the file lists after its first line.
merged_entries() {
  git -C "$repo" -c core.quotePath=false ls-files -s 2>/dev/null \
    | awk -F '\t' -v st="$1" '
      BEGIN { while ((getline l < st) > 0) if (++i > 1) skip[l] = 1 }
      { split($1, a, " "); if (a[3] == 0 && !($2 in skip)) print }'
}

# --- base content kept: what arrived from the base is committed as the base has it
#
# A base-merge commit runs the repository's commit hooks, and an autofix among
# them rewrites every file the merge staged, the base's files included, which
# would publish other teams' files rewritten. The hooks run as usual (a checker
# still refuses the commit); afterwards each path whose merge result was the
# base's own entry and that the hooks changed is put back to that entry.
# Paths the worker changed keep whatever the hooks did, as on any commit.
#
# A committed rewrite replaces the merge commit this invocation just made,
# before anything else can see it: the same parents, author and message, plus
# a Planwright-Base-Kept trailer naming the paths, signed when commit.gpgSign
# asks. The replacement runs no hooks: they already ran over this content but
# for the restored entries, which are the base's. Only paths the hooks touched
# are restored in the index and working tree; for a change the worker had left
# unstaged before the commit (the names in <dirty-before>) only the index entry
# is, so the hooks' rewrite is not staged for the next commit while the
# worker's edit stays in the working tree.

# entry_of <tree-ish> <path> — `<mode> <object>` of the path, empty when absent.
entry_of() {
  git -C "$repo" --literal-pathspecs ls-tree -z "$1" -- "$2" 2>/dev/null \
    | tr '\0' '\n' | awk -F '\t' 'NR == 1 { split($1, a, " "); print a[1], a[3] }'
}

# listed <file> <path> — whether the file of NUL-terminated paths holds it.
listed() {
  local p
  while IFS= read -r -d '' p; do [ "$p" != "$2" ] || return 0; done <"$1"
  return 1
}

# keep_fail <message> <err-file> — park 13 with the message and git's first
# error line, if any.
keep_fail() {
  local why=''
  [ ! -s "$2" ] || why=" (git: $(sed -n 1p "$2" | scrub))"
  park 13 base-keep-failed "$1$why"
}

# keep_base <first-parent> <expected-tree> <dirty-before> <base-commit> — after
# a base-merge commit at HEAD of <first-parent> and <base-commit>, whose merge
# result was
# <expected-tree>, restore what the hooks changed of the base's entries.
# <dirty-before> is a file of NUL-terminated paths. Prints the kept record when
# the commit was replaced; any failure parks (exit 13).
keep_base() {
  local p1=$1 expected=$2 before=$3 m parents base meta path e_mode e_obj rest be he ie n=0 shown names='' scratch drc
  m=$(git -C "$repo" rev-parse --verify -q 'HEAD^{commit}') \
    || park 13 base-keep-failed "the merge commit could not be read back"
  if ! parents=$(git -C "$repo" log -1 --format=%P "$m") || ! base=$(git -C "$repo" rev-parse --verify -q "$m^2"); then
    park 13 base-keep-failed "HEAD ($m) is not a merge with a base parent; a hook may have moved HEAD past the merge commit, whose base files are then unchecked"
  fi
  [ "$(git -C "$repo" rev-parse --verify -q "$m^1")" = "$p1" ] && [ "$base" = "$4" ] \
    || park 13 base-keep-failed "HEAD ($m) is not the merge of $4 just made on $p1; a hook may have moved HEAD past it, so its base files are unchecked"
  # Nothing to keep, and nothing dirty to restore: no scratch is needed.
  drc=0
  git -C "$repo" diff-tree --quiet "$expected" "$m^{tree}" 2>/dev/null || drc=$?
  case $drc in
    0) git -C "$repo" diff --quiet 2>/dev/null && git -C "$repo" diff --cached --quiet HEAD 2>/dev/null && return 0 ;;
    1) ;;
    *) park 13 base-keep-failed "the merge commit $m could not be compared with the merge result, so its base files are unchecked" ;;
  esac
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/converge-sync-keep.XXXXXX") \
    || park 13 base-keep-failed "a scratch directory could not be created, so the base files of $m are unchecked"
  scratch_paths[${#scratch_paths[@]}]=$scratch
  git -C "$repo" diff-tree -r -z --no-renames "$expected" "$m^{tree}" >"$scratch/diff" 2>"$scratch/err" \
    || keep_fail "the merge commit $m could not be compared with the merge result, so its base files are unchecked" "$scratch/err"
  : >"$scratch/info"
  while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
    read -r e_mode _ e_obj rest <<<"${meta#:}"
    [ "$e_mode" != 000000 ] || continue
    be=$(entry_of "$base" "$path")
    [ "$be" = "$e_mode $e_obj" ] || continue
    printf '%s %s\t%s\0' "$e_mode" "$e_obj" "$path" >>"$scratch/info"
    names="$names$path"$'\n'
    n=$((n + 1))
  done <"$scratch/diff"
  if [ "$n" -gt 0 ]; then
    shown=$(path_list "$names" | tr '\t' ' ')
    shown=${shown% }
    if ! (
      cd -- "$repo" || exit 1
      GIT_INDEX_FILE=$scratch/index
      export GIT_INDEX_FILE
      git read-tree "$m" && git update-index -z --index-info <"$scratch/info" || exit 1
      tree=$(git write-tree) || exit 1
      git log -1 --format=%B "$m" >"$scratch/msg" || exit 1
      git -c trailer.ifexists=addIfDifferent interpret-trailers --no-divider \
        --trailer "Planwright-Base-Kept: $shown" <"$scratch/msg" >"$scratch/msg.kept" || exit 1
      set -- -F "$scratch/msg.kept"
      for p in $parents; do set -- "$@" -p "$p"; done
      [ "$(git config --bool --get commit.gpgsign 2>/dev/null)" != true ] || set -- -S "$@"
      new=$(env GIT_AUTHOR_NAME="$(git log -1 --format=%an "$m")" GIT_AUTHOR_EMAIL="$(git log -1 --format=%ae "$m")" \
        GIT_AUTHOR_DATE="$(git log -1 --format=%ad --date=raw "$m")" git commit-tree "$tree" "$@") || exit 1
      git update-ref -m 'converge-sync-main: base content kept' HEAD "$new" "$m"
    ) 2>"$scratch/err"; then
      keep_fail "the hooks rewrote files the base brought ($shown), and they could not be put back; $m stands as the hooks left it, so restore them from $base_ref before pushing" "$scratch/err"
    fi
    printf 'kept\t%s\t%s\n' "$(git -C "$repo" rev-parse HEAD)" "the commit hooks rewrote files ${base_ref} brought, put back to its content: $shown"
  fi
  # Restore the hooks' leftovers, for a path whose committed entry is the
  # base's and the merge result's: the index and working tree when it was clean
  # before the commit, the index alone when the worker had left it unstaged.
  : >"$scratch/restore"
  : >"$scratch/unstage"
  if ! { git -C "$repo" diff --cached --name-only -z HEAD && git -C "$repo" diff --name-only -z; } >"$scratch/dirty" 2>"$scratch/err"; then
    keep_fail "the files the hooks left changed could not be listed, so any base file they rewrote stays rewritten in the working tree; compare with HEAD by hand" "$scratch/err"
  fi
  while IFS= read -r -d '' path; do
    he=$(entry_of HEAD "$path")
    [ -n "$he" ] && [ "$he" = "$(entry_of "$base" "$path")" ] && [ "$he" = "$(entry_of "$expected" "$path")" ] || continue
    if [ -s "$before" ] && listed "$before" "$path"; then
      ie=$(git -C "$repo" --literal-pathspecs ls-files -s -z -- "$path" 2>/dev/null | tr '\0' '\n' | awk -F '\t' 'NR == 1 { split($1, a, " "); print a[1], a[2] }')
      [ "$ie" = "$he" ] || printf '%s\0' "$path" >>"$scratch/unstage"
      continue
    fi
    printf '%s\0' "$path" >>"$scratch/restore"
  done < <(sort -zu <"$scratch/dirty")
  if [ -s "$scratch/restore" ] \
    && ! git -C "$repo" --literal-pathspecs checkout -q HEAD --pathspec-from-file="$scratch/restore" --pathspec-file-nul 2>"$scratch/err"; then
    keep_fail "the hooks left files the base brought rewritten in the working tree ($(path_list "$(tr '\0' '\n' <"$scratch/restore")")), and they could not be restored from HEAD; check them out from HEAD by hand" "$scratch/err"
  fi
  if [ -s "$scratch/unstage" ] \
    && ! git -C "$repo" --literal-pathspecs reset -q HEAD --pathspec-from-file="$scratch/unstage" --pathspec-file-nul 2>"$scratch/err"; then
    keep_fail "the hooks left a rewrite of files the base brought staged over the worker's unstaged edits ($(path_list "$(tr '\0' '\n' <"$scratch/unstage")")), and it could not be unstaged; reset those index entries to HEAD by hand" "$scratch/err"
  fi
}

# --- --commit-resolution: commit the merge a resolve-mode sync left ---------

if [ "$mode" = commit ]; then
  git -C "$repo" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 && [ -f "$resolve_state" ] && [ -f "$resolve_state.index" ] \
    || die 11 resolution-refused "no merge left by a resolve-mode sync is in progress; run the sync first"
  merge_target=$(sed -n 1p "$resolve_state")
  [ "$(git -C "$repo" rev-parse -q --verify MERGE_HEAD 2>/dev/null)" = "$merge_target" ] \
    || die 11 resolution-refused "the merge in progress is not the one the resolve-mode sync left; abort it and re-run the sync"
  git -C "$repo" merge-base --is-ancestor "$merge_target" "refs/remotes/$base_ref" 2>/dev/null \
    || die 11 resolution-refused "the merge in progress does not merge ${base_ref}; abort it and re-run the sync"
  read_knob worker_base_merge allow deny
  [ "$KNOB" = allow ] \
    || die 11 resolution-refused "worker_base_merge is deny, so the resolution is not committed; abort the merge (git merge --abort), and the operator syncs this branch"
  read_knob worker_merge_conflict_policy halt resolve
  [ "$KNOB" = resolve ] \
    || die 11 resolution-refused "worker_merge_conflict_policy is $KNOB, so the resolution is not committed; abort the merge (git merge --abort) and re-run the sync"
  unmerged=$(git -C "$repo" -c core.quotePath=false diff --name-only --diff-filter=U 2>/dev/null)
  [ -z "$unmerged" ] \
    || die 11 resolution-refused "unresolved paths remain: $(path_list "$unmerged")— resolve and stage them first"
  names=$(sed 1d "$resolve_state")
  # git still quotes a name holding a quote, backslash, or control byte, and
  # a quoted name cannot be passed back as a pathspec.
  # A hand commit would carry no sign-off trailer, so this one goes to a human.
  if printf '%s\n' "$names" | grep -q '^"'; then
    park 11 resolution-refused "a conflicted path name needs quoting, which this script does not check; a human resolves this merge, stamping its commit through planwright-commit-trailers.sh --sign-off"
  fi
  rpaths=()
  while IFS= read -r p; do
    [ -n "$p" ] && rpaths[${#rpaths[@]}]=$p
  done <<EOF
$names
EOF
  if [ "${#rpaths[@]}" -gt 0 ] \
    && git -C "$repo" --literal-pathspecs diff --cached --check -- "${rpaths[@]}" 2>/dev/null | grep -q 'leftover conflict marker'; then
    die 11 resolution-refused "a resolved path still carries a conflict marker; finish the resolution and stage it"
  fi
  merged_entries "$resolve_state" | cmp -s - "$resolve_state.index" \
    || die 11 resolution-refused "the index changes paths outside the conflicted ones, which a resolution commit may not carry; unstage those changes (they belong in their own commit after the merge), and a directory/file conflict whose resolution moves a path elsewhere needs a human under halt"
  shown=$(path_list "$names")
  msg=$(mktemp "${TMPDIR:-/tmp}/converge-sync-main.XXXXXX") || die 12 resolution-failed "a scratch file could not be created"
  scratch_paths[${#scratch_paths[@]}]=$msg
  dirty=$(mktemp "${TMPDIR:-/tmp}/converge-sync-main.XXXXXX") || die 12 resolution-failed "a scratch file could not be created"
  scratch_paths[${#scratch_paths[@]}]=$dirty
  stamped=$(mktemp "${TMPDIR:-/tmp}/converge-sync-main.XXXXXX") || die 12 resolution-failed "a scratch file could not be created"
  scratch_paths[${#scratch_paths[@]}]=$stamped
  printf '%s\n' "Merge ${base_ref}, resolving conflicts" "" \
    "Base-merge resolution: ${shown% }" \
    "Route reason: worker_merge_conflict_policy is resolve, so the agent resolved this base merge's conflicts; the resolution awaits the approval act." >"$msg"
  if ! (cd -- "$repo" && /bin/sh "$script_dir/planwright-commit-trailers.sh" "${task_refs[@]}" --base "$merge_target" --sign-off <"$msg" >"$stamped"); then
    die 12 resolution-failed "the sign-off trailer could not be stamped; the merge is still in progress"
  fi
  if ! expected=$(git -C "$repo" write-tree 2>/dev/null) || ! git -C "$repo" diff --name-only -z >"$dirty" 2>/dev/null \
    || ! p1=$(git -C "$repo" rev-parse --verify -q 'HEAD^{commit}'); then
    die 12 resolution-failed "the staged resolution could not be read; the merge is still in progress"
  fi
  if ! commit_err=$(hook_git -C "$repo" commit -q -F "$stamped" 2>&1 >/dev/null); then
    die 12 resolution-failed "git commit refused the resolution, and the merge is still in progress: $(printf '%s' "$commit_err" | tr '\n' ' ' | scrub)"
  fi
  rm -f "$resolve_state" "$resolve_state.index"
  keep_base "$p1" "$expected" "$dirty" "$merge_target"
  head=$(git -C "$repo" rev-parse HEAD)
  ps=$(git -C "$repo" log -1 --format='%(trailers:key=Planwright-Sign-Off,valueonly)' | tr -d '\n')
  printf 'resolution\t%s\t%s\n' "$head" "$ps"
  exit 0
fi

# --- --commit-merge: commit a clean base merge the worker made --------------
#
# The plain `git merge --no-commit --no-ff origin/<base>` leaves a merge for
# its commit; this commits it with the base's content kept, and only when it
# is exactly that merge: one merged commit the fetched base holds, nothing
# unmerged, unstaged or staged beyond what the merge yields.

if [ "$mode" = merge-commit ]; then
  mh=$(git -C "$repo" rev-parse --path-format=absolute --git-path MERGE_HEAD 2>/dev/null || true)
  if [ -z "$mh" ] || [ ! -f "$mh" ] || ! target=$(git -C "$repo" rev-parse -q --verify 'MERGE_HEAD^{commit}' 2>/dev/null); then
    die 11 merge-commit-refused "no merge is in progress; run the merge of ${base_ref} first"
  fi
  [ "$(grep -c . "$mh")" = 1 ] \
    || die 11 merge-commit-refused "the merge in progress joins more than one commit; only a merge of ${base_ref} is committed here"
  [ ! -f "$resolve_state" ] \
    || die 11 merge-commit-refused "this merge was left by a resolve-mode sync; commit it with --commit-resolution"
  [ "$target" = "$(git -C "$repo" rev-parse -q --verify "refs/remotes/$base_ref^{commit}" 2>/dev/null)" ] \
    || die 11 merge-commit-refused "the merge in progress does not merge the tip of ${base_ref}; abort it (git merge --abort) and merge ${base_ref} itself"
  read_knob worker_base_merge allow deny
  [ "$KNOB" = allow ] \
    || die 11 merge-commit-refused "worker_base_merge is deny, so the merge is not committed; abort it (git merge --abort), and the operator syncs this branch"
  unmerged=$(git -C "$repo" -c core.quotePath=false diff --name-only --diff-filter=U 2>/dev/null)
  [ -z "$unmerged" ] \
    || die 11 merge-commit-refused "the merge has conflicts ($(path_list "$unmerged")); worker_merge_conflict_policy decides those, through the sync itself"
  git -C "$repo" diff --quiet 2>/dev/null \
    || die 11 merge-commit-refused "the working tree has unstaged changes; the merge commit carries the merge alone, so stage nothing else and set those aside first"
  if ! expected=$(git -C "$repo" write-tree 2>/dev/null) || ! p1=$(git -C "$repo" rev-parse --verify -q 'HEAD^{commit}'); then
    die 12 merge-commit-failed "the index could not be read; the merge is still in progress"
  fi
  # Run alone: in a pipe its status would be lost. Exit 1 is a conflicted
  # merge, which a clean index cannot match; anything else is git itself.
  mtrc=0
  yields=$(git -C "$repo" merge-tree --write-tree HEAD "$target" 2>/dev/null) || mtrc=$?
  case $mtrc in
    0 | 1) ;;
    *) die 2 environment "git merge-tree --write-tree failed (exit $mtrc; it needs git 2.38 or later), so the merge cannot be checked; the merge is still in progress" ;;
  esac
  [ "$mtrc" -eq 0 ] && [ "${yields%%$'\n'*}" = "$expected" ] \
    || die 11 merge-commit-refused "the index is not exactly what merging ${base_ref} yields; a change beyond the merge goes in its own commit after it"
  if ! commit_err=$(hook_git -C "$repo" commit -q --no-edit 2>&1 >/dev/null); then
    die 12 merge-commit-failed "git commit refused the merge, and it is still in progress: $(printf '%s' "$commit_err" | tr '\n' ' ' | scrub)"
  fi
  keep_base "$p1" "$expected" /dev/null "$target"
  printf 'sync\tmerged\t%s\n' "$(git -C "$repo" rev-parse HEAD)"
  exit 0
fi

read_knob worker_base_merge allow deny
base_merge=$KNOB
# A record whose merge is gone (aborted by hand) describes nothing.
git -C "$repo" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 \
  || rm -f "$resolve_state" "$resolve_state.index"

# ssh prompts on its own channel, which `GIT_TERMINAL_PROMPT` does not reach:
# an unverified host key or a passphrase-protected key would block the fetch
# just as hard as a credential prompt. `BatchMode=yes` turns both into a
# fetch-failed exit the caller can act on. The cost is deliberate and worth
# naming: first contact with a host absent from `known_hosts` now fails instead
# of asking, making that a setup step rather than something the sync completes.
# An agent-held key is unaffected, which is the fleet's normal case.
#
# The base command follows git's own precedence as far as this script reads
# it: the caller's GIT_SSH_COMMAND when set and non-empty, otherwise the
# `core.sshCommand` in effect for the target repo, otherwise plain `ssh`.
# Deliberate departures from git: an empty GIT_SSH_COMMAND falls through to
# the config, and an empty `core.sshCommand` falls through to `ssh`, where
# git would try to run the empty string in either case; and the legacy
# GIT_SSH variable is not consulted, so a host relying on it alone still
# loses it to the export below. Exporting GIT_SSH_COMMAND outranks the config
# in git's precedence, so building on bare `ssh` would silently discard a
# host's configured key and IdentitiesOnly, and the fetch would fail on
# exactly the hosts whose remote access depends on that config. This is why
# the block sits after the work-tree check: the config belongs to the target
# repo, not to the directory the script was launched from.
#
# The option has to WIN, not merely be present: ssh_config(5) specifies that
# the FIRST obtained value of a parameter is the one used, so appending after
# an incoming `-o BatchMode=no` would leave the prompt live and hang the loop
# exactly as if the guard were absent. When the incoming command names
# BatchMode at all, ours goes in directly after the ssh binary so it is read
# first, and the override is reported rather than silently discarded. The
# ordinary case (no BatchMode in the incoming command) still just appends,
# which keeps the common path clear of any parsing of the command string.
#
# The match is case-insensitive because ssh reads option names that way: a
# `batchmode=no` keeps the prompt live exactly as the canonical spelling
# does, so it has to be outranked, not left in place. And the binary is the
# first word AFTER any leading blanks and `VAR=value` assignments (git hands
# the string to a shell, where those are an environment prefix, not the
# command): splicing before the binary would make the shell run `-o` and the
# fetch would fail without ever reaching ssh. Quoting is not parsed: quoted
# or escaped text before or in the ssh binary is refused rather than spliced,
# since a cut at the wrong word can leave the prompt live or run the wrong
# binary.
_ssh_src=GIT_SSH_COMMAND
_ssh_cmd=${GIT_SSH_COMMAND:-}
if [ -z "$_ssh_cmd" ]; then
  _ssh_src=core.sshCommand
  _ssh_cmd=$(git -C "$repo" config --get core.sshCommand 2>/dev/null || true)
fi
[ -n "$_ssh_cmd" ] || _ssh_cmd=ssh
case "$(printf '%s' "$_ssh_cmd" | tr '[:upper:]' '[:lower:]')" in
  *batchmode*)
    _ssh_pre=
    _ssh_rest=$_ssh_cmd
    while :; do
      _ssh_ws=${_ssh_rest%%[![:space:]]*}
      _ssh_pre=$_ssh_pre$_ssh_ws
      _ssh_rest=${_ssh_rest#"$_ssh_ws"}
      _ssh_bin=${_ssh_rest%%[[:space:]]*}
      case "$_ssh_bin" in
        *=*) ;;
        *) break ;;
      esac
      case "${_ssh_bin%%=*}" in
        '' | [0-9]* | *[!A-Za-z0-9_]*) break ;;
      esac
      _ssh_pre=$_ssh_pre$_ssh_bin
      _ssh_rest=${_ssh_rest#"$_ssh_bin"}
    done
    case "$_ssh_pre$_ssh_bin" in
      *[\'\"\\]*)
        park 4 fetch-failed "refusing to add BatchMode=yes to $_ssh_src: it has a quote or backslash before or in the ssh binary, which this sync does not parse; no fetch was attempted and the tree is unchanged — unquote that part of the command and retry"
        ;;
    esac
    GIT_SSH_COMMAND="$_ssh_pre$_ssh_bin -o BatchMode=yes${_ssh_rest#"$_ssh_bin"}"
    printf 'converge-sync-main: note: %s already sets BatchMode; forcing BatchMode=yes so the fetch cannot block on a prompt\n' "$_ssh_src" >&2
    ;;
  *)
    GIT_SSH_COMMAND="$_ssh_cmd -o BatchMode=yes"
    ;;
esac
export GIT_SSH_COMMAND
unset _ssh_cmd _ssh_bin _ssh_src _ssh_pre _ssh_rest _ssh_ws

# --- pre-flight: the tree must be clean BEFORE the network -------------------
#
# Ordering is deliberate. A dirty tree is a dirty tree whether or not the remote
# answers, and checking it first means the sync never spends a fetch to
# rediscover that, and never reports a fetch failure for a run it was going to
# refuse anyway.

# resolve_left <target> <names> — print the resolve record and exit 8.
resolve_left() {
  local msg
  local base_flag=''
  [ "$base_br" = main ] || base_flag="--base $base_br "
  msg="${base_ref} conflicts with this branch on: $(path_list "$2")— worker_merge_conflict_policy is resolve, so the merge is left in progress: resolve and stage those paths, then run converge-sync-main.sh ${base_flag}--commit-resolution <spec>/<id>"
  printf 'resolve\t%s\t%s\n' "$1" "$msg"
  die 8 merge-conflict-left "$msg"
}

for op in MERGE_HEAD REBASE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
  if git -C "$repo" rev-parse -q --verify "$op" >/dev/null 2>&1; then
    # A retry finding the merge this script left under `resolve` gets the
    # same answer again, not a park.
    if [ "$op" = MERGE_HEAD ] && [ "$base_merge" = allow ] && [ -f "$resolve_state" ] \
      && [ "$(git -C "$repo" rev-parse -q --verify MERGE_HEAD 2>/dev/null)" = "$(sed -n 1p "$resolve_state")" ]; then
      read_knob worker_merge_conflict_policy halt resolve
      [ "$KNOB" != resolve ] || resolve_left "$(sed -n 1p "$resolve_state")" "$(sed 1d "$resolve_state")"
    fi
    park 3 dirty-tree "an operation is already in progress ($op exists) — finish or abort it before the sync can merge ${base_ref}"
  fi
done

if [ "$base_merge" = deny ]; then
  printf 'converge-sync-main: note: worker_base_merge is deny, so the base is not merged; the operator syncs this branch\n' >&2
  printf 'sync\tdenied\t%s\n' "$(git -C "$repo" rev-parse HEAD)"
  exit 0
fi
read_knob worker_merge_conflict_policy halt resolve
conflict_policy=$KNOB
read_knob converge_sync_main on-need always
sync_mode=$KNOB

# Untracked files are deliberately excluded: they cannot make a merge ambiguous
# on paths the merge does not touch, and a worker's scratch output is not a
# reason to halt a unit. An untracked file that IS in the merge's way surfaces
# on the merge itself, as `merge-failed` — its own reason, not this one.
dirty=$(git -C "$repo" status --porcelain --untracked-files=no 2>/dev/null || true)
if [ -n "$dirty" ]; then
  count=$(printf '%s\n' "$dirty" | grep -c '' || true)
  park 3 dirty-tree "the working tree has $count uncommitted tracked change(s) — commit or discard them before the sync can merge ${base_ref}"
fi

# --- fetch -------------------------------------------------------------------
#
# The remote is literal; the branch is main, or the stacked base --base names
# (checked above against the launch record). A PR on some other base is the
# ready-guard's job.

fetch_rc=0
if [ "$base_br" = main ]; then
  fetch_err=$(git -C "$repo" fetch origin main 2>&1 >/dev/null) || fetch_rc=$?
else
  # By its full name: a bare name would take a tag of the same name first.
  fetch_err=$(git -C "$repo" fetch origin "refs/heads/$base_br" 2>&1 >/dev/null) || fetch_rc=$?
fi
[ "$fetch_rc" = 0 ] || {
  park 4 fetch-failed "git fetch origin $base_br failed — the remote is unreachable, absent, or refused the read: $(printf '%s' "$fetch_err" | tr '\n' ' ' | scrub)"
}

target=$(git -C "$repo" rev-parse --verify FETCH_HEAD 2>/dev/null || true)
[ -n "$target" ] \
  || park 4 fetch-failed "git fetch origin $base_br left no FETCH_HEAD to merge"

# --- merge -------------------------------------------------------------------

# Already current: FETCH_HEAD is in the branch's history, so there is nothing to
# merge. This is the modal outcome on a quiet `main` and must stay a clean
# no-op — it neither moves the head nor makes an empty commit.
if git -C "$repo" merge-base --is-ancestor "$target" HEAD 2>/dev/null; then
  head=$(git -C "$repo" rev-parse HEAD)
  printf 'sync\tup-to-date\t%s\n' "$head"
  exit 0
fi

# Under on-need the merge waits for a need; the first one found is the one
# reported. The caller's text is untrusted, so it reaches the record as one
# printable line.
if [ "$sync_mode" = on-need ]; then
  need_kind=''
  need_text=''
  guard_value=''
  if [ -n "$need_arg" ]; then
    need_kind=recorded
    need_text=$(sanitize_printable "$(printf '%s' "$need_arg" | tr '\t\n\r' '   ' | cut -c1-300)")
  fi
  if [ -z "$need_kind" ]; then
    read_knob ready_guard_behind_base refuse conflict-only checks
    guard_value=$KNOB
    [ "$guard_value" != refuse ] || {
      need_kind=ready-guard
      need_text='ready_guard_behind_base is refuse, so the ready-guard would refuse a behind flip'
    }
  fi
  if [ -z "$need_kind" ]; then
    probe_rc=0
    git -C "$repo" merge-tree --write-tree HEAD "$target" >/dev/null 2>&1 || probe_rc=$?
    case $probe_rc in
      0) ;;
      1)
        need_kind=conflict
        need_text="this branch conflicts with the fetched $base_ref"
        ;;
      *)
        need_kind=probe-failed
        need_text='the conflict probe could not answer, so the merge runs rather than skipping a sync the branch may need'
        ;;
    esac
  fi
  if [ -z "$need_kind" ]; then
    head=$(git -C "$repo" rev-parse HEAD)
    behind=$(git -C "$repo" rev-list --count "HEAD..$target" 2>/dev/null || echo '?')
    printf 'sync\tskipped\t%s\t%s is %s commit(s) ahead of this branch; the merge was skipped because no need held: no conflict with %s, no recorded need (--need), and ready_guard_behind_base is %s\n' \
      "$head" "$base_ref" "$behind" "$base_ref" "$guard_value"
    exit 0
  fi
  printf 'need\t%s\t%s\n' "$need_kind" "$need_text"
fi

# Classified before the merge runs, because afterwards the two are
# indistinguishable from the resulting history alone.
kind=merged
pre_head=$(git -C "$repo" rev-parse --verify -q 'HEAD^{commit}') \
  || die 2 environment "the HEAD of $repo_shown could not be read"
if git -C "$repo" merge-base --is-ancestor HEAD "$target" 2>/dev/null; then
  kind=fast-forward
fi
# The base files are judged against what the merge yields, taken before it
# runs: a hook can replace the merge commit with one of the same parents. A
# git that cannot answer still merges (the probe's contract), judged against
# the merge commit's own tree.
expected=''
if [ "$kind" = merged ]; then
  expected=$(git -C "$repo" merge-tree --write-tree "$pre_head" "$target" 2>/dev/null) || expected=''
  expected=${expected%%$'\n'*}
fi

# Where merge-tree predicted the merge, it runs the strategy merge-tree uses:
# pull.twohead or the branch's mergeOptions would otherwise make another
# tree, and the keep would "restore" a valid merge to the prediction. Every
# option the branch's mergeOptions sets is cleared for that merge,
# --verify-signatures included; merge.verifySignatures still applies.
merge_cfg=() merge_strategy=()
if [ -n "$expected" ]; then
  merge_strategy=(-s ort)
  merge_cfg=(-c "branch.$branch.mergeOptions=")
fi

# `--no-edit` so a tty-attached run never blocks on an editor (D-4).
# `-c merge.ff=true` pins the default at the call site: an ambient
# `merge.ff=only` would otherwise refuse every real merge, and `merge.ff=false`
# would manufacture a merge commit for a fast-forward that needs none.
merge_err=$(hook_git -C "$repo" -c merge.ff=true ${merge_cfg[@]+"${merge_cfg[@]}"} merge --no-edit \
  ${merge_strategy[@]+"${merge_strategy[@]}"} FETCH_HEAD 2>&1 >/dev/null) || {
  # `diff --diff-filter=U`, not `ls-files --unmerged`: it prints one path per
  # line already deduplicated across the three stages, so a path containing a
  # space survives into the message intact instead of being cut at the first
  # field.
  unmerged=$(git -C "$repo" -c core.quotePath=false diff --name-only --diff-filter=U 2>/dev/null)

  # Under `resolve` a conflict is the worker's to settle, so the merge stays.
  unrecorded=''
  if [ "$conflict_policy" = resolve ] && [ -n "$unmerged" ] \
    && [ "$(git -C "$repo" rev-parse -q --verify MERGE_HEAD 2>/dev/null)" = "$target" ]; then
    if printf '%s\n%s\n' "$target" "$unmerged" >"$resolve_state" 2>/dev/null \
      && merged_entries "$resolve_state" >"$resolve_state.index" 2>/dev/null; then
      resolve_left "$target" "$unmerged"
    fi
    rm -f "$resolve_state" "$resolve_state.index"
    unrecorded=' (worker_merge_conflict_policy is resolve, but the record of the merge could not be written in the git dir, so it was aborted)'
  fi

  # Abort whatever the merge left behind, before reporting. A conflict that is
  # not aborted leaves MERGE_HEAD in place and the NEXT sync fails on the stale
  # merge instead of the real cause (REQ-B1.3).
  if git -C "$repo" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
    if ! git -C "$repo" merge --abort >/dev/null 2>&1; then
      printf 'repair\tabort-failed\t%s\n' "no park: the ${base_ref} merge failed and git merge --abort could not undo it; halt, and name this hand repair of the working tree in the handoff"
      die 7 abort-failed "the ${base_ref} merge failed AND git merge --abort could not undo it — the working tree is NOT clean and must be repaired by hand before this unit resumes"
    fi
  fi

  if [ -n "$unmerged" ]; then
    park 5 merge-conflict "${base_ref} conflicts with this branch on: $(path_list "$unmerged")— the merge was aborted and the tree is clean$unrecorded; land ${base_ref}'s changes here (or resolve upstream) before convergence resumes"
  fi

  park 6 merge-failed "the ${base_ref} merge was refused for a non-conflict reason: $(printf '%s' "$merge_err" | tr '\n' ' ' | scrub)"
}

if [ "$kind" = merged ]; then
  [ -n "$expected" ] || expected=$(git -C "$repo" rev-parse 'HEAD^{tree}')
  keep_base "$pre_head" "$expected" /dev/null "$target"
fi

head=$(git -C "$repo" rev-parse HEAD)
printf 'sync\t%s\t%s\n' "$kind" "$head"
exit 0
