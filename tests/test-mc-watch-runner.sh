#!/bin/bash
# Tests for scripts/mc-watch.sh as a daemon: a pass signalled mid-way, an
# install path with a space, unresolvable and disarmed watchers, stop, a
# pass that refreshes snapshots and wakes sessions, and the runner itself
# (mission-control REQ-E1.1, REQ-E1.3, REQ-M1.1; D-4).
#
# tests/test-mc-watch.sh covers arming, re-arming, the rungs and the pause.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-watch-runner.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
# shellcheck source=tests/lib/poll-until.sh
. "$here/lib/poll-until.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

[ -f "$repo_root/scripts/mc-watch.sh" ] || {
  echo "FAIL: scripts/mc-watch.sh missing" >&2
  exit 1
}

tmp=$(mktemp -d) || exit 1
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
  echo "FAIL: mktemp -d produced no usable directory" >&2
  exit 1
fi
tmp=$(cd "$tmp" && pwd -P) || exit 1

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"

# shellcheck source=tests/lib/mc-watch-fixture.sh
. "$here/lib/mc-watch-fixture.sh"

# A TERM to a pass lets it finish and then frees the lock, whatever loops it
# armed.
setup '[alpha-duty]'
mc_env /bin/bash "$repo_root/scripts/mc-watch.sh" pass --program alpha >"$tmp/term-pass.out" 2>&1 &
pass_pid=$!
check "a pass arms a watcher" poll_until --what "an armed record" -- sh -c "ls '$wdir'/*.rec >/dev/null 2>&1"
kill "$pass_pid" 2>/dev/null
check "a pass signalled after arming still ends" poll_until --what "the pass's exit" -- pid_gone "$pass_pid"
check "and finishes its steps first" grep -q "^wake${tab}" "$tmp/term-pass.out"
mc_run mc-watch.sh pass --program alpha
expect_no_out "and leaves the runner lock free" "busy"

# The wait a signalled runner makes for its pass ends when the pass ends as the
# signal lands. The file size limit ends one that spins on its error instead.
cat >"$tmp/race.sh" <<EOF
prog=race script_dir="$repo_root/scripts"
. "\$script_dir/echo-safety.sh"
. "\$script_dir/mc-lib.sh"
on_term() {
  trap '' TERM
  mc_wait_children
  exit 143
}
trap on_term TERM
{ (:); kill -TERM \$\$; } &
wait "\$!"
wait "\$!"
EOF
spun=0
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do
  (ulimit -f 64 && ulimit -c 0 && exec /bin/bash "$tmp/race.sh") >"$tmp/race.out" 2>&1
  [ "$?" -eq 143 ] || spun=$((spun + 1))
done
if [ "$spun" -eq 0 ]; then
  ok "a runner's wait ends with a pass that ends as the signal lands"
else
  fail "the runner's wait went wrong in $spun of 25 tries: $(tail -n 1 "$tmp/race.out")"
fi

# A runner installed under a path with a space still recognizes its loops.
setup '[alpha-duty]'
mkdir -p "$tmp/with space"
# shellcheck source=tests/lib/core-shims.sh
. "$repo_root/tests/lib/core-shims.sh"
cp -R "$repo_root/scripts" "$tmp/with space/scripts"
stage_shell_bodies "$tmp/with space/scripts"
(mc_env /bin/bash "$tmp/with space/scripts/mc-watch.sh" pass --program alpha) >"$tmp/space.out" 2>&1
(mc_env /bin/bash "$tmp/with space/scripts/mc-watch.sh" pass --program alpha) >"$tmp/space.out" 2>&1
if grep -q "^running${tab}alpha-duty${tab}scripts/alpha-watch.sh" "$tmp/space.out"; then
  ok "a loop under an install path with a space is recognized"
else
  fail "a loop under a path with a space was not recognized: $(cat "$tmp/space.out")"
fi
(mc_env /bin/bash "$tmp/with space/scripts/mc-watch.sh" stop --program alpha) >/dev/null 2>&1

