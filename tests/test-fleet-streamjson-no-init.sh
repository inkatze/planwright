#!/bin/bash
# Tests for a launch whose session never writes its `init` event: the attempt
# is ended at the limit, its logs are kept, one retry runs by itself, and a
# second miss ends the launch as failed. Each case's banner states what it
# checks.
#
# n1 lets the supervisor's own ticker reach a short limit. The others set one
# nothing reaches and expire the attempt by hand where they need to (expire), as
# the ticker does, so no session that should start races the clock.
#
# Runs standalone under /bin/bash (bash 3.2).
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-streamjson-fixture.sh
. "$here/lib/fleet-streamjson-fixture.sh" || exit 1

# A session that hangs for its first HANG_RUNS runs, with a child holding its
# streams open, after reading HANG_READ bytes of its input; a later run waits
# for HANG_GO when that is set, writes its init event and records what it reads
# until HANG_LINES lines are in. HANG_QUIT=1 makes a later run exit before its
# init event, and HANG_ORPHAN=1 makes a hanging run exit and leave its child.
cat >"$tmp/bin/hang-claude" <<EOF
#!/bin/sh
r=\$SHIM_RECORD_DIR
echo run >>"\$r/runs"
n=\$(wc -l <"\$r/runs" | tr -d ' ')
echo "\$\$" >>"\$r/pids"
printf '{"type":"system","subtype":"hook_started","attempt":%s}\n' "\$n"
echo "attempt \$n" >&2
if [ "\$n" -le "\${HANG_RUNS:-0}" ]; then
  [ -z "\${HANG_READ:-}" ] || dd bs=1024 count="\$HANG_READ" >"\$r/part.\$n" 2>"\$r/dd.\$n"
  "$tmp/bin/sleep" 900 &
  echo "\$!" >>"\$r/pids"
  : >"\$r/hung.\$n"
  [ -z "\${HANG_ORPHAN:-}" ] || exit 0
  wait
fi
[ -z "\${HANG_QUIT:-}" ] || exit 0
[ -z "\${HANG_GO:-}" ] || while [ ! -e "\$HANG_GO" ]; do sleep 0.1; done
head -n "\${HANG_LINES:-1}" >"\$r/got"
printf '%s\n' '$line_init' '$line_result'
EOF
chmod +x "$tmp/bin/hang-claude"
# Run by this path, so the fixture's reap finds one a failed case left.
ln -s "$(command -v sleep)" "$tmp/bin/sleep" || fail "cannot link sleep"
hang="PLANWRIGHT_STREAMJSON_CLI=$tmp/bin/hang-claude"
soon='PLANWRIGHT_STREAMJSON_INIT_BOUND=6'
# The launch preflight has its own cases (test-fleet-streamjson.sh) and is most
# of what a launch costs here.
no_preflight='PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT=off'
never='PLANWRIGHT_STREAMJSON_INIT_BOUND=9000'
printf 'the launch message\n' >"$tmp/prompt"
# Run once here, so no case's limit has to cover a first run's assessment.
mkdir -p "$tmp/r-first"
SHIM_RECORD_DIR="$tmp/r-first" "$tmp/bin/hang-claude" <"$tmp/prompt" >"$tmp/r-first/out" 2>&1

# sj_case <case> — the home, record dir and worker dir a case uses.
sj_case() {
  home="$tmp/h-$1"
  rec="$tmp/r-$1"
  w="$home/streamjson/sj$1"
  mkdir -p "$rec"
}

# launch <case> [VAR=val...] — a detached launch of the hanging session.
launch() {
  la_case=$1
  shift
  senv "$home" "$rec" "$hang" "$no_preflight" "$@" -- launch "sj$la_case" execution-backends:4 \
    --prompt-file "${prompt:-$tmp/prompt}" >"$tmp/$la_case.launch" 2>&1
}

until_there() {
  poll_until --what "$1" -- test -e "$2" || fail "$3"
}

# expire — end the attempt as the ticker does at the limit: claim it, then wake
# the supervisor. Opened for reading too, as the ticker does, so a supervisor
# that has already left its read loop does not block this.
claim() {
  mv "$w/.init.waiting" "$w/.init.expired" || fail "$1: no attempt was waiting for its init event"
}
wake() { printf '\n' 1<>"$w/out.fifo"; }
expire() {
  claim "$1"
  wake
}

