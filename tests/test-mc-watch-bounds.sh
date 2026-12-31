#!/bin/bash
# Tests for the bound scripts/mc-watch.sh puts on the wake relay and the
# failsafe tick, and for what scripts/mc-wake.sh leaves behind when it is cut
# short: no lock held, no event marked that was not sent, and a wake that was
# sent marked (mission-control REQ-E1.3, REQ-M1.2; D-6).
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-watch-bounds.sh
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

# An install of its own, whose scripts a case replaces.
inst="$tmp/install"
mkdir -p "$inst"
cp -R "$repo_root/scripts" "$repo_root/config" "$inst/"
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"
stage_shell_bodies "$inst"
inst_run() { # inst_run <script> [args...]: mc_run against the install
  ir_script=$1
  shift
  OUT=$(mc_env /bin/bash "$inst/scripts/$ir_script" "$@" 2>"$tmp/stderr")
  RC=$?
  ERR=$(cat "$tmp/stderr")
}
stub() { # stub <script>: the install's script, replaced by stdin
  rm -f "$inst/scripts/$1"
  cat >"$inst/scripts/$1"
}
unstub() { cp "$repo_root/scripts/$1" "$inst/scripts/$1"; }

# ---------------------------------------------------------------------------
# The runner: a relay and a tick that hang are cut short, said so, and the
# next pass still refreshes the snapshots.
# ---------------------------------------------------------------------------
sed -e 's/^WAKE_SECONDS=.*/WAKE_SECONDS=2/' -e 's/^WAKE_GRACE=.*/WAKE_GRACE=2/' -e 's/^SLOW_SECONDS=.*/SLOW_SECONDS=1/' \
  "$repo_root/scripts/mc-watch.sh" | stub mc-watch.sh
export HUNG="$tmp/hung"
stub mc-wake.sh <<'EOF'
#!/bin/bash
printf '%s\n' "$$" >>"$HUNG"
printf 'started\t%s\n' "$1"
exec sleep 600
EOF
setup '[beta-duty]' '' '{work-items: tracker:snapshot}'
printf '%s\n' "mission_control_runner_interval: 1s" >>"$tracked"
mc_env /bin/bash "$inst/scripts/mc-watch.sh" run --program alpha >"$tmp/run.out" 2>"$tmp/run.err" &
run_pid=$!
check "a runner whose relay and tick hang still makes its next passes" poll_until --what "the second pass's relay" -- \
  sh -c "[ \"\$(grep -c 'started${tab}relay' '$tmp/run.out')\" -ge 2 ]"
kill "$run_pid" 2>/dev/null
check "and stops when told to" poll_until --what "the runner's exit" -- pid_gone "$run_pid"
run_pid=""
OUT=$(cat "$tmp/run.out")
ERR=$(cat "$tmp/run.err")
expect_out "the log says the relay was cut short" "wake${tab}cut${tab}relay${tab}2"
expect_out "and the tick" "wake${tab}cut${tab}tick${tab}2"
expect_out "what a cut step had printed is kept" "wake${tab}started${tab}relay"
expect_out "a slow step's time is logged" "slow${tab}relay${tab}"
expect_err "a pass with a cut step is a failed one" "the pass failed"
if [ "$(grep -c "^snapshot${tab}" "$tmp/run.out")" -ge 2 ]; then
  ok "the snapshots are refreshed in the pass after a cut"
else
  fail "no snapshot step ran after a cut: $OUT"
fi
# shellcheck disable=SC2046 # one pid per word
check "nothing cut short is left running" poll_until --what "the hung steps' exit" -- pid_gone $(cat "$HUNG")
# shellcheck disable=SC2046 # one pid per word
kill $(cat "$HUNG") 2>/dev/null

