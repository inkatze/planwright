#!/usr/bin/env bash
# mc-remote.sh — the workers this host launched on other hosts, and the
# permission prompts they wait on, raised here as pending-prompt events.
#
# `mc-remote.sh --help` prints the contract: verbs, outputs, exit codes.
set -u
set -f
LC_ALL=C
export LC_ALL
unset CDPATH

prog=mc-remote
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
for lib in echo-safety.sh mc-lib.sh lock-lib.sh; do
  if [ ! -r "$script_dir/$lib" ]; then
    printf '%s\n' "$prog: $lib is missing or unreadable (broken install)" >&2
    exit 2
  fi
done
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh" || exit 2
# shellcheck source=scripts/mc-lib.sh
. "$script_dir/mc-lib.sh" || exit 2
# shellcheck source=scripts/lock-lib.sh
. "$script_dir/lock-lib.sh" || exit 2

# What one host can put here: the requests kept for it, and the bytes one read
# of it takes in, well above what that many requests print.
MAX_REQUESTS=50
MAX_BYTES=8388608
# Lines, since what one costs to parse does not depend on its length. More than
# that many requests print, each cut at 4096 bytes there, were all of it line
# ends.
MAX_LINES=250000

help_text() {
  cat <<'HELP'
mc-remote.sh — the workers this host launched on other hosts, and the
permission prompts they wait on, raised here as pending-prompt events.

THE RECORD is <fleet-home>/mission-control/remote-workers, a format line and
then one line per worker launched from here through scripts/fleet-remote.sh:
  <host alias><TAB><worker><TAB><unit|-><TAB><branch|-><TAB><dispatch epoch>
  <TAB><program>
the program being the one here that hears its prompts. A worker with no line
raises nothing here.

WHAT A HOST SAID is kept under <runtime>/remote/<host>/ (a capital in the
alias marked with a +): `waiting`, one <worker><TAB><request id> line per
request known to wait there, at most 50; `announced`, what was already raised;
`unread`, while a read of the host is failing or incomplete.

Usage:
  mc-remote.sh watch --program <p>
      ask every host the record names for the program, all at once, and wait
      for the reads; with no record it opens no connection. A read that fails
      on this side (its state cannot be written, an event is refused) is one
      keeper-sweep-failed event, subject remote-prompts, said once while it
      lasts. scripts/mc-keeper.sh starts it beside each of its passes and does
      not wait for it; what it says on stderr is <runtime>/remote.log
  mc-remote.sh poll --program <p> --host <alias>
      one host's read: `fleet-remote.sh --host <alias> pending <worker>...`,
      cut after 45 seconds (PLANWRIGHT_MC_REMOTE_SECONDS sets another whole
      number from 1 to 600; any other value is 45). Each request of a recorded
      worker is one pending-prompt event, raised once, its subject the worker,
      its text the host, the worker, the request id and the command that
      answers it. A worker that died with a request pending is one
      stream-json-worker-dead event instead, since nobody can answer it. Only
      names and ids that fit their grammar are used, and nothing else the host
      prints.
      A read that fails or is cut settles nothing: what was known to wait
      still waits, and one keeper-sweep-failed event, subject the host, says
      that what waits there is unknown, once until a read succeeds. Where the
      host names the workers it could not read, and reports no other trouble,
      their requests alone are left as they were and the others' are settled;
      an answer incomplete in any other way settles nothing. Either is said the same way, once. A host
      whose last read is still running is left to it.
      Prints announced<TAB><kind><TAB><subject> per event
  mc-remote.sh launched --host <alias> [--program <p>] --output <file>
      what fleet-remote.sh runs after a launch, <file> the launch's output,
      which names the worker, its scope (the unit) and, where it says so, its
      branch. A session on a backend other than stream-json is left out: it
      keeps no journal of requests to ask about. The program is the launching
      session's: its registry row's (by PLANWRIGHT_MC_TOKEN), else that of the
      one holder record naming its running process (CLAUDE_PID), else
      --program, the launch's own, when it is configured here
  mc-remote.sh track --program <p> --host <alias> --worker <w>
      record a worker by hand: one launched before this record existed, or
      whose launch could not be recorded. Prints tracked<TAB><host><TAB><w>
  mc-remote.sh drop --host <alias> --worker <w>
      forget a worker, whichever program's; its events then read as gone
      (mc-event.sh prune --gone), its requests waiting or not. fleet-remote.sh
      runs it after a stop or a retire that succeeded; by hand it is for a
      worker closed on its own host. Dropping one with no line does nothing

Exit codes: 0 done; 1 a store that cannot be read or written, a refused
event, or a launch that names no worker or no program of this host; 2 usage;
3 the program is not configured; 4 (poll) another read of the host still runs.
A host that cannot be read is not a failure.

Portable bash 3.2 / BSD tooling.
HELP
}

