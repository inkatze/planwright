#!/bin/bash
# Tests for scripts/worker-command-guard.sh: a worker's own step-script calls
# carrying the step context as an `env` prefix or plain leading assignments.
# tests/test-worker-command-guard.sh holds the suite's overview; all its files
# source tests/lib/worker-command-guard-harness.sh, which states the contract.
set -u
unset CDPATH
# shellcheck source=tests/lib/worker-command-guard-harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-command-guard-harness.sh"

echo "### step-context prefix on an installed root's step scripts"
SR="$PLUGIN_ROOT/scripts/step-run.sh"
SREC="$PLUGIN_ROOT/scripts/step-record.sh"
: >"$SR"
: >"$SREC"
WT="$SANDBOX/install/worktree"
mkdir -p "$WT/scripts"
: >"$WT/.git"
: >"$WT/scripts/step-run.sh"
# A step-script call passes only on the recorded worktree (REQ-F1.12), so the
# session record names this one, canonically, as the launcher writes it.
WT=$(cd "$WT" && pwd -P)
write_record "$SANDBOX/install/stepenv.record" "$WT"
HOOK_ENV=("PLANWRIGHT_ROOT=$PLUGIN_ROOT" "PLANWRIGHT_WORKER_SESSION_RECORD=$SANDBOX/install/stepenv.record")

CTX="PLANWRIGHT_STEP_UNIT_KIND=flight PLANWRIGHT_STEP_BRANCH=planwright/flight/x PLANWRIGHT_STEP_BASE_BRANCH=main PLANWRIGHT_STEP_WORKTREE=$WT"
assert_allow "the bare step-record call (baseline)" "$SREC new-run" Bash "$WT"
assert_allow "env + step names + step-record.sh" "env $CTX $SREC new-run" Bash "$WT"
assert_allow "env + step names + step-run.sh" "env $CTX $SR audit --through pre-pr --base origin/main" Bash "$WT"
assert_allow "plain assignments + step-record.sh" "$CTX $SREC new-run" Bash "$WT"
assert_allow "plain assignments + step-run.sh" "$CTX $SR audit --through pre-pr" Bash "$WT"
assert_allow "every documented context name" \
  "env PLANWRIGHT_STEP_SPEC= PLANWRIGHT_STEP_TASK_IDS= $SREC new-run" Bash "$WT"
assert_allow "numeric PR number and task ids" \
  "env PLANWRIGHT_STEP_PR_NUMBER=12 PLANWRIGHT_STEP_TASK_IDS=3.1 $SREC new-run" Bash "$WT"
assert_allow "chained after a known-safe segment" "git status && env $CTX $SREC new-run" Bash "$WT"

assert_defer "a non-step name" "env FOO=1 $SREC new-run" Bash "$WT"
assert_defer "a non-step name among step names" "env $CTX FOO=1 $SREC new-run" Bash "$WT"
assert_defer "PATH" "env PLANWRIGHT_STEP_BRANCH=b PATH=/tmp $SREC new-run" Bash "$WT"
assert_defer "LD_PRELOAD as a plain assignment" "LD_PRELOAD=/tmp/x.so $SREC new-run" Bash "$WT"
assert_defer "a misspelled step name" "env PLANWRIGHT_STEP_BRANC=b $SREC new-run" Bash "$WT"
assert_defer "a step-like name with no underscore" "env PLANWRIGHT_STEPBRANCH=b $SREC new-run" Bash "$WT"
assert_defer "env -i" "env -i $CTX $SREC new-run" Bash "$WT"
assert_defer "env -u" "env -u X $CTX $SREC new-run" Bash "$WT"
assert_defer "env -S" "env -S '$CTX $SREC new-run'" Bash "$WT"
assert_defer "env -C" "env -C /tmp $CTX $SREC new-run" Bash "$WT"
assert_defer "env after the assignments" "$CTX env $SREC new-run" Bash "$WT"
assert_defer "a command substitution in a value" "env PLANWRIGHT_STEP_BRANCH=\$(id) $SREC new-run" Bash "$WT"
assert_defer "a variable in a value" "env PLANWRIGHT_STEP_BRANCH=\$B $SREC new-run" Bash "$WT"
assert_defer "a backtick in a value" "env PLANWRIGHT_STEP_BRANCH=\`id\` $SREC new-run" Bash "$WT"
assert_defer "a glob in a value" "env PLANWRIGHT_STEP_BRANCH=* $SREC new-run" Bash "$WT"
assert_defer "a quote-spliced value" "env PLANWRIGHT_STEP_BRANCH=a'\$(id)'b $SREC new-run" Bash "$WT"
assert_defer "a value tracked from an earlier assignment" "B=main && env PLANWRIGHT_STEP_BRANCH=\$B $SREC new-run" Bash "$WT"
assert_defer "a script path tracked from an earlier assignment" "S=$SREC && env $CTX \$S new-run" Bash "$WT"
assert_defer "a value opened with an equals sign" "env PLANWRIGHT_STEP_BRANCH==ls $SREC new-run" Bash "$WT"
assert_defer "a value holding colon-equals" "env PLANWRIGHT_STEP_BRANCH=a:=ls $SREC new-run" Bash "$WT"
assert_defer "inside a fish -c string" "fish -c 'env $CTX $SREC new-run'" Bash "$WT"
assert_defer "an invalid unit kind" "env PLANWRIGHT_STEP_UNIT_KIND=evil $SREC new-run" Bash "$WT"
assert_defer "the worktree's own scripts/ copy" "env $CTX $WT/scripts/step-run.sh audit" Bash "$WT"
assert_defer "a different command after the prefix" "env $CTX git push origin main" Bash "$WT"
assert_defer "a different installed script after the prefix" "env $CTX $PLUGIN_ROOT/scripts/plug.sh" Bash "$WT"
assert_defer "bash running the step script" "env $CTX bash $SREC new-run" Bash "$WT"
assert_defer "the prefix with no command" "env $CTX" Bash "$WT"
assert_defer "a redirect to a real file" "env $CTX $SREC new-run > out.txt" Bash "$WT"

