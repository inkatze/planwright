#!/bin/bash
# The worker guard's corpus (tests/test-worker-guard-corpus.sh), replayed
# under the `own-branch scratch` policy (REQ-H1.3).
#
# scripts/check-diff-scoped.sh picks this file only for the paths it names:
# scripts/worker-command-guard.sh, tests/fixtures/worker-guard-corpus.tsv,
# tests/lib/worker-guard-corpus.sh.
set -u
unset CDPATH
# shellcheck source=tests/lib/worker-guard-corpus-suite.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-guard-corpus-suite.sh"

replay_columns 4

finish_corpus_suite worker-guard-corpus-both-arms
