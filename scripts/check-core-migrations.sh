#!/bin/sh
# check-core-migrations.sh — the store's migration list changes only by
# appending. core/internal/store/migrations.sum holds
# one `<position> <sha256>` line per migration, which the store package's
# tests hold to the migrations themselves; every line the merge base with
# --base holds must stay in this tree's list at its position, so a change
# that edits, reorders or removes a migration fails. Two branches that each
# append one conflict on the list, and the one merging second renumbers.
#
# Usage: check-core-migrations.sh [--root <dir>] [--base <rev>]
#   --base defaults to origin/main.
# Exit codes: 0 holds; 1 a finding, on stderr; 2 usage or a bad base.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
# An inherited selector (a git hook exports GIT_DIR) would point every git -C
# below at another repository, passing the root unchecked.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

me=check-core-migrations
list=core/internal/store/migrations.sum
root='' base=origin/main
while [ $# -gt 0 ]; do
  case $1 in
    --root | --base)
      [ $# -ge 2 ] || {
        printf '%s\n' "$me: $1 needs a value" >&2
        exit 2
      }
      case $1 in
        --root) root=$2 ;;
        *) base=$2 ;;
      esac
      shift 2
      ;;
    *)
      printf '%s\n' "usage: $me [--root <dir>] [--base <rev>]" >&2
      exit 2
      ;;
  esac
done
script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2
[ -n "$root" ] || root=$(cd "$script_dir/.." && pwd -P) || exit 2

git -C "$root" rev-parse -q --verify "$base^{commit}" >/dev/null 2>&1 || {
  printf '%s\n' "$me: the base $base does not resolve; fetch it or pass --base" >&2
  exit 2
}
mb=$(git -C "$root" merge-base "$base" HEAD) || {
  printf '%s\n' "$me: no merge base between $base and HEAD" >&2
  exit 2
}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/check-core-migrations.XXXXXX") || exit 2
trap 'rm -rf "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if ! git -C "$root" cat-file -e "$mb:$list" 2>/dev/null; then
  printf '%s\n' "$me: the merge base with $base holds no $list, so nothing is held to appending"
  exit 0
fi
git -C "$root" show "$mb:$list" >"$scratch/base" || exit 2
[ -r "$root/$list" ] \
  || {
    printf '%s\n' "$me: $list is gone, removing every migration the merge base with $base holds" >&2
    exit 1
  }

# The entry lines are every line but comments and blank ones. A list whose
# entries are not `<n> <sha256>` numbered from 1 is malformed.
awk -v me="$me" -v list="$list" -v base="$base" -v mb="$mb" '
  function entries(file, label, d,   n, line, f) {
    n = 0
    while ((getline line < file) > 0) {
      if (line ~ /^#/ || line ~ /^[[:space:]]*$/) continue
      if (split(line, f, " ") != 2 || f[1] != n + 1 "" || f[2] !~ /^[0-9a-f]+$/ || length(f[2]) != 64) {
        printf "%s: %s is malformed at \"%s\": each entry is <position> <sha256>, numbered from 1\n", me, label, line > "/dev/stderr"
        return -1
      }
      d[++n] = f[2]
    }
    close(file)
    return n
  }
  BEGIN {
    nb = entries(ARGV[1], list " on the merge base", b)
    nh = entries(ARGV[2], list, h)
    if (nb < 0) exit 2
    if (nh < 0) exit 1
    bad = 0
    for (p = 1; p <= nb; p++) {
      if (p <= nh && h[p] == b[p]) continue
      bad = 1
      where = 0
      for (q = 1; q <= nh; q++) if (h[q] == b[p]) where = q
      if (where) how = "moved to position " where
      else if (p > nh) how = "removed"
      else how = "changed"
      printf "%s: migration %d on the merge base with %s (%s) is %s here; a migration the default branch holds is never edited, reordered or removed: append a new one instead\n", me, p, base, substr(mb, 1, 12), how > "/dev/stderr"
    }
    exit bad
  }
' "$scratch/base" "$root/$list"
rc=$?
[ "$rc" = 0 ] || exit "$rc"
printf '%s\n' "$me: $list only appends to the merge base with $base"