echo "### the shapes workers prompted on: help, quoted context values"
# Each allowed line but a control is a shape a worker session raised a prompt
# for on 0.89.0; a control was approved before and pins that it still is.
assert_allow "step-run.sh --help" "$SR --help" Bash "$WT"
assert_allow "step-record.sh --help" "$SREC --help" Bash "$WT"
assert_allow "step-run.sh -h" "$SR -h" Bash "$WT"
assert_allow "step-record.sh -h" "$SREC -h" Bash "$WT"
assert_allow "--help with an exit-status tail" "$SR --help; echo rc=\$?" Bash "$WT"
RS="$PLUGIN_ROOT/scripts/resolve-steps.sh"
: >"$RS"
assert_allow "resolve-steps.sh --help (control)" "$RS --help" Bash "$WT"
assert_allow "resolve-steps.sh explaining the wired points (control)" \
  "$RS pre-implementation pre-ci convergence pre-pr post-pr --explain --unattended" Bash "$WT"
assert_allow "resolve-steps.sh explaining a point under the step context" \
  "export PLANWRIGHT_STEP_SPEC='' PLANWRIGHT_STEP_UNIT_KIND=flight; $RS pre-ci --explain --unattended" Bash "$WT"
assert_allow "resolve-steps.sh under a step-context prefix" \
  "env $CTX $RS pre-ci --explain --unattended" Bash "$WT"
assert_defer "resolve-steps.sh after a non-step export" \
  "export FOO=1; $RS pre-ci --explain --unattended" Bash "$WT"
assert_defer "resolve-steps.sh under a non-step prefix" \
  "FOO=1 $RS pre-ci --explain --unattended" Bash "$WT"
assert_allow "an exported empty value, single-quoted" \
  "export PLANWRIGHT_STEP_SPEC='' PLANWRIGHT_STEP_TASK_IDS='' PLANWRIGHT_STEP_UNIT_KIND=flight; $SR resolve --run 000001 pre-ci --unattended; echo rc=\$?" Bash "$WT"
assert_allow "an exported empty value, double-quoted" \
  "export PLANWRIGHT_STEP_SPEC=\"\" && $SR audit --through pre-pr" Bash "$WT"
assert_allow "exported task ids of a bundle, quoted" \
  "export PLANWRIGHT_STEP_SPEC=demo PLANWRIGHT_STEP_TASK_IDS='3 4.1' && $SR audit --through pre-pr" Bash "$WT"
assert_allow "a quoted worktree export" \
  "export PLANWRIGHT_STEP_WORKTREE='$WT' && $SREC new-run" Bash "$WT"
assert_allow "a quoted value in the env prefix" \
  "env PLANWRIGHT_STEP_TASK_IDS='3 4' PLANWRIGHT_STEP_SPEC='' $SREC new-run" Bash "$WT"
assert_allow "a quoted value as a plain leading assignment" \
  "PLANWRIGHT_STEP_SPEC=\"\" $SR audit --through pre-pr" Bash "$WT"

