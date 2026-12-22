#!/usr/bin/env bash
# step-run.sh — host one custom-steps command step for /execute-task's runner:
# the reuse check, the pool slot, the context, the run, and its record; plus
# the per-run state the re-fire pass and resume continuation read; and the
# read-only cadence audit a hand-on boundary runs.
# doctrine/custom-steps.md is the normative home of every rule applied here
# (*Hosting*, *Expensive checks*, *Resume continuation*, *Records*); this
# header pins the mechanics it delegates. Skill and prompt steps stay with the
# runner session, which times an in-session skill through begin and end;
# scripts/step-record.sh owns every record read and write,
# scripts/step-pool.sh every slot, scripts/resolve-steps.sh every resolution
# and context rendering.
#
# Usage:
#   step-run.sh [--worktree <dir>] resolve --run <id> <point>...
#       --attended|--unattended
#   step-run.sh [--worktree <dir>] resume --run <id> --from <run>:<point>
#   step-run.sh [--worktree <dir>] refire --run <id>
#   step-run.sh [--worktree <dir>] command --run <id> --point <point>
#       --step <id> [--refire-of <point>] [--backend <name>] [--session <id>]
#   step-run.sh [--worktree <dir>] begin --run <id> --point <point>
#       --step <id> [--owner <pid>] [--refire-of <point>] [--backend <name>]
#       [--session <id>]
#   step-run.sh [--worktree <dir>] end --run <id> --point <point>
#       --step <id> [--exit <code>] [--timed-out <seconds>]
#       [--outcome <outcome>] [--output <file>] [--session <id>]
#   step-run.sh [--worktree <dir>] audit --through <point> [--head <sha>]
#       [--base <rev>]
#
#   --worktree  the unit's worktree; default the enclosing git top level.
#               Every command runs there.
#   --run       a run id step-record.sh issued.
#   --backend   the record's backend name (default `runner`).
#   --session   the session id the record carries: the unit session's for a
#               session-hosted step, so a later `continue` step can attach.
#   --owner     the slot owner, the unit session's long-lived process (the
#               shell tool's parent, `$PPID`), never a short-lived shell;
#               a command step's begin requires it, a skill's refuses it.
#   --exit      a command step's end requires it; --outcome a skill's
#               (below), and each refuses the other.
#
# resolve   run resolve-steps.sh over the points with --explain and the
#           attendance flag, pass its stdout, stderr, and exit through, and
#           keep each point's rows as this run's runner state (a later
#           resolution of the same point in the run replaces them, and one
#           that fails with no rows removes them). The command, begin, end,
#           and refire verbs read a step's row from there; a re-fire's from
#           the first run of the resume chain.
#           Its own refusals exit 2, a state write that fails 4.
# resume    a resume of the run interrupted at <point>: <run> six digits and
#           <point> an in-run point, both checked before any record is read
#           (exit 2). Records the run's resume link (its chain's first run is
#           the first run of <run>'s chain), then writes one `resume` skip at
#           <point> for each record `step-record.sh lookup resume` prints on
#           the head read once now, copying its heads, target, kind, hosting,
#           backend, session, fingerprint, args digest, and refire-of, and
#           prints `skipped<TAB><step><TAB><record><TAB><hosting><TAB>
#           <session>` per skip, in order: the runner skips that leading
#           prefix of the point's list, then of its re-fire pass.
# refire    the re-fire plan: nothing when no post-pr step record of the run
#           moved the head (step-record.sh heads); otherwise, from the
#           pre-ci then pre-pr rows of the run's chain's first run (a list
#           that run never resolved warns and plans nothing), each
#           distinct step id whose first declaring row reads `run` with
#           refire `post-pr` and that no post-pr record of this run already
#           re-fires, as `refire<TAB><step><TAB><declaring point><TAB>
#           <hosting>`. The runner hosts each at post-pr with --refire-of.
# command   host an isolated command step as the runner subprocess, this
#           process the slot owner: a step declaring paths whose fingerprint
#           matches a passing record (step-record.sh lookup reuse) records a
#           `reuse` skip instead; a pooled step takes its slot (the wait
#           outside the timeout), runs the location and args as argv with
#           the PLANWRIGHT_STEP_* context and the hold mark in its
#           environment, stdin /dev/null, output captured under the cache,
#           in its own process group, and writes the record. At its timeout,
#           or on a HUP, INT, or TERM to this script (forwarded to the group
#           and held), the group is ended (TERM, KILL after ten seconds) and
#           the slot released only once it is gone; a signal then exits
#           128+n after the record. A refused context value, location, or
#           args word (resolve-steps.sh --line's checks) fails the step
#           without running it, and so does a location in a git checkout
#           that is not as its trusted commit holds it
#           (committed_location), here and at begin. A re-fire must name a
#           step whose row declares refire post-pr that this run has not
#           re-fired. In its
#           own group the check has no terminal: one that reads /dev/tty
#           under a controlling terminal stops, as any background job does.
# begin     the same up to the run, for a session-hosted (in-session or
#           continue) command step whose slot the unit session's process
#           --owner holds: prints `run<TAB><line>`, the line
#           resolve-steps.sh --line renders (hold mark included when a slot
#           was taken) for the session's shell tool, and keeps the pending
#           state (slot, re-fire, session, target, hosting) for `end`. A `skipped` or `failed`
#           line instead needs no `end`; a second begin before `end` is
#           refused. Any failure after the take releases the slot.
# end       release the slot begin took (by its slot number) and write the
#           record from the session's exit code (--timed-out names a timeout
#           the shell tool enforced; --output a file of the line's output,
#           appended to the cache copy); the pending state goes only once
#           the record is written, and a retry after a failed write releases
#           nothing again. The re-fire, backend, owner, pool, target, and
#           hosting come from begin, never the resolved row; end refuses the
#           flags.
#           A skill step whose row is in-session takes begin and end too,
#           with no slot, backend, re-fire, or line: begin stamps the start
#           and head and prints `begun<TAB><start><TAB>in-session<TAB>
#           <session>`; end --outcome (passed, applied, halted, or failed:
#           the step's own handoff) first claims the begin, renaming it to
#           runner-claimed-<point>-<step>, so a second end finds none, then
#           writes the record with start source `begin`, so the truth check
#           judges the outcome against the head move and the events audit the
#           start against the Skill call. The claim is spent whether or not
#           the record is written; a begin whose session died is closed with
#           end --outcome failed. Begin and end both refuse while the claim
#           exists; one a killed end left is removed by hand once no end of
#           the step runs. --exit and --timed-out are a command's,
#           --outcome a skill's. A prompt step, or a skill hosted isolated
#           whose session could not be spawned, is recorded through
#           step-record.sh begin and write.
# audit     read-only: compare the configured cadence with the records, so a
#           hand-on boundary catches a skipped point or step whoever skipped
#           it. Resolves the in-run points from pre-implementation through
#           <point> (--explain --unattended; a park or ask still names its
#           steps); every row but `skip` is required. A point is judged by
#           its newest run whose completion counts at the head: on an
#           ancestor of it, and for the last point with a required step only
#           on the head itself or behind clean two-parent merges, each tree
#           exactly what the merge yields, and with --base only merges of
#           commits it holds. That run must
#           record each required step passed, applied, or skipped (a
#           re-fire record counts for no point). Records
#           are read as untrusted (run, kind, and point from the path, heads
#           in commit-id form only). Per point with a required step:
#           `gap<TAB><point><TAB>incomplete<TAB>-` with no counted
#           completion in any run, then `...missing<TAB><step>` or
#           `...failed<TAB><step>:<outcome>` over all runs, or
#           `...unrun<TAB><step>` for a skill or prompt record passed or
#           applied with start equal to end and no head move (judged by its
#           times alone without an end head; a command is exempt), the
#           message telling the worker to record it skipped, reason
#           missing, in a fresh run, or else `...unaudited<TAB><step>` for
#           a record the step-record truth check (step-record.sh untrue)
#           would refuse (when the rule it breaks is pipeline-entry, its
#           target naming a pipeline entry skill, with a message on stderr
#           telling the worker to record the step as its point resolves it,
#           in a fresh run); a record's start and end are those of its
#           standing supersede (step-record.sh supersede) when it has one;
#           `...stale<TAB><head>` naming the newest completion when none
#           counts, then that run's step gaps; the judged run's step gaps;
#           ahead of those, `...mismatch<TAB>run` for a record of the judged
#           run whose stored run or point differs from its path, and
#           `...mismatch<TAB>head:<step>` or `outcome:<step>` for a step's
#           latest record whose heads are not on the completion's branch in
#           order, or whose skip code or moved head (a resume skip aside)
#           contradicts its outcome; any such gap withholds `covered`;
#           else `covered<TAB><point>`. Then `audit<TAB>complete|gaps<TAB>
#           <head>`, the head --head or the worktree's. Exit 0 complete, 1
#           gaps, 2 usage (an unknown --base included), 4 the records, the
#           cadence or the session events could not be read. The records
#           that decided each point are also held to the session events
#           (step-events-audit.sh): `gap<TAB><point><TAB>fault<TAB><detail>`
#           per record whose start is off its Skill call, a polish or
#           self-review passed or applied with no Agent call in its span, a
#           polish passed on a moved head,
#           or a fix-round starting before the first event (unless it repeats
#           an earlier run's record of that round); `note<TAB><point>
#           <TAB>unverified<TAB><detail>` where the events cannot settle the record.
#           A fault that advises a supersede, on a record `untrue` names
#           for the pipeline-entry rule, takes as its detail the remedy that
#           stderr message gives instead, once a record.
#
# The context: SPEC, TASK_IDS, UNIT_KIND, BRANCH, BASE_BRANCH, WORKTREE, and
# PR_NUMBER of the PLANWRIGHT_STEP_* fields come from the caller's
# environment; POINT (post-pr for a re-fire), ID, PREV_RECORD (the run's last
# step record at that point), and PREV_HEAD and NEW_HEAD (step-record.sh
# heads at that point) are computed here. A field the caller leaves unset is
# filled, for a flight worker only, from the launch record in
# PLANWRIGHT_WORKER_SESSION_RECORD (UNIT_KIND, BRANCH, BASE_BRANCH, WORKTREE),
# and then, unset or empty, from git (scripts/step-context.sh), WORKTREE, BRANCH, BASE_BRANCH
# (main), and UNIT_KIND from the branch namespace, so the worker runs this
# script with no variable prefix. An exported value that disagrees with git
# exits 2 naming both, on every verb but audit, which derives nothing (end,
# run after its step, takes the branch and kind afresh from git); SPEC,
# TASK_IDS, and PR_NUMBER stay as exported. Any other
# PLANWRIGHT_STEP_* name in the environment (resolve-steps.sh --check-env
# judges it) is a misspelling: every verb but resolve exits 2 naming it and
# its right spelling, and resolve only warns.
#
# Output of command, begin (but `run`), and end: `<outcome><TAB><record>
# <TAB><hosting><TAB><session>`, the record path absolute and, for a reuse
# skip, the hosting and session those of the record it stands on (`-` when
# empty), so a following `continue` step can attach to that session. A failed
# record's excerpt names its cause: the exit code, the timeout, the signal,
# the expired wait and its holders, or the refused field; an unpooled run's
# cause opens its excerpt. The holders are an expired take's holder lines,
# else the wait report's.
#
# Runner state lives beside the run's records as `runner-*` files, which
# step-record.sh never reads but for a pending begin's head (the start head
# of a write that omits --head) and a claimed begin (start source `begin`):
# runner-rows-<point>, runner-resume (`<first run><TAB><point><TAB><chain
# runs>`), runner-pending-<point>-<step>, and runner-claimed-<point>-<step>
# (a pending begin end has taken), each written through a temporary file and
# refused as a symbolic link. They are untrusted like the records: a row runs
# only after resolve-steps.sh --line accepts its location and args.
#
# Exit: 0 the step passed or was skipped, a skill step applied, or the verb
# succeeded · 1 the step failed or halted (its record written) · 2 usage, a
# refused argument, a row that is not a resolved step of the verb's hosting
# and kind (nothing recorded or taken), a skill record step-record.sh refused
# (its begin spent), a skill begin or end while the step's begin is claimed
# (nothing spent), a misspelled PLANWRIGHT_STEP_* name on any verb but resolve, an
# exported context that disagrees with git on any verb but audit, or a broken
# install missing step-context.sh · 4 a record, state, or slot operation failed (a release that fails
# after the record is written included) · 128+n a signal stopped `command`.
# resolve exits as resolve-steps.sh did, save its own 2 and 4, and warns on a
# misspelled PLANWRIGHT_STEP_* name without changing its exit.
#
# Portable bash 3.2 / BSD tooling.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
SR="$script_dir/step-record-shell.sh"
SP="$script_dir/step-pool.sh"
RS="$script_dir/resolve-steps.sh"
SEA="$script_dir/step-events-audit.sh"
CR="$script_dir/compute-route.sh"
TAB=$'\t'
NL=$'\n'

