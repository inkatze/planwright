#!/bin/bash
# Tests for scripts/converge-sync-main.sh on a spec's amendment branch
# (planwright/<spec>/amendment-<n>): the sync runs there only for the session
# whose launch names the branch, as the policy guard admits the plain base
# merge there (a kickoff scope for its spec, or the launch record's
# spec_branch), checked out in a linked worktree; every other refusal stands.
# The unit-branch arms are tests/test-converge-sync-resolve.sh's.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_NAMESPACE GIT_PREFIX

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

SYNC="$here/../scripts/converge-sync-main.sh"
TAB=$(printf '\t')

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$SYNC" ] || fail "scripts/converge-sync-main.sh missing or not executable"

SANDBOX=$(mktemp -d "${TMPDIR:-/tmp}/converge-sync-amendment.XXXXXX")
trap 'rm -rf "$SANDBOX"' EXIT

PLANWRIGHT_ADOPTER_OVERLAY="$SANDBOX/no-adopter"
PLANWRIGHT_LOCAL_CONFIG="$SANDBOX/local.yml"
export PLANWRIGHT_ADOPTER_OVERLAY PLANWRIGHT_LOCAL_CONFIG

set_knobs() {
  printf '%s\n' 'converge_sync_main: always' "$@" >"$PLANWRIGHT_LOCAL_CONFIG"
}

gitc() {
  _gitc_dir="$1"
  shift
  git -C "$_gitc_dir" -c user.name=test -c user.email=test@example.invalid \
    -c commit.gpgsign=false -c init.defaultBranch=main "$@"
}

rec() { # <output> <tag> — the first record's second field
  printf '%s\n' "$1" | awk -F"$TAB" -v t="$2" '$1==t {print $2; exit}'
}

AM=planwright/demo/amendment-2

# fixture <name> — a bare origin with `main`, a seed clone to push from, a
# primary clone, and a linked worktree of it on the amendment branch carrying
# one commit of its own, with origin/main moved past it. Sets T and W.
fixture() {
  T="$SANDBOX/$1"
  mkdir -p "$T"
  git -c init.defaultBranch=main init -q --bare "$T/origin.git"
  git clone -q "$T/origin.git" "$T/seed" 2>/dev/null
  printf 'base\n' >"$T/seed/shared.txt"
  gitc "$T/seed" add -A
  gitc "$T/seed" commit -q -m "base"
  gitc "$T/seed" branch -M main
  gitc "$T/seed" push -q origin main
  git clone -q "$T/origin.git" "$T/primary" 2>/dev/null
  git -C "$T/primary" config user.name test
  git -C "$T/primary" config user.email test@example.invalid
  git -C "$T/primary" config commit.gpgsign false
  W="$T/amend"
  gitc "$T/primary" worktree add -q -b "$AM" "$W" origin/main 2>/dev/null
  printf 'amendment text\n' >"$W/amendment.md"
  gitc "$W" add -A
  gitc "$W" commit -q -m "docs(spec): draft the amendment"
  printf 'from main\n' >"$T/seed/other.txt"
  gitc "$T/seed" add -A
  gitc "$T/seed" commit -q -m "advance main"
  gitc "$T/seed" push -q origin main
  ADV=$(gitc "$T/seed" rev-parse HEAD)
}

# run_sync <scope> <record> [args...] — the sync as a session launched with
# that scope and record, its project directory the amendment worktree unless
# PROJ names another. Sets OUT, ERR, RC.
run_sync() {
  local scope=$1 record=$2 e="$SANDBOX/err"
  shift 2
  RC=0
  OUT=$(PLANWRIGHT_WORKER_SCOPE=$scope PLANWRIGHT_WORKER_SESSION_RECORD=$record \
    CLAUDE_PROJECT_DIR="${PROJ:-$W}" "$SYNC" "$@" 2>"$e") || RC=$?
  ERR=$(cat "$e")
}

# record <name> <lines...> — a launch record outside every worktree; prints
# its path.
record() {
  local f="$SANDBOX/records/$1"
  mkdir -p "$SANDBOX/records"
  shift
  printf '%s\n' "$@" >"$f"
  chmod 600 "$f"
  printf '%s' "$f"
}

