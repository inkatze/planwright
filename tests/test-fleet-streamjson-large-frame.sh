#!/bin/bash
# Tests for frames larger than a macOS named pipe holds (8192 bytes), and for a
# worker that stops reading part-way through one. Each case's banner states
# what it checks.
#
# The fault behind them: on macOS a single write larger than the pipe's free
# space puts its first part in the pipe without waking a reader asleep in
# kqueue or poll, as the CLI is, so neither side ever moves again. The reader
# here sleeps the same way. A `cat` or a select(2) reader wakes regardless and
# would pass against the broken writer.
#
# What a Linux run cannot show: its pipes wake the reader on any write, so l1
# and l2 pass there with the old single write too. They still prove that a
# large frame arrives whole; only a macOS run proves the lost wake-up is gone.
# l3's launch message arrives with the old write on macOS as well, the reader
# coming to a pipe already full; the steer suite's s4 is what holds its writer.
#
# Runs standalone under /bin/bash (bash 3.2).
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-streamjson-fixture.sh
. "$here/lib/fleet-streamjson-fixture.sh" || exit 1
# shellcheck source=tests/lib/fleet-streamjson-pipe.sh
. "$here/lib/fleet-streamjson-pipe.sh" || exit 1

printf 'fleet_input_write_timeout_seconds: 1\n' >"$tmp/local1.yml"
knob="PLANWRIGHT_LOCAL_CONFIG=$tmp/local1.yml"
printf 'fleet_input_write_timeout_seconds: 20\n' >"$tmp/local20.yml"
knob20="PLANWRIGHT_LOCAL_CONFIG=$tmp/local20.yml"
cut2='PLANWRIGHT_STREAMJSON_FRAME_BOUND=2'
req_two='aaaa1111-bbbb-cccc-dddd-eeee00000003'

# Run, not only found: a macOS host may have a python3 that is a stub.
sleeper=none
! python3 -c 'import select' >/dev/null 2>&1 || sleeper=python3

# big_line <id> <bytes> — a Write request whose content is <bytes> long.
big_line() {
  bl_body=$(head -c "$2" /dev/zero | tr '\0' b)
  printf '{"type":"control_request","request_id":"%s","request":{"subtype":"can_use_tool","tool_name":"Write","input":{"file_path":"/x/y.txt","content":"%s"},"tool_use_id":"t1"}}' \
    "$1" "$bl_body"
}

# The CLI's kind of reader: asleep in kqueue where the host has it, else in
# poll, one non-blocking read per wake. It stops after <lines> lines, at
# end-of-file, or after two minutes.
cat >"$tmp/sleeper.py" <<'PY'
import os, select, sys, time

path, out, lines = sys.argv[1], sys.argv[2], int(sys.argv[3])
fd = 0 if path == "-" else os.open(path, os.O_RDONLY)
os.set_blocking(fd, False)
end = time.time() + 120
if hasattr(select, "kqueue"):
    kq = select.kqueue()
    kq.control([select.kevent(fd, select.KQ_FILTER_READ, select.KQ_EV_ADD)], 0, 0)
    wait = lambda: kq.control(None, 1, max(0, end - time.time()))
else:
    p = select.poll()
    p.register(fd, select.POLLIN)
    wait = lambda: p.poll(max(0, end - time.time()) * 1000)
seen = 0
with open(out, "ab", 0) as o:
    while seen < lines and time.time() < end:
        if not wait():
            continue
        try:
            b = os.read(fd, 65536)
        except BlockingIOError:
            continue
        if not b:
            break
        o.write(b)
        seen += b.count(b"\n")
PY

# start_sleeper <fifo> <out> <lines> — that reader, asleep on the pipe before
# anything is written; its pid in reader_pid.
start_sleeper() {
  : >"$2"
  python3 "$tmp/sleeper.py" "$1" "$2" "$3" 8>&- &
  reader_pid=$!
  hold_writer "$1"
  sleep 1
}

# start_quiet <fifo> <out> <flag> — a reader that holds the pipe open and reads
# nothing until <flag> exists, then drains it; its pid in reader_pid.
start_quiet() {
  # shellcheck disable=SC2016 # the child shell expands it
  sh -c 'while [ ! -e "$1" ]; do sleep 0.2; done; exec cat' _ "$3" <"$1" >"$2" 8>&- &
  reader_pid=$!
  hold_writer "$1"
}

# whole_lines <file> <n> — the file is exactly <n> lines, each one JSON object.
whole_lines() {
  [ "$(wc -l <"$1" | tr -d ' ')" = "$2" ] && [ "$(jq -c 'type' <"$1" 2>/dev/null | grep -c '"object"')" = "$2" ]
}

# store_says <home> <text> — an attention record holds the text. Regular files
# only: a recursive grep would open the worker's pipe and block on it.
store_says() {
  find "$1" -type f ! -name 'req-*' -exec grep -l -- "$2" {} + >"$tmp/store.hits" 2>&1
}

skip_reader() {
  echo "skip: $1 needs python3 for a reader that sleeps in kqueue or poll, and this host has none that runs"
}

