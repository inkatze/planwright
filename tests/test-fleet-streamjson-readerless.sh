#!/bin/bash
# Tests for a worker whose input pipe has no reader: the supervisor still holds
# its write end and both recorded processes are alive, but nothing reads the
# pipe, so opening it for writing blocks. Each case's banner states what it
# checks.
#
# Hermetic: stub workers built by hand (no worker is launched), this suite's
# shell standing in for the supervisor and worker pids and holding the pipe's
# write end as a supervisor does. Runs standalone under /bin/bash (bash 3.2).
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-streamjson-fixture.sh
. "$here/lib/fleet-streamjson-fixture.sh" || exit 1
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"

printf 'fleet_input_write_timeout_seconds: 1\n' >"$tmp/local.yml"
knob="PLANWRIGHT_LOCAL_CONFIG=$tmp/local.yml"

# stub_worker <home> <worker> — a worker dir with one pending Write request,
# both pids live, and a capture written since its supervisor started; prints
# the dir.
stub_worker() {
  sw_dir="$1/streamjson/$2"
  mkdir -p "$sw_dir"
  printf '%s\tpermission\t1700000000\tpending\n' "$req_perm" >"$sw_dir/journal"
  printf '%s\n' "$line_perm" >"$sw_dir/req-$req_perm.json"
  live_pids "$sw_dir"
  touch -t 202001010000 "$sw_dir/supervisor.pid" "$sw_dir/worker.pid"
  printf '%s\n%s\n' "$line_init" "$line_perm" >"$sw_dir/events.jsonl"
  mkfifo "$sw_dir/in.fifo" || fail "cannot make the stub's input pipe"
  printf '%s\n' "$sw_dir"
}

# start_reader <fifo> <out> — a reader on the pipe; its pid in reader_pid. The
# path rides argv so the fixture's reap finds a reader a failed case leaves. It
# must not inherit the held write end, or it never reads end-of-file.
start_reader() {
  cat "$1" >"$2" 8>&- &
  reader_pid=$!
}

# hold_writer <fifo> — this shell takes the pipe's write end on fd 8, as a
# supervisor holds fd 3, so a reader never sees end-of-file between frames.
hold_writer() {
  exec 8>"$1"
}
release_writer() {
  exec 8>&-
}

# make_readerless <fifo> — a pipe whose write end is held and whose last reader
# has gone: the state that wedged the answer path.
make_readerless() {
  start_reader "$1" "$tmp/discard"
  hold_writer "$1"
  kill "$reader_pid" 2>/dev/null
  wait "$reader_pid" 2>/dev/null
}

# bounded <out> <err> <args...> — run the verb in the background and fail the
# case rather than hang when it never returns; its exit code in bounded_rc.
bounded() {
  bd_out=$1 bd_err=$2
  shift 2
  "$@" >"$bd_out" 2>"$bd_err" 8>&- &
  bd_pid=$!
  if ! poll_until --deadline 30 --what 'the verb to return' -- sh -c "! kill -0 $bd_pid 2>/dev/null"; then
    kill -9 "$bd_pid" 2>/dev/null
    wait "$bd_pid" 2>/dev/null
    bounded_rc=hung
    return 0
  fi
  wait "$bd_pid"
  bounded_rc=$?
}

lock_free() {
  [ ! -e "$1/journal.lock" ] && [ ! -L "$1/journal.lock" ]
}

journal_reads() {
  awk -F'\t' -v id="$req_perm" '$1 == id { print $4 }' "$1/journal"
}

# marker_there <dir> <suffix> — a send's open marker (with <suffix>) exists.
marker_there() {
  sh -c 'for f in "$1"/.frame.open.*"$2"; do [ -e "$f" ] && exit 0; done; exit 1' _ "$1" "$2"
}
no_marker_left() {
  [ -z "$(find "$1" -name '.frame.open.*')" ]
}

# verb_pid <dir> — the pid of the verb holding the worker's journal lock: the
# lock's target is its owner token, `<pid>-<epoch>-<seq>`.
verb_pid() {
  vp_tok=$(readlink "$1/journal.lock") || return 1
  printf '%s\n' "${vp_tok%%-*}"
}

# start_mid_frame <dir> <case> — r10's slow reader: it drains 16 KiB of the
# filler, then pauses, so a large frame waits mid-write. Its pid in reader_pid.
start_mid_frame() {
  sh -c 'sleep 2; dd bs=1 count=16384 2>/dev/null; sleep 5; exec cat' \
    <"$1/in.fifo" >"$tmp/$2.got" 8>&- &
  reader_pid=$!
  hold_writer "$1/in.fifo"
  fill_pipe
}

# await_mid_frame <dir> <case> — the writer has claimed and the reader has
# taken its share, so the frame is part-way into the pipe.
await_mid_frame() {
  poll_until --deadline 30 --what 'the writer to claim and start the frame' -- marker_there "$1" .w \
    || fail "$2: the writer never began the frame"
  # shellcheck disable=SC2016 # the child shell expands it
  poll_until --deadline 30 --what 'the reader to take part of the frame' -- \
    sh -c '[ "$(wc -c <"$1" | tr -d " ")" -ge 16384 ]' _ "$tmp/$2.got" \
    || fail "$2: the reader never took its share of the filler"
  sleep 1
}

# spawn_verb <case> <senv-args...> — run the verb in a process group of its
# own, as a terminal runs a job, so a group signal reaches it the way ^C does,
# and only it. The job's shell outlives the signal (bash 3.2's would die of it
# while the verb still runs) and keeps the verb's own exit code in
# <case>.rc; the job's pid, its group's id, in verb_job.
spawn_verb() {
  sv_case=$1
  shift
  set -m
  (
    trap ':' INT HUP TERM QUIT
    senv "$@" >"$tmp/$sv_case.out" 2>"$tmp/$sv_case.err" 8>&-
    printf '%s\n' "$?" >"$tmp/$sv_case.rc"
  ) &
  verb_job=$!
  set +m
}

# await_verb <case> — the spawned verb exited; its code in exit_rc.
await_verb() {
  if ! poll_until --deadline 30 --what 'the signalled verb to exit' -- test -s "$tmp/$1.rc"; then
    kill -KILL -- "-$verb_job" 2>/dev/null
    wait "$verb_job" 2>/dev/null
    fail "$1: the signalled verb did not exit"
  fi
  wait "$verb_job" 2>/dev/null
  exit_rc=$(cat "$tmp/$1.rc")
}

