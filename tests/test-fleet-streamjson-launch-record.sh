#!/bin/bash
# Tests for what a stream-json launch and a steer record so that the session
# can be brought back as it was launched (scripts/fleet-streamjson.sh).
#
#   w1 (REQ-H1.8): a launch records what it was given and the versions of
#       Claude Code and planwright, where it began, and its launch message.
#   w2 (REQ-H1.8): a record that cannot be written fails the launch.
#   w3 (REQ-H1.7): a steer is kept, with its override, until the conversation
#       file holds it; a receipt alone never removes it.
#       What is kept is for the owner alone.
#   w4 (REQ-H1.7): a steer that was not delivered is not kept.
#   w5 (REQ-H1.8): a resume adds its own start and versions; a fresh launch
#       keeps nothing of the session before it, its place in the
#       conversation included, but for the receipts a restart answered for.
#   w6 (REQ-H1.7): a fresh launch that is refused leaves what was kept of the
#       session before it.
#   w7 (REQ-H1.8): a stop clears what a cut-off launch or restart was writing.
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-as-launched-fixture.sh
. "$here/lib/fleet-as-launched-fixture.sh"
LR="$here/../scripts/fleet-launch-record.sh"
version=$(jq -r .version "$here/../.claude-plugin/plugin.json")

launch -- -- --model opus --effort high --add-dir "/a b" || fail "w1: the launch failed: $(cat "$tmp/err")"
field() { PLANWRIGHT_FLEET_STATE_DIR="$home" /bin/sh "$LR" field "$wdir" "$1"; }
[ "$(field model)/$(field effort)/$(field sandbox)/$(field owner)/$(field planwright)" = "opus/high/off/tower-demo/$version" ] \
  || fail "w1: the launch record holds $(sed -n '/^field/p' "$wdir/launch-record")"
got=$(PLANWRIGHT_FLEET_STATE_DIR="$home" /bin/sh "$LR" args "$wdir" | while IFS= read -r a; do printf '%b|' "$a"; done)
[ "$got" = '--model|opus|--effort|high|--add-dir|/a b|' ] || fail "w1: the recorded arguments are $got"
poll_until --what 'the version of the session' -- grep -q "^init$tab" "$wdir/runs"
[ "$(awk -F '\t' '$1 == "run" { print $3 "/" $4 "/" $5 "/" $6 }' "$wdir/runs")" = "launch/0/0/$version" ] \
  || fail "w1: the start is recorded as $(cat "$wdir/runs")"
[ "$(awk -F '\t' '$1 == "init" { print $3 "/" $4 }' "$wdir/runs")" = 2.1.358/claude-test-1 ] \
  || fail "w1: the versions are recorded as $(cat "$wdir/runs")"
grep -q "\"uuid\":\"$(cat "$wdir/launch-message")\"" "$conv" || fail "w1: the launch message's id is not the conversation's"
echo "ok: w1 a launch records what it was given, the versions, its start and its first message (REQ-H1.8)"

# w3: idle, so each is read at once; the second under an override.
steer 'read me' || fail "w3: the steer failed: $(cat "$tmp/err")"
first=$steer_id
{ [ -f "$wdir/kept/$first.frame" ] && grep -q 'read me' "$wdir/kept/$first.frame"; } || fail "w3: the steer was not kept"
case $(cat "$wdir/kept/$first.from") in '' | *[!0-9]*) fail "w3: no place was kept with the steer" ;; esac
[ ! -e "$wdir/kept/$first.override" ] || fail "w3: a plain steer was kept with an override"
[ "$(find "$wdir/kept" -prune -perm 700 -print)" = "$wdir/kept" ] || fail "w3: others can look into what is kept"
steer '/planwright:polish now' --retask 'made up for this test' || fail "w3: the overridden steer failed: $(cat "$tmp/err")"
[ "$(cat "$wdir/kept/$steer_id.override")" = 'made up for this test' ] || fail "w3: the override was not kept"
sj -- stop "$w" --grace 2 >"$tmp/out" || fail "w3: the stop failed"
echo "ok: w3 a steer is kept whole, with its place and override (REQ-H1.7)"

: >"$conv.before" && cat "$conv" >"$conv.before"
events=$(wc -c <"$wdir/events.jsonl" | tr -d ' ')
size=$(wc -c <"$conv" | tr -d ' ')
TICK=1
sj SHIM_HOW='1:ack 2:read' SHIM_VERSION=9.9.9 -- recover "$w" --cwd "$wt" >"$tmp/out" 2>"$tmp/err" || fail "w5: the recover failed: $(cat "$tmp/err")"
[ "$(awk -F '\t' '$1 == "run" { l = $3 "/" $4 "/" $5 } END { print l }' "$wdir/runs")" = "resume/$events/$size" ] \
  || fail "w5: the resume is recorded as $(cat "$wdir/runs"), wanted resume/$events/$size"
echo "ok: w5 a resume records where it began"

