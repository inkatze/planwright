#!/bin/sh
# orchestrate-meta-step.sh — the single-spec step for the script-launched
# rungs (stream-json-persistent, headless-oneshot), run in the calling
# tower's own session.
#
# Two callers: the meta-tower, after orchestrate-meta-select.sh picks
# `<spec-dir> <id>`, and a single-spec /orchestrate whose unit resolves to
# one of those rungs (which then runs none of its own record steps).
# Either way it carries the step's mechanical part, in the single-spec
# tower's order (skills/orchestrate/SKILL.md, *The dispatch record*):
#
#   1. take the per-spec lock (scripts/orchestrate-lock.sh); another holder is
#      a clean no-op, so a single-spec tower on the same spec excludes this
#      step and the reverse;
#   2. run the execution freshness gate inside the lock: fetch-before-gate
#      (scripts/dispatch-fetch.sh), then the brief's most recent anchor entry
#      as committed at the ref the fetch resolved, compared against the
#      fetch's recomputed anchor;
#   3. write the dispatch record: the core's
#      (scripts/orchestrate-dispatch-record.sh, no dispatch until its launch
#      rules are switched on), then scripts/fleet-dispatch-worktree.sh creates
#      the task branch (the first durable act) and its worktree in the task's
#      work repository, then stamps the runtime marker in the bundle's home;
#   4. release the lock;
#   5. launch the one worker through the rung's own primitive. On the
#      stream-json rung, a step run inside a session mission control launched
#      (its PLANWRIGHT_SESSION_HANDLE names a launcher row) launches the
#      worker as that program's (mission-control-launch.sh adopt): under the
#      name and owner the row gives, then recorded in the launcher's
#      registry. Otherwise, or when that cannot be had (said on stderr), the
#      worker is registered with no owner, and fleet-register.sh says so.
#
# The skill's resource-governance lines and its `orchestrate_dispatch` launch
# tier stay with the caller; this script runs neither.
#
# The gate checks what a script can: the entry parses, its command is a
# sanctioned form naming this bundle, its `Class:` is `meaning` or
# `expression-only`, and a meaning-class entry carries a `Lens-pass:`. The
# record names no writer beyond its class marking, so writer identity is read
# through that marking.
#
# The worker is /execute-task and nothing else: the prompt is copied into a
# private file before it is screened, its first non-blank line must invoke
# /execute-task, and only the screened copy reaches the launch, so this path
# cannot start a tower.
#
# Usage:
#   orchestrate-meta-step.sh dispatch <spec-dir> <id> --backend <rung>
#       --prompt-file <file> [--repo-root <dir>] [-- <extra launch args>...]
#     <spec-dir>   the spec bundle the caller resolved (the meta-tower: as
#                  orchestrate-meta-select.sh printed it), which must be
#                  the bundle the task's work repository resolves, whose root
#                  may lie in that repository, in a holder, or in no
#                  repository.
#     <id>         one task id; the meta step dispatches single units, each
#                  into its work repository (resolve-work-repo.sh --task, run
#                  from the primary checkout), which may not be this one.
#     --backend    stream-json-persistent | headless-oneshot. Other rungs are
#                  refused (exit 2): the harness-native ones belong to the
#                  session itself, print hands the launch to a human, and the
#                  tmux primitive takes no prompt file, only a rendered task
#                  brief (fleet-task-brief.sh).
#     --prompt-file  the worker's prompt; its first non-blank line invokes
#                  /execute-task (or /planwright:execute-task).
#     --repo-root  the primary checkout the step runs from (default:
#                  resolve-root.sh repo --primary).
#     Everything after `--` reaches the rung's launch (the resolved tier).
#   orchestrate-meta-step.sh gate <spec-dir> <id> [--repo-root <dir>]
#     The freshness gate alone, step 2: no lock is taken and nothing is
#     created or launched. The core's dispatch verb asks it.
#
# Report: `meta-step<TAB><key><TAB><value>` lines (lock, record, gate, anchor,
# ref, work, branch, worktree, backend, owner on the stream-json rung (the
# owning program's mission-control token, or none), handle), or on a halt
# `halt<TAB><stage><TAB>
# <reason>`, plus `remedy<TAB><text>` on a park.
#
# Exit codes:
#   0  dispatched: the record written and the worker launched
#   1  a clean no-op: the per-spec lock is held by another tower, the unit
#      is already in flight, or the core's dispatch verb finds it not ready
#   2  usage, a refused input or rung, or a lock or fetch refusal; nothing
#      created
#   4  the unit parked (route to `## Awaiting input`): its task has no work
#      repository to dispatch into, the freshness gate stopped it, its
#      Repository: field differs from the gated ref's, or the core's dispatch
#      verb could not check it; nothing
#      created, and a lock the gate held released
#   5  the dispatch record could not be written, here or in the core; lock
#      released, a marker the primitive stamped cleared, and the core's
#      record ended
#   6  the worker launch failed after the record. The marker is cleared so the
#      unit derives Ready again, and the core's record ended, unless the rung
#      may hold a worker for the
#      unit (see launch_failed), which keeps both. The placed worktree is left
#      for the next dispatch's reconcile.
#   129, 130, 141, 143  ended by a signal; the lock is released, and a marker
#      or core record with no launch behind it is cleared
#
# Portable POSIX sh (bash 3.2 / BSD tooling); no eval, every token
# grammar-checked before it reaches a path or a command.
set -u
set -f
LC_ALL=C
export LC_ALL
unset CDPATH 2>/dev/null || true

