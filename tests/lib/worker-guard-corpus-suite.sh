# shellcheck shell=bash
# worker-guard-corpus-suite.sh — what the worker-guard corpus test files share
# (sourced, never executed). Each replays the policy columns its own
# `replay_columns` line names, so no file replays more than one column within
# the per-file time limit. Sourcing builds the sandbox. The rows judge the
# guard's analysis, so HOOK is a copy with the shape check off.
unset CDPATH
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/guard-analysis-copy.sh
. "$REPO_ROOT/tests/lib/guard-analysis-copy.sh"
CORPUS="$REPO_ROOT/tests/fixtures/worker-guard-corpus.tsv"
# shellcheck source=tests/lib/worker-guard-corpus.sh
. "$REPO_ROOT/tests/lib/worker-guard-corpus.sh"

failures=0
passes=0
pass() {
  printf 'ok: %s\n' "$1"
  passes=$((passes + 1))
}
fail() {
  printf 'FAIL: %s\n' "$1" >&2
  failures=$((failures + 1))
}

command -v jq >/dev/null 2>&1 || {
  echo "FAIL: jq is required to run this suite" >&2
  exit 1
}

SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/worker-guard-corpus.XXXXXX")" || exit 1
trap 'rm -rf "$SANDBOX"' EXIT
corpus_sandbox "$SANDBOX/box" "$REPO_ROOT" || {
  echo "FAIL: could not build the corpus sandbox" >&2
  exit 1
}

guard_analysis_copy "$REPO_ROOT" "$SANDBOX/analysis" || exit 1
HOOK="$SANDBOX/analysis/scripts/worker-command-guard.sh"
run_guard() { /bin/bash "$HOOK"; }

# replay_columns <column>...: every corpus row under the named columns.
replay_columns() {
  local rc
  corpus_replay "$CORPUS" run_guard "$*"
  rc=$?
  if [ "$rc" -eq 2 ]; then
    fail "corpus: refused to replay (malformed corpus, unusable sandbox, or a failed hook call)"
  elif [ "$CORPUS_ROWS" -lt "$CORPUS_MIN_ROWS" ]; then
    fail "corpus: replayed $CORPUS_ROWS rows, below the minimum of $CORPUS_MIN_ROWS"
  elif [ "$rc" -eq 0 ]; then
    pass "corpus: $CORPUS_ROWS rows replayed under column(s) $*, none failed ($CORPUS_PENDING pending stall(s) reported)"
  else
    fail "corpus: $CORPUS_FAILED row(s) failed under column(s) $*, $CORPUS_FALSE_ALLOWS of them false-allows"
  fi
}

# finish_corpus_suite <name>: print the counts and set the exit status.
finish_corpus_suite() {
  echo
  printf '%s: %s passed, %s failed\n' "$1" "$passes" "$failures"
  [ "$failures" -eq 0 ]
}
