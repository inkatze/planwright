#!/bin/bash
# Tests for scripts/core-compare-repo.sh: a caller's git environment never
# points the case's repository at another one, and an option as the side is a
# usage error that starts nothing.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd -P)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

failures=0
check() { # <label>, judging the last command
  if [ "$?" = 0 ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1" >&2
    failures=$((failures + 1))
  fi
}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/core-compare-repo.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/root/scripts" "$tmp/case" "$tmp/elsewhere" || exit 1
cp "$repo_root/scripts/core-compare-repo.sh" "$tmp/root/scripts/" || exit 1
printf '%s\n' '#!/bin/sh' 'git rev-parse --show-toplevel' >"$tmp/root/scripts/side.sh"
chmod +x "$tmp/root/scripts/side.sh"
git init -q "$tmp/other" || exit 1
case_dir=$(cd "$tmp/case" && pwd -P)
cp "$tmp/other/.git/config" "$tmp/config.before"

out=$(cd "$tmp/case" && GIT_DIR="$tmp/other/.git" GIT_WORK_TREE="$tmp/elsewhere" \
  /bin/sh "$tmp/root/scripts/core-compare-repo.sh" scripts/side.sh)
[ "$out" = "$case_dir" ]
check "the side runs in the case's own repository"
[ -d "$tmp/case/.git" ]
check "which is made in the case's directory"
cmp -s "$tmp/other/.git/config" "$tmp/config.before"
check "and the repository the environment names keeps its configuration"

# An option as the side is a usage error and starts nothing.
mkdir -p "$tmp/bare" || exit 1
for opt in --help -h; do
  cp "$tmp/root/scripts/side.sh" "$tmp/root/$opt" || exit 1
  rc=0
  out=$(cd "$tmp/bare" && /bin/sh "$tmp/root/scripts/core-compare-repo.sh" "$opt" 2>&1) || rc=$?
  [ "$rc" = 2 ]
  check "$opt as the side is a usage error"
  case $out in *usage:*) true ;; *) false ;; esac
  check "$opt as the side prints the usage"
  [ -z "$(ls -A "$tmp/bare")" ]
  check "$opt as the side starts nothing"
done

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures check(s) failed" >&2
  exit 1
fi
echo "PASS: test-core-compare-repo"