# ---------------------------------------------------------------------------
# l1: an approval larger than the pipe reaches a reader asleep on it, whole.
# ---------------------------------------------------------------------------
if [ "$sleeper" != none ]; then
  for l1_n in 8200 10101 100000; do
    home="$tmp/h1-$l1_n"
    w=$(stub_worker "$home" sjl1 "$(big_line "$req_perm" "$l1_n")")
    start_sleeper "$w/in.fifo" "$tmp/l1.got" 1
    bounded "$tmp/l1.out" "$tmp/l1.err" senv "$home" "$tmp" "$knob" -- answer sjl1 "$req_perm" --allow
    [ "$bounded_rc" != hung ] || fail "l1: an approval of $l1_n bytes hung: the reader got $(wc -c <"$tmp/l1.got" | tr -d ' ') bytes"
    [ "$bounded_rc" = 0 ] || fail "l1: an approval of $l1_n bytes must land, got $bounded_rc: $(cat "$tmp/l1.err")"
    wait "$reader_pid"
    release_writer
    whole_lines "$tmp/l1.got" 1 || fail "l1: the approval of $l1_n bytes did not arrive as one whole frame"
    [ "$(jq -r '.response.response.updatedInput.content | length' <"$tmp/l1.got")" = "$l1_n" ] \
      || fail "l1: the approval of $l1_n bytes did not carry the whole input"
    [ "$(journal_reads "$w")" = answered ] || fail "l1: the request must read answered"
  done
  echo "ok: l1 an approval larger than the pipe reaches a sleeping reader whole"
else
  skip_reader l1
fi

# ---------------------------------------------------------------------------
# l2: so does a steer.
# ---------------------------------------------------------------------------
if [ "$sleeper" != none ]; then
  home="$tmp/h2"
  w=$(stub_worker "$home" sjl2)
  head -c 40000 /dev/zero | tr '\0' s >"$tmp/l2.msg"
  start_sleeper "$w/in.fifo" "$tmp/l2.got" 1
  bounded "$tmp/l2.out" "$tmp/l2.err" senv "$home" "$tmp" "$knob" -- steer sjl2 --message-file "$tmp/l2.msg"
  [ "$bounded_rc" = 0 ] || fail "l2: a 40000-byte steer must land, got $bounded_rc: $(cat "$tmp/l2.err")"
  wait "$reader_pid"
  release_writer
  whole_lines "$tmp/l2.got" 1 || fail "l2: the steer did not arrive as one whole frame"
  echo "ok: l2 a steer larger than the pipe reaches a sleeping reader whole"
else
  skip_reader l2
fi

# ---------------------------------------------------------------------------
# l3: so does the launch message, and a steer sent while it is still going out
#     waits for it: the worker, slow to start, reads the launch message whole,
#     then the steer whole. The wait's record is gone once the message is out.
# ---------------------------------------------------------------------------
if [ "$sleeper" != none ]; then
  home="$tmp/h3"
  rec="$tmp/r3"
  mkdir -p "$rec"
  # This worker looks at its input only once the steer holds the journal lock,
  # so the steer is there while the launch message is still going out.
  cat >"$tmp/bin/slow-claude" <<EOF
#!/bin/sh
while [ ! -e "\$SHIM_RECORD_DIR/go" ]; do sleep 0.2; done
python3 "$tmp/sleeper.py" - "\$SHIM_RECORD_DIR/got" 2
printf '%s\n' '$line_init' '$line_result'
EOF
  chmod +x "$tmp/bin/slow-claude"
  head -c 100000 /dev/zero | tr '\0' p >"$tmp/l3.prompt"
  : >"$rec/got"
  senv "$home" "$rec" PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/slow-claude" -- \
    launch sjl3 execution-backends:4 --prompt-file "$tmp/l3.prompt" --foreground >"$tmp/l3.launch" 2>&1 &
  l3_launch=$!
  w="$home/streamjson/sjl3"
  poll_until --deadline 30 --what 'the worker to be recorded' -- test -s "$w/worker.pid" || fail "l3: the worker never started"
  [ -e "$w/.init.sending" ] || fail "l3: a launch message still going out must be on record"
  printf 'after the launch message\n' >"$tmp/l3.msg"
  (
    poll_until --deadline 30 --what 'the steer to hold the lock' -- lock_held "$w" && : >"$rec/go"
  ) &
  l3_go=$!
  bounded "$tmp/l3.out" "$tmp/l3.err" senv "$home" "$rec" "$knob20" -- steer sjl3 --message-file "$tmp/l3.msg"
  [ "$bounded_rc" = 0 ] \
    || fail "l3: a steer during the launch must land after the launch message, got $bounded_rc: $(cat "$tmp/l3.err"); the worker read $(wc -c <"$rec/got" | tr -d ' ') bytes"
  wait "$l3_go" || fail "l3: the steer never took the journal lock"
  poll_until --deadline 30 --what 'the launch to end' -- sh -c "! kill -0 $l3_launch 2>/dev/null" || fail "l3: the launch never ended"
  wait "$l3_launch" || fail "l3: the launch exited non-zero: $(cat "$tmp/l3.launch")"
  whole_lines "$rec/got" 2 || fail "l3: the worker must read two whole frames"
  [ "$(head -n 1 "$rec/got" | jq -r '.message.content[0].text | length')" -ge 100000 ] || fail "l3: the launch message must come first, whole"
  tail -n 1 "$rec/got" | jq -e '.message.content[0].text | endswith("after the launch message")' >"$tmp/l3.jq" 2>&1 \
    || fail "l3: the steer must follow the launch message whole"
  [ ! -e "$w/.init.sending" ] || fail "l3: the record must go once the launch message is out"
  echo "ok: l3 a large launch message arrives whole, and a steer sent meanwhile waits for it"
