#!/bin/bash
# Tests for a `relaunch --as-launched` (scripts/fleet-streamjson.sh) that finds
# a difference after the resume, and for who may act while a restart is open.
#
#   e1 (REQ-H1.7): a file, the index, the head and the start of the
#       conversation file changed between stop and resume are each reported by
#       name with the held instructions; nothing is repaired and nothing sent.
#   e2 (REQ-H1.8): while they are held, a steer, launch, recover or relaunch of
#       anyone else is refused with nothing written.
#   e3 (REQ-H1.7): `release` is refused inside a session and without a
#       terminal; a person's sends each message once, in order, and a second
#       one sends nothing.
#   e4 (REQ-H1.7): another session id in the first event holds them back too.
#   e5 (REQ-H1.7): once the held session has ended, the refusals name the way
#       out, and it works.
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-as-launched-fixture.sh
. "$here/lib/fleet-as-launched-fixture.sh"
command -v python3 >/dev/null 2>&1 || fail "python3 is required: a release is typed at a terminal"

# at_terminal <command>...: run with a terminal as its input.
at_terminal() {
  python3 -c 'import os, pty, sys
sys.exit(os.waitstatus_to_exitcode(pty.spawn(sys.argv[1:])))' "$@"
}
# The first git call after the session ended, which the resume makes, runs
# $tmp/change before it.
mkdir -p "$tmp/hook"
cat >"$tmp/hook/git" <<EOF
#!/bin/sh
if [ -e "$tmp/armed" ] && [ ! -e "$wdir/worker.pid" ]; then rm "$tmp/armed"; . "$tmp/change"; fi
exec "$(command -v git)" "\$@"
EOF
chmod +x "$tmp/hook/git"

launch SHIM_FREEZE_AT=1 SHIM_BUSY=1 || fail "setup: the launch failed: $(cat "$tmp/err")"
printf 'mine\n' >"$wt/untracked"
steer 'the first thing' || fail "setup: $(cat "$tmp/err")"
one=$(printf '%s' "$steer_id" | cut -c1-8)
steer 'the second thing' || fail "setup: $(cat "$tmp/err")"
two=$(printf '%s' "$steer_id" | cut -c1-8)

: >"$tmp/armed"
cat >"$tmp/change" <<EOF
printf 'other\n' >"$wt/untracked"
"$(command -v git)" -C "$wt" update-index --chmod=+x tracked
"$(command -v git)" -C "$wt" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty --only -m moved
sed 's/first words/other words/' "$conv" >"$tmp/conv" && cat "$tmp/conv" >"$conv"
EOF
size=$(wc -c <"$conv" | tr -d ' ')
rc=0
sj PATH="$tmp/hook:$PATH" -- relaunch "$w" --as-launched --grace 2 >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 5 ] || fail "e1: exit $rc, want 5: $(cat "$tmp/err")"
[ ! -e "$tmp/armed" ] || fail "e1: setup: nothing was changed between stop and resume"
for name in 'the head' 'the start of the conversation file' 'the index' 'the file untracked' "$one" "$two" "fleet-streamjson.sh release $w"; do
  grep -qF -- "$name" "$tmp/err" || fail "e1: the report does not name '$name': $(cat "$tmp/err")"
done
! grep -qE '(first|second) thing' "$tmp/err" "$wdir/restart.d/report" || fail "e1: the report holds an instruction's text"
[ "$(cat "$wt/untracked")" = other ] || fail "e1: the changed file was repaired"
[ "$(wc -c <"$conv" | tr -d ' ')" = "$size" ] || fail "e1: something was sent"
alive "$(pid_of worker.pid)" || fail "e1: the session does not run"
PLANWRIGHT_FLEET_STATE_DIR="$home" /bin/sh "$here/../scripts/fleet-attention.sh" queue >"$tmp/queue" 2>&1
grep -q "release $w" "$tmp/queue" || fail "e1: the operator's queue does not name the command: $(cat "$tmp/queue")"
echo "ok: e1 each difference is reported by name, with nothing repaired or sent (REQ-H1.7)"

n=$(starts)
rows=$(wc -l <"$wdir/steers")
printf 'from somebody else\n' >"$tmp/steer"
for verb in "steer $w --message-file $tmp/steer" "launch $w fleet-autonomy:task-17 --prompt-file $tmp/prompt --cwd $wt" \
  "recover $w --cwd $wt" "relaunch $w" "relaunch $w --as-launched"; do
  rc=0
  # shellcheck disable=SC2086 # the verb and its arguments
  sj -- $verb >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 3 ] || fail "e2: ${verb%% *} exits $rc, want 3: $(cat "$tmp/err")"
  grep -q 'nothing written' "$tmp/err" || fail "e2: the refused ${verb%% *} says $(cat "$tmp/err")"
