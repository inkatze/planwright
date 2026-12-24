#!/bin/bash
# Tests for scripts/fleet-streamjson.sh, the stream-json-persistent supervisor
# primitive: receipts, the pending-age alarm, answers, crash recovery, and the
# refusal of hostile inputs (D-4, D-5 · REQ-A1.3, REQ-A1.9, REQ-E1.1, REQ-E1.2,
# REQ-E1.3, REQ-E1.4, REQ-E1.5).
#
# Contract under test (one shim fixture per contract clause):
#   - REQ-E1.1: an injected can_use_tool control_request produces exactly one
#     journal receipt and one decision-queue item; a duplicate delivery of
#     the same request id produces no second item; advancing past the
#     pending threshold fires the alarm; no code path auto-answers.
#   - REQ-E1.2: an AskUserQuestion control_request maps to exactly one queue
#     item with the same alarm coupling; duplicates deduplicate.
#   - REQ-E1.3: a killed-supervisor fixture recovers via `--resume` on the
#     persisted session_id; recovery checks orphan liveness first; a failed
#     resume surfaces a halt (never a silent loss).
#   - REQ-E1.4: a recorded answer is delivered as the control_response to
#     the pending request; an undeliverable answer (unknown request, settled
#     request, dead channel) surfaces a visible attention item, never a
#     silent drop or re-application.
#   - REQ-E1.5: receipt state survives a supervisor kill; dedup on request
#     identity holds across the resume boundary.
#   - REQ-A1.3: the observe surface (event-stream capture) exists under the
#     fleet home, and completion/liveness is surfaced from the supervisor +
#     event stream (`status`).
#   - REQ-A1.9: hostile handles and response bodies are refused.
#
# Companions: tests/test-fleet-streamjson-launch.sh (the launch shape, profiles
# and what a worker is started with), tests/test-fleet-streamjson-opt-in.sh (the
# per-launch opt-ins), tests/test-fleet-streamjson-delivery.sh (prompt and frame
# delivery, deny messages, lock breaks) and tests/test-fleet-streamjson-status.sh
# (launch election, result frames, preflight, escalation tick, status verdicts).
# The close verb's behaviour both session-grade rungs share is the
# rung-parameterised table in tests/lib/fleet-stop-table.sh.
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-streamjson-fixture.sh
. "$here/lib/fleet-streamjson-fixture.sh" || exit 1

# ---------------------------------------------------------------------------
# c1 (REQ-E1.1, REQ-A1.3): a can_use_tool receipt produces exactly one
#    journal row and one decision-queue item; the duplicate delivery is
#    deduplicated; the capture and session persist under the fleet home;
#    completion is surfaced from the event stream.
# ---------------------------------------------------------------------------
home="$tmp/h1"
rec="$tmp/r1"
mkdir -p "$rec"
ev="$tmp/ev1"
printf '%s\n%s\n%s\n%s\n' "$line_init" "$line_perm" "$line_perm" "$line_result" >"$ev"
printf 'do the thing\n' >"$tmp/prompt1"

senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw1 execution-backends:4 --prompt-file "$tmp/prompt1" --foreground \
  || fail "c1: foreground launch exited non-zero"

wdir="$home/streamjson/sjw1"
[ -f "$wdir/events.jsonl" ] || fail "c1: no event-stream capture under the fleet home"
[ "$(grep -c control_request "$wdir/events.jsonl")" = 2 ] \
  || fail "c1: capture should hold both duplicate deliveries"
[ "$(cat "$wdir/session")" = "$sid" ] || fail "c1: session_id not persisted"
[ "$(grep -c "^$req_perm$tab" "$wdir/journal")" = 1 ] \
  || fail "c1: expected exactly one journal row for the duplicated request"
grep -q "^$req_perm$tab.*${tab}pending" "$wdir/journal" \
  || fail "c1: journal row should be pending"
[ -f "$wdir/req-$req_perm.json" ] || fail "c1: request envelope not stored"
# REQ-A1.3 steer (message-in) surface: the worker's stdin fifo is the steer
# channel (the answer path in c5 exercises it end-to-end). Assert the surface
# exists as a fifo, so the observe+steer pair REQ-A1.3 names is both covered.
[ -p "$wdir/in.fifo" ] || fail "c1: the steer (message-in) fifo surface must exist (REQ-A1.3)"
[ -p "$wdir/out.fifo" ] || fail "c1: the observe (event-stream) fifo surface must exist (REQ-A1.3)"
q=$(aenv "$home" queue) || fail "c1: attention queue read failed"
printf '%s\n' "$q" | grep -q "sjw1" || fail "c1: no queue item for the worker"
printf '%s\n' "$q" | grep -q "permission request tool Write" \
  || fail "c1: queue item should name the permission request"
