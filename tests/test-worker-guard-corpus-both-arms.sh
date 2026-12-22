#!/bin/bash
# The worker guard's corpus (tests/test-worker-guard-corpus.sh), replayed
# under the `own-branch scratch` policy (REQ-H1.3).
set -u
unset CDPATH
# shellcheck source=tests/lib/worker-guard-corpus-suite.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-guard-corpus-suite.sh"

replay_columns 4

finish_corpus_suite worker-guard-corpus-both-arms