done
[ "$(starts)" = "$n" ] && [ "$(wc -l <"$wdir/steers")" = "$rows" ] && [ "$(wc -c <"$conv" | tr -d ' ')" = "$size" ] \
  || fail "e2: a refused verb wrote something"
echo "ok: e2 nobody else reaches the session while its messages are held (REQ-H1.8)"

rc=0
sj -- release "$w" >"$tmp/out" 2>"$tmp/err" </dev/null || rc=$?
[ "$rc" = 3 ] || fail "e3: a release with no terminal exits $rc, want 3"
for who in CLAUDECODE=1 PLANWRIGHT_SESSION_HANDLE=x PLANWRIGHT_WORKER_HANDLE=x PLANWRIGHT_MC_TOKEN=x; do
  rc=0
  at_terminal env -u CLAUDECODE -u PLANWRIGHT_SESSION_HANDLE -u PLANWRIGHT_WORKER_HANDLE -u PLANWRIGHT_MC_TOKEN \
    HOME="$tmp/home" PLANWRIGHT_FLEET_STATE_DIR="$home" "$who" /bin/sh "$SJ" release "$w" >"$tmp/out" 2>&1 || rc=$?
  [ "$rc" = 3 ] || fail "e3: a release under ${who%%=*} exits $rc, want 3: $(cat "$tmp/out")"
done
[ "$(wc -c <"$conv" | tr -d ' ')" = "$size" ] || fail "e3: a refused release sent something"
release() {
  at_terminal env -u CLAUDECODE -u PLANWRIGHT_SESSION_HANDLE -u PLANWRIGHT_WORKER_HANDLE -u PLANWRIGHT_MC_TOKEN \
    HOME="$tmp/home" CLAUDE_CONFIG_DIR="$claude" PLANWRIGHT_FLEET_STATE_DIR="$home" /bin/sh "$SJ" release "$w" >"$tmp/out" 2>&1
}
release || fail "e3: the release failed: $(cat "$tmp/out")"
poll_until --what 'the second instruction' -- conv_holds 'the second thing'
got=$(tail -c "+$((size + 1))" "$conv" | jq -r '.message.content[0].text | split("\n")[1]')
[ "$got" = "$(printf '%s\n' "$(jq -r '.message.content[0].text | split("\n")[1]' "$wdir/restart.d/message.frame")" 'the first thing' 'the second thing')" ] \
  || fail "e3: the release sent $got"
if release; then fail "e3: a second release was accepted"; fi
[ "$(grep -c 'the first thing' "$conv")" = 1 ] || fail "e3: a second release sent an instruction again"
echo "ok: e3 a person releases the messages, once each and in order (REQ-H1.7)"

sj -- stop "$w" --grace 2 >"$tmp/out"
sj SHIM_FREEZE_AT=1 SHIM_BUSY=1 -- recover "$w" --cwd "$wt" >"$tmp/out" 2>"$tmp/err" || fail "e4: the recover failed: $(cat "$tmp/err")"
rm -f "$rec/frozen"
steer 'opens a turn' || fail "e4: $(cat "$tmp/err")"
poll_until --what 'the session frozen again' -- test -e "$rec/frozen"
steer 'kept back' || fail "e4: $(cat "$tmp/err")"
rc=0
sj SHIM_SID=22222222-2222-3333-4444-555555555555 -- relaunch "$w" --as-launched --grace 2 >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 5 ] || fail "e4: exit $rc, want 5: $(cat "$tmp/err")"
{ grep -q 'another id' "$tmp/err" && grep -q "$(printf '%s' "$steer_id" | cut -c1-8)" "$tmp/err"; } || fail "e4: the report says $(cat "$tmp/err")"
! grep -q 'kept back' "$claude/projects/work/22222222-2222-3333-4444-555555555555.jsonl" || fail "e4: an instruction went to the other session"
echo "ok: e4 another session id holds the instructions back (REQ-H1.7)"

sj -- stop "$w" --grace 2 >"$tmp/out" || fail "e5: the stop failed"
if release; then fail "e5: a release to an ended session was accepted"; fi
grep -q "removing $wdir/restart" "$tmp/out" || fail "e5: the refused release names no way out: $(cat "$tmp/out")"
rc=0
sj -- recover "$w" --cwd "$wt" >"$tmp/out" 2>"$tmp/err" || rc=$?
{ [ "$rc" = 3 ] && grep -q "removing $wdir/restart" "$tmp/err"; } || fail "e5: the refused recover exits $rc and says $(cat "$tmp/err")"
rm "$wdir/restart"
sj -- recover "$w" --cwd "$wt" >"$tmp/out" 2>"$tmp/err" || fail "e5: the way out does not work: $(cat "$tmp/err")"
echo "ok: e5 a held restart whose session has ended can be given up (REQ-H1.7)"