# fill_pipe — fill the pipe through the held write end, whatever its capacity
# on this host (or however far its writer grows it): `yes` writes until it
# blocks on a full buffer, then is killed. Its last `j` line may be cut short,
# so a frame behind it starts on that line.
fill_pipe() {
  yes j >&8 &
  fp_pid=$!
  sleep 1
  kill "$fp_pid" 2>/dev/null
  wait "$fp_pid" 2>/dev/null
}
# frame_whole <got> — the reader got exactly one frame, whole and
# newline-terminated, after the filler.
frame_whole() {
  [ "$(grep -c '{' "$1")" = 1 ] && tail -n 1 "$1" | sed 's/^j*//' | jq -e . >"$tmp/fw.jq" 2>&1
}

# ---------------------------------------------------------------------------
# r1: a readerless pipe ends the answer within the bound, lock free, request
#     pending; the next answer lands once a reader is back.
# ---------------------------------------------------------------------------
home="$tmp/h1"
w=$(stub_worker "$home" sjr1)
make_readerless "$w/in.fifo"
start=$(date +%s)
bounded "$tmp/r1.out" "$tmp/r1.err" senv "$home" "$tmp" "$knob" -- answer sjr1 "$req_perm" --allow
took=$(($(date +%s) - start))
[ "$bounded_rc" != hung ] || fail "r1: answer blocked on a readerless input pipe"
[ "$bounded_rc" = 4 ] || fail "r1: answer must exit 4 on a readerless pipe, got $bounded_rc: $(cat "$tmp/r1.err")"
# Well under the core default of 10s, so a knob that stopped reaching the
# resolver fails here rather than passing on the default.
[ "$took" -le 8 ] || fail "r1: answer took ${took}s against a 1s bound"
{ grep -q 'sjr1' "$tmp/r1.err" && grep -q 'input pipe has no reader' "$tmp/r1.err"; } \
  || fail "r1: the message must name the worker and the readerless pipe, got: $(cat "$tmp/r1.err")"
[ ! -s "$tmp/r1.out" ] || fail "r1: a failed answer must print nothing on stdout, got: $(cat "$tmp/r1.out")"
! grep -q 'Killed' "$tmp/r1.err" || fail "r1: the reaped writer must not leave a shell 'Killed' line, got: $(cat "$tmp/r1.err")"
lock_free "$w" || fail "r1: the journal lock must be free after the bound"
[ "$(journal_reads "$w")" = pending ] || fail "r1: the request must stay pending, journal reads: $(journal_reads "$w")"

start_reader "$w/in.fifo" "$tmp/r1.got"
bounded "$tmp/r1b.out" "$tmp/r1b.err" senv "$home" "$tmp" "$knob" -- answer sjr1 "$req_perm" --allow
[ "$bounded_rc" = 0 ] || fail "r1: the answer must land once a reader is back, got $bounded_rc: $(cat "$tmp/r1b.err")"
grep -qx "answered sjr1 $req_perm" "$tmp/r1b.out" || fail "r1: the second answer must report answered, got: $(cat "$tmp/r1b.out")"
[ "$(journal_reads "$w")" = answered ] || fail "r1: the request must read answered, journal reads: $(journal_reads "$w")"
poll_until --deadline 30 --what 'the frame to reach the reader' -- grep -q "\"request_id\":\"$req_perm\"" "$tmp/r1.got" \
  || fail "r1: the reader never received the control_response"
[ "$(grep -c 'control_response' "$tmp/r1.got")" = 1 ] || fail "r1: exactly one frame must reach the reader, got: $(cat "$tmp/r1.got")"
release_writer
wait "$reader_pid" 2>/dev/null
echo "ok: r1 a readerless input pipe ends the answer within the bound, frees the lock, and a later answer lands"

# ---------------------------------------------------------------------------
# r2: pending flags the readerless worker, and only it.
# ---------------------------------------------------------------------------
home="$tmp/h2"
w=$(stub_worker "$home" sjr2)
make_readerless "$w/in.fifo"
bounded "$tmp/r2.out" "$tmp/r2.err" senv "$home" "$tmp" "$knob" -- pending sjr2
[ "$bounded_rc" = 0 ] || fail "r2: pending must exit 0, got $bounded_rc: $(cat "$tmp/r2.err")"
grep -qx "== sjr2 $req_perm Write" "$tmp/r2.out" || fail "r2: the request header is missing, got: $(cat "$tmp/r2.out")"
grep -q '^-- input pipe has no reader' "$tmp/r2.out" || fail "r2: pending must flag the readerless pipe, got: $(cat "$tmp/r2.out")"
only_core_notice "$tmp/r2.err" || fail "r2: pending must print nothing on stderr, got: $(cat "$tmp/r2.err")"
lock_free "$w" || fail "r2: pending must take no lock"
release_writer

# A supervisor still starting has not opened its own write end, so a probe's
# close would hand the worker end-of-file: no capture since its start, no probe.
w=$(stub_worker "$home" sjr2s)
touch "$w/supervisor.pid"
touch -t 202001010000 "$w/events.jsonl"
make_readerless "$w/in.fifo"
bounded "$tmp/r2s.out" "$tmp/r2s.err" senv "$home" "$tmp" "$knob" -- pending sjr2s
[ "$bounded_rc" = 0 ] || fail "r2: pending on a starting supervisor must exit 0, got $bounded_rc"
! grep -q 'no reader' "$tmp/r2s.out" || fail "r2: a supervisor with no capture since its start must not be probed, got: $(cat "$tmp/r2s.out")"
release_writer

w=$(stub_worker "$home" sjr2b)
start_reader "$w/in.fifo" "$tmp/r2b.got"
hold_writer "$w/in.fifo"
bounded "$tmp/r2b.out" "$tmp/r2b.err" senv "$home" "$tmp" "$knob" -- pending sjr2b
[ "$bounded_rc" = 0 ] || fail "r2: pending on a read pipe must exit 0, got $bounded_rc"
grep -qx "== sjr2b $req_perm Write" "$tmp/r2b.out" || fail "r2: the read worker's header is missing, got: $(cat "$tmp/r2b.out")"
! grep -q 'no reader' "$tmp/r2b.out" || fail "r2: a worker whose pipe is read must not be flagged, got: $(cat "$tmp/r2b.out")"
[ ! -s "$tmp/r2b.got" ] || fail "r2: the pending probe must write nothing into the pipe, got: $(cat "$tmp/r2b.got")"
release_writer
wait "$reader_pid" 2>/dev/null
echo "ok: r2 pending flags a worker whose input pipe has no reader, and only that worker"

