#!/bin/bash
# Tests for what makes `relaunch --as-launched` (scripts/fleet-streamjson.sh)
# leave the session running: whenever it is not certain that a resume brings it
# back as it was launched, or with every message it holds.
#
#   b1 (REQ-H1.8): something it was launched with changed; each is named, and
#       no path, address or digest is printed. Every part the launch record
#       compares has its own case in the tests/test-fleet-launch-record*.sh.
#   b2 (REQ-H1.8): a launch without the record, without an owner's row, or
#       recorded under another owner than the registry's.
#   b3 (REQ-H1.7): a conversation file that lacks the launch message, leaves an
#       instruction open, or is not there; an instruction nobody kept, its
#       receipt whole, cut off or not written.
#   b4 (REQ-H1.7): an unread message of another sender, one held back, and an
#       event stream that cannot be read.
#   b5 (REQ-H1.7): a record before the stop that cannot be made in time, and a
#       process table that cannot be read or cuts the arguments.
#   b6 (REQ-H1.8): a pending prompt, which stays as it is.
#   b7 (REQ-H1.8): the plain form does not ask any of this.
#   b8 (REQ-H1.7): a grace the stop would refuse is refused before the restart.
#   b9 (REQ-H1.7): the plain form too is refused before the stop when what the
#       resume has to record could not be written.
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-as-launched-fixture.sh
. "$here/lib/fleet-as-launched-fixture.sh"
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"

launch SHIM_FREEZE_AT=1 SHIM_BUSY=1 || fail "setup: the launch failed: $(cat "$tmp/err")"
steer 'waits' || fail "setup: $(cat "$tmp/err")"
pid=$(pid_of worker.pid)
n=$(starts)
secret=sk-made-up-secret

# refused <what> <exit> <needle> [VAR=val...]: refused before the stop, saying
# why, with nothing of the session or its records changed.
refused() {
  rf_what=$1 rf_exit=$2 rf_needle=$3
  shift 3
  cp "$wdir/steer-acks" "$tmp/acks"
  rf_rc=0
  sj ${1+"$@"} -- relaunch "$w" --as-launched --grace 2 >"$tmp/out" 2>"$tmp/err" || rf_rc=$?
  [ "$rf_rc" = "$rf_exit" ] || fail "$rf_what: exit $rf_rc, want $rf_exit: $(cat "$tmp/err")"
  grep -qF -- "$rf_needle" "$tmp/err" || fail "$rf_what: the refusal does not say '$rf_needle': $(cat "$tmp/err")"
  grep -q 'left running' "$tmp/err" || fail "$rf_what: the refusal does not say the session still runs: $(cat "$tmp/err")"
  ! grep -qE "$secret|[0-9a-f]{40}" "$tmp/err" || fail "$rf_what: the refusal prints a value or a digest: $(cat "$tmp/err")"
  case $rf_what in b1:*) ! grep -qF -- "$tmp/" "$tmp/err" || fail "$rf_what: the refusal prints a path: $(cat "$tmp/err")" ;; esac
  alive "$pid" && [ "$(starts)" = "$n" ] || fail "$rf_what: the session was stopped"
  { [ ! -e "$wdir/restart" ] && [ ! -e "$wdir/steers-settled" ] && cmp -s "$wdir/steer-acks" "$tmp/acks"; } \
    || fail "$rf_what: the refusal left something behind"
}

cp "$claude/settings.json" "$tmp/settings"
printf '{"permissions":{"allow":["Bash(true)","Bash(rm:*)"]}}\n' >"$claude/settings.json"
printf '{"mcpServers":{"x":{"command":"y"}}}\n' >"$wt/.mcp.json"
mkdir -p "$wt/.claude"
printf 'worker_self_approval: own-branch\n' >"$wt/.claude/planwright.yml"
refused 'b1: changed settings' 3 'has changed: '
for part in 'user settings: permissions' 'project tool servers' 'permission policy'; do
  grep -qF "$part" "$tmp/err" || fail "b1: the refusal does not name the $part: $(cat "$tmp/err")"