die() {
  printf 'step-run: %s\n' "$2" >&2
  exit "$1"
}
usage() {
  sed -n '/^# Usage:/,/^#   --run/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//' >&2
  exit 2
}
# shown <path>: the path with its control bytes stripped, for a message; the
# worktree's own path may carry them.
shown() { printf '%s' "$1" | tr -d '\000-\010\013-\037\177'; }
# claim_absent: refuse while a claim of the step exists. An end killed past
# its EXIT trap leaves one behind, and every later end would fail to claim.
claim_absent() {
  [ ! -e "$CLAIMED" ] && [ ! -L "$CLAIMED" ] \
    || die 2 "the begin for $STEP at $CTX_POINT is claimed ($(shown "$CLAIMED")): another end holds it, or one that was killed left it; remove it once no end of the step is running"
}
stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
is_run() { [[ $1 =~ ^[0-9]{6}$ ]]; }
is_step() { [[ $1 =~ ^[a-z][a-z0-9-]*$ ]] && [ "${#1}" -le 64 ]; }
is_in_run_point() {
  case $1 in pre-implementation | pre-ci | convergence | pre-pr | post-pr) return 0 ;; esac
  return 1
}

# Inherited git selectors (a hook's GIT_DIR) are cleared only around the
# runner's own git and record reads, so they stay on the unit's worktree; the
# step inherits them untouched (REQ-A1.6 forbids scrubbing its environment).
no_git_selectors() {
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
    GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_CEILING_DIRECTORIES
}
rgit() (
  no_git_selectors
  exec git "$@"
)

# trusted_commit <root>: print the commit a location in the git checkout
# <root> is held to. It mirrors the worker command guard's trusted_rev and the
# record checks in its session_record_load, and changes together with them:
# HEAD with no worker session record; under a record, its worktree is held to
# the merge base of HEAD and the record's pr_base remote-tracking ref (read by
# show-ref --verify, a symbolic ref refused), a repository nested in it trusts
# nothing, and a checkout outside it keeps HEAD. An unusable record trusts
# nothing anywhere, since the worker may still commit and the runner cannot
# tell where; docs/permission-matcher-model.md lists each such record, as
# the checks below and the guard's session_record_load apply them. Unlike the
# guard it keeps no exception for a planwright root. Returns 1, printing
# nothing, wherever nothing is trusted, and 2 where that is only because the
# record names no usable pr_base, which no fetch repairs.
trusted_commit() {
  local rec=${PLANWRIGHT_WORKER_SESSION_RECORD:-} line r_wt='' r_base='' r_sc='' n_wt=0 n_base=0 n_sc=0 size rdir sc oid rev
  if [ -z "$rec" ]; then
    printf HEAD
    return 0
  fi
  case $rec in
    /?*) ;;
    *) return 1 ;;
  esac
  [ -f "$rec" ] && [ ! -L "$rec" ] && [ -O "$rec" ] && [ -r "$rec" ] || return 1
  size=$(wc -c <"$rec" 2>/dev/null) || return 1
  [ "${size// /}" -le 4096 ] 2>/dev/null || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in
      worktree_root=*)
        r_wt=${line#worktree_root=}
        n_wt=$((n_wt + 1))
        ;;
      pr_base=*)
        r_base=${line#pr_base=}
        n_base=$((n_base + 1))
        ;;
      scratch_root=*)
        r_sc=${line#scratch_root=}
        n_sc=$((n_sc + 1))
        ;;
    esac
  done <"$rec"
  [ "$n_wt" -eq 1 ] || return 1
  [ "$n_base" -eq 1 ] || r_base=''
  case $r_wt in
    /?*) ;;
    *) return 1 ;;
  esac
  case $r_wt in
    *[[:cntrl:]]*) return 1 ;;
  esac
  [ -d "$r_wt" ] && [ -e "$r_wt/.git" ] && [ "$(cd "$r_wt" 2>/dev/null && pwd -P)" = "$r_wt" ] || return 1
  rdir=$(cd "${rec%/*}/" 2>/dev/null && pwd -P) || return 1
  case $rdir/ in
    "$r_wt"/*) return 1 ;;
  esac
  # The scratch root it names, which the worker writes, must not hold it; the
  # root counts on the guard's terms (named once, absolute, free of control
  # characters, this user's own canonical directory, apart from the worktree).
  case $r_sc in
    *[[:cntrl:]]*) r_sc='' ;;
  esac
  if [ "$n_sc" -eq 1 ] && [ "${r_sc#/}" != "$r_sc" ] && [ -d "$r_sc" ] && [ -O "$r_sc" ] \
    && sc=$(cd "$r_sc" 2>/dev/null && pwd -P) && [ "$sc" = "$r_sc" ]; then
    case $sc/ in
      "$r_wt"/*) ;;
      *)
        case $r_wt/ in
          "$sc"/*) ;;
          *)
            case $rdir/ in
              "$sc"/*) return 1 ;;
            esac
            ;;
        esac
        ;;
    esac
  fi
  if [ "$1" != "$r_wt" ]; then
    case $1/ in
      "$r_wt"/*) return 1 ;;
    esac
    printf HEAD
    return 0
  fi
  case $r_base in
    [A-Za-z0-9]*/?*) ;;
    *) return 2 ;;
  esac
  case $r_base in
    *[!A-Za-z0-9._/+@-]* | *..* | *//* | */ | *.lock | *.lock/* | */.* | *.) return 2 ;;
  esac
  case ${r_base%%/*} in
    *[!A-Za-z0-9._-]*) return 2 ;;
  esac
  ! rgit -C "$1" symbolic-ref -q "refs/remotes/$r_base" >/dev/null 2>&1 || return 1
  oid=$(rgit -C "$1" show-ref --verify --hash "refs/remotes/$r_base" 2>/dev/null) || return 1
  case $oid in
    '' | *[!0-9a-f]*) return 1 ;;
  esac
  rev=$(rgit -C "$1" merge-base HEAD "$oid" 2>/dev/null) || return 1
  case $rev in
    '' | *[!0-9a-f]*) return 1 ;;
  esac
  printf '%s' "$rev"
}

# committed_location <abs-path>: 0 when a step's location may run. The
# declaration names a file, not its content, and a worker can Write any file
# in its worktree, so a location in a git checkout runs only as that
# checkout's trusted commit holds it (trusted_commit): a regular file whose
# bytes are the blob that commit records at that path. A location spelled
# inside the unit's worktree is held to it even when a symlinked folder
# resolves it elsewhere, and so is refused. A location with no `.git` entry in
# any folder above it (an installed tool) keeps the declaration's trust; any
# other is held to the checkout that entry marks, so a git that cannot answer
# for it (a broken or foreign `.git`, a location inside a checkout's git
# folder) refuses rather than trusts. Under a worker session record, a
# location in a repository nested in the worktree is refused whatever it
# holds, however it is spelled. LOC_NO_TRUST says the refusal was for
# want of any trusted commit, so the message names no edit as the remedy: 2
# when the record names no usable pr_base (trusted_commit), 1 otherwise.
LOC_NO_TRUST=0
committed_location() {
  local loc=$1 d full root line meta want have rev r
  LOC_NO_TRUST=0
  d=$(cd -P -- "$(dirname -- "$loc")" 2>/dev/null && pwd -P) || return 1
  full="$d/$(basename -- "$loc")"
  case $loc in
    "$worktree"/*)
      root=$worktree
      # Under a record, as the guard does, a repository nested in the
      # worktree trusts nothing; with none, the outer HEAD answers.
      case ${PLANWRIGHT_WORKER_SESSION_RECORD:+set}:$d/ in
        set:"$worktree"/*)
          r=$d
          while [ "$r" != "$worktree" ]; do
            if [ -e "$r/.git" ] || [ -L "$r/.git" ]; then
              LOC_NO_TRUST=1
              return 1
            fi
            r=${r%/*}
            [ -n "$r" ] || break
          done
          ;;
      esac
      ;;
    *)
      root=$d
      while [ ! -e "$root/.git" ] && [ ! -L "$root/.git" ]; do
        [ "$root" != / ] || return 0
        root=${root%/*}
        [ -n "$root" ] || root=/
      done
      [ "$(rgit -C "$root" rev-parse --show-toplevel 2>/dev/null)" = "$root" ] || return 1
      ;;
  esac
  case $full in
    "$root"/*) ;;
    *) return 1 ;;
  esac
  [ -f "$full" ] && [ ! -L "$full" ] || return 1
  rev=$(trusted_commit "$root") || {
    case $? in
      2) LOC_NO_TRUST=2 ;;
      *) LOC_NO_TRUST=1 ;;
    esac
    return 1
  }
  line=$(rgit -C "$root" -c core.quotePath=false ls-tree --full-tree "$rev" -- "${full#"$root"/}" 2>/dev/null) || return 1
  case $line in
    *"$NL"* | '') return 1 ;;
  esac
  meta=${line%%"$TAB"*}
  [ "${line#*"$TAB"}" = "${full#"$root"/}" ] || return 1
  case $meta in
    '100644 blob '* | '100755 blob '*) want=${meta##* } ;;
    *) return 1 ;;
  esac
  have=$(rgit -C "$root" hash-object --no-filters -- "$full" 2>/dev/null) || return 1
  [ -n "$want" ] && [ "$want" = "$have" ]
}

worktree=''
if [ "${1:-}" = --worktree ]; then
  [ $# -ge 2 ] || usage
  worktree=$2
  shift 2
fi
[ $# -ge 1 ] || usage
verb=$1
shift
if [ -z "$worktree" ]; then
  worktree=$(rgit rev-parse --show-toplevel 2>/dev/null) || die 2 "not inside a git work tree"
fi
worktree=$(cd -P -- "$worktree" 2>/dev/null && pwd -P) || die 2 "--worktree: not a directory"
cd "$worktree" || die 2 "--worktree: cannot enter it"

# launch_context: a flight worker's step context from the session record its
# launcher wrote (scripts/worker-session-record.sh), for each field the caller
# left unset, so the worker runs this script bare instead of exporting the
# fields in front of it. Only a record for this very worktree, naming a flight
# branch, counts; SPEC and TASK_IDS stay empty, as they are for a flight.
launch_context() {
  local rec=${PLANWRIGHT_WORKER_SESSION_RECORD:-} line r_wt='' r_unit='' r_base=''
  [ -n "$rec" ] && [ -f "$rec" ] && [ ! -L "$rec" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in
      worktree_root=*) r_wt=${line#worktree_root=} ;;
      unit_branch=*) r_unit=${line#unit_branch=} ;;
      pr_base=*) r_base=${line#pr_base=} ;;
    esac
  done <"$rec"
  [ "$r_wt" = "$worktree" ] || return 0
  case $r_unit in
    planwright/flight/?*) ;;
    *) return 0 ;;
  esac
  [ -n "${PLANWRIGHT_STEP_UNIT_KIND+x}" ] || export PLANWRIGHT_STEP_UNIT_KIND=flight
  [ -n "${PLANWRIGHT_STEP_BRANCH+x}" ] || export PLANWRIGHT_STEP_BRANCH="$r_unit"
  [ -n "${PLANWRIGHT_STEP_WORKTREE+x}" ] || export PLANWRIGHT_STEP_WORKTREE="$worktree"
  case $r_base in
    ?*/?*) [ -n "${PLANWRIGHT_STEP_BASE_BRANCH+x}" ] || export PLANWRIGHT_STEP_BASE_BRANCH="${r_base#*/}" ;;
  esac
  return 0
}
launch_context
# What git knows fills any field still unset; an exported one that disagrees
# with git is refused.
if [ "$verb" != audit ]; then
  # end runs after its step: the branch and kind the context carried were
  # checked at begin, and a step that moved the branch still gets its record.
  [ "$verb" != end ] || unset PLANWRIGHT_STEP_BRANCH PLANWRIGHT_STEP_UNIT_KIND
  [ -f "$script_dir/step-context.sh" ] && [ -r "$script_dir/step-context.sh" ] \
    || die 2 "step-context.sh is missing or unreadable (broken install)"
  # shellcheck source=scripts/step-context.sh
  . "$script_dir/step-context.sh"
  step_context_derive "$worktree" step-run || exit 2