else
  skip_reader l3
fi

# ---------------------------------------------------------------------------
# l4: a worker that holds its input open but stops reading ends an answer
#     within the bound: exit 3, the request undeliverable, the lock free, the
#     message saying the frame may be half written and naming the way back.
# l5: from then on nothing more is written to that worker, and `status` and
#     `pending` show why.
# ---------------------------------------------------------------------------
home="$tmp/h4"
w=$(stub_worker "$home" sjl4 "$(big_line "$req_perm" 100000)")
# Longer than an attention item may be, so the item cannot depend on it, and
# with a quote, which the command the message names must carry.
l4_dirs=$(head -c 500 /dev/zero | tr '\0' d)
l4_cwd="/x/the crew's tree/$l4_dirs"
l4_quoted="'/x/the crew'\\''s tree/$l4_dirs'"
printf '%s\n' "$l4_cwd" >"$w/cwd"
start_quiet "$w/in.fifo" "$tmp/l4.got" "$tmp/l4.go"
# An override that stopped reaching the 60s default would read as hung here.
bounded "$tmp/l4.out" "$tmp/l4.err" senv "$home" "$tmp" "$knob" "$cut2" -- answer sjl4 "$req_perm" --allow
[ "$bounded_rc" != hung ] || fail "l4: an answer to a worker that stopped reading hung"
[ "$bounded_rc" = 3 ] || fail "l4: a frame cut short must exit 3, got $bounded_rc: $(cat "$tmp/l4.err")"
lock_free "$w" || fail "l4: the journal lock must be free after the bound"
no_marker_left "$w" || fail "l4: the cut send left its open marker"
[ "$(journal_reads "$w")" = undeliverable ] || fail "l4: the request must read undeliverable, got: $(journal_reads "$w")"
{ grep -q 'sjl4' "$tmp/l4.err" && grep -q 'half written' "$tmp/l4.err"; } \
  || fail "l4: the message must name the worker and the half-written frame, got: $(cat "$tmp/l4.err")"
{ grep -q 'fleet-streamjson.sh stop sjl4' "$tmp/l4.err" && grep -qF "fleet-streamjson.sh recover sjl4 --cwd $l4_quoted" "$tmp/l4.err"; } \
  || fail "l4: the message must name stop and recover, got: $(cat "$tmp/l4.err")"
! grep -q 'Killed' "$tmp/l4.err" || fail "l4: the cut writer must leave no shell 'Killed' line"
store_says "$home" 'half written.*stop, then recover' || fail "l4: the attention item must say the frame may be half written and how to go on"
[ -e "$w/input-cut" ] || fail "l4: the cut must be on record"
echo "ok: l4 an answer to a worker that stopped reading ends within the bound with a clear verdict"

printf '%s\tpermission\t1700000001\tpending\n' "$req_two" >>"$w/journal"
big_line "$req_two" 10 >"$w/req-$req_two.json"
printf 'are you there\n' >"$tmp/l5.msg"
for l5_verb in answer steer; do
  case $l5_verb in
    answer) set -- answer sjl4 "$req_two" --allow ;;
    steer) set -- steer sjl4 --message-file "$tmp/l5.msg" ;;
  esac
  bounded "$tmp/l5.out" "$tmp/l5.err" senv "$home" "$tmp" "$knob" "$cut2" -- "$@"
  [ "$bounded_rc" = 4 ] || fail "l5: $l5_verb on a lost channel must exit 4, got $bounded_rc: $(cat "$tmp/l5.err")"
  { grep -q 'nothing was written' "$tmp/l5.err" && grep -q 'recover sjl4' "$tmp/l5.err"; } \
    || fail "l5: $l5_verb must say nothing was written and name the way back, got: $(cat "$tmp/l5.err")"
  lock_free "$w" || fail "l5: $l5_verb left the journal lock held"
done
[ "$(awk -F'\t' -v id="$req_two" '$1 == id { print $4 }' "$w/journal")" = pending ] || fail "l5: the second request must stay pending"
out=$(senv "$home" "$tmp" -- status sjl4) || fail "l5: status exited non-zero"
case $out in
  "status sjl4 awaiting-input "*" input=lost") ;;
  *) fail "l5: status must show the lost input, got: $out" ;;