sed 's/^SLOW_SECONDS=.*/SLOW_SECONDS=600/' "$repo_root/scripts/mc-watch.sh" | stub mc-watch.sh
stub mc-wake.sh <<'EOF'
#!/bin/bash
printf 'idle\tx\n'
EOF
setup '[beta-duty]'
inst_run mc-watch.sh pass --program alpha
expect_rc "a pass whose steps end in time" 0
expect_no_out "logs no time" "slow${tab}"
expect_no_out "and no cut" "${tab}cut${tab}"

sed 's/^SLOW_SECONDS=.*/SLOW_SECONDS=1/' "$repo_root/scripts/mc-watch.sh" | stub mc-watch.sh
stub mc-budget.sh <<'EOF'
#!/bin/bash
sleep 2
exit 1
EOF
inst_run mc-watch.sh pass --program alpha
expect_rc "a pass whose budget report is slow and fails" 1
expect_out "logs that step's time" "slow${tab}budget${tab}"
unstub mc-budget.sh
unstub mc-wake.sh
unstub mc-watch.sh

# ---------------------------------------------------------------------------
# The relay, cut short where it can hurt. The bound's own runner passes a
# TERM on exactly as it sends one at the bound, so each case signals it once
# the relay is where the case wants it.
# ---------------------------------------------------------------------------
lock="$fleet/mission-control/alpha/wake.lock"
export AT="$tmp/at" SENT="$tmp/sent"
backend=(stream-json)
wake_setup() { # wake_setup <kind> <target>...: a fresh program, one event, its targets
  ws_kind=$1
  shift
  setup '[beta-duty]'
  rm -f "$AT" "$SENT"
  : >"$SENT"
  mkdir -p "$fleet/mission-control/sessions"
  for ws_t in "$@"; do
    mc_run fleet-state.sh register "$ws_t" mission-control:alpha --backend "${backend[@]}"
    printf 'format\t1\nname\t%s\nprogram\talpha\nkind\tmission-control\n' "$ws_t" >"$fleet/mission-control/sessions/$ws_t"
    mc_run mc-wake.sh target add --program alpha "$ws_t"
  done
  mc_run mc-event.sh emit --program alpha "$ws_kind" pr-7
  event=$OUT
}
cut_relay() { # cut_relay <label> <grace> [tick]: a relay, or a tick, signalled once $AT appears
  (mc_env /bin/sh "$inst/scripts/bounded-run.sh" -k "$2" 600 /bin/bash "$inst/scripts/mc-wake.sh" "${3:-relay}" --program alpha >"$tmp/cut.out" 2>&1) &
  run_pid=$!
  # The subshell becomes the bound's runner, so its pid is the one to signal.
  check "$1: the relay gets there" poll_until --what "the relay's stub" -- test -e "$AT"
  kill "$run_pid" 2>/dev/null
  check "$1: the relay ends" poll_until --what "the cut relay's exit" -- pid_gone "$run_pid"
  run_pid=""
}
mark_of() { cat "$fleet/attention/mission-control/alpha/marks/$1/$event" 2>/dev/null || echo none; }
expect_mark() { # expect_mark <label> <target> <mark|none>
  em_got=$(mark_of "$2")
  if [ "$em_got" = "$3" ]; then ok "$1"; else fail "$1: the mark is '$em_got', want '$3'"; fi
}
expect_unlocked() {
  if [ -L "$lock" ] || [ -e "$lock" ]; then fail "$1: the wake lock was left held"; else ok "$1: the wake lock is free"; fi
}
ok_steer() {
  stub fleet-streamjson.sh <<'EOF'
#!/bin/sh
printf '%s\n' "$2" >>"$SENT"
printf 'steered %s 1\n' "$2"
EOF
}
expect_next_sends() { # expect_next_sends <label>: the next relay sends what was not delivered
  ok_steer
  : >"$SENT"
  inst_run mc-wake.sh relay --program alpha
  expect_out "$1: the next relay sends it" "submitted${tab}w1${tab}1"
  expect_mark "$1: and marks it then" w1 submitted
}

