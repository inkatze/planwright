#!/bin/bash
# Tests for scripts/worker-command-guard.sh: a worker's routine test,
# dependency-fetch and step-record runs as workers actually spell them
# (locale and test-partition assignments in any order, bare `nice` and
# `nice -n N`, `mise exec --`, `2>&1`, output into the worker's own scratch
# then `tail`, `| tail -N`, and a step-context export carrying a locale name),
# approved in the worker's own worktree under the default scratch posture.
# Every near spelling that would change what runs, write outside the scratch
# root, run outside the worktree, push, post or touch settings still defers.
# tests/test-worker-command-guard.sh holds the suite's overview; all its files
# source tests/lib/worker-command-guard-harness.sh, which states the contract.
set -u
unset CDPATH
# shellcheck source=tests/lib/worker-command-guard-harness.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/worker-command-guard-harness.sh"

B=planwright/flight/demo-0123abcd
CS=$(cd "$SANDBOX" && pwd -P)
SCR="$CS/scratch"
HOME_DIR="$CS/home"
mkdir -p "$SCR" "$CS/records" "$CS/units" "$CS/elsewhere" "$HOME_DIR/.claude/scripts"
SREC="$PLUGIN_ROOT/scripts/step-record.sh"
SRUN="$PLUGIN_ROOT/scripts/step-run.sh"
: >"$SREC"
: >"$SRUN"
RS="$HOME_DIR/.claude/scripts/review-state.sh"
: >"$RS"
chmod +x "$RS"
HEAD_SHA=0123456789abcdef0123456789abcdef01234567

# mkwt <name> [<record line>]: a fresh worktree whose HEAD is the PR base, the
# trusted remote ref in place, a mix project in it, and a session record under
# the default scratch posture plus own-branch, its TMPDIR the scratch root as
# the launcher exports it. WT and REC are left set.
mkwt() {
  WT="$CS/units/$1"
  REC="$CS/records/$1.record"
  mkdir -p "$WT/lib" "$WT/test" "$REC.audit"
  fixture_git init -q -b main "$WT" || exit 1
  printf 'defmodule M.MixProject do\nend\n' >"$WT/mix.exs"
  printf 'defmodule A do\nend\n' >"$WT/lib/a.ex"
  printf 'defmodule ATest do\nend\n' >"$WT/test/a_test.exs"
  printf '_build/\ndeps/\n' >"$WT/.gitignore"
  fixture_git -C "$WT" add -A && fixture_git -C "$WT" commit -q -m base || exit 1
  fixture_git -C "$WT" update-ref refs/remotes/origin/main HEAD
  fixture_git -C "$WT" checkout -q -b "$B"
  printf '%s\n' "policy=scratch own-branch" "unit_branch=$B" "worktree_root=$WT" "pr_base=origin/main" \
    "worker_base_merge=allow" "scratch_root=$SCR" "${2:-launch_backend=stream-json}" \
    "audit_log_home=$(cd -P -- "$REC.audit" && pwd -P)" >"$REC"
  HOOK_ENV=("PLANWRIGHT_ROOT=$PLUGIN_ROOT" "PLANWRIGHT_WORKER_SESSION_RECORD=$REC" "TMPDIR=$SCR" "HOME=$HOME_DIR")
}
# dirty: the worker's own edit, and the build and dependency directories a
# real run leaves behind.
dirty() {
  printf 'IO.puts(1)\n' >>"$WT/lib/a.ex"
  mkdir -p "$WT/deps/dep" "$WT/_build"
}

T=test/a_test.exs
ENV1='LC_ALL=C.UTF-8 ELIXIR_ERL_OPTIONS="+fnu" MIX_TEST_PARTITION=prtask2'
CASE1="$ENV1 nice mise exec -- mix test $T > $SCR/green4.log 2>&1; tail -n 4 $SCR/green4.log"
CASE2='ELIXIR_ERL_OPTIONS="+fnu" LC_ALL=C.UTF-8 mise exec -- mix deps.get 2>&1 | tail -3'

echo "### the scratch posture: the routine classes are live with TMPDIR at the scratch root"
mkwt clean
assert_allow "mix test with the scratch arm live" "mix test $T" Bash "$WT"
assert_allow "review-state.sh with the scratch arm live" "$RS sessions" Bash "$WT"
assert_defer "a tracked assignment still stops mix" "MIX_EXS=/tmp/x.exs; mix test" Bash "$WT"

echo "### case 2: dependency fetch on a tree at the PR base"
mkwt deps
assert_allow "case 2 as the order spells it" "$CASE2" Bash "$WT"
assert_allow "case 2 as the worker spelled it: an export, then the run" \
  "export LC_ALL=C.UTF-8 ELIXIR_ERL_OPTIONS=\"+fnu\" MIX_TEST_PARTITION=prtask2; mise exec -- mix deps.get 2>&1 | tail -5; git status -s" Bash "$WT"