[ "$(aenv "$home" queue --count)" = 1 ] \
  || fail "c1: exactly one queue item expected (dedup), got: $(aenv "$home" queue --count)"
# The question this writes is what the queue's tally tells an approval by.
[ "$(aenv "$home" queue --tally)" = "operator${tab}0
approvals${tab}1" ] || fail "c1: the request row must tally as an approval, got: $(aenv "$home" queue --tally)"
out=$(senv "$home" "$rec" -- status sjw1) || fail "c1: status exited non-zero"
case $out in
  "status sjw1 completed result=success") : ;;
  *) fail "c1: status should surface completion from the event stream, got: $out" ;;
esac
echo "ok: c1 can_use_tool receipt -> one journal row + one queue item, dedup, capture, completion (REQ-E1.1, REQ-A1.3)"

# ---------------------------------------------------------------------------
# c1f (quota-handling REQ-E1.3): the supervisor keeps the worker's newest
#    rate-limit frame beside its other runtime state, and a malformed one
#    neither replaces it nor stops the capture. Its own variables: c2 reads
#    c1's home and worker directory.
# ---------------------------------------------------------------------------
h1f="$tmp/h1f"
r1f="$tmp/r1f"
mkdir -p "$r1f"
rl() {
  printf '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"utilization":%s,"resetsAt":1900000000},"seven_day":{"utilization":%s,"resetsAt":1900500000}}},"session_id":"%s"}' "$1" "$2" "$sid"
}
printf '%s\n%s\n%s\n%s\n%s\n' "$line_init" "$(rl 0.2 0.4)" "$(rl 0.25 0.45)" \
  '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}' "$line_result" >"$tmp/ev1f"
printf 'frames\n' >"$tmp/prompt1f"
senv "$h1f" "$r1f" SHIM_EVENTS="$tmp/ev1f" -- \
  launch sjw1f execution-backends:4 --prompt-file "$tmp/prompt1f" --foreground \
  || fail "c1f: foreground launch exited non-zero"
rlf="$h1f/streamjson/sjw1f/ratelimit"
[ -f "$rlf" ] || fail "c1f: no rate-limit frame stored beside the worker's state"
awk -F "$tab" '$1 == "frame" && $3 == "0.25" && $4 == "1900000000" && $5 == "0.45" && $6 == "1900500000" && $7 == "end"' "$rlf" \
  | grep -q . || fail "c1f: the stored frame is not the newest well-formed one: $(cat "$rlf")"
[ "$(senv "$h1f" "$r1f" -- status sjw1f)" = "status sjw1f completed result=success" ] \
  || fail "c1f: a malformed frame disturbed the capture"
echo "ok: c1f the supervisor stores the newest rate-limit frame (quota-handling REQ-E1.3)"

# ---------------------------------------------------------------------------
# c2 (REQ-E1.1): the pending-age alarm fires past the threshold (escalation
#    only), and stays quiet below it.
# ---------------------------------------------------------------------------
received=$(awk -F'\t' -v id="$req_perm" '$1 == id { print $3 }' "$wdir/journal")
[ -n "$received" ] || fail "c2: cannot read the received epoch"
live_pids "$wdir"
out=$(senv "$home" "$rec" -- alarm-scan --now $((received + 100)) --threshold 900) \
  || fail "c2: below-threshold alarm-scan exited non-zero"
[ -z "$out" ] || fail "c2: alarm fired below the threshold: $out"
out=$(senv "$home" "$rec" -- alarm-scan --now $((received + 1000)) --threshold 900) \
  || fail "c2: past-threshold alarm-scan exited non-zero"
printf '%s\n' "$out" | grep -q "^alarm sjw1 $req_perm " \
  || fail "c2: expected an alarm line for the pending request, got: $out"
q=$(aenv "$home" queue)
printf '%s\n' "$q" | grep -q "OVERDUE" \
  || fail "c2: the escalated queue item should be marked OVERDUE"
# Escalation never auto-answers: the row is still pending.
grep -q "^$req_perm$tab.*${tab}pending" "$wdir/journal" \
  || fail "c2: alarm escalation must not settle the request"
