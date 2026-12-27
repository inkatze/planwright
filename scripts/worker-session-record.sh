#!/bin/sh
# worker-session-record.sh — write a dispatched worker's session record: the
# launch-time inputs its command guard trusts.
#
# Usage: worker-session-record.sh write <worktree> [<launch-id> | --session <handle>]
#          [--base <branch> | --base-from-pr]
#          [--scratch | --fresh-scratch] [--mise-task-edit] [--lefthook-edit]
#          [--spec-branch <branch>] [--launcher mission-control]
#          [--root <dir>] [--quiet]
#        worker-session-record.sh path <worktree>
#
# path prints the worktree's own record path (below) and writes nothing.
#
# --quiet is the launchers' form: they discard this script's stderr, and the
# one warning a launch still shows, that full_suite_command added no
# declaration, goes to descriptor 3, which they point at their own stderr.
#
# Resolves, once, from the worktree the worker will run in:
#   policy             worker_self_approval through the overlay layers,
#                      last value wins, read at the repository's primary
#                      checkout (as the policy guard reads its knobs), so an
#                      edit inside the worker's own worktree governs nothing;
#                      an unknown member, a malformed value, or a failed read
#                      resolves to the empty list
#   unit_branch        the branch checked out there, when it is a task or
#                      flight branch (otherwise omitted)
#   worktree_root      the worktree's canonical top level
#   pr_base            <remote>/<branch>: the checked-out branch's remote
#                      (origin when unset) and that remote's default branch
#                      as recorded locally, else main, when that branch is a
#                      unit branch or a kickoff-scoped spec PR branch
#                      (planwright/<spec>/spec, spec-rework or amendment-<n>,
#                      narrower than spec_branch's grammar below); omitted on
#                      any other branch, or when the remote's name falls
#                      outside its grammar. The command guard and the step
#                      runner hold the worktree's trusted files to its merge
#                      base, so a record without it trusts none
#   stack_base        <remote>/<branch>: the base of a stacked pull request
#                      (one whose base is another feature branch), from
#                      --base <branch> or, with --base-from-pr, the PR's
#                      baseRefName read once from gh (the one network call,
#                      made only on request, kept only from an open PR whose
#                      head is in this repository); omitted when it is the
#                      default base, outside the branch grammar, or unknown,
#                      and on any branch but a unit branch. It is the one
#                      branch besides the default base a worker's base merge
#                      may take (scripts/policy-guard.sh,
#                      scripts/converge-sync-main.sh --base)
#   worker_base_merge  the human-gates knob (omitted when it cannot be read)
#   draft_rewrite      the human-gates knob, from the core, adopter, and
#                      machine-local layers only (scripts/resolve-policy-knob.sh;
#                      omitted when it cannot be read, which reads as deny)
#   launcher           mission-control only for a launch given --launcher
#                      mission-control, which mission-control-launch.sh passes
#                      for the workers it launches; never read from config,
#                      the checkout or the environment, omitted otherwise
#   author             `<user.name> <<user.email>>` from the primary checkout's
#                      git config at launch, which the branch-sync push holds
#                      every replaced commit to (omitted when either is unset)
#   record_key         the record's own file name less `.record`, which names
#                      the session's audit log in every copy of the record
#   scratch_root       with --scratch, the worktree's scratch root, a short
#                      directory outside the fleet home that
#                      scripts/fleet-scratch.sh places and records, whatever
#                      the launch id: created owner-only when absent and kept,
#                      contents and all, when present, so every plain stop,
#                      recover, and relaunch of the worker finds the same
#                      root. It must be this user's own directory, reached
#                      through no symlink; one that is not is omitted with a
#                      warning, which leaves the worker without the scratch
#                      arm. The launcher exports the recorded root as the
#                      worker's TMPDIR; the rung's final close (`stop
#                      --final`, which a reap makes) removes it (an
#                      earlier-layout worktree root still in use beside the
#                      worker is left: scripts/fleet-stop-lib.sh), and
#                      `fleet-cleanup.sh worktree` removes it whatever its use.
#                      --fresh-scratch replaces a root left from an earlier
#                      worktree at the same path first, for a launcher that
#                      has just created the worktree.
#                      --session <handle> gives one session of several
#                      sharing a worktree a root of its own, keyed by
#                      <hash-of-worktree-root>-<hash-of-handle>, so a
#                      session's final close removes its files alone, never
#                      another session's
#   mise_task_edit     `1` only for a launch given --mise-task-edit, the launch-time
#                      opt-in that lets the own-branch arm write the four mise
#                      task-file names (mise.toml, .mise.toml, mise-tasks/,
#                      .mise-tasks/) inside the worktree. Never read from config,
#                      the checkout or the environment; omitted otherwise, and a
#                      fresh launch without the flag drops it, a recover or
#                      relaunch keeps what its launch recorded
#   lefthook_edit      `1` only for a launch given --lefthook-edit, the launch-time
#                      opt-in that lets the own-branch arm write the lefthook
#                      config names (lefthook.<ext>, lefthook/) inside the
#                      worktree, and nothing else. Same provenance and
#                      lifecycle as mise_task_edit, and independent of it
#   spec_branch        the spec PR branch (planwright/<spec>/<name>) a launch given
#                      --spec-branch names, omitted otherwise: the policy guard
#                      lets that session fast-forward its flight branch to it and
#                      sync the checked-out branch with the PR base, and on an
#                      amendment-<n> or spec-rework branch push that clean
#                      merge, and nothing else; a sign-off branch
#                      (planwright/<spec>/spec) takes only a lone base merge
#                      and a clean-merge push instead
#                      (docs/permission-matcher-model.md). Never read from
#                      config, the checkout or the command
#   hook_exclude       worker_hook_exclude as a comma-joined list, omitted
#                      when unset or when any member falls outside
#                      [A-Za-z0-9_-]; the launcher exports it as
#                      LEFTHOOK_EXCLUDE (scripts/fleet-dispatch-env.sh)
#   check_commands     worker_check_commands, last value wins, read at the
#                      primary checkout like the policy, a malformed overlay
#                      layer or a failed read dropping it, then the stack
#                      commands builder-guards.sh --worker-checks detects there
#                      unless worker_stack_checks is false; its `;`-separated
#                      declarations trimmed, empty ones skipped, and those past
#                      2048 bytes dropped with a warning. The guard parses each
#                      declaration and drops a malformed one. Last comes the
#                      one line /execute-task starts the full suite with, when
#                      the repository names a command in full_suite_command
#                      (scripts/full-suite-command.sh reads it): the detached
#                      starter and the suite runner by their paths under the
#                      root the worker resolves, `<int>` as the run id, the
#                      named words. That root is --root's, for a launcher that
#                      hands the worker one, else the one
#                      scripts/fleet-dispatch-env.sh exports to it. A value or
#                      a root that cannot be used adds nothing, and the line
#                      alone is dropped first where the 2048 bytes or the
#                      record's size would be passed, each with a warning.
#                      Omitted when empty
#   audit_log_home     <fleet-home>/allow-audit, owner-only, where the guard
#                      appends a line per approval to <record-name>.log. Every
#                      write first prunes the logs there older than
#                      worker_audit_log_retention_days days (read like the
#                      policy; its default when it cannot be read). An
#                      unusable home is omitted with a warning, which leaves
#                      the worker without either write arm
#   launch_backend     stream-json or headless-oneshot when the launcher asks
#                      for a headless session through
#                      PLANWRIGHT_LAUNCH_BACKEND (omitted otherwise); scripts/offload-dispatch.sh reads it so a
#                      headless unit never opens a tmux window
# and writes them as `key=value` lines to
# <fleet-home>/session-records/<hash-of-worktree-root>.record, owner-only, by
# an atomic rename, printing the path. Each <hash> is `git hash-object`'s, in
# the repository's object format. A <launch-id> (16 to 64 lowercase hex
# digits) names a record for that launch alone, <hash>-<launch-id>.record, so
# a launch that loses a race to another never rewrites the winner's. The
# launcher exports that path to the worker as
# PLANWRIGHT_WORKER_SESSION_RECORD. With --session <handle> (the field
# grammar, never with a <launch-id>) the record is
# <hash-of-worktree-root>-<hash-of-handle>.record, that session's alone, and
# names that session's own scratch root. Every write also copies the record to
# the worktree's own path, <hash-of-worktree-root>.record (the same file when
# there is neither a launch id nor a session), so the latest launch into a
# worktree leaves its record at a path fixed by the worktree alone: the
# draft-rewrite readers (scripts/policy-guard.sh, scripts/worker-branch-sync.sh)
# find it there, never through the environment. The record lies outside the worktree (a
# fleet home inside it is refused), so nothing the worker writes there reaches
# it. A relaunch writes a fresh record from current config: the same file
# without a launch id, a new one with. `fleet-cleanup.sh worktree` removes
# every record for a worktree it reclaims.
#
# Exit: 0 written; 1 the record could not be resolved or written; 2 usage.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH

me=worker-session-record.sh
# The check_commands bound, scripts/worker-command-guard.sh's MAX_CHECKS_LEN
# (they change together).
MAX_CHECKS_LEN=2048
# The record size every reader accepts (scripts/worker-command-guard.sh,
# scripts/policy-guard.sh, scripts/worker-branch-sync.sh,
# scripts/converge-sync-main.sh; they change together).
MAX_RECORD_SIZE=4096
# Seconds the stack detection may take at a launch.
STACK_DETECT_SECONDS=10
script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 1

die() {
  printf '%s: %s\n' "$me" "$1" >&2
  exit "${2:-1}"
}

# The policy guard's valid_branch grammar, which re-checks every stack_base.
branch_grammar_ok() {
  case $1 in
    '' | -* | /* | */ | *//* | *..* | *[!A-Za-z0-9._/+@-]* | *.lock | *.lock/* | */.* | .* | *.) return 1 ;;
    HEAD | @) return 1 ;;
  esac
  [ "${#1}" -le 255 ]
}

usage="usage: $me write <worktree> [<launch-id> | --session <handle>] [--base <branch> | --base-from-pr] [--scratch | --fresh-scratch] [--mise-task-edit] [--lefthook-edit] [--spec-branch <branch>] [--launcher mission-control] [--root <dir>] [--quiet] | path <worktree>"
[ "$#" -ge 2 ] || die "$usage" 2
verb=$1
case $verb in
  write) ;;
  path) [ "$#" = 2 ] || die "$usage" 2 ;;
  *) die "$usage" 2 ;;