assert_allow "the assignments in another order" "MIX_TEST_PARTITION=p2 LC_ALL=C.UTF-8 ELIXIR_ERL_OPTIONS=+fnu mix deps.get" Bash "$WT"
assert_allow "bare mix deps.get" "mix deps.get" Bash "$WT"
assert_allow "nice -n 10, | tail -N" "nice -n 10 mise exec -- mix deps.get | tail -3" Bash "$WT"
assert_allow "the other filename-encoding flags" "ELIXIR_ERL_OPTIONS=+fna LC_CTYPE=C.UTF-8 nice -n 0 mix deps.get" Bash "$WT"
assert_allow "a filename-encoding flag with its warning modifier" "ELIXIR_ERL_OPTIONS=+fnuw mix deps.get" Bash "$WT"
assert_defer "a run after deps.get loads what the fetch left" "mix deps.get; mix test $T" Bash "$WT"
assert_defer "the same through mise, joined by &&" "mise exec -- mix deps.get && mise exec -- mix test $T" Bash "$WT"
assert_defer "a second mix run in one command" "mix test $T && mix format" Bash "$WT"
assert_defer "nice taking -- as an option" "nice -- mix deps.get" Bash "$WT"
assert_defer "a locale value of dot-dot" "LC_ALL=.. mix deps.get" Bash "$WT"
assert_defer "mix deps.get with an argument" "mix deps.get --only prod" Bash "$WT"
assert_defer "mise exec with a tool before --" "mise exec erlang@27 -- mix deps.get" Bash "$WT"
assert_defer "mise x, an alias the rule does not read" "mise x -- mix deps.get" Bash "$WT"
mkdir -p "$WT/deps/dep"
assert_defer "a dependency directory already there may hold planted code" "$CASE2" Bash "$WT"

echo "### case 1 on a tree at the PR base"
mkwt base-test
assert_allow "case 1 as the worker spelled it" "$CASE1" Bash "$WT"
assert_allow "nice -n 5, 2>&1 | tail" "LANG=C.UTF-8 nice -n 5 mix test $T 2>&1 | tail -n 20" Bash "$WT"
assert_allow "output into \$TMPDIR, then tail" "nice mix test $T > \$TMPDIR/out.log 2>&1; tail -n 4 \$TMPDIR/out.log" Bash "$WT"
assert_allow "timeout, then bare nice" "timeout 600 nice mix test $T" Bash "$WT"
assert_defer "output into the worktree" "nice mix test $T > test/out.log 2>&1" Bash "$WT"
assert_defer "output outside the scratch root" "nice mix test $T > $CS/elsewhere/out.log 2>&1" Bash "$WT"
assert_defer "output teed outside the scratch root" "mix test $T 2>&1 | tee $CS/elsewhere/out.log" Bash "$WT"
assert_defer "a write before the run" "printf x > $SCR/x; mix test $T" Bash "$WT"
: >"$PLUGIN_ROOT/scripts/compute-route.sh"
assert_defer "routed to a host whose tree is never read" "nice $PLUGIN_ROOT/scripts/compute-route.sh -- mix test $T" Bash "$WT"

echo "### case 1 over the worker's own edits: a repository's declared runner"
mkwt edited-undeclared
dirty
assert_defer "worker-edited code, nothing declared" "$CASE1" Bash "$WT"
assert_defer "worker-edited code, bare mix test" "mix test $T" Bash "$WT"
mkwt edited "check_commands=mise exec -- mix test <path>...;mise exec -- mix deps.get"
dirty
assert_allow "case 1 as the worker spelled it" "$CASE1" Bash "$WT"
assert_allow "case 2 over a dependency directory" "$CASE2" Bash "$WT"
assert_allow "nice -n 5, | tail -N" "nice -n 5 mise exec -- mix test $T | tail -20" Bash "$WT"
assert_allow "output into \$TMPDIR, then tail" "mise exec -- mix test $T > \$TMPDIR/g.log 2>&1; tail -n 4 \$TMPDIR/g.log" Bash "$WT"
assert_allow "output appended into the scratch root" "mise exec -- mix test $T >> $SCR/g.log 2>&1" Bash "$WT"
assert_defer "output into the worktree" "mise exec -- mix test $T > test/out.log 2>&1" Bash "$WT"
assert_defer "output outside the scratch root" "mise exec -- mix test $T > $CS/elsewhere/g.log 2>&1" Bash "$WT"
assert_defer "a redirect through a variable" "mise exec -- mix test $T > \$OUT 2>&1" Bash "$WT"
assert_defer "a single-quoted \$TMPDIR is a literal name" "mise exec -- mix test $T > '\$TMPDIR/g.log'" Bash "$WT"
assert_defer "a path outside the worktree" "$ENV1 nice mise exec -- mix test ../x_test.exs" Bash "$WT"
mkdir -p "$CS/outside"
printf 'x\n' >"$CS/outside/mix.exs"
assert_defer "run from outside the worktree" "$CASE1" Bash "$CS/outside"
HOOK_ENV=("${HOOK_ENV[@]}" "TMPDIR=$CS/elsewhere")
assert_allow "the declared run alone, the scratch arm off" "mise exec -- mix test $T" Bash "$WT"
assert_defer "output into the scratch root, the scratch arm off" "mise exec -- mix test $T > $SCR/g.log 2>&1" Bash "$WT"