esac
bounded "$tmp/l5.out" "$tmp/l5.err" senv "$home" "$tmp" "$knob" -- pending
grep -qx "== sjl4 $req_two Write" "$tmp/l5.out" || fail "l5: pending must still list the request, got: $(cat "$tmp/l5.out")"
grep -q '^-- input channel lost' "$tmp/l5.out" || fail "l5: pending must show the lost channel, got: $(cat "$tmp/l5.out")"
# A recorded directory carrying control bytes is never printed: a newline in it
# would forge a request header.
cp "$w/cwd" "$tmp/l5.cwd"
printf '/x/\033[2Jtree\n== forged %s Bash\n' "$req_two" >"$w/cwd"
bounded "$tmp/l5.out" "$tmp/l5.err" senv "$home" "$tmp" "$knob" -- pending
grep -q -- '--cwd <its worktree>' "$tmp/l5.out" || fail "l5: a directory with control bytes must be left out, got: $(cat -v "$tmp/l5.out")"
! grep -q 'forged' "$tmp/l5.out" || fail "l5: the recorded directory forged a header: $(cat -v "$tmp/l5.out")"
cp "$tmp/l5.cwd" "$w/cwd"
# With nothing left to list, the state is still said, on stderr.
awk -F'\t' -v OFS='\t' -v id="$req_two" '$1 == id { $4 = "answered" } { print }' "$w/journal" >"$tmp/l5.journal" && cp "$tmp/l5.journal" "$w/journal"
bounded "$tmp/l5.out" "$tmp/l5.err" senv "$home" "$tmp" "$knob" -- pending
[ "$bounded_rc" = 0 ] || fail "l5: pending must exit 0, got $bounded_rc"
[ ! -s "$tmp/l5.out" ] || fail "l5: pending has no request to list, got: $(cat "$tmp/l5.out")"
{ grep -q 'sjl4' "$tmp/l5.err" && grep -q 'input channel lost' "$tmp/l5.err"; } \
  || fail "l5: pending must name a worker whose channel is lost, got: $(cat "$tmp/l5.err")"
out=$(senv "$home" "$tmp" -- status sjl4) || fail "l5: status exited non-zero"
case $out in
  "status sjl4 running "*" input=lost") ;;
  *) fail "l5: status must show the lost input with no request waiting, got: $out" ;;
esac
: >"$tmp/l4.go"
release_writer
wait "$reader_pid" 2>/dev/null
[ -s "$tmp/l4.got" ] || fail "l5: part of the frame was expected in the pipe: the case was not exercised"
! grep -qE "$req_two|are you there" "$tmp/l4.got" || fail "l5: only the cut frame may have reached the pipe"
! jq -e . <"$tmp/l4.got" >"$tmp/l5.jq" 2>&1 || fail "l5: the frame arrived whole: the case was not exercised"
echo "ok: l5 a lost channel takes nothing more, and status and pending show it"

# ---------------------------------------------------------------------------
# l6: a steer cut short says so too, keeps no receipt and puts the previous
#     turn's result back, which status then shows with the lost input.
# ---------------------------------------------------------------------------
home="$tmp/h6"
w=$(stub_worker "$home" sjl6)
printf 'result\tsuccess\t1700000000\tfalse\n' >"$w/result"
printf '%s\tpermission\t1700000000\tanswered\t1700000001\n' "$req_perm" >"$w/journal"
head -c 65000 /dev/zero | tr '\0' s >"$tmp/l6.msg"
start_quiet "$w/in.fifo" "$tmp/l6.got" "$tmp/l6.go"
# Linux pipes hold 64 KiB, so some of that is taken first.
head -c 8000 /dev/zero | tr '\0' ' ' >&8
bounded "$tmp/l6.out" "$tmp/l6.err" senv "$home" "$tmp" "$knob" "$cut2" -- steer sjl6 --message-file "$tmp/l6.msg"
[ "$bounded_rc" = 3 ] || fail "l6: a steer cut short must exit 3, got $bounded_rc: $(cat "$tmp/l6.err")"
{ grep -q 'half written' "$tmp/l6.err" && grep -q 'recover sjl6' "$tmp/l6.err"; } \
  || fail "l6: the steer must say the frame may be half written and name the way back, got: $(cat "$tmp/l6.err")"
[ ! -e "$w/steers" ] || fail "l6: a steer cut short must leave no receipt"
out=$(senv "$home" "$tmp" -- status sjl6) || fail "l6: status exited non-zero"
[ "$out" = 'status sjl6 completed result=success input=lost' ] || fail "l6: status must show the result and the lost input, got: $out"
printf 'result\terror_during_execution\t1700000000\ttrue\n' >"$w/result"
out=$(senv "$home" "$tmp" -- status sjl6) || fail "l6: status exited non-zero"
case $out in
  "status sjl6 ended "*" input=lost") ;;
  *) fail "l6: status must show the lost input on an errored turn, got: $out" ;;
esac
lock_free "$w" || fail "l6: the journal lock was left held"
: >"$tmp/l6.go"
release_writer
wait "$reader_pid" 2>/dev/null
echo "ok: l6 a steer to a worker that stopped reading ends within the bound with a clear verdict"