merged() { gitc "$W" merge-base --is-ancestor "$ADV" HEAD; }

# ---------------------------------------------------------------------------
# The session whose launch names the amendment branch syncs it.
# ---------------------------------------------------------------------------
a1() {
  local scope
  for scope in kickoff-demo kickoff-demo-a2 kickoff-demo-a2b kickoff-demo-a2-delta; do
    fixture "a1-$scope"
    set_knobs
    run_sync "$scope" '' "$W"
    [ "$RC" -eq 0 ] || fail "a1: scope $scope should sync its amendment branch, got $RC: $ERR"
    [ "$(rec "$OUT" sync)" = merged ] || fail "a1: scope $scope: expected sync=merged, got: $OUT"
    merged || fail "a1: scope $scope: origin/main is not in the amendment branch's history"
    [ "$(gitc "$W" symbolic-ref --short HEAD)" = "$AM" ] || fail "a1: scope $scope: the sync left the amendment branch"
  done
  echo "ok a1: a kickoff scope for the spec, or the amendment's own, syncs the amendment branch"
}

a2() {
  fixture a2
  set_knobs
  run_sync task-1 "$(record a2 "unit_branch=planwright/flight/x-0123abcd" "spec_branch=$AM")" "$W"
  [ "$RC" -eq 0 ] || fail "a2: a launch record naming the amendment branch should sync it, got $RC: $ERR"
  merged || fail "a2: origin/main is not in the amendment branch's history"
  echo "ok a2: a launch record's spec_branch syncs the amendment branch it names"
}

# The shipped on-need default skips a sync no need calls for, as on a unit
# branch, and exits 0: a spec-only amendment draft's convergence can open.
a3() {
  fixture a3
  printf '%s\n' 'converge_sync_main: on-need' >"$PLANWRIGHT_LOCAL_CONFIG"
  run_sync kickoff-demo-a2 '' "$W"
  [ "$RC" -eq 0 ] || fail "a3: an on-need sync with no need should exit 0, got $RC: $ERR"
  [ "$(rec "$OUT" sync)" = skipped ] || fail "a3: expected sync=skipped, got: $OUT"
  ! merged || fail "a3: an on-need sync with no need merged"
  echo "ok a3: under on-need the amendment branch's sync skips with exit 0"
}

# ---------------------------------------------------------------------------
# A session whose launch does not name the branch is refused, nothing touched.
# ---------------------------------------------------------------------------
refused() { # <label> <scope> <record>
  local before
  before=$(gitc "$W" rev-parse HEAD)
  run_sync "$2" "$3" "$W"
  [ "$RC" -eq 10 ] || fail "$1: expected exit 10 (off-branch), got $RC: $ERR"
  case $ERR in
    *"launch does not name"*) ;;
    *) fail "$1: the refusal does not say the launch names no such branch: $ERR" ;;
  esac
  [ "$(gitc "$W" rev-parse HEAD)" = "$before" ] || fail "$1: a refused sync moved the branch"
}

b1() {
  local scope
  fixture b1
  set_knobs
  for scope in '' task-1 flight-amendment-gaps kickoff-other kickoff-demox kickoff-dem kickoff-demo-a1 \
    kickoff-demo-a22 kickoff-demo-a02 kickoff-demo-a kickoff-demo-a2-Delta kickoff-demo-a2B kickoff-demo-a2bc \
    kickoff-demo-a2- kickoff-demo-a2-del-ta kickoff-demo-x-a2 xkickoff-demo; do
    refused "b1 (scope '$scope')" "$scope" ''
  done
  echo "ok b1: a scope that names no kickoff of the spec, or another amendment's, is refused"
}

