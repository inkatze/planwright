#!/bin/bash
# Tests for scripts/check-core-migrations.sh — the store's migration list
# (core/internal/store/migrations.sum) changes only by appending: every entry
# the merge base with the default branch holds stays at its position, digest
# unchanged (core-rewrite REQ-B1.10).
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-check-core-migrations.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
G="$REPO_ROOT/scripts/check-core-migrations.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$G" ] || fail "scripts/check-core-migrations.sh missing or not executable"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-check-core-migrations.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT
# Fixture commits read no global or system git config (signing, hooks).
GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM
# Nor an inherited selector, which would send the fixture commits elsewhere.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

h() { printf '%064d' "$1"; }

# sums <digit>...: a migration list with one entry per digit, in order.
sums() {
  printf '# header\n'
  n=0
  for d in "$@"; do
    n=$((n + 1))
    printf '%d %s\n' "$n" "$(h "$d")"
  done
}

commit() {
  git -C "$1" -c user.name=t -c user.email=t@example.invalid add -A
  git -C "$1" -c user.name=t -c user.email=t@example.invalid commit -qm "$2"
}

# new_repo <dir> [<digit>...]: a repo whose base branch carries the list
# (none when no digit is given), checked out on a work branch.
new_repo() {
  r=$1
  shift
  mkdir -p "$r/core/internal/store"
  git -C "$r" init -q -b main
  if [ $# -gt 0 ]; then
    sums "$@" >"$r/core/internal/store/migrations.sum"
  else
    printf 'x\n' >"$r/README"
  fi
  commit "$r" base
  git -C "$r" branch base
  git -C "$r" checkout -q -b work
}

head_list() { sums "$@" >"$tmp/$name/core/internal/store/migrations.sum"; }

run_g() {
  rc=0
  "$G" --root "$tmp/$name" --base base >"$tmp/out" 2>"$tmp/err" || rc=$?
}

expect() {
  want_rc=$1 want=$2
  run_g
  [ "$rc" = "$want_rc" ] || fail "$name: exit $rc, want $want_rc: $(cat "$tmp/err")"
  [ -z "$want" ] || grep -qF "$want" "$tmp/err" || fail "$name: no '$want' in: $(cat "$tmp/err")"
}

# --- unchanged, and an appended entry, pass; so does a header change.
name=same
new_repo "$tmp/$name" 1 2 3
expect 0 ''
name=append
new_repo "$tmp/$name" 1 2 3
head_list 1 2 3 4
expect 0 ''
commit "$tmp/$name" append
expect 0 ''
name=header
new_repo "$tmp/$name" 1 2
{
  printf '# another header\n\n'
  sums 1 2 | sed 1d
} >"$tmp/$name/core/internal/store/migrations.sum"
expect 0 ''

# --- an edited entry, two reordered, and a removed one fail, committed or not.
name=edit
new_repo "$tmp/$name" 1 2 3
head_list 1 5 3
expect 1 'migration 2 on'
commit "$tmp/$name" edit
expect 1 'migration 2 on'
name=reorder
new_repo "$tmp/$name" 1 2 3
head_list 1 3 2 4
expect 1 'migration 2 on'
grep -qF 'moved to position 3' "$tmp/err" || fail "reorder: not named a move: $(cat "$tmp/err")"
name=remove
new_repo "$tmp/$name" 1 2 3
head_list 1 2
expect 1 'migration 3 on'
grep -qF 'removed' "$tmp/err" || fail "remove: not named a removal: $(cat "$tmp/err")"
name=removed-file
new_repo "$tmp/$name" 1 2
rm "$tmp/$name/core/internal/store/migrations.sum"
expect 1 'migrations.sum'

# --- a malformed list fails: a bad digest, a position out of sequence, a
# stray line.
for bad in hex gap stray; do
  name=malformed-$bad
  new_repo "$tmp/$name" 1 2
  case $bad in
    hex) sums 1 2 | sed '3s/^2 0/2 Z/' ;;
    gap) sums 1 2 | sed '3s/^2 /3 /' ;;
    stray) {
      sums 1 2
      printf 'stray\n'
    } ;;
  esac >"$tmp/$name/core/internal/store/migrations.sum"
  expect 1 'malformed'
done

# --- a malformed list on the merge base is a bad base, not a finding; a list
# emptied to its comments removes every entry.
name=malformed-base
new_repo "$tmp/$name" 1 2
sums 1 2 | sed '3s/^2 /3 /' >"$tmp/$name/core/internal/store/migrations.sum"
commit "$tmp/$name" "malformed base"
git -C "$tmp/$name" branch -f base
expect 2 'on the merge base is malformed'
name=emptied
new_repo "$tmp/$name" 1 2
printf '# header\n' >"$tmp/$name/core/internal/store/migrations.sum"
expect 1 'migration 1 on'
grep -qF 'migration 2 on' "$tmp/err" || fail "emptied: not every entry named: $(cat "$tmp/err")"

# --- an option without its value, and an unknown argument, are usage errors.
for args in --base --root --bogus; do
  rc=0
  "$G" "$args" >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 2 ] || fail "$args alone: exit $rc, want 2"
done

# --- the merge base, not the base's tip, is the reference: a branch behind a
# base that appended passes, and so does a base with no list yet.
name=behind
new_repo "$tmp/$name" 1 2
git -C "$tmp/$name" checkout -q main
sums 1 2 3 >"$tmp/$name/core/internal/store/migrations.sum"
commit "$tmp/$name" "append on main"
git -C "$tmp/$name" branch -f base
git -C "$tmp/$name" checkout -q work
expect 0 ''
name=first
new_repo "$tmp/$name"
head_list 1
expect 0 ''

# --- a base that does not resolve is a usage error, not a pass.
name=nobase
new_repo "$tmp/$name" 1
rc=0
"$G" --root "$tmp/$name" --base no-such-ref >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "unresolvable base: exit $rc, want 2"

# --- an inherited repository selector (a git hook exports GIT_DIR) does not
# redirect the comparison: the root's edited entry still fails even with
# GIT_DIR naming a repository whose merge base holds no list.
name=selector
new_repo "$tmp/$name" 1 2
head_list 1 5
new_repo "$tmp/decoy"
rc=0
GIT_DIR="$tmp/decoy/.git" GIT_WORK_TREE="$tmp/decoy" \
  "$G" --root "$tmp/$name" --base base >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 1 ] || fail "inherited GIT_DIR: exit $rc, want 1: $(cat "$tmp/out" "$tmp/err")"
grep -qF 'migration 2 on' "$tmp/err" || fail "inherited GIT_DIR: no finding in: $(cat "$tmp/err")"

echo "PASS: test-check-core-migrations.sh"