done
cp "$tmp/settings" "$claude/settings.json"
rm -rf "$wt/.mcp.json" "$wt/.claude"
refused 'b1: another model address' 3 'model address or provider' ANTHROPIC_BASE_URL="https://$secret@example.invalid"
cp -R "$claude" "$tmp/claude2"
refused 'b1: another configuration folder' 3 'Claude configuration folder' CLAUDE_CONFIG_DIR="$tmp/claude2"
# Another planwright: a profile that allows more, a changed script that judges
# a permission, and a sandbox that now applies.
root=$(cd "$here/.." && pwd -P)
mkdir -p "$tmp/tree" && cp -R "$root/scripts" "$root/config" "$root/hooks" "$root/libexec" "$root/core" "$root/.claude-plugin" "$tmp/tree/"
stage_shell_bodies "$tmp/tree/scripts"
jq '.permissions.allow += ["Bash(rm:*)"]' "$root/config/worker-settings.json" >"$tmp/tree/config/worker-settings.json"
printf '\n# changed\n' >>"$tmp/tree/scripts/worker-command-guard.sh"
printf '#!/bin/sh\nprintf "settings\\t%%s\\n" "%s"\n' "$tmp/tree/config/worker-settings.json" >"$tmp/tree/scripts/sandbox-launch.sh"
real=$SJ
SJ=$tmp/tree/scripts/fleet-streamjson.sh
refused 'b1: another planwright' 3 'has changed: '
SJ=$real
for part in profile 'planwright permission scripts' sandbox; do
  grep -qF "$part" "$tmp/err" || fail "b1: the refusal does not name the $part: $(cat "$tmp/err")"
done
echo "ok: b1 what changed since the launch is named, with no value and no digest (REQ-H1.8)"

mv "$wdir/launch-record" "$tmp/aside"
refused 'b2: no launch record' 3 'before the launch record existed'
sed '$d' "$tmp/aside" >"$wdir/launch-record"
refused 'b2: a cut launch record' 3 'launch record cannot be read'
sed "s/^field${tab}owner${tab}.*/field${tab}owner${tab}somebody-else/" "$tmp/aside" >"$wdir/launch-record"
refused 'b2: another owner in the launch record' 3 'is not the one the registry names'
mv "$tmp/aside" "$wdir/launch-record"
echo "ok: b2 a launch without a whole record is refused (REQ-H1.8)"

