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

WHAT A HOST SAID is kept under <runtime>/remote/<host>/: `waiting`, one
<worker><TAB><request id> line per request known to wait there; `announced`,
the requests already raised; `unread`, while an outage is on.

Usage:
  mc-remote.sh watch --program <p>
      ask every host the record names for the program, all at once, and wait
      for the reads; with no record it opens no connection.
      scripts/mc-keeper.sh starts it beside each of its passes and does not
      wait for it
  mc-remote.sh poll --program <p> --host <alias>
      one host's read: `fleet-remote.sh --host <alias> pending <worker>...`,
      cut after 45 seconds (PLANWRIGHT_MC_REMOTE_SECONDS sets another whole
      number, at most 600). Each request of a recorded worker is one
      pending-prompt event, raised once, its subject the worker, its text the
      host, the worker, the request id and the command that answers it. Only
      names and ids that fit their grammar are used, and nothing else the
      host prints. A read that fails or is cut settles nothing: what was
      known to wait still waits, and one keeper-sweep-failed event, subject
      the host, says that what waits there is unknown, once until a read
      succeeds. A read the host could only partly make (its exit 2, or a line
      outside the grammar) raises what it lists, settles nothing, and is said
      the same way. A host whose last read is still running is left to it.
      Prints announced<TAB><kind><TAB><subject> per event
  mc-remote.sh launched --host <alias> [--program <p>] --output <file>
      what fleet-remote.sh runs after a launch, <file> the launch's output,
      which names the worker, its scope (the unit) and, where it says so, its
      branch. The program is the launching session's: its registry row's (by
      PLANWRIGHT_MC_TOKEN), else that of the one holder record naming its
      process (CLAUDE_PID), else --program, the launch's own, when it is
      configured here
  mc-remote.sh track --program <p> --host <alias> --worker <w>
      record a worker by hand: one launched before this record existed, or
      whose launch could not be recorded. Prints tracked<TAB><host><TAB><w>
  mc-remote.sh drop --host <alias> --worker <w>
      forget a worker, whichever program's; its events then read as gone
      (mc-event.sh prune --gone). fleet-remote.sh runs it after a stop or a
      retire that succeeded; by hand it is for a worker closed on its own
      host. Dropping one with no line does nothing

Exit codes: 0 done; 1 a store that cannot be read or written, a refused
event, or a launch that names no worker or no program of this host; 2 usage;
3 the program is not configured. A host that cannot be read is not a failure.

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
[ -z "$host" ] || valid_host "$host" || mc_usage_fail "--host takes an alias of at most 64 letters, digits and . _ -"
[ -z "$worker" ] || valid_worker "$worker" || mc_usage_fail "--worker takes a worker's name, at most 64 characters"
mc_usable_tmpdir
case $verb in
  watch | poll | track) mc_require_program "$program" ;;
esac
home=$(mc_fleet_home) || mc_fail "cannot resolve the fleet home"
store=$(mc_remote_store "$home")
trap pw_lock_release_all EXIT

# rewrite <host> <worker> [<line>]: the record without that worker's line, and
# with <line> when given.
rewrite() {
  mkdir -p -- "${store%/*}" || mc_fail "cannot create ${store%/*}"
  pw_lock_acquire "$store.lock" || mc_fail "cannot take the lock on the remote worker record"
  rw_kept=''
  if [ -e "$store" ] || [ -L "$store" ]; then
    if [ -L "$store" ] || ! mc_format_ok "$store"; then
      mc_fail "the remote worker record has a missing or unknown format: $store"
    fi
    rw_kept=$(H=$1 W=$2 awk -F '\t' 'NR > 1 && !($1 == ENVIRON["H"] && $2 == ENVIRON["W"])' "$store") || mc_fail "cannot read $store"
  fi
  {
    printf 'format\t%s\n' "$MC_FORMAT"
    [ -z "$rw_kept" ] || printf '%s\n' "$rw_kept"
    [ -z "${3:-}" ] || printf '%s\n' "$3"
  } | mc_write "$store" || mc_fail "cannot write $store"
  pw_lock_release "$store.lock" || mc_fail "cannot release the lock on the remote worker record"
}

