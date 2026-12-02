#!/bin/bash
# Mutation proof for tests/test-worker-command-guard-routine.sh: the checkout and review state.
# What a mutant is and when its suite counts as guarding a case is stated in
# tests/lib/worker-command-guard-mutation.sh. The mutants run side by side.
# shellcheck disable=SC2016 # the sed expressions carry literal dollars
set -u
unset CDPATH
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROUTINE="$ROOT/tests/test-worker-command-guard-routine.sh"
# shellcheck source=tests/lib/worker-command-guard-mutation.sh
. "$ROOT/tests/lib/worker-command-guard-mutation.sh"

mutant mix-ignores-an-earlier-write 's@^  \[ "\$SEG_ARM0" = 0 \] [&][&] \[ "\$SEG_WROTE0" = 0 \].*$@  :@'
mutant mix-trusts-core-worktree 's@ --work-tree="\$REC_WT"@@'
mutant review-state-allows-a-script-in-the-worktree 's@^      \*:"\$REC_WT"/\*) return 1 ;;$@      *:"$REC_WT"/*) ;;@'
mutant review-state-ignores-an-assignment '/^review_state_call_ok() {$/,/^}$/s@^  \[ "\$VAR_C" -eq "\$VAR_SEED" \] || return 1$@  :@'
mutant review-state-runs-argv 's@^    register | unregister | sessions) ;;$@    register | unregister | sessions | evidence) ;;@'

mutant_verdicts