# ---------------------------------------------------------------------------
# r3: a read pipe takes the answer as before.
# ---------------------------------------------------------------------------
home="$tmp/h3"
w=$(stub_worker "$home" sjr3)
start_reader "$w/in.fifo" "$tmp/r3.got"
hold_writer "$w/in.fifo"
bounded "$tmp/r3.out" "$tmp/r3.err" senv "$home" "$tmp" "$knob" -- answer sjr3 "$req_perm" --deny --message 'not now'
[ "$bounded_rc" = 0 ] || fail "r3: an answer to a read pipe must land, got $bounded_rc: $(cat "$tmp/r3.err")"
grep -qx "answered sjr3 $req_perm" "$tmp/r3.out" || fail "r3: the answer must report answered, got: $(cat "$tmp/r3.out")"
poll_until --deadline 30 --what 'the deny to reach the reader' -- grep -q '"behavior":"deny","message":"not now"' "$tmp/r3.got" \
  || fail "r3: the deny frame never reached the reader"
lock_free "$w" || fail "r3: the journal lock must be free after the answer"
release_writer
wait "$reader_pid" 2>/dev/null
echo "ok: r3 an answer to a worker whose pipe is read lands unchanged"

# ---------------------------------------------------------------------------
# r4: steer gives up on a readerless pipe the same way.
# ---------------------------------------------------------------------------
home="$tmp/h4"
w=$(stub_worker "$home" sjr4)
make_readerless "$w/in.fifo"
printf 'please also check the logs\n' >"$tmp/steer4"
bounded "$tmp/r4.out" "$tmp/r4.err" senv "$home" "$tmp" "$knob" -- steer sjr4 --message-file "$tmp/steer4"
[ "$bounded_rc" != hung ] || fail "r4: steer blocked on a readerless input pipe"
[ "$bounded_rc" = 4 ] || fail "r4: steer must exit 4 on a readerless pipe, got $bounded_rc: $(cat "$tmp/r4.err")"
{ grep -q 'sjr4' "$tmp/r4.err" && grep -q 'input pipe has no reader' "$tmp/r4.err"; } \
  || fail "r4: the message must name the worker and the readerless pipe, got: $(cat "$tmp/r4.err")"
[ ! -e "$w/steers" ] || fail "r4: an undelivered steer must leave no receipt"
! grep -q 'Killed' "$tmp/r4.err" || fail "r4: the reaped writer must not leave a shell 'Killed' line, got: $(cat "$tmp/r4.err")"
lock_free "$w" || fail "r4: the journal lock must be free after the bound"
release_writer
echo "ok: r4 a readerless input pipe ends a steer within the bound, nothing written"

# ---------------------------------------------------------------------------
# r5: a reader that holds the pipe open but drains it only after the bound
#     still gets the whole frame, once, newline-terminated.
# ---------------------------------------------------------------------------
home="$tmp/h5"
w=$(stub_worker "$home" sjr5)
big=$(head -c 65400 /dev/zero | tr '\0' a)
printf '{"behavior":"allow","updatedInput":{"file_path":"/x/y.txt","content":"%s"}}\n' "$big" >"$tmp/r5.resp"
sh -c 'sleep 4; exec cat' <"$w/in.fifo" >"$tmp/r5.got" 8>&- &
reader_pid=$!
hold_writer "$w/in.fifo"
# The filler and the frame together overrun the pipe, so the answer's write
# has to wait on the reader. A `cat` that splices (uutils) grows the pipe
# instead of waiting, so the frame copy goes through plain dd writes, which
# wait on any host; every other `cat` call is the real one.
fill_pipe
mkdir -p "$tmp/r5bin"
cat >"$tmp/r5bin/cat" <<EOF
#!/bin/sh
case \${1:-} in
  */.frame.*) exec dd if="\$1" bs=4096 2>/dev/null ;;
esac
exec $(command -v cat) "\$@"
EOF
chmod +x "$tmp/r5bin/cat"
start=$(date +%s)
bounded "$tmp/r5.out" "$tmp/r5.err" senv "$home" "$tmp" "$knob" "PATH=$tmp/r5bin:$PATH" -- \
  answer sjr5 "$req_perm" --response-file "$tmp/r5.resp"
took=$(($(date +%s) - start))
[ "$bounded_rc" = 0 ] || fail "r5: an answer to an open but slow reader must land, got $bounded_rc: $(cat "$tmp/r5.err")"
# The answer must have waited on the reader past its 1s bound: one that
# returned at once met a pipe with room for the frame and proved nothing.
[ "$took" -ge 2 ] || fail "r5: the answer did not wait on the reader (${took}s): the case was not exercised"
grep -qx "answered sjr5 $req_perm" "$tmp/r5.out" || fail "r5: the answer must report answered, got: $(cat "$tmp/r5.out")"
release_writer
wait "$reader_pid" 2>/dev/null
frame_whole "$tmp/r5.got" || fail "r5: exactly one whole frame must reach the reader after the filler"
tail -n 1 "$tmp/r5.got" | sed 's/^j*//' | jq -e --arg id "$req_perm" '.response.request_id == $id' >"$tmp/r5.jq" 2>&1 \
  || fail "r5: the frame that reached the reader is not the answer's control_response"
echo "ok: r5 only the open is bounded: a slow reader still gets the whole frame"

# ---------------------------------------------------------------------------
# r6: the knob is resolved before the journal lock, once per call and once per
#     pending run, and the resolver's stderr is silenced. A resolver wrapper
#     counts its calls, writes to stderr, and swaps the pipe for a plain file:
#     resolved between the pipe check and the open, the answer would land in
#     that file and report answered.
# ---------------------------------------------------------------------------
z2="$tmp/z2"
mkdir -p "$z2/scripts"
for z2_f in "$here/../scripts"/* "$here/../scripts"/.[!.]*; do
  [ -e "$z2_f" ] || continue
  ln -s "$z2_f" "$z2/scripts/${z2_f##*/}"
done
ln -s "$here/../config" "$z2/config"
ln -s "$here/../libexec" "$z2/libexec"
rm -f "$z2/scripts/resolve-config-knob.sh"
cat >"$z2/scripts/resolve-config-knob.sh" <<EOF
#!/bin/sh
case " \$* " in
  *' fleet_input_write_timeout_seconds '*)
    printf 'x\n' >>"\$Z2_COUNT"
    printf 'resolver-noise\n' >&2
    if [ -n "\${Z2_SWAP:-}" ]; then rm -f "\$Z2_SWAP"; : >"\$Z2_SWAP"; fi
    ;;