mv "$wdir/launch-message" "$tmp/aside"
printf '%s\n' 99999999-2222-4333-8444-555555555555 >"$wdir/launch-message"
refused 'b3: no launch message' 3 'does not hold its launch message'
mv "$tmp/aside" "$wdir/launch-message"
cp "$conv" "$tmp/conv"
printf '{"type":"user","uuid":"cut' >>"$conv"
refused 'b3: a half record' 3 'not certain what it has read'
rm "$conv"
refused 'b3: no conversation file' 3 'conversation file cannot be read'
cp "$tmp/conv" "$conv"
mkdir "$tmp/kept"
mv "$wdir/kept/$steer_id".* "$tmp/kept/"
refused 'b3: a steer that was not kept' 3 "instruction $(printf '%s' "$steer_id" | cut -c1-8) was not kept"
mv "$tmp/kept/$steer_id".* "$wdir/kept/"
cp "$wdir/steers" "$tmp/steers"
printf '1766%s12' "$tab" >>"$wdir/steers"
refused 'b3: a last instruction whose row was cut off' 3 'was not kept'
printf 'a\tb\n' >"$wdir/kept/copies"
refused 'b3: a cut-off row beside a short row of the copies' 3 'was not kept'
rm "$wdir/kept/copies"
cp "$tmp/steers" "$wdir/steers"
mkdir "$tmp/no-keep"
printf '#!/bin/sh\ncase "$*" in */kept/.*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v cp)" >"$tmp/no-keep/cp"
chmod +x "$tmp/no-keep/cp"
cp "$wdir/kept/since" "$tmp/since"
chmod 400 "$wdir/steers"
if hermetic_access_denied w "$wdir/steers"; then
  printf 'not kept\n' >"$tmp/steer"
  sj PATH="$tmp/no-keep:$PATH" -- steer "$w" --message-file "$tmp/steer" >"$tmp/out" 2>"$tmp/err" || fail "b3: setup: $(cat "$tmp/err")"
  grep -q 'refuses worker .* until it is launched afresh' "$tmp/err" || fail "b3: the steer does not say what holds without its receipt: $(cat "$tmp/err")"
  refused 'b3: a steer neither kept nor receipted' 3 'the instructions sent to it were not kept'
  cp "$tmp/since" "$wdir/kept/since"
  chmod 500 "$wdir/kept"
  hermetic_access_denied w "$wdir/kept" || fail "b3: setup: the folder of kept steers can still be written"
  sj -- steer "$w" --message-file "$tmp/steer" >"$tmp/out" 2>"$tmp/err" || fail "b3: setup: $(cat "$tmp/err")"
  chmod 700 "$wdir/kept"
  grep -q 'may lose this message without naming it' "$tmp/err" || fail "b3: the steer does not say that nothing of it was noted: $(cat "$tmp/err")"
else
  echo 'skip: b3 receipts that cannot be written: the running user writes them anyway'
fi
chmod 600 "$wdir/steers"
cp "$tmp/since" "$wdir/kept/since"
echo "ok: b3 a conversation file that cannot answer is refused (REQ-H1.7)"

printf '{"type":"queue-operation","operation":"enqueue","timestamp":"t","sessionId":"%s"}\n' "$sid" >>"$conv"
refused 'b4: a message of another sender' 3 'has not read 1 message(s) from another sender'
cp "$tmp/conv" "$conv"
cp "$wdir/events.jsonl" "$tmp/events"
printf '{"type":"system","subtype":"peer_message_hold","hold_id":"h1","state":"held","message_uuid":"m1"}\n' >>"$wdir/events.jsonl"
refused 'b4: a message held back' 3 'holds 1 message(s) back'
printf '{"type":"queue-operation","operation":"enqueue","timestamp":"t","sessionId":"%s"}\n' "$sid" >>"$conv"
refused 'b4: one held back and one of another sender' 3 'holds 1 message(s) back'
cp "$tmp/conv" "$conv"
mv "$wdir/events.jsonl" "$tmp/events.held"
refused 'b4: no event stream' 3 'cannot be told'
cp "$tmp/events" "$wdir/events.jsonl"
echo "ok: b4 a message the restart would lose is refused (REQ-H1.7)"

# A git that never answers, so the limit is what ends the record.
mkdir -p "$tmp/slow"
printf '#!/bin/sh\ncase "$*" in *ls-files*) exec sleep 100 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" >"$tmp/slow/git"
chmod +x "$tmp/slow/git"
refused 'b5: a record that takes too long' 3 'not complete within 1s' PLANWRIGHT_RESTART_RECORD_SECONDS=1 PATH="$tmp/slow:$PATH"
mkdir -p "$tmp/no-ps"
printf '#!/bin/sh\ncase "$*" in "-A "*args=*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v ps)" >"$tmp/no-ps/ps"
chmod +x "$tmp/no-ps/ps"
refused 'b5: no process table' 3 'processes of the session cannot be read' PATH="$tmp/no-ps:$PATH" PLANWRIGHT_STOP_PROC_ROOT="$tmp/no-proc"
mkdir -p "$tmp/narrow"
printf '#!/bin/sh\ncase "$*" in *-ww*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v ps)" >"$tmp/narrow/ps"
chmod +x "$tmp/narrow/ps"
refused 'b5: a table that may be cut' 3 'processes of the session cannot be read' PATH="$tmp/narrow:$PATH" PLANWRIGHT_STOP_PROC_ROOT="$tmp/no-proc"
mkdir -p "$tmp/no-mkdir"
printf '#!/bin/sh\ncase "$*" in *restart.d/sandbox) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v mkdir)" >"$tmp/no-mkdir/mkdir"
chmod +x "$tmp/no-mkdir/mkdir"
refused 'b5: no folder for the sandbox' 2 'the restart cannot be recorded' PATH="$tmp/no-mkdir:$PATH"
echo "ok: b5 a record that is not made whole and in time is refused (REQ-H1.7)"