# failed_start <case> — the run's record says the launch never started.
failed_start() {
  case $(cat "$w/result") in
    exit"$tab"[1-9]*"${tab}true${tab}cause=no-init") ;;
    *) fail "$1: the result must name the cause, got: $(cat "$w/result")" ;;
  esac
}

runs() { wc -l <"$rec/runs" | tr -d ' '; }
kept() { find "$w" -name "failed-start.*.$1" | sort; }

# none_left <case> — no process any run of this case started is still there.
none_left() {
  while read -r nl_p; do
    poll_until --what "process $nl_p to be gone" -- sh -c "! kill -0 $nl_p 2>/dev/null" \
      || fail "$1: process $nl_p of an ended attempt is still running"
  done <"$rec/pids"
}

# beat <case> — wait until the supervisor's ticker has run one more beat.
beat() {
  : >"$w/attention.dirty"
  poll_until --what 'a beat of the ticker' -- sh -c "[ ! -e '$w/attention.dirty' ]" \
    || fail "$1: the ticker never ran"
}

# ---------------------------------------------------------------------------
# n1: no init twice. Both attempts are ended, one retry was made, the launch
#     reads failed and holds no process, one attention item names the worker
#     and both logs, only the newest logs are kept, and a later launch leaves
#     them alone.
# ---------------------------------------------------------------------------
sj_case n1
mkdir -p "$w"
for i in 1 2 3 4; do
  echo old >"$w/failed-start.100000000$i-1.events.jsonl"
  echo old >"$w/failed-start.100000000$i-1.stderr.log"
done
launch n1 "$soon" HANG_RUNS=2 || fail "n1: the launch must come up: $(cat "$tmp/n1.launch")"
until_there 'the launch to end' "$w/result" "n1: a launch with no init event was never ended"
[ "$(runs)" = 2 ] || fail "n1: want one retry and no more, got $(runs) runs"
none_left n1
poll_until --what 'the supervisor to go' -- fixture_none "$home/" \
  || fail "n1: left running: $(fixture_report "$home/")"
[ ! -e "$w/supervisor.pid" ] && [ ! -e "$w/worker.pid" ] || fail "n1: a pid file outlived the failed launch"
failed_start n1
case $(senv "$home" "$rec" -- status sjn1) in
  "status sjn1 ended "*cause=no-init*) ;;
  *) fail "n1: status must read ended with the cause, got: $(senv "$home" "$rec" -- status sjn1)" ;;
esac
[ "$(kept events.jsonl | wc -l | tr -d ' ')" = 4 ] && [ "$(kept stderr.log | wc -l | tr -d ' ')" = 4 ] \
  || fail "n1: want the newest four attempts' logs, got: $(kept '*')"
i=0
for ext in events.jsonl stderr.log; do
  for f in $(kept "$ext" | tail -n 2); do
    i=$((i + 1))
    n=$(((i - 1) % 2 + 1))
    case $ext in
      events.jsonl) want="{\"type\":\"system\",\"subtype\":\"hook_started\",\"attempt\":$n}" ;;
      *) want="attempt $n" ;;
    esac
    [ "$(cat "$f")" = "$want" ] || fail "n1: $f must hold attempt $n's output alone, got: $(cat "$f")"
  done
done
aenv "$home" queue >"$tmp/n1.queue" || fail "n1: the queue is unreadable"
[ "$(grep -c '(sjn1, ' "$tmp/n1.queue")" = 1 ] || fail "n1: want one attention item, got: $(cat "$tmp/n1.queue")"
for f in $(kept events.jsonl | tail -n 2); do
  f=${f%.events.jsonl}
  { grep -qF "$w" "$tmp/n1.queue" && grep -qF "${f##*/}" "$tmp/n1.queue"; } \
    || fail "n1: the item must say where ${f##*/} is, got: $(cat "$tmp/n1.queue")"
