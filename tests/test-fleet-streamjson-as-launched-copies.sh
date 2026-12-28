#!/bin/bash
# Tests for the instructions `relaunch --as-launched` sends again
# (scripts/fleet-streamjson.sh), when a restart was cut off while it sent one.
#
#   d1 (REQ-H1.7): a copy recorded but not known to be sent is not sent again,
#       nor is its original, by any later restart; the operator is told of it
#       once, by its id and never with its text.
#   d2 (REQ-H1.7): a copy whose receipt cannot be written leaves the restart
#       half-way, and no later one is taken for certain.
#   d3 (REQ-H1.7): a copy whose own row was cut off is told of once as well; one
#       that names no original yet never went, and its original is sent again.
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-as-launched-fixture.sh
. "$here/lib/fleet-as-launched-fixture.sh"

# again <n>: a restart that reports <n> instructions sent again; the session
# reads the fixed message and stops there.
again() {
  sj SHIM_FREEZE_AT=1 SHIM_BUSY=1 -- relaunch "$w" --as-launched --grace 2 >"$tmp/out" 2>"$tmp/err" \
    || fail "d1: a relaunch failed: $(cat "$tmp/err")"
  grep -q "sent-again=$1\$" "$tmp/out" || fail "d1: want $1 sent again: $(cat "$tmp/out")"
}

launch SHIM_FREEZE_AT=1 SHIM_BUSY=1 || fail "setup: the launch failed: $(cat "$tmp/err")"
steer 'a zebra crossing' || fail "setup: $(cat "$tmp/err")"
again 1
copies=$wdir/kept/copies
[ "$(tail -n 1 "$copies" | cut -f2-)" = "$steer_id$tab$steer_id${tab}sent" ] || fail "d1: the copy is recorded as $(cat "$copies")"
# What a restart cut off between the two rows leaves.
sed '$d' "$copies" >"$tmp/copies" && cp "$tmp/copies" "$copies"
copy=$(tail -n 1 "$copies" | cut -f1)
short=$(printf '%s' "$copy" | cut -c1-8)
again 0
PLANWRIGHT_FLEET_STATE_DIR="$home" /bin/sh "$here/../scripts/fleet-attention.sh" queue >"$tmp/queue" 2>&1
grep -q "$short" "$tmp/queue" || fail "d1: the operator's queue does not name the copy: $(cat "$tmp/queue")"
! grep -q zebra "$tmp/queue" || fail "d1: the notice holds the instruction's text"
again 0
[ "$(cut -f4 "$copies" | grep -c '^told$')" = 1 ] || fail "d1: the operator was not told exactly once: $(cat "$copies")"
[ "$(grep -c zebra "$rec/stdin")" = 0 ] || fail "d1: a session read the instruction, which this case never lets it"
[ -f "$wdir/kept/$copy.frame" ] || fail "d1: the text the notice points at is gone"
echo "ok: d1 a copy nobody can tell about is never sent again, and told once (REQ-H1.7)"

sj -- stop "$w" --grace 2 >"$tmp/out" 2>&1 || fail "d2: setup: the stop failed"
launch SHIM_FREEZE_AT=1 SHIM_BUSY=1 || fail "d2: setup: the launch failed: $(cat "$tmp/err")"
steer 'a second zebra' || fail "d2: setup: $(cat "$tmp/err")"
chmod 400 "$wdir/steers"
if hermetic_access_denied w "$wdir/steers"; then
  rc=0
  sj SHIM_FREEZE_AT=1 SHIM_BUSY=1 -- relaunch "$w" --as-launched --grace 2 >"$tmp/out" 2>"$tmp/err" || rc=$?
  { [ "$rc" = 5 ] && [ "$(cut -d' ' -f1 "$wdir/restart")" = halfway ]; } || fail "d2: exit $rc, want 5 and half-way: $(cat "$tmp/err")"
  [ ! -e "$wdir/kept/since" ] || fail "d2: the instructions still count as all kept"
else
  echo 'skip: d2 receipts that cannot be written: the running user writes them anyway'
fi
chmod 600 "$wdir/steers"
echo "ok: d2 a copy without a receipt leaves nothing certain (REQ-H1.7)"

rm -f "$wdir/restart"
sj -- stop "$w" --grace 2 >"$tmp/out" 2>&1 || fail "d3: setup: the stop failed"
launch SHIM_FREEZE_AT=1 SHIM_BUSY=1 || fail "d3: setup: the launch failed: $(cat "$tmp/err")"
steer 'a third zebra' || fail "d3: setup: $(cat "$tmp/err")"
i=0
for state in '' "$tab" "${tab}rec"; do
  i=$((i + 1))
  short=0c0c0c0$i
  printf '%s-%s\t%s\t%s%s' "$short" "${steer_id#*-}" "$steer_id" "$steer_id" "$state" >"$copies"
  again 0
  [ "$(cut -f4 "$copies" | grep -c '^told$')" = 1 ] || fail "d3: a copy with the state '$state' was not told of: $(cat "$copies")"
  PLANWRIGHT_FLEET_STATE_DIR="$home" /bin/sh "$here/../scripts/fleet-attention.sh" queue >"$tmp/queue" 2>&1
  grep -q "$short" "$tmp/queue" || fail "d3: the operator's queue does not name the copy: $(cat "$tmp/queue")"
done
again 0
[ "$(cut -f4 "$copies" | grep -c '^told$')" = 1 ] || fail "d3: the operator was told again: $(cat "$copies")"
printf '%s\t%s\t' "0c0c0c00-${steer_id#*-}" "$steer_id" >"$copies"
again 1
! grep -q told "$copies" || fail "d3: a copy that never went was told of: $(cat "$copies")"
echo "ok: d3 a copy whose row was cut off is told of once (REQ-H1.7)"