steer 'only a receipt' || fail "w3: the steer after the resume failed: $(cat "$tmp/err")"
acked=$steer_id
poll_until --what 'the receipt' -- grep -q "$acked" "$wdir/steer-acks"
steer 'read in full' || fail "w3: the last steer failed: $(cat "$tmp/err")"
full=$steer_id
poll_until --what 'the read steer dropped' -- test ! -e "$wdir/kept/$full.frame"
[ -f "$wdir/kept/$acked.frame" ] || fail "w3: a receipt alone removed a kept steer"
[ ! -e "$wdir/kept/$first.frame" ] || fail "w3: a steer the conversation file holds is still kept"
grep -qx "$full" "$wdir/steers-read" || fail "w3: nothing says why the read steer is no longer kept"
echo "ok: w3 a steer is dropped once the conversation file holds it, never for a receipt alone (REQ-H1.7)"
poll_until --what 'the version after the resume' -- grep -q "^init${tab}[0-9]*${tab}9.9.9" "$wdir/runs"
echo "ok: w5 the versions are recorded again at a resume (REQ-H1.8)"

for f in .launch-args.1 .launch-record.AbC123 .restart.1; do : >"$wdir/$f"; done
sj -- stop "$w" --grace 2 >"$tmp/out" || fail "w4: the stop failed"
for f in .launch-args.1 .launch-record.AbC123 .restart.1; do
  [ ! -e "$wdir/$f" ] || fail "w7: a stop left $f behind"
done
[ -f "$wdir/launch-record" ] || fail "w7: a stop removed the launch record"
echo "ok: w7 a stop clears what a cut-off launch or restart was writing (REQ-H1.8)"
n=$(find "$wdir/kept" -name '*.frame' | wc -l | tr -d ' ')
if steer 'to nobody'; then fail "w4: a steer to a stopped session was delivered"; fi
[ "$(find "$wdir/kept" -name '*.frame' | wc -l | tr -d ' ')" = "$n" ] || fail "w4: an undelivered steer was kept"
echo "ok: w4 a steer that was not delivered is not kept (REQ-H1.7)"

cp "$wdir/launch-message" "$tmp/message"
mv "$wdir/launch-record" "$tmp/record" && mkdir "$wdir/launch-record"
rc=0
sj -- launch "$w" fleet-autonomy:task-17 --prompt-file "$tmp/prompt" --cwd "$wt" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "w6: setup: the launch exits $rc, want 2: $(cat "$tmp/err")"
rmdir "$wdir/launch-record" && mv "$tmp/record" "$wdir/launch-record"
cmp -s "$tmp/message" "$wdir/launch-message" || fail "w6: a refused launch replaced the launch message's id"
[ "$(find "$wdir/kept" -name '*.frame' | wc -l | tr -d ' ')" = "$n" ] || fail "w6: a refused launch dropped what was kept"
echo "ok: w6 a refused launch leaves what was kept of the earlier session (REQ-H1.7)"

printf 'answered-for\n' >"$wdir/steers-settled"
sid=22222222-2222-3333-4444-555555555555
conv=$claude/projects/work/$sid.jsonl
launch || fail "w5: the second launch failed: $(cat "$tmp/err")"
[ -z "$(find "$wdir/kept" -name '*.frame')" ] || fail "w5: a fresh launch kept the earlier session's steers"
[ "$(field model)" = '' ] || fail "w5: a fresh launch kept the earlier launch's model"
grep -qx answered-for "$wdir/steers-settled" || fail "w5: a fresh launch forgot what a restart answered for"
sj -- stop "$w" --grace 2 >"$tmp/out" || fail "w5: the stop failed"
sid=33333333-2222-3333-4444-555555555555
rm -rf "$rec" && mkdir -p "$rec"
sj SHIM_DEAF=1 -- launch "$w" fleet-autonomy:task-17 --prompt-file "$tmp/prompt" --cwd "$wt" >"$tmp/out" 2>"$tmp/err" \
  || fail "w5: the launch of a silent session failed: $(cat "$tmp/err")"
[ -s "$conv" ] || fail "w5: setup: the earlier session has no conversation"
steer 'before it named itself' || fail "w5: the early steer failed: $(cat "$tmp/err")"
[ "$(cat "$wdir/kept/$steer_id.from")" = 0 ] || fail "w5: an early steer took its place from the earlier session: $(cat "$wdir/kept/$steer_id.from")"
echo "ok: w5 a fresh launch keeps nothing of the session before it (REQ-H1.8)"
sj -- stop "$w" --grace 2 >"$tmp/out" || fail "w5: the stop failed"

w=sjal2 wdir=$home/streamjson/sjal2
mkdir -p "$wdir/launch-record"
rc=0
sj -- launch "$w" fleet-autonomy:task-17 --prompt-file "$tmp/prompt" --cwd "$wt" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "w2: a launch with no record exits $rc, want 2: $(cat "$tmp/err")"
grep -q 'launch record' "$tmp/err" || fail "w2: the refusal does not name the launch record: $(cat "$tmp/err")"
[ ! -e "$rec/argv" ] || [ "$(starts)" = 1 ] || fail "w2: a session was started"
[ ! -e "$wdir/supervisor.pid" ] || fail "w2: a supervisor was started"
echo "ok: w2 a launch record that cannot be written fails the launch (REQ-H1.8)"