done
[ -z "$(find "$w" -name '.init.*')" ] || fail "n1: scratch left behind: $(find "$w" -name '.init.*')"
kept '*' | xargs cksum >"$tmp/n1.before"
rm -f "$w/result"
launch n1 HANG_RUNS=2 || fail "n1: a later launch must come up: $(cat "$tmp/n1.launch")"
until_there 'the later launch to end' "$w/result" "n1: the later launch never ended"
kept '*' | xargs cksum | cmp -s - "$tmp/n1.before" || fail "n1: a later launch touched the failed attempts' logs"
echo "ok: n1 a session that never starts is ended, retried once and reported with both logs"

# ---------------------------------------------------------------------------
# n2: a hang, then a start. A steer sent during the wait reaches the retried
#     session after the launch message, each of them once.
# ---------------------------------------------------------------------------
sj_case n2
printf 'sent while it waited\n' >"$tmp/n2.msg"
launch n2 "$never" HANG_RUNS=1 HANG_LINES=2 || fail "n2: the launch must come up: $(cat "$tmp/n2.launch")"
until_there 'the first attempt to hang' "$rec/hung.1" "n2: the first attempt never ran"
senv "$home" "$rec" -- steer sjn2 --message-file "$tmp/n2.msg" >"$tmp/n2.out" 2>&1 \
  || fail "n2: a steer during the wait must be taken: $(cat "$tmp/n2.out")"
expire n2
until_there 'the retried session to finish' "$w/result" "n2: the retried session never finished"
case $(cat "$w/result") in
  "result${tab}success$tab"*) ;;
  *) fail "n2: the retried launch must succeed, got: $(cat "$w/result")" ;;
esac
[ "$(runs)" = 2 ] || fail "n2: want two runs, got $(runs)"
[ "$(wc -l <"$rec/got" | tr -d ' ')" = 2 ] || fail "n2: want two frames, got: $(cat "$rec/got")"
head -n 1 "$rec/got" | jq -e '.message.content[0].text == "the launch message"' >"$tmp/n2.jq" 2>&1 \
  || fail "n2: the launch message must come first and whole, got: $(head -n 1 "$rec/got")"
tail -n 1 "$rec/got" | jq -e '.message.content[0].text | endswith("sent while it waited")' >"$tmp/n2.jq" 2>&1 \
  || fail "n2: the steer must follow it, got: $(tail -n 1 "$rec/got")"
[ "$(wc -l <"$w/steers" | tr -d ' ')" = 1 ] || fail "n2: the steer keeps one receipt"
[ "$(cat "$w/session")" = "$sid" ] || fail "n2: the retried session must be recorded"
aenv "$home" queue >"$tmp/n2.queue" || fail "n2: the queue is unreadable"
! grep -q sjn2 "$tmp/n2.queue" || fail "n2: a launch that recovered needs nobody: $(cat "$tmp/n2.queue")"
none_left n2
echo "ok: n2 a retried session gets the launch message and a steer sent meanwhile, once each"

# ---------------------------------------------------------------------------
# n3: a session that stops reading part-way through a launch message larger
#     than the pipe. Its blocked writer goes with it, and the retried session
#     reads the message whole.
# ---------------------------------------------------------------------------
sj_case n3
head -c 100000 /dev/zero | tr '\0' p >"$tmp/n3.prompt"
prompt="$tmp/n3.prompt" launch n3 "$never" HANG_RUNS=1 HANG_READ=16 \
  || fail "n3: the launch must come up: $(cat "$tmp/n3.launch")"
until_there 'the first attempt to stop reading' "$rec/hung.1" "n3: the first attempt never ran"
[ -e "$w/.init.sending" ] || fail "n3: the launch message must still be going out"
expire n3
until_there 'the retried session to finish' "$w/result" "n3: a session that stopped reading was never ended"
case $(cat "$w/result") in
  "result${tab}success$tab"*) ;;
  *) fail "n3: the retried launch must succeed, got: $(cat "$w/result")" ;;
esac
[ -s "$rec/part.1" ] || fail "n3: the first attempt must have read part of the message"
[ "$(wc -l <"$rec/got" | tr -d ' ')" = 1 ] \
  && [ "$(jq -r '.message.content[0].text | length' <"$rec/got")" = 100000 ] \
  || fail "n3: the retried session must read the whole message, got $(wc -c <"$rec/got") bytes"
