#!/bin/bash
# Tests for scripts/worker-command-guard.sh: a hand-timed
# scripts/step-record.sh write defers however it is spelled (REQ-F1.12).
# Hand-timed is every write but a --completion one, and any write carrying
# --start or --end. The rows run in the sandbox
# tests/lib/worker-guard-stepcache.sh builds (on
# tests/lib/worker-guard-corpus.sh), under the policy values that lib's
# helpers name.
set -u
unset CDPATH
# shellcheck source=tests/lib/worker-command-guard-harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-command-guard-harness.sh"
# shellcheck source=tests/lib/worker-guard-stepcache.sh
. "$REPO_ROOT/tests/lib/worker-guard-stepcache.sh"

echo "### REQ-F1.12 — a hand-timed write defers in every spelling"
HAND=(
  "a step write|write --run 000001 --point convergence --step polish --kind skill --target polish --hosting isolated --backend headless --start $T --end $T --outcome passed"
  "a re-fire write|write --run 000001 --point post-pr --step polish --kind skill --target polish --hosting isolated --backend headless --start $T --outcome passed --refire-of pre-pr"
  "a full-suite write|write --full-suite --run 000001 --pool gate --wait 0 --wait-outcome passed --start $T --end $T"
  "a step write with no times|write --run 000001 --point pre-pr --step x --outcome passed"
  "a completion write carrying --start|write --completion --run 000001 --point pre-pr --start $T"
  "a completion write carrying --end|write --completion --run 000001 --point pre-pr --end $T"
  "a completion write carrying --start=|write --completion --run 000001 --point pre-pr --start=$T"
  "a completion write carrying --end=|write --completion --run 000001 --point pre-pr --end=$T"
)
for h in "${HAND[@]}"; do
  label=${h%%|*}
  args=${h#*|}
  each assert_defer "$label, alone" "$SREC $args"
  each assert_defer "$label, behind a step-context prefix" "PLANWRIGHT_STEP_WORKTREE=$WT PLANWRIGHT_STEP_BRANCH=$B $SREC $args"
  each assert_defer "$label, after an export" "export PLANWRIGHT_STEP_WORKTREE=$WT PLANWRIGHT_STEP_BRANCH=$B && $SREC $args"
  each assert_defer "$label, before an own-unit push" "$SREC $args && git push origin $B"
  one assert_defer "$label, with --worktree naming the own worktree" "$SREC --worktree $WT $args"
  one assert_defer "$label, run by sh" "sh $SREC $args"
  one assert_defer "$label, under a timeout" "timeout 60 $SREC $args"
done
one assert_defer "a step write, behind env and a step-context prefix" "env PLANWRIGHT_STEP_WORKTREE=$WT $SREC write --run 000001 --point pre-pr --step x --start $T --outcome passed"
# The wrappers pass a passing verb, so the rows above defer for the write.
one assert_allow "new-run, behind env and a step-context prefix" "env PLANWRIGHT_STEP_WORKTREE=$WT $SREC new-run"
one assert_allow "new-run, under a timeout" "timeout 60 $SREC new-run"
one assert_allow "new-run, with --worktree naming the own worktree" "$SREC --worktree $WT new-run"
# A declared check command never approves a step-script call the rule refuses.
HOOK_ENV=("${GIT_ISO[@]}" "TMPDIR=$SCR" "PLANWRIGHT_WORKER_SESSION_RECORD=$STATE/declared.record")
{
  cat "$STATE/record.1"
  printf 'check_commands=%s\n' "$SREC write --run <word> --point <word> --step <word> --start <word> --outcome <word>"
} >"$STATE/declared.record"
assert_defer "F1.12 []: a step write a check command declares" "$SREC write --run 000001 --point pre-pr --step x --start $T --outcome passed" Bash "$WT"
each assert_defer "--start reached through a tracked assignment" "X=--start && $SREC write --completion --run 000001 --point pre-pr \$X $T"
each assert_defer "an untracked word in a completion write" "$SREC write --completion --run 000001 --point pre-pr \$X"
each assert_defer "a substitution in a completion write" "$SREC write --completion --run \$(cat run) --point pre-pr"
each assert_defer "a glob in a completion write" "$SREC write --completion --run 0* --point pre-pr"
each assert_defer "a supersede without --source" "$SREC supersede --record 000001:pre-pr:1 --start $T"
one assert_defer "--start spliced from quoted parts" "$SREC write --completion --run 000001 --point pre-pr --st''art $T"
one assert_defer "--start reached through a brace expansion" "$SREC write --completion --run 000001 --point pre-pr --{start,x} $T"
one assert_defer "--completion reached through a brace expansion" "$SREC write --{completion,x} --run 000001 --point pre-pr"
one assert_defer "--start quoted whole" "$SREC write --completion --run 000001 --point pre-pr \"--start\" $T"

# A shim's retained shell body records past the core, so no call of it is a
# worker's, however it is spelled.
for BODY in "$REPO_ROOT/scripts/step-record-shell.sh" "$REPO_ROOT/scripts/step-run-shell.sh"; do
  b=${BODY##*/}
  each assert_defer "$b: a step write" "$BODY write --run 000001 --point pre-pr --step x --start $T --outcome passed"
  each assert_defer "$b: a completion write" "$BODY write --completion --run 000001 --point pre-pr"
  each assert_defer "$b: new-run" "$BODY new-run"
  one assert_defer "$b: new-run, run by sh" "sh $BODY new-run"
  one assert_defer "$b: new-run, under a timeout" "timeout 60 $BODY new-run"
  one assert_defer "$b: behind a step-context prefix" "PLANWRIGHT_STEP_WORKTREE=$WT $BODY new-run"
done
# The runner's own verbs pass through its shim, so these rows fail only if
# the body itself is not refused.
BODY=$REPO_ROOT/scripts/step-run-shell.sh
each assert_defer "step-run-shell.sh: resolve" "$BODY resolve --run 000001 pre-pr --unattended"
each assert_defer "step-run-shell.sh: audit" "$BODY audit --through pre-pr"
each assert_defer "step-run-shell.sh: begin" "$BODY begin --run 000001 --point pre-ci --step x --owner 123"

finish_suite worker-command-guard-stepcache-handtimed