fi
cache="$worktree/.claude/steps"

# The context was checked against git above, before any step ran; a step that
# then moved the branch must still get its record, so the writer derives the
# branch and kind afresh rather than comparing them with the stale export.
sr() (
  no_git_selectors
  unset PLANWRIGHT_STEP_BRANCH PLANWRIGHT_STEP_UNIT_KIND
  exec /bin/sh "$SR" --worktree "$worktree" "$@"
)

# A slot taken for an owner is released on every exit until its record is
# written or, for begin, its pending state hands it to end.
work='' SLOT_HELD='' SLOT='' ROW_POOL='' OWNER=''
# The guard clears only once the helper has freed the slot (or found it free),
# so a failed release is retried on exit; `unpooled` frees nothing.
release_slot() {
  local result
  [ -n "$SLOT_HELD" ] || return 0
  result=$(PLANWRIGHT_STEP_POOL_HOLD='' "$SP" release "$ROW_POOL" "$OWNER" ${SLOT:+--slot "$SLOT"}) || return 1
  case $result in released* | none) SLOT_HELD='' ;; *) return 1 ;; esac
}
CLAIM_HELD=''
cleanup() {
  release_slot || printf 'step-run: warning: the slot of pool %s could not be released\n' "$ROW_POOL" >&2
  # A claim this end took and did not finish is spent with it.
  [ -z "$CLAIM_HELD" ] || rm -f "$CLAIMED" 2>"$work/rm.err" \
    || printf 'step-run: warning: the claim %s could not be removed (%s)\n' "$(shown "$CLAIMED")" "$(shown "$(sed -n 1p "$work/rm.err")")" >&2
  [ -z "$work" ] || rm -rf "$work"
}
trap cleanup EXIT
work=$(mktemp -d "${TMPDIR:-/tmp}/step-run.XXXXXX") || die 4 "cannot create a temporary directory"

# field <line> <n>: the line's n-th tab-separated field, empty kept.
field() { printf '%s\n' "$1" | cut -f "$2"; }

# run_dir <id>: the run's directory, refused unless the helper issued it.
run_dir() {
  is_run "$1" || die 2 "--run: not a run id"
  [ ! -L "$worktree/.claude" ] && [ ! -L "$cache" ] || die 2 "the record cache holds a symlink; refusing it"
  [ -d "$cache/$1" ] && [ ! -L "$cache/$1" ] || die 2 "--run: no such run in the cache"
  printf '%s' "$cache/$1"
}

# put_state <path>: write stdin to a runner-state file through a temporary
# file beside it, refusing a symbolic link at the name.
put_state() {
  local tmp
  [ ! -L "$1" ] || die 4 "runner state ${1##*/} is a symbolic link; refusing it"
  tmp=$(mktemp -- "$(dirname "$1")/.runner-XXXXXX") || die 4 "cannot write runner state"
  if ! { cat >"$tmp" && mv -f -- "$tmp" "$1"; }; then
    rm -f "$tmp"
    die 4 "cannot write runner state"
  fi
}

# chain_runs <run>: the runs of the run's resume chain, first run first, the
# run itself excluded.
chain_runs() {
  local f="$cache/$1/runner-resume" r
  [ -f "$f" ] && [ ! -L "$f" ] || return 0
  for r in $(head -n 1 "$f" | cut -f 3); do
    is_run "$r" && [ -d "$cache/$r" ] && printf '%s\n' "$r"
  done
}

# rows_run <run>: the run whose resolved lists a re-fire reads, the first run
# of the run's resume chain (the run itself when it resumes nothing).
rows_run() {
  local r
  for r in $(chain_runs "$1") "$1"; do
    printf '%s' "$r"
    return
  done
}

