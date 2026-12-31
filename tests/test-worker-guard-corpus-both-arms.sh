#!/bin/bash
# The worker guard's corpus, replayed under the `own-branch scratch` policy
# (REQ-H1.3).
#
# The per-change check picks a test by the paths its text names, so keep these:
# scripts/worker-command-guard.sh, tests/fixtures/worker-guard-corpus.tsv,
# tests/lib/worker-guard-corpus.sh, tests/lib/guard-analysis-copy.sh.
set -u
unset CDPATH
# shellcheck source=tests/lib/worker-guard-corpus-suite.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-guard-corpus-suite.sh"

replay_columns 4

finish_corpus_suite worker-guard-corpus-both-arms