# An alarm scan must not publish the projection while another writer holds the
# journal. The sweep reads to find aged requests and then publishes; without
# serialising those two steps an answer landing between them is undone by the
# publish, re-posting a decision the operator just made. The race window itself
# is not stageable deterministically, but the property that closes it is: with
# the journal held by a live holder, the scan must decline to publish and leave
# the request for the next pass rather than writing a row it cannot vouch for.
cp "$wdir/journal" "$tmp/j2.orig" || fail "c2: cannot snapshot the journal"
aenv "$home" clear sjw1 >/dev/null 2>&1 || :
plant_lock "$wdir/journal.lock" $$
out=$(senv "$home" "$rec" -- alarm-scan --now $((received + 1000)) --threshold 900) \
  || fail "c2: alarm-scan over a held journal exited non-zero"
[ -z "$out" ] || fail "c2: a held journal must yield no alarm line, got: $out"
[ "$(aenv "$home" queue --count)" = 0 ] \
  || fail "c2: an alarm scan must not publish a queue row while the journal is held"
rm -f "$wdir/journal.lock"
# Put the fixture back: later cases share this worker's journal and queue row,
# and a case that leaves borrowed state changed breaks them from a distance,
# which is a worse failure to read than the one it was testing.
cp "$tmp/j2.orig" "$wdir/journal" || fail "c2: cannot restore the journal"
senv "$home" "$rec" -- alarm-scan --now $((received + 1000)) --threshold 900 >/dev/null \
  || fail "c2: cannot restore the escalated queue row"
unlive_pids "$wdir"
echo "ok: c2 an alarm scan declines to publish while the journal is held (REQ-E1.1)"
echo "ok: c2 pending-age alarm fires past threshold, escalation only (REQ-E1.1)"

# ---------------------------------------------------------------------------
# c3 (REQ-E1.2): an AskUserQuestion control_request maps 1:1 onto a queue
#    item (kind=question), duplicates deduplicate, same alarm coupling.
# ---------------------------------------------------------------------------
home="$tmp/h3"
rec="$tmp/r3"
mkdir -p "$rec"
ev="$tmp/ev3"
printf '%s\n%s\n%s\n' "$line_init" "$line_q" "$line_q" >"$ev"
printf 'ask me\n' >"$tmp/prompt3"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw3 execution-backends:4 --prompt-file "$tmp/prompt3" --foreground \
  || fail "c3: launch exited non-zero"
wdir3="$home/streamjson/sjw3"
[ "$(grep -c "^$req_q$tab" "$wdir3/journal")" = 1 ] \
  || fail "c3: expected exactly one journal row for the duplicated question"
grep -q "^$req_q${tab}question$tab" "$wdir3/journal" \
  || fail "c3: the row should be kind=question"
[ "$(aenv "$home" queue --count)" = 1 ] || fail "c3: exactly one queue item expected"
aenv "$home" queue | grep -q "worker question (AskUserQuestion)" \
  || fail "c3: queue item should name the question kind"
# REQ-E1.2 "carrying the question payload": the stored envelope must retain
# the question body, so an operator/renderer can reconstruct the choice.
[ -f "$wdir3/req-$req_q.json" ] || fail "c3: the question envelope was not stored"
grep -q 'Which way?' "$wdir3/req-$req_q.json" \
  || fail "c3: the stored envelope must carry the question payload (REQ-E1.2)"
grep -q '"label":"a"' "$wdir3/req-$req_q.json" \
  || fail "c3: the stored envelope must carry the question options (REQ-E1.2)"
received=$(awk -F'\t' -v id="$req_q" '$1 == id { print $3 }' "$wdir3/journal")
live_pids "$wdir3"
out=$(senv "$home" "$rec" -- alarm-scan --now $((received + 1000)) --threshold 900) \
  || fail "c3: alarm-scan exited non-zero"
printf '%s\n' "$out" | grep -q "^alarm sjw3 $req_q " \
  || fail "c3: the question item should carry the same alarm coupling, got: $out"
unlive_pids "$wdir3"
echo "ok: c3 AskUserQuestion maps 1:1 with dedup and the same alarm coupling (REQ-E1.2)"

# ---------------------------------------------------------------------------
# c4 (REQ-E1.1 no-auto-answer): with a pending request and NO answer command,
#    nothing ever writes a control_response to the worker's stdin.
# ---------------------------------------------------------------------------
home="$tmp/h4"
rec="$tmp/r4"
mkdir -p "$rec"
ev="$tmp/ev4"
printf '%s\n%s\n' "$line_init" "$line_perm" >"$ev"
printf 'quiet\n' >"$tmp/prompt4"
senv "$home" "$rec" SHIM_EVENTS="$ev" SHIM_WAIT_RESPONSE=1 SHIM_WATCHDOG=3 -- \
  launch sjw4 execution-backends:4 --prompt-file "$tmp/prompt4" --foreground \
  >/dev/null 2>&1
