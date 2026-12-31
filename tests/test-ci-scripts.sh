#!/bin/sh
# test-ci-scripts.sh — the CI step scripts: scripts/ci-check-gate.sh passes
# only when every job result it reads is `success`, scripts/ci-core.sh runs
# only the two core Go gates, and scripts/ci-mac-results.sh passes a main
# run only when its macOS jobs succeeded or a newer push to main took them
# over, and tells ci.yml's macOS jobs whether one has. scripts/ci-runner-speed.sh
# logs a shard's runner and never fails it. POSIX sh; the `test` mise task also
# runs it under /bin/bash.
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

# ci-runner-speed.sh only logs, so whatever the runner lacks it exits 0. A stub
# date gives the times the runner's own may not: DATE_1 before the work, DATE_2
# after it. /bin/true is the fixed work, and macOS keeps it elsewhere.
speed="$here/../scripts/ci-runner-speed.sh"
mkdir "$scratch/clock"
# shellcheck disable=SC2016 # the stub expands its variables when it runs
printf '#!/bin/sh\nif [ -e "%s/ticked" ]; then printf "%%s\\n" "$DATE_2"; else : >"%s/ticked"; printf "%%s\\n" "$DATE_1"; fi\nexit "${DATE_RC:-0}"\n' \
  "$scratch" "$scratch" >"$scratch/clock/date"
chmod +x "$scratch/clock/date"
# speed_is <what> <cpuinfo> <first line> <second line>
speed_is() {
  rm -f "$scratch/ticked"
  rc=0
  PATH="$scratch/clock:$PATH" sh "$speed" "$2" >"$scratch/out" 2>&1 || rc=$?
  [ "$rc" = 0 ] || fail "ci-runner-speed.sh exited $rc: $1"
  printf '%s\n' "$3" "$4" >"$scratch/want"
  cmp -s "$scratch/want" "$scratch/out" || fail "ci-runner-speed.sh, $1, printed: $(cat "$scratch/out")"
  printf 'ok: ci-runner-speed.sh, %s\n' "$1"
}
printf 'processor : 0\nmodel name : Fixture CPU\nprocessor : 1\nmodel name : Fixture CPU\n' >"$scratch/cpuinfo"
printf 'processor : 0\n' >"$scratch/cpuinfo.none"
untimed='fixed work: not timed'
timed='fixed work: 500 process starts in 1234 ms'
[ -x /bin/true ] || timed=$untimed
export DATE_1=1700000000000000000 DATE_2=1700000001234567890
speed_is "names the processor once and times the work" "$scratch/cpuinfo" 'model name : Fixture CPU' "$timed"
speed_is "a machine that names no model" "$scratch/cpuinfo.none" 'model name unknown' "$timed"
speed_is "a machine without the file" "$scratch/no-such-file" 'model name unknown' "$timed"
DATE_2=1699999999000000000
speed_is "a clock that steps back" "$scratch/cpuinfo" 'model name : Fixture CPU' "$untimed"
DATE_2=''
speed_is "a clock that fails after the work" "$scratch/cpuinfo" 'model name : Fixture CPU' "$untimed"
DATE_1=1700000000 DATE_2=1700000001
speed_is "a clock without nanoseconds" "$scratch/cpuinfo" 'model name : Fixture CPU' "$untimed"
DATE_1=1700000000N DATE_2=1700000001N
speed_is "a clock that prints a letter" "$scratch/cpuinfo" 'model name : Fixture CPU' "$untimed"
DATE_1='' DATE_2='' DATE_RC=1
export DATE_RC
speed_is "a clock that fails" "$scratch/cpuinfo" 'model name : Fixture CPU' "$untimed"
unset DATE_1 DATE_2 DATE_RC
sh "$speed" >"$scratch/out" 2>&1 || fail "ci-runner-speed.sh failed on this machine"
[ "$(wc -l <"$scratch/out" | tr -d ' ')" = 2 ] || fail "ci-runner-speed.sh printed on this machine: $(cat "$scratch/out")"
echo "ok: ci-runner-speed.sh runs on this machine as it is"

