#!/bin/bash
# Tests for tests/lib/eager-maintenance.sh: an armed repository that leaves
# git's automatic maintenance on is packed at its next commit, every time, and
# one that turns it off, or was never armed, keeps its objects loose. The
# suites that arm a fixture rely on this to fail whenever the fixture forgets
# the off switch, so a git that stops honouring the arming must fail here
# rather than leave them passing on nothing.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-eager-maintenance.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY \
  GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

here=$(cd "$(dirname "$0")" && pwd)

failures=0
pass() { echo "ok: $1"; }
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
trap 'exit 143' HUP INT TERM
mkdir "$tmp/home"
: >"$tmp/gitconfig"
export HOME="$tmp/home" GIT_CONFIG_GLOBAL="$tmp/gitconfig" GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
# shellcheck source=tests/lib/eager-maintenance.sh
. "$here/lib/eager-maintenance.sh"

# newrepo <name>: a fresh repository with automatic maintenance left as git
# ships it.
newrepo() {
  git init -q -b main "$tmp/$1" || fail "could not create the $1 repository"
}

# commit_loose <checkout> <objects-dir> <content>: commit a new file and
# succeed when its blob is still a loose object under <objects-dir>.
commit_loose() {
  printf '%s\n' "$3" >"$1/f-$3"
  git -C "$1" add "f-$3" || return 2
  git -C "$1" commit -q -m "$3" || return 2
  _blob=$(git -C "$1" rev-parse "HEAD:f-$3") || return 2
  [ -f "$2/${_blob%"${_blob#??}"}/${_blob#??}" ]
}

# 1. Armed with the maintenance left on, every commit packs.
newrepo on
if eager_maintenance_arm "$tmp/on" "$tmp/eager"; then
  pass "a repository is armed"
else
  fail "a repository could not be armed"
fi
packed=0
for c in one two three; do
  commit_loose "$tmp/on" "$tmp/on/.git/objects" "$c"
  [ $? -eq 1 ] && packed=$((packed + 1))
done
if [ "$packed" -eq 3 ]; then
  pass "an armed repository with the maintenance on is packed at every commit"
else
  fail "an armed repository with the maintenance on was packed at $packed of 3 commits"
fi

# 2. A commit in a linked worktree of the armed repository packs too.
git -C "$tmp/on" worktree add -q "$tmp/on-wt" -b side || fail "could not add a linked worktree"
commit_loose "$tmp/on-wt" "$tmp/on/.git/objects" side
if [ $? -eq 1 ]; then
  pass "a linked worktree's commit packs the armed repository"
else
  fail "a linked worktree's commit left the armed repository's object loose"
fi

# 3. The repository's own off switch outranks the arming.
newrepo off
eager_maintenance_off "$tmp/off" || fail "the off repository's maintenance could not be turned off"
eager_maintenance_arm "$tmp/off" "$tmp/eager" || fail "the off repository could not be armed"
if commit_loose "$tmp/off" "$tmp/off/.git/objects" one; then
  pass "an armed repository with the maintenance off keeps its objects loose"
else
  fail "an armed repository with the maintenance off was packed"
fi

# 4. An unarmed repository sharing the global file, its name extending the
#    armed one's, is left alone.
newrepo on2
loose=0
for c in one two three; do
  commit_loose "$tmp/on2" "$tmp/on2/.git/objects" "$c" && loose=$((loose + 1))
done
if [ "$loose" -eq 3 ]; then
  pass "an unarmed repository beside an armed one keeps its objects loose"
else
  fail "an unarmed repository beside an armed one was packed ($loose of 3 loose)"
fi

# 5. A global file the arming cannot scope to the repository refuses.
newrepo refuse
for g in relative/gitconfig /dev/null ''; do
  if (GIT_CONFIG_GLOBAL=$g && eager_maintenance_arm "$tmp/refuse" "$tmp/eager"); then
    fail "the arming succeeded with GIT_CONFIG_GLOBAL='$g'"
  else
    pass "the arming refuses GIT_CONFIG_GLOBAL='$g'"
  fi
done
if (unset GIT_CONFIG_GLOBAL && eager_maintenance_arm "$tmp/refuse" "$tmp/eager"); then
  fail "the arming succeeded with GIT_CONFIG_GLOBAL unset"
else
  pass "the arming refuses an unset GIT_CONFIG_GLOBAL"
fi

# 6. A scratch directory left by an arming that stopped partway through its
#    search still yields two distinct sampled objects.
n=0
while :; do
  n=$((n + 1))
  id=$(printf '%s\n' "$n" | git hash-object --stdin) || break
  case $id in 17*) break ;; esac
done
mkdir -p "$tmp/partial"
printf '%s\n' "$n" >"$tmp/partial/$n"
printf '%s\n' "$tmp/partial/$n" >"$tmp/partial/paths"
newrepo resumed
eager_maintenance_arm "$tmp/resumed" "$tmp/partial" || fail "the resumed repository could not be armed"
if [ "$(sort -u "$tmp/partial/written" | wc -l)" -eq 2 ]; then
  pass "an arming resumed over a partial search writes two distinct objects"
else
  fail "an arming resumed over a partial search wrote: $(tr '\n' ' ' <"$tmp/partial/written")"
fi
commit_loose "$tmp/resumed" "$tmp/resumed/.git/objects" one
if [ $? -eq 1 ]; then
  pass "a repository armed over a partial search is packed"
else
  fail "a repository armed over a partial search kept its object loose"
fi

if [ "$failures" -eq 0 ]; then
  echo "all eager-maintenance tests passed"
  exit 0
fi
echo "$failures eager-maintenance test(s) failed" >&2
exit 1
