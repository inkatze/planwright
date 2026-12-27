#!/bin/bash
# Tests for a `relaunch --as-launched` (scripts/fleet-streamjson.sh) that does
# not get to its end.
#
#   f1 (REQ-H1.7, REQ-H1.8): a stop that ended nothing leaves the session and
#       its receipts as they were, and so does a refusal right before it.
#   f2 (REQ-H1.8): a restart cut off while it waits is said to stand half-way,
#       and nobody else reaches the session.
#   f3 (REQ-H1.7, REQ-H1.8): a session that never reads the fixed message is
#       sent no instruction; the report names them, no unread report follows
#       for them, and the way out it names works.
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-as-launched-fixture.sh
. "$here/lib/fleet-as-launched-fixture.sh"
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"

launch SHIM_FREEZE_AT=1 SHIM_BUSY=1 || fail "setup: the launch failed: $(cat "$tmp/err")"
steer 'a zebra crossing' || fail "setup: $(cat "$tmp/err")"
short=$(printf '%s' "$steer_id" | cut -c1-8)
pid=$(pid_of worker.pid)

# The same planwright but for a stop that cannot end a process.
real=$SJ
root=$(cd "$here/.." && pwd -P)
mkdir -p "$tmp/tree" && cp -R "$root/scripts" "$root/config" "$root/hooks" "$root/libexec" "$root/core" "$root/.claude-plugin" "$tmp/tree/"
stage_shell_bodies "$tmp/tree/scripts"
printf '\nrelease_processes() { return 1; }\n' >>"$tmp/tree/scripts/fleet-stop-lib.sh"
SJ=$tmp/tree/scripts/fleet-streamjson.sh
rc=0
sj CLAUDE_PLUGIN_ROOT="$root" -- relaunch "$w" --as-launched --grace 1 >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 6 ] || fail "f1: exit $rc, want the stop's 6: $(cat "$tmp/err")"
grep -q 'left running: the stop ended nothing' "$tmp/err" || fail "f1: it says $(cat "$tmp/err")"
alive "$pid" || fail "f1: the session ended"
[ ! -e "$wdir/restart" ] && [ ! -e "$wdir/steers-settled" ] || fail "f1: the restart is still open or its receipts settled"
# What an earlier restart answered for outlives one that is refused before it
# settled anything.
printf 'answered-for\n' >"$wdir/steers-settled"
printf '\nrestart_unread() { return 1; }\n' >>"$tmp/tree/scripts/fleet-relaunch-lib.sh"
rc=0
sj CLAUDE_PLUGIN_ROOT="$root" -- relaunch "$w" --as-launched --grace 1 >"$tmp/out" 2>"$tmp/err" || rc=$?
SJ=$real
[ "$rc" = 2 ] || fail "f1: exit $rc, want 2: $(cat "$tmp/err")"
{ alive "$pid" && [ ! -e "$wdir/restart" ]; } || fail "f1: the refused restart ended the session or is still open"
[ "$(cat "$wdir/steers-settled" 2>/dev/null)" = answered-for ] || fail "f1: a refused restart forgot what an earlier one answered for"
rm "$wdir/steers-settled"
echo "ok: f1 a stop that ended nothing leaves everything as it was (REQ-H1.7, REQ-H1.8)"

size=$(wc -c <"$conv" | tr -d ' ')
# Longer than the case runs: only the signal ends this wait.
sj SHIM_DEAF=1 PLANWRIGHT_RESTART_READ_SECONDS=200 -- relaunch "$w" --as-launched --grace 2 >"$tmp/out" 2>"$tmp/err" &
bg=$!
poll_until --what 'the wait for the fixed message' -- test -e "$wdir/restart.d/message-sent"
rc=0
sj -- steer "$w" --message-file "$tmp/steer" >"$tmp/out2" 2>"$tmp/err2" || rc=$?
{ [ "$rc" = 3 ] && grep -q 'under way' "$tmp/err2"; } || fail "f2: a steer during the restart exits $rc: $(cat "$tmp/err2")"
kill "$(readlink "$wdir/relaunch.lock" | cut -d- -f1)"
wait "$bg" && fail "f2: a restart that was cut off reports success"
[ "$(cut -d' ' -f1 "$wdir/restart")" = halfway ] || fail "f2: the restart stands at $(cat "$wdir/restart")"
grep -q 'cut off' "$tmp/err" || fail "f2: it says $(cat "$tmp/err")"
echo "ok: f2 a restart cut off stands half-way and is said to (REQ-H1.8)"

rm "$wdir/restart"
rc=0
sj SHIM_DEAF=1 PLANWRIGHT_RESTART_READ_SECONDS=1 -- relaunch "$w" --as-launched --grace 2 >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 5 ] || fail "f3: exit $rc, want 5: $(cat "$tmp/err")"
{ grep -q 'did not read' "$tmp/err" && grep -q "$short" "$tmp/err"; } || fail "f3: the report says $(cat "$tmp/err")"
! grep -q zebra "$tmp/err" "$wdir/restart.d/report" || fail "f3: the report holds the instruction's text"
[ "$(wc -c <"$conv" | tr -d ' ')" = "$size" ] && [ ! -s "$wdir/kept/copies" ] || fail "f3: an instruction was sent"
no_unread_report f3
rc=0
sj -- recover "$w" --cwd "$wt" >"$tmp/out" 2>"$tmp/err" || rc=$?
{ [ "$rc" = 3 ] && grep -q "removing $wdir/restart" "$tmp/err"; } || fail "f3: a recover exits $rc: $(cat "$tmp/err")"
rm "$wdir/restart"
sj -- relaunch "$w" --grace 2 >"$tmp/out" 2>"$tmp/err" || fail "f3: the way out does not work: $(cat "$tmp/err")"
echo "ok: f3 a session that never reads the message is sent nothing else (REQ-H1.7, REQ-H1.8)"