esac
exec /bin/sh "$here/../scripts/resolve-config-knob.sh" "\$@"
EOF
home="$tmp/h6"
w=$(stub_worker "$home" sjr6)
SJ="$z2/scripts/fleet-streamjson.sh" bounded "$tmp/r6.out" "$tmp/r6.err" senv "$home" "$tmp" "$knob" \
  "Z2_COUNT=$tmp/r6.count" "Z2_SWAP=$w/in.fifo" -- answer sjr6 "$req_perm" --allow
[ "$bounded_rc" != 0 ] || fail "r6: an answer whose pipe became a plain file must not report delivered, got: $(cat "$tmp/r6.out")"
[ "$bounded_rc" = 3 ] || fail "r6: the answer must find the channel dead, got $bounded_rc: $(cat "$tmp/r6.err")"
[ ! -s "$w/in.fifo" ] || fail "r6: nothing may be written into the plain file"
! grep -q 'resolver-noise' "$tmp/r6.err" || fail "r6: the resolver's stderr must be silenced, got: $(cat "$tmp/r6.err")"
[ "$(wc -l <"$tmp/r6.count" | tr -d ' ')" = 1 ] || fail "r6: answer must resolve the knob once, got $(wc -l <"$tmp/r6.count")"

home="$tmp/h6p"
for r6_w in sjr6a sjr6b; do
  w=$(stub_worker "$home" "$r6_w")
  make_readerless "$w/in.fifo"
  release_writer
done
w=$(stub_worker "$home" sjr6c)
make_readerless "$w/in.fifo"
SJ="$z2/scripts/fleet-streamjson.sh" bounded "$tmp/r6p.out" "$tmp/r6p.err" senv "$home" "$tmp" "$knob" \
  "Z2_COUNT=$tmp/r6p.count" -- pending
[ "$bounded_rc" = 0 ] || fail "r6: pending must exit 0, got $bounded_rc: $(cat "$tmp/r6p.err")"
grep -q '^-- input pipe has no reader' "$tmp/r6p.out" || fail "r6: pending must still flag the readerless worker, got: $(cat "$tmp/r6p.out")"
! grep -q 'resolver-noise' "$tmp/r6p.err" || fail "r6: pending must silence the resolver's stderr, got: $(cat "$tmp/r6p.err")"
[ "$(wc -l <"$tmp/r6p.count" | tr -d ' ')" = 1 ] || fail "r6: a pending run must resolve the knob once, got $(wc -l <"$tmp/r6p.count")"
release_writer
echo "ok: r6 the knob is resolved once, before the lock, its stderr silenced"

# ---------------------------------------------------------------------------
# r7: the open marker is the worker directory's scratch, not TMPDIR's.
# ---------------------------------------------------------------------------
home="$tmp/h7"
w=$(stub_worker "$home" sjr7)
start_reader "$w/in.fifo" "$tmp/r7.got"
hold_writer "$w/in.fifo"
bounded "$tmp/r7.out" "$tmp/r7.err" senv "$home" "$tmp" "$knob" "TMPDIR=$tmp/absent" -- answer sjr7 "$req_perm" --allow
[ "$bounded_rc" = 0 ] || fail "r7: an answer must not need TMPDIR, got $bounded_rc: $(cat "$tmp/r7.err")"
grep -qx "answered sjr7 $req_perm" "$tmp/r7.out" || fail "r7: the answer must report answered, got: $(cat "$tmp/r7.out")"
release_writer
wait "$reader_pid" 2>/dev/null
set +f
for r7_f in "$w"/.frame.*; do
  [ ! -e "$r7_f" ] || fail "r7: the answer left scratch behind: $r7_f"
done
echo "ok: r7 the open marker lives in the worker's directory and is cleared"

# ---------------------------------------------------------------------------
# r8: an interrupt while the writer waits on the open takes the writer down
#     with the caller: a reader arriving afterwards gets nothing.
# ---------------------------------------------------------------------------
home="$tmp/h8"
w=$(stub_worker "$home" sjr8)
make_readerless "$w/in.fifo"
printf 'fleet_input_write_timeout_seconds: 60\n' >"$tmp/local60.yml"
spawn_verb r8 "$home" "$tmp" "PLANWRIGHT_LOCAL_CONFIG=$tmp/local60.yml" -- answer sjr8 "$req_perm" --allow
poll_until --deadline 30 --what 'the writer to wait on the open' -- marker_there "$w" '' \
  || fail "r8: the answer never reached the open"
kill -INT -- "-$verb_job" 2>/dev/null
await_verb r8
start_reader "$w/in.fifo" "$tmp/r8.got"
sleep 2
release_writer
wait "$reader_pid" 2>/dev/null
[ ! -s "$tmp/r8.got" ] || fail "r8: a frame landed after the caller was interrupted: $(cat "$tmp/r8.got")"
[ "$(journal_reads "$w")" = pending ] || fail "r8: the request must stay pending, journal reads: $(journal_reads "$w")"
no_marker_left "$w" || fail "r8: the interrupted answer left its open marker: $(find "$w" -name '.frame.open.*')"
echo "ok: r8 an interrupt takes the waiting writer down with the caller"

# ---------------------------------------------------------------------------
# r9: pending probes every readerless worker at once, under one deadline.
# ---------------------------------------------------------------------------
home="$tmp/h9"
printf 'fleet_input_write_timeout_seconds: 5\n' >"$tmp/local5.yml"
for r9_w in sjr9a sjr9b sjr9c; do
  w=$(stub_worker "$home" "$r9_w")
  make_readerless "$w/in.fifo"
  release_writer
done
start=$(date +%s)
bounded "$tmp/r9.out" "$tmp/r9.err" senv "$home" "$tmp" "PLANWRIGHT_LOCAL_CONFIG=$tmp/local5.yml" -- pending
took=$(($(date +%s) - start))
[ "$bounded_rc" = 0 ] || fail "r9: pending must exit 0, got $bounded_rc: $(cat "$tmp/r9.err")"
[ "$(grep -c '^-- input pipe has no reader' "$tmp/r9.out")" = 3 ] || fail "r9: pending must flag all three workers, got: $(cat "$tmp/r9.out")"
# Probed one after another the three would take at least 15s; in parallel,
# one bound plus setup, held under two bounds for a loaded host.
[ "$took" -lt 10 ] || fail "r9: pending took ${took}s over three 5s probes: they ran one after another"
echo "ok: r9 pending probes readerless workers in parallel under one deadline"

# r10-r14 reuse r5's large response, its dd `cat` shim and r8's 60s knob.