printf 'req-1\tpermission\t%s\tpending\n' "$(date +%s)" >"$wdir/journal"
cp "$wdir/journal" "$tmp/journal"
refused 'b6: a pending prompt' 3 'waits for an answer'
cmp -s "$wdir/journal" "$tmp/journal" || fail "b6: the prompt was touched"
rm -f "$wdir/journal"
echo "ok: b6 a pending prompt refuses the restart and stays as it is (REQ-H1.8)"

rc=0
sj -- relaunch "$w" --as-launched --grace 99999 >"$tmp/out" 2>"$tmp/err" || rc=$?
{ [ "$rc" = 2 ] && grep -q -e '--grace must be' "$tmp/err"; } || fail "b8: a grace out of bounds exits $rc: $(cat "$tmp/err")"
{ alive "$pid" && [ ! -e "$wdir/restart" ] && ! grep -q 'stop ended' "$tmp/err"; } || fail "b8: the restart began: $(cat "$tmp/err")"
echo "ok: b8 a grace the stop would refuse is refused first (REQ-H1.7)"

chmod 644 "$home/launch-record.key"
rc=0
sj -- relaunch "$w" --grace 2 >"$tmp/out" 2>"$tmp/err" || rc=$?
{ [ "$rc" = 2 ] && grep -q 'left running' "$tmp/err"; } || fail "b9: a plain relaunch without a usable key exits $rc: $(cat "$tmp/err")"
chmod 600 "$home/launch-record.key"
mv "$wdir/runs" "$tmp/runs" && mkdir "$wdir/runs"
rc=0
sj -- relaunch "$w" --grace 2 >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "b9: a plain relaunch that cannot record the start exits $rc: $(cat "$tmp/err")"
refused 'b9: the as-launched form' 2 'its next start could not be recorded'
rmdir "$wdir/runs" && mv "$tmp/runs" "$wdir/runs"
chmod 500 "$home"
if hermetic_access_denied w "$home"; then
  rc=0
  sj -- relaunch "$w" --grace 2 >"$tmp/out" 2>"$tmp/err" || rc=$?
  { [ "$rc" = 2 ] && grep -q 'left running' "$tmp/err"; } || fail "b9: a plain relaunch without room for a record exits $rc: $(cat "$tmp/err")"
else
  echo 'skip: b9 a fleet home that cannot be written: the running user writes there anyway'
fi
chmod 700 "$home"
{ alive "$pid" && [ "$(starts)" = "$n" ]; } || fail "b9: the session was stopped"
echo "ok: b9 a plain relaunch that could not be recorded leaves the session running (REQ-H1.7)"

printf '{"permissions":{"allow":["Bash(true)","Bash(rm:*)"]}}\n' >"$claude/settings.json"
sj -- relaunch "$w" --grace 2 >"$tmp/out" 2>"$tmp/err" || fail "b7: the plain relaunch failed: $(cat "$tmp/err")"
grep -qx "relaunched $w session $sid" "$tmp/out" || fail "b7: it printed $(cat "$tmp/out")"
! conv_holds 'planwright restart' || fail "b7: the plain relaunch sent the restart's message"
echo "ok: b7 the plain relaunch asks none of this and sends nothing (REQ-H1.8)"
