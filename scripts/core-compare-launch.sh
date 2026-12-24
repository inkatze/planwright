#!/bin/sh
# core-compare-launch.sh: one side of a launch-check comparison case. Both
# sides read a program's settings from the repository they run in and its state
# from a fleet home, so this makes the case's working directory both, then runs
# the side under test there (docs/core-rewrite/launch-check.md).
#
# Usage: core-compare-launch.sh <side> [<arg>...]
#   <side>  the command under test, relative to this script's repository
#
# The case's planwright.yml becomes the repository's settings and its fleet/
# the fleet home; --fleet is added to the arguments. Exits as the side does; 2
# on usage.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH

me=core-compare-launch
die() {
  printf '%s\n' "$me: $1" >&2
  exit 2
}
root=$(cd "$(dirname "$0")/.." && pwd -P) || exit 2
[ $# -ge 1 ] || die "usage: $me.sh <side> [<arg>...]"
side="$root/$1"
shift
[ -f "$side" ] && [ -x "$side" ] || die "the side is not an executable file under the root"

PLANWRIGHT_FLEET_STATE_DIR=$PWD/fleet
GIT_CONFIG_NOSYSTEM=1
GIT_CEILING_DIRECTORIES=$(dirname "$PWD")
export PLANWRIGHT_FLEET_STATE_DIR GIT_CONFIG_NOSYSTEM GIT_CEILING_DIRECTORIES
git -c init.defaultBranch=main init -q . || die "cannot make the working directory a repository"
mkdir -p .claude fleet || die "cannot make the fleet home"
if [ -f planwright.yml ]; then
  cp planwright.yml .claude/planwright.yml || die "cannot place the settings"
fi

errs=$(mktemp "${TMPDIR:-/tmp}/$me.XXXXXX") || die "mktemp failed"
trap 'rm -f "$errs"' EXIT
rc=0
"$side" "$@" --fleet "$PWD/fleet" 2>"$errs" </dev/null || rc=$?
# A core built from this tree is no plugin install, and says so on every run.
sed '/^planwright: not running from a plugin install, /d' "$errs" >&2
exit "$rc"
