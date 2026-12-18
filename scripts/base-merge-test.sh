#!/usr/bin/env bash
# base-merge-test.sh — run one check on the unit's head merged with its base,
# in a throwaway shared clone under $TMPDIR (hooks off), or on an offload host
# through fleet-remote.sh compute with --host. Pushes nothing to origin; never
# touches the unit's branch or worktree. A hand-spelled merge cannot be bound
# to the session and prompts; this is the one shape the worker guard approves.
#
# Head and base come from the session record, never an argument; with no
# record, the current branch and origin's default branch.
#
# Usage: base-merge-test.sh (--check | --task <name> | --test <tests/test-x.sh>)
#          [--host <alias>] [--timeout <secs>]
# Prints `base-merge-test<TAB>merged|conflict<TAB><head><TAB><base><TAB><merge
# commit or conflicted paths>`, then the command's output.
# Exit: the command's status; 2 usage or a call from outside the recorded
# worktree or branch; 3 environment, or a merge failing with no conflict; 4
# fetch failed; 5 conflict.
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

prog='base-merge-test'
here=$(cd "$(dirname "$0")" && pwd -P) || exit 3
USAGE="usage: $prog.sh (--check | --task <name> | --test <tests/test-x.sh>) [--host <alias>] [--timeout <secs>]"

die() {
  printf '%s: %s\n' "$prog" "$2" >&2
  exit "$1"
}

kind=''
value=''
host=''
secs=''
while [ "$#" -gt 0 ]; do
  case $1 in
    --check)
      [ -z "$kind" ] || die 2 "one command kind; $USAGE"
      kind=check
      shift
      ;;
    --task | --test)
      [ "$#" -ge 2 ] || die 2 "$1 needs a value; $USAGE"
      [ -z "$kind" ] || die 2 "one command kind; $USAGE"
      kind=${1#--}
      value=$2
      shift 2
      ;;
    --host | --timeout)
      [ "$#" -ge 2 ] || die 2 "$1 needs a value; $USAGE"
      case $1 in
        --host) host=$2 ;;
        *) secs=$2 ;;
      esac
      shift 2
      ;;
    -h | --help)
      printf '%s\n' "$USAGE"
      exit 0
      ;;
    *) die 2 "unknown argument; $USAGE" ;;
  esac
done
[ -n "$kind" ] || die 2 "$USAGE"
case $kind:$value in
  check:) ;;
  task:[a-z]*)
    case $value in
      *[!a-z0-9:_-]*) die 2 "refusing task name" ;;
    esac
    ;;
  test:tests/test-*.sh)
    case ${value#tests/} in
      *[!A-Za-z0-9._-]*) die 2 "refusing test path" ;;
    esac
    ;;
  *) die 2 "refusing $kind target: a task name, or a tests/test-<name>.sh path" ;;
esac
case $host in
  '' | [A-Za-z0-9_]*) ;;
  *) die 2 "refusing host alias" ;;
esac
case $host in
  *[!A-Za-z0-9._-]*) die 2 "refusing host alias" ;;
esac
if [ -z "$secs" ]; then
  case $kind in
    check) secs=1800 ;;
    *) secs=540 ;;
  esac
fi
case $secs in
  '' | 0* | *[!0-9]* | ??????*) die 2 "--timeout takes 1 to 86400 seconds" ;;
esac
[ "$secs" -le 86400 ] || die 2 "--timeout takes 1 to 86400 seconds"

command -v git >/dev/null 2>&1 || die 3 "git is not on PATH"