# The waits nest: a relay outwaits one hung wake for the lock, with the listing
# and the forge checks before it, inside the runner's bound, and that wake's
# grace ends inside the runner's. Nothing bounds the listing: its share is an
# allowance.
secs() { sed -n "s/^$2=\([0-9]*\)\$/\1/p" "$repo_root/scripts/$1"; }
listing=10
hold=$listing
for part in GONE_SECONDS FRESH_SECONDS STEER_SECONDS STEER_GRACE; do
  part_secs=$(secs mc-wake.sh "$part")
  [ -n "$part_secs" ] || fail "no $part is read from mc-wake.sh"
  hold=$((hold + ${part_secs:-0}))
done
wait=$(secs mc-wake.sh WAKE_LOCK_SECONDS)
if [ "${wait:-0}" -gt "$hold" ] && [ "${wait:-0}" -lt "$(secs mc-watch.sh WAKE_SECONDS)" ]; then
  ok "the wake lock is waited for longer than one hung wake holds it, within the runner's bound"
else
  fail "the wake lock wait is '$wait's, a hung wake holds it ${hold}s"
fi
if [ "$(secs mc-wake.sh STEER_GRACE)" -lt "$(secs mc-watch.sh WAKE_GRACE)" ]; then
  ok "a wake's grace is inside the runner's"
else
  fail "a wake's grace is not inside the runner's"
fi

# While another relay holds the lock: a link naming this shell, which lives.
# lock-lib.sh sleeps 0.02 between its tries, and nothing else here does, so
# that sleep says the relay is waiting.
mkdir -p "$tmp/sleep"
REAL_SLEEP=$(command -v sleep)
export REAL_SLEEP
cat >"$tmp/sleep/sleep" <<'EOF'
#!/bin/sh
[ "$1" != 0.02 ] || : >"$AT"
exec "$REAL_SLEEP" "$@"
EOF
chmod +x "$tmp/sleep/sleep"
holder="$$-$(date +%s)-1"
expect_held() { # expect_held <label>: the lock is still the holder's, and nothing went out
  if [ "$(readlink "$lock")" = "$holder" ]; then ok "$1: the holder keeps the lock"; else fail "$1: the holder lost the lock"; fi
  expect_mark "$1: nothing is marked" w1 none
  if [ -s "$SENT" ]; then fail "$1: a wake was sent"; else ok "$1: nothing is sent"; fi
}
ok_steer
wake_setup pr-ready w1
ln -s "$holder" "$lock"
real_path=$PATH
PATH="$tmp/sleep:$PATH"
# A grace past the wait for the exit: a relay that ignored the TERM would be
# killed inside a shorter one and leave nothing here to tell it by.
cut_relay "cut while waiting for the lock" 90
expect_held "cut while waiting for the lock"
rm -f "$AT"
cut_relay "a tick cut while waiting for the lock" 90 tick
PATH=$real_path
expect_held "a tick cut while waiting for the lock"
if [ -e "$fleet/mission-control/alpha/last-tick" ]; then
  fail "a tick cut while waiting for the lock: it was recorded as done"
else
  ok "a tick cut while waiting for the lock: it is still due"
fi

# Long enough that one turn of tries on a busy machine does not pass for it.
gave_up=$SECONDS
sed 's/^WAKE_LOCK_SECONDS=.*/WAKE_LOCK_SECONDS=10/' "$repo_root/scripts/mc-wake.sh" | stub mc-wake.sh
OUT=$(mc_env /bin/sh "$inst/scripts/bounded-run.sh" -k 1 60 /bin/bash "$inst/scripts/mc-wake.sh" relay --program alpha 2>"$tmp/stderr")
RC=$?
gave_up=$((SECONDS - gave_up))
ERR=$(cat "$tmp/stderr")
expect_rc "a relay gives up on a lock that stays held" 1
if [ "$gave_up" -ge 9 ]; then ok "once its wait is spent"; else fail "it gave up after ${gave_up}s of a 10s wait"; fi
expect_err "and says why" "cannot take the wake lock"
expect_held "a relay that gave up"
unstub mc-wake.sh
rm -f "$lock"
expect_next_sends "after the lock is freed"

