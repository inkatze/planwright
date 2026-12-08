#!/bin/bash
# Mutation proof for tests/test-worker-command-guard-run-shapes.sh.
# What a mutant is and when its suite counts as guarding a case is stated in
# tests/lib/worker-command-guard-mutation.sh. The mutants run side by side.
# shellcheck disable=SC2016 # the sed expressions carry literal dollars
set -u
unset CDPATH
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROUTINE="$ROOT/tests/test-worker-command-guard-routine.sh"
SHAPES="$ROOT/tests/test-worker-command-guard-run-shapes.sh"
# shellcheck source=tests/lib/worker-command-guard-mutation.sh
. "$ROOT/tests/lib/worker-command-guard-mutation.sh"

mutant mix-ignores-its-own-run '/^    mix_run_ok || return 1$/,/^    return 0$/s@^    RUN_SEEN=1$@    :@' "$SHAPES"
mutant wrapper-admits-any-name 's@^routine_env_ok() {$@routine_env_ok() { return 0;@' "$SHAPES"
mutant wrapper-erl-flag-unscreened 's@^    ELIXIR_ERL_OPTIONS) \[\[ \$2 =~ .*$@    ELIXIR_ERL_OPTIONS) ;;@' "$SHAPES"
mutant wrapper-hides-an-own-unit-act 's@ [&][&] \[ "\${ROUTINE_WRAP:-0}" = 0 \] || return 1$@ || return 1@' "$SHAPES"
mutant declared-output-into-the-worktree 's@ob_redirect "\${ro\[i\]}" "\$t" sc || return 1@ob_redirect "${ro[i]}" "$t" || return 1@' "$SHAPES"
mutant mix-runs-through-the-router 's@^      compute-route.sh | \*/compute-route.sh) return 1 ;;$@      compute-route.sh | */compute-route.sh) ;;@' "$SHAPES"

mutant_verdicts