esac
wt_arg=$2
shift 2
launcher=''
launch_id=''
have_id=0
session=''
stack_arg=''
have_base=0
want_scratch=0
mise_task_edit=0
lefthook_edit=0
spec_branch=
root_arg=''
quiet=0
while [ "$#" -gt 0 ]; do
  case $1 in
    --scratch | --fresh-scratch)
      [ "$want_scratch" = 0 ] || die "$usage" 2
      want_scratch=1
      [ "$1" = --scratch ] || want_scratch=2
      shift
      ;;
    --base-from-pr)
      [ "$have_base" = 0 ] || die "$usage" 2
      have_base=2
      shift
      ;;
    --base)
      [ "$#" -ge 2 ] && [ "$have_base" = 0 ] || die "$usage" 2
      branch_grammar_ok "$2" || die "--base is outside the branch grammar" 2
      stack_arg=$2
      have_base=1
      shift 2
      ;;
    --mise-task-edit)
      [ "$mise_task_edit" = 0 ] || die "$usage" 2
      mise_task_edit=1
      shift
      ;;
    --lefthook-edit)
      [ "$lefthook_edit" = 0 ] || die "$usage" 2
      lefthook_edit=1
      shift
      ;;
    --spec-branch)
      [ "$#" -ge 2 ] && [ -z "$spec_branch" ] || die "$usage" 2
      case $2 in
        planwright/flight/* | planwright/*/task-*) die "--spec-branch names a spec PR branch, never a unit branch" 2 ;;
        planwright/[a-z0-9]*/[a-z0-9]*) ;;
        *) die "--spec-branch must be planwright/<spec>/<name>" 2 ;;
      esac
      case $2 in
        *[!a-z0-9/.-]* | */ | *//* | *..* | *.lock) die "--spec-branch is outside the branch grammar (lowercase letters, digits, . - and one / between segments)" 2 ;;
      esac
      spec_branch=$2
      shift 2
      ;;
    --launcher)
      [ "$#" -ge 2 ] && [ -z "$launcher" ] && [ "$2" = mission-control ] || die "$usage" 2
      launcher=$2
      shift 2
      ;;
    --root)
      [ "$#" -ge 2 ] && [ -z "$root_arg" ] || die "$usage" 2
      case $2 in
        /*) ;;
        *) die "--root must be an absolute path" 2 ;;
      esac
      root_arg=$2
      shift 2
      ;;
    --quiet)
      quiet=1
      shift
      ;;
    --session)
      [ "$#" -ge 2 ] && [ -z "$session" ] && [ "$have_id" = 0 ] || die "$usage" 2
      case $2 in
        '' | -* | . | .. | *[!A-Za-z0-9._=@:-]*) die "the session handle is outside the handle grammar (no leading dash, letters, digits and . _ = @ : - only)" 2 ;;
      esac
      session=$2
      shift 2
      ;;
    -*) die "$usage" 2 ;;
    *)
      [ "$have_id" = 0 ] && [ -z "$session" ] || die "$usage" 2
      have_id=1
      launch_id=$1
      shift
      ;;
  esac
done
if [ "$have_id" = 1 ]; then
  case $launch_id in
    '' | *[!0-9a-f]*) die "the launch id must be 16 to 64 lowercase hex digits" 2 ;;
  esac
  [ "${#launch_id}" -ge 16 ] && [ "${#launch_id}" -le 64 ] || die "the launch id must be 16 to 64 lowercase hex digits" 2
fi

# Descriptor 3 carries the full_suite_command warning; without --quiet, or
# from a caller that opened none, it is stderr. Neither a closed descriptor
# nor a pipe with no reader may cost the worker its record.
if [ "$quiet" = 0 ] || ! (: >&3) 2>/dev/null; then
  if (: 3>&2); then exec 3>&2; else exec 3>/dev/null; fi
fi

suite_warn() {
  # Its own stdout, not a redirect on printf: bash 3.2 sends what a failed
  # write left in its buffer to stdout, which carries the record's path.
  (
    trap '' PIPE
    exec >&3
    printf '%s: full_suite_command: %s; no suite command is declared for the worker\n' "$me" "$1"
  ) 2>/dev/null || :
}

# The worktree is named by its argument alone: an inherited repository
# selector would point every git read below at another repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

gitq() {
  d=$1
  shift
  GIT_OPTIONAL_LOCKS=0 git -C "$d" "$@" 2>/dev/null </dev/null
}

wt=$(cd -P -- "$wt_arg" 2>/dev/null && pwd -P) || die "not a directory: the worktree"
top=$(gitq "$wt" rev-parse --show-toplevel) || die "not a git worktree"
wt=$(cd -P -- "$top" 2>/dev/null && pwd -P) || die "the worktree top level does not resolve"
# One record line per field: a control character in the path would split one.
case $wt in
  *[[:cntrl:]]*) die "the worktree path holds a control character" ;;
esac

if [ "$verb" = path ]; then
  home=$(/bin/sh "$script_dir/fleet-state.sh" root 2>/dev/null </dev/null) || die "cannot resolve the fleet home"
  case $home in
    /*) ;;
    *) die "the fleet home is not an absolute path" ;;
  esac
  dir=$(cd -P -- "$home/session-records" 2>/dev/null && pwd -P) || die "the record directory does not exist"
  wt_key=$(printf '%s' "$wt" | git hash-object --stdin 2>/dev/null) || die "cannot name the record"
  printf '%s\n' "$dir/$wt_key.record"
  exit 0
fi

# The primary checkout, where policy is read (scripts/policy-guard.sh,
# policy_root).
primary=''
common=$(gitq "$wt" rev-parse --path-format=absolute --git-common-dir) || common=''
case $common in
  /*/.git) primary=${common%/.git} ;;