# --- resolve ----------------------------------------------------------------
cmd_resolve() {
  local run='' points=() att='' rc p dir
  while [ $# -gt 0 ]; do
    case $1 in
      --run)
        [ $# -ge 2 ] || usage
        run=$2
        shift 2
        ;;
      --attended | --unattended)
        att=$1
        shift
        ;;
      -*) usage ;;
      *)
        points+=("$1")
        shift
        ;;
    esac
  done
  [ ${#points[@]} -ge 1 ] && [ -n "$att" ] || usage
  dir=$(run_dir "$run") || exit $?
  "$RS" "${points[@]}" --explain "$att" >"$work/rows"
  rc=$?
  cat "$work/rows"
  for p in "${points[@]}"; do
    is_in_run_point "$p" || continue
    awk -F '\t' -v P="$p" '$3 == P' "$work/rows" >"$work/point-rows"
    if [ -s "$work/point-rows" ] || [ "$rc" -eq 0 ]; then
      put_state "$dir/runner-rows-$p" <"$work/point-rows"
    else
      # A failed re-resolution leaves no stale rows to host a step from.
      [ -L "$dir/runner-rows-$p" ] || rm -f "$dir/runner-rows-$p"
    fi
  done
  exit "$rc"
}

# --- resume -----------------------------------------------------------------
cmd_resume() {
  local run='' from='' frun fpoint dir head first chain line ref step rhead rend hosting session path
  while [ $# -gt 0 ]; do
    case $1 in
      --run | --from) [ $# -ge 2 ] || usage ;;
      *) usage ;;
    esac
    case $1 in
      --run) run=$2 ;;
      --from) from=$2 ;;
    esac
    shift 2
  done
  frun=${from%%:*}
  fpoint=${from#*:}
  is_run "$frun" && [ "$from" = "$frun:$fpoint" ] || die 2 "--from: not <run>:<point> with a six-digit run id"
  is_in_run_point "$fpoint" || die 2 "--from: $fpoint is not an in-run point /execute-task wires"
  dir=$(run_dir "$run") || exit $?
  run_dir "$frun" >/dev/null || exit $?
  [ "$frun" != "$run" ] || die 2 "--from: a run cannot resume itself"
  chain=$(chain_runs "$frun" | tr '\n' ' ')
  chain="$chain$frun"
  first=${chain%% *}
  printf '%s\t%s\t%s\n' "$first" "$fpoint" "$chain" >"$work/resume" || die 4 "cannot write runner state"
  put_state "$dir/runner-resume" <"$work/resume"
  head=$(rgit rev-parse --verify -q 'HEAD^{commit}') || die 4 "cannot read the worktree's HEAD"
  sr lookup resume --run "$frun" --point "$fpoint" --head "$head" >"$work/prefix"
  case $? in
    0 | 3) ;;
    *) die 4 "the resume lookup failed" ;;
  esac
  while IFS= read -r line; do
    # Fields by position: a tab is IFS whitespace, so read would merge an
    # empty session into its neighbours.
    ref=$(field "$line" 2) step=$(field "$line" 3) rhead=$(field "$line" 4)
    rend=$(field "$line" 5) hosting=$(field "$line" 6) session=$(field "$line" 7)
    path=$(field "$line" 8)
    [ -n "$ref" ] || continue
    load_record "$worktree/$path" || die 4 "the record a resume skip stands on cannot be read"
    set -- --run "$run" --point "$fpoint" --step "$step" --kind "$REC_KIND" \
      --target "$REC_TARGET" --hosting "$hosting" --backend "$REC_BACKEND" \
      --head "$rhead" --end-head "$rend" --start "$(stamp)" --outcome skipped \
      --skip-code resume --stands-on "$ref"
    [ -z "$session" ] || set -- "$@" --session "$session"
    if [ -n "$REC_FP" ] && [ -n "$REC_DIGEST" ]; then
      set -- "$@" --fingerprint "$REC_FP" --args-digest "$REC_DIGEST"
      [ -z "$REC_REFIRE" ] || set -- "$@" --refire-of "$REC_REFIRE"
    fi
    line=$(sr write "$@") || die 4 "cannot write the resume skip of $step"
    printf 'skipped\t%s\t%s\t%s\t%s\n' "$step" "$line" "$hosting" "${session:--}"
  done <"$work/prefix"
}

# load_record <abs-path>: the record's kind, target, backend, fingerprint,
# args digest, and refire-of into the REC_* values, read through
# step-record.sh list.
load_record() {
  local p=$1 run vals
  run=$(basename "$(dirname "$p")")
  sr list --run "$run" >"$work/list" || return 1
  vals=$(awk -F '\t' -v REL="${p#"$worktree"/}" -v TAB="$TAB" '
    $1 == "record" { if (found) exit; found = ($2 == REL); next }
    found && NF >= 1 && !($1 in v) { v[$1] = substr($0, length($1) + 2) }
    END {
      if (!found) exit 1
      print v["kind"] TAB v["target"] TAB v["backend"] TAB v["fingerprint"] TAB v["args-digest"] TAB v["refire-of"] TAB "."
    }' "$work/list") || return 1
  REC_KIND=$(field "$vals" 1) REC_TARGET=$(field "$vals" 2) REC_BACKEND=$(field "$vals" 3)
  REC_FP=$(field "$vals" 4) REC_DIGEST=$(field "$vals" 5) REC_REFIRE=$(field "$vals" 6)
}

# refired <run>: the step ids a post-pr record of the run already re-fires.
refired() {
  sr list --run "$1" --point post-pr >"$work/post" || die 4 "cannot read the run's records"
  awk -F '\t' '$1 == "record" { s = "" } $1 == "step" { s = $2 } $1 == "refire-of" && $2 != "" && s != "" { print s }' \
    "$work/post" | sort -u
}

# --- refire -----------------------------------------------------------------
cmd_refire() {
  local run='' p r
  [ $# -eq 2 ] && [ "$1" = --run ] || usage
  run=$2
  run_dir "$run" >/dev/null || exit $?
  sr heads --run "$run" --point post-pr >/dev/null
  case $? in
    0) ;;
    3) return 0 ;;
    *) die 4 "cannot read the run's head moves" ;;
  esac
  refired "$run" >"$work/done"
  : >"$work/declared"
  for p in pre-ci pre-pr; do
    r=$(rows_run "$run")
    if [ -f "$cache/$r/runner-rows-$p" ]; then
      cat "$cache/$r/runner-rows-$p" >>"$work/declared"
    else
      printf 'step-run: warning: run %s resolved no %s list; its steps are not re-fired\n' "$r" "$p" >&2
    fi
  done
  awk -F '\t' -v TAB="$TAB" -v DONE="$work/done" '
    BEGIN { while ((getline d < DONE) > 0) done[d] = 1 }
    {
      if ($2 in seen) next
      seen[$2] = 1
      if ($1 == "run" && $16 == "post-pr" && $8 == "command" && !($2 in done))
        print "refire" TAB $2 TAB $3 TAB $7
    }' "$work/declared"
}

# --- command / begin / end ----------------------------------------------------
# row_of <run> <point> <step>: the step's resolved row into the ROW_* values.
row_of() {
  local f="$cache/$1/runner-rows-$2" row
  [ -f "$f" ] && [ ! -L "$f" ] || die 2 "no resolved rows for $2 in run $1; run the resolve verb first"
  row=$(awk -F '\t' -v S="$3" '$2 == S { print; exit }' "$f")
  [ -n "$row" ] || die 2 "step $3 is not in the resolved $2 list"
  IFS=$TAB read -r ROW_DECISION _ _ _ _ ROW_TARGET ROW_HOSTING ROW_KIND ROW_ARGS _ ROW_TIMEOUT \
    _ ROW_LOCATION ROW_POOL ROW_PATHS ROW_REFIRE <<<"$row"
  [ "$ROW_DECISION" = run ] || die 2 "step $3 did not resolve to run"
  case ${4:-command}:$ROW_KIND in
    *:command | session:skill) ;;
    session:prompt) die 2 "step $3 is a prompt step: step-record.sh begin before it runs, then step-record.sh write naming no times or heads" ;;
    *) die 2 "step $3 is not a command step" ;;
  esac
  [ "$ROW_ARGS" != - ] || ROW_ARGS=''
  [ "$ROW_TIMEOUT" != - ] || ROW_TIMEOUT=''
  [ -z "$ROW_TIMEOUT" ] || [[ $ROW_TIMEOUT =~ ^[1-9][0-9]{0,8}$ ]] || die 2 "step $3's resolved timeout is not whole seconds"
  [ "$ROW_POOL" != - ] || ROW_POOL=''
  [ "$ROW_PATHS" != - ] || ROW_PATHS=''
}

parse_step_args() {
  RUN='' POINT='' STEP='' REFIRE_OF='' BACKEND='' OWNER='' SESSION='' EXIT_CODE='' TIMED_OUT='' OUTPUT=''
  OUTCOME=''
  while [ $# -gt 0 ]; do
    case $1 in
      --run | --point | --step | --refire-of | --backend | --owner | --session | --exit | --timed-out | --output | --outcome)
        [ $# -ge 2 ] || usage
        ;;
      *) usage ;;
    esac
    case $1 in
      --outcome) OUTCOME=$2 ;;
      --run) RUN=$2 ;;
      --point) POINT=$2 ;;
      --step) STEP=$2 ;;
      --refire-of) REFIRE_OF=$2 ;;
      --backend) BACKEND=$2 ;;
      --owner) OWNER=$2 ;;
      --session) SESSION=$2 ;;
      --exit) EXIT_CODE=$2 ;;
      --timed-out) TIMED_OUT=$2 ;;
      --output) OUTPUT=$2 ;;
    esac
    shift 2
  done
  DIR=$(run_dir "$RUN") || exit $?
  is_in_run_point "$POINT" || die 2 "--point: not an in-run point"
  is_step "$STEP" || die 2 "--step: not a step id"
  [ -z "$BACKEND" ] || { [[ $BACKEND =~ ^[a-z0-9][a-z0-9-]*$ ]] && [ "${#BACKEND}" -le 64 ]; } \
    || die 2 "--backend: not a backend name"
  [ -z "$SESSION" ] || [[ $SESSION =~ ^[A-Za-z0-9._:-]{1,128}$ ]] || die 2 "--session: not a session id"
  [ -z "$OWNER" ] || [[ $OWNER =~ ^[1-9][0-9]{0,9}$ ]] || die 2 "--owner: not a process id"
  case $OUTCOME in
    '' | passed | applied | halted | failed) ;;
    *) die 2 "--outcome: not passed, applied, halted, or failed" ;;
  esac
  CTX_POINT=$POINT
  ROW_RUN=$RUN ROW_POINT=$POINT
  if [ -n "$REFIRE_OF" ]; then
    case $REFIRE_OF in pre-ci | pre-pr) ;; *) die 2 "--refire-of: not pre-ci or pre-pr" ;; esac
    [ "$POINT" = post-pr ] || die 2 "--refire-of: a re-fire runs at post-pr"
    ROW_POINT=$REFIRE_OF
    ROW_RUN=$(rows_run "$RUN")
  fi
  PENDING="$DIR/runner-pending-$CTX_POINT-$STEP"
  CLAIMED="$DIR/runner-claimed-$CTX_POINT-$STEP"
}

# load_row <hosting-test>: the row, refused before anything is recorded or
# taken when it is not the verb's hosting or, for a re-fire, not a step that
# declares one or one this run already re-fired.
load_row() {
  row_of "$ROW_RUN" "$ROW_POINT" "$STEP" "$1"
  if [ "$ROW_KIND" != command ]; then
    [ -z "$REFIRE_OF$BACKEND$OWNER" ] \
      || die 2 "a $ROW_KIND step takes no re-fire, backend, or slot owner: it runs in the unit's own session"
    case $ROW_HOSTING in
      in-session) ;;
      isolated) die 2 "step $STEP is hosted isolated: step-record.sh begin before the launch of its session, then record it from that session's handoff (step-record.sh write naming no times or heads); one that cannot be spawned runs in-session, step-record.sh begin the skill's first act, and is written with --degraded" ;;
      *) die 2 "step $STEP is hosted $ROW_HOSTING, which resumes another session: step-record.sh begin before the resume, then record it from that session's handoff (step-record.sh write naming no times or heads)" ;;
    esac
    return
  fi
  case $1:$ROW_HOSTING in
    isolated:isolated | session:in-session | session:continue) ;;
    isolated:*) die 2 "step $STEP is hosted $ROW_HOSTING; use begin and end" ;;
    *) die 2 "step $STEP is hosted isolated; use command" ;;
  esac
  if [ -n "$REFIRE_OF" ]; then
    [ "$ROW_REFIRE" = post-pr ] || die 2 "step $STEP declares no refire: post-pr"
    refired "$RUN" >"$work/refired"
    ! grep -Fxq -- "$STEP" "$work/refired" || die 2 "step $STEP was already re-fired in run $RUN"
  fi
}

