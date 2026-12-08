#!/bin/bash
# Mutation proof for tests/test-worker-command-guard-routine.sh: mix, and the files it runs on.
# What a mutant is and when its suite counts as guarding a case is stated in
# tests/lib/worker-command-guard-mutation.sh. The mutants run side by side.
# shellcheck disable=SC2016 # the sed expressions carry literal dollars
set -u
unset CDPATH
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROUTINE="$ROOT/tests/test-worker-command-guard-routine.sh"
# shellcheck source=tests/lib/worker-command-guard-mutation.sh
. "$ROOT/tests/lib/worker-command-guard-mutation.sh"

mutant mix-ignores-the-diff 's@^mix_tree_clean() {$@mix_tree_clean() { return 0;@'
mutant mix-treats-code-as-inert 's@^mix_path_inert() {$@mix_path_inert() { return 0;@'
mutant mix-ignores-hidden-flags 's@^mix_tags_plain() {$@mix_tags_plain() { cat >/dev/null; return 0;@'
mutant mix-trusts-a-shadowable-base 's@show-ref --verify -s "refs/remotes/\$base"@rev-parse --verify -q "$base"@'
mutant mix-ignores-an-assignment '/^mix_run_ok() {$/,/^}$/s@^  \[ "\$VAR_C" -eq "\$VAR_SEED" \] || return 1$@  :@'

mutant_verdicts
