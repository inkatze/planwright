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
      host names the workers it could not read, their requests alone are left
      as they were and the others' are settled; an answer incomplete in any
      other way settles nothing. Either is said the same way, once. A host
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
trap pw_lock_release_all EXIT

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

# record <program> <worker> <unit> <branch>. An outage said before this worker
# was recorded was not said of it, so the next failing read says it again.
record() {
  rewrite "$host" "$2" "$host	$2	$3	$4	$(mc_now)	$1"
  rm -f -- "$(mc_remote_dir "$home" "$1" "$host")/unread"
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
# (fleet-streamjson.sh pending_show), so none passes for a header, and a header
# has a tool after the id, so a cut one is not taken for a shorter id.
headers() {
  awk -v max="$MAX_REQUESTS" -v cap="$MAX_BYTES" '
    { bytes += length($0) + 1 }
    /^==/ {
      cur = 0
      if ($1 != "==" || NF < 4 || n >= max) { short = 1; next }
      cur = ++n
      name[n] = substr($2, 1, 100) "\t" substr($3, 1, 100)
      next
    }
    /^-- worker dead/ && cur { dead[cur] = 1 }
    END {
      for (i = 1; i <= n; i++) print ((i in dead) ? "dead" : "wait") "\t" name[i]
      if (short || bytes >= cap) print "short"
    }'
}

# unreadable <worker>...: of the listing's stderr on stdin, the workers asked
# about that it says it could not read, by its two ways of saying so.
unreadable() {
  ASKED=" $* " awk '
    / no stream-json worker [^ ]+; skipped$/ { w = $(NF - 1); sub(/;$/, "", w) }
    / cannot read the receipt journal of worker [^ ]+$/ { w = $NF }
    w != "" { if (index(ENVIRON["ASKED"], " " w " ") && !seen[w]++) print w; w = "" }'
}

# ask <worker>...: one bounded read of the host, into ask.headers, ask.unread
# and ask.code. The three streams stay apart, and nothing the read starts keeps
# one of them open.
ask() {
  rm -f -- "$dir/ask.code"
  {
    {
      /bin/sh "$script_dir/bounded-run.sh" -k 5 "$secs" /bin/sh "$script_dir/fleet-remote.sh" --host "$host" pending "$@" 2>&3 3>&- </dev/null
      printf '%s\n' "$?" >"$dir/ask.code"
    } | head -c "$MAX_BYTES" | headers >"$dir/ask.headers"
  } 3>&1 | head -c 65536 | unreadable "$@" >"$dir/ask.unread"
}

poll() {
  dir=$(mc_remote_dir "$home" "$program" "$host")
  mkdir -p -- "$dir" || mc_fail "cannot create the state directory of host $host"
  pw_lock_try "$dir/lock"
  case $? in
    0) ;;
    1) return 0 ;;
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
  if ! code=$(cat "$dir/ask.code") || ! heard=$(cat "$dir/ask.headers") || ! unread=$(cat "$dir/ask.unread"); then
    mc_fail "cannot read back what host $host said"
  fi
  # Read again: a worker retired while the host was asked raises nothing.
  asked=$(workers) || mc_fail "cannot read $store"
  recorded=$(printf '%s\n' "$asked" | awk -F '\t' 'NF { print $1 }')
  now_waits='' now_dead='' short=0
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
  elif [ "$code" = 2 ] && [ "$short" -eq 0 ] && [ -n "$unread" ]; then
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
  # more than the bound, the earliest known kept.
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
      c = split(ENVIRON["KNOWN"], l, "\n")
      for (i = 1; i <= c; i++) { split(l[i], f, "\t"); if (f[1] in open) keep(l[i]) }
      c = split(ENVIRON["NEW"], l, "\n"); for (i = 1; i <= c; i++) keep(l[i])
      exit over ? 9 : 0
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
  live=''
  while IFS='	' read -r w id at; do
    [ -n "$w" ] || continue
    live="$live$w	$id	$at
"
    mc_announce "$program" "$dir/announced" "$w	$id	$at" pending-prompt "$w" \
      "worker $w on host $host waits on a decision, request $id; fleet-remote.sh --host $host answer $w $id --allow or --deny settles it" \
      || rc=1
  done <<EOF
$(dated "$waiting")
EOF
  while IFS='	' read -r w id at; do
    [ -n "$w" ] || continue
    live="$live$w	dead	$at
"
    mc_announce "$program" "$dir/announced" "$w	dead	$at" stream-json-worker-dead "$w" \
      "worker $w on host $host died with a request pending, which nobody can answer any more; fleet-remote.sh --host $host retire $w closes it" \
      || rc=1
  done <<EOF
$(dated "$now_dead")
EOF
  # A read that settled nobody may have missed a worker already said to be dead.
  if [ "$code" = 0 ] || [ "$unsettled" != "$recorded" ]; then
    mc_announce_prune "$dir/announced" "$live" || rc=1
  fi
  say_unread || rc=1
  return "$rc"
}

# dated <worker/id lines>: each with its worker's dispatch time as recorded.
dated() {
  {
    printf '%s\n' "$asked" | awk 'NF { print "A\t" $0 }'
    printf '%s\n' "$1" | awk 'NF { print "R\t" $0 }'
  } | awk -F '\t' '$1 == "A" { at[$2] = $3; next } ($2 in at) { print $2 "\t" $3 "\t" at[$2] }'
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
    if [ "$short" -eq 0 ] && [ -n "$unread" ]; then
      su_key="partial $(printf '%s\n' "$unread" | sort | tr '\n' ' ')"
      su_text="what waits on host $host is only partly known: it cannot read $(printf '%s\n' "$unread" | awk 'NR <= 3 { printf "%s%s", s, $0; s = ", " } END { if (NR > 3) printf " and %d more", NR - 3 }'); $su_drop"
    else
      su_key=partial
      su_text="what waits on host $host is only partly known: its answer was incomplete, or listed more than $MAX_REQUESTS requests, so none counts as settled"
    fi
    mc_announce "$program" "$dir/unread" "$su_key" keeper-sweep-failed "$host" "$su_text" \
      && mc_announce_prune "$dir/unread" "$su_key"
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
      wait "$pid" || rc=1
    done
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
    poll || exit 1
    ;;
esac