# ci-mac-results.sh: the check job's macOS verdict on a push to main. Every
# job's success passes; a job a newer push to main cancelled passes too, told
# from a timeout by main's tip (a stub git answers ls-remote with MAIN_TIP and
# log with SUBJECT), unless the run is a re-run (ATTEMPT) or on a release
# commit, which no newer push can cancel.
mac="$here/../scripts/ci-mac-results.sh"
this=1111111111111111111111111111111111111111
newer=2222222222222222222222222222222222222222
mkdir "$scratch/gitbin"
# shellcheck disable=SC2016 # the stub expands its variables when it runs
printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$*" >>"$GIT_LOG"' \
  'if [ "$1" = log ]; then' \
  '  [ "${LOG_RC:-0}" = 0 ] || exit "$LOG_RC"' \
  '  printf "%s\n" "$SUBJECT"' \
  '  exit 0' \
  'fi' \
  '[ "${GIT_RC:-0}" = 0 ] || exit "$GIT_RC"' \
  '[ -z "${MAIN_TIP:-}" ] || printf "%s\trefs/heads/main\n" "$MAIN_TIP"' >"$scratch/gitbin/git"
chmod +x "$scratch/gitbin/git"
# mac_rc <commit> <main-tip> <arg>...: the script's exit status, its output in
# $scratch/out and each git call in $scratch/git.log. ATTEMPT (default 1),
# SUBJECT (default a non-release subject) and LOG_RC set before it, inside the
# command substitution, shape the run.
mac_rc() {
  rc=0
  : >"$scratch/git.log"
  c=$1 t=$2
  shift 2
  GITHUB_SHA=$c GITHUB_RUN_ATTEMPT=${ATTEMPT-1} MAIN_TIP=$t GIT_LOG="$scratch/git.log" \
    SUBJECT=${SUBJECT-feat: a change} LOG_RC=${LOG_RC:-0} \
    PATH="$scratch/gitbin:$PATH" sh "$mac" "$@" >"$scratch/out" 2>&1 || rc=$?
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

for bad in failure timed_out ''; do
  [ "$(mac_rc "$this" "$newer" macos-suite=cancelled "macos-smoke=$bad")" = 1 ] \
    || fail "a macOS result '$bad' beside a superseded one passed"
  [ "$(mac_rc "$this" "$this" macos-suite=success "macos-smoke=$bad")" = 1 ] \
    || fail "a macOS result '$bad' beside a green one passed"
done
echo "ok: a failed or empty macOS result fails, superseded or not"

# ci.yml skips a macOS job whose turn has passed, so a skip reads as a cancel
# does: it passes only where a newer push carries the work.
[ "$(mac_rc "$this" "$newer" macos-suite=skipped macos-smoke=skipped)" = 0 ] \
  || fail "macOS jobs skipped on a superseded commit did not pass: $(cat "$scratch/out")"
[ "$(mac_rc "$this" "$newer" macos-suite=cancelled macos-smoke=skipped)" = 0 ] \
  || fail "a cancelled and a skipped macOS job on a superseded commit did not pass"
[ "$(mac_rc "$this" "$this" macos-suite=success macos-smoke=skipped)" = 1 ] \
  || fail "a skipped macOS job on main's newest commit passed"
[ "$(ATTEMPT=2 mac_rc "$this" "$newer" macos-suite=skipped macos-smoke=success)" = 1 ] \
  || fail "a skipped macOS job in a re-run passed"
[ "$(SUBJECT='chore: release 0.95.0 (#1300)' mac_rc "$this" "$newer" macos-suite=skipped macos-smoke=success)" = 1 ] \
  || fail "a skipped macOS job on a release commit passed"
[ "$(mac_rc "$this" '' macos-suite=success macos-smoke=skipped)" = 1 ] \
  || fail "a skipped macOS job passed with main's tip unreadable"
echo "ok: a skipped macOS job passes only on a commit a newer push superseded"

for tip in '' not-a-sha 222222222222222222222222222222222222222 \
  22222222222222222222222222222222222222222 2222222222222222222222222222222222222Z22; do
  [ "$(mac_rc "$this" "$tip" macos-suite=cancelled macos-smoke=cancelled)" = 1 ] \
    || fail "an unreadable main tip '$tip' passed"
done
[ "$(mac_rc '' "$newer" macos-suite=cancelled macos-smoke=cancelled)" = 1 ] || fail "an unset commit passed"
rc=0
: >"$scratch/git.log"
GITHUB_SHA=$this GITHUB_RUN_ATTEMPT=1 MAIN_TIP=$newer GIT_RC=128 GIT_LOG="$scratch/git.log" \
  SUBJECT='feat: a change' PATH="$scratch/gitbin:$PATH" sh "$mac" macos-suite=cancelled macos-smoke=cancelled >"$scratch/out" 2>&1 || rc=$?
[ "$rc" = 1 ] || fail "a failed read of main's tip exited $rc"
echo "ok: a main tip or commit that cannot be read as a full SHA fails closed"

for attempt in 2 3 ''; do
  [ "$(ATTEMPT=$attempt mac_rc "$this" "$newer" macos-suite=cancelled macos-smoke=success)" = 1 ] \
    || fail "a cancelled macOS job in run attempt '$attempt' passed with main moved on"
done
grep -q "re-run" "$scratch/out" || fail "a cancel in a re-run did not say so: $(cat "$scratch/out")"
[ "$(ATTEMPT=2 mac_rc "$this" "$this" macos-suite=success macos-smoke=success)" = 0 ] \
  || fail "a green re-run did not pass"
echo "ok: a cancelled macOS job in a re-run fails, main moved on or not"

[ "$(SUBJECT='chore: release 0.95.0 (#1300)' mac_rc "$this" "$newer" macos-suite=cancelled macos-smoke=success)" = 1 ] \
  || fail "a cancelled macOS job on a release commit passed with main moved on"
grep -q "release commit" "$scratch/out" || fail "a cancel on a release commit did not say so: $(cat "$scratch/out")"
grep -q "log -1 --format=%s $this" "$scratch/git.log" \
  || fail "the verdict did not read this run's commit subject: $(cat "$scratch/git.log")"
[ "$(SUBJECT='fix: chore: release wording' mac_rc "$this" "$newer" macos-suite=cancelled macos-smoke=cancelled)" = 0 ] \
  || fail "a subject naming a release past its start was read as a release commit"
echo "ok: a cancelled macOS job on a release commit fails; only the subject's start marks one"

[ "$(SUBJECT='' mac_rc "$this" "$newer" macos-suite=cancelled macos-smoke=cancelled)" = 1 ] \
  || fail "an empty commit subject passed"
[ "$(LOG_RC=128 mac_rc "$this" "$newer" macos-suite=cancelled macos-smoke=cancelled)" = 1 ] \
  || fail "an unreadable commit subject passed"
echo "ok: a commit subject that cannot be read fails closed"

# --turn: what ci.yml's macOS jobs read before they join the group a newer push
# cancels. Only main's newest commit may join it, and only a superseded one is
# skipped; whatever cannot be told runs, out of the group.
# turn_is <turn> <commit> <main-tip>, shaped by the variables mac_rc takes.
turn_is() {
  want=$1
  [ "$(mac_rc "$2" "$3" --turn)" = 0 ] || fail "--turn did not exit 0: $(cat "$scratch/out")"
  grep -qx "mac_turn=$want" "$scratch/out" || fail "--turn is not '$want': $(cat "$scratch/out")"
}
turn_is newest "$this" "$this"
turn_is superseded "$this" "$newer"
echo "ok: --turn tells main's newest commit from a superseded one"
for tip in "$newer" "$this"; do
  (ATTEMPT=2 && turn_is kept "$this" "$tip")
  (SUBJECT='chore: release 0.95.0 (#1300)' && turn_is kept "$this" "$tip")
done
echo "ok: --turn keeps a re-run and a release commit, main moved on or not"
for tip in '' not-a-sha 222222222222222222222222222222222222222; do
  turn_is unknown "$this" "$tip"
done
turn_is unknown '' "$newer"
(SUBJECT='' && turn_is unknown "$this" "$newer")
(LOG_RC=128 && turn_is unknown "$this" "$newer")
echo "ok: --turn reads unknown, never superseded, when a commit or tip cannot be read"
[ "$(GITHUB_SHA=$this GITHUB_RUN_ATTEMPT=1 MAIN_TIP=$newer GIT_LOG="$scratch/git.log" SUBJECT='feat: a change' \
  PATH="$scratch/gitbin:$PATH" sh "$mac" --turn 2>"$scratch/err")" = mac_turn=superseded ] \
  || fail "--turn printed more than its output line on stdout"
grep -q "$newer" "$scratch/err" || fail "--turn did not give its reason on stderr: $(cat "$scratch/err")"
[ "$(mac_rc "$this" "$newer" --turn macos-suite=success)" = 2 ] || fail "--turn with a result was not a usage error"
echo "ok: --turn prints one output line, its reason on stderr, and takes no result"

[ "$(mac_rc "$this" "$newer")" = 2 ] || fail "no results was not a usage error"
[ "$(mac_rc "$this" "$newer" success)" = 2 ] || fail "a result with no job name was not a usage error"
echo "ok: ci-mac-results.sh refuses no results, or a result with no job name"
sh "$mac" --superseded >"$scratch/out" 2>&1 || fail "--superseded did not pass: $(cat "$scratch/out")"
grep -q "does not decide main's state" "$scratch/out" || fail "--superseded does not say what it means"
rc=0
sh "$mac" --superseded extra >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "--superseded with an argument is exit $rc, not 2"
echo "ok: --superseded says the run decides nothing, and takes no argument"

# A job's steps start from an empty workspace, so a step running one of these
# scripts must come after that job's checkout.
early=$(awk '
  /^ *#/ { next }
  /^  [A-Za-z0-9_-]+:$/ { job = $1; checked = 0 }
  /uses: actions\/checkout@/ { checked = 1 }
  /scripts\/ci-(check-gate|core|mac-plan|mac-results|runner-speed)\.sh/ && !checked { print job " line " NR }
' "$here/../.github/workflows/ci.yml")
[ -z "$early" ] || fail "a CI step runs a ci script before its job's checkout: $early"
grep -q 'scripts/ci-check-gate\.sh' "$here/../.github/workflows/ci.yml" \
  || fail "ci.yml no longer runs scripts/ci-check-gate.sh"
grep -q 'scripts/ci-mac-results\.sh "macos-suite=' "$here/../.github/workflows/ci.yml" \
  || fail "ci.yml's macOS results step no longer runs scripts/ci-mac-results.sh"
echo "ok: every ci.yml step running these scripts follows its job's checkout"

# A superseded main run passes without its macOS jobs; only this step, by this
# name, keeps scripts/main-ci-state.sh from reading that success as green.
marked=$(awk '
  /^  [A-Za-z0-9_-]+:$/ { job = $1 }
  /^      - / { step = $0 }
  job == "check:" && step == "      - name: superseded" && NF { $1 = $1; printf "%s ", $0 }
' "$here/../.github/workflows/ci.yml")
[ "$marked" = "- name: superseded if: >- \${{ github.event_name == 'push' && (contains(needs.*.result, 'skipped') || contains(needs.*.result, 'cancelled')) }} run: /bin/sh scripts/ci-mac-results.sh --superseded " ] \
  || fail "ci.yml's check job does not mark a superseded main run: '$marked'"
echo "ok: ci.yml's check job marks a main run whose macOS jobs were skipped or cancelled"

echo "PASS: test-ci-scripts.sh"