# ---------------------------------------------------------------------------
# r10: a signal to the caller's group while the writer is mid-frame never cuts
#      the frame short.
# ---------------------------------------------------------------------------
home="$tmp/h10"
w=$(stub_worker "$home" sjr10)
# The frame takes the room the reader frees and waits mid-frame, so a kill
# would leave part of it in the pipe.
start_mid_frame "$w" r10
spawn_verb r10 "$home" "$tmp" "PLANWRIGHT_LOCAL_CONFIG=$tmp/local60.yml" "PATH=$tmp/r5bin:$PATH" -- \
  answer sjr10 "$req_perm" --response-file "$tmp/r5.resp"
await_mid_frame "$w" r10
kill -TERM -- "-$verb_job" 2>/dev/null
await_verb r10
release_writer
wait "$reader_pid" 2>/dev/null
# The writer had claimed, so the frame must arrive, and whole.
frame_whole "$tmp/r10.got" || fail "r10: a signal mid-frame must let the claimed frame finish whole"
# Delivered, so the request reads answered: left pending, a second answer
# would deliver a duplicate. The signal still ends the verb.
[ "$(journal_reads "$w")" = answered ] || fail "r10: a delivered answer must read answered, journal reads: $(journal_reads "$w")"
[ "$exit_rc" = 143 ] || fail "r10: the signalled answer must exit 143, got $exit_rc: $(cat "$tmp/r10.err")"
lock_free "$w" || fail "r10: the journal lock was left held"
echo "ok: r10 a signal mid-frame lets the frame finish whole and records it answered"

# ---------------------------------------------------------------------------
# r11: SIGQUIT while the writer waits on the open takes the writer down too.
# ---------------------------------------------------------------------------
home="$tmp/h11"
w=$(stub_worker "$home" sjr11)
make_readerless "$w/in.fifo"
spawn_verb r11 "$home" "$tmp" "PLANWRIGHT_LOCAL_CONFIG=$tmp/local60.yml" -- answer sjr11 "$req_perm" --allow
poll_until --deadline 30 --what 'the writer to wait on the open' -- marker_there "$w" '' \
  || fail "r11: the answer never reached the open"
kill -QUIT -- "-$verb_job" 2>/dev/null
await_verb r11
start_reader "$w/in.fifo" "$tmp/r11.got"
sleep 2
release_writer
wait "$reader_pid" 2>/dev/null
[ ! -s "$tmp/r11.got" ] || fail "r11: a frame landed after the caller quit: $(cat "$tmp/r11.got")"
no_marker_left "$w" || fail "r11: the quit answer left its open marker: $(find "$w" -name '.frame.open.*')"
echo "ok: r11 SIGQUIT takes the waiting writer down with the caller"

# ---------------------------------------------------------------------------
# r12: a close that clears the worker's scratch while the answer waits on the
#      open reads as a channel gone (exit 3), never as a failed write.
# ---------------------------------------------------------------------------
home="$tmp/h12"
w=$(stub_worker "$home" sjr12)
make_readerless "$w/in.fifo"
printf 'fleet_input_write_timeout_seconds: 3\n' >"$tmp/local3.yml"
set +f
(
  poll_until --deadline 30 --what 'the writer to wait on the open' -- marker_there "$w" '' \
    && rm -f "$w"/.frame.open.*
) 8>&- &
r12_clear=$!
bounded "$tmp/r12.out" "$tmp/r12.err" senv "$home" "$tmp" "PLANWRIGHT_LOCAL_CONFIG=$tmp/local3.yml" -- \
  answer sjr12 "$req_perm" --allow
wait "$r12_clear" || fail "r12: the answer never reached the open"
[ "$bounded_rc" != hung ] || fail "r12: the answer hung once its marker was cleared; left: $(ls -a "$w")"
[ "$bounded_rc" = 3 ] || fail "r12: a cleared marker must read as the channel gone (3), got $bounded_rc: $(cat "$tmp/r12.err")"
# The verdict reaches the operator through the attention store. Regular files
# only: a recursive grep would open the worker's pipe and block on it (BSD
# grep does).
store_says() {
  find "$home" -type f -exec grep -l "$1" {} + >"$tmp/r12.hits" 2>&1
}
! store_says 'stdin failed' || fail "r12: nothing was written, so no write may be reported failed"
store_says "channel for worker sjr12 is dead" || fail "r12: the attention item must name the channel gone"
release_writer
echo "ok: r12 scratch cleared during the open reads as the channel gone"

# ---------------------------------------------------------------------------
# r13: a worker directory that takes no marker is reported, not silently
#      left unflagged.
# ---------------------------------------------------------------------------
home="$tmp/h13"
w=$(stub_worker "$home" sjr13)
make_readerless "$w/in.fifo"
chmod 555 "$w"
if hermetic_access_denied w "$w"; then
  bounded "$tmp/r13.out" "$tmp/r13.err" senv "$home" "$tmp" "$knob" -- pending sjr13
  chmod 755 "$w"
  [ "$bounded_rc" = 0 ] || fail "r13: pending must exit 0, got $bounded_rc: $(cat "$tmp/r13.err")"
  { grep -q 'sjr13' "$tmp/r13.err" && grep -q 'could not probe' "$tmp/r13.err"; } \
    || fail "r13: pending must warn that it could not probe the worker, got: $(cat "$tmp/r13.err")"
  echo "ok: r13 a worker directory that takes no probe marker is reported"
else
  chmod 755 "$w"
  echo "ok: r13 skipped: this user writes into a mode-555 directory"
fi
release_writer

# ---------------------------------------------------------------------------
# r14: a probe never waits longer than the bound, even when the clock steps
#      back between reads.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/r14bin"
# Each `date +%s` reads 100s earlier than the last.
cat >"$tmp/r14bin/date" <<EOF
#!/bin/sh
case \${1:-} in
  +%s)
    n=\$(cat "$tmp/r14.n" 2>/dev/null || printf 2000000000)
    printf '%s\n' "\$((n - 100))" >"$tmp/r14.n"
    printf '%s\n' "\$n"
    ;;
  *) exec $(command -v date) "\$@" ;;
esac
EOF
chmod +x "$tmp/r14bin/date"
home="$tmp/h14"
for r14_w in sjr14a sjr14b; do
  w=$(stub_worker "$home" "$r14_w")
  make_readerless "$w/in.fifo"
  release_writer
done
start=$(date +%s)
bounded "$tmp/r14.out" "$tmp/r14.err" senv "$home" "$tmp" "PLANWRIGHT_LOCAL_CONFIG=$tmp/local3.yml" \
  "PATH=$tmp/r14bin:$PATH" -- pending
took=$(($(date +%s) - start))
[ "$bounded_rc" = 0 ] || fail "r14: pending must exit 0 under a clock stepping back, got $bounded_rc"
[ "$took" -le 10 ] || fail "r14: a probe outlived its 3s bound under a clock stepping back (${took}s)"
echo "ok: r14 a probe never outlives the bound"

