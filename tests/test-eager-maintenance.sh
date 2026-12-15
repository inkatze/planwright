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

# is_loose <objects-dir> <id>: 0 when <id> is a loose object there.
is_loose() {
  [ -f "$1/${2%"${2#??}"}/${2#??}" ]
}

# commit_loose <checkout> <objects-dir> <content>: commit a new file; 0 when
# its blob is still a loose object under <objects-dir>, 1 when it was packed,
# 2 when the commit itself failed.
commit_loose() {
  printf '%s\n' "$3" >"$1/f-$3"
  git -C "$1" add "f-$3" || return 2
  git -C "$1" commit -q -m "$3" || return 2
  _blob=$(git -C "$1" rev-parse "HEAD:f-$3") || return 2
  is_loose "$2" "$_blob"
}

# count_packed <checkout>: commit three new files in a repository's main
# checkout; print how many of their blobs were packed.
count_packed() {
  _packed=0
  for _c in one two three; do
    commit_loose "$1" "$1/.git/objects" "$_c"
    [ $? -eq 1 ] && _packed=$((_packed + 1))
  done
  printf '%s\n' "$_packed"
}

# 1. Armed with the maintenance left on, every commit packs.
newrepo on
if eager_maintenance_arm "$tmp/on" "$tmp/eager"; then
  pass "a repository is armed"
else
  fail "a repository could not be armed"
fi
packed=$(count_packed "$tmp/on")
if [ "$packed" -eq 3 ]; then
  pass "an armed repository with the maintenance on is packed at every commit"
else
  fail "an armed repository with the maintenance on was packed at $packed of 3 commits"
fi

# A second repository armed through the same scratch, its sampled objects
# already chosen, packs too.
newrepo again
eager_maintenance_arm "$tmp/again" "$tmp/eager" || fail "a second repository could not be armed"
commit_loose "$tmp/again" "$tmp/again/.git/objects" one
if [ $? -eq 1 ]; then
  pass "a second repository armed through the same scratch is packed"
else
  fail "a second repository armed through the same scratch kept its object loose"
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
# A git older than the maintenance.auto key runs gc --auto straight from a
# commit, and an explicit maintenance run --auto ignores maintenance.auto;
# with the arming leaving gc the only task that packs, gc.auto alone stops
# both, so the off switch must hold against each.
blob=$(git -C "$tmp/off" rev-parse HEAD:f-one) || fail "could not read the off repository's blob"
git -C "$tmp/off" gc --auto || fail "the off repository's gc --auto failed"
git -C "$tmp/off" maintenance run --auto || fail "the off repository's maintenance run failed"
if is_loose "$tmp/off/.git/objects" "$blob"; then
  pass "an armed repository with the maintenance off survives an explicit automatic run"
else
  fail "an armed repository with the maintenance off was packed by an explicit automatic run"
fi

# A repository that sets the arming's own gc keys itself is still armed.
newrepo detach
git -C "$tmp/detach" config gc.autoDetach true
if eager_maintenance_arm "$tmp/detach" "$tmp/eager"; then
  pass "a repository setting gc.autoDetach itself is still armed"
else
  fail "a repository setting gc.autoDetach itself could not be armed"
fi

# A scratch path git prints quoted (a non-ASCII byte in its name) still arms,
# so the reach check cannot rest on matching the path git reports.
newrepo quoted
if eager_maintenance_arm "$tmp/quoted" "$tmp/eager-$(printf '\303\251')"; then
  commit_loose "$tmp/quoted" "$tmp/quoted/.git/objects" one
  if [ $? -eq 1 ]; then
    pass "a repository armed through a scratch path git quotes is packed"
  else
    fail "a repository armed through a scratch path git quotes kept its object loose"
  fi
else
  fail "a repository could not be armed through a scratch path git quotes"
fi

# 4. An unarmed repository sharing the global file, its name extending the
#    armed one's, is left alone. Its objects staying loose cannot show that
#    alone: only an armed repository gets the sampled objects that trip the
#    packing, so the marker must not reach it either.
newrepo on2
if [ -z "$(git -C "$tmp/on2" config --get eagerMaintenance.armed)" ]; then
  pass "an unarmed repository beside an armed one does not see the arming"
else
  fail "an unarmed repository beside an armed one sees the arming"
fi
loose=0
for c in one two three; do
  commit_loose "$tmp/on2" "$tmp/on2/.git/objects" "$c" && loose=$((loose + 1))
done
if [ "$loose" -eq 3 ]; then
  pass "an unarmed repository beside an armed one keeps its objects loose"
else
  fail "an unarmed repository beside an armed one was packed ($loose of 3 loose)"
fi

# 5. A global file the arming cannot scope to the repository refuses. The
#    relative one names a real file from the repository, so only the
#    absolute-path rule refuses it.
newrepo refuse
mkdir -p "$tmp/refuse/relative"
: >"$tmp/refuse/relative/gitconfig"
if (cd "$tmp/refuse" && GIT_CONFIG_GLOBAL=relative/gitconfig && eager_maintenance_arm "$tmp/refuse" "$tmp/eager"); then
  fail "the arming succeeded with a relative GIT_CONFIG_GLOBAL"
else
  pass "the arming refuses a relative GIT_CONFIG_GLOBAL"
fi
for g in /dev/null ''; do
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
#    search still yields two distinct sampled objects. The stopped search is
#    planted as the arming leaves it: a candidate file named by its number,
#    holding that number, and the paths list naming it, here the first
#    candidate the sample would pick, hashed in the repository's own object
#    format as the arming hashes it.
newrepo resumed
mkdir -p "$tmp/cands" "$tmp/partial"
i=0
while [ "$i" -lt 1024 ]; do
  i=$((i + 1))
  printf '%s\n' "$i" >"$tmp/cands/$i"
  printf '%s\n' "$tmp/cands/$i" >>"$tmp/cands/paths"
done
git -C "$tmp/resumed" hash-object --no-filters --stdin-paths <"$tmp/cands/paths" >"$tmp/cands/ids" \
  || fail "could not hash the candidates"
n=$(paste "$tmp/cands/ids" "$tmp/cands/paths" | awk -F '\t' '$1 ~ /^17/ { n = split($2, p, "/"); print p[n]; exit }')
[ -n "$n" ] || fail "no candidate's id starts with 17"
printf '%s\n' "$n" >"$tmp/partial/$n"
printf '%s\n' "$tmp/partial/$n" >"$tmp/partial/paths"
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

# 7. An armed repository still packs at every commit under the geometric
#    strategy git 2.54 made the default. The strategy goes in the system file,
#    which every other configuration file outranks as they would a built-in
#    default, so a git that knows the strategy but still defaults to gc runs
#    this case as 2.54 would. A git that accepts an unknown strategy name
#    predates geometric and would run gc instead, so it skips the case; a
#    failure of the geometric probe itself fails it.
newrepo geometric
printf '[maintenance]\n\tstrategy = geometric\n' >"$tmp/geometric.gitconfig" \
  || fail "could not write the geometric system configuration"
unset GIT_CONFIG_NOSYSTEM
export GIT_CONFIG_SYSTEM="$tmp/geometric.gitconfig"
if [ "$(git -C "$tmp/geometric" config --get maintenance.strategy)" != geometric ]; then
  fail "the geometric system configuration does not reach the repository"
elif git -C "$tmp/geometric" -c maintenance.strategy=no-such-strategy maintenance run --auto 2>/dev/null; then
  echo "skip: this git predates the geometric maintenance strategy"
elif ! git -C "$tmp/geometric" maintenance run --auto 2>"$tmp/geometric.err"; then
  fail "the geometric strategy probe failed: $(cat "$tmp/geometric.err")"
elif eager_maintenance_arm "$tmp/geometric" "$tmp/eager"; then
  packed=$(count_packed "$tmp/geometric")
  if [ "$packed" -eq 3 ]; then
    pass "an armed repository under the geometric strategy is packed at every commit"
  else
    fail "an armed repository under the geometric strategy was packed at $packed of 3 commits"
  fi
else
  fail "a repository could not be armed under the geometric strategy"
fi
unset GIT_CONFIG_SYSTEM
export GIT_CONFIG_NOSYSTEM=1

if [ "$failures" -eq 0 ]; then
  echo "all eager-maintenance tests passed"
  exit 0
fi
echo "$failures eager-maintenance test(s) failed" >&2
exit 1