# context: export the twelve fields' per-step values.
context() {
  local prev moves rc
  sr list --run "$RUN" --point "$CTX_POINT" >"$work/ctx-list" || die 4 "cannot read the run's records"
  prev=$(awk -F '\t' '$1 == "record" && $2 ~ /-step-[a-z-]*\.rec$/ { p = $2 } END { print p }' "$work/ctx-list")
  export PLANWRIGHT_STEP_POINT="$CTX_POINT" PLANWRIGHT_STEP_ID="$STEP"
  export PLANWRIGHT_STEP_PREV_RECORD="${prev:+$worktree/$prev}"
  moves=$(sr heads --run "$RUN" --point "$CTX_POINT")
  rc=$?
  case $rc in
    0 | 3) ;;
    *) die 4 "cannot read the run's head moves" ;;
  esac
  export PLANWRIGHT_STEP_PREV_HEAD="${moves%%"$TAB"*}" PLANWRIGHT_STEP_NEW_HEAD="${moves#*"$TAB"}"
  local v n
  # Copied by indirection: a command substitution would strip a trailing
  # newline that resolve-steps.sh must see to refuse the value.
  for v in SPEC TASK_IDS UNIT_KIND BRANCH BASE_BRANCH WORKTREE PR_NUMBER; do
    n=PLANWRIGHT_STEP_$v
    export "$n=${!n-}"
  done
}

# holders_of <take-stdout> <take-stderr>: one --holder pair per holder into
# HOLDER_ARGS, from an expired take's holder lines, else from the wait report.
holders_of() {
  local hl pid st wt
  HOLDER_ARGS=()
  if grep -q "^holder$TAB" "$1"; then
    while IFS=$TAB read -r _ _ pid st wt; do
      [ "$st" != '(full-suite)' ] || st='the full-suite run'
      case $st in 'the full-suite run') ;; *) st="step $st" ;; esac
      HOLDER_ARGS+=(--holder "pid $pid ($st, worktree $wt)")
    done < <(grep "^holder$TAB" "$1")
    return
  fi
  hl=$(sed -n -e 's/^step-pool: .* waiting up to [0-9]*s on: //p' "$2" 2>/dev/null | tail -n 1)
  [ "$hl" != 'no live holder found' ] || hl=''
  while [ -n "$hl" ]; do
    case $hl in
      *'; pid '*)
        HOLDER_ARGS+=(--holder "${hl%%; pid *}")
        hl="pid ${hl#*; pid }"
        ;;
      *)
        HOLDER_ARGS+=(--holder "$hl")
        hl=''
        ;;
    esac
  done
}

# prepare: the reuse check and the take, shared by command and begin, after
# load_row. Sets STATE (skipped | expired | taken | nested | unpooled | none),
# and for a step that will run START, HEAD0, WAITED, and the pool and
# fingerprint argument lists for its record.
prepare() {
  local hit rc out
  [ -n "$BACKEND" ] || BACKEND=runner
  FP_ARGS=() POOL_ARGS=() HOLDER_ARGS=() REFIRE_ARGS=()
  : >"$work/take.err"
  [ -z "$REFIRE_OF" ] || REFIRE_ARGS=(--refire-of "$REFIRE_OF")
  if [ -n "$ROW_PATHS" ]; then
    local fp digest
    fp=$(sr fingerprint --paths "$ROW_PATHS") || die 4 "cannot fingerprint the declared paths"
    digest=$(/bin/sh "$SR" args-digest "$ROW_ARGS") || die 4 "cannot digest the args"
    FP_ARGS=(--fingerprint "$fp" --args-digest "$digest")
    hit=$(sr lookup reuse --step "$STEP" --target "$ROW_TARGET" --args-digest "$digest" --fingerprint "$fp")
    rc=$?
    if [ "$rc" -eq 0 ]; then
      local ref h0 hosting session
      hit=${hit%%"$NL"*}
      ref=$(field "$hit" 2) hosting=$(field "$hit" 6) session=$(field "$hit" 7)
      h0=$(rgit rev-parse --verify -q 'HEAD^{commit}') || die 4 "cannot read the worktree's HEAD"
      out=$(sr write --run "$RUN" --point "$CTX_POINT" --step "$STEP" --kind command \
        --target "$ROW_TARGET" --hosting "$ROW_HOSTING" --backend "$BACKEND" --head "$h0" \
        --end-head "$h0" --start "$(stamp)" --outcome skipped --skip-code reuse \
        --stands-on "$ref" ${FP_ARGS[@]+"${FP_ARGS[@]}"} ${REFIRE_ARGS[@]+"${REFIRE_ARGS[@]}"}) || die 4 "cannot write the reuse skip"
      printf 'skipped\t%s\t%s\t%s\n' "$out" "$hosting" "${session:--}"
      STATE=skipped
      return
    fi
    [ "$rc" -eq 3 ] || die 4 "the reuse lookup failed"
  fi
  STATE=none WAITED=0 START=$(stamp)
  if [ -n "$ROW_POOL" ]; then
    # The wait report reaches stderr as it is made, not after the wait.
    mkfifo "$work/take.fifo" || die 4 "cannot create a FIFO for the wait report"
    tee "$work/take.err" <"$work/take.fifo" >&2 &
    local teep=$!
    "$SP" take "$ROW_POOL" "$OWNER" --step "$STEP" --worktree "$worktree" \
      >"$work/take.out" 2>"$work/take.fifo"
    rc=$?
    wait "$teep"
    STATE=$(awk -F '\t' 'NR == 1 { print $1 }' "$work/take.out")
    SLOT=$(awk -F '\t' 'NR == 1 && $2 ~ /^[0-9]+$/ { print $2 }' "$work/take.out")
    WAITED=$(awk -F '\t' 'NR == 1 && $3 ~ /^[0-9]+$/ { print $3 }' "$work/take.out")
    WAITED=${WAITED:-0}
    case $rc:$STATE in
      0:taken) SLOT_HELD=yes ;;
      0:nested | 0:unpooled | 3:expired) ;;
      *) die 4 "the pool helper failed (exit $rc)" ;;
    esac
    holders_of "$work/take.out" "$work/take.err"
    POOL_ARGS=(--pool "$ROW_POOL" --wait "$WAITED" ${HOLDER_ARGS[@]+"${HOLDER_ARGS[@]}"})
    [ "$STATE" != unpooled ] || POOL_ARGS+=(--unpooled)
    [ "$STATE" = expired ] || START=$(stamp)
  fi
  HEAD0=$(rgit rev-parse --verify -q 'HEAD^{commit}') || die 4 "cannot read the worktree's HEAD"
}

# finish <outcome> <output-file> [<exit>]: release a taken slot, then write
# the record and print the result line; exit 1 unless passed (or <exit>).
finish() {
  local outcome=$1 output=$2 end_head out session_args=() released=0 was_held=$SLOT_HELD kind_args rc
  kind_args=(--kind "${REC_KIND:-command}")
  [ "${REC_KIND:-command}" = command ] || kind_args+=(--start-source begin)
  release_slot || released=1
  if [ -n "$was_held" ] && [ "$released" -eq 0 ] && [ -f "$PENDING" ] && [ ! -L "$PENDING" ]; then
    sed 's/^state\ttaken$/state\treleased/' "$PENDING" >"$work/pending-released" \
      && put_state "$PENDING" <"$work/pending-released"
  fi
  end_head=$(rgit rev-parse --verify -q 'HEAD^{commit}') || die 4 "cannot read the worktree's HEAD"
  [ -z "$SESSION" ] || session_args=(--session "$SESSION")
  out=$(sr write --run "$RUN" --point "$CTX_POINT" --step "$STEP" "${kind_args[@]}" \
    --target "$ROW_TARGET" --hosting "$ROW_HOSTING" --backend "$BACKEND" ${session_args[@]+"${session_args[@]}"} \
    --head "$HEAD0" --end-head "$end_head" --start "$START" --outcome "$outcome" \
    --excerpt-file "$output" --output "$output" ${POOL_ARGS[@]+"${POOL_ARGS[@]}"} ${FP_ARGS[@]+"${FP_ARGS[@]}"} \
    ${REFIRE_ARGS[@]+"${REFIRE_ARGS[@]}"})
  rc=$?
  if [ "${REC_KIND:-command}" != command ]; then
    rm -f "$CLAIMED" 2>"$work/rm.err" || die 4 "cannot remove the claimed begin $(shown "$CLAIMED") ($(shown "$(sed -n 1p "$work/rm.err")"))"
    CLAIM_HELD=''
    [ "$rc" -ne 2 ] || die 2 "step-record.sh refused the $STEP record (above); the begin is spent, so the step is begun again or recorded by hand"
  fi
  [ "$rc" -eq 0 ] || die 4 "cannot write the step record"
  # A skill end spent its pending begin at the claim; one there now is a newer
  # begin's.
  [ "${REC_KIND:-command}" != command ] || [ ! -f "$PENDING" ] || rm -f "$PENDING"
  printf '%s\t%s\t%s\t%s\n' "$outcome" "$out" "$ROW_HOSTING" "${SESSION:--}"
  if [ "$released" -ne 0 ]; then
    die 4 "the slot of pool $ROW_POOL could not be released for pid $OWNER"
  fi
  [ -z "${3:-}" ] || exit "$3"
  case ${REC_KIND:-command}:$outcome in
    *:passed | skill:applied) exit 0 ;;
  esac
  exit 1
}