top=$(git rev-parse --show-toplevel 2>/dev/null) || die 2 "run it from the unit's worktree"
top=$(cd -P -- "$top" && pwd -P) || die 2 "run it from the unit's worktree"
head_ref=$(git -C "$top" symbolic-ref -q HEAD 2>/dev/null) || die 2 "the worktree's HEAD is detached"
unit=${head_ref#refs/heads/}
base=''

# The session record, read as the guard reads it: this user's own regular
# file of at most 4096 bytes, outside the worktree it names, each field once.
rec=${PLANWRIGHT_WORKER_SESSION_RECORD:-}
if [ -n "$rec" ]; then
  case $rec in
    /*) ;;
    *) die 2 "the session record path is not absolute" ;;
  esac
  [ -f "$rec" ] && [ ! -L "$rec" ] && [ -O "$rec" ] && [ -r "$rec" ] || die 2 "the session record cannot be read"
  size=$(wc -c <"$rec") || die 2 "the session record cannot be read"
  [ "${size// /}" -le 4096 ] || die 2 "the session record is too large"
  r_unit='' r_wt='' r_base='' seen=' '
  while IFS= read -r line || [ -n "$line" ]; do
    k=${line%%=*}
    case $k in
      unit_branch | worktree_root | pr_base) ;;
      *) continue ;;
    esac
    case $seen in
      *" $k "*) die 2 "the session record repeats $k" ;;
    esac
    seen="$seen$k "
    case $k in
      unit_branch) r_unit=${line#*=} ;;
      worktree_root) r_wt=${line#*=} ;;
      pr_base) r_base=${line#*=} ;;
    esac
  done <"$rec"
  [ -n "$r_unit" ] && [ -n "$r_wt" ] && [ -n "$r_base" ] || die 2 "the session record names no unit branch, worktree or PR base"
  r_wt=$(cd -P -- "$r_wt" 2>/dev/null && pwd -P) || die 2 "the recorded worktree is missing"
  rec_dir=$(cd -P -- "${rec%/*}/" && pwd -P) || die 2 "the session record cannot be read"
  case $rec_dir/ in
    "$r_wt"/*) die 2 "the session record lies inside the worktree it names" ;;
  esac
  [ "$top" = "$r_wt" ] || die 2 "run it from the recorded worktree"
  [ "$unit" = "$r_unit" ] || die 2 "the recorded unit branch is not checked out"
  base=$r_base
else
  base=$(git -C "$top" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null) || base=origin/main
fi
remote=${base%%/*}
branch=${base#*/}
case $remote in
  '' | [!A-Za-z0-9]* | *[!A-Za-z0-9._-]*) die 2 "refusing base remote" ;;
esac
case $branch in
  '' | "$base" | -* | *..* | *//* | */ | *.lock | *[!A-Za-z0-9._/+@-]*) die 2 "refusing base branch" ;;
esac

head=$(git -C "$top" rev-parse --verify -q "$head_ref^{commit}") || die 2 "the unit branch has no commit"
git -C "$top" fetch -q "$remote" "$branch" </dev/null || die 4 "could not fetch $remote $branch"
base_sha=$(git -C "$top" rev-parse --verify -q "refs/remotes/$base^{commit}") || die 4 "no $base after the fetch"

scratch=$(mktemp -d "${TMPDIR:-/tmp}/$prog.XXXXXX") || die 3 "no scratch directory"
wt=$scratch/wt
cleanup() {
  rm -rf "$scratch"
}
child=''
# Bash defers a trapped signal until a foreground child exits, so the check
# runs as a background job in a process group of its own (job control on,
# which keeps SIGINT from being ignored in it; the bundled runner, used only
# where coreutils timeout is missing, starts it with INT and QUIT ignored),
# and a signal stops the whole group before the scratch goes.
stop() {
  [ -n "$child" ] || child=$(jobs -p)
  if [ -n "$child" ]; then
    kill -TERM -- "-$child" 2>/dev/null
    wait "$child" 2>/dev/null
  fi
  exit "$1"
}
trap cleanup EXIT
trap 'stop 129' HUP
trap 'stop 130' INT
trap 'stop 143' TERM
mkdir -p "$scratch/hooks" "$scratch/tmp" || die 3 "no scratch directory"
sgit() {
  git -c core.hooksPath="$scratch/hooks" -c core.fsmonitor=false -c commit.gpgsign=false \
    -c user.name="$prog" -c user.email="$prog@invalid" "$@"
}
# A shared clone, not a linked worktree: the merge's objects and refs stay in
# the scratch, the repository registers nothing, and the dispatch primitive
# stays the bundle's one worktree-creation path. Its remotes and their URLs,
# and its remote-tracking refs (a symbolic one stays symbolic), are the
# repository's, as a linked worktree would see them, except that the base is
# held at the commit merged even if another worktree fetches meanwhile.
common=$(cd "$top" && cd -P -- "$(git rev-parse --git-common-dir)" && pwd -P) || die 3 "no git directory"
sgit clone -q --shared --no-checkout "$common" "$wt" </dev/null || die 3 "could not clone the repository into scratch"
# The clone's origin is the repository itself, its refs the repository's branches.
git -C "$wt" remote remove origin || die 3 "could not reset the scratch's remotes"
remotes=$(git -C "$top" remote) || die 3 "could not list the repository's remotes"
while IFS= read -r r; do
  [ -n "$r" ] || continue
  url=$(git -C "$top" remote get-url "$r" 2>/dev/null) || continue
  git -C "$wt" remote add "$r" "$url" || die 3 "could not name remote $r in scratch"