me=orchestrate-meta-step
TAB=$(printf '\t')
script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2

spec_parse_sh="$script_dir/spec-parse.sh"
if [ ! -f "$spec_parse_sh" ] || [ ! -r "$spec_parse_sh" ]; then
  printf '%s\n' "$me: spec-parse.sh missing or unreadable: $spec_parse_sh" >&2
  exit 2
fi
# shellcheck source=scripts/spec-parse.sh
. "$spec_parse_sh" || exit 2

die() {
  printf '%s\n' "$me: $1" >&2
  exit "${2:-2}"
}

# relay <file> — a child's stderr with every control character dropped but TAB
# and newline: C0 and DEL bytes, standalone C1 bytes (invalid UTF-8, which
# iconv -c discards), and C1 characters encoded as UTF-8 (C2 80 to C2 9F).
# Valid UTF-8 text survives, so the children's messages stay readable. Where
# iconv is missing, every C1-range byte goes, at the cost of that text.
relay() {
  [ -s "$1" ] || return 0
  if command -v iconv >/dev/null 2>&1; then
    iconv -c -f UTF-8 -t UTF-8 <"$1" 2>/dev/null \
      | LC_ALL=C sed "s/$(printf '\302')[$(printf '\200')-$(printf '\237')]//g" \
      | tr -d '\000-\010\013-\037\177' >&2
  else
    tr -d '\000-\010\013-\037\177\200-\237' <"$1" >&2
  fi
}

usage() {
  die "usage: orchestrate-meta-step.sh dispatch <spec-dir> <id> --backend <stream-json-persistent|headless-oneshot> --prompt-file <file> [--repo-root <dir>] [-- <extra launch args>...] | gate <spec-dir> <id> [--repo-root <dir>]"
}

[ "$#" -ge 1 ] || usage
act=$1
case $act in dispatch | gate) ;; *) usage ;; esac
shift

spec_dir=
task_id=
backend=
prompt_file=
repo_root=
repo_root_given=0
while [ "$#" -gt 0 ]; do
  case $1 in
    --backend | --prompt-file | --repo-root)
      [ "$#" -ge 2 ] || usage
      case $1 in
        --backend) backend=$2 ;;
        --prompt-file) prompt_file=$2 ;;
        --repo-root)
          repo_root=$2
          repo_root_given=1
          ;;
      esac
      shift 2
      ;;
    --)
      shift
      break
      ;;
    -*) usage ;;
    *)
      if [ -z "$spec_dir" ]; then
        spec_dir=$1
      elif [ -z "$task_id" ]; then
        task_id=$1
      else
        usage
      fi
      shift
      ;;
  esac