usage() {
  mc_usage_fail "usage: mc-remote.sh watch --program <p> | poll --program <p> --host <alias> | launched --host <alias> [--program <p>] --output <file> | track --program <p> --host <alias> --worker <w> | drop --host <alias> --worker <w>"
}

# Longer names than the launcher ever gives would outgrow an event's text.
valid_host() {
  [ "${#1}" -le 64 ] && mc_valid_handle "$1" || return 1
  case $1 in
    *[!A-Za-z0-9._-]*) return 1 ;;
  esac
}
valid_worker() { [ "${#1}" -le 64 ] && mc_valid_handle "$1"; }
valid_request() {
  [ "${#1}" -le 64 ] || return 1
  case $1 in
    '' | -* | *[!A-Za-z0-9-]*) return 1 ;;
  esac
}
valid_branch() {
  [ "${#1}" -le 200 ] || return 1
  case $1 in
    '' | -* | *[!A-Za-z0-9._/@=:-]*) return 1 ;;
  esac
}

case ${1:-} in
  --help | -h)
    help_text
    exit 0
    ;;
esac
[ $# -ge 1 ] || usage
verb=$1
shift
program='' host='' worker='' output=''
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case $1 in
    --program) program=$2 ;;
    --host) host=$2 ;;
    --worker) worker=$2 ;;
    --output) output=$2 ;;
    *) usage ;;
  esac
  shift 2
done
case $verb in
  watch) [ -n "$program" ] && [ -z "$host$worker$output" ] || usage ;;
  poll) [ -n "$program" ] && [ -n "$host" ] && [ -z "$worker$output" ] || usage ;;
  launched) [ -n "$host" ] && [ -n "$output" ] && [ -z "$worker" ] || usage ;;
  track) [ -n "$program" ] && [ -n "$host" ] && [ -n "$worker" ] && [ -z "$output" ] || usage ;;
  drop) [ -n "$host" ] && [ -n "$worker" ] && [ -z "$program$output" ] || usage ;;
  *) usage ;;
esac
if [ "$verb" = drop ]; then
  # Any name the channel takes: one that was never recorded drops nothing.
  mc_valid_handle "$worker" || mc_usage_fail "--worker takes a worker's name"
else
  [ -z "$host" ] || valid_host "$host" || mc_usage_fail "--host takes an alias of at most 64 letters, digits and . _ -"
  [ -z "$worker" ] || valid_worker "$worker" || mc_usage_fail "--worker takes a worker's name, at most 64 characters"
fi
mc_usable_tmpdir
case $verb in
  watch | poll | track) mc_require_program "$program" ;;
esac
home=$(mc_fleet_home) || mc_fail "cannot resolve the fleet home"
store=$(mc_remote_store "$home")
readers=''
at_exit() {
  for r in $readers; do
    ! running "$r" || kill -KILL "$r" 2>/dev/null
  done
  # Not the pipes: a writer still to open one would leave a plain file there.
  [ -z "$readers" ] || rm -f -- "$dir/ask.out" "$dir/ask.err" "$dir/ask.out.dd" "$dir/ask.err.dd"
  pw_lock_release_all
}
trap at_exit EXIT