# The shim's watchdog killed it after 3s of waiting: the only stdin line must
# be the initial user message — no control_response was ever written.
[ -f "$rec/stdin" ] || fail "c4: shim recorded no stdin at all"
[ "$(wc -l <"$rec/stdin" | tr -d ' ')" = 1 ] \
  || fail "c4: worker stdin should hold exactly the initial message, got: $(cat "$rec/stdin")"
grep -q control_response "$rec/stdin" \
  && fail "c4: a control_response reached the worker without an operator answer"
grep -q '"type":"user"' "$rec/stdin" \
  || fail "c4: the initial user message never reached the worker"
echo "ok: c4 no code path auto-answers a pending control_request (REQ-E1.1)"

# ---------------------------------------------------------------------------
# c5 (REQ-E1.4): a recorded answer is delivered as the control_response to
#    the pending request; the journal settles; the queue clears.
# ---------------------------------------------------------------------------
home="$tmp/h5"
rec="$tmp/r5"
mkdir -p "$rec"
ev="$tmp/ev5"
printf '%s\n%s\n' "$line_init" "$line_perm" >"$ev"
printf 'answer me\n' >"$tmp/prompt5"
senv "$home" "$rec" SHIM_EVENTS="$ev" SHIM_WAIT_RESPONSE=1 SHIM_RESULT_LINE="$line_result" -- \
  launch sjw5 execution-backends:4 --prompt-file "$tmp/prompt5" --foreground &
launch_pid=$!
wdir5="$home/streamjson/sjw5"
poll_until --what 'the journal row' -- grep -q "^$req_perm$tab" "$wdir5/journal" \
  || fail "c5: the pending journal row never appeared"
out=$(senv "$home" "$rec" -- status sjw5) || fail "c5: status exited non-zero"
# A live worker parked on a pending receipt is waiting, not running: the
# verdict says so and carries the count and the oldest age.
case $out in
  "status sjw5 awaiting-input pending=1 oldest="*"s supervisor="*" worker="*) : ;;
  *) fail "c5: status should report awaiting-input with the pending count mid-flight, got: $out" ;;
esac
# steer (the steer-in-flight path for this rung): a tower message reaches the
# live worker as a USER turn on its stdin, attributed, with a receipt row —
# and it settles nothing: the pending request is still pending afterwards.
printf 'merge main into your branch.\nthen "re-run" the gate\n' >"$tmp/steer5"
out=$(senv "$home" "$rec" -- steer sjw5 --message-file "$tmp/steer5") \
  || fail "c5: steer exited non-zero"
case $out in
  "steered sjw5 "[0-9]*) : ;;
  *) fail "c5: unexpected steer output: $out" ;;
esac
poll_until --what 'the steered turn' -- grep -q '"type":"user"' "$rec/stdin" \
  || fail "c5: the steered user turn never reached the worker stdin"
grep '"type":"user"' "$rec/stdin" | grep -q '\[planwright tower relay -> sjw5\]\\nmerge main into your branch.\\nthen \\"re-run\\" the gate' \
  || fail "c5: the steer must carry the attribution header and the JSON-encoded message text"
grep -q control_response "$rec/stdin" \
  && fail "c5: steer must never compose a control_response"
grep -q "^$req_perm$tab.*${tab}pending" "$wdir5/journal" \
  || fail "c5: steer must not settle the pending request"
[ "$(wc -l <"$wdir5/steers" | tr -d ' ')" = 1 ] \
  || fail "c5: steer should leave exactly one receipt row"
grep -Eq "$tab$tmp/steer5${tab}[0-9a-f-]{36}${tab}(idle|busy)\$" "$wdir5/steers" \
  || fail "c5: the steer receipt should name the message file"
out=$(senv "$home" "$rec" -- answer sjw5 "$req_perm" --allow) \
  || fail "c5: answer exited non-zero"
[ "$out" = "answered sjw5 $req_perm" ] || fail "c5: unexpected answer output: $out"
wait "$launch_pid" || fail "c5: the worker run did not end cleanly after the answer"
grep -q control_response "$rec/stdin" \
  || fail "c5: the control_response never reached the worker stdin"
grep "control_response" "$rec/stdin" | grep -q "\"request_id\":\"$req_perm\"" \
  || fail "c5: the response must target the pending request id"
grep "control_response" "$rec/stdin" | grep -q '"behavior":"allow"' \
  || fail "c5: the allow behavior was not delivered"
grep "control_response" "$rec/stdin" | grep -q '"updatedInput":{"file_path"' \
  || fail "c5: --allow should carry updatedInput sliced from the stored envelope"
