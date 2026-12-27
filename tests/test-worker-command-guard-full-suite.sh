#!/bin/bash
# Tests for the repository's one named suite command at the worker command
# guard (worker-permission-ergonomics REQ-A1.20, D-41): the session recorder
# declares the line /execute-task starts, and the guard judges it as any other
# declared check command, the `deny` block first. The rows run in the corpus
# sandbox (tests/lib/worker-guard-corpus.sh) with records the real recorder
# writes, and the started line is built from the skill's own text.
set -u
unset CDPATH
# shellcheck source=tests/lib/worker-command-guard-harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-command-guard-harness.sh"
# shellcheck source=tests/lib/worker-guard-corpus.sh
. "$REPO_ROOT/tests/lib/worker-guard-corpus.sh"

corpus_sandbox "$SANDBOX/box" "$REPO_ROOT" || {
  echo "FAIL: could not build the corpus sandbox" >&2
  exit 1
}
WT=$CORPUS_WORKTREE
STATE=$CORPUS_BOX/state
GIT_ISO=("GIT_CONFIG_GLOBAL=/dev/null" "GIT_CONFIG_NOSYSTEM=1")
# The installed copies lie in no git checkout, as a plugin cache does.
CACHE=$(mktemp -d /tmp/worker-command-guard-suite.XXXXXX) || exit 1
trap 'rm -rf "$SANDBOX" "$CACHE"' EXIT
CACHE=$(cd "$CACHE" && pwd -P)
INST=$CACHE/pw-1.0.0
OTHER=$CACHE/pw-1.0.1
mkdir -p "$INST" "$OTHER"
cp -R "$REPO_ROOT/scripts" "$REPO_ROOT/config" "$INST/"
cp -R "$REPO_ROOT/scripts" "$OTHER/"

under() {
  HOOK_ENV=("${GIT_ISO[@]}" "PLANWRIGHT_ROOT=$INST" "PLANWRIGHT_WORKER_SESSION_RECORD=$1")
}
declare_line() {
  local f=$STATE/$1.record
  {
    cat "$STATE/record.1"
    printf 'check_commands=%s\n' "$2"
  } >"$f"
  printf '%s\n' "$f"
}
LINE="$INST/scripts/detached-run.sh start -- $INST/scripts/full-suite-run.sh --run 000123 -- make check"
DECL="$INST/scripts/detached-run.sh start -- $INST/scripts/full-suite-run.sh --run <int> -- make check"

echo "### the start line and the status read, before anything is declared"
under "$STATE/record.1"
assert_defer "with nothing declared, the start line defers" "$LINE" Bash "$WT"
assert_allow "with nothing declared, a run's status reads unprompted" \
  "$INST/scripts/detached-run.sh status $CORPUS_SCRATCH/detached-run.abc123" Bash "$WT"
under "$(declare_line probe "$DECL")"
assert_allow "a declared start line is approved" "$LINE" Bash "$WT"

finish_suite "worker-command-guard-full-suite"