b2() {
  local inside
  fixture b2
  set_knobs
  refused "b2 (another branch)" task-1 "$(record b2-other 'spec_branch=planwright/demo/amendment-3')"
  refused "b2 (another spec)" task-1 "$(record b2-spec 'spec_branch=planwright/other/amendment-2')"
  refused "b2 (twice)" task-1 "$(record b2-twice "spec_branch=$AM" "spec_branch=$AM")"
  refused "b2 (unit_branch only)" task-1 "$(record b2-unit "unit_branch=$AM")"
  refused "b2 (missing file)" task-1 "$SANDBOX/records/none"
  # A record that would name the branch, reached by a path relative to the
  # caller's directory: the file exists there, so only the path's form refuses.
  record b2-rel "spec_branch=$AM" >/dev/null
  cd "$SANDBOX"
  [ -f records/b2-rel ] || fail "b2: the relative record is not reachable from the caller's directory"
  refused "b2 (relative path)" task-1 records/b2-rel
  cd "$here"
  inside="$W/.claude-record"
  printf 'spec_branch=%s\n' "$AM" >"$inside"
  refused "b2 (inside the worktree)" task-1 "$inside"
  rm -f "$inside"
  ln -s "$(record b2-target "spec_branch=$AM")" "$SANDBOX/records/b2-link"
  refused "b2 (a symlink)" task-1 "$SANDBOX/records/b2-link"
  echo "ok b2: a record that does not name the branch once, or is not the launcher's own file outside the worktree, is refused"
}

# The other spec branches stay out: only an amendment branch is admitted.
b3() {
  local b before long
  fixture b3
  set_knobs
  # One character past the spec-name bound.
  long=$(printf '%065d' 0)
  for b in planwright/demo/spec planwright/demo/spec-rework planwright/demo/amendment-x planwright/demo/amendment- \
    planwright/demo/amendment-3/x planwright/flight/amendment-2 planwright/Other/amendment-2 \
    "planwright/$long/amendment-2"; do
    gitc "$W" checkout -q -b "$b" "$AM"
    before=$(gitc "$W" rev-parse HEAD)
    run_sync kickoff-demo "$(record "b3" "spec_branch=$b")" "$W"
    [ "$RC" -eq 10 ] || fail "b3: a sync on $b should exit 10, got $RC: $ERR"
    case $ERR in
      *"is not a unit branch"*) ;;
      *) fail "b3: the refusal of $b does not say it is no branch the sync takes: $ERR" ;;
    esac
    [ "$(gitc "$W" rev-parse HEAD)" = "$before" ] || fail "b3: a refused sync moved $b"
    gitc "$W" checkout -q "$AM"
  done
  echo "ok b3: a sign-off, spec-rework or misnamed branch stays refused under a kickoff scope"
}

