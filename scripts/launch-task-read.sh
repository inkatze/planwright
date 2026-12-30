#!/bin/sh
# launch-task-read.sh: whether a plan is signed and which of its tasks are
# finished, by the default branch (docs/core-rewrite/launch-rules.md). The core
# asks it of a launch that names a task, and for the tasks in flight when its
# launch rules are switched on.
#
# Usage: launch-task-read.sh <dir> <spec> <id>...
#        launch-task-read.sh <dir> --in-flight
#   <dir>   a checkout of the task's work repository, whose primary checkout
#           says where its plans are. The branch <dir> stands on is never read.
#
# Output of the first: `signed<TAB>yes|no`, then for a signed plan
# `task<TAB><id><TAB>finished|unfinished` for each task named.
#
# Output of the second: `in-flight<TAB><spec><TAB><id><TAB><work
# repository><TAB><branches>` for each task of a signed plan in flight in a
# repository this host holds, <branches> being those of that spec, here or on
# origin, whose name holds the task's id, a space between two: those that hold
# work, where any does.
#
# Exit codes: 0 answered; 1 a plan or a task could not be read, the last line
# being `unreadable<TAB><why>`; 2 usage.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH PLANWRIGHT_BASE_REF
# The repository read is <dir>'s, whatever git variables the caller carries.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_CONFIG GIT_CONFIG_PARAMETERS \
  GIT_CONFIG_COUNT GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM \
  GIT_SHALLOW_FILE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_NO_REPLACE_OBJECTS \
  GIT_IMPLICIT_WORK_TREE GIT_PREFIX
# And its objects as they were committed, whatever replaces them here.
GIT_NO_REPLACE_OBJECTS=1
GIT_GRAFT_FILE=/dev/null
export GIT_NO_REPLACE_OBJECTS GIT_GRAFT_FILE

me=launch-task-read
TAB=$(printf '\t')
script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2
for lib in echo-safety.sh spec-parse.sh; do
  [ -r "$script_dir/$lib" ] || {
    printf '%s\n' "$me: $lib is missing or unreadable (broken install)" >&2
    exit 2
  }
done
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh"
# shellcheck source=scripts/spec-parse.sh
. "$script_dir/spec-parse.sh" || exit 2

usage() {
  printf '%s\n' "usage: launch-task-read.sh <dir> <spec> <id>... | <dir> --in-flight" >&2
  exit 2
}
unread() {
  printf 'unreadable\t%s\n' "$(sanitize_printable "$1" | tr '\t\n' '  ')"
  exit 1
}

valid_spec() {
  case $1 in
    '' | flight | *[!a-z0-9-]* | [!a-z0-9]*) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

[ "$#" -ge 2 ] || usage
dir=$1 spec=$2
shift 2
if [ "$spec" = --in-flight ]; then
  [ "$#" -eq 0 ] || usage
else
  if [ "$#" -eq 0 ] || ! valid_spec "$spec"; then usage; fi
  for id in "$@"; do
    case $id in
      '' | *[!0-9.]* | .* | *. | *.*.*) usage ;;
    esac
  done
fi

primary=$(cd -- "$dir" 2>/dev/null && env -u PLANWRIGHT_REPO_ROOT /bin/sh "$script_dir/resolve-root.sh" repo --primary 2>/dev/null) \
  || unread "the primary checkout of $dir did not resolve"

# <source> TAB <path> TAB <posture> TAB <view>, as dispatch-fetch.sh splits it.
line=$(cd -- "$primary" && env -u PLANWRIGHT_REPO_ROOT /bin/sh "$script_dir/resolve-root.sh" spec --primary --explain 2>/dev/null) \
  || unread "where the plans of $primary are did not resolve"
rest=${line#*"$TAB"}
root=${rest%%"$TAB"*}
rest=${rest#*"$TAB"}
posture=${rest%%"$TAB"*}
top=''
case $posture in
  same-repo) top=$primary ;;
  separate-repo)
    top=$(cd -P -- "$root" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null) || top=''
    [ -z "$top" ] || top=$(cd -P -- "$top" 2>/dev/null && pwd -P) || top=''
    ;;
