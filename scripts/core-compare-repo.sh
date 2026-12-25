#!/bin/sh
# core-compare-repo.sh: one side of a comparison case whose command reads a
# repository's settings and a fleet home. It makes the case's working directory
# both, then runs the side under test there (docs/core-rewrite/comparison.md,
# "A case in a repository").
#
# Usage: core-compare-repo.sh [--fleet] <side> [<arg>...]
#   --fleet  hand the side the fleet home, as a last `--fleet <dir>`
#   <side>   the command under test, relative to this script's repository
#
# The case's planwright.yml and planwright.local.yml become the repository's
# tracked and machine-local settings, and its fleet/ the fleet home. Exits as
# the side does; 2 on usage.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH

me=core-compare-repo
die() {
  printf '%s\n' "$me: $1" >&2
  exit 2
}
root=$(cd "$(dirname "$0")/.." && pwd -P) || exit 2
fleet=0
if [ "${1:-}" = --fleet ]; then
  fleet=1
  shift
fi
[ $# -ge 1 ] || die "usage: $me.sh [--fleet] <side> [<arg>...]"
side="$root/$1"
shift
[ -f "$side" ] && [ -x "$side" ] || die "the side is not an executable file under the root"

PLANWRIGHT_FLEET_STATE_DIR=$PWD/fleet
GIT_CONFIG_NOSYSTEM=1
GIT_CEILING_DIRECTORIES=$(dirname "$PWD")
export PLANWRIGHT_FLEET_STATE_DIR GIT_CONFIG_NOSYSTEM GIT_CEILING_DIRECTORIES
git -c init.defaultBranch=main init -q . || die "cannot make the working directory a repository"
mkdir -p .claude fleet || die "cannot make the fleet home"
for layer in planwright.yml planwright.local.yml; do
  [ ! -f "$layer" ] || cp "$layer" ".claude/$layer" || die "cannot place the settings"
done
[ "$fleet" = 0 ] || set -- "$@" --fleet "$PWD/fleet"

errs=$(mktemp "${TMPDIR:-/tmp}/$me.XXXXXX") || die "mktemp failed"
trap 'rm -f "$errs"' EXIT
rc=0
"$side" "$@" 2>"$errs" </dev/null || rc=$?
# A core built from this tree is no plugin install, and says so on every run.
sed '/^planwright: not running from a plugin install, /d' "$errs" >&2
exit "$rc"