# new_output: a fresh output file under the run, opening with any warning the
# take printed (an unpooled run's cause among them).
new_output() {
  local o
  o=$(mktemp "$DIR/output-XXXXXX") || die 4 "cannot create the output file"
  grep '^step-pool: warning: ' "$work/take.err" >"$o" 2>/dev/null || :
  printf '%s' "$o"
}

expired_output() {
  local o
  o=$(new_output) || exit $?
  {
    printf 'step-run: the wait for pool %s passed its bound; the step did not run\n' "$ROW_POOL"
    grep '^step-pool: ' "$work/take.err" || :
  } >>"$o"
  printf '%s' "$o"
}

# mark_args: resolve-steps.sh's hold-mark flags for a taken slot.
mark_args() {
  MARK_ARGS=()
  [ "$STATE" != taken ] || MARK_ARGS=(--pool "$ROW_POOL" --owner "$OWNER")
}

# render_line <output>: the resolver's --line for the step into LINE, which
# validates every context value, the location, and the args; a refusal fails
# the step.
render_line() {
  local args=()
  [ -z "$ROW_ARGS" ] || read -r -a args <<<"$ROW_ARGS"
  ARGV=("$ROW_LOCATION" ${args[@]+"${args[@]}"})
  if ! LINE=$("$RS" "$CTX_POINT" ${MARK_ARGS[@]+"${MARK_ARGS[@]}"} --line "${ARGV[@]}" 2>"$work/ctx.err"); then
    cat "$work/ctx.err" >>"$1"
    cat "$work/ctx.err" >&2
    finish failed "$1"
  fi
  if ! committed_location "$ROW_LOCATION"; then
    if [ "$LOC_NO_TRUST" = 2 ]; then
      printf 'step-run: step %s not run: its location %s is in the worktree its worker session record names, and that record names no usable PR base (pr_base), so this session trusts no commit there; no edit to the location and no fetch makes it runnable, only a relaunch with a task or flight branch, or a planwright/<spec>/spec, spec-rework or amendment-<n> branch, checked out, whose launch record names one\n' \
        "$STEP" "$ROW_LOCATION" >"$work/loc.err"
    elif [ "$LOC_NO_TRUST" = 1 ]; then
      printf 'step-run: step %s not run: its location %s is in a git checkout this session trusts no commit of (its worker session record is unusable or names no usable worktree, the base ref is missing, symbolic or shares no commit with HEAD, or the checkout is nested in that worktree); no edit to the location makes it runnable here, though fetching a missing base ref may\n' \
        "$STEP" "$ROW_LOCATION" >"$work/loc.err"
    else
      printf 'step-run: step %s not run: its location %s is in a git checkout, but not as its trusted commit holds it (HEAD, or the base in the worktree a worker session record names), or git cannot answer for that checkout; put it back, or outside that worktree commit it\n' \
        "$STEP" "$ROW_LOCATION" >"$work/loc.err"
    fi
    cat "$work/loc.err" >>"$1"
    cat "$work/loc.err" >&2
    finish failed "$1"
  fi
}

# group_gone <pgid>: no process of the group is left.
group_gone() { ! kill -0 -- "-$1" 2>/dev/null; }

# end_group <pgid>: TERM the group, then KILL what is left after ten seconds,
# returning once the group is gone.
end_group() {
  local k=0
  kill -TERM -- "-$1" 2>/dev/null
  while ! group_gone "$1" && [ "$k" -lt 10 ]; do
    sleep 1
    k=$((k + 1))
  done
  kill -KILL -- "-$1" 2>/dev/null
  while ! group_gone "$1"; do sleep 1; done
}

caught='' child='' escalator=''
# on_signal <128+n>: forward TERM to the check's group and KILL it ten
# seconds later if it is still there.
on_signal() {
  caught=$1
  stop_group
}
stop_group() {
  [ -n "$child" ] && [ -z "$escalator" ] || return 0
  kill -TERM -- "-$child" 2>/dev/null
  set -m
  (
    sleep 10
    kill -KILL -- "-$child" 2>/dev/null
  ) &
  escalator=$!
  set +m
}

cmd_command() {
  parse_step_args "$@"
  [ -z "$OWNER" ] || die 2 "--owner: command's slot owner is its own process"
  [ -z "$EXIT_CODE$TIMED_OUT$OUTPUT" ] || usage
  OWNER=$$
  load_row isolated
  prepare
  [ "$STATE" != skipped ] || exit 0
  local o rc killer=''
  if [ "$STATE" = expired ]; then
    o=$(expired_output) || exit $?
    finish failed "$o"
  fi
  context
  mark_args
  o=$(new_output) || exit $?
  render_line "$o"
  # The check runs in its own process group, so a timeout or a signal ends
  # everything it started before the slot is released. A signal reaching this
  # script is forwarded to the group and held until the group is gone.
  trap 'on_signal 129' HUP
  trap 'on_signal 130' INT
  trap 'on_signal 143' TERM
  set -m
  (
    [ "$STATE" != taken ] || export PLANWRIGHT_STEP_POOL_HOLD="$ROW_POOL:$OWNER"
    # The compute router runs the check on fleet_compute_host when one is set
    # and the command maps to a compute kind; otherwise it execs the command.
    if [ -x "$CR" ]; then exec "$CR" -- "${ARGV[@]}" </dev/null >>"$o" 2>&1; fi
    exec "${ARGV[@]}" </dev/null >>"$o" 2>&1
  ) &
  child=$!
  if [ -n "$ROW_TIMEOUT" ]; then
    (
      sleep "$ROW_TIMEOUT"
      : >"$work/timed-out"
      kill -TERM -- "-$child" 2>/dev/null
      sleep 10
      kill -KILL -- "-$child" 2>/dev/null
    ) &
    killer=$!
  fi
  set +m
  [ -z "$caught" ] || stop_group
  while :; do
    wait "$child"
    rc=$?
    kill -0 "$child" 2>/dev/null || break
  done
  [ -z "$killer" ] || kill -TERM -- "-$killer" 2>/dev/null
  [ -z "$escalator" ] || kill -TERM -- "-$escalator" 2>/dev/null
  if [ -n "$caught" ] || [ -e "$work/timed-out" ]; then
    end_group "$child"
  fi
  if [ -n "$caught" ]; then
    printf 'step-run: stopped by signal %s; ended by the runner\n' "$((caught - 128))" >>"$o"
    finish failed "$o" "$caught"
  fi
  if [ -e "$work/timed-out" ]; then
    printf 'step-run: timed out after %ss; ended by the runner\n' "$ROW_TIMEOUT" >>"$o"
    finish failed "$o"
  fi
  [ "$rc" -eq 0 ] || printf 'step-run: exited %s\n' "$rc" >>"$o"
  if [ "$rc" -eq 0 ]; then finish passed "$o"; else finish failed "$o"; fi
}

# begin_session_step: begin's in-session skill arm, after load_row. The start
# is this script's clock, so the record end writes needs no hand-set time.
begin_session_step() {
  local o
  START=$(stamp)
  HEAD0=$(rgit rev-parse --verify -q 'HEAD^{commit}') || die 4 "cannot read the worktree's HEAD"
  o=$(new_output) || exit $?
  printf 'state\tnone\nkind\t%s\nstart\t%s\nhead\t%s\nbackend\tin-session\nsession\t%s\noutput\t%s\ntarget\t%s\nhosting\tin-session\n' \
    "$ROW_KIND" "$START" "$HEAD0" "$SESSION" "$o" "$ROW_TARGET" >"$work/pending" \
    || die 4 "cannot write runner state"
  put_state "$PENDING" <"$work/pending"
  printf 'begun\t%s\tin-session\t%s\n' "$START" "${SESSION:--}"
}