esac
[ -n "$primary" ] && [ -d "$primary" ] || primary=''

policy=''
if [ -n "$primary" ]; then
  raw=$(cd -- "$primary" && PLANWRIGHT_REPO_ROOT=$primary /bin/sh "$script_dir/resolve-config-knob.sh" \
    --key worker_self_approval --type globlist --fallback '' --degrade '' 2>/dev/null </dev/null) || raw=''
  for m in $raw; do
    case $m in
      own-branch | scratch)
        case " $policy " in
          *" $m "*) ;;
          *) policy="${policy:+$policy }$m" ;;
        esac
        ;;
      *)
        policy=''
        break
        ;;
    esac
  done
fi

hook_exclude=''
if [ -n "$primary" ]; then
  raw=$(cd -- "$primary" && PLANWRIGHT_REPO_ROOT=$primary /bin/sh "$script_dir/resolve-config-knob.sh" \
    --key worker_hook_exclude --type globlist --fallback '' --degrade '' 2>/dev/null </dev/null) || raw=''
  for m in $raw; do
    case $m in
      '' | *[!A-Za-z0-9_-]*)
        hook_exclude=''
        break
        ;;
      *) hook_exclude="${hook_exclude:+$hook_exclude,}$m" ;;
    esac
  done
fi

# The check commands, read strictly: a malformed overlay layer drops the whole
# list rather than letting a lower layer's wider list through.
check_commands=''
if [ -n "$primary" ]; then
  raw=$(cd -- "$primary" && PLANWRIGHT_REPO_ROOT=$primary PLANWRIGHT_CONFIG_STRICT_OVERLAYS=1 \
    /bin/sh "$script_dir/config-get.sh" worker_check_commands 2>/dev/null </dev/null) || {
    rc=$?
    raw=''
    # Exit 3 is a key no layer sets, which declares nothing.
    [ "$rc" = 3 ] \
      || printf '%s: worker_check_commands could not be read (a malformed overlay layer?); the worker gets no check commands\n' "$me" >&2
  }
  case $raw in
    *[[:cntrl:]]*)
      raw=''
      printf '%s: worker_check_commands holds a control character; the worker gets no check commands\n' "$me" >&2
      ;;
  esac
  # Past four times the bound the list is dropped whole, which keeps the
  # split below from running long over a runaway value.
  if [ "${#raw}" -gt $((MAX_CHECKS_LEN * 4)) ]; then
    raw=''
    printf '%s: worker_check_commands is far past %s bytes; the worker gets no check commands\n' "$me" "$MAX_CHECKS_LEN" >&2
  fi
  # The detected stack's routine commands follow the declared ones. Detection
  # reads the primary checkout's git index, never the worker's worktree. The
  # catalog comes from the layers alone, never the launch environment, and a
  # run that warns (an overlay that did not apply), fails, overruns the bound
  # or has no scratch file adds none, aloud: the seed's wider list would
  # otherwise stand in for the narrowing an overlay meant.
  knob=$(cd -- "$primary" && PLANWRIGHT_REPO_ROOT=$primary /bin/sh "$script_dir/resolve-config-knob.sh" \
    --key worker_stack_checks --type enum --values 'true false' --fallback false --degrade false </dev/null) || knob=false
  if [ "$knob" = true ]; then
    errf=$(mktemp "${TMPDIR:-/tmp}/worker-session-record.XXXXXX" 2>/dev/null) || errf=''
    stack=''
    if [ -z "$errf" ] || ! stack=$(unset PLANWRIGHT_GUARD_CATALOG && cd -- "$primary" && PLANWRIGHT_REPO_ROOT=$primary \
      /bin/sh "$script_dir/bounded-run.sh" -k 2 "$STACK_DETECT_SECONDS" \
      /bin/bash "$script_dir/builder-guards.sh" --worker-checks . 2>"$errf" </dev/null) || [ -s "$errf" ]; then
      stack=''
      printf '%s: the stack could not be detected; the worker gets no stack check commands\n' "$me" >&2
    fi
    [ -z "$errf" ] || rm -f "$errf"
    stack=$(printf '%s' "$stack" | tr '\n' ';')
    case $stack in
      *[[:cntrl:]]*)
        stack=''
        printf '%s: the stack check commands hold a control character; the worker gets none\n' "$me" >&2
        ;;
    esac
    raw=${raw:+$raw;}$stack
  fi
  dropped=0
  while [ -n "$raw" ]; do
    decl=${raw%%;*}
    case $raw in
      *';'*) raw=${raw#*;} ;;
      *) raw='' ;;
    esac
    decl=$(printf '%s' "$decl" | sed 's/^ *//; s/ *$//')
    [ -n "$decl" ] || continue
    next=${check_commands:+$check_commands;}$decl
    if [ "${#next}" -gt "$MAX_CHECKS_LEN" ]; then
      dropped=1
      continue
    fi
    check_commands=$next
  done
  [ "$dropped" = 0 ] \
    || printf '%s: worker_check_commands is longer than %s bytes; the declarations past it are dropped\n' "$me" "$MAX_CHECKS_LEN" >&2