# While the events are read, before anything is sent.
stub mc-session-names.sh <<'EOF'
#!/bin/sh
: >"$AT"
exec sleep 600
EOF
ok_steer
wake_setup pending-prompt-overdue w1
cut_relay "cut while selecting" 30
expect_unlocked "cut while selecting"
expect_mark "cut while selecting: nothing is marked" w1 none
if [ -s "$SENT" ]; then fail "cut while selecting: a wake was sent"; else ok "cut while selecting: nothing is sent"; fi
# The event's session is still there, so the event is not dropped as gone.
stub mc-session-names.sh <<'EOF'
#!/bin/sh
printf 'pr-7\n'
EOF
expect_next_sends "cut while selecting"
unstub mc-session-names.sh

# While the session relay runs, which then delivers nothing.
stub fleet-streamjson.sh <<'EOF'
#!/bin/sh
trap 'exit 143' TERM
: >"$AT"
while :; do sleep 0.1; done
EOF
wake_setup pr-ready w1
cut_relay "cut before the send" 30
expect_unlocked "cut before the send"
expect_mark "cut before the send: nothing is marked" w1 none
expect_next_sends "cut before the send"

# While the session relay runs, which had begun its message and finishes it,
# as fleet-streamjson.sh does: it says so and exits on the signal.
stub fleet-streamjson.sh <<'EOF'
#!/bin/sh
trap 'printf "%s\n" "$2" >>"$SENT"; printf "steered %s 1\n" "$2"; exit 143' TERM
: >"$AT"
while :; do sleep 0.1; done
EOF
wake_setup pr-ready w1 w2
cut_relay "cut during the send" 30
expect_unlocked "cut during the send"
expect_mark "cut during the send: a delivered wake is marked" w1 submitted
if grep -q "submitted${tab}w1${tab}1" "$tmp/cut.out"; then
  ok "cut during the send: and reported"
else
  fail "cut during the send: the delivered wake is not reported: $(cat "$tmp/cut.out")"
fi
if [ "$(cat "$SENT")" = w1 ]; then
  ok "cut during the send: no later target is started"
else
  fail "cut during the send: sent to '$(cat "$SENT")', want w1 alone"
fi
expect_mark "cut during the send: the later target's event stays pending" w2 none

# While a delivered wake is being marked.
ok_steer
stub mc-event.sh <<'EOF'
#!/bin/bash
if [ "$1" = mark ] && [ ! -e "$AT" ]; then
  : >"$AT"
  exec sleep 600
fi
exec /bin/bash "${0%/*}/mc-event-real.sh" "$@"
EOF
cp "$repo_root/scripts/mc-event.sh" "$inst/scripts/mc-event-real.sh"
wake_setup pr-ready w1
cut_relay "cut while marking" 30
expect_unlocked "cut while marking"
expect_mark "cut while marking: the delivered wake is marked" w1 submitted
unstub mc-event.sh

# A tmux wake, by the real relay against a tmux whose pane read hangs on one
# side of the paste or the other. The relay ends on the signal either way.
stub fleet-death-evidence.sh <<'EOF'
#!/bin/sh
printf 'alive\n'
EOF
mkdir -p "$tmp/bin"
cat >"$tmp/bin/tmux" <<'EOF'
#!/bin/sh
case $1 in
  capture-pane)
    pasted=before
    [ ! -s "$PANE" ] || pasted=after
    if [ "$(cat "$PANE.hang")" = "$pasted" ]; then
      : >"$AT"
      exec sleep 600
    fi
    cat "$PANE"
    ;;
  load-buffer) cat >"$PANE.buffer" ;;
  paste-buffer) cat "$PANE.buffer" >>"$PANE" ;;
esac
EOF
chmod +x "$tmp/bin/tmux"
real_path=$PATH
export PANE="$tmp/pane" PATH="$tmp/bin:$PATH"
backend=(tmux --death-handle "tmux-window mc 3")