assert_defer "--help as an unknown verb's argument" "$SR evil --help" Bash "$WT"
assert_defer "--help with a second word" "$SR --help x" Bash "$WT"
assert_defer "--help under --worktree elsewhere" "$SR --worktree /tmp --help" Bash "$WT"
assert_defer "--help spelled through an unset variable" "$SR \$H" Bash "$WT"
assert_defer "a quoted value holding an expansion" \
  "export PLANWRIGHT_STEP_BRANCH=\"\$B\" && $SR audit --through pre-pr" Bash "$WT"
assert_defer "a quoted value holding a substitution" \
  "export PLANWRIGHT_STEP_BRANCH=\"\$(id)\" && $SR audit --through pre-pr" Bash "$WT"
assert_defer "a quoted value holding a space outside the task ids" \
  "export PLANWRIGHT_STEP_BRANCH='a b' && $SR audit --through pre-pr" Bash "$WT"
assert_defer "quoted task ids with a doubled space" \
  "export PLANWRIGHT_STEP_TASK_IDS='3  4' && $SR audit --through pre-pr" Bash "$WT"
assert_defer "quoted task ids holding a glob" \
  "export PLANWRIGHT_STEP_TASK_IDS='3 *' && $SR audit --through pre-pr" Bash "$WT"
assert_defer "a value quoted part-way" \
  "export PLANWRIGHT_STEP_BRANCH=main'x' && $SR audit --through pre-pr" Bash "$WT"
assert_defer "a quoted value spliced with a bare part" \
  "env PLANWRIGHT_STEP_BRANCH='a'b $SREC new-run" Bash "$WT"
assert_defer "a quoted invalid unit kind" \
  "export PLANWRIGHT_STEP_UNIT_KIND='evil' && $SR audit --through pre-pr" Bash "$WT"
assert_defer "a quoted worktree that is not the recorded one" \
  "export PLANWRIGHT_STEP_WORKTREE='/tmp' && $SREC new-run" Bash "$WT"
assert_defer "a quoted equals-led value" \
  "env PLANWRIGHT_STEP_BRANCH='=ls' $SREC new-run" Bash "$WT"
assert_defer "a quoted equals sign: no assignment, a program named by the word" \
  "PLANWRIGHT_STEP_BRANCH'='main $SREC new-run" Bash "$WT"
assert_defer "a quoted equals sign under env" \
  "env PLANWRIGHT_STEP_BRANCH'='main $SREC new-run" Bash "$WT"
assert_defer "a quoted name" "'PLANWRIGHT_STEP_BRANCH'=main $SREC new-run" Bash "$WT"
assert_defer "a quoted equals sign in an export" \
  "export PLANWRIGHT_STEP_BRANCH'='main && $SR audit --through pre-pr" Bash "$WT"
assert_defer "a backslash-escaped value" "env PLANWRIGHT_STEP_BRANCH=ma\\in $SREC new-run" Bash "$WT"
assert_defer "an escaped equals sign" "env PLANWRIGHT_STEP_BRANCH=\\=ls $SREC new-run" Bash "$WT"
assert_defer "an escaped space" "env PLANWRIGHT_STEP_BRANCH=main\\ x $SREC new-run" Bash "$WT"
assert_defer "a backtick inside double quotes" \
  "env PLANWRIGHT_STEP_BRANCH=\"a\`id\`\" $SREC new-run" Bash "$WT"
assert_defer "ANSI-C quoting" "env PLANWRIGHT_STEP_TASK_IDS=\$'3 4' $SREC new-run" Bash "$WT"
assert_defer "task ids quoted part-way around a space" \
  "env PLANWRIGHT_STEP_TASK_IDS=3' 4' $SREC new-run" Bash "$WT"
assert_defer "-h with a second word" "$SREC -h x" Bash "$WT"
assert_defer "--help under the own --worktree" "$SR --worktree $WT --help" Bash "$WT"
assert_defer "--help with its output redirected to a file" "$SREC --help > out.txt" Bash "$WT"
assert_defer "a sourced env file before the call" \
  ". $SANDBOX/install/env.sh; $SR audit --through pre-pr" Bash "$WT"
assert_defer "a hand-timed write, even after a quoted export" \
  "export PLANWRIGHT_STEP_SPEC='' && $SREC write --run 000001 --point pre-pr --step lint --start 2026-11-22T10:00:00Z --outcome passed" Bash "$WT"

finish_suite worker-command-guard-stepenv