fi

# worker_root: the planwright root the worker's own root chain answers with,
# from the two variables the launch exports to it.
worker_root() {
  wr_pw=$root_arg
  wr_cp=$root_arg
  if [ -z "$root_arg" ]; then
    wr_env=$(cd -- "$wt" && /bin/sh "$script_dir/fleet-dispatch-env.sh" --print 2>/dev/null </dev/null) || return 1
    wr_pw=$(printf '%s\n' "$wr_env" | sed -n 's/^PLANWRIGHT_ROOT=//p' | head -n 1)
    wr_cp=$(printf '%s\n' "$wr_env" | sed -n 's/^CLAUDE_PLUGIN_ROOT=//p' | head -n 1)
  fi
  (cd -- "$wt" && PLANWRIGHT_ROOT=$wr_pw CLAUDE_PLUGIN_ROOT=$wr_cp \
    /bin/sh "$script_dir/resolve-root.sh" install 2>/dev/null </dev/null)
}

# The repository's one named suite command, as the one line /execute-task
# starts it with. It goes last, so it never displaces another declaration.
own_checks=$check_commands
suite_decl=''
suite=$(trap '' PIPE && cd -- "$wt" && /bin/sh "$script_dir/full-suite-command.sh" 2>&3 </dev/null) || suite=''
if [ -n "$suite" ]; then
  root=$(worker_root) || root=''
  case $root in
    # The path is a declaration's first word, which holds no `=`.
    '' | *[!A-Za-z0-9._/:@%,+-]*) suite_warn "the installed planwright path does not resolve, or holds a character no declaration may" ;;
    *)
      if [ -f "$root/scripts/detached-run.sh" ] && [ -f "$root/scripts/full-suite-run.sh" ]; then
        suite_decl="$root/scripts/detached-run.sh start -- $root/scripts/full-suite-run.sh --run <int> -- $suite"
      else
        suite_warn "the installed planwright copy lacks the suite scripts"
      fi
      ;;
  esac