: >"$PANE"
printf 'before\n' >"$PANE.hang"
wake_setup pr-ready w1
cut_relay "cut before a paste" 30
expect_unlocked "cut before a paste"
if [ -s "$PANE" ]; then fail "cut before a paste: something was pasted"; else ok "cut before a paste: nothing is pasted"; fi
expect_mark "cut before a paste: nothing is marked" w1 none
printf 'never\n' >"$PANE.hang"
inst_run mc-wake.sh relay --program alpha
expect_out "cut before a paste: the next relay sends it" "staged${tab}w1${tab}1"
expect_mark "cut before a paste: and marks it then" w1 staged

: >"$PANE"
printf 'after\n' >"$PANE.hang"
wake_setup pr-ready w1
cut_relay "cut after a paste" 30
expect_unlocked "cut after a paste"
expect_mark "cut after a paste: nothing is marked" w1 none
named=$(sed -n 's/.*\] read //p' "$PANE")
if [ -n "$named" ] && [ -f "$named" ]; then
  ok "cut after a paste: the file the pasted line names is kept"
else
  fail "cut after a paste: the pasted line names '$named', which is gone"
fi
backend=(stream-json)
PATH=$real_path
unstub fleet-death-evidence.sh

# A session relay that never ends and ignores the signal.
stub fleet-streamjson.sh <<'EOF'
#!/bin/sh
if [ "$2" = w1 ]; then
  trap '' TERM
  printf '%s\n' "$$" >>"$HUNG"
  : >"$AT"
  while :; do sleep 0.1; done
fi
printf 'steered %s 1\n' "$2"
EOF
: >"$HUNG"
sed -e 's/^STEER_SECONDS=.*/STEER_SECONDS=5/' -e 's/^STEER_GRACE=.*/STEER_GRACE=1/' \
  "$repo_root/scripts/mc-wake.sh" | stub mc-wake.sh
wake_setup pr-ready w1 w2
OUT=$(mc_env /bin/sh "$inst/scripts/bounded-run.sh" -k 1 45 /bin/bash "$inst/scripts/mc-wake.sh" relay --program alpha 2>"$tmp/stderr")
RC=$?
ERR=$(cat "$tmp/stderr")
expect_rc "a relay with one hung target ends" 0
expect_out "the hung one is refused at its own bound" "refused${tab}w1${tab}124"
expect_out "and the target after it is still sent its wake" "submitted${tab}w2${tab}1"
expect_mark "the hung target's event stays pending" w1 none

# The same, under a bound that sends no KILL after its TERM, as the one on a
# prompt's arrival does not.
sed 's/^STEER_GRACE=.*/STEER_GRACE=1/' "$repo_root/scripts/mc-wake.sh" | stub mc-wake.sh
wake_setup pr-ready w1
cut_relay "cut with no KILL to follow" 0
# That bound does not wait for the relay to end.
check "cut with no KILL to follow: the wake lock is freed" poll_until --what "the wake lock's release" -- test ! -L "$lock"
# shellcheck disable=SC2046 # one pid per word
check "no hung session relay is left running" poll_until --what "the hung relays' exit" -- pid_gone $(cat "$HUNG")
# shellcheck disable=SC2046 # one pid per word
kill -KILL $(cat "$HUNG") 2>/dev/null
unstub mc-wake.sh

# A session relay that ignores the signal is killed with the relay once the
# grace is spent: its lock names a dead owner, which the next relay clears.
stub fleet-streamjson.sh <<'EOF'
#!/bin/sh
trap '' TERM
: >"$AT"
while :; do sleep 0.1; done
EOF
wake_setup pr-ready w1
cut_relay "killed" 1
expect_mark "killed: nothing is marked" w1 none
expect_next_sends "killed"
expect_unlocked "killed, then relayed"

if [ "$failures" -ne 0 ]; then
  echo "test-mc-watch-bounds: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-watch-bounds: all passed"