done
[ -n "$spec_dir" ] && [ -n "$task_id" ] || usage
if [ "$act" = gate ]; then
  [ -z "$backend$prompt_file" ] && [ "$#" -eq 0 ] || usage
else
  [ -n "$backend" ] && [ -n "$prompt_file" ] || usage
fi

# --- input screening (before any side effect) ---------------------------

case $act:$backend in
  gate:* | dispatch:stream-json-persistent | dispatch:headless-oneshot) ;;
  *) die "rung '$(spec_parse_printable "$backend")' is not carried by the meta step (stream-json-persistent, headless-oneshot)" ;;
esac

# The byte screen comes first: grep matches line by line, so an id carrying a
# newline would otherwise pass on its first line alone.
case $task_id in
  '' | *[!0-9.]*) die "task id is not a single id (^[0-9]+(\\.[0-9]+)?\$)" ;;
esac
printf '%s' "$task_id" | grep -Eq '^[0-9]+(\.[0-9]+)?$' \
  || die "task id is not a single id (^[0-9]+(\\.[0-9]+)?\$)"

while [ "$spec_dir" != "${spec_dir%/}" ]; do spec_dir=${spec_dir%/}; done
spec_name=${spec_dir##*/}
case $spec_name in
  '' | flight | *[!a-z0-9-]* | [!a-z0-9]*) die "spec name fails the identifier grammar" ;;
esac
[ "${#spec_name}" -le 64 ] || die "spec name longer than 64"
[ -d "$spec_dir" ] || die "not a spec directory: $(spec_parse_printable "$spec_dir")"

[ "$repo_root_given" -eq 0 ] || [ -n "$repo_root" ] || die "--repo-root is empty"
if [ -z "$repo_root" ]; then
  repo_root=$(/bin/sh "$script_dir/resolve-root.sh" repo --primary 2>/dev/null) \
    || die "the primary checkout did not resolve; pass --repo-root"
fi
[ -d "$repo_root" ] || die "repo root is not a directory"

# The task's work repository receives the worktree, the branch, and the
# worker; a holder session resolves it through the registry, and a refusal
# here, before the lock, creates nothing anywhere.
repo_phys=$(cd "$repo_root" && pwd -P) || die "the repo root cannot be entered"
primary_phys=$(cd "$repo_phys" && env -u PLANWRIGHT_REPO_ROOT /bin/sh "$script_dir/resolve-root.sh" repo --primary 2>/dev/null) \
  || die "the primary checkout did not resolve from --repo-root"
primary_phys=$(cd "$primary_phys" && pwd -P) || die "the primary checkout cannot be entered"
[ "$repo_phys" = "$primary_phys" ] \
  || die "the repo root (--repo-root, else PLANWRIGHT_REPO_ROOT) is not the primary checkout; pass the primary checkout"
spec_phys=$(cd "$spec_dir" && pwd -P) || die "the spec directory cannot be entered"
wr_err=$(mktemp "${TMPDIR:-/tmp}/orchestrate-meta-step.XXXXXX") || exit 2
wr_rc=0
work_root=$(cd "$repo_phys" && env -u PLANWRIGHT_REPO_ROOT /bin/sh "$script_dir/resolve-work-repo.sh" "$spec_phys" --task "$task_id" 2>"$wr_err") || wr_rc=$?
relay "$wr_err"
rm -f "$wr_err"