none_left n3
echo "ok: n3 a session that stops reading its launch message is replaced by one that reads it whole"

# ---------------------------------------------------------------------------
# n4: a slow init inside the limit is left alone.
# ---------------------------------------------------------------------------
sj_case n4
launch n4 "$never" HANG_GO="$rec/go" || fail "n4: the launch must come up: $(cat "$tmp/n4.launch")"
until_there 'the session to run' "$rec/runs" "n4: the session never ran"
beat n4
[ -e "$w/.init.waiting" ] || fail "n4: a session with no init event yet must be on record as waiting"
: >"$rec/go"
until_there 'the session to finish' "$w/result" "n4: the slow session never finished"
[ "$(runs)" = 1 ] && [ -z "$(kept '*')" ] || fail "n4: a slow start inside the limit was retried"
[ -z "$(find "$w" -name '.init.*ed' -o -name '.init.waiting')" ] || fail "n4: the wait must end with the init event"
echo "ok: n4 a slow start inside the limit is not touched"

# ---------------------------------------------------------------------------
# n5: a resume carries no launch message, and a session writes no init event
#     before its first message, so it is never ended for that. It resumes
#     n4's worker.
# ---------------------------------------------------------------------------
poll_until --what "n4's run to be gone" -- sh -c "[ ! -e '$w/supervisor.pid' ]" \
  || fail "n5: the first run never ended"
senv "$home" "$rec" "$hang" "$no_preflight" PLANWRIGHT_STREAMJSON_INIT_BOUND=1 -- recover sjn4 >"$tmp/n5.out" 2>&1 || fail "n5: the recover must land: $(cat "$tmp/n5.out")"
before=$(cat "$w/worker.pid")
beat n5
beat n5
{ [ "$(cat "$w/worker.pid")" = "$before" ] && kill -0 "$before"; } || fail "n5: a resumed session waiting for a message was ended"
senv "$home" "$rec" -- stop sjn4 --grace 2 >"$tmp/n5.out" 2>&1 || fail "n5: the stop must succeed: $(cat "$tmp/n5.out")"
echo "ok: n5 a resumed session waiting for its first message is not ended"

# ---------------------------------------------------------------------------
# n6: during the wait a second launch and a recover are refused, and a stop
#     ends it for good, before the limit and just as it passes.
# ---------------------------------------------------------------------------
for when in before at; do
  sj_case "n6$when"
  launch "n6$when" "$never" HANG_RUNS=9 || fail "n6: the launch must come up: $(cat "$tmp/n6$when.launch")"
  until_there 'the first attempt to hang' "$rec/hung.1" "n6: the first attempt never ran"
  if [ "$when" = before ]; then
    launch "n6$when" "$never" HANG_RUNS=9
    [ $? -eq 3 ] || fail "n6: a second launch during the wait must be refused: $(cat "$tmp/n6$when.launch")"
    senv "$home" "$rec" "$hang" "$no_preflight" -- recover "sjn6$when" >"$tmp/n6.out" 2>&1
    [ $? -eq 3 ] || fail "n6: a recover during the wait must be refused: $(cat "$tmp/n6.out")"
    [ -e "$w/.init.waiting" ] || fail "n6: the wait must still be on record"
  else
    expire n6
  fi
  senv "$home" "$rec" -- stop "sjn6$when" --grace 2 >"$tmp/n6.out" 2>&1 \
    || fail "n6: the stop must succeed: $(cat "$tmp/n6.out")"
  grep -q "^stop sjn6$when stopped " "$tmp/n6.out" || fail "n6: the stop must report stopped: $(cat "$tmp/n6.out")"
  none_left n6
  poll_until --what 'nothing left of the stopped launch' -- fixture_none "$home/" \
    || fail "n6: left running after the stop: $(fixture_report "$home/")"
  [ "$when" = at ] || [ "$(runs)" = 1 ] || fail "n6: a stopped launch was retried"
done
echo "ok: n6 a stop during the wait is final, and no second session starts beside it"