done <<<"$remotes"
sgit -C "$wt" fetch -q --no-tags "$common" '+refs/remotes/*:refs/remotes/*' </dev/null \
  || die 3 "could not copy the remote refs into scratch"
syms=$(git -C "$top" for-each-ref --format='%(refname) %(symref)' refs/remotes) \
  || die 3 "could not read the repository's remote refs"
while read -r ref target; do
  [ -n "$target" ] || continue
  git -C "$wt" symbolic-ref "$ref" "$target" || die 3 "could not copy $ref into scratch"
done <<<"$syms"
git -C "$wt" update-ref "refs/remotes/$base" "$base_sha" || die 3 "could not hold $base in scratch"
sgit -C "$wt" checkout -q --detach "$head" || die 3 "could not check out $head in scratch"
if ! sgit -C "$wt" merge -q --no-edit --no-ff "$base_sha" >"$scratch/merge.log" 2>&1; then
  paths=$(git -C "$wt" diff --name-only --diff-filter=U | tr '\n' ' ')
  if [ -z "$paths" ]; then
    cat "$scratch/merge.log" >&2
    die 3 "the merge failed with no conflicted path"
  fi
  printf '%s\tconflict\t%s\t%s\t%s\n' "$prog" "$head" "$base_sha" "${paths% }"
  exit 5
fi
merge=$(git -C "$wt" rev-parse HEAD) || die 3 "the merge left no commit"
printf '%s\tmerged\t%s\t%s\t%s\n' "$prog" "$head" "$base_sha" "$merge"

if [ -n "$host" ]; then
  set -- --host "$host" compute --worktree "$wt" --timeout "$secs"
  case $kind in
    check) set -- "$@" --check ;;
    *) set -- "$@" "--$kind" "$value" ;;
  esac
  /bin/sh "$here/fleet-remote.sh" "$@" </dev/null
  exit $?
fi

case $kind in
  test)
    [ -f "$wt/$value" ] || die 2 "no $value in the merge"
    set -- /bin/bash "$value"
    ;;
  check) set -- mise run check ;;
  task) set -- mise run "$value" ;;
esac
[ "$1" = /bin/bash ] || command -v mise >/dev/null 2>&1 || die 3 "--$kind needs mise"
cd "$wt" || die 3 "the scratch checkout is gone"
TMPDIR=$scratch/tmp
MISE_TRUSTED_CONFIG_PATHS="$scratch${MISE_TRUSTED_CONFIG_PATHS:+:$MISE_TRUSTED_CONFIG_PATHS}"
export TMPDIR MISE_TRUSTED_CONFIG_PATHS
unset PLANWRIGHT_ROOT CLAUDE_PLUGIN_ROOT
set -m
# Only coreutils timeout answers --version and exits 124 at its bound; busybox's
# exits 143.
# shell-gnu-only-flag: a probe; without coreutils timeout the else branch runs
if timeout --version >/dev/null 2>&1; then
  # shell-gnu-only-flag: the bundled bounded-run.sh is the fallback below
  timeout -k 10 "$secs" "$@" </dev/null &
else
  /bin/sh "$here/bounded-run.sh" -k 10 "$secs" "$@" </dev/null &
fi
child=$!
set +m
wait "$child"