# record <program> <worker> <unit> <branch>
record() {
  rewrite "$host" "$2" "$host	$2	$3	$4	$(mc_now)	$1"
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
        END { if (t == ENVIRON["PLANWRIGHT_MC_TOKEN"] && k == "mission-control") print p }' "$np_f")
      [ -z "$np_found" ] || break
    done
  fi
  if [ -z "$np_found" ] && mc_valid_uint "${CLAUDE_PID:-}" && [ "$CLAUDE_PID" -gt 1 ]; then
    for np_f in "$home"/mission-control/*/holder; do
      [ -f "$np_f" ] && [ ! -L "$np_f" ] || continue
      [ "$(mc_kv "$np_f" pid)" = "$CLAUDE_PID" ] || continue
      np_p=${np_f%/holder}
      # Two records naming one process: a stale one, and no telling which.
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
    case "
$np_list
" in
      *"
$1
"*) np_found=$1 ;;
    esac
  fi
  mc_valid_program "$np_found" || return 1
  printf '%s\n' "$np_found"
}

# said <key>: the value of the launch output's one line for <key>; nothing
# when it has none, or two that differ.
said() {
  K=$1 awk -F '\t' '
    $1 == "launch" && $2 == ENVIRON["K"] { if (n++ && $3 != v) bad = 1; v = $3 }
    END { if (n && !bad) print v }' "$output"
}

# workers: the program's recorded workers on the host, one per line.
workers() {
  ws_rows=$(mc_remote_tracked "$home" "$program") || return 1
  printf '%s\n' "$ws_rows" | H=$host awk -F '\t' 'NF && $1 == ENVIRON["H"] { print $2 }'
}

# known <file>: a kept list, or nothing when there is none.
known() { [ ! -f "$1" ] || awk 'NF' "$1"; }

poll() {
  dir=$(mc_runtime "$program") || mc_fail "cannot resolve the runtime directory"
  dir="$dir/remote/$host"
  mkdir -p -- "$dir" || mc_fail "cannot create the state directory of host $host"
  pw_lock_try "$dir/lock"
  case $? in
    0) ;;
    1) return 0 ;;
    *) mc_fail "cannot take the lock on host $host" ;;
  esac
  asked=$(workers) || mc_fail "cannot read $store"
  names=()
  while IFS= read -r w; do
    ! valid_worker "$w" || names+=("$w")
  done <<EOF
$asked
EOF
  [ "${#names[@]}" -gt 0 ] || return 0
  secs=${PLANWRIGHT_MC_REMOTE_SECONDS:-45}
  if ! mc_valid_uint "$secs" || [ "$secs" -eq 0 ] || [ "$secs" -gt 600 ]; then secs=45; fi
  # The header lines alone; a request's own text is never kept. A header past
  # the cap reads as one outside the grammar.
  said=$(
    set -o pipefail
    /bin/sh "$script_dir/bounded-run.sh" -k 5 "$secs" /bin/sh "$script_dir/fleet-remote.sh" --host "$host" pending "${names[@]}" 2>/dev/null </dev/null \
      | awk '/^== / { if (++n <= 200) print substr($0, 1, 300); else if (n == 201) print "== !" }'
  )
  code=$?
  # Read again: a worker retired while the host was asked raises nothing.
  asked=$(workers) || mc_fail "cannot read $store"
  waiting=''
  whole=1
  [ "$code" -eq 0 ] || whole=0
  while read -r _ w id _; do
    [ -n "$w" ] || continue
    if ! valid_worker "$w" || ! valid_request "$id"; then
      whole=0
      continue
    fi
    case "
$asked
" in
      *"
$w
"*) waiting="$waiting$w	$id
" ;;
    esac
  done <<EOF
$said
EOF
  rc=0
  # The list is written before any event, so an event never names a request
  # the gone rule cannot find. Only a whole read takes a request off it.
  if [ "$whole" -eq 1 ]; then
    printf '%s' "$waiting" | mc_write "$dir/waiting" || mc_fail "cannot write $dir/waiting"
  elif [ -n "$waiting" ]; then
    kept=$(known "$dir/waiting") || mc_fail "cannot read $dir/waiting"
    printf '%s\n%s' "$kept" "$waiting" | awk 'NF && !seen[$0]++' | mc_write "$dir/waiting" || mc_fail "cannot write $dir/waiting"
  fi
  while IFS='	' read -r w id; do
    [ -n "$w" ] || continue
    mc_announce "$program" "$dir/announced" "$w	$id" pending-prompt "$w" \
      "worker $w on host $host waits on a decision, request $id; fleet-remote.sh --host $host answer $w $id --allow or --deny settles it" \
      || rc=1
  done <<EOF
$waiting
EOF
  if [ "$whole" -eq 1 ]; then
    mc_announce_prune "$dir/announced" "$waiting" || rc=1
    mc_announce_prune "$dir/unread" "" || rc=1
    return "$rc"
  fi
  case $code in
    0 | 2) why="what waits on host $host is only partly known, its answer being incomplete: a worker recorded here may be gone there; fleet-remote.sh --host $host pending shows what it can read, and mc-remote.sh drop --host $host --worker <worker> forgets one that is gone" ;;
    124) why="what waits on host $host is unknown: it did not answer within ${secs}s, so a prompt of a worker launched there may be unheard" ;;
    255) why="what waits on host $host is unknown: it cannot be reached, so a prompt of a worker launched there may be unheard" ;;
    *) why="what waits on host $host is unknown: reading it ended with exit $code, so a prompt of a worker launched there may be unheard" ;;
  esac
  mc_announce "$program" "$dir/unread" unread keeper-sweep-failed "$host" \
    "$why. It is asked again at every pass; this is said once until a read succeeds" || rc=1
  return "$rc"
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
    pids=''
    while IFS= read -r host; do
      valid_host "$host" || continue
      /bin/bash "$script_dir/mc-remote.sh" poll --program "$program" --host "$host" </dev/null &
      pids="$pids $!"
    done <<EOF
$(printf '%s\n' "$tracked" | awk -F '\t' 'NF && !seen[$1]++ { print $1 }')
EOF
    for pid in $pids; do
      wait "$pid" || rc=1
    done
    exit "$rc"
    ;;
  poll)
    poll || exit 1
    ;;
esac
