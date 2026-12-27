#!/bin/bash
# Tests for `relaunch --as-launched` (scripts/fleet-streamjson.sh): a session
# that stopped reading comes back as it was launched, with everything it had
# not read.
#
#   a1 (REQ-H1.7, REQ-H1.8): the same session id, profile, permission policy,
#       opt-ins, model, effort, further arguments and owner, whoever runs it;
#       the worktree is as it was; the fixed message comes first, then each
#       unread instruction once, whole and in order, one with a receipt the
#       conversation file lacks included, one it shows as read without a
#       receipt not; no unread report follows for any.
#   a2 (REQ-H1.7): one read right before the end is not sent again; a second
#       restart sends a copy still unread once more and nothing else.
#   a3 (REQ-H1.8): the fixed message is no new unit of work by
#       scripts/retask-guard.sh.
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-as-launched-fixture.sh
. "$here/lib/fleet-as-launched-fixture.sh"

owner() { PLANWRIGHT_FLEET_STATE_DIR="$home" /bin/sh "$here/../scripts/fleet-state.sh" registry | awk -F '\t' -v w="$w" '$2 == w { o = $4 } END { print o }'; }
# said <n>: the texts the conversation file holds past its first <n> bytes, one
# per line, a newline inside one shown as a slash.
said() { tail -c "+$(($1 + 1))" "$conv" | jq -r '.message.content[0].text | gsub("\n"; "/")'; }
frozen_again() { [ "$(said "$size" | wc -l)" -ge 4 ]; }
parts() { grep -v '^field.planwright' "$wdir/launch-record"; }
tree() { git -C "$wt" status --porcelain && git -C "$wt" rev-parse HEAD && git -C "$wt" diff && git -C "$wt" diff --cached && cat "$wt/untracked"; }
relay="[planwright tower relay -> $w]/"

printf 'staged\n' >"$wt/staged" && git -C "$wt" add staged
printf 'changed\n' >>"$wt/tracked"
printf 'mine\n' >"$wt/untracked"
launch SHIM_HOW='2:file 3:ack' SHIM_FREEZE_AT=3 SHIM_BUSY=1 -- --mise-task-edit -- --model opus --effort high --add-dir '/a b' \
  || fail "setup: the launch failed: $(cat "$tmp/err")"