# rewrite <host> <worker> [<line>]: the record without that worker's line, and
# with <line> when given. Names compare as strings: awk takes 1.1 and 1.10 for
# one number.
rewrite() {
  mkdir -p -- "${store%/*}" || mc_fail "cannot create ${store%/*}"
  pw_lock_acquire "$store.lock" || mc_fail "cannot take the lock on the remote worker record"
  rw_kept=''
  if [ -e "$store" ] || [ -L "$store" ]; then
    if [ -L "$store" ] || ! mc_format_ok "$store"; then
      mc_fail "the remote worker record has a missing or unknown format: $store"
    fi
    rw_kept=$(H=$1 W=$2 awk -F '\t' 'NR > 1 && !(($1 "") == (ENVIRON["H"] "") && ($2 "") == (ENVIRON["W"] ""))' "$store") || mc_fail "cannot read $store"
  fi
  {
    printf 'format\t%s\n' "$MC_FORMAT"
    [ -z "$rw_kept" ] || printf '%s\n' "$rw_kept"
    [ -z "${3:-}" ] || printf '%s\n' "$3"
  } | mc_write "$store" || mc_fail "cannot write $store"
  pw_lock_release "$store.lock" || mc_fail "cannot release the lock on the remote worker record"
}

# record <program> <worker> <unit> <branch>. An outage, or a failure here, said
# before this worker was recorded was not said of it, so the next one is said
# again.
record() {
  rewrite "$host" "$2" "$host	$2	$3	$4	$(mc_now)	$1"
  rm -f -- "$(mc_remote_dir "$home" "$1" "$host")/unread" "$home/mission-control/$1/remote-failed"
  printf 'tracked\t%s\t%s\n' "$host" "$2"
}