cmd_begin() {
  parse_step_args "$@"
  [ -z "$EXIT_CODE$TIMED_OUT$OUTPUT$OUTCOME" ] || usage
  [ ! -e "$PENDING" ] && [ ! -L "$PENDING" ] || die 2 "step $STEP at $CTX_POINT in run $RUN already has a pending begin; run end first"
  claim_absent
  load_row session
  if [ "$ROW_KIND" != command ]; then
    begin_session_step
    return
  fi
  [ -n "$OWNER" ] || die 2 "--owner: required, the unit session's process"
  prepare
  [ "$STATE" != skipped ] || exit 0
  local o
  if [ "$STATE" = expired ]; then
    o=$(expired_output) || exit $?
    finish failed "$o"
  fi
  context
  mark_args
  o=$(new_output) || exit $?
  render_line "$o"
  {
    printf 'state\t%s\nowner\t%s\nslot\t%s\nstart\t%s\nhead\t%s\nwaited\t%s\nbackend\t%s\nsession\t%s\nrefire-of\t%s\noutput\t%s\npool\t%s\ntarget\t%s\nhosting\t%s\n' \
      "$STATE" "$OWNER" "$SLOT" "$START" "$HEAD0" "$WAITED" "$BACKEND" "$SESSION" "$REFIRE_OF" "$o" "$ROW_POOL" \
      "$ROW_TARGET" "$ROW_HOSTING"
    [ ${#FP_ARGS[@]} -eq 0 ] || printf 'fingerprint\t%s\ndigest\t%s\n' "${FP_ARGS[1]}" "${FP_ARGS[3]}"
    local i
    for ((i = 1; i < ${#HOLDER_ARGS[@]}; i += 2)); do printf 'holder\t%s\n' "${HOLDER_ARGS[$i]}"; done
  } >"$work/pending" || die 4 "cannot write runner state"
  put_state "$PENDING" <"$work/pending"
  # The pending state now carries the slot to end.
  SLOT_HELD=''
  printf 'run\t%s\n' "$LINE"
}

cmd_end() {
  parse_step_args "$@"
  [ -z "$REFIRE_OF$BACKEND$OWNER" ] || die 2 "end takes the re-fire, backend, and owner from begin"
  [ -f "$PENDING" ] && [ ! -L "$PENDING" ] || die 2 "no pending begin for $STEP at $CTX_POINT in run $RUN"
  local k v fp='' digest='' o='' pool='' state_file=$PENDING
  ROW_TARGET='' ROW_HOSTING='' REC_KIND=command
  HOLDER_ARGS=()
  REC_KIND=$(awk -F '\t' '$1 == "kind" { print $2; exit }' "$PENDING")
  case ${REC_KIND:=command} in
    command)
      [ -z "$OUTCOME" ] || die 2 "--outcome: a command step's outcome is its --exit"
      [[ $EXIT_CODE =~ ^[0-9]{1,3}$ ]] || die 2 "--exit: not an exit code"
      [ -z "$TIMED_OUT" ] || [[ $TIMED_OUT =~ ^[1-9][0-9]{0,8}$ ]] || die 2 "--timed-out: not whole seconds"
      ;;
    skill)
      [ -z "$EXIT_CODE$TIMED_OUT" ] || die 2 "--exit, --timed-out: a skill step's outcome is its --outcome"
      [ -n "$OUTCOME" ] || die 2 "--outcome: required for a skill step"
      # One end per begin: the hard link fails when another end holds the
      # claim, and the begin is gone before any record is written. `-n` keeps
      # a symlink at the claim from being followed into a directory.
      claim_absent
      if ! ln -n "$PENDING" "$CLAIMED" 2>"$work/ln.err"; then
        die 2 "the begin for $STEP at $CTX_POINT could not be claimed ($(shown "$(sed -n 1p "$work/ln.err")")); another end may hold it"
      fi
      CLAIM_HELD=yes
      [ -f "$CLAIMED" ] && [ ! -L "$CLAIMED" ] || die 4 "the claimed begin $(shown "$CLAIMED") is not a regular file"
      rm -f "$PENDING" 2>"$work/rm.err" || die 4 "cannot spend the pending begin $(shown "$PENDING") ($(shown "$(sed -n 1p "$work/rm.err")"))"
      state_file=$CLAIMED
      ;;
    *) die 4 "the pending begin for $STEP names no step kind this script records; record the step by hand and remove $(shown "$PENDING")" ;;
  esac
  while IFS=$TAB read -r k v; do
    case $k in
      state) STATE=$v ;;
      owner) OWNER=$v ;;
      slot) SLOT=$v ;;
      start) START=$v ;;
      head) HEAD0=$v ;;
      waited) WAITED=$v ;;
      backend) BACKEND=$v ;;
      session) [ -n "$SESSION" ] || SESSION=$v ;;
      refire-of) REFIRE_OF=$v ;;
      output) o=$v ;;
      pool) pool=$v ;;
      target) ROW_TARGET=$v ;;
      hosting) ROW_HOSTING=$v ;;
      holder) HOLDER_ARGS+=(--holder "$v") ;;
      fingerprint) fp=$v ;;
      digest) digest=$v ;;
    esac
  done <"$state_file"
  # The record and the slot come from begin's state, whatever the resolved
  # row says now (or if it is gone); `released` is a retry after an earlier
  # end freed the slot.
  ROW_POOL=$pool
  case $STATE in
    taken) SLOT_HELD=yes ;;
    released) STATE=taken ;;
  esac
  [ -n "$ROW_TARGET" ] && [ -n "$ROW_HOSTING" ] || die 4 "the pending begin for $STEP names no target or hosting"
  FP_ARGS=() POOL_ARGS=() REFIRE_ARGS=()
  [ -z "$REFIRE_OF" ] || REFIRE_ARGS=(--refire-of "$REFIRE_OF")
  # The fingerprint the step ran over, as begin took it.
  [ -z "$fp" ] || FP_ARGS=(--fingerprint "$fp" --args-digest "$digest")
  if [ -n "$ROW_POOL" ] && [ "$STATE" != none ]; then
    POOL_ARGS=(--pool "$ROW_POOL" --wait "$WAITED" ${HOLDER_ARGS[@]+"${HOLDER_ARGS[@]}"})
    [ "$STATE" != unpooled ] || POOL_ARGS+=(--unpooled)
  fi
  case $o in "$DIR"/output-*) ;; *) o='' ;; esac
  case ${o#"$DIR"/output-} in */* | '') o='' ;; esac
  [ -z "$o" ] || { [ -f "$o" ] && [ ! -L "$o" ]; } || o=''
  [ -n "$o" ] || o=$(new_output) || exit $?
  if [ -n "$OUTPUT" ]; then
    cat -- "$OUTPUT" >>"$o" 2>/dev/null || printf 'step-run: the output file could not be read\n' >>"$o"
  fi
  [ "$REC_KIND" = command ] || finish "$OUTCOME" "$o"
  if [ -n "$TIMED_OUT" ]; then
    printf "step-run: timed out after %ss; ended by the session's shell tool\n" "$TIMED_OUT" >>"$o"
    finish failed "$o"
  fi
  [ "$EXIT_CODE" -eq 0 ] || printf 'step-run: exited %s\n' "$EXIT_CODE" >>"$o"
  if [ "$EXIT_CODE" -eq 0 ]; then finish passed "$o"; else finish failed "$o"; fi
}

# --- audit ------------------------------------------------------------------
# The audit may read another session's worktree, so its git reads keep the
# caller's configuration (a reader's fsmonitor and hooks overrides), clearing
# only the repository selectors; rgit clears both.
git_keep_config() (
  unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
  exec git "$@"
)

# audit_fresh <completion head> <head> <last: 1|0> <base or empty>: whether a
# completion counts at the head. The last point stands past its completion
# only behind clean two-parent merges, each tree exactly what the merge
# yields (a conflict resolution or an edit made in the merge is new work),
# and given a base, only of commits it already holds.
audit_fresh() {
  local f tree
  git_keep_config merge-base --is-ancestor "$1" "$2" 2>/dev/null || return 1
  [ "$3" = 1 ] && [ "$1" != "$2" ] || return 0
  git_keep_config rev-list --first-parent --parents "$1..$2" >"$work/after" 2>/dev/null || return 1
  while read -r -a f; do
    [ "${#f[@]}" -eq 3 ] || return 1
    [ -z "$4" ] || git_keep_config merge-base --is-ancestor "${f[2]}" "$4" 2>/dev/null || return 1
    tree=$(git_keep_config merge-tree --write-tree --no-messages "${f[1]}" "${f[2]}" 2>/dev/null) || return 1
    [ "$tree" = "$(git_keep_config rev-parse --verify -q "${f[0]}^{tree}")" ] || return 1
  done <"$work/after"
}

# What the audit tells the writer of a skill record whose target is a pipeline
# entry skill.
ENTRY_REMEDY="target is a pipeline entry skill, which no point runs as a step, so no corrected start settles it; in a fresh run, record the step with the kind and target its point resolves (step-run.sh resolve prints them), then the point's completion (never edit a written record)"