# The checks every sync makes still hold on an amendment branch.
b4() {
  local before
  fixture b4
  set_knobs
  # Checked out in the primary checkout, not a linked worktree.
  gitc "$W" checkout -q --detach
  gitc "$T/primary" checkout -q "$AM"
  before=$(gitc "$T/primary" rev-parse HEAD)
  PROJ="$T/primary" run_sync kickoff-demo '' "$T/primary"
  [ "$RC" -eq 10 ] || fail "b4: a sync in the primary checkout should exit 10, got $RC: $ERR"
  case $ERR in
    *"primary checkout"*) ;;
    *) fail "b4: the primary-checkout refusal does not name it: $ERR" ;;
  esac
  [ "$(gitc "$T/primary" rev-parse HEAD)" = "$before" ] || fail "b4: a refused sync moved the primary checkout"
  gitc "$T/primary" checkout -q main
  gitc "$W" checkout -q "$AM"

  # Not the session's own worktree.
  gitc "$T/primary" worktree add -q -b planwright/demo/task-1 "$T/unit" origin/main 2>/dev/null
  before=$(gitc "$W" rev-parse HEAD)
  PROJ="$T/unit" run_sync kickoff-demo '' "$W"
  [ "$RC" -eq 10 ] || fail "b4: a sync into a worktree that is not the session's should exit 10, got $RC: $ERR"
  case $ERR in
    *"is not this session's"*) ;;
    *) fail "b4: the refusal does not say the branch is not the session's: $ERR" ;;
  esac
  [ "$(gitc "$W" rev-parse HEAD)" = "$before" ] || fail "b4: a refused sync moved the amendment branch"

  # An operator's protected_branches addition still protects it.
  set_knobs "protected_branches: $AM"
  run_sync kickoff-demo '' "$W"
  [ "$RC" -eq 10 ] || fail "b4: a protected amendment branch should exit 10, got $RC: $ERR"
  case $ERR in
    *"protected set"*) ;;
    *) fail "b4: the protected refusal does not name the protected set: $ERR" ;;
  esac

  # worker_base_merge: deny skips the merge, as on a unit branch.
  set_knobs 'worker_base_merge: deny'
  run_sync kickoff-demo '' "$W"
  [ "$RC" -eq 0 ] && [ "$(rec "$OUT" sync)" = denied ] \
    || fail "b4: worker_base_merge deny should skip the merge with exit 0, got $RC: $OUT $ERR"
  [ "$(gitc "$W" rev-parse HEAD)" = "$before" ] || fail "b4: a denied sync moved the amendment branch"

  # A stacked base is still only the one the launch record names for the
  # branch as its unit: naming the branch as spec_branch names no base for it,
  # and neither does a base the record does not carry.
  set_knobs
  run_sync kickoff-demo "$(record b4-base "spec_branch=$AM" 'stack_base=origin/feature')" --base feature "$W"
  [ "$RC" -eq 2 ] || fail "b4: --base under a record naming no unit should exit 2, got $RC: $ERR"
  run_sync kickoff-demo "$(record b4-other "unit_branch=$AM" "spec_branch=$AM" 'stack_base=origin/other')" --base feature "$W"
  [ "$RC" -eq 2 ] || fail "b4: --base the record does not name should exit 2, got $RC: $ERR"
  case $ERR in
    *"not the stacked base"*) ;;
    *) fail "b4: the --base refusal does not name the stacked base: $ERR" ;;
  esac
  [ "$(gitc "$W" rev-parse HEAD)" = "$before" ] || fail "b4: a refused --base sync moved the amendment branch"
  echo "ok b4: the linked-worktree, own-worktree, protected-set, deny and stacked-base checks hold on an amendment branch"
}

# A unit branch is unchanged: no scope or record is asked of it.
c1() {
  fixture c1
  set_knobs
  gitc "$T/primary" worktree add -q -b planwright/demo/task-1 "$T/unit" origin/main 2>/dev/null
  PROJ="$T/unit" run_sync '' '' "$T/unit"
  [ "$RC" -eq 0 ] || fail "c1: a task branch should sync with no scope or record, got $RC: $ERR"
  [ "$(rec "$OUT" sync)" = fast-forward ] || fail "c1: expected sync=fast-forward, got: $OUT"
  echo "ok c1: a unit branch syncs as before"
}

# A git selector the caller's environment carries does not choose the
# repository the checks read: pointed at a unit branch's worktree, it would
# otherwise pass that branch off as the one being synced.
d1() {
  local before
  fixture d1
  set_knobs
  gitc "$T/primary" worktree add -q -b planwright/demo/task-1 "$T/unit" origin/main 2>/dev/null
  before=$(gitc "$W" rev-parse HEAD)
  RC=0
  ERR=$(GIT_DIR="$T/primary/.git/worktrees/unit" PLANWRIGHT_WORKER_SCOPE=task-1 PLANWRIGHT_WORKER_SESSION_RECORD='' \
    CLAUDE_PROJECT_DIR="$W" "$SYNC" "$W" 2>&1 >/dev/null) || RC=$?
  [ "$RC" -eq 10 ] || fail "d1: an inherited GIT_DIR should not admit the amendment branch, got $RC: $ERR"
  case $ERR in
    *"launch does not name"*) ;;
    *) fail "d1: the refusal does not name the amendment branch's own reason: $ERR" ;;
  esac
  [ "$(gitc "$W" rev-parse HEAD)" = "$before" ] || fail "d1: a refused sync moved the amendment branch"
  echo "ok d1: an inherited git selector does not redirect the sync's checks"
}

a1
a2
a3
b1
b2
b3
b4
c1
d1

echo "PASS: test-converge-sync-amendment.sh"