# near_program <the launch's --program>: the program of the session that
# launched, by what this host recorded of that session, never by what the
# other host printed.
near_program() {
  np_found=''
  set +f
  if [ -n "${PLANWRIGHT_MC_TOKEN:-}" ]; then
    for np_f in "$home"/mission-control/sessions/*; do
      [ -f "$np_f" ] && [ ! -L "$np_f" ] || continue
      # The token stays in the environment, never argv, which others can list.
      np_found=$(awk -F '\t' '
        $1 == "token" { t = $2 } $1 == "kind" { k = $2 } $1 == "program" { p = $2 }
        END { if ((t "") == (ENVIRON["PLANWRIGHT_MC_TOKEN"] "") && k == "mission-control") print p }' "$np_f")
      [ -z "$np_found" ] || break
    done
  fi
  if [ -z "$np_found" ] && mc_valid_uint "${CLAUDE_PID:-}" && [ "$CLAUDE_PID" -gt 1 ]; then
    np_start=$(mc_proc_start "$CLAUDE_PID")
    for np_f in "$home"/mission-control/*/holder; do
      if [ -L "$np_f" ] || ! mc_format_ok "$np_f"; then continue; fi
      # The start too: a holder long gone can name a pid now this session's.
      [ "$(mc_kv "$np_f" pid)" = "$CLAUDE_PID" ] && [ -n "$np_start" ] && [ "$(mc_kv "$np_f" pid-start)" = "$np_start" ] || continue
      np_p=${np_f%/holder}
      # Two records naming one process: no telling which.
      if [ -n "$np_found" ]; then
        np_found=''
        break
      fi
      np_found=${np_p##*/}
    done
  fi
  set -f
  if [ -z "$np_found" ] && [ -n "$1" ]; then
    np_list=$(/bin/bash "$script_dir/mc-program.sh" list) || return 1
    ! listed "$1" "$np_list" || np_found=$1
  fi
  mc_valid_program "$np_found" || return 1
  printf '%s\n' "$np_found"
}

# listed <line> <list>: the list holds that whole line.
listed() {
  case "
$2
" in
    *"
$1
"*) return 0 ;;
  esac
  return 1
}

# said <key>: the value of the launch output's one line for <key>; nothing
# when it has none, or two that differ, or ends with it: the launcher always
# prints more, so an output that stops there was cut, the value maybe too.
said() {
  K=$1 awk -F '\t' '
    $1 == "launch" && $2 == ENVIRON["K"] { if (n++ && ($3 "") != (v "")) bad = 1; v = $3; at = NR }
    END { if (n && !bad && at < NR) print v }' "$output"
}

# workers: the program's recorded workers on the host, <worker><TAB><dispatch
# epoch> each.
workers() {
  ws_rows=$(mc_remote_tracked "$home" "$program") || return 1
  printf '%s\n' "$ws_rows" | H=$host awk -F '\t' 'NF && ($1 "") == (ENVIRON["H"] "") { print $2 "\t" $3 }'
}

# headers: of a `pending` listing on stdin, `wait` or `dead`<TAB><worker><TAB>
# <id> per request, up to the bound, and `short` when the listing is more than
# that or not whole. A request's own lines start with `| `, `+ ` or `-- `
# (fleet-streamjson.sh pending_show), so none passes for a header. Its notices,
# the one of a dead worker among them, come before its content: a request with
# no content line after it was cut, and is left out.
headers() {
  awk -v max="$MAX_REQUESTS" -v cap="$MAX_BYTES" -v lines="$MAX_LINES" '
    NR > lines { short = 1; exit }
    { bytes += length($0) + 1; $0 = substr($0, 1, 400) }
    /^==/ {
      if (cur) short = 1
      cur = 0
      if ($1 != "==" || NF < 4 || n >= max) { short = 1; next }
      cur = 1
      name = substr($2, 1, 100) "\t" substr($3, 1, 100)
      state = "wait"
      next
    }
    /^-- worker dead/ { state = "dead" }
    cur && (/^[|+] / || /^-- request envelope unreadable/) { n++; print state "\t" name; cur = 0 }
    END { if (short || cur || bytes >= cap) print "short" }'
}

# unreadable <worker>...: of the listing's stderr on stdin, the workers asked
# about that it says it could not read, by its two ways of saying so. Exit 3
# when it says anything else that could be why it ended as it did: a shell that
# cannot fork ends with the same exit. ssh's own notes and a worker's pipe left
# unprobed are not. NF is no test for a blank line here: mawk leaves it 0 on a
# line none of whose fields was read yet.
unreadable() {
  ASKED=" $* " awk -v cap="$MAX_BYTES" -v lines="$MAX_LINES" '
    NR > lines { other = 1; exit }
    { bytes += length($0) + 1; $0 = substr($0, 1, 400); w = "" }
    /^[^ ]+: warning: no stream-json worker [^ ]+; skipped$/ { w = $(NF - 1); sub(/;$/, "", w) }
    /^[^ ]+: cannot read the receipt journal of worker [^ ]+$/ { w = $NF }
    w != "" { if (index(ENVIRON["ASKED"], " " w " ") && !seen[w]++) print w; next }
    /[^ \t]/ && !/^\*\* / && !/^Warning: / && !/^[^ ]+: could not probe the input pipe of worker / { other = 1 }
    END { exit (other || bytes >= cap) ? 3 : 0 }'
}

# keep <fifo> <file>: what comes through the fifo, up to the bound, dd's own
# report beside it. dd writes each piece as it reads it, so one that is ended
# loses nothing it took in.
keep() {
  exec dd bs=1024 count=$((MAX_BYTES / 1024)) <"$1" >"$2" 2>"$2.dd"
}

# running <pid>: it is still a job of this shell. Not `kill -0`: the id of one
# that ended may be another process by now.
running() {
  listed "$1" "$(jobs -pr)"
}

# kept <pid> <file>: that keep is over, and took in the whole stream. A process
# the read left behind can hold the stream open, so it gets a second, then is
# ended. Fails then, on a write that failed, and at the bound, which dd counts
# in pieces, small ones included.
kept() {
  k_n=0
  while running "$1" && [ "$k_n" -lt 10 ]; do
    sleep 0.1
    k_n=$((k_n + 1))
  done
  # KILL: a reader started with TERM ignored would not end by it.
  ! running "$1" || kill -KILL "$1" 2>/dev/null
  wait "$1" 2>/dev/null || return 1
  awk -v max=$((MAX_BYTES / 1024)) '/ records in$/ { split($1, r, "+"); if (r[1] + r[2] < max) ok = 1 } END { exit !ok }' "$2.dd"
}

# ask <worker>...: one bounded read of the host. Sets code, its exit; heard,
# its requests (headers); cut, 1 when the listing was not kept whole; unread,
# the workers it could not read, and sure, 1 when nothing else went wrong
# there. The bound is on the readers here, not on ssh: a limit on its files
# would reach a proxy's own log and a shared connection that outlives the read,
# and would not reach one that was there before. The files hold the requests'
# own text, so they are removed at once.
ask() {
  ask_files=("$dir/ask.out" "$dir/ask.err" "$dir/ask.out.dd" "$dir/ask.err.dd" "$dir/ask.out.in" "$dir/ask.err.in")
  rm -f -- "${ask_files[@]}"
  (umask 077 && mkfifo "$dir/ask.out.in" "$dir/ask.err.in" && : >"$dir/ask.out" && : >"$dir/ask.err") \
    || mc_fail "cannot prepare the read of host $host"
  keep "$dir/ask.out.in" "$dir/ask.out" &
  ask_outp=$!
  readers=$ask_outp
  keep "$dir/ask.err.in" "$dir/ask.err" &
  ask_errp=$!
  readers="$ask_outp $ask_errp"
  # The pipes are opened inside the bound: opening one waits for its reader.
  # shellcheck disable=SC2016 # expanded by that shell
  /bin/sh "$script_dir/bounded-run.sh" -k 5 "$secs" /bin/sh -c 'o=$1 e=$2; shift 2; exec "$@" >"$o" 2>"$e"' ask \
    "$dir/ask.out.in" "$dir/ask.err.in" /bin/sh "$script_dir/fleet-remote.sh" --host "$host" pending "$@" </dev/null >/dev/null 2>&1
  code=$?
  cut=0 sure=1
  kept "$ask_outp" "$dir/ask.out" || cut=1
  kept "$ask_errp" "$dir/ask.err" || sure=0
  heard=$(headers <"$dir/ask.out")
  ask_out=$?
  unread=$(unreadable "$@" <"$dir/ask.err")
  ask_err=$?
  rm -f -- "${ask_files[@]}"
  readers=''
  case $ask_out$ask_err in
    00) ;;
    03) sure=0 ;;
    *) mc_fail "cannot read back what host $host said" ;;
  esac
}