grep -q "^$req_perm$tab.*${tab}answered" "$wdir5/journal" \
  || fail "c5: the journal row should settle to answered"
[ "$(aenv "$home" queue --count)" = 0 ] \
  || fail "c5: the queue should clear once the only pending request settles"
echo "ok: c5 recorded answer delivered as the control_response; journal + queue settle (REQ-E1.4)"

# steer refusals on the now-settled (dead-channel) c5 worker: a dead channel is
# a visible exit 3, never a hang on the fifo; a missing, empty, or oversize
# message file is refused (exit 2) before the channel is touched.
senv "$home" "$rec" -- steer sjw5 --message-file "$tmp/steer5" >/dev/null 2>&1
[ $? -eq 3 ] || fail "c5: steer over a dead channel must exit 3"
[ "$(wc -l <"$wdir5/steers" | tr -d ' ')" = 1 ] \
  || fail "c5: a refused steer must leave no receipt row"
senv "$home" "$rec" -- steer sjw5 --message-file "$tmp/no-such-steer" >/dev/null 2>&1
[ $? -eq 2 ] || fail "c5: steer with a missing message file must exit 2"
printf '  \n\n' >"$tmp/steer-empty"
senv "$home" "$rec" -- steer sjw5 --message-file "$tmp/steer-empty" >/dev/null 2>&1
[ $? -eq 2 ] || fail "c5: steer with a blank message file must exit 2"
head -c 65537 /dev/zero | tr '\0' 'x' >"$tmp/steer-big"
senv "$home" "$rec" -- steer sjw5 --message-file "$tmp/steer-big" >/dev/null 2>&1
[ $? -eq 2 ] || fail "c5: steer with an oversize message file must exit 2 (refused whole)"
senv "$home" "$rec" -- steer 'sjw5;x' --message-file "$tmp/steer5" >/dev/null 2>&1
[ $? -eq 2 ] || fail "c5: steer must refuse an out-of-grammar worker handle"
echo "ok: c5b steer refuses a dead channel (3) and bad message files (2) without a receipt"

# ---------------------------------------------------------------------------
# c6 (REQ-E1.4): undeliverable answers surface visibly — unknown request,
#    already-answered request, dead channel — never a silent drop.
# ---------------------------------------------------------------------------
# (a) unknown request id on the settled c5 worker.
senv "$home" "$rec" -- answer sjw5 "ffff0000-0000-0000-0000-000000000000" --allow \
  >/dev/null 2>&1
[ $? -eq 3 ] || fail "c6a: unknown request should be a semantic refusal (exit 3)"
aenv "$home" queue | grep -q "undeliverable answer" \
  || fail "c6a: the undeliverable answer must surface as an attention item"
# (b) a second answer to the already-answered request is refused (never
#     silently re-applied).
senv "$home" "$rec" -- answer sjw5 "$req_perm" --deny >/dev/null 2>&1
[ $? -eq 3 ] || fail "c6b: an already-answered request should refuse (exit 3)"
before=$(grep -c control_response "$rec/stdin")
[ "$before" = 1 ] || fail "c6b: the second answer must not reach the worker"
# (c) dead channel: c1's worker completed long ago but still carries a
#     pending row; the answer becomes undeliverable and says so.
home1="$tmp/h1"
rec1="$tmp/r1"
senv "$home1" "$rec1" -- answer sjw1 "$req_perm" --allow >/dev/null 2>&1
[ $? -eq 3 ] || fail "c6c: a dead channel should be a semantic refusal (exit 3)"
grep -q "^$req_perm$tab.*${tab}undeliverable" "$home1/streamjson/sjw1/journal" \
  || fail "c6c: the journal row should be marked undeliverable"
aenv "$home1" queue | grep -q "undeliverable answer" \
  || fail "c6c: the dead-channel failure must surface as an attention item"
echo "ok: c6 undeliverable answers surface visibly, never silently (REQ-E1.4)"

# ---------------------------------------------------------------------------
# c7 (REQ-E1.3, REQ-E1.5): killed-supervisor crash window — the receipt
#    survives, recovery is single-initiator, checks orphan liveness, resumes
#    on the persisted session_id, dedups across the boundary, and the alarm
#    re-arms after recovery.
# ---------------------------------------------------------------------------
home="$tmp/h7"
rec="$tmp/r7"
mkdir -p "$rec"
ev="$tmp/ev7"
printf '%s\n%s\n' "$line_init" "$line_perm" >"$ev"
printf 'crash me\n' >"$tmp/prompt7"
senv "$home" "$rec" SHIM_EVENTS="$ev" SHIM_SLEEP=60 -- \
  launch sjw7 execution-backends:4 --prompt-file "$tmp/prompt7" --foreground &