# ---------------------------------------------------------------------------
# l7: a signal mid-frame does not lift the bound, nor does a second one: the
#     verb still ends, on the signal's code, with the cut recorded.
# ---------------------------------------------------------------------------
cut5='PLANWRIGHT_STREAMJSON_FRAME_BOUND=5'
for l7_sig in TERM HUP; do
  home="$tmp/h7-$l7_sig"
  w=$(stub_worker "$home" sjl7 "$(big_line "$req_perm" 100000)")
  start_quiet "$w/in.fifo" "$tmp/l7.got" "$tmp/l7.go-$l7_sig"
  spawn_verb "l7-$l7_sig" "$home" "$tmp" "$knob" "$cut5" -- answer sjl7 "$req_perm" --allow
  poll_until --deadline 30 --what 'the writer to claim the frame' -- marker_there "$w" .w || fail "l7: the frame never began"
  kill -"$l7_sig" -- "-$verb_job" 2>/dev/null
  sleep 1
  kill -"$l7_sig" -- "-$verb_job" 2>/dev/null
  await_verb "l7-$l7_sig"
  case $l7_sig in TERM) l7_want=143 ;; HUP) l7_want=129 ;; esac
  [ "$exit_rc" = "$l7_want" ] || fail "l7: the $l7_sig-signalled answer must exit $l7_want, got $exit_rc: $(cat "$tmp/l7-$l7_sig.err")"
  [ -e "$w/input-cut" ] || fail "l7: the cut after $l7_sig must be on record"
  [ "$(journal_reads "$w")" = undeliverable ] || fail "l7: the request must read undeliverable, got: $(journal_reads "$w")"
  lock_free "$w" || fail "l7: the journal lock was left held"
  no_marker_left "$w" || fail "l7: the cut send left its open marker"
  : >"$tmp/l7.go-$l7_sig"
  release_writer
  wait "$reader_pid" 2>/dev/null
done
echo "ok: l7 a signal mid-frame leaves the bound in force"

# ---------------------------------------------------------------------------
# l12: a signal once the frame is out, whether or not one came before it,
#      leaves the answer recorded and the channel good.
# l13: a send killed outright mid-frame leaves no verdict, only its claim. The
#      next one takes that for a cut: exit 4, nothing written, the request
#      pending.
# l14: a signal while a cut is being recorded does not lose the record.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/l12bin"
# The commands that settle a send hold on once, so a signal to the group lands
# on them: rm as it clears the claim, mv as it records the cut.
for l12_c in rm mv; do
  case $l12_c in rm) l12_on='*/.frame.send.*.w*' ;; mv) l12_on='*/input-cut' ;; esac
  cat >"$tmp/l12bin/$l12_c" <<EOF
#!/bin/sh
case "\$*" in
  $l12_on)
    if [ ! -e "\$L12_HELD" ]; then
      : >"\$L12_HELD"
      sleep 2
    fi
    ;;
esac
exec $(command -v "$l12_c") "\$@"
EOF
  chmod +x "$tmp/l12bin/$l12_c"
done
for l12_case in second only; do
  home="$tmp/h12-$l12_case"
  held="$tmp/l12.held-$l12_case"
  w=$(stub_worker "$home" sjl12 "$(big_line "$req_perm" 100000)")
  start_quiet "$w/in.fifo" "$tmp/l12.got" "$tmp/l12.go-$l12_case"
  spawn_verb "l12-$l12_case" "$home" "$tmp" "$knob20" "PATH=$tmp/l12bin:$PATH" "L12_HELD=$held" -- \
    answer sjl12 "$req_perm" --allow
  poll_until --deadline 30 --what 'the writer to claim the frame' -- marker_there "$w" .w || fail "l12: the frame never began"
  if [ "$l12_case" = second ]; then
    kill -TERM -- "-$verb_job" 2>/dev/null
    sleep 1
  fi
  : >"$tmp/l12.go-$l12_case"
  poll_until --deadline 30 --what 'the send to clear its claim' -- test -e "$held" || fail "l12: the send never reached its cleanup"
  kill -TERM -- "-$verb_job" 2>/dev/null
  await_verb "l12-$l12_case"
  release_writer
  wait "$reader_pid" 2>/dev/null
  whole_lines "$tmp/l12.got" 1 || fail "l12: the frame did not arrive whole: the case was not exercised"
  [ "$(journal_reads "$w")" = answered ] \
    || fail "l12: a delivered answer must read answered ($l12_case signal), got: $(journal_reads "$w"): $(cat "$tmp/l12-$l12_case.err")"
  no_marker_left "$w" || fail "l12: a claim left behind would read as a cut ($l12_case signal)"
  [ ! -e "$w/input-cut" ] || fail "l12: a delivered frame is no cut"
done
echo "ok: l12 a signal after the frame is out leaves the answer recorded and the channel good"

