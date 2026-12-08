#!/bin/bash
# Tests for scripts/worker-command-guard.sh: every scripts/step-record.sh
# and scripts/step-run.sh verb the requirement lists, excerpt aside, passes
# on the recorded worktree and nowhere else (REQ-F1.12). The rows run in the
# sandbox tests/lib/worker-guard-stepcache.sh builds (on
# tests/lib/worker-guard-corpus.sh), under the policy values that lib's
# helpers name.
set -u
unset CDPATH
# shellcheck source=tests/lib/worker-command-guard-harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-command-guard-harness.sh"
# shellcheck source=tests/lib/worker-guard-stepcache.sh
. "$REPO_ROOT/tests/lib/worker-guard-stepcache.sh"

echo "### REQ-F1.12 — the own-cache rule"
PASSING=(
  "$SREC write --completion --run 000001 --point pre-pr"
  "$SREC supersede --record 000001:pre-pr:1 --start $T --source session:abc"
  "$SREC render --run 000001"
  "$SREC list --effective"
  "$SREC lookup resume --run 000001 --point pre-pr"
  "$SREC heads --run 000001 --point pre-pr"
  "$SREC untrue"
  "$SREC fingerprint --paths scripts"
  "$SREC new-run"
  "$SREC regenerate --base origin/main --head HEAD --checklist-only"
  "$SREC status --point pre-ready-flip --repo o/r"
  "$SRUN resolve --run 000001 pre-pr --unattended"
  "$SRUN audit --through pre-pr"
  "$SRUN command --run 000001 --point pre-ci --step wire-githooks"
  "$SRUN begin --run 000001 --point pre-ci --step x --owner 123"
  "$SRUN end --run 000001 --point pre-ci --step x --exit 0"
  "$SRUN resume --run 000002 --from 000001:pre-pr"
  "$SRUN refire --run 000001"
)
for p in "${PASSING[@]}"; do
  script=${p%% *}
  rest=${p#* }
  name="${script##*/} ${rest%% *}"
  each assert_allow "$name, --worktree absent" "$p"
  each assert_allow "$name, --worktree naming the own worktree" "$script --worktree $WT $rest"
  one assert_defer "$name, --worktree naming another worktree" "$script --worktree $OTHER_WT $rest"
  one assert_defer "$name, from another worktree" "$p" "$OTHER_WT"
  one_nowt assert_defer "$name" "$p"
done

finish_suite worker-command-guard-stepcache-verbs