launch_pid=$!
wdir7="$home/streamjson/sjw7"
poll_until --what 'the journal row' -- grep -q "^$req_perm$tab" "$wdir7/journal" \
  || fail "c7: the pending journal row never appeared"
sup_pid=$(cat "$wdir7/supervisor.pid")
wrk_pid=$(cat "$wdir7/worker.pid")
kill -9 "$wrk_pid" 2>/dev/null
kill -9 "$sup_pid" 2>/dev/null
wait "$launch_pid" 2>/dev/null
poll_until --what 'the processes gone' -- sh -c "! kill -0 $sup_pid 2>/dev/null && ! kill -0 $wrk_pid 2>/dev/null" \
  || fail "c7: the crashed processes did not die"
# The durable receipt survived the kill (REQ-E1.5).
grep -q "^$req_perm$tab.*${tab}pending" "$wdir7/journal" \
  || fail "c7: the pending receipt must survive a supervisor kill"
# Positive-evidence death via status.
out=$(senv "$home" "$rec" -- status sjw7) || fail "c7: status exited non-zero"
case $out in
  "status sjw7 dead "*) : ;;
  *) fail "c7: status should report positive-evidence death, got: $out" ;;
esac
# Single initiator: a recovery already in flight is refused.
plant_lock "$wdir7/recover.lock" $$
senv "$home" "$rec" -- recover sjw7 --foreground >/dev/null 2>&1
[ $? -eq 3 ] || fail "c7: a concurrent recovery must be refused (exit 3)"
rm -f "$wdir7/recover.lock"
# Orphan liveness: a still-alive worker pid refuses recovery.
sleep 60 &
alive_pid=$!
printf '%s\n' "$alive_pid" >"$wdir7/worker.pid"
# The crashed worker's start record is for another process: the planted live
# one gets its own, or its pid would read as a reissued number.
/bin/sh "$here/../scripts/fleet-death-evidence.sh" start "$alive_pid" >"$wdir7/worker.start" \
  || fail "c7: the planted worker's start must be readable"
senv "$home" "$rec" -- recover sjw7 --foreground >/dev/null 2>&1
[ $? -eq 3 ] || fail "c7: recovery over a live worker must be refused (exit 3)"
kill -9 "$alive_pid" 2>/dev/null
wait "$alive_pid" 2>/dev/null
rm -f "$wdir7/worker.pid" "$wdir7/worker.start"
# The real recovery: the relaunch argv carries --resume <sid>; the re-issued
# duplicate request dedups across the boundary; the alarm re-arms.
ev_resume="$tmp/ev7r"
printf '%s\n%s\n' "$line_perm" "$line_result" >"$ev_resume"
: >"$rec/argv"
senv "$home" "$rec" SHIM_EVENTS="$ev_resume" SHIM_READ_FIRST=0 -- \
  recover sjw7 --foreground || fail "c7: recovery exited non-zero"
grep -q -- "--resume $sid" "$rec/argv" \
  || fail "c7: the relaunch must use --resume with the persisted session_id, got: $(cat "$rec/argv")"
[ "$(grep -c "^$req_perm$tab" "$wdir7/journal")" = 1 ] \
  || fail "c7: dedup on request identity must hold across the resume boundary"
received=$(awk -F'\t' -v id="$req_perm" '$1 == id { print $3 }' "$wdir7/journal")
live_pids "$wdir7"
out=$(senv "$home" "$rec" -- alarm-scan --now $((received + 1000)) --threshold 900) \
  || fail "c7: post-recovery alarm-scan exited non-zero"
printf '%s\n' "$out" | grep -q "^alarm sjw7 $req_perm " \
  || fail "c7: the pending item's alarm must re-arm after recovery, got: $out"
unlive_pids "$wdir7"
echo "ok: c7 crash window - durable receipt, single initiator, liveness check, --resume, dedup, alarm re-arm (REQ-E1.3, REQ-E1.5)"

# ---------------------------------------------------------------------------
# c8 (REQ-E1.5): a failed --resume surfaces a halt; a missing session halts;
#    the tower is told via the attention surface, never a silent loss.
# ---------------------------------------------------------------------------
# (a) failed relaunch: the shim exits 7 immediately.
rm -f "$wdir7/result"
: >"$rec/argv"
senv "$home" "$rec" SHIM_READ_FIRST=0 SHIM_EXIT=7 -- recover sjw7 --foreground \
  >/dev/null 2>&1
[ $? -eq 5 ] || fail "c8a: a failed --resume must halt with exit 5"
aenv "$home" queue | grep -q "resume halt" \
  || fail "c8a: the failed resume must surface as an attention item"
