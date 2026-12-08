#!/bin/bash
# Mutation proof for tests/test-worker-command-guard-routine.sh: review threads.
# What a mutant is and when its suite counts as guarding a case is stated in
# tests/lib/worker-command-guard-mutation.sh. The mutants run side by side.
# shellcheck disable=SC2016 # the sed expressions carry literal dollars
set -u
unset CDPATH
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROUTINE="$ROOT/tests/test-worker-command-guard-routine.sh"
# shellcheck source=tests/lib/worker-command-guard-mutation.sh
. "$ROOT/tests/lib/worker-command-guard-mutation.sh"

mutant thread-needs-no-bot 's@^thread_bot_only() {$@thread_bot_only() { return 0;@'
mutant thread-ignores-the-unit-pr 's@\[ -n "\$REC_UNIT" \] [&][&] \[ "\$unit_url" = "https://github.com/\$2/pull/\$3" \]$@true@'
mutant thread-lets-a-human-in 's@or (.user.type == "User" and .user.login == \$v)@or true@'

mutant_verdicts