# task_repository_field <tasks.md> — the task's Repository: field as
# resolve-work-repo.sh --task reads it (class TAB value, empty for none);
# exit 1 when the fields cannot be read.
task_repository_field() {
  trf_fv=$(spec_parse_header_value "$1" Format-version 2>/dev/null) || trf_fv=""
  case $trf_fv in
    1 | 2) return 0 ;;
  esac
  trf_map=$(spec_parse_repository_map "$1") || return 1
  spec_parse_repository_field "$trf_map" "$task_id"
}
routed_field=""
routed_ok=1
[ "$wr_rc" -ne 0 ] || routed_field=$(task_repository_field "$spec_phys/tasks.md") || routed_ok=0
# Exit 5 is a task whose repository resolves to nothing, an operator's fix;
# anything else (no repository owns the spec dir, unreadable Repository:
# fields) is a refused input, the resolver's line above saying which.
case $wr_rc in
  0) ;;
  5)
    printf 'halt\twork-repo\ttask %s has no work repository to dispatch into; nothing was created\n' "$task_id"
    printf 'remedy\t%s\n' "register the task's work repository (work-repo-registry.sh register in its checkout), or name one in the task's Repository: field"
    exit 4
    ;;
  *) die "task $task_id's work repository could not be resolved (resolve-work-repo exit $wr_rc); nothing was created" ;;
esac
work_root=$(cd "$work_root" 2>/dev/null && pwd -P) || die "the work repository cannot be entered"

# The lock lives in the spec directory, and the gate and the record address
# the bundle the work repository resolves: they must be one directory, or a
# tower locking another copy would not exclude this step. The gate reads the
# brief from the bundle's primary view, derived as dispatch-fetch.sh derives
# it: a ref of the work repository, a ref of the holder, or the files.
spec_line=$(cd "$work_root" && env -u PLANWRIGHT_REPO_ROOT /bin/sh "$script_dir/resolve-root.sh" spec --primary --explain 2>/dev/null) \
  || die "the work repository's spec root did not resolve"
# <source> TAB <path> TAB <posture> TAB <view>, the fields dispatch-fetch.sh
# splits the same way.
spec_rest=${spec_line#*"$TAB"}
spec_root=${spec_rest%%"$TAB"*}
spec_rest=${spec_rest#*"$TAB"}
spec_posture=${spec_rest%%"$TAB"*}
primary_spec=$(cd "$spec_root" 2>/dev/null && cd "$spec_name" 2>/dev/null && pwd -P) \
  || die "the work repository's spec root holds no bundle named $spec_name"
[ "$spec_phys" = "$primary_spec" ] \
  || die "the spec directory is not the bundle the work repository resolves; pass that bundle"
store_top=""
case $spec_posture in
  same-repo) store_top=$work_root ;;
  separate-repo)
    store_top=$(cd -P -- "$spec_root" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null) || store_top=""
    [ -z "$store_top" ] || store_top=$(cd -P -- "$store_top" 2>/dev/null && pwd -P) || store_top=""
    ;;
  plain) ;;
  *) die "the work repository's spec root has no known posture" ;;