# ---------------------------------------------------------------------------
# A watcher that cannot resolve is reported, never armed or evented; a duty
# the program no longer enables is disarmed; stop stops them all.
# ---------------------------------------------------------------------------
setup '[alpha-duty]'
mc_run mc-watch.sh pass --program alpha
sweep_pid=$(rec_pid "$(slot_for alpha-sweep.sh)")
mv "$core/scripts/alpha-sweep.sh" "$tmp/alpha-sweep.sh"
mc_run mc-watch.sh pass --program alpha
expect_out "a live watcher whose script went is reported unresolvable" "unresolvable${tab}alpha-duty${tab}scripts/alpha-sweep.sh"
check "and its loop is stopped" poll_until --what "the orphaned watcher's exit" -- pid_gone "$sweep_pid"
mv "$tmp/alpha-sweep.sh" "$core/scripts/alpha-sweep.sh"

setup '[lost-duty]'
mc_run mc-watch.sh pass --program alpha
expect_rc "an unresolvable watcher fails the pass" 1
expect_out "it is reported" "unresolvable${tab}lost-duty${tab}scripts/nowhere.sh"
mc_run mc-watch.sh pass --program alpha
mc_run mc-event.sh list --program alpha
expect_no_out "and floods no watcher-stopped event" "watcher-stopped"