fi
if [ -n "$suite_decl" ]; then
  check_commands=${own_checks:+$own_checks;}$suite_decl
  if [ "${#check_commands}" -gt "$MAX_CHECKS_LEN" ]; then
    check_commands=$own_checks
    suite_decl=''
    suite_warn "its declaration would take the check commands past $MAX_CHECKS_LEN bytes"
  fi
fi

checked_out=$(gitq "$wt" symbolic-ref --quiet --short HEAD) || checked_out=''
unit=$checked_out
case $unit in
  planwright/flight/task-*) unit='' ;;
  planwright/flight/*) printf '%s\n' "$unit" | grep -Eq '^planwright/flight/[a-z0-9][a-z0-9-]*-[0-9a-f]{8}$' || unit='' ;;
  planwright/*/task-*) printf '%s\n' "$unit" | grep -Eq '^planwright/[a-z0-9][a-z0-9-]*/task-[0-9]+[a-z]?(\.[0-9]+[a-z]?)?(-[0-9]+[a-z]?(\.[0-9]+[a-z]?)?)?$' || unit='' ;;
  *) unit='' ;;
esac

# A kickoff-scoped spec PR branch, in the grammar scripts/policy-guard.sh's
# kickoff_scope_names reads one by (planwright/<spec>/spec, spec-rework or
# amendment-<n>; they change together), is no unit branch but takes the PR
# base a unit branch does: the commits below it are the base's, which the
# session cannot have authored.
pr_branch=$unit
if [ -z "$pr_branch" ] && printf '%s\n' "$checked_out" \
  | grep -Eq '^planwright/[a-z0-9][a-z0-9-]{0,63}/(spec|spec-rework|amendment-[0-9]+)$'; then
  case $checked_out in
    planwright/flight/*) ;;
    *) pr_branch=$checked_out ;;
  esac
fi

pr_base=''
if [ -n "$pr_branch" ]; then
  remote=$(gitq "$wt" config --get "branch.$pr_branch.remote") || remote=''
  case $remote in
    '' | .) remote=origin ;;
  esac
  case $remote in
    [A-Za-z0-9]*) ;;
    *) remote='' ;;
  esac
  case $remote in
    *[!A-Za-z0-9._-]*) remote='' ;;
  esac
  if [ -n "$remote" ]; then
    head=$(gitq "$wt" symbolic-ref --quiet --short "refs/remotes/$remote/HEAD") || head=''
    base=${head#"$remote"/}
    [ -n "$head" ] && [ "$base" != "$head" ] || base=main
    pr_base=$remote/$base
  fi
fi

# A stacked PR's base is another feature branch: the one the launcher names
# with --base, or with --base-from-pr the PR's own baseRefName read once from
# gh, taken only from an open PR whose head is in this repository (gh matches
# a branch name to a closed PR, or to a fork's, too); with neither, none. Kept
# only when it differs from the default base the record names, and only inside
# the branch grammar the guards re-check. A stacked base asked for and not
# recorded gets a stderr warning, since the worker's merge of it is refused
# later; a PR on the default base is not stacked and gets none, and a spec PR
# branch never records one.
stack_base=''
if [ -n "$unit" ] && [ -n "$pr_base" ]; then
  if [ "$have_base" = 2 ] && command -v gh >/dev/null 2>&1; then
    pr_line=$(cd -- "$wt" 2>/dev/null && /bin/sh "$script_dir/bounded-run.sh" 15 gh pr view "$unit" \
      --json baseRefName,state,isCrossRepository --jq '[.state, (.isCrossRepository | tostring), .baseRefName] | join(" ")' \
      2>/dev/null </dev/null | head -n 1) || pr_line=''
    case $pr_line in
      'OPEN false '?*) stack_arg=${pr_line#OPEN false } ;;
      *) stack_arg='' ;;
    esac
  fi
  if [ -n "$stack_arg" ] && [ "$stack_arg" != "${pr_base#*/}" ] && branch_grammar_ok "$stack_arg"; then
    stack_base=${pr_base%%/*}/$stack_arg
  fi
fi
if [ "$have_base" != 0 ] && [ -z "$stack_base" ] && { [ -z "$pr_base" ] || [ "$stack_arg" != "${pr_base#*/}" ]; }; then
  printf '%s: no stacked base recorded (%s): the worktree holds no unit branch, the base is outside the branch grammar, or (with --base-from-pr) no open same-repository PR was read\n' \
    "$me" "${stack_arg:-none read}" | tr -d '\000-\010\013-\037\177' >&2
fi

base_merge=''
if [ -n "$primary" ]; then
  base_merge=$(cd -- "$primary" && PLANWRIGHT_REPO_ROOT=$primary /bin/sh "$script_dir/resolve-policy-knob.sh" \
    worker_base_merge 2>/dev/null </dev/null) || base_merge=''
  case $base_merge in
    allow | deny) ;;
    *) base_merge='' ;;
  esac