esac
# An empty top level would match any absolute root below.
[ "$spec_posture" = plain ] || [ -n "$store_top" ] || die "the spec root's repository did not resolve"
spec_rel=""
case $spec_posture:$spec_root in
  plain:*) ;;
  *:"$store_top") spec_rel=$spec_name ;;
  *:"$store_top"/*) spec_rel=${spec_root#"$store_top"/}/$spec_name ;;
  *) die "the spec root is not inside the repository that should hold it, so no ref holds the bundle" ;;
esac

wtmp=$(mktemp -d "${TMPDIR:-/tmp}/orchestrate-meta-step.XXXXXX") || exit 2
lock_held=0
record_written=0
core_recorded=0
core_asked=0
launch_started=0

clear_marker() {
  "$script_dir/orchestrate-marker.sh" clear "$spec_dir" "$task_id" >/dev/null 2>"$wtmp/marker.err" </dev/null && return 0
  relay "$wtmp/marker.err"
  printf '%s\n' "$me: the dispatch marker could not be cleared; the unit reads in flight until it ages out" >&2
}
# core_record record|end: the core's own record of the dispatch, which a launch
# outside this step is held to; its answer in core.out.
core_record() {
  /bin/sh "$script_dir/orchestrate-dispatch-record.sh" "$1" "$spec_dir" "$task_id" --repo-root "$repo_root" \
    >"$wtmp/core.out" 2>"$wtmp/core.err" </dev/null
}
# Ended while the marker still holds the unit: once that is cleared another
# dispatch can record its own, which this would take back.
end_core_record() {
  # A signal can land once the core has answered and before that is read here.
  [ "$core_asked" -eq 0 ] || [ "$(head -n 1 "$wtmp/core.out" 2>/dev/null)" != recorded ] || core_recorded=1
  core_asked=0
  [ "$core_recorded" -eq 1 ] || return 0
  core_recorded=0
  core_record end && return 0
  relay "$wtmp/core.err"
  printf '%s\n' "$me: the core's record of this dispatch could not be ended; the unit's next dispatch replaces it" >&2
}
release_lock() {
  if [ "$lock_held" -eq 1 ]; then
    "$script_dir/orchestrate-lock.sh" release "$spec_dir" --owner-pid "$$" >/dev/null 2>&1 </dev/null || true
    lock_held=0
  fi
}
# shellcheck disable=SC2329 # invoked through the EXIT trap
# A signal can land after the record primitive stamped the marker but before
# its exit status is read; the worktree line it prints only after stamping is
# the evidence then. Here the clear runs before the release; a clear after
# the release (a failed launch) is safe because the marker it removes is
# younger than the liveness window, so no other dispatcher wrote one.
on_exit() {
  if [ "$launch_started" -eq 0 ]; then
    end_core_record
    if [ "$record_written" -eq 1 ] \
      || grep -q "^dispatch${TAB}worktree${TAB}" "$wtmp/record.out" 2>/dev/null; then
      clear_marker
    fi
  fi
  release_lock
  rm -rf "$wtmp"
}
trap on_exit EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 141' PIPE
trap 'exit 143' TERM

# The launch reads only this copy, so the file the caller named cannot be
# swapped between the screen and the launch.
prompt=$wtmp/prompt
if [ "$act" = dispatch ]; then
  cp -- "$prompt_file" "$prompt" 2>/dev/null || die "prompt file missing or unreadable"
  [ -s "$prompt" ] || die "prompt file is empty"
  first_line=$(awk 'NF { print; exit }' "$prompt")
  printf '%s\n' "$first_line" | grep -Eq '^/(planwright:)?execute-task( |$)' \
    || die "the prompt's first line does not invoke /execute-task; the meta step launches workers only"
fi

say() { printf 'meta-step\t%s\t%s\n' "$1" "$2"; }

halt() {
  printf 'halt\t%s\t%s\n' "$1" "$2"
}

park() {
  halt "$1" "$2"
  printf 'remedy\t%s\n' "$3"
  exit 4
}

# field <file> <tag> <key> — the value of a `<tag><TAB><key><TAB><value>` line.
field() {
  awk -F"$TAB" -v t="$2" -v k="$3" '$1 == t && $2 == k { print $3; exit }' "$1"
}

# --- 1. the per-spec lock -----------------------------------------------

if [ "$act" = dispatch ]; then
  lock_rc=0
  "$script_dir/orchestrate-lock.sh" acquire "$spec_dir" --owner-pid "$$" >/dev/null 2>"$wtmp/lock.err" </dev/null || lock_rc=$?
  relay "$wtmp/lock.err"
  case $lock_rc in
    0) lock_held=1 ;;
    1)
      say lock busy
      exit 1
      ;;
    *) die "the per-spec lock refused this spec directory (exit $lock_rc)" ;;
  esac
  say lock held
fi

# --- 2. the execution freshness gate ------------------------------------

fetch_rc=0
"$script_dir/dispatch-fetch.sh" --spec "$spec_name" "$work_root" >"$wtmp/fetch.out" 2>"$wtmp/fetch.err" </dev/null || fetch_rc=$?
[ "$fetch_rc" -eq 0 ] || relay "$wtmp/fetch.err"
case $fetch_rc in
  0 | 3) ;;
  2) die "dispatch-fetch refused the request (exit 2)" ;;
  4) park fetch stale-transient "retry once the remote answers; never gate against a stale main" ;;
  5) park fetch anchor-unresolved "the bundle could not be anchored at the fetched ref; check it exists on the remote's default branch, and that origin records one" ;;
  *) park fetch "dispatch-fetch exit $fetch_rc" "inspect the fetch failure before dispatching" ;;
esac
fetched_anchor=$(awk -F"$TAB" '$1 == "anchor" { print $2; exit }' "$wtmp/fetch.out")
ref=$(awk -F"$TAB" '$1 == "anchor" { print $3; exit }' "$wtmp/fetch.out")
printf '%s' "$fetched_anchor" | grep -Eq '^[0-9a-f]{40}$' \
  || park fetch "no anchor reported" "inspect dispatch-fetch.sh output"
# <ref> is the work repository's, store:<ref> the holder's, files a plain
# root's directory; the report keeps the label as the fetch gave it.
ref_label=$ref
case $ref in
  files) view=files ;;
  store:*)
    view=store
    ref=${ref#store:}
    ;;
  *) view=work ;;
esac
[ "$view" = files ] || case $ref in
  '' | -* | *[!A-Za-z0-9._/-]*) park fetch "no usable ref reported" "inspect dispatch-fetch.sh output" ;;
esac
[ "$view:$spec_posture" = files:plain ] || [ "$view:$spec_posture" = store:separate-repo ] \
  || [ "$view:$spec_posture" = work:same-repo ] \
  || park fetch "the reported view does not match the spec root's posture" "inspect dispatch-fetch.sh output"

if [ "$view" = files ]; then
  [ -f "$spec_phys/kickoff-brief.md" ] || park gate no-brief "run /spec-kickoff; the bundle has no kickoff brief"
  cp -- "$spec_phys/kickoff-brief.md" "$wtmp/brief" 2>"$wtmp/show.err" || {
    relay "$wtmp/show.err"
    park gate brief-unreadable "the kickoff brief could not be read; inspect the spec root"
  }
else
  if ! git -C "$store_top" cat-file -e "$ref:$spec_rel/kickoff-brief.md" 2>/dev/null; then
    park gate no-brief "run /spec-kickoff; the bundle has no kickoff brief at $ref"
  fi
  git -C "$store_top" show "$ref:$spec_rel/kickoff-brief.md" >"$wtmp/brief" 2>"$wtmp/show.err" || {
    relay "$wtmp/show.err"
    park gate brief-unreadable "the kickoff brief at $ref could not be read; inspect the repository"
  }
fi

entry_rc=0
entry=$(spec_parse_latest_anchor_entry "$wtmp/brief" --record 2>"$wtmp/entry.err") || entry_rc=$?
case $entry_rc in
  0) ;;
  1) park gate no-entry "repair the sign-off record per the meta-spec's execution-validity rules" ;;
  2)
    relay "$wtmp/entry.err"
    park gate unparseable-entry "complete the brief's most recent anchor entry, one Class and one Lens-pass line at most (an older entry is never read in its place)"
    ;;
  *)
    relay "$wtmp/entry.err"
    park gate "entry parse exit $entry_rc" "inspect the brief parse failure"
    ;;
esac
recorded=$(printf '%s\n' "$entry" | cut -f1)
cmd=$(printf '%s\n' "$entry" | cut -f2)
class=$(printf '%s\n' "$entry" | cut -f3)
lens=$(printf '%s\n' "$entry" | cut -f4)

case $cmd in
  "scripts/spec-anchor.sh specs/$spec_name" | "spec-anchor.sh specs/$spec_name") ;;
  "git hash-object requirements.md design.md tasks.md test-spec.md | git hash-object --stdin")
    park gate pre-change-entry "the entry uses the interim whole-file form; classify the delta since it, then take the one-time self-re-anchor the meta-spec describes"
    ;;
  *) park gate non-sanctioned-command "repair the sign-off record: its command must be a sanctioned form naming this bundle" ;;
esac
case $class in
  meaning)
    [ -n "$lens" ] || park gate no-lens-pass "a meaning-class entry needs its dispositioned Lens-pass; re-run the /spec-kickoff sign-off"
    ;;
  expression-only) ;;
  *) park gate non-sanctioned-writer "the entry carries no sanctioned Class: marking; repair the sign-off record" ;;
esac
if [ "$recorded" != "$fetched_anchor" ]; then
  park gate mismatch "anchored content changed since sign-off (recorded $recorded, $ref_label has $fetched_anchor); run a /spec-kickoff delta re-walkthrough"
fi
# The routing read the task's Repository: field from the working tree, the
# gate the committed bundle: an uncommitted edit must not steer a dispatch
# the gate passed.
if [ "$view" != files ]; then
  gated_ok=1
  git -C "$store_top" show "$ref:$spec_rel/tasks.md" >"$wtmp/tasks" 2>/dev/null || gated_ok=0
  gated_field=""
  [ "$gated_ok" -eq 0 ] || gated_field=$(task_repository_field "$wtmp/tasks") || gated_ok=0
  if [ "$routed_ok" -eq 0 ] || [ "$gated_ok" -eq 0 ]; then
    park gate repository-unreadable "task $task_id's Repository: field could not be read at $ref_label or in the working tree; inspect tasks.md"
  fi
  if [ "$routed_field" != "$gated_field" ]; then
    park gate repository-uncommitted "task $task_id's Repository: field differs between the working tree, which routed the dispatch, and $ref_label, which the gate checked; commit or revert the Repository: edit"
  fi
fi
say gate match
say anchor "$fetched_anchor"
say ref "$ref_label"
say work "$work_root"
[ "$act" = dispatch ] || exit 0

# --- 3. the dispatch record ---------------------------------------------

core_rc=0
core_asked=1
core_record record || core_rc=$?
core_why=$(sed -n '1s/^refused	//p' "$wtmp/core.out" | cut -c1-500)
case $core_rc in
  0) [ "$(head -n 1 "$wtmp/core.out")" != recorded ] || core_recorded=1 ;;
  1)
    say record not-ready
    printf '%s\n' "$me: $core_why" >&2
    exit 1
    ;;
  4) park record "${core_why:-the core could not check the unit}" "clear what stopped it, then dispatch the unit again" ;;
  *)
    relay "$wtmp/core.err"
    halt record "${core_why:-the core could not record the dispatch (exit $core_rc)}"
    exit 5
    ;;
esac
core_asked=0
unit_goal=$(sed -n 's/^goal	//p' "$wtmp/core.out" | head -n 1)
unit_reason=$(sed -n 's/^reason	//p' "$wtmp/core.out" | head -n 1)

record_rc=0
"$script_dir/fleet-dispatch-worktree.sh" dispatch "$spec_name" "$task_id" \
  --repo-root "$work_root" --no-attach \
  >"$wtmp/record.out" 2>"$wtmp/record.err" </dev/null || record_rc=$?
relay "$wtmp/record.err"
case $record_rc in
  0) record_written=1 ;;
  3)
    # The worker in flight was dispatched under this same record.
    core_recorded=0
    say record in-flight
    exit 1
    ;;
  *)
    halt record "fleet-dispatch-worktree exit $record_rc"
    exit 5
    ;;
esac
branch=$(field "$wtmp/record.out" dispatch branch)
worktree=$(field "$wtmp/record.out" dispatch worktree)
if [ -z "$worktree" ] || [ ! -d "$worktree" ]; then
  halt record "no worktree reported"
  exit 5
fi
say branch "$branch"
say worktree "$worktree"

# --- 4. release, 5. launch ----------------------------------------------

release_lock
say backend "$backend"

# launch_failed <rc> <reason> [keep] — keep the marker when the rung may have
# a worker for the unit: exit 3 from either rung reports one in flight, and
# fleet-streamjson.sh's startup-timeout exit 2 follows a supervisor it already
# spawned. Every other failure launched nothing.
launch_failed() {
  relay "$wtmp/launch.err"
  if [ "$1" -eq 3 ] || [ "${3:-}" = keep ]; then
    halt launch "$2 (the rung may hold a worker for the unit; its marker is kept)"
  else
    end_core_record
    clear_marker
    halt launch "$2"
  fi
  exit 6
}

# launcher_adopt [--plan] — the launcher's adopt of this unit's worker for the
# session this step runs in, with what the dispatch was recorded for, so that a
# purpose it would refuse is known before the worker starts; output in adopt.out
# and adopt.err.
launcher_adopt() {
  set -- --scope "$spec_name:task-$task_id" ${unit_goal:+--goal "$unit_goal"} ${unit_reason:+--reason "$unit_reason"} "$@"
  /bin/sh "$script_dir/mission-control-launch.sh" adopt "$PLANWRIGHT_SESSION_HANDLE" "$@" </dev/null >"$wtmp/adopt.out" 2>"$wtmp/adopt.err"
}

[ "$#" -eq 0 ] || set -- -- "$@"
launch_rc=0
case $backend in
  headless-oneshot)
    launch_started=1
    "$script_dir/fleet-dispatch-headless.sh" launch "$spec_name" "$task_id" \
      --worktree "$worktree" --repo-root "$work_root" "$@" \
      <"$prompt" >"$wtmp/launch.out" 2>"$wtmp/launch.err" || launch_rc=$?
    [ "$launch_rc" -eq 0 ] || launch_failed "$launch_rc" "fleet-dispatch-headless exit $launch_rc"
    handle=$(field "$wtmp/launch.out" headless handle)
    [ -n "$handle" ] || handle="headless-$spec_name-task-$task_id"
    ;;
  stream-json-persistent)
    handle="$spec_name-task-$task_id"
    owner=""
    # A step run inside a program's session (an orchestrator mission control
    # launched) dispatches the worker as that program's: under the name and
    # owner the launcher's row for this session gives, so the worker's
    # prompts reach its mission control and the launcher can wait, unwait and
    # retire it. Anywhere else the worker is registered as before.
    if [ -n "${PLANWRIGHT_SESSION_HANDLE:-}" ]; then
      plan_rc=0
      launcher_adopt --plan || plan_rc=$?
      if [ "$plan_rc" -eq 0 ]; then
        owner=$(field "$wtmp/adopt.out" adopt owner)
        planned=$(field "$wtmp/adopt.out" adopt name)
        if [ -n "$planned" ] && [ -n "$owner" ]; then handle=$planned; else owner=""; fi
      fi
      if [ -z "$owner" ]; then
        relay "$wtmp/adopt.err"
        printf '%s\n' "$me: this dispatch is registered with no owner (mission-control-launch.sh adopt --plan exit $plan_rc gave no worker name and owner for this session)" >&2
      fi
    fi
    say owner "${owner:-none}"
    launch_started=1
    # A subshell, not env: a script path holding `=` would read as one more
    # assignment.
    (
      if [ -n "$owner" ]; then
        PLANWRIGHT_TOWER_ID=$owner
        export PLANWRIGHT_TOWER_ID
      fi
      exec "$script_dir/fleet-streamjson.sh" launch "$handle" "$spec_name:task-$task_id" \
        --prompt-file "$prompt" --cwd "$worktree" "$@"
    ) </dev/null >"$wtmp/launch.out" 2>"$wtmp/launch.err" || launch_rc=$?
    if [ "$launch_rc" -eq 2 ] && grep -q 'did not start within' "$wtmp/launch.err" 2>/dev/null; then
      launch_failed 2 "fleet-streamjson exit 2" keep
    fi
    [ "$launch_rc" -eq 0 ] || launch_failed "$launch_rc" "fleet-streamjson exit $launch_rc"
    if [ -n "$owner" ]; then
      record_rc=0
      launcher_adopt || record_rc=$?
      if [ "$record_rc" -ne 0 ]; then
        relay "$wtmp/adopt.err"
        printf '%s\n' "$me: $handle was launched and registered to $owner, but the launcher recorded no row for it (adopt exit $record_rc): its prompts still route there, and mission control retires it by name but cannot wait or unwait it" >&2
      fi
    fi
    ;;
esac
relay "$wtmp/launch.err"
say handle "$handle"
exit 0