# ---------------------------------------------------------------------------
# r15: what the writer opened is checked: a pipe replaced by a plain file
#      between the pipe check and the open is refused, nothing written.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/r15bin"
# The swap rides the open marker's mktemp, which runs after frame_send's pipe
# check and before the writer's open.
cat >"$tmp/r15bin/mktemp" <<EOF
#!/bin/sh
case "\$*" in
  *'.frame.open.'*) rm -f "\$R15_FIFO"; : >"\$R15_FIFO" ;;
esac
exec $(command -v mktemp) "\$@"
EOF
chmod +x "$tmp/r15bin/mktemp"
home="$tmp/h15"
w=$(stub_worker "$home" sjr15)
bounded "$tmp/r15.out" "$tmp/r15.err" senv "$home" "$tmp" "$knob" "PATH=$tmp/r15bin:$PATH" \
  "R15_FIFO=$w/in.fifo" -- answer sjr15 "$req_perm" --allow
[ "$bounded_rc" = 3 ] || fail "r15: a pipe swapped for a plain file before the open must read as the channel dead, got $bounded_rc: $(cat "$tmp/r15.out")"
[ ! -s "$w/in.fifo" ] || fail "r15: nothing may be written into the plain file"
echo "ok: r15 the writer refuses a plain file swapped in before its open"

# ---------------------------------------------------------------------------
# r16: probes started after the shared deadline still get a floor of 1s and
#      still flag their workers.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/r16bin"
# Each `date +%s` reads 100s later than the last, so every probe after the
# first starts past the deadline.
cat >"$tmp/r16bin/date" <<EOF
#!/bin/sh
case \${1:-} in
  +%s)
    n=\$(cat "$tmp/r16.n" 2>/dev/null || printf 2000000000)
    printf '%s\n' "\$((n + 100))" >"$tmp/r16.n"
    printf '%s\n' "\$n"
    ;;
  *) exec $(command -v date) "\$@" ;;
esac
EOF
chmod +x "$tmp/r16bin/date"
home="$tmp/h16"
for r16_w in sjr16a sjr16b sjr16c; do
  w=$(stub_worker "$home" "$r16_w")
  make_readerless "$w/in.fifo"
  release_writer
done
bounded "$tmp/r16.out" "$tmp/r16.err" senv "$home" "$tmp" "PLANWRIGHT_LOCAL_CONFIG=$tmp/local3.yml" \
  "PATH=$tmp/r16bin:$PATH" -- pending
[ "$bounded_rc" = 0 ] || fail "r16: pending must exit 0, got $bounded_rc: $(cat "$tmp/r16.err")"
[ "$(grep -c '^-- input pipe has no reader' "$tmp/r16.out")" = 3 ] \
  || fail "r16: probes past the deadline must still flag their workers, got: $(cat "$tmp/r16.out")"
echo "ok: r16 probes past the shared deadline keep a 1s floor"

# ---------------------------------------------------------------------------
# r17: a pipe the writer cannot open ends the answer at once, the lock freed
#      and the open marker cleared.
# ---------------------------------------------------------------------------
home="$tmp/h17"
w=$(stub_worker "$home" sjr17)
chmod 000 "$w/in.fifo"
if hermetic_access_denied w "$w/in.fifo"; then
  bounded "$tmp/r17.out" "$tmp/r17.err" senv "$home" "$tmp" "$knob" -- answer sjr17 "$req_perm" --allow
  chmod 600 "$w/in.fifo"
  [ "$bounded_rc" != hung ] || fail "r17: an answer whose pipe cannot be opened hung"
  [ "$bounded_rc" != 0 ] || fail "r17: an answer whose pipe cannot be opened must fail"
  lock_free "$w" || fail "r17: the journal lock was left held"
  no_marker_left "$w" || fail "r17: the open marker was left behind"
  echo "ok: r17 a pipe the writer cannot open ends the answer"
else
  chmod 600 "$w/in.fifo"
  echo "ok: r17 skipped: this user opens a mode-000 pipe"
fi

# ---------------------------------------------------------------------------
# r18: a signal to the answering verb alone, mid-frame, still records the
#      delivered answer before the verb exits on it.
# ---------------------------------------------------------------------------
home="$tmp/h18"
w=$(stub_worker "$home" sjr18)
start_mid_frame "$w" r18
spawn_verb r18 "$home" "$tmp" "PLANWRIGHT_LOCAL_CONFIG=$tmp/local60.yml" "PATH=$tmp/r5bin:$PATH" -- \
  answer sjr18 "$req_perm" --response-file "$tmp/r5.resp"
await_mid_frame "$w" r18
r18_verb=$(verb_pid "$w") || fail "r18: the answer holds no journal lock mid-frame"
kill -TERM "$r18_verb"
await_verb r18
release_writer
wait "$reader_pid" 2>/dev/null
frame_whole "$tmp/r18.got" || fail "r18: the claimed frame must finish whole"
[ "$(journal_reads "$w")" = answered ] || fail "r18: a delivered answer must read answered, journal reads: $(journal_reads "$w")"
[ "$exit_rc" = 143 ] || fail "r18: the signalled answer must exit 143, got $exit_rc: $(cat "$tmp/r18.err")"
lock_free "$w" || fail "r18: the journal lock was left held"
echo "ok: r18 a signal to the verb alone mid-frame records the answer, then exits"

# ---------------------------------------------------------------------------
# r19: a signal mid-frame lets a steer finish, keep its receipt and retire the
#      previous turn's result.
# ---------------------------------------------------------------------------
home="$tmp/h19"
w=$(stub_worker "$home" sjr19)
printf 'result\tsuccess\t1700000000\tfalse\n' >"$w/result"
head -c 60000 /dev/zero | tr '\0' a >"$tmp/r19.msg"
start_mid_frame "$w" r19
spawn_verb r19 "$home" "$tmp" "PLANWRIGHT_LOCAL_CONFIG=$tmp/local60.yml" "PATH=$tmp/r5bin:$PATH" -- \
  steer sjr19 --message-file "$tmp/r19.msg"
await_mid_frame "$w" r19
kill -TERM -- "-$verb_job" 2>/dev/null
await_verb r19
release_writer
wait "$reader_pid" 2>/dev/null
frame_whole "$tmp/r19.got" || fail "r19: the claimed steer frame must finish whole"
[ -s "$w/steers" ] || fail "r19: a delivered steer must keep its receipt"
[ -z "$(find "$w" -name '*result*')" ] || fail "r19: a delivered steer must retire the previous result, left: $(find "$w" -name '*result*')"
[ "$exit_rc" = 143 ] || fail "r19: the signalled steer must exit 143, got $exit_rc: $(cat "$tmp/r19.err")"
lock_free "$w" || fail "r19: the journal lock was left held"
echo "ok: r19 a signal mid-frame lets a steer finish with its receipt"