poll() {
  dir=$(mc_remote_dir "$home" "$program" "$host")
  mkdir -p -- "$dir" || mc_fail "cannot create the state directory of host $host"
  pw_lock_try "$dir/lock"
  case $? in
    0) ;;
    1) return 4 ;;
    *) mc_fail "cannot take the lock on host $host" ;;
  esac
  asked=$(workers) || mc_fail "cannot read $store"
  names=()
  while IFS='	' read -r w _; do
    ! valid_worker "$w" || names+=("$w")
  done <<EOF
$asked
EOF
  [ "${#names[@]}" -gt 0 ] || return 0
  secs=${PLANWRIGHT_MC_REMOTE_SECONDS:-45}
  if ! mc_valid_uint "$secs" || [ "${#secs}" -gt 3 ] || [ "$secs" -eq 0 ] || [ "$secs" -gt 600 ]; then secs=45; fi
  ask "${names[@]}"
  # Read again: a worker retired while the host was asked raises nothing.
  asked=$(workers) || mc_fail "cannot read $store"
  recorded=''
  while IFS='	' read -r w _; do
    recorded="$recorded$w
"
  done <<EOF
$asked
EOF
  now_waits='' now_dead='' short=$cut
  while IFS='	' read -r state w id; do
    case $state in
      '') continue ;;
      short)
        short=1
        continue
        ;;
    esac
    if ! valid_worker "$w" || ! valid_request "$id"; then
      short=1
      continue
    fi
    listed "$w" "$recorded" || continue
    case $state in
      wait) now_waits="$now_waits$w	$id
" ;;
      dead) now_dead="$now_dead$w	$id
" ;;
    esac
  done <<EOF