home="$tmp/h13"
w=$(stub_worker "$home" sjl13 "$(big_line "$req_perm" 100000)")
start_quiet "$w/in.fifo" "$tmp/l13.got" "$tmp/l13.go"
spawn_verb l13 "$home" "$tmp" "$knob20" -- answer sjl13 "$req_perm" --allow
poll_until --deadline 30 --what 'the writer to claim the frame' -- marker_there "$w" .w || fail "l13: the frame never began"
# Until the first writes are in the pipe, a kill would leave nothing there.
sleep 1
kill -KILL -- "-$verb_job" 2>/dev/null
wait "$verb_job" 2>/dev/null
[ ! -e "$w/input-cut" ] || fail "l13: the killed send recorded its cut: the case was not exercised"
bounded "$tmp/l13.out" "$tmp/l13.err" senv "$home" "$tmp" "$knob" -- answer sjl13 "$req_perm" --allow
[ "$bounded_rc" = 4 ] || fail "l13: an answer after a send killed mid-frame must exit 4, got $bounded_rc: $(cat "$tmp/l13.err")"
grep -q 'nothing was written' "$tmp/l13.err" || fail "l13: the message must say nothing was written, got: $(cat "$tmp/l13.err")"
[ -e "$w/input-cut" ] || fail "l13: the cut must be on record from then on"
[ "$(journal_reads "$w")" = pending ] || fail "l13: the request must stay pending, got: $(journal_reads "$w")"
no_marker_left "$w" || fail "l13: the killed send's claim must not stay"
lock_free "$w" || fail "l13: the journal lock was left held"
: >"$tmp/l13.go"
release_writer
wait "$reader_pid" 2>/dev/null
[ -s "$tmp/l13.got" ] || fail "l13: part of the frame was expected in the pipe: the case was not exercised"
[ "$(wc -l <"$tmp/l13.got" | tr -d ' ')" = 0 ] || fail "l13: a second frame ran into the half-written one"
echo "ok: l13 a send killed outright mid-frame counts as cut"

home="$tmp/h14"
held="$tmp/l14.held"
w=$(stub_worker "$home" sjl14 "$(big_line "$req_perm" 100000)")
start_quiet "$w/in.fifo" "$tmp/l14.got" "$tmp/l14.go"
spawn_verb l14 "$home" "$tmp" "$knob" "$cut2" "PATH=$tmp/l12bin:$PATH" "L12_HELD=$held" -- answer sjl14 "$req_perm" --allow
poll_until --deadline 30 --what 'the send to record the cut' -- test -e "$held" || fail "l14: the send never recorded its cut"
kill -TERM -- "-$verb_job" 2>/dev/null
await_verb l14
[ -e "$w/input-cut" ] || fail "l14: a signal lost the record of the cut"
[ "$(journal_reads "$w")" = undeliverable ] || fail "l14: the request must read undeliverable, got: $(journal_reads "$w")"
: >"$tmp/l14.go"
release_writer
wait "$reader_pid" 2>/dev/null
echo "ok: l14 a signal while a cut is recorded does not lose it"

# ---------------------------------------------------------------------------
# l15: ^C mid-frame does not cut the frame, whose text holds multi-byte
#      characters across the write boundaries: it finishes, and the request
#      reads answered. Only a macOS run shows the fault this guards against, a
#      writer whose program takes SIGINT back from a caller that ignores it.
# ---------------------------------------------------------------------------
home="$tmp/h15"
w=$(stub_worker "$home" sjl15 "$(big_line "$req_perm" 99999 | sed 's/bbb/bé/g')")
start_quiet "$w/in.fifo" "$tmp/l15.got" "$tmp/l15.go"
spawn_verb l15 "$home" "$tmp" "$knob20" -- answer sjl15 "$req_perm" --allow
poll_until --deadline 30 --what 'the writer to claim the frame' -- marker_there "$w" .w || fail "l15: the frame never began"
# Until the writer's program runs, the signal would only meet the shell.
sleep 1
kill -INT -- "-$verb_job" 2>/dev/null
sleep 1
: >"$tmp/l15.go"
await_verb l15
release_writer
wait "$reader_pid" 2>/dev/null
[ ! -e "$w/input-cut" ] || fail "l15: ^C mid-frame cut the frame at $(wc -c <"$tmp/l15.got" | tr -d ' ') bytes"
[ "$exit_rc" = 130 ] || fail "l15: the interrupted answer must exit 130, got $exit_rc: $(cat "$tmp/l15.err")"
whole_lines "$tmp/l15.got" 1 || fail "l15: the frame did not arrive whole"
[ "$(jq -r '.response.response.updatedInput.content | length' <"$tmp/l15.got")" = 66666 ] || fail "l15: the frame did not carry the whole text"
[ "$(journal_reads "$w")" = answered ] || fail "l15: the request must read answered, got: $(journal_reads "$w")"
echo "ok: l15 ^C mid-frame lets the frame finish"

