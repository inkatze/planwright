# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # sets variables the sourcing suites read, and reads the fixture's
# Shared helpers for the suites that drive a worker's input pipe by hand
# (tests/test-fleet-streamjson-readerless.sh, -large-frame.sh): stub workers no
# launch made, readers and held write ends on the pipe, and verbs run under a
# deadline or in a process group of their own. Source it after
# tests/lib/fleet-streamjson-fixture.sh, whose names it uses.

# stub_worker <home> <worker> [<request-line>] — a worker dir with one pending
# request (the Write one by default), both pids live, and a capture written
# since its supervisor started; prints the dir.
stub_worker() {
  sw_dir="$1/streamjson/$2"
  mkdir -p "$sw_dir"
  printf '%s\tpermission\t1700000000\tpending\n' "$req_perm" >"$sw_dir/journal"
  printf '%s\n' "${3:-$line_perm}" >"$sw_dir/req-$req_perm.json"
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

lock_held() {
  [ -e "$1/journal.lock" ] || [ -L "$1/journal.lock" ]
}
lock_free() {
  [ ! -e "$1/journal.lock" ] && [ ! -L "$1/journal.lock" ]
}

journal_reads() {
  awk -F'\t' -v id="$req_perm" '$1 == id { print $4 }' "$1/journal"
}

# marker_there <dir> <suffix> — a send's marker (with <suffix>) exists.
marker_there() {
  sh -c 'for f in "$1"/.frame.send.*"$2"; do [ -e "$f" ] && exit 0; done; exit 1' _ "$1" "$2"
}
no_marker_left() {
  [ -z "$(find "$1" -name '.frame.open.*' -o -name '.frame.send.*')" ]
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
