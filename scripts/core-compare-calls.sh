#!/bin/sh
# core-compare-calls.sh: one side of a comparison case that is a sequence of
# calls. A registry or a lock shows what it does only over several calls, and
# a case runs one command, so the slice names this script with the side under
# test and the case's stdin lists the calls (docs/core-rewrite/comparison.md,
# "A case of several calls").
#
# Usage: core-compare-calls.sh [--repo] <script>   (calls on stdin, one a line)
#   <script>  the side under test, relative to PLANWRIGHT_ROOT
#   --repo    make the working directory a git repository first
#
# A call is blank-separated words, taken literally, but for a whole word
# @TOKEN@ (what the last `lock` printed), @PID@ (this script's pid, alive
# throughout), @GONE@ (the pid of a process that has exited) and @EMPTY@ (an
# empty argument). A line starting with # is a comment. The fleet state sits
# in ./fleet.
#
# Prints each call, its output and its exit code, then the registry and the
# orchestration locks left behind, with times and lock tokens replaced by
# placeholders. Exit: 0 every call was made, whatever each returned; 2 usage.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH

me=core-compare-calls
die() {
  printf '%s\n' "$me: $1" >&2
  exit 2
}

repo=0
if [ "${1:-}" = --repo ]; then
  repo=1
  shift
fi
[ $# -eq 1 ] || die "usage: $me.sh [--repo] <script>"
[ -n "${PLANWRIGHT_ROOT:-}" ] || die "PLANWRIGHT_ROOT is not set"
side=$PLANWRIGHT_ROOT/$1
[ -f "$side" ] && [ -x "$side" ] || die "$1 is not an executable file under the root"

PLANWRIGHT_FLEET_STATE_DIR=$PWD/fleet
GIT_CONFIG_NOSYSTEM=1
GIT_CEILING_DIRECTORIES=$(dirname "$PWD")
export PLANWRIGHT_FLEET_STATE_DIR GIT_CONFIG_NOSYSTEM GIT_CEILING_DIRECTORIES
if [ "$repo" = 1 ]; then
  git -c init.defaultBranch=main init -q . || die "cannot make the working directory a repository"
fi

scratch=$(mktemp -d "${TMPDIR:-/tmp}/$me.XXXXXX") || die "mktemp -d failed"
trap 'rm -rf "$scratch"' EXIT
sleep 0 &
gone=$!
wait "$gone"

token=''
plain() {
  sed -E 's/^[0-9]{10}(	|$)/@TIME@\1/' "$@"
}

while IFS= read -r call || [ -n "$call" ]; do
  case $call in '' | '#'*) continue ;; esac
  printf '> %s\n' "$call"
  # shellcheck disable=SC2086 # a call is split on blanks; globbing is off
  set -- $call
  verb=$1
  n=$#
  while [ "$n" -gt 0 ]; do
    word=$1
    shift
    case $word in
      @TOKEN@) word=$token ;;
      @PID@) word=$$ ;;
      @GONE@) word=$gone ;;
      @EMPTY@) word='' ;;
    esac
    set -- "$@" "$word"
    n=$((n - 1))
  done
  rc=0
  "$side" "$@" >"$scratch/out" </dev/null || rc=$?
  if [ "$verb" = lock ] && [ "$rc" = 0 ]; then
    token=$(cat "$scratch/out")
    [ -z "$token" ] || printf '@TOKEN@\n'
  else
    plain "$scratch/out"
  fi
  printf 'exit %s\n' "$rc"
done

if [ -f fleet/registry ]; then
  printf -- '-- registry\n'
  plain fleet/registry
fi
for state in fleet/.fleet.lock $(find . -name .orchestrate.lock | sort); do
  if [ -L "$state" ]; then
    printf -- '-- %s held\n' "$state"
  elif [ -e "$state" ]; then
    printf -- '-- %s is no lock\n' "$state"
  fi
done
exit 0
