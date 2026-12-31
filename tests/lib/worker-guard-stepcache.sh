# shellcheck shell=bash
# shellcheck disable=SC2034 # the suites sourcing this read the names it sets
# worker-guard-stepcache.sh — the fixture the
# tests/test-worker-command-guard-stepcache*.sh suites share (sourced, never
# executed, after tests/lib/worker-command-guard-harness.sh): the corpus
# sandbox (tests/lib/worker-guard-corpus.sh), a linked worktree with one
# session record per policy column, and the helpers that run one row under
# those records. Sourcing builds the sandbox and exits the sourcing suite
# (status 1) when it cannot.

# The rows are split over those suites so that each stays under the per-file
# time budget (config/test-time-budget.yml): rows added to a suite count
# against that suite's budget alone.

# shellcheck source=tests/lib/worker-guard-corpus.sh
. "$REPO_ROOT/tests/lib/worker-guard-corpus.sh"

corpus_sandbox "$SANDBOX/box" "$REPO_ROOT" || {
  echo "FAIL: could not build the corpus sandbox" >&2
  exit 1
}
WT=$CORPUS_WORKTREE
SCR=$CORPUS_SCRATCH
OUT_DIR=$CORPUS_OUTSIDE
OTHER_WT=$CORPUS_BOX/other
STATE=$CORPUS_BOX/state
B=$CORPUS_UNIT_BRANCH
GIT_ISO=("GIT_CONFIG_GLOBAL=/dev/null" "GIT_CONFIG_NOSYSTEM=1")
# The guard's own root is an installed planwright root it trusts.
SREC=$GUARD_ROOT/scripts/step-record.sh
SRUN=$GUARD_ROOT/scripts/step-run.sh
printf 'x\n' >"$WT/out.log"
printf 'x\n' >"$SCR/out.log"
mkdir -p "$WT/nested"
: >"$WT/nested/.git"
ln -s "$OUT_DIR/x" "$WT/outside-link"

POLICIES=("" "own-branch" "scratch" "own-branch scratch")
T=2026-11-22T10:00:00Z

# no_wt <col>: the column's record with its worktree_root dropped.
no_wt() {
  grep -v '^worktree_root=' "$STATE/record.$1" >"$STATE/nowt.$1"
  printf '%s\n' "$STATE/nowt.$1"
}

# each <assert> <label> <command> [cwd]: the assertion under every policy
# value's record.
each() {
  local col
  for col in 1 2 3 4; do
    HOOK_ENV=("${GIT_ISO[@]}" "TMPDIR=$SCR" "PLANWRIGHT_WORKER_SESSION_RECORD=$STATE/record.$col")
    "$1" "F1.12 [${POLICIES[col - 1]}]: $2" "$3" Bash "${4:-$WT}"
  done
}
# one <assert> <label> <command> [cwd]: the assertion under the empty policy
# alone, for a spelling whose verdict no arm reaches: the step-script rule is
# read before any arm, so the rows run through `each` already show it holds
# at every value.
one() {
  HOOK_ENV=("${GIT_ISO[@]}" "TMPDIR=$SCR" "PLANWRIGHT_WORKER_SESSION_RECORD=$STATE/record.1")
  "$1" "F1.12 []: $2" "$3" Bash "${4:-$WT}"
}
# each_nowt <assert> <label> <command>: the same under records naming no
# worktree.
each_nowt() {
  local col
  for col in 1 2 3 4; do
    HOOK_ENV=("${GIT_ISO[@]}" "TMPDIR=$SCR" "PLANWRIGHT_WORKER_SESSION_RECORD=$(no_wt "$col")")
    "$1" "F1.12 [${POLICIES[col - 1]}, no worktree]: $2" "$3" Bash "$WT"
  done
}
one_nowt() {
  HOOK_ENV=("${GIT_ISO[@]}" "TMPDIR=$SCR" "PLANWRIGHT_WORKER_SESSION_RECORD=$(no_wt 1)")
  "$1" "F1.12 [, no worktree]: $2" "$3" Bash "$WT"
}