# ---------------------------------------------------------------------------
# l16: the writer says so when its reader has gone, for a frame of any size: a
#      frame that went nowhere must not read as delivered.
# ---------------------------------------------------------------------------
l16_copy=$(sed -n '/^frame_copy() {$/,/^}$/p' "$SJ")
[ -n "$l16_copy" ] || fail "l16: frame_copy is not where this case reads it from"
for l16_n in 100 100000; do
  big_line "$req_perm" "$l16_n" >"$tmp/l16.frame"
  printf '\n' >>"$tmp/l16.frame"
  mkfifo "$tmp/l16.fifo-$l16_n"
  # Opens the pipe with the writer and is gone before it writes.
  : <"$tmp/l16.fifo-$l16_n" &
  l16_reader=$!
  LC_ALL=C sh -c "$l16_copy"'
    trap "" PIPE
    while kill -0 "$2" 2>/dev/null; do sleep 0.2; done
    frame_copy "$1"' _ "$tmp/l16.frame" "$l16_reader" >"$tmp/l16.fifo-$l16_n"
  l16_rc=$?
  { [ "$l16_rc" -gt 0 ] && [ "$l16_rc" -le 128 ]; } || fail "l16: a frame of $l16_n bytes with no reader left must fail, got $l16_rc"
done
echo "ok: l16 a frame whose reader has gone is reported"

# ---------------------------------------------------------------------------
# l8: a launch message that never goes out ends a waiting answer and steer
#     within the bound: exit 4, nothing written, the request pending.
# l9: a worker started before the record existed has none, only the message
#     file its supervisor keeps, and is answered. So is one a `pending` probe
#     left a claim on: a probe writes nothing, and names its marker apart.
# ---------------------------------------------------------------------------
home="$tmp/h8"
w=$(stub_worker "$home" sjl8)
: >"$w/.init.sending"
start_reader "$w/in.fifo" "$tmp/l8.got"
hold_writer "$w/in.fifo"
for l8_verb in answer steer; do
  case $l8_verb in
    answer) set -- answer sjl8 "$req_perm" --allow ;;
    steer) set -- steer sjl8 --message-file "$tmp/l5.msg" ;;
  esac
  start=$(date +%s)
  bounded "$tmp/l8.out" "$tmp/l8.err" senv "$home" "$tmp" "$knob" -- "$@"
  took=$(($(date +%s) - start))
  # The knob says 1s; its default is 10s.
  [ "$took" -lt 10 ] || fail "l8: $l8_verb waited ${took}s against a bound of 1s"
  [ "$bounded_rc" = 4 ] || fail "l8: $l8_verb must give up on the launch message with exit 4, got $bounded_rc: $(cat "$tmp/l8.err")"
  { grep -q 'launch message' "$tmp/l8.err" && grep -q 'nothing was written' "$tmp/l8.err"; } \
    || fail "l8: $l8_verb must name the launch message and say nothing was written, got: $(cat "$tmp/l8.err")"
  lock_free "$w" || fail "l8: $l8_verb left the journal lock held"
done
[ "$(journal_reads "$w")" = pending ] || fail "l8: the request must stay pending, got: $(journal_reads "$w")"
[ ! -s "$tmp/l8.got" ] || fail "l8: nothing may reach the pipe, got: $(cat "$tmp/l8.got")"
[ ! -e "$w/input-cut" ] || fail "l8: a wait that wrote nothing is no cut"
echo "ok: l8 a send waiting on the launch message gives up within the bound, nothing written"

rm -f "$w/.init.sending"
printf 'old launch message\n' >"$w/.init.AbC123"
mkdir -p "$tmp/l9bin"
cat >"$tmp/l9bin/mktemp" <<EOF
#!/bin/sh
printf '%s\\n' "\$*" >>"$tmp/l9.made"
exec $(command -v mktemp) "\$@"
EOF
chmod +x "$tmp/l9bin/mktemp"
bounded "$tmp/l9.out" "$tmp/l9.err" senv "$home" "$tmp" "$knob" "PATH=$tmp/l9bin:$PATH" -- pending sjl8
{ grep -q '/\.frame\.open\.' "$tmp/l9.made" && ! grep -q '/\.frame\.send\.' "$tmp/l9.made"; } \
  || fail "l9: a probe must name its marker apart from a send's, made: $(cat "$tmp/l9.made")"
: >"$w/.frame.open.AbC123.w"
bounded "$tmp/l9.out" "$tmp/l9.err" senv "$home" "$tmp" "$knob" -- answer sjl8 "$req_perm" --allow
[ "$bounded_rc" = 0 ] || fail "l9: a worker with no launch record must be answered, got $bounded_rc: $(cat "$tmp/l9.err")"
release_writer
wait "$reader_pid" 2>/dev/null
whole_lines "$tmp/l8.got" 1 || fail "l9: the answer did not arrive as one whole frame"
echo "ok: l9 a worker started before the record existed is answered, and a probe's claim is no cut"