setup '[alpha-duty]'
mc_run mc-watch.sh pass --program alpha
sweep_pid=$(rec_pid "$(slot_for alpha-sweep.sh)")
sed 's/^program_alpha_duties: .*/program_alpha_duties: [beta-duty]/' "$tracked" >"$tmp/t" && cp "$tmp/t" "$tracked"
mc_run mc-watch.sh pass --program alpha
expect_out "a disabled duty's watchers are disarmed" "disarmed${tab}alpha-duty"
check "the disarmed watcher's process is stopped" poll_until --what "the disarmed watcher's exit" -- pid_gone "$sweep_pid"
if ls "$wdir"/*.rec >/dev/null 2>&1; then fail "a disarmed watcher kept its record"; else ok "no record is left"; fi

setup '[alpha-duty]'
mc_run mc-watch.sh pass --program alpha
pids=$(cut -f1 "$wdir"/*.rec)
mc_run mc-watch.sh stop --program alpha
expect_rc "stop" 0
expect_out "stop names what it disarmed" "disarmed${tab}alpha-duty"
# shellcheck disable=SC2086 # one pid per word
check "stop ends every watcher" poll_until --what "every stopped watcher's exit" -- pid_gone $pids

# A runner whose TMPDIR names a scratch directory that has since been removed
# (the launched session it started under retired) still runs its watchers.
setup '[alpha-duty]'
TMPDIR="$tmp/retired-scratch" mc_run mc-watch.sh pass --program alpha
check "a watcher runs although the runner's TMPDIR is gone" poll_until --what "the sweep watcher's run" -- \
  sh -c "[ -f '$WATCH_RUNS/alpha-sweep' ]"

# ---------------------------------------------------------------------------
# REQ-E1.3, REQ-M1.1: a pass refreshes the snapshots and runs the relay and
# the tick; a failed step fails the pass.
# ---------------------------------------------------------------------------
setup '[beta-duty]' '' '{work-items: tracker:snapshot}'
mc_run mc-wake.sh target add --program alpha ghost
mc_run mc-event.sh emit --program alpha pr-ready pr-1
mc_run mc-watch.sh pass --program alpha
expect_rc "a pass with a source and a wake target" 0
expect_out "REQ-M1.1: the pass refreshes the snapshot" "snapshot${tab}refreshed${tab}tracker"
expect_out "REQ-E1.3: the pass relays the wake" "wake${tab}unreachable${tab}ghost"
expect_out "REQ-E1.3: the pass runs the tick" "wake${tab}tick"
TRACKER_EXIT=1 mc_run mc-watch.sh pass --program alpha --now "$(($(date +%s) + 3600))"
expect_rc "a failed snapshot step fails the pass" 1
expect_out "and is reported" "snapshot${tab}failed${tab}tracker${tab}1"

# ---------------------------------------------------------------------------
# The runner: run --once, and one runner per program.
# ---------------------------------------------------------------------------
setup '[beta-duty]'
mc_run mc-watch.sh run --program alpha --once
expect_rc "run --once makes one pass and exits" 0
mc_env /bin/bash "$repo_root/scripts/mc-watch.sh" run --program alpha >/dev/null 2>&1 &
run_pid=$!
check "a runner holds the runner lock" poll_until --deadline 30 --what "the runner's lock" -- sh -c "[ -L '$fleet/mission-control/alpha/runner.lock' ] || [ -e '$fleet/mission-control/alpha/runner.lock' ]"
mc_run mc-watch.sh pass --program alpha
expect_eq "a second runner's pass stands aside" "busy"
mc_run mc-watch.sh stop --program alpha
expect_rc "stop beside a live runner refuses" 1
expect_eq "and says busy" "busy"
# The tick stamps last at the end of a pass, so the runner is now asleep.
check "the runner's first pass ends" poll_until --what "the first pass's tick" -- test -f "$fleet/mission-control/alpha/last-tick"
sleep 1
kill "$run_pid" 2>/dev/null
# The runner sleeps out a 1m interval: a TERM handled only after it would
# miss this deadline.
check "the runner exits on TERM at once" poll_until --deadline 10 --what "the runner's exit" -- pid_gone "$run_pid"
run_pid=""
mc_run mc-watch.sh pass --program alpha
expect_rc "the lock is free once the runner is gone" 0

setup '[lost-duty]'
mc_run mc-watch.sh run --program alpha --once
expect_rc "run --once exits with the pass's status" 1
printf '%s\n' "mission_control_runner_interval: 1s" >>"$tracked"
mc_env /bin/bash "$repo_root/scripts/mc-watch.sh" run --program alpha >/dev/null 2>"$tmp/run.err" &
run_pid=$!
check "a failed pass is retried at the next interval" poll_until --what "two failed passes" -- \
  sh -c "[ \"\$(grep -c 'the pass failed' '$tmp/run.err')\" -ge 2 ]"
kill "$run_pid" 2>/dev/null
check "the retrying runner exits on TERM once its pass ends" poll_until --deadline 60 --what "the runner's exit" -- pid_gone "$run_pid"
run_pid=""

# The runner's own signal handler, around a pass that ends just as the signal
# lands (tried often, since only some tries hit that moment) and around one
# signalled twice. A handler that never ends writes its error without end:
# head stops it at the first lines, the CPU limit if it spins in silence. One
# that blocks is left to the test runner's per-file deadline.
cat >"$tmp/stop-wait.sh" <<EOF
prog=stop-wait script_dir="$repo_root/scripts"
. "\$script_dir/echo-safety.sh"
. "\$script_dir/mc-lib.sh"
pw_lock_release_all() { [ ! -e "$tmp/stop-wait.finished" ] || : >"$tmp/stop-wait.released"; }
runner_sleeping=0
$(sed -n '/^runner_exit() {/,/^}/p' "$repo_root/scripts/mc-watch.sh")
trap 'runner_exit 143' TERM
case \$1 in
  race) { : >"$tmp/stop-wait.finished"; (:); kill -TERM \$\$; } & ;;
  twice) { kill -TERM \$\$; sleep 1; kill -TERM \$\$; sleep 1; : >"$tmp/stop-wait.finished"; } & ;;
esac
wait "\$!"
wait "\$!"
EOF
stop_wait() { # stop_wait <case>: sw_rc is 143 for an exit 143 that released the lock after the pass
  rm -f "$tmp/stop-wait.released" "$tmp/stop-wait.finished"
  (ulimit -t 5 && exec /bin/bash "$tmp/stop-wait.sh" "$1" 2>&1) | head -c 4096 >"$tmp/stop-wait.out"
  sw_rc=${PIPESTATUS[0]}
  [ -e "$tmp/stop-wait.released" ] || sw_rc="$sw_rc, its lock not released after its pass"
}
sw_tries=0
sw_rc=143
while [ "$sw_tries" -lt 60 ] && [ "$sw_rc" = 143 ]; do
  sw_tries=$((sw_tries + 1))
  stop_wait race
done
if [ "$sw_rc" = 143 ]; then
  ok "a runner told to stop as its pass ends stops"
else
  fail "try $sw_tries of a stop as the pass ends exited $sw_rc: $(head -n 1 "$tmp/stop-wait.out")"
fi
stop_wait twice
if [ "$sw_rc" = 143 ]; then
  ok "a second signal does not cut the wait for the pass short"
else
  fail "a runner signalled twice exited $sw_rc: $(head -n 1 "$tmp/stop-wait.out")"
fi

setup '[alpha-duty]'
mc_run mc-watch.sh pass --program alpha
pids=$(cut -f1 "$wdir"/*.rec)
printf '%s\n' "mission_control_programs: []" >"$tracked"
mc_run mc-watch.sh stop --program alpha
expect_rc "a program dropped from configuration can still be stopped" 0
mc_run mc-watch.sh stop --program nosuch
expect_rc "a program that never ran here has nothing to stop" 3
# shellcheck disable=SC2086 # one pid per word
check "its watchers end" poll_until --what "the dropped program's watchers' exit" -- pid_gone $pids

# ---------------------------------------------------------------------------
# core-rewrite REQ-F1.7: each loop is a recorded process naming the install it
# runs from.
# ---------------------------------------------------------------------------
setup '[alpha-duty]'
# A core that is no release keeps a store only where it is told to.
PLANWRIGHT_CORE_STORE="$tmp/core-store"
export PLANWRIGHT_CORE_STORE
mc_run mc-watch.sh pass --program alpha
sweep_slot=$(slot_for alpha-sweep.sh)
sweep_pid=$(rec_pid "$sweep_slot")
recorded() {
  (mc_env "$repo_root/libexec/planwright" doctor processes) >"$tmp/processes" 2>"$tmp/processes.err"
  grep -qxF "process${tab}alpha${tab}loop${tab}$sweep_slot${tab}$sweep_pid${tab}alive${tab}$real_root" "$tmp/processes"
}
real_root=$(cd "$repo_root" && pwd -P)
if poll_until --what "the loop's record" -- recorded; then
  ok "REQ-F1.7: the core records a loop with the install it runs from"
else
  fail "the core has no record of the loop: $(cat "$tmp/processes" "$tmp/processes.err")"
fi
# BusyBox ps takes no pid to look up; a group answers to its leader's pid.
if [ "${sweep_pid:-0}" -gt 1 ] && kill -0 -- "-$sweep_pid" 2>/dev/null; then
  ok "REQ-F1.7: a loop leads a process group of its own"
else
  fail "a loop shares the runner's process group"
fi

# Another install's processes are the core's to end, ahead of the lock. A
# stand-in core answers here: the real one ends nothing before its go-live.
setup '[alpha-duty]'
mkdir -p "$tmp/fresh/libexec"
cp -R "$repo_root/scripts" "$tmp/fresh/scripts"
stage_shell_bodies "$tmp/fresh/scripts"
cat >"$tmp/fresh/libexec/planwright" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$CORE_CALLS"
[ "$2" = move ] || exit 0
[ -z "${CORE_MOVED:-}" ] || printf '%s\n' "$CORE_MOVED"
exit "${CORE_MOVE_EXIT:-0}"
EOF
chmod +x "$tmp/fresh/libexec/planwright"
fresh_run() {
  : >"$tmp/core-calls"
  RC=0
  OUT=$(CORE_CALLS="$tmp/core-calls" mc_env /bin/bash "$tmp/fresh/scripts/mc-watch.sh" run --program alpha --once 2>"$tmp/stderr") || RC=$?
  ERR=$(cat "$tmp/stderr")
}
CORE_MOVE_EXIT=3 fresh_run
expect_rc "REQ-F1.7: a runner does not start beside another install's process that would not end" 1
if ls "$wdir"/*.rec >/dev/null 2>&1; then fail "it armed a watcher all the same"; else ok "and arms nothing"; fi

fresh_run
expect_rc "with nothing in its way it makes its pass" 0
if [ "$(grep -c "^sessions move --program alpha\$" "$tmp/core-calls")" -eq 1 ] \
  && [ "$(head -n 1 "$tmp/core-calls")" = "sessions move --program alpha" ] \
  && grep -q "^sessions record --program alpha --kind runner --name runner --pid [0-9]" "$tmp/core-calls"; then
  ok "REQ-F1.7: a runner has the other installs' processes ended, then records itself"
else
  fail "the runner's calls of the core were: $(cat "$tmp/core-calls")"
fi

sweep_slot=$(slot_for alpha-sweep.sh)
sweep_pid=$(rec_pid "$sweep_slot")
kill "$sweep_pid"
check "the moved loop ends" poll_until --what "the moved loop's exit" -- pid_gone "$sweep_pid"
CORE_MOVED="ended${tab}loop${tab}$sweep_slot${tab}$sweep_pid" fresh_run
expect_out "a loop the core ended is armed anew" "armed${tab}alpha-duty${tab}scripts/alpha-sweep.sh"
expect_no_out "and is no stop to report" "stopped${tab}"

if [ "$failures" -ne 0 ]; then
  echo "test-mc-watch-runner: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-watch-runner: all passed"