cmd_audit() {
  local through='' head='' base='' points=() p rc kind pt hd gaps jr judged='' ev_runs=() ev_id ev_pt last='' cur='' decided='' stale='' drun='' dhd='' any=0 pg=0 g line unrun=0 entry_gap=0 entry_ids entry_told=''
  while [ $# -gt 0 ]; do
    case $1 in
      --through | --head | --base) [ $# -ge 2 ] || usage ;;
      *) usage ;;
    esac
    case $1 in
      --through) through=$2 ;;
      --head) head=$2 ;;
      --base) base=$2 ;;
    esac
    shift 2
  done
  is_in_run_point "$through" || die 2 "--through: not an in-run point"
  if [ -n "$head" ]; then
    [[ $head =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || die 2 "--head: not a full commit id"
  else
    head=$(git_keep_config rev-parse --verify -q 'HEAD^{commit}') || die 4 "cannot read the worktree's HEAD"
  fi
  if [ -n "$base" ]; then
    case $base in -*) die 2 "--base: not a revision" ;; esac
    base=$(git_keep_config rev-parse --verify -q "$base^{commit}") || die 2 "--base: no such commit"
  fi
  for p in pre-implementation pre-ci convergence pre-pr post-pr; do
    points+=("$p")
    [ "$p" != "$through" ] || break
  done
  "$RS" "${points[@]}" --explain --unattended >"$work/rows" 2>"$work/resolve.err"
  rc=$?
  if [ "$rc" -gt 1 ]; then
    cat "$work/resolve.err" >&2
    die 4 "the configured cadence did not resolve (resolve-steps exit $rc)"
  fi
  /bin/sh "$SR" --worktree "$worktree" list --effective >"$work/records" || die 4 "cannot read the step records"
  /bin/sh "$SR" --worktree "$worktree" untrue >"$work/untrue" \
    || die 4 "cannot run the step-record truth check over the step records (step-record.sh untrue)"
  # Records are untrusted: run, kind and point come from the path and must
  # agree with the stored fields, and a head counts only in commit-id form.
  # Per point: `point`, then one `cand` per run holding its completion (newest
  # run first) with that run's step gaps, or `none` with the gaps over all runs.
  : >"$work/side" || die 4 "cannot write runner state"
  awk -F '\t' -v PTS="${points[*]}" -v SIDE="$work/side" '
    function hex(v) { return v ~ /^[0-9a-f]+$/ && (length(v) == 40 || length(v) == 64) }
    function flush(   ok) {
      if (!inrec) return
      inrec = 0
      nk = split("run point type step kind start end head end-head outcome refire-of skip-code", KEYS, " ")
      for (ki = 1; ki <= nk; ki++) if (!(KEYS[ki] in F)) F[KEYS[ki]] = ""
      if (bad) return
      if (F["run"] != R || F["point"] != K) { if (!((R, K) in runbad)) { runbad[R, K] = 1; print "run\t" R "\t" K >SIDE }; return }
      if (T == "done" && F["type"] == "completion") {
        if (hex(F["head"])) { done[R, K] = F["head"]; if (!(R in hasrun)) { hasrun[R] = 1; runs[++nruns] = R } }
        return
      }
      # A re-fire record belongs to the declaring point, never to the point in its path.
      if (T != "step" || F["type"] != "step" || F["step"] !~ /^[a-z][a-z0-9-]*$/ || F["refire-of"] != "") return
      o = F["outcome"]
      if (o !~ /^[a-z]+$/) o = "malformed"
      key = R SUBSEP K SUBSEP F["step"]
      if (!(key in S)) ord[++no] = key
      S[key] = "step\t" R "\t" K "\t" F["step"] "\t" (hex(F["head"]) ? F["head"] : "-") "\t" (hex(F["end-head"]) ? F["end-head"] : "-") "\t" o "\t" (F["skip-code"] == "" ? "-" : F["skip-code"])
      ok = (o == "passed" || o == "applied" || o == "skipped") && hex(F["end-head"])
      # A model-session step cannot run in zero seconds without moving the head.
      if ((o == "passed" || o == "applied") && (F["kind"] == "skill" || F["kind"] == "prompt") \
          && length(F["start"]) > 0 && F["start"] == F["end"] && (length(F["end-head"]) == 0 || F["end-head"] == F["head"])) {
        ok = 0; o = "0unrun"
      }
      if (!ok && o == "ok") o = "malformed"
      # A record the step-record truth check would refuse covers nothing: the
      # step is reported unaudited, not done.
      if (ok && ((R ":" K ":" substr(b, 1, 3), F["step"]) in untrue)) {
        ok = 0; o = untrue[R ":" K ":" substr(b, 1, 3), F["step"]] == "pipeline-entry" ? "0entry" : "unaudited"
      }
      st[R, K, F["step"]] = ok ? "ok" : o
      seen_any[K, F["step"]] = 1
      if (ok) ever[K, F["step"]] = 1
      else lastbad[K, F["step"]] = o
    }
    function gaps_of(p, r,    j, id, s, out) {
      out = ""
      for (j = 1; j <= nr[p]; j++) {
        id = req[p, j]
        if (r != "") s = ((r, p, id) in st) ? st[r, p, id] : ""
        else s = ever[p, id] ? "ok" : (((p, id) in seen_any) ? lastbad[p, id] : "")
        if (s == "ok") continue
        out = out (out == "" ? "" : " ") (s == "" ? "missing:" id : s == "0unrun" ? "unrun:" id : s == "0entry" ? "entry:" id : s == "unaudited" ? "unaudited:" id : "failed:" id ":" s)
      }
      return out == "" ? "-" : out
    }
    FILENAME == ARGV[1] {
      if ($1 != "skip" && $2 != "" && !(($3, $2) in want)) { want[$3, $2] = 1; req[$3, ++nr[$3]] = $2 }
      next
    }
    FILENAME == ARGV[2] { untrue[$1, $2] = $4; next }
    $1 == "record" {
      flush(); inrec = 1; bad = 0; split("", F)
      n = split($2, part, "/"); b = part[n]; R = part[n - 1]; T = ""; K = ""
      if (R !~ /^[0-9][0-9][0-9][0-9][0-9][0-9]$/ || b !~ /^[0-9][0-9][0-9]-(step|done)-[a-z][a-z-]*\.rec$/) bad = 1
      else { T = substr(b, 5, 4); K = substr(b, 10, length(b) - 13) }
      next
    }
    $0 == "" { flush(); next }
    inrec { k = $1; if ((k in F) && k != "excerpt" && k != "warning" && k != "holder") bad = 1; F[k] = substr($0, length(k) + 2) }
    END {
      flush()
      for (i = 1; i <= no; i++) print S[ord[i]] >SIDE
      np = split(PTS, P, " ")
      for (i = 1; i <= np; i++) {
        p = P[i]
        if (!nr[p]) continue
        print "point\t" p
        c = 0
        for (r = nruns; r >= 1; r--) if ((runs[r], p) in done) { print "cand\t" p "\t" done[runs[r], p] "\t" gaps_of(p, runs[r]) "\t" runs[r]; c++ }
        if (!c) print "none\t" p "\t-\t" gaps_of(p, "")
      }
    }' "$work/rows" "$work/untrue" "$work/records" >"$work/plan" || die 4 "cannot read the step records"
  while IFS=$TAB read -r kind pt hd gaps jr; do
    [ "$kind" != point ] || last=$pt
  done <"$work/plan"
  # emit_gaps <point> <gaps>: one line per gap the plan names.
  emit_gaps() {
    local w
    [ "$2" != - ] || return 0
    for w in $2; do
      case $w in
        missing:*) printf 'gap\t%s\tmissing\t%s\n' "$1" "${w#missing:}" ;;
        failed:*) printf 'gap\t%s\tfailed\t%s\n' "$1" "${w#failed:}" ;;
        unrun:*)
          printf 'gap\t%s\tunrun\t%s\n' "$1" "${w#unrun:}"
          unrun=1
          ;;
        unaudited:*) printf 'gap\t%s\tunaudited\t%s\n' "$1" "${w#unaudited:}" ;;
        entry:*)
          printf 'gap\t%s\tunaudited\t%s\n' "$1" "${w#entry:}"
          entry_gap=1
          ;;
      esac
    done
  }
  # emit_mismatches <point> <run> <completion-head>: a record of the deciding
  # run that does not match the branch it claims (head, run or outcome).
  emit_mismatches() {
    local k r q s sh eh o sc
    while IFS=$TAB read -r k r q s sh eh o sc; do
      [ "$r" = "$2" ] && [ "$q" = "$1" ] || continue
      if [ "$k" = run ]; then
        printf 'gap\t%s\tmismatch\trun\n' "$1"
      elif [ "$k" != step ]; then
        continue
      elif [ "$eh" != - ] && ! git_keep_config merge-base --is-ancestor "$eh" "$3" 2>/dev/null; then
        printf 'gap\t%s\tmismatch\thead:%s\n' "$1" "$s"
      elif [ "$sh" != - ] && [ "$eh" != - ] && ! git_keep_config merge-base --is-ancestor "$sh" "$eh" 2>/dev/null; then
        printf 'gap\t%s\tmismatch\thead:%s\n' "$1" "$s"
      elif [ "$o" = skipped ] && { [ "$sc" = - ] || { [ "$sc" != resume ] && [ "$sh" != - ] && [ "$sh" != "$eh" ]; }; }; then
        printf 'gap\t%s\tmismatch\toutcome:%s\n' "$1" "$s"
      elif [ "$o" != skipped ] && [ "$sc" != - ]; then
        printf 'gap\t%s\tmismatch\toutcome:%s\n' "$1" "$s"
      else
        continue
      fi
      pg=1
    done <"$work/side"
  }
  # finish_point: report the point the loop was reading.
  finish_point() {
    [ -n "$cur" ] || return 0
    [ -z "$drun" ] || emit_mismatches "$cur" "$drun" "$dhd"
    g=${decided:--}
    if [ -z "$decided" ] && [ -n "$stale" ]; then
      printf 'gap\t%s\tstale\t%s\n' "$cur" "${stale%%"$TAB"*}"
      g=${stale#*"$TAB"}
      pg=1
    fi
    if [ "$g" != - ]; then
      emit_gaps "$cur" "$g"
      pg=1
    fi
    if [ "$pg" -eq 0 ]; then printf 'covered\t%s\n' "$cur"; else any=1; fi
  }
  set -f
  while IFS=$TAB read -r kind pt hd gaps jr; do
    case $kind in
      point)
        finish_point
        cur=$pt decided='' stale='' drun='' dhd='' pg=0
        ;;
      cand)
        [ -z "$decided" ] || continue
        if audit_fresh "$hd" "$head" "$([ "$pt" = "$last" ] && echo 1 || echo 0)" "$base"; then
          decided=$gaps stale='' drun=$jr dhd=$hd judged="$judged $jr:$cur"
        elif [ -z "$stale" ]; then
          stale="$hd$TAB$gaps"
        fi
        ;;
      none)
        printf 'gap\t%s\tincomplete\t-\n' "$pt"
        pg=1
        decided=$gaps
        ;;
    esac
  done <"$work/plan"
  finish_point
  set +f
  if [ -n "$judged" ]; then
    entry_ids=$(awk -F '\t' '$4 == "pipeline-entry" { printf "%s ", $1 }' "$work/untrue") \
      || die 4 "cannot read the step-record truth check's output"
    for jr in $judged; do ev_runs+=(--run "${jr%%:*}"); done
    /bin/sh "$SEA" --worktree "$worktree" --records "$work/records" "${ev_runs[@]}" >"$work/events" \
      || [ $? -eq 1 ] || die 4 "cannot judge the step records against the session events"
    while IFS=$TAB read -r kind ev_id pt gaps; do
      # A run that decided one point can hold superseded records of another.
      case " $judged " in *" ${ev_id%:*} "*) ;; *) continue ;; esac
      ev_pt=${ev_id#*:}
      ev_pt=${ev_pt%%:*}
      case $kind in
        fault)
          # No Skill call anchors a record naming a pipeline entry skill, so
          # the events' advice to correct its start would settle nothing. A
          # fault without that advice states a fact of the record and stays.
          case " $entry_ids" in
            *" $ev_id "*)
              case $gaps in
                *"step-record.sh supersede"*)
                  case " $entry_told " in *" $ev_id "*) continue ;; esac
                  entry_told="$entry_told $ev_id"
                  gaps=$ENTRY_REMEDY
                  ;;
              esac
              ;;
          esac
          printf 'gap\t%s\tfault\t%s %s: %s\n' "$ev_pt" "$ev_id" "$pt" "$gaps"
          any=1
          ;;
        unverified) printf 'note\t%s\tunverified\t%s %s: %s\n' "$ev_pt" "$ev_id" "$pt" "$gaps" ;;
      esac
    done <"$work/events"
  fi
  line="audit${TAB}complete${TAB}$head"
  [ "$any" -eq 0 ] || line="audit${TAB}gaps${TAB}$head"
  [ "$unrun" -eq 0 ] || echo "step-run: an unrun gap is a skill or prompt record that started and ended in the same second with no head move, so it is no evidence the step ran; record the step skipped with reason missing in a fresh run (never edit a written record)" >&2
  [ "$entry_gap" -eq 0 ] || echo "step-run: an unaudited gap here is a skill record whose $ENTRY_REMEDY" >&2
  printf '%s\n' "$line"
  [ "$any" -eq 0 ]
}

# A PLANWRIGHT_STEP_* name outside the documented set (resolve-steps.sh
# --check-env owns the list) would be dropped without a word: every verb that
# writes, runs or audits refuses it, and the read-only resolve warns.
env_rc=0
env_msg=$("$RS" --check-env 2>&1) || env_rc=$?
if [ "$env_rc" -eq 6 ]; then
  printf '%s\n' "$env_msg" >&2
  [ "$verb" = resolve ] || exit 2
fi

case $verb in
  audit) cmd_audit "$@" ;;
  resolve) cmd_resolve "$@" ;;
  resume) cmd_resume "$@" ;;
  refire) cmd_refire "$@" ;;
  command) cmd_command "$@" ;;
  begin) cmd_begin "$@" ;;
  end) cmd_end "$@" ;;
  *) usage ;;
esac