$heard
EOF
  # Whose earlier requests this read cannot settle: nobody's after a whole one,
  # those of the workers the host says it could not read, or everybody's.
  if [ "$code" = 0 ] && [ "$short" -eq 0 ]; then
    unsettled=''
  elif [ "$code" = 2 ] && [ "$short" -eq 0 ] && [ "$sure" -eq 1 ] && [ -n "$unread" ]; then
    unsettled=$unread
  else
    unsettled=$recorded
  fi
  known=''
  if [ -f "$dir/waiting" ]; then
    known=$(cat "$dir/waiting") || mc_fail "cannot read $dir/waiting"
  fi
  # The known list may shrink only by what this read settles, so one awk does it
  # all: a stage of a pipeline that failed would read as nothing known. Exit 9:
  # more than the bound, new requests left out before any known one.
  waiting=$(OPEN=$unsettled DEAD=$now_dead KNOWN=$known NEW=$now_waits awk -v max="$MAX_REQUESTS" '
    function keep(k) {
      if (k == "" || (k in dead) || seen[k]++) return
      if (n >= max) { over = 1; return }
      n++
      print k
    }
    BEGIN {
      c = split(ENVIRON["OPEN"], l, "\n"); for (i = 1; i <= c; i++) open[l[i]] = 1
      c = split(ENVIRON["DEAD"], l, "\n"); for (i = 1; i <= c; i++) dead[l[i]] = 1
      m = split(ENVIRON["NEW"], new, "\n"); for (i = 1; i <= m; i++) listed[new[i]] = 1
      c = split(ENVIRON["KNOWN"], l, "\n")
      for (i = 1; i <= c; i++) { split(l[i], f, "\t"); if ((f[1] in open) || (l[i] in listed)) keep(l[i]) }
      for (i = 1; i <= m; i++) keep(new[i])
      exit (over ? 9 : 0)
    }')
  case $? in
    0) ;;
    9) short=1 ;;
    *) mc_fail "cannot tell what waits on host $host" ;;
  esac
  # The list is written before any event, so an event never names a request
  # the gone rule cannot find.
  { [ -z "$waiting" ] || printf '%s\n' "$waiting"; } | mc_write "$dir/waiting" || mc_fail "cannot write $dir/waiting"
  rc=0
  # The dispatch time is part of the key: a worker recorded anew is raised anew.
  # A death is marked with a word no request id can be.
  waits_at=$(dated "$waiting") || mc_fail "cannot date what waits on host $host"
  dead_at=$(dated "$now_dead") || mc_fail "cannot date what waits on host $host"
  live=''
  while IFS='	' read -r w id at; do
    [ -n "$w" ] || continue
    live="$live$w	$id	$at
"
    mc_announce "$program" "$dir/announced" "$w	$id	$at" pending-prompt "$w" \
      "worker $w on host $host waits on a decision, request $id; fleet-remote.sh --host $host answer $w $id --allow or --deny settles it" \
      || rc=1
  done <<EOF
$waits_at
EOF
  while IFS='	' read -r w id at; do
    [ -n "$w" ] || continue
    live="$live$w	!dead	$at
"
    mc_announce "$program" "$dir/announced" "$w	!dead	$at" stream-json-worker-dead "$w" \
      "worker $w on host $host died with a request pending, which nobody can answer any more; fleet-remote.sh --host $host retire $w closes it" \
      || rc=1
  done <<EOF
$dead_at
EOF
  # The death of a worker this read does not speak for stays said.
  if [ -f "$dir/announced" ]; then
    while IFS='	' read -r w id at; do
      if [ "$id" = '!dead' ] && listed "$w" "$unsettled"; then
        live="$live$w	$id	$at
"
      fi
    done <"$dir/announced"
  fi
  mc_announce_prune "$dir/announced" "$live" || rc=1
  say_unread || rc=1
  return "$rc"
}

# dated <worker/id lines>: each with its worker's dispatch time as recorded.
dated() {
  ASKED=$asked LINES_OF=$1 awk 'BEGIN {
    c = split(ENVIRON["ASKED"], l, "\n"); for (i = 1; i <= c; i++) { split(l[i], f, "\t"); at[f[1]] = f[2] }
    c = split(ENVIRON["LINES_OF"], l, "\n")
    for (i = 1; i <= c; i++) if (l[i] != "") { split(l[i], f, "\t"); if (f[1] in at) print l[i] "\t" at[f[1]] }
  }'
}

