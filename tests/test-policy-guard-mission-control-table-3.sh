#!/bin/bash
# The mission-control tier's table, share 3 of its rows.
#
# The per-change check picks a test by the paths its text names, so keep these:
# scripts/policy-guard.sh, tests/fixtures/mission-control-guard-acts.tsv,
# tests/lib/policy-guard-harness.sh.
unset CDPATH
# shellcheck source=tests/lib/policy-guard-mission-control.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/policy-guard-mission-control.sh"

run_table_share 3

no_gh_calls
finish