esac
rel=''
case $posture:$top:$root in
  plain:*) ;;
  *::*) unread "the repository that holds the plans did not resolve" ;;
  *:"$top:$top") ;;
  *:"$top:$top"/*) rel=${root#"$top"/}/ ;;
  *) unread "the plans of $primary are in no repository" ;;
esac

tmp=$(mktemp -d "${TMPDIR:-/tmp}/launch-task-read.XXXXXX") || unread "no temporary directory could be made"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# Refs are read by their full names: a tag or a branch can share a short one.

# full_ref <name>: the full name of the branch dispatch-fetch.sh names by its
# short one.
full_ref() {
  case $1 in '' | HEAD)
    printf '%s\n' "$1"
    return 0
    ;;
  esac
  if git -C "$top" remote get-url origin >/dev/null 2>&1; then
    printf 'refs/remotes/%s\n' "$1"
  else
    printf 'refs/heads/%s\n' "$1"
  fi
}

# plans_ref: print the default branch of the repository that holds the plans, as
# last fetched, or with no origin the one it stands on; 1 when nothing says.
plans_ref() {
  git -C "$top" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null && return 0
  ! git -C "$top" config --get remote.origin.url >/dev/null 2>&1 || return 1
  git -C "$top" symbolic-ref --quiet HEAD 2>/dev/null
}

# absent <spec>: whether the default branch can be listed and holds no such plan.
absent() {
  listed=$(git -C "$top" ls-tree "$ref" -- "$rel$1/requirements.md" 2>/dev/null) && [ -z "$listed" ]
}

# plan_status <spec>: set status to what the default branch says; empty for a
# plan it does not hold.
plan_status() {
  rc=0 status=''
  /bin/sh "$script_dir/dispatch-fetch.sh" --spec "$1" "$primary" >"$tmp/fetch" 2>"$tmp/err" </dev/null || rc=$?
  case $rc in
    0 | 3)
      ref=$(awk -F"$TAB" '$1 == "anchor" { print $3; exit }' "$tmp/fetch")
      [ "$posture" = plain ] || ref=$(full_ref "${ref#store:}")
      ;;
    4)
      [ "$posture" != plain ] || unread "$primary could not be fetched"
      ref=$(git -C "$top" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null) \
        || unread "$primary could not be fetched, and nothing says which branch is its default"
      ;;
    5)
      # No anchor: the plan is not there, or whether it is cannot be told.
      if [ "$posture" = plain ]; then
        [ -e "$root/$1/requirements.md" ] || return 0
      elif ref=$(plans_ref) && absent "$1"; then
        return 0
      fi
      unread "the default branch could not be read for $1 ($(tail -n 1 "$tmp/err" | cut -c1-200))"
      ;;
    *) unread "the default branch could not be read ($(tail -n 1 "$tmp/err" | cut -c1-200))" ;;
  esac
  requirements=$root/$1/requirements.md
  if [ "$posture" != plain ]; then
    case $ref in '' | -* | *[!A-Za-z0-9._/-]*) unread "the default branch has a name that cannot be used" ;; esac
    requirements=$tmp/requirements.md
    git -C "$top" show "$ref:$rel$1/requirements.md" >"$requirements" 2>/dev/null || {
      ! absent "$1" || return 0
      unread "the default branch could not be read for $1"
    }
  fi
  status=$(spec_parse_header_value "$requirements" Status 2>/dev/null) || status=''
  case $status in
    Ready | Active | Draft | Done | Superseded | Retired) ;;
    *) unread "the status of $1 could not be read" ;;
  esac
}

# work_repo <spec> [--task <id>]: print the repository its work is in.
work_repo() {
  wr_spec=$1
  shift
  (cd -- "$primary" && env -u PLANWRIGHT_REPO_ROOT /bin/sh "$script_dir/resolve-work-repo.sh" "$root/$wr_spec" "$@" 2>/dev/null)
}

# plan_tasks <spec>: derive its tasks into $tmp/state. The work repository's own
# default branch is what a merge is measured against, whatever branch its
# primary checkout stands on.
plan_tasks() {
  unset PLANWRIGHT_BASE_REF
  if pt_work=$(work_repo "$1") \
    && pt_base=$(git -C "$pt_work" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null); then
    PLANWRIGHT_BASE_REF=$pt_base
    export PLANWRIGHT_BASE_REF
  fi
  (cd -- "$primary" && exec env -u PLANWRIGHT_REPO_ROOT "$script_dir/orchestrate-state.sh" "$root/$1") >"$tmp/state" 2>"$tmp/err" </dev/null \
    || unread "the tasks of $1 could not be derived ($(tail -n 1 "$tmp/err" | cut -c1-200))"
}

# task_branches <dir> <spec> <id>: its branches there, by the ids in their
# names; with an empty id, those of every task.
task_branches() {
  git -C "$1" for-each-ref --format='%(refname)' "refs/heads/planwright/$2/" "refs/remotes/origin/planwright/$2/" 2>/dev/null \
    | sed -e 's|^refs/heads/||' -e 's|^refs/remotes/origin/||' | sort -u \
    | awk -v p="planwright/$2/task-" -v id="$3" '
        index($0, p) == 1 {
          n = split(substr($0, length(p) + 1), ids, "-")
          for (i = 1; i <= n; i++) if (id "" == "" || ids[i] "" == id "") { printf "%s%s", sep, $0; sep = " "; break }
        }'
}

# holds_work <dir> <branches>: set hw_held to those with a commit their base has
# not; 1 when there is none.
holds_work() {
  hw_held=''
  for hw_base in ${PLANWRIGHT_BASE_REF:-refs/heads/main refs/remotes/origin/main HEAD}; do
    ! git -C "$1" rev-parse --verify --quiet "$hw_base^{commit}" >/dev/null 2>&1 || break
  done
  for hw_branch in $2; do
    for hw_ref in "refs/heads/$hw_branch" "refs/remotes/origin/$hw_branch"; do
      git -C "$1" rev-parse --verify --quiet "$hw_ref^{commit}" >/dev/null 2>&1 || continue
      hw_new=$(git -C "$1" rev-list -n 1 "$hw_ref" --not "$hw_base" -- 2>/dev/null) \
        || unread "the commits of $hw_branch could not be read"
      [ -n "$hw_new" ] || continue
      hw_held="$hw_held${hw_held:+ }$hw_branch"
      break
    done
  done
  [ -n "$hw_held" ]
}

if [ "$spec" = --in-flight ]; then
  names=''
  if [ -e "$root" ]; then
    names=$(cd -- "$root" 2>/dev/null && ls) || unread "the plans in $root could not be listed"
  fi
  # shellcheck disable=SC2086 # a plan's name is one word
  for name in $names; do
    valid_spec "$name" && [ -f "$root/$name/tasks.md" ] || continue
    plan_status "$name"
    case $status in Ready | Active) ;; *) continue ;; esac
    plan_tasks "$name"
    ! grep -q "^degraded$TAB" "$tmp/state" || unread "which tasks of $name are in flight could not be read from the forge"
    # shellcheck disable=SC2013 # an id is one word
    for task in $(awk -F"$TAB" '$1 == "task" && $3 != "completed" { print $2 ":" $3 }' "$tmp/state"); do
      id=${task%%:*}
      work=$(work_repo "$name" --task "$id") || {
        [ "${task#*:}" = in-progress ] || continue
        unread "the repository of $name task $id did not resolve"
      }
      case ${task#*:} in ready | blocked | in-progress) ;; *) unread "the state of $name task $id could not be read" ;; esac
      branches=$(task_branches "$work" "$name" "$id")
      # One left without a commit stands beside none that has some.
      if holds_work "$work" "$branches"; then
        branches=$hw_held
      elif [ "${task#*:}" != in-progress ]; then
        continue
      fi
      printf 'in-flight\t%s\t%s\t%s\t%s\n' "$name" "$id" "$work" "$branches"
    done
  done
  [ "$posture" != plain ] || exit 0
  # The plans at work here that the loop above had no file of.
  unset PLANWRIGHT_BASE_REF
  for name in $(git -C "$primary" for-each-ref --format='%(refname)' refs/heads/planwright/ refs/remotes/origin/planwright/ 2>/dev/null \
    | sed -n -e 's|^refs/heads/planwright/||' -e 's|^refs/remotes/origin/planwright/||' -e 's|/task-[^/]*$||p' | sort -u); do
    valid_spec "$name" && [ ! -f "$root/$name/tasks.md" ] || continue
    plan_status "$name"
    case $status in Ready | Active) ;; *) continue ;; esac
    if holds_work "$primary" "$(task_branches "$primary" "$name" '')"; then
      unread "$name is on the default branch and not in $primary, so which of its tasks are in flight could not be read; bring that checkout up to date"
    fi
  done
  exit 0
fi

plan_status "$spec"
case $status in
  '') unread "no plan named $spec is on the default branch" ;;
  Ready | Active) printf 'signed\tyes\n' ;;
  *)
    printf 'signed\tno\n'
    exit 0
    ;;
esac
plan_tasks "$spec"
for id in "$@"; do
  states=$(awk -F"$TAB" -v id="$id" '$1 == "task" && $2 "" == id "" { print $3 }' "$tmp/state")
  case $states in
    completed) printf 'task\t%s\tfinished\n' "$id" ;;
    '') unread "$spec has no task $id" ;;
    ready | blocked | in-progress)
      ! grep -q "^degraded$TAB" "$tmp/state" || unread "whether $spec task $id is finished could not be read from the forge"
      printf 'task\t%s\tunfinished\n' "$id"
      ;;
    *) unread "the state of $spec task $id could not be read" ;;
  esac
done