# ---------------------------------------------------------------------------
# l10: two sends to one worker never share a frame. The journal lock alone
#      keeps them apart: every answer and steer holds it from before its open
#      until its frame is out or cut. The launch message is the one frame
#      written outside the lock, and l3 and l8 cover the wait for it.
# ---------------------------------------------------------------------------
home="$tmp/h10"
w=$(stub_worker "$home" sjl10 "$(big_line "$req_perm" 100000)")
head -c 40000 /dev/zero | tr '\0' s >"$tmp/l10.msg"
start_quiet "$w/in.fifo" "$tmp/l10.got" "$tmp/l10.go"
spawn_verb l10a "$home" "$tmp" "$knob20" -- answer sjl10 "$req_perm" --allow
l10_job=$verb_job
poll_until --deadline 30 --what 'the answer to begin its frame' -- marker_there "$w" .w || fail "l10: the answer never began"
spawn_verb l10b "$home" "$tmp" "$knob20" -- steer sjl10 --message-file "$tmp/l10.msg"
sleep 1
: >"$tmp/l10.go"
await_verb l10b
[ "$exit_rc" = 0 ] || fail "l10: the steer must land, got $exit_rc: $(cat "$tmp/l10b.err")"
verb_job=$l10_job
await_verb l10a
[ "$exit_rc" = 0 ] || fail "l10: the answer must land, got $exit_rc: $(cat "$tmp/l10a.err")"
release_writer
wait "$reader_pid" 2>/dev/null
whole_lines "$tmp/l10.got" 2 || fail "l10: two sends must arrive as two whole frames"
[ "$(head -n 1 "$tmp/l10.got" | jq -r .type)" = control_response ] || fail "l10: the answer held the lock, so it must come first"
echo "ok: l10 the journal lock keeps two sends out of one frame"

# ---------------------------------------------------------------------------
# l11: the way back the messages name works: a stop leaves the cut on record,
#      which `status` and `pending` then no longer show, the recover of the same
#      session clears it with whatever a killed send left, and the next answer
#      arrives.
# ---------------------------------------------------------------------------
home="$tmp/h11"
rec="$tmp/r11"
mkdir -p "$rec"
{
  printf '%s\n' "$line_init"
  big_line "$req_perm" 100000
  printf '\n'
} >"$tmp/l11.ev"
printf 'go\n' >"$tmp/l11.prompt"
senv "$home" "$rec" SHIM_EVENTS="$tmp/l11.ev" SHIM_HOLD=600 -- \
  launch sjl11 execution-backends:4 --prompt-file "$tmp/l11.prompt" >"$tmp/l11.launch" 2>&1 \
  || fail "l11: the launch failed: $(cat "$tmp/l11.launch")"
w="$home/streamjson/sjl11"
poll_until --what 'the request to be journaled' -- grep -q "^$req_perm$tab" "$w/journal" || fail "l11: the request never arrived"
bounded "$tmp/l11.out" "$tmp/l11.err" senv "$home" "$rec" "$knob" "$cut2" -- answer sjl11 "$req_perm" --allow
[ "$bounded_rc" = 3 ] || fail "l11: the answer must be cut, got $bounded_rc: $(cat "$tmp/l11.err")"
senv "$home" "$rec" -- stop sjl11 --grace 2 >"$tmp/l11.stop" 2>&1 || fail "l11: the stop failed: $(cat "$tmp/l11.stop")"
[ -e "$w/input-cut" ] || fail "l11: a stop starts no worker, so the cut must stay on record"
out=$(senv "$home" "$rec" -- status sjl11) || fail "l11: status exited non-zero"
case $out in *input=lost*) fail "l11: a stopped worker has no input to lose, got: $out" ;; esac
bounded "$tmp/l11.out" "$tmp/l11.err" senv "$home" "$rec" "$knob" -- pending
! cat "$tmp/l11.out" "$tmp/l11.err" | grep -q 'input channel lost' \
  || fail "l11: pending must not warn about a stopped worker, got: $(cat "$tmp/l11.out" "$tmp/l11.err")"
: >"$w/.frame.send.AbC123.w"
printf '%s\n' "$line_perm" >"$tmp/l11.ev2"
senv "$home" "$rec" SHIM_READ_FIRST=0 SHIM_EVENTS="$tmp/l11.ev2" SHIM_WAIT_RESPONSE=1 SHIM_RESULT_LINE="$line_result" -- \
  recover sjl11 --cwd "$(cat "$w/cwd")" >"$tmp/l11.recover" 2>&1 || fail "l11: the recover failed: $(cat "$tmp/l11.recover")"
grep -q -- "--resume $sid" "$rec/argv" || fail "l11: the recover must resume the same session"
poll_until --what 'the resumed session to ask again' -- grep -q "^$req_perm$tab.*${tab}pending" "$w/journal" \
  || fail "l11: the resumed session's request never came back pending"
[ ! -e "$w/input-cut" ] || fail "l11: a fresh pipe must clear the cut"
bounded "$tmp/l11.out" "$tmp/l11.err" senv "$home" "$rec" "$knob" -- answer sjl11 "$req_perm" --allow
[ "$bounded_rc" = 0 ] || fail "l11: the answer after the recover must land, got $bounded_rc: $(cat "$tmp/l11.err")"
poll_until --what 'the answer to reach the worker' -- grep -q 'control_response' "$rec/stdin" || fail "l11: the answer never reached the worker"
echo "ok: l11 stop, then recover, brings a lost channel back"

assert_nothing_left_running