# say_unread: one event for a read that failed or fell short, by what it left
# unknown. An outage that follows an incomplete answer is news of its own; an
# incomplete answer after an outage ends it.
say_unread() {
  su_drop="mc-remote.sh drop --host $host --worker <worker> forgets one that is gone"
  if [ "$code" = 0 ] && [ "$short" -eq 0 ]; then
    mc_announce_prune "$dir/unread" ""
    return $?
  elif [ "$code" = 0 ] || [ "$code" = 2 ]; then
    # Two states of the same workers, each said once until those change: what
    # else is wrong can come and go with every read. The worse one says all that
    # the other would.
    su_names=$(printf '%s\n' "$unread" | sort | tr '\n' ' ')
    su_said=''
    [ ! -f "$dir/unread" ] || su_said=$(awk '$0 != "unknown"' "$dir/unread") || return 1
    su_live="partial $su_names
open $su_names"
    if [ "$short" -eq 0 ] && [ "$sure" -eq 1 ] && [ -n "$unread" ]; then
      su_key="partial $su_names"
      su_text="what waits on host $host is only partly known: it cannot read $(printf '%s\n' "$unread" | awk 'NR <= 3 { printf "%s%s", s, $0; s = ", " } END { if (NR > 3) printf " and %d more", NR - 3 }'); $su_drop"
      ! listed "open $su_names" "$su_said" || su_key="open $su_names"
      ! listed "$su_key" "$su_said" || su_live=$su_said
    else
      su_key="open $su_names"
      # It can lack names, so it does not end what was said of others.
      su_live="$su_said
$su_key"
      su_text="what waits on host $host is only partly known: its answer was incomplete, or listed more than $MAX_REQUESTS requests, so none counts as settled and a prompt there may be unheard"
      # One name: with more, the text could outgrow an event's.
      [ -z "$unread" ] || su_text="$su_text; it cannot read $(printf '%s\n' "$unread" | awk 'NR == 1 { printf "%s", $0 } END { if (NR > 1) printf " and %d more", NR - 1 }'); $su_drop"
    fi
    mc_announce "$program" "$dir/unread" "$su_key" keeper-sweep-failed "$host" "$su_text" \
      && mc_announce_prune "$dir/unread" "$su_live"
    return $?
  fi
  case $code in
    124) su_text="it did not answer within ${secs}s" ;;
    255) su_text="it cannot be reached" ;;
    *) su_text="reading it ended with exit $code" ;;
  esac
  mc_announce "$program" "$dir/unread" unknown keeper-sweep-failed "$host" \
    "what waits on host $host is unknown: $su_text, so a prompt of a worker launched there may be unheard. It is asked again at every pass; this is said once until a read succeeds"
}

case $verb in
  track)
    record "$program" "$worker" - -
    ;;
  drop)
    [ -e "$store" ] || [ -L "$store" ] || exit 0
    rewrite "$host" "$worker"
    ;;
  launched)
    [ -f "$output" ] && [ -r "$output" ] || mc_fail "cannot read the launch output"
    worker=$(said name)
    valid_worker "$worker" || mc_fail "the launch output names no worker"
    case $(said backend) in
      '' | stream-json) ;;
      *) exit 0 ;;
    esac
    near=$(near_program "$program") || mc_fail "no program of this host is known to have launched it"
    unit=$(said scope)
    mc_valid_handle "$unit" || unit=-
    branch=$(said branch)
    valid_branch "$branch" || branch=-
    record "$near" "$worker" "$unit" "$branch"
    ;;
  watch)
    tracked=$(mc_remote_tracked "$home" "$program") || mc_fail "cannot read $store"
    rc=0
    busy=0
    pids=''
    while IFS= read -r host; do
      valid_host "$host" || continue
      /bin/bash "$script_dir/mc-remote.sh" poll --program "$program" --host "$host" </dev/null &
      pids="$pids $!"
    done <<EOF
$(printf '%s\n' "$tracked" | awk -F '\t' 'NF && !seen[$1]++ { print $1 }')
EOF
    [ -n "$pids" ] || exit 0
    for pid in $pids; do
      wait "$pid"
      case $? in
        0) ;;
        4) busy=1 ;;
        *) rc=1 ;;
      esac
    done
    # A host another read still has says nothing of how that read ends.
    [ "$rc" -ne 0 ] || [ "$busy" -eq 0 ] || exit 0
    failed="$home/mission-control/$program/remote-failed"
    if [ "$rc" -eq 0 ]; then
      mc_announce_prune "$failed" "" || rc=1
    else
      mc_announce "$program" "$failed" failed keeper-sweep-failed remote-prompts \
        "a read of the hosts workers were launched on ended with an error on this side, so a prompt there may be unheard; mc-remote.sh watch --program $program run by hand shows why"
    fi
    exit "$rc"
    ;;
  poll)
    poll
    ;;
esac