# ---------------------------------------------------------------------------
# n7: a steer kept from the first attempt, whose retry hangs too: the failure
#     says to send it again, and a later scan does not replace that report. A
#     steer sent while the attempt is being replaced is refused, nothing kept.
# ---------------------------------------------------------------------------
sj_case n7
launch n7 "$never" HANG_RUNS=2 || fail "n7: the launch must come up: $(cat "$tmp/n7.launch")"
until_there 'the first attempt to hang' "$rec/hung.1" "n7: the first attempt never ran"
senv "$home" "$rec" -- steer sjn7 --message-file "$tmp/n2.msg" >"$tmp/n7.out" 2>&1 \
  || fail "n7: a steer during the wait must be taken: $(cat "$tmp/n7.out")"
claim n7
senv "$home" "$rec" -- steer sjn7 --message-file "$tmp/n2.msg" >"$tmp/n7.out" 2>&1
[ $? -eq 4 ] || fail "n7: a steer while the attempt is replaced must exit 4, got: $(cat "$tmp/n7.out")"
[ "$(wc -l <"$w/steers" | tr -d ' ')" = 1 ] && [ "$(wc -l <"$w/.init.queue" | tr -d ' ')" = 1 ] \
  || fail "n7: a refused steer must leave no receipt and no copy"
wake
until_there 'the retry to hang' "$rec/hung.2" "n7: no retry was made"
expire n7
until_there 'the launch to end' "$w/result" "n7: the launch never ended"
poll_until --what 'the supervisor to go' -- fixture_none "$home/" || fail "n7: left running: $(fixture_report "$home/")"
failed_start n7
aenv "$home" queue >"$tmp/n7.queue" || fail "n7: the queue is unreadable"
grep -qF 'send again what was steered' "$tmp/n7.queue" || fail "n7: the item must say the steer is lost, got: $(cat "$tmp/n7.queue")"
printf 'exit\t1\t1000000000\ttrue\tcause=no-init\n' >"$w/result"
awk -F "$tab" -v OFS="$tab" '{ $1 = 999999999; print }' "$w/steers" >"$tmp/n7.steers"
cp "$tmp/n7.steers" "$w/steers"
echo 1 >"$w/replay-since"
senv "$home" "$rec" -- alarm-scan >"$tmp/n7.out" 2>&1 || fail "n7: the scan must succeed: $(cat "$tmp/n7.out")"
aenv "$home" queue >"$tmp/n7.queue" || fail "n7: the queue is unreadable"
grep -qF 'never started' "$tmp/n7.queue" || fail "n7: a scan replaced the report, got: $(cat "$tmp/n7.queue")"
none_left n7
echo "ok: n7 a steer whose launch failed for good is reported as lost, and one sent mid-replacement is refused"

# ---------------------------------------------------------------------------
# n8: a retry that exits by itself before its init event is a failed launch
#     too, with both logs kept.
# ---------------------------------------------------------------------------
sj_case n8
launch n8 "$never" HANG_RUNS=1 HANG_QUIT=1 || fail "n8: the launch must come up: $(cat "$tmp/n8.launch")"
until_there 'the first attempt to hang' "$rec/hung.1" "n8: the first attempt never ran"
expire n8
until_there 'the launch to end' "$w/result" "n8: the launch never ended"
failed_start n8
[ "$(runs)" = 2 ] && [ "$(kept events.jsonl | wc -l | tr -d ' ')" = 2 ] || fail "n8: want two runs and both logs, got: $(kept '*')"
echo "ok: n8 a retry that exits before its init event is reported as a failed start"

# ---------------------------------------------------------------------------
# n9: a session that exits before its init event and leaves a child holding
#     its output is out of time at the limit, and is not retried beside it.
# ---------------------------------------------------------------------------
sj_case n9
launch n9 "$soon" HANG_RUNS=9 HANG_ORPHAN=1 || fail "n9: the launch must come up: $(cat "$tmp/n9.launch")"
until_there 'the launch to end' "$w/result" "n9: a launch whose session left a child was never ended"
failed_start n9
[ "$(runs)" = 1 ] || fail "n9: a retry was started beside what the first attempt left"
poll_until --what 'the supervisor to go' -- sh -c "[ ! -e '$w/supervisor.pid' ]" || fail "n9: the supervisor never ended"
kill "$(tail -n 1 "$rec/pids")"
echo "ok: n9 an attempt that cannot be ended whole is not retried"

