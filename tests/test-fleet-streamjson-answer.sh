#!/bin/bash
# Tests for scripts/fleet-streamjson.sh: what an operator or tower sends a
# worker (REQ-A1.9, REQ-E1.4). A recorded answer is delivered as the
# control_response to the pending request; an undeliverable one surfaces a
# visible attention item, never a silent drop or re-application. A steer
# settles nothing. Hostile handles, ids, numbers and response bodies are refused.
#
# Companions: tests/test-fleet-streamjson.sh and
# tests/test-fleet-streamjson-steer.sh.
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-streamjson-fixture.sh
. "$here/lib/fleet-streamjson-fixture.sh" || exit 1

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
# (c) dead channel: a worker that completed but still carries a pending row;
#     the answer becomes undeliverable and says so.
home1="$tmp/h1"
rec1="$tmp/r1"
run_ended_pending "$home1" "$rec1" sjw1 || fail "c6c: foreground launch exited non-zero"
senv "$home1" "$rec1" -- answer sjw1 "$req_perm" --allow >/dev/null 2>&1
[ $? -eq 3 ] || fail "c6c: a dead channel should be a semantic refusal (exit 3)"
grep -q "^$req_perm$tab.*${tab}undeliverable" "$home1/streamjson/sjw1/journal" \
  || fail "c6c: the journal row should be marked undeliverable"
aenv "$home1" queue | grep -q "undeliverable answer" \
  || fail "c6c: the dead-channel failure must surface as an attention item"
echo "ok: c6 undeliverable answers surface visibly, never silently (REQ-E1.4)"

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

echo "all fleet-streamjson answer tests passed"