# ---------------------------------------------------------------------------
# r20: an interrupt while a steer waits on the open puts the previous turn's
#      result back: nothing was delivered.
# ---------------------------------------------------------------------------
home="$tmp/h20"
w=$(stub_worker "$home" sjr20)
printf 'result\tsuccess\t1700000000\tfalse\n' >"$w/result"
cp "$w/result" "$tmp/r20.result"
make_readerless "$w/in.fifo"
spawn_verb r20 "$home" "$tmp" "PLANWRIGHT_LOCAL_CONFIG=$tmp/local60.yml" -- steer sjr20 --message-file "$tmp/steer4"
poll_until --deadline 30 --what 'the writer to wait on the open' -- marker_there "$w" '' \
  || fail "r20: the steer never reached the open"
kill -INT -- "-$verb_job" 2>/dev/null
await_verb r20
release_writer
cmp -s "$w/result" "$tmp/r20.result" || fail "r20: an undelivered steer must put the previous result back"
[ ! -e "$w/.result.steer" ] || fail "r20: an undelivered steer must leave no set-aside result"
[ ! -e "$w/steers" ] || fail "r20: an undelivered steer must leave no receipt"
[ "$exit_rc" = 130 ] || fail "r20: the interrupted steer must exit 130, got $exit_rc: $(cat "$tmp/r20.err")"
no_marker_left "$w" || fail "r20: the interrupted steer left its open marker"
lock_free "$w" || fail "r20: the journal lock was left held"
echo "ok: r20 an interrupted steer that wrote nothing keeps the previous result"

# ---------------------------------------------------------------------------
# r21: a signal while the open marker is being made clears the marker.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/r21bin"
# The marker is made, then the shim holds on, deaf to signals, so the signal
# lands while the send waits on mktemp.
cat >"$tmp/r21bin/mktemp" <<EOF
#!/bin/sh
case "\$*" in
  *'.frame.open.'*)
    trap '' INT HUP TERM QUIT
    $(command -v mktemp) "\$@" || exit 1
    exec sleep 3
    ;;
esac
exec $(command -v mktemp) "\$@"
EOF
chmod +x "$tmp/r21bin/mktemp"
home="$tmp/h21"
w=$(stub_worker "$home" sjr21)
make_readerless "$w/in.fifo"
spawn_verb r21 "$home" "$tmp" "$knob" "PATH=$tmp/r21bin:$PATH" -- answer sjr21 "$req_perm" --allow
poll_until --deadline 30 --what 'the open marker' -- marker_there "$w" '' \
  || fail "r21: the answer never made its open marker"
kill -TERM -- "-$verb_job" 2>/dev/null
await_verb r21
release_writer
no_marker_left "$w" || fail "r21: a signal during the marker's mktemp leaked it: $(find "$w" -name '.frame.open.*')"
[ "$(journal_reads "$w")" = pending ] || fail "r21: the request must stay pending, journal reads: $(journal_reads "$w")"
[ "$exit_rc" = 143 ] || fail "r21: the signalled answer must exit 143, got $exit_rc: $(cat "$tmp/r21.err")"
lock_free "$w" || fail "r21: the journal lock was left held"
echo "ok: r21 a signal while the open marker is made clears it"

# ---------------------------------------------------------------------------
# r22: an interrupt between the watchdog's claim and its kill still ends the
#      answer: the abort lets the watchdog finish the kill it claimed.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/r22bin"
# A claim of the marker as timed out holds on after the rename, so the
# interrupt lands between the watchdog's claim and its kill. The hold ends only
# once the case has sent its signal (R22_GO), so a signal landing after the
# kill cannot let r22b pass without the watchdog ignoring the hangup.
cat >"$tmp/r22bin/mv" <<EOF
#!/bin/sh
$(command -v mv) "\$@" || exit
case "\$*" in
  */.frame.open.*.t)
    trap '' INT HUP TERM QUIT
    i=0
    while [ ! -e "\$R22_GO" ] && [ "\$i" -lt 300 ]; do
      sleep 0.1
      i=\$((i + 1))
    done
    ;;
esac
EOF
chmod +x "$tmp/r22bin/mv"
home="$tmp/h22"
w=$(stub_worker "$home" sjr22)
make_readerless "$w/in.fifo"
spawn_verb r22 "$home" "$tmp" "$knob" "PATH=$tmp/r22bin:$PATH" "R22_GO=$tmp/r22.go" -- answer sjr22 "$req_perm" --allow
poll_until --deadline 30 --what 'the watchdog to claim the marker' -- marker_there "$w" .t \
  || fail "r22: the watchdog never claimed the marker"
kill -INT -- "-$verb_job" 2>/dev/null
: >"$tmp/r22.go"
await_verb r22
release_writer
[ "$(journal_reads "$w")" = pending ] || fail "r22: the request must stay pending, journal reads: $(journal_reads "$w")"
[ "$exit_rc" = 130 ] || fail "r22: the interrupted answer must exit 130, got $exit_rc: $(cat "$tmp/r22.err")"
no_marker_left "$w" || fail "r22: the interrupted answer left its open marker"
lock_free "$w" || fail "r22: the journal lock was left held"
echo "ok: r22 an interrupt between the watchdog's claim and its kill ends the answer"

# ---------------------------------------------------------------------------
# r22b: a hangup to the group between the watchdog's claim and its kill ends
#       the answer too: the hangup reaches the watchdog itself, which must
#       still finish the kill it claimed.
# ---------------------------------------------------------------------------
home="$tmp/h22b"
w=$(stub_worker "$home" sjr22b)
make_readerless "$w/in.fifo"
spawn_verb r22b "$home" "$tmp" "$knob" "PATH=$tmp/r22bin:$PATH" "R22_GO=$tmp/r22b.go" -- answer sjr22b "$req_perm" --allow
poll_until --deadline 30 --what 'the watchdog to claim the marker' -- marker_there "$w" .t \
  || fail "r22b: the watchdog never claimed the marker"
kill -HUP -- "-$verb_job" 2>/dev/null
: >"$tmp/r22b.go"
await_verb r22b
release_writer
[ "$(journal_reads "$w")" = pending ] || fail "r22b: the request must stay pending, journal reads: $(journal_reads "$w")"
[ "$exit_rc" = 129 ] || fail "r22b: the hung-up answer must exit 129, got $exit_rc: $(cat "$tmp/r22b.err")"
no_marker_left "$w" || fail "r22b: the hung-up answer left its open marker"
lock_free "$w" || fail "r22b: the journal lock was left held"
echo "ok: r22b a hangup between the watchdog's claim and its kill ends the answer"

