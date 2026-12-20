#!/bin/sh
# test-ci-scripts.sh — the CI step scripts: scripts/ci-check-gate.sh passes
# only when every job result it reads is `success`, scripts/ci-core.sh runs
# only the two core Go gates, and scripts/ci-mac-results.sh passes a main
# run only when its macOS jobs succeeded or a newer push to main cancelled
# them. POSIX sh; the `test` mise task also runs it under /bin/bash.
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

# ci-mac-results.sh: the check job's macOS verdict on a push to main. Every
# job's success passes; a job a newer push to main cancelled passes too, told
# from a timeout by main's tip (a stub git answers ls-remote with MAIN_TIP).
mac="$here/../scripts/ci-mac-results.sh"
this=1111111111111111111111111111111111111111
newer=2222222222222222222222222222222222222222
mkdir "$scratch/gitbin"
# shellcheck disable=SC2016 # the stub expands its variables when it runs
printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$*" >>"$GIT_LOG"' \
  '[ "${GIT_RC:-0}" = 0 ] || exit "$GIT_RC"' \
  '[ -z "${MAIN_TIP:-}" ] || printf "%s\trefs/heads/main\n" "$MAIN_TIP"' >"$scratch/gitbin/git"
chmod +x "$scratch/gitbin/git"
# mac_rc <commit> <main-tip> <arg>...: the script's exit status, its output in
# $scratch/out and each git call in $scratch/git.log.
mac_rc() {
  rc=0
  : >"$scratch/git.log"
  c=$1 t=$2
  shift 2
  GITHUB_SHA=$c MAIN_TIP=$t GIT_LOG="$scratch/git.log" PATH="$scratch/gitbin:$PATH" \
    sh "$mac" "$@" >"$scratch/out" 2>&1 || rc=$?
  printf '%s\n' "$rc"
}

[ "$(mac_rc "$this" "$this" macos-suite=success macos-smoke=success)" = 0 ] \
  || fail "every macOS job green did not pass: $(cat "$scratch/out")"
grep -q "macos-suite: success" "$scratch/out" || fail "the verdict did not print each result: $(cat "$scratch/out")"
[ ! -s "$scratch/git.log" ] || fail "every macOS job green still read main's tip"
echo "ok: every macOS job green passes without reading main's tip"

[ "$(mac_rc "$this" "$newer" macos-suite=cancelled macos-smoke=cancelled)" = 0 ] \
  || fail "macOS jobs cancelled by a newer push to main did not pass: $(cat "$scratch/out")"
grep -q "superseded" "$scratch/out" || fail "a superseded run did not say so: $(cat "$scratch/out")"
grep -q "ls-remote --exit-code origin refs/heads/main" "$scratch/git.log" \
  || fail "the verdict did not read main's tip from origin: $(cat "$scratch/git.log")"
[ "$(mac_rc "$this" "$newer" macos-suite=success macos-smoke=cancelled)" = 0 ] \
  || fail "one macOS job cancelled by a newer push, the other green, did not pass"
echo "ok: macOS jobs a newer push to main cancelled pass the main run"

[ "$(mac_rc "$this" "$this" macos-suite=cancelled macos-smoke=success)" = 1 ] \
  || fail "a cancelled macOS job on main's newest commit passed"
echo "ok: a cancelled macOS job with main still at this commit (a timeout) fails"

for bad in failure skipped timed_out ''; do
  [ "$(mac_rc "$this" "$newer" macos-suite=cancelled "macos-smoke=$bad")" = 1 ] \
    || fail "a macOS result '$bad' beside a superseded one passed"
  [ "$(mac_rc "$this" "$this" macos-suite=success "macos-smoke=$bad")" = 1 ] \
    || fail "a macOS result '$bad' beside a green one passed"
done
echo "ok: a failed, skipped or empty macOS result fails, superseded or not"

for tip in '' not-a-sha 222222222222222222222222222222222222222 \
  22222222222222222222222222222222222222222 2222222222222222222222222222222222222Z22; do
  [ "$(mac_rc "$this" "$tip" macos-suite=cancelled macos-smoke=cancelled)" = 1 ] \
    || fail "an unreadable main tip '$tip' passed"
done
[ "$(mac_rc '' "$newer" macos-suite=cancelled macos-smoke=cancelled)" = 1 ] || fail "an unset commit passed"
rc=0
: >"$scratch/git.log"
GITHUB_SHA=$this MAIN_TIP=$newer GIT_RC=128 GIT_LOG="$scratch/git.log" PATH="$scratch/gitbin:$PATH" \
  sh "$mac" macos-suite=cancelled macos-smoke=cancelled >"$scratch/out" 2>&1 || rc=$?
[ "$rc" = 1 ] || fail "a failed read of main's tip exited $rc"
echo "ok: a main tip or commit that cannot be read as a full SHA fails closed"

[ "$(mac_rc "$this" "$newer")" = 2 ] || fail "no results was not a usage error"
[ "$(mac_rc "$this" "$newer" success)" = 2 ] || fail "a result with no job name was not a usage error"
echo "ok: ci-mac-results.sh refuses no results, or a result with no job name"

# A job's steps start from an empty workspace, so a step running one of these
# scripts must come after that job's checkout.
early=$(awk '
  /^  [A-Za-z0-9_-]+:$/ { job = $1; checked = 0 }
  /uses: actions\/checkout@/ { checked = 1 }
  /scripts\/ci-(check-gate|core|mac-results)\.sh/ && !checked { print job " line " NR }
' "$here/../.github/workflows/ci.yml")
[ -z "$early" ] || fail "a CI step runs a ci script before its job's checkout: $early"
grep -q 'scripts/ci-check-gate\.sh' "$here/../.github/workflows/ci.yml" \
  || fail "ci.yml no longer runs scripts/ci-check-gate.sh"
grep -q 'scripts/ci-mac-results\.sh' "$here/../.github/workflows/ci.yml" \
  || fail "ci.yml's macOS results step no longer runs scripts/ci-mac-results.sh"
echo "ok: every ci.yml step running these scripts follows its job's checkout"

echo "PASS: test-ci-scripts.sh"