echo "### case 3: the step-context export carrying a locale name"
mkwt step
CTX="PLANWRIGHT_STEP_UNIT_KIND=flight PLANWRIGHT_STEP_SPEC= PLANWRIGHT_STEP_TASK_IDS= PLANWRIGHT_STEP_BRANCH=$B PLANWRIGHT_STEP_BASE_BRANCH=main PLANWRIGHT_STEP_WORKTREE=$WT"
CHAIN="$SREC write --completion --run 000001 --point convergence --head $HEAD_SHA && $SRUN resolve --run 000001 pre-pr --unattended"
assert_allow "case 3 as the worker spelled it" "export $CTX LC_ALL=C.UTF-8 && $CHAIN" Bash "$WT"
assert_allow "the locale name first" "export LC_ALL=C.UTF-8 $CTX && $CHAIN" Bash "$WT"
assert_allow "a quoted locale value" "export $CTX LANG=\"C.UTF-8\" && $CHAIN" Bash "$WT"
assert_allow "a locale prefix on the step call" "LC_ALL=C.UTF-8 $SRUN resolve --run 000001 pre-pr --unattended" Bash "$WT"
assert_allow "the locale exported again later" "export $CTX LANG=C.UTF-8 && export LANG=C.UTF-8 && $CHAIN" Bash "$WT"
assert_defer "a step name exported again later" "export $CTX && export PLANWRIGHT_STEP_UNIT_KIND=task && $CHAIN" Bash "$WT"
assert_defer "PATH in the export" "export $CTX PATH=/tmp && $CHAIN" Bash "$WT"
assert_defer "MIX_ENV in the export" "export $CTX MIX_ENV=prod && $CHAIN" Bash "$WT"
assert_defer "a substitution in the locale value" "export $CTX LC_ALL=\$(id) && $CHAIN" Bash "$WT"
assert_defer "a locale value naming a path" "export $CTX LC_ALL=/tmp/loc && $CHAIN" Bash "$WT"
assert_defer "a hand-timed record behind a locale prefix" \
  "LC_ALL=C.UTF-8 $SREC write --run 000001 --point pre-pr --step polish --start 2026-11-22T10:00:00Z --outcome passed" Bash "$WT"

echo "### an assignment that changes what runs stays a prefix and defers"
mkwt env-neg
for a in PATH=/tmp LD_PRELOAD=/tmp/x.so BASH_ENV=/tmp/x.sh GIT_DIR=/tmp/g GIT_CONFIG_GLOBAL=/tmp/c \
  MISE_CONFIG_FILE=/tmp/m.toml MISE_ENV=evil MIX_ENV=test MIX_EXS=/tmp/x.exs ERL_AFLAGS=-noshell \
  ELIXIR_ERL_OPTIONS=-eval ELIXIR_ERL_OPTIONS="'+fnu -pa /tmp'" ELIXIR_ERL_OPTIONS=+P \
  LC_ALL=../../x LANG=\$X MIX_TEST_PARTITION=\$\(id\) HOME=/tmp; do
  assert_defer "$a before mix test" "$a mix test $T" Bash "$WT"
done
assert_defer "a routine name after a refused one" "PATH=/tmp LC_ALL=C.UTF-8 mix test $T" Bash "$WT"
assert_defer "a quoted name" "'LC_ALL=C.UTF-8' mix test $T" Bash "$WT"

echo "### nice spellings the rule does not read"
for n in "nice -n -5" "nice -5" "nice --adjustment=5" "nice nice" "nice -n 20" "nice \$N"; do
  assert_defer "$n mix test" "$n mix test $T" Bash "$WT"
done
assert_defer "nice with nothing to run" "LC_ALL=C.UTF-8 nice" Bash "$WT"

echo "### pushes, posts and settings writes behind the wrappers"
assert_defer "a wrapped own-branch push" "LC_ALL=C.UTF-8 git push origin $B" Bash "$WT"
assert_defer "a niced own-branch push" "nice git push origin $B" Bash "$WT"
assert_defer "a push to main after the export" "export $CTX LC_ALL=C.UTF-8 && git push origin main" Bash "$WT"
assert_defer "a PR comment" "LC_ALL=C.UTF-8 gh pr comment 5 --body x" Bash "$WT"
assert_defer "an issue comment through the API" "nice gh api -X POST repos/o/r/issues/1/comments -f body=x" Bash "$WT"
assert_defer "a settings write" "LC_ALL=C.UTF-8 mix test $T > .claude/settings.json" Bash "$WT"
assert_defer "a settings write through tee" "mix test $T 2>&1 | LC_ALL=C.UTF-8 tee $HOME_DIR/.claude/settings.json" Bash "$WT"
assert_defer "a hooks write" "LC_ALL=C.UTF-8 nice cp lib/a.ex .git/hooks/pre-commit" Bash "$WT"

finish_suite worker-command-guard-run-shapes
