#!/bin/sh
# test-ci-scripts.sh — the CI step scripts: scripts/ci-check-gate.sh passes
# only when every job result it reads is `success`, and scripts/ci-core.sh
# runs only the two core Go gates. POSIX sh; the `test` mise task also runs
# it under /bin/bash.
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
gate="$here/../scripts/ci-check-gate.sh"
core="$here/../scripts/ci-core.sh"
vars='LINT_RESULT PLAN_RESULT TEST_RESULT CORE_RESULT CORE_RACE_RESULT CORE_DIST_RESULT CORE_SMOKE_RESULT ALPINE_RESULT ALPINE_SMOKE_RESULT'
scratch=$(mktemp -d "${TMPDIR:-/tmp}/test-ci-scripts.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

fail() {
  printf '%s\n' "FAIL: $1" >&2
  exit 1
}

# gate_with <name> <value>: run the gate with every variable success except
# <name>, set to <value>; prints the exit status.
gate_with() {
  rc=0
  (
    for v in $vars; do
      export "$v=success"
    done
    export "$1=$2"
    sh "$gate" >"$scratch/out" 2>&1
  ) || rc=$?
  printf '%s\n' "$rc"
}

[ "$(gate_with LINT_RESULT success)" = 0 ] || fail "every job success did not pass the gate"
echo "ok: the gate passes when every job succeeded"

for v in $vars; do
  for bad in failure skipped cancelled ''; do
    [ "$(gate_with "$v" "$bad")" = 1 ] || fail "$v=$bad passed the gate"
  done
done
echo "ok: any one job failed, skipped, cancelled or empty fails the gate"

rc=0
(
  for v in $vars; do
    unset "$v"
  done
  sh "$gate" >"$scratch/out" 2>&1
) || rc=$?
[ "$rc" = 1 ] || fail "the gate with no results exited $rc"
echo "ok: the gate fails when no result is set"

rc=0
sh "$gate" extra >"$scratch/out" 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "the gate with an argument exited $rc"
echo "ok: the gate refuses an argument"

# A stub mise records what ci-core.sh asks it to run, and exits STUB_RC.
mkdir "$scratch/bin"
# shellcheck disable=SC2016 # the stub expands STUB_RC when it runs
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >"%s/ran"\nexit "${STUB_RC:-0}"\n' "$scratch" >"$scratch/bin/mise"
chmod +x "$scratch/bin/mise"
for task in check:go check:go-race; do
  rm -f "$scratch/ran"
  PATH="$scratch/bin:$PATH" sh "$core" "$task" || fail "ci-core.sh $task failed"
  [ "$(cat "$scratch/ran")" = "run $task" ] || fail "ci-core.sh $task ran: $(cat "$scratch/ran")"
done
echo "ok: ci-core.sh runs check:go and check:go-race"

rc=0
STUB_RC=7 PATH="$scratch/bin:$PATH" sh "$core" check:go >"$scratch/out" 2>&1 || rc=$?
[ "$rc" = 7 ] || fail "ci-core.sh exited $rc when its task exited 7"
echo "ok: ci-core.sh exits with its task's status"

for arg in '' check:test-time check check:go-racex 'check:go check:go-race'; do
  rm -f "$scratch/ran"
  rc=0
  # shellcheck disable=SC2086 # an empty arg is no argument; two words are two
  PATH="$scratch/bin:$PATH" sh "$core" $arg >"$scratch/out" 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "ci-core.sh '$arg' exited $rc"
  [ ! -e "$scratch/ran" ] || fail "ci-core.sh '$arg' ran mise"
done
echo "ok: ci-core.sh refuses any other argument, running nothing"

# A job's steps start from an empty workspace, so a step running one of these
# scripts must come after that job's checkout.
early=$(awk '
  /^  [A-Za-z0-9_-]+:$/ { job = $1; checked = 0 }
  /uses: actions\/checkout@/ { checked = 1 }
  /scripts\/ci-(check-gate|core)\.sh/ && !checked { print job " line " NR }
' "$here/../.github/workflows/ci.yml")
[ -z "$early" ] || fail "a CI step runs a ci script before its job's checkout: $early"
grep -q 'scripts/ci-check-gate\.sh' "$here/../.github/workflows/ci.yml" \
  || fail "ci.yml no longer runs scripts/ci-check-gate.sh"
echo "ok: every ci.yml step running these scripts follows its job's checkout"

echo "PASS: test-ci-scripts.sh"
