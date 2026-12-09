#!/bin/bash
# Tests for scripts/worker-command-guard.sh: how a call of
# scripts/step-record.sh or scripts/step-run.sh is read and which worktree it
# may name (REQ-F1.12): one two-word --worktree then the verb, the own-cache
# rule in its other spellings, and the verbs that read no cache (excerpt,
# args-digest). The rows run in the sandbox tests/lib/worker-guard-stepcache.sh
# builds (on tests/lib/worker-guard-corpus.sh), under the policy values that
# lib's helpers name.
set -u
unset CDPATH
# shellcheck source=tests/lib/worker-command-guard-harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-command-guard-harness.sh"
# shellcheck source=tests/lib/worker-guard-stepcache.sh
. "$REPO_ROOT/tests/lib/worker-guard-stepcache.sh"

echo "### REQ-F1.12 — the reading: one two-word --worktree, then the verb"
each assert_defer "--worktree=<dir>" "$SREC --worktree=$WT new-run"
each assert_defer "a doubled --worktree" "$SREC --worktree $WT --worktree $WT new-run"
each assert_defer "a relative --worktree" "$SREC --worktree . new-run"
each assert_defer "a --worktree through a dot-dot" "$SREC --worktree $WT/../other new-run"
each assert_defer "a --worktree through a dot-dot back to the own worktree" "$SREC --worktree $WT/../$(basename "$WT") new-run"
each assert_defer "a --worktree with a dot segment" "$SREC --worktree $WT/. new-run"
each assert_defer "a --worktree with a doubled slash and a dot" "$SREC --worktree $WT//. new-run"
each assert_defer "a --worktree with a doubled slash" "$SREC --worktree $WT// new-run"
each assert_defer "a --worktree with no value" "$SREC --worktree"
each assert_defer "a --worktree through an untracked variable" "$SREC --worktree \$W new-run"
each assert_defer "another leading word" "$SREC --verbose new-run"
each assert_defer "--help before a verb" "$SREC --help new-run"
each assert_allow "usage alone, which opens no cache" "$SREC --help"
# step-run.sh has no help arm: it reads the session record and runs the
# resolver's check first, so the call is held to the own worktree like a verb.
one assert_defer "step-run.sh usage from another worktree" "$SRUN --help" "$OTHER_WT"
one assert_defer "step-record.sh usage from another worktree" "$SREC -h" "$OTHER_WT"
one_nowt assert_defer "step-run.sh usage with no worktree recorded" "$SRUN --help"
each assert_defer "an option before the verb" "$SREC -x new-run"
each assert_defer "an unknown step-record verb" "$SREC frobnicate"
each assert_defer "an unknown step-run verb" "$SRUN write --run 000001"
each assert_defer "a step-record verb given to step-run" "$SRUN render"
each assert_defer "no verb" "$SREC"

echo "### REQ-F1.12 — the own-cache rule, in its other spellings"
# The own-cache rule in its other spellings, on a few calls: the rule is
# read before the verb, so it holds alike for every verb
# tests/test-worker-command-guard-stepcache-verbs.sh runs. That suite runs
# the --worktree-naming-another-worktree and no-worktree rows under the
# empty policy alone; here they run under every policy value.
for p in "$SREC new-run" "$SREC write --completion --run 000001 --point pre-pr" "$SRUN audit --through pre-pr"; do
  script=${p%% *}
  rest=${p#* }
  name="${script##*/} ${rest%% *}"
  each assert_defer "$name, --worktree naming another worktree" "$script --worktree $OTHER_WT $rest"
  each assert_defer "$name, --worktree naming a directory outside" "$script --worktree $OUT_DIR $rest"
  each assert_defer "$name, from outside every worktree" "$p" "$OUT_DIR"
  each assert_defer "$name, from a nested repository" "$p" "$WT/nested"
  each assert_defer "$name, behind a step context naming another worktree" "PLANWRIGHT_STEP_WORKTREE=$OTHER_WT $p"
  each_nowt assert_defer "$name" "$p"
  each_nowt assert_defer "$name, --worktree naming it" "$script --worktree $WT $rest"
  one assert_allow "$name, from a subdirectory" "$p" "$WT/sub"
  one assert_allow "$name, behind the own step context" "PLANWRIGHT_STEP_WORKTREE=$WT $p"
  one assert_allow "$name, after an export" "export PLANWRIGHT_STEP_WORKTREE=$WT && $p"
  one assert_allow "$name, run by sh" "sh $p"
  one assert_allow "$name, run by bash" "bash $p"
  one assert_defer "$name, run by sh from another worktree" "sh $p" "$OTHER_WT"
done
each assert_allow "a chain of passing calls with an own-unit push" "$SREC write --completion --run 000001 --point post-pr && $SRUN audit --through post-pr && git push origin $B"

echo "### REQ-F1.12 — excerpt reads a worktree or scratch file only"
each assert_allow "excerpt of a worktree file" "$SREC excerpt out.log"
one assert_allow "excerpt of a worktree file by absolute path" "$SREC excerpt $WT/out.log"
each assert_allow "excerpt of a scratch file" "$SREC excerpt $SCR/out.log"
each assert_allow "excerpt with --worktree naming the own worktree" "$SREC --worktree $WT excerpt out.log"
each assert_defer "excerpt of a file outside" "$SREC excerpt $OUT_DIR/x"
one assert_defer "excerpt through a dot-dot out of the worktree" "$SREC excerpt ../$(basename "$OUT_DIR")/x"
one assert_defer "excerpt through a symlink out of the worktree" "$SREC excerpt outside-link"
one assert_defer "excerpt through a symlink out of the scratch root" "$SREC excerpt $SCR/escape"
one assert_defer "excerpt of the worktree's parent through a dot-dot leaf" "$SREC excerpt $WT/.."
one assert_defer "excerpt through a symlinked directory out of the worktree" "$SREC excerpt outlink/x"
one assert_allow "excerpt of a scratch file with --worktree naming the own worktree" "$SREC --worktree $WT excerpt $SCR/out.log"
one assert_allow "excerpt from a subdirectory" "$SREC excerpt ../out.log" "$WT/sub"
one assert_defer "excerpt of two files" "$SREC excerpt out.log out.log"
one assert_defer "excerpt with no file" "$SREC excerpt"
one assert_defer "excerpt from another worktree" "$SREC excerpt $WT/out.log" "$OTHER_WT"
one_nowt assert_defer "excerpt of a worktree file" "$SREC excerpt $WT/out.log"

echo "### REQ-F1.12 — args-digest passes as it did, no worktree needed"
each assert_allow "args-digest" "$SREC args-digest x"
each assert_allow "args-digest with --worktree naming the own worktree" "$SREC --worktree $WT args-digest x"
one assert_allow "args-digest from outside every worktree" "$SREC args-digest x" "$OUT_DIR"
one assert_allow "args-digest with --worktree naming another worktree" "$SREC --worktree $OTHER_WT args-digest x"
one assert_defer "args-digest after an unresolved --worktree" "$SREC --worktree \$W args-digest x"
each_nowt assert_allow "args-digest" "$SREC args-digest x"
one assert_defer "args-digest with a substitution" "$SREC args-digest \$(cat out.log)"

finish_suite worker-command-guard-stepcache