# (b) no usable session: a worker dir without a session file.
home8="$tmp/h8"
mkdir -p "$home8/streamjson/sjw8"
printf 'execution-backends:4\n' >"$home8/streamjson/sjw8/scope"
rec8="$tmp/r8"
mkdir -p "$rec8"
senv "$home8" "$rec8" -- recover sjw8 --foreground >/dev/null 2>&1
[ $? -eq 4 ] || fail "c8b: a missing session must halt with exit 4"
aenv "$home8" queue | grep -q "resume halt" \
  || fail "c8b: the missing-session halt must surface as an attention item"
echo "ok: c8 failed resume and missing session halt visibly (REQ-E1.5)"

# ---------------------------------------------------------------------------
# A recovered mission-control launcher's worker never runs without its launcher
# registry row: the row stays, is restored from the copy the launch kept, or
# the recover is refused; a worker the launcher never launched recovers as before.
# ---------------------------------------------------------------------------
home8r="$tmp/h8r"
rec8r="$tmp/r8r"
ev8r="$tmp/ev8r"
printf '%s\n%s\n' "$line_perm" "$line_result" >"$ev8r"
mkdir -p "$rec8r" "$home8r/dispatch-markers" "$home8r/mission-control/sessions"
row_text="$(printf 'format\t1\nname\tmc-p-worker-0123456789\nstate\tlaunched\ntoken\trowtoken-own\nprogram\tp\nowner\tmission-control:p\nkind\tworker\nscope\tx\nbackend\tstream-json\nlaunched\t1\n')"
mk8r() { # mk8r <worker> [<owner>]: a crashed worker dir, with a dispatch record when an owner is given
  mkdir -p "$home8r/streamjson/$1"
  printf 'execution-backends:4\n' >"$home8r/streamjson/$1/scope"
  printf '%s\n' "$sid" >"$home8r/streamjson/$1/session"
  printf 'worker\n' >"$home8r/streamjson/$1/profile"
  [ -z "${2:-}" ] || printf '%s\tx\t%s\tstream-json-persistent\t%s\t-\n' "$1" "$2" "$home8r/streamjson/$1" >"$home8r/dispatch-markers/$1"
}
w='mc-p-worker-0123456789'
mk8r "$w" mission-control:p
printf '%s\n' "$row_text" >"$home8r/mission-control/sessions/$w"
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w" --foreground >"$tmp/o8r1" 2>&1 \
  || fail "c8r: recovering a launcher-registered worker exited non-zero: $(cat "$tmp/o8r1")"
[ "$(cat "$home8r/mission-control/sessions/$w")" = "$row_text" ] \
  || fail "c8r: a recover must leave the worker's launcher row intact"
rm -f "$home8r/mission-control/sessions/$w"
printf '%s\n' "$row_text" >"$home8r/streamjson/$w/launcher-row"
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w" --foreground >/dev/null 2>&1 \
  || fail "c8r: recovering a worker whose row is gone, its launch's copy kept, exited non-zero"
[ "$(cat "$home8r/mission-control/sessions/$w" 2>/dev/null)" = "$row_text" ] \
  || fail "c8r: a recover must restore the launcher row from the copy its launch kept"
w2='mc-p-worker-9876543210'
mk8r "$w2" mission-control:p
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w2" --foreground >"$tmp/o8r" 2>&1
[ $? -eq 3 ] || fail "c8r: a launcher worker with no row and no copy must be refused (exit 3)"
[ ! -s "$rec8r/argv" ] || fail "c8r: the refused recover must never spawn the worker"
grep -q 'no launcher registry row' "$tmp/o8r" || fail "c8r: the refusal must name its reason: $(cat "$tmp/o8r")"
[ ! -e "$home8r/mission-control/sessions/$w2" ] || fail "c8r: a refused recover must write no row"
w4='mc-p-worker-5555555555'
mk8r "$w4" mission-control:p
printf 'mc-p-orchestrator-0123456789\n' >"$home8r/streamjson/$w4/parent"
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w4" --foreground >"$tmp/o8r4" 2>&1 \
  || fail "c8r: a worker a program's session dispatched, its row never written, must still recover: $(cat "$tmp/o8r4")"