# ---------------------------------------------------------------------------
# n10: a kept log is written whole, under its own name, whatever stood there
#      before, and the steers kept for a retry are read from a regular file only.
# ---------------------------------------------------------------------------
sj_case n10
printf 'sent to the first attempt\n' >"$tmp/n10.first"
printf 'sent to the retry\n' >"$tmp/n10.second"
printf 'not a steer\n' >"$tmp/n10.other"
cp "$tmp/n10.other" "$tmp/n10.want"
launch n10 "$never" HANG_RUNS=1 HANG_LINES=2 || fail "n10: the launch must come up: $(cat "$tmp/n10.launch")"
until_there 'the first attempt to hang' "$rec/hung.1" "n10: the first attempt never ran"
ln -s "$tmp/n10.other" "$w/.init.queue" || fail "n10: cannot link the queue"
senv "$home" "$rec" -- steer sjn10 --message-file "$tmp/n10.first" >"$tmp/n10.out" 2>&1 \
  || fail "n10: a steer during the wait must be taken: $(cat "$tmp/n10.out")"
{ [ ! -L "$w/.init.queue" ] && [ "$(wc -l <"$w/.init.queue" | tr -d ' ')" = 1 ] && grep -q 'sent to the first attempt' "$w/.init.queue"; } \
  || fail "n10: the queue must hold the steer and nothing else, got: $(cat "$w/.init.queue")"
ln -sf "$tmp/n10.other" "$w/.init.queue" || fail "n10: cannot link the queue again"
# Every name the logs can get is already in use, however late they are kept:
# each look for the retry takes the names of the minute to come.
n10_at=$(date +%s)
retry_runs() {
  rr_to=$(($(date +%s) + 60))
  while [ "$n10_at" -lt "$rr_to" ]; do
    { ln -s "$tmp/n10.other" "$w/failed-start.$n10_at-1.events.jsonl" \
      && ln -s "$tmp/n10.other" "$w/failed-start.$n10_at-1.stderr.log"; } || fail "n10: cannot take the names"
    n10_at=$((n10_at + 1))
  done
  [ "$(runs)" = 2 ]
}
! retry_runs || fail "n10: a retry ran before the first attempt was ended"
expire n10
poll_until --what 'the retry to run' -- retry_runs || fail "n10: no retry was made"
senv "$home" "$rec" -- steer sjn10 --message-file "$tmp/n10.second" >"$tmp/n10.out" 2>&1 \
  || fail "n10: a steer to the retry must be taken: $(cat "$tmp/n10.out")"
until_there 'the retried session to finish' "$w/result" "n10: the retried session never finished"
poll_until --what 'the supervisor to go' -- fixture_none "$home/" || fail "n10: left running: $(fixture_report "$home/")"
cmp -s "$tmp/n10.other" "$tmp/n10.want" || fail "n10: a kept log was written somewhere else: $(cat "$tmp/n10.other")"
n10_log=$(find "$w" -name 'failed-start.*-1.events.jsonl' -type f)
[ -n "$n10_log" ] && [ -f "${n10_log%.events.jsonl}.stderr.log" ] && [ ! -L "${n10_log%.events.jsonl}.stderr.log" ] \
  || fail "n10: both logs must be regular files, got: $(kept '*')"
{ grep -q '"attempt":1' "$n10_log" && grep -qx 'attempt 1' "${n10_log%.events.jsonl}.stderr.log"; } \
  || fail "n10: a kept log is not whole: $(cat "$n10_log" "${n10_log%.events.jsonl}.stderr.log")"
{ [ "$(wc -l <"$rec/got" | tr -d ' ')" = 2 ] && tail -n 1 "$rec/got" | grep -q 'sent to the retry'; } \
  || fail "n10: the retry must get the launch message and its own steer, got: $(cat "$rec/got")"
[ -z "$(find "$w" -name '.init.*')" ] || fail "n10: scratch left behind: $(find "$w" -name '.init.*')"
none_left n10
echo "ok: n10 a kept log is written whole, under its own name, and a retry reads only a regular file of steers"

assert_nothing_left_running
echo "all fleet-streamjson no-init tests passed"