steer 'read without a receipt' || fail "setup: $(cat "$tmp/err")"
steer 'receipt only' || fail "setup: $(cat "$tmp/err")"
receipt=$steer_id
poll_until --what 'the frozen session' -- test -e "$rec/frozen"
steer 'two
lines' || fail "setup: $(cat "$tmp/err")"
steer '/planwright:polish now' --retask 'made up for this test' || fail "setup: $(cat "$tmp/err")"
grep -q "$receipt" "$wdir/steer-acks" || fail "setup: the receipt is not there"
argv=$(tail -n 1 "$rec/argv")
case $argv in *"--settings $wdir/worker-settings.json"*) ;; *) fail "setup: the opt-in's own profile is not in use: $argv" ;; esac
opt_in=$(cat "$wdir"/planwright-opt-in.*) || fail "setup: the opt-in is not recorded"
cp "$wdir/worker-settings.json" "$tmp/profile" || fail "setup: the opt-in has no profile"
tree >"$tmp/tree" && parts >"$tmp/parts"
policy=$(cat "$home"/session-records/*.record)
first_owner=$(owner)
old=$(pid_of worker.pid)
size=$(wc -c <"$conv" | tr -d ' ')

out=$(cd "$tmp" && sj PLANWRIGHT_TOWER_ID=somebody-else SHIM_FREEZE_AT=4 SHIM_LAST_READ=1 SHIM_BUSY=1 -- relaunch "$w" --as-launched --grace 2 2>"$tmp/err") \
  || fail "a1: the relaunch failed: $(cat "$tmp/err")"
printf '%s\n' "$out" | grep -qx "relaunched $w session $sid as-launched sent-again=3" || fail "a1: it printed $out"
alive "$old" && fail "a1: the first process still runs"
[ "$(tail -n 1 "$rec/argv")" = "$argv --resume $sid" ] || fail "a1: resumed with $(tail -n 1 "$rec/argv"), launched with $argv"
parts | cmp -s - "$tmp/parts" || fail "a1: the launch record differs: $(parts | diff - "$tmp/parts" | cut -c1-80)"
[ "$(cat "$home"/session-records/*.record)" = "$policy" ] || fail "a1: the session record changed"
{ [ "$(cat "$wdir"/planwright-opt-in.*)" = "$opt_in" ] && cmp -s "$tmp/profile" "$wdir/worker-settings.json"; } \
  || fail "a1: the opt-in or its profile changed"
[ "$(owner)" = "$first_owner" ] && [ -n "$first_owner" ] || fail "a1: the owner is $(owner), was $first_owner"
[ "$(tail -n 1 "$rec/env")" = 'token=<unset>' ] || fail "a1: the session was given the restart's token"
tree | cmp -s - "$tmp/tree" || fail "a1: the worktree changed"
[ ! -e "$wdir/restart" ] || fail "a1: the restart is still open"
echo "ok: a1 the session comes back as it was launched, under its owner (REQ-H1.8)"

poll_until --what 'the resumed session frozen on its fourth message' -- frozen_again
said "$size" >"$tmp/said"
[ "$(wc -l <"$tmp/said" | tr -d ' ')" = 4 ] || fail "a1: the session was sent: $(cat "$tmp/said")"
sed -n 1p "$tmp/said" | grep -q "^\[planwright restart -> $w\]/This session was restarted\." || fail "a1: the first message is $(sed -n 1p "$tmp/said")"
printf '%s\n' "${relay}receipt only" "${relay}two/lines" "${relay}/planwright:polish now" >"$tmp/want"
sed 1d "$tmp/said" | cmp -s - "$tmp/want" || fail "a1: the instructions came as $(sed 1d "$tmp/said")"
no_unread_report a1
[ "$(grep -c "made up for this test" "$home"/*/retask* "$home"/retask* 2>/dev/null | awk -F: '{ n += $NF } END { print n + 0 }')" -ge 2 ] \
  || fail "a1: the override was not logged again"
echo "ok: a1 the fixed message, then each unread instruction once, whole and in order (REQ-H1.7, REQ-H1.8)"

# a2: frozen again; one of two is read as the session ends.
steer 'read at the very end' || fail "a2: $(cat "$tmp/err")"
steer 'never read' || fail "a2: $(cat "$tmp/err")"
size=$(wc -c <"$conv" | tr -d ' ')
sj SHIM_FREEZE_AT=2 SHIM_BUSY=1 -- relaunch "$w" --as-launched --grace 5 >"$tmp/out" 2>"$tmp/err" || fail "a2: the relaunch failed: $(cat "$tmp/err")"
poll_until --what 'the copy' -- conv_holds 'never read'
conv_holds 'read at the very end' || fail "a2: setup: the session read nothing as it ended"
said "$size" | grep -v 'read at the very end' | sed 's/^\[planwright restart.*/restarted/' >"$tmp/said"
printf '%s\n' restarted "${relay}never read" >"$tmp/want"
cmp -s "$tmp/said" "$tmp/want" || fail "a2: after the second restart it was sent $(cat "$tmp/said")"
[ "$(grep -c 'read at the very end' "$conv")" = 1 ] || fail "a2: the instruction read at the end was sent again"
echo "ok: a2 a second restart sends only what is still unread (REQ-H1.7)"

jq -r '.message.content[0].text' "$wdir/restart.d/message.frame" >"$tmp/message"
PLANWRIGHT_FLEET_STATE_DIR="$home" /bin/sh "$here/../scripts/retask-guard.sh" check "$tmp/message" --to "$w" >"$tmp/out" 2>&1 \
  || fail "a3: the fixed message reads as a new unit of work: $(cat "$tmp/out")"
echo "ok: a3 the fixed message opens no new work (REQ-H1.8)"