fi

# The author identity the branch-sync push compares replaced commits against,
# read at launch so a later edit of the repository config changes nothing.
author=''
if [ -n "$primary" ]; then
  a_name=$(gitq "$primary" config --get user.name) || a_name=''
  a_mail=$(gitq "$primary" config --get user.email) || a_mail=''
  case "$a_name$a_mail" in
    *[[:cntrl:]]* | *'<'* | *'>'*) ;;
    *) [ -z "$a_name" ] || [ -z "$a_mail" ] || author="$a_name <$a_mail>" ;;
  esac
fi

draft_rewrite=''
if [ -n "$primary" ]; then
  draft_rewrite=$(cd -- "$primary" && PLANWRIGHT_REPO_ROOT=$primary /bin/sh "$script_dir/resolve-policy-knob.sh" \
    draft_rewrite 2>/dev/null </dev/null) || draft_rewrite=''
  case $draft_rewrite in
    allow | deny) ;;
    *) draft_rewrite='' ;;
  esac
fi

home=$(/bin/sh "$script_dir/fleet-state.sh" root 2>/dev/null </dev/null) || die "cannot resolve the fleet home"
case $home in
  /*) ;;
  *) die "the fleet home is not an absolute path" ;;
esac
days=''
if [ -n "$primary" ]; then
  days=$(cd -- "$primary" && PLANWRIGHT_REPO_ROOT=$primary /bin/sh "$script_dir/resolve-config-knob.sh" \
    --key worker_audit_log_retention_days --type posint --fallback 30 2>/dev/null </dev/null) || days=''
fi
case $days in
  '' | *[!0-9]*) days=30 ;;
esac
dir=$home/session-records
umask 077
mkdir -p -- "$dir" 2>/dev/null || die "cannot create the record directory"
dir=$(cd -P -- "$dir" && pwd -P) || die "the record directory does not resolve"
case $dir/ in
  "$wt"/*) die "the fleet home lies inside the worktree, where the worker could rewrite its record" ;;
esac

wt_key=$(printf '%s' "$wt" | git hash-object --stdin 2>/dev/null) || die "cannot name the record"
key=$wt_key
[ -z "$launch_id" ] || key=$key-$launch_id
sess_key=''
if [ -n "$session" ]; then
  sess_key=$(printf '%s' "$session" | git hash-object --stdin 2>/dev/null) || die "cannot name the session's record"
  key=$key-$sess_key
fi
rec=$dir/$key.record

# scratch_trusted <dir>: succeed when the scratch root is canonical and one
# the guard can trust: apart from the worktree and the record directory in
# both directions.
scratch_trusted() {
  sm=$(cd -P -- "$1" 2>/dev/null && pwd -P) || return 1
  [ "$sm" = "$1" ] || return 1
  case $sm/ in
    "$wt"/* | "$dir"/*) return 1 ;;
  esac
  case $wt/ in
    "$sm"/*) return 1 ;;
  esac
  case $dir/ in
    "$sm"/*) return 1 ;;
  esac
}

scratch=''
why=''
nl='
'
skey=$wt_key
[ -z "$sess_key" ] || skey=$wt_key-$sess_key
if [ "$want_scratch" != 0 ]; then
  set --
  [ "$want_scratch" != 2 ] || set -- --fresh
  # Its last line is the root, or on failure the reason, whatever stray line
  # a shell prints ahead of either.
  if scratch=$(/bin/sh "$script_dir/fleet-scratch.sh" make "$home" "$skey" "$@" 2>&1 </dev/null); then
    scratch=${scratch##*"$nl"}
  else
    why=${scratch##*"$nl"}
    scratch=''
  fi
  if [ -n "$scratch" ] && ! scratch_trusted "$scratch"; then
    /bin/sh "$script_dir/fleet-scratch.sh" release "$home" "$scratch" >/dev/null 2>&1 </dev/null || :
    why="the root $scratch lies inside the worktree or the record directory"
    scratch=''
  fi
fi
[ "$want_scratch" = 0 ] || [ -n "$scratch" ] \
  || printf '%s: the scratch root is unusable; the worker gets no scratch arm%s\n' "$me" "${why:+ ($why)}" >&2

# audit_make <dir>: create the audit-log home when absent, prune its logs
# past the retention bound, then print its canonical path when the guard can
# trust it. The guard only appends, so pruning is the launch's job.
audit_make() {
  am=$1
  mkdir -- "$am" 2>/dev/null || : # not-a-lock: creating the audit-log home, whose checks follow
  [ -d "$am" ] && [ ! -L "$am" ] || return 1
  [ "$(find "$am" -maxdepth 0 -user "$(id -u)" 2>/dev/null)" = "$am" ] || return 1
  chmod 700 "$am" 2>/dev/null || return 1
  am=$(cd -P -- "$am" 2>/dev/null && pwd -P) || return 1
  case $am/ in
    "$wt"/*) return 1 ;;
  esac
  if [ -n "$scratch" ]; then
    case $am/ in
      "$scratch"/*) return 1 ;;
    esac
  fi
  find "$am" -maxdepth 1 -type f -name '*.log' -mtime +"$days" -exec rm -f -- {} + 2>/dev/null || :
  printf '%s\n' "$am"
}
audit=$(audit_make "$home/allow-audit") || audit=''
[ -n "$audit" ] \
  || printf '%s: the audit-log home is unusable; the worker gets no write arm\n' "$me" >&2
record_lines() {
  printf 'policy=%s\n' "$policy"
  [ -z "$unit" ] || printf 'unit_branch=%s\n' "$unit"
  printf 'worktree_root=%s\n' "$wt"
  [ -z "$pr_base" ] || printf 'pr_base=%s\n' "$pr_base"
  [ -z "$stack_base" ] || printf 'stack_base=%s\n' "$stack_base"
  [ -z "$base_merge" ] || printf 'worker_base_merge=%s\n' "$base_merge"
  [ -z "$draft_rewrite" ] || printf 'draft_rewrite=%s\n' "$draft_rewrite"
  [ -z "$launcher" ] || printf 'launcher=%s\n' "$launcher"
  [ -z "$author" ] || printf 'author=%s\n' "$author"
  [ -z "$scratch" ] || printf 'scratch_root=%s\n' "$scratch"
  [ -z "$audit" ] || printf 'audit_log_home=%s\n' "$audit"
  [ -z "$hook_exclude" ] || printf 'hook_exclude=%s\n' "$hook_exclude"
  [ -z "$check_commands" ] || printf 'check_commands=%s\n' "$check_commands"
  [ "$mise_task_edit" = 0 ] || printf 'mise_task_edit=1\n'
  [ "$lefthook_edit" = 0 ] || printf 'lefthook_edit=1\n'
  [ -z "$spec_branch" ] || printf 'spec_branch=%s\n' "$spec_branch"
  case ${PLANWRIGHT_LAUNCH_BACKEND:-} in
    stream-json | headless-oneshot) printf 'launch_backend=%s\n' "$PLANWRIGHT_LAUNCH_BACKEND" ;;
  esac
  printf 'record_key=%s\n' "$key"
}
# An earlier launch's copy at the worktree's own path goes first, so a write
# that fails part way leaves no stale authority behind. Where the record is
# that path itself, the atomic move below replaces it instead: a live
# session's record is never left missing.
fixed=$dir/$wt_key.record
[ "$rec" = "$fixed" ] || rm -f -- "$fixed"
tmp=$(mktemp "$dir/.$key.XXXXXX") || die "cannot write the record"
write_tmp() {
  record_lines >"$tmp" || {
    rm -f -- "$tmp"
    die "cannot write the record"
  }
}
tmp_fits() {
  size=$(wc -c <"$tmp") || size=''
  size=${size##* }
  [ -n "$size" ] && [ "$size" -le "$MAX_RECORD_SIZE" ]
}
write_tmp
# Every reader refuses a record past MAX_RECORD_SIZE whole, so the check
# commands give way rather than the record, the suite's line first and alone.
if [ -n "$suite_decl" ] && ! tmp_fits; then
  check_commands=$own_checks
  suite_warn "its declaration would take the session record past $MAX_RECORD_SIZE bytes"
  write_tmp
fi
if [ -n "$check_commands" ] && ! tmp_fits; then
  check_commands=''
  printf '%s: the session record would pass %s bytes; the worker gets no check commands\n' "$me" "$MAX_RECORD_SIZE" >&2
  write_tmp
fi
mv -f -- "$tmp" "$rec" || {
  rm -f -- "$tmp"
  die "cannot write the record"
}
# The worktree's own copy lands last, so it never names a launch whose own
# record is missing; any failure leaves no copy rather than an older one.
if [ "$rec" != "$fixed" ]; then
  ftmp=$(mktemp "$dir/.$wt_key.XXXXXX") || {
    rm -f -- "$fixed"
    die "cannot write the worktree's record"
  }
  if ! cp -- "$rec" "$ftmp" || ! mv -f -- "$ftmp" "$fixed"; then
    rm -f -- "$ftmp" "$fixed"
    die "cannot write the worktree's record"
  fi
fi
printf '%s\n' "$rec"