[ -s "$rec8r/argv" ] || fail "c8r: the recover of a dispatched worker never spawned it"
[ ! -e "$home8r/mission-control/sessions/$w4" ] || fail "c8r: a recover must not invent a row for a dispatched worker"
w5='mc-p-worker-6666666666'
mk8r "$w5" mission-control:p
printf 'mc-p-orchestrator-0123456789\n' >"$home8r/streamjson/$w5/parent"
printf 'mission-control:%s\n' "$w5" >"$home8r/streamjson/$w5/tier_unit"
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w5" --foreground >"$tmp/o8r5" 2>&1
[ $? -eq 3 ] || fail "c8r: a launcher's own worker with no row and no copy must be refused even when it records a parent"
grep -q 'no launcher registry row' "$tmp/o8r5" || fail "c8r: the refusal of a launcher's own worker must name its reason: $(cat "$tmp/o8r5")"
[ ! -s "$rec8r/argv" ] || fail "c8r: the refused recover of a launcher's own worker spawned it"
w3=sjw8r-plain
mk8r "$w3" tower-abc
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w3" --foreground >/dev/null 2>&1 \
  || fail "c8r: a worker the launcher never launched must still recover"
[ ! -e "$home8r/mission-control/sessions/$w3" ] || fail "c8r: a recover must not invent a row for a worker the launcher never launched"
echo "ok: c8r a recover keeps, restores or refuses on the launcher's registry row"

# ---------------------------------------------------------------------------
# c10: hostile inputs are refused before any path use.
# ---------------------------------------------------------------------------
home="$tmp/h10"
rec="$tmp/r10"
mkdir -p "$rec"
# The prompt the refused launch names, so its handle is the only thing wrong.
printf 'data\n' >"$tmp/prompt9"
senv "$home" "$rec" -- launch '../escape' scope:1 --prompt-file "$tmp/prompt9" \
  >/dev/null 2>&1
[ $? -eq 2 ] || fail "c10: a traversal worker handle must be refused"
senv "$home" "$rec" -- status 'a;b' >/dev/null 2>&1
[ $? -eq 2 ] || fail "c10: a metacharacter worker handle must be refused"
senv "$home" "$rec" -- answer sjw1 '../../etc/passwd' --allow >/dev/null 2>&1
[ $? -eq 2 ] || fail "c10: a traversal request id must be refused"
senv "$home" "$rec" -- alarm-scan --now 'evil' >/dev/null 2>&1
[ $? -eq 2 ] || fail "c10: a non-numeric --now must be refused"
senv "$home" "$rec" -- launch sjw10 --resume-session '../../etc' >/dev/null 2>&1
[ $? -eq 2 ] || fail "c10: an out-of-grammar --resume-session id must be refused"
# A multi-line response file would inject extra frames into the worker's
# stdin protocol: refused fail-closed before any delivery attempt.
printf '{"behavior":"allow"}\ninjected-frame\n' >"$tmp/multiline-resp"
home5="$tmp/h5"
rec5="$tmp/r5"
senv "$home5" "$rec5" -- answer sjw5 "$req_perm" --response-file "$tmp/multiline-resp" \
  >/dev/null 2>&1
[ $? -eq 2 ] || fail "c10: a multi-line --response-file must be refused (exit 2)"
# A bare-zero numeric would turn `kill -0 "$pid"` into a process-group probe
# (false-alive liveness): valid_posnum refuses 0 at every numeric ingress.
senv "$home" "$rec" -- alarm-scan --now 0 >/dev/null 2>&1
[ $? -eq 2 ] || fail "c10: a zero --now must be refused (exit 2)"
senv "$home" "$rec" -- alarm-scan --threshold 0 >/dev/null 2>&1
[ $? -eq 2 ] || fail "c10: a zero --threshold must be refused (exit 2)"
# An empty response file would emit '"response":' with no value (an invalid
# frame on the worker's stdin): refused before any delivery attempt.
: >"$tmp/empty-resp"
senv "$home5" "$rec5" -- answer sjw5 "$req_perm" --response-file "$tmp/empty-resp" \
  >/dev/null 2>&1
[ $? -eq 2 ] || fail "c10: an empty --response-file must be refused (exit 2)"
# An oversize response body must be refused whole, never silently truncated
# into a partial (invalid) JSON frame.
awk 'BEGIN { printf "{\"behavior\":\"allow\",\"k\":\""; for (i = 0; i < 70000; i++) printf "x"; printf "\"}" }' \
  >"$tmp/big-resp"
senv "$home5" "$rec5" -- answer sjw5 "$req_perm" --response-file "$tmp/big-resp" \
  >/dev/null 2>&1
[ $? -eq 2 ] || fail "c10: an oversize --response-file must be refused (exit 2)"
echo "ok: c10 hostile handles, ids, zero numerics, and malformed response bodies are refused (REQ-A1.9 discipline)"

assert_nothing_left_running

echo "all fleet-streamjson tests passed"