# ---------------------------------------------------------------------------
# r23: a signal while a steer sets the previous result aside sends nothing
#      and leaves that result in place.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/r23bin"
# The set-aside rename holds on, killable, before it runs (`before`) or after
# it landed (`after`), so the signal lands while the steer sets the previous
# result aside. The hold outlasts any late signal on a loaded host.
cat >"$tmp/r23bin/mv" <<EOF
#!/bin/sh
case "\$*" in
  *'/.result.steer')
    if [ "\$R23_WHEN" = after ]; then $(command -v mv) "\$@" || exit; fi
    : >"\$R23_FLAG"
    sleep 10
    [ "\$R23_WHEN" = after ] && exit 0
    ;;
esac
exec $(command -v mv) "\$@"
EOF
chmod +x "$tmp/r23bin/mv"
for r23_when in before after; do
  r23="r23-$r23_when"
  home="$tmp/h$r23"
  w=$(stub_worker "$home" "sj$r23")
  printf 'result\tsuccess\t1700000000\tfalse\n' >"$w/result"
  cp "$w/result" "$tmp/$r23.result"
  start_reader "$w/in.fifo" "$tmp/$r23.got"
  hold_writer "$w/in.fifo"
  spawn_verb "$r23" "$home" "$tmp" "$knob" "PATH=$tmp/r23bin:$PATH" "R23_FLAG=$tmp/$r23.flag" \
    "R23_WHEN=$r23_when" -- steer "sj$r23" --message-file "$tmp/steer4"
  poll_until --deadline 30 --what 'the steer to set the result aside' -- test -e "$tmp/$r23.flag" \
    || fail "$r23: the steer never reached the set-aside"
  kill -TERM -- "-$verb_job" 2>/dev/null
  await_verb "$r23"
  sleep 1
  release_writer
  wait "$reader_pid" 2>/dev/null
  [ ! -s "$tmp/$r23.got" ] || fail "$r23: a steer signalled before its send delivered a frame: $(cat "$tmp/$r23.got")"
  cmp -s "$w/result" "$tmp/$r23.result" || fail "$r23: the previous result must be in place"
  [ ! -e "$w/.result.steer" ] || fail "$r23: the set-aside result was left behind"
  [ ! -e "$w/steers" ] || fail "$r23: an undelivered steer must leave no receipt"
  [ "$exit_rc" = 143 ] || fail "$r23: the signalled steer must exit 143, got $exit_rc: $(cat "$tmp/$r23.err")"
  lock_free "$w" || fail "$r23: the journal lock was left held"
done
echo "ok: r23 a signal before a steer's send sends nothing and keeps the result, set aside or not"

# ---------------------------------------------------------------------------
# r24: a signal just after the writer claims the marker, before it writes,
#      lets the frame go out whole and the request read answered.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/r24bin"
# The writer's claim holds on after the rename, deaf to signals, so the
# signal reaches the writer between its claim and its first byte.
cat >"$tmp/r24bin/mv" <<EOF
#!/bin/sh
case "\$*" in
  */.frame.open.*.w)
    trap '' INT HUP TERM QUIT
    $(command -v mv) "\$@" || exit
    exec sleep 3
    ;;
esac
exec $(command -v mv) "\$@"
EOF
chmod +x "$tmp/r24bin/mv"
home="$tmp/h24"
w=$(stub_worker "$home" sjr24)
start_reader "$w/in.fifo" "$tmp/r24.got"
hold_writer "$w/in.fifo"
spawn_verb r24 "$home" "$tmp" "PLANWRIGHT_LOCAL_CONFIG=$tmp/local60.yml" "PATH=$tmp/r24bin:$PATH" -- \
  answer sjr24 "$req_perm" --allow
poll_until --deadline 30 --what 'the writer to claim the marker' -- marker_there "$w" .w \
  || fail "r24: the writer never claimed the marker"
kill -TERM -- "-$verb_job" 2>/dev/null
await_verb r24
release_writer
wait "$reader_pid" 2>/dev/null
[ "$(grep -c "\"request_id\":\"$req_perm\"" "$tmp/r24.got")" = 1 ] \
  || fail "r24: the claimed frame must reach the reader once, got: $(cat "$tmp/r24.got")"
[ "$(journal_reads "$w")" = answered ] || fail "r24: a delivered answer must read answered, journal reads: $(journal_reads "$w")"
[ "$exit_rc" = 143 ] || fail "r24: the signalled answer must exit 143, got $exit_rc: $(cat "$tmp/r24.err")"
lock_free "$w" || fail "r24: the journal lock was left held"
no_marker_left "$w" || fail "r24: the signalled answer left its open marker"
echo "ok: r24 a signal between the writer's claim and its write lets the frame finish"

# ---------------------------------------------------------------------------
# r25: a set-aside left by an earlier steer is never taken for this steer's
#      own, so an undelivered steer puts no stale result back.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/r25bin"
# The supervisor retires the result first, as it does when the worker reads a
# frame, so the set-aside rename finds nothing to move.
cat >"$tmp/r25bin/mv" <<EOF
#!/bin/sh
case "\$*" in
  *'/.result.steer')
    rm -f "\$R25_RESULT"
    exit 1
    ;;
esac
exec $(command -v mv) "\$@"
EOF
chmod +x "$tmp/r25bin/mv"
home="$tmp/h25"
w=$(stub_worker "$home" sjr25)
printf 'result\tsuccess\t1600000000\tfalse\n' >"$w/.result.steer"
printf 'result\tsuccess\t1700000000\tfalse\n' >"$w/result"
make_readerless "$w/in.fifo"
bounded "$tmp/r25.out" "$tmp/r25.err" senv "$home" "$tmp" "$knob" "PATH=$tmp/r25bin:$PATH" \
  "R25_RESULT=$w/result" -- steer sjr25 --message-file "$tmp/steer4"
release_writer
[ "$bounded_rc" = 4 ] || fail "r25: a steer to a readerless pipe must exit 4, got $bounded_rc: $(cat "$tmp/r25.err")"
[ ! -e "$w/result" ] || fail "r25: an undelivered steer put a stale result back: $(cat "$w/result")"
[ ! -e "$w/.result.steer" ] || fail "r25: the stale set-aside was left behind"
echo "ok: r25 a stale set-aside is never restored as this steer's result"

assert_nothing_left_running
