#!/usr/bin/env bash
# mc-watch.sh — mission control's watcher runner: the daemon that arms every
# enabled duty's watchers at their cadence, re-arms one that stopped (the
# stop itself an event), keeps the source snapshots and the budget file
# current, and drives the wake relay and the failsafe tick. Every step is a
# script; none calls a model.
#
# `mc-watch.sh --help` prints the contract: verbs, outputs, exit codes.
set -u
set -f
LC_ALL=C
export LC_ALL
unset CDPATH

prog=mc-watch
FLAP_STOPS=3
FLAP_WINDOW=3600
# How long one pass waits for the wake relay, and again for the tick, and how
# long one cut short there may take to finish the wake it is sending before it
# is killed. Well over what a relay takes on a store of thousands of events: a
# bound it cannot meet would cut it at every pass and deliver nothing.
WAKE_SECONDS=120
WAKE_GRACE=15
# A step of a pass that takes longer than this has its time logged.
SLOW_SECONDS=5
# How often a pass drops the prompt events already settled, and how old one is
# by then: a wake being sent may still name a newer one.
SETTLED_SECONDS=3600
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

usage() {
  mc_usage_fail "usage: mc-watch.sh pass|status --program <p> [--now <epoch>] | run --program <p> [--once] | stop --program <p>"
}

help_text() {
  cat <<'HELP'
mc-watch.sh — mission control's watcher runner: the daemon that arms every
enabled duty's watchers at their cadence, re-arms one that stopped (the
stop itself an event), keeps the source snapshots and the budget file
current, and drives the wake relay and the failsafe tick. Every step is a
script; none calls a model.

A WATCHER is a catalog entry's script (scripts/mc-duties.sh watchers: the
armed duties' <id>, <script>, <cadence>, <cost>), resolved against the
planwright root and then the program's repositories. Armed, it runs in its
own detached loop process (`mc-watch.sh loop`), once per cadence, with
PLANWRIGHT_MC_PROGRAM and PLANWRIGHT_MC_DUTY set; each stdout line of the
form
  event<TAB><kind><TAB><subject>[<TAB><text>]
becomes an event (scripts/mc-event.sh emit) and every other line is
ignored; a line the event store refuses is counted, not dropped silently.
A loop re-checks the fleet daemon gate before each run and skips the run
while the gate is closed, doubles its cadence at any budget rung above
normal (and when the budget file cannot be read), and exits once its
record is gone. Stopping a loop stops the watcher run it is waiting on,
with that run's own children where setsid or perl can give the loop a
session of its own.

THE CORE keeps a record of the runner and of each loop with the install it
runs from (`planwright sessions record`; `planwright doctor processes`
prints them). Before a runner takes its lock it has the core end this
program's runner and loops of any other install, with all they started, and
does not start beside one that would not end (exit 1). The core does that
only once its session path is live; until then, and with no core installed,
the runner starts as it always did.

THE RECORD of an armed watcher is <runtime>/watchers/<slot>.rec, the slot
derived from the duty and the script:
  <pid><TAB><armed epoch><TAB><duty><TAB><script><TAB><cadence><TAB><cost>
<slot>.last holds `<epoch><TAB><exit><TAB><refused events>` of its latest
run, <slot>.stops `<epoch> <pid>:<armed epoch>` per stop within an hour
of its latest,
<slot>.failing the epoch a failure streak was raised, and <slot>.log the
loop's stderr. A pid is only trusted, or signalled,
while that process's whole argument list is this runner's loop for that
slot.

A PASS holds the program's runner lock (<runtime>/runner.lock, through
scripts/lock-lib.sh), so two runners never interleave, and in order:
  1. the fleet daemon gate (scripts/fleet-daemon-gate.sh): paused prints
     `paused` (`blocked<TAB><exit>` for a broken gate) and arms, re-arms
     and sends nothing;
  2. the budget (scripts/mc-budget.sh report, which rewrites the budget
     file): pause-watchers stops high-cost watchers, hold-dispatch and
     handover stop medium-cost ones too, and a watcher above its duty's
     spend class is not armed;
  3. each watcher: running, armed, or stopped and re-armed, the stop
     emitted as a `watcher-stopped` event before the re-arm (routine: it
     wakes nobody), and a third stop of one watcher inside an hour as a
     `watcher-failing` event too, once per streak; a live one whose
     catalog cadence or cost changed is restarted on the new values, and
     one whose mc-watch.sh is another install than the one making the pass
     (older or newer: a pass moves every loop onto its own) is restarted
     on this install (both `updated`, no event); a script that does not
     resolve, or a cadence that does not parse, is reported unresolvable and neither armed nor
     evented, a live loop for it stopped; a record no longer in the
     catalog's armed set is disarmed;
  4. old events pruned (scripts/mc-event.sh prune), the snapshots
     (scripts/mc-snapshot.sh refresh), the due follow-ups raised as events
     (scripts/mc-followups.sh raise) and, once an hour and only when that
     raised every one due, the pending-prompt events over an hour old whose
     requests are all settled dropped (the prune's --gone rule, which keeps
     one it cannot judge; printed as
     `event<TAB>settled<TAB>pruned<TAB><n>`), the wake relay and the tick
     (scripts/mc-wake.sh relay, tick), each of these two stopped after two
     minutes, and killed 15 seconds later if still running, so a hung one
     cannot hold up the next pass: that prints
     `wake<TAB>cut<TAB>relay|tick<TAB><seconds>` and fails the pass, and
     what was not delivered stays pending for the next one.
A step that took over five seconds adds `slow<TAB><step><TAB><seconds>`, the
step being duties, budget, watchers (when it did not fail), prune, snapshot,
followups, settled, relay or tick.
One line per act: armed, rearmed, updated, running (with `unverified` when the
process table could not be read for its pid, and nothing is re-armed),
paused (with the rung or the spend class), unresolvable, disarmed, stopped
and failing (each with the event id), then the event, snapshot and wake scripts' own lines
prefixed `event`, `snapshot`, `followup` and `wake`. A pass whose lock another runner
holds prints `busy`.

Usage:
  mc-watch.sh pass --program <p> [--now <epoch>]
  mc-watch.sh run --program <p> [--once]
      hold the runner lock and make a pass every
      mission_control_runner_interval until killed; --once makes one pass
      and exits with its status. A failed pass is reported and retried at
      the next interval. A TERM to the runner's pid ends it at once while
      it sleeps, and once the pass in flight finishes otherwise; a signal
      to its whole process group stops the pass where it is.
  mc-watch.sh status --program <p> [--now <epoch>]
      watcher<TAB><duty><TAB><script><TAB><cadence><TAB><cost><TAB>running|stopped|unverified
        <TAB><seconds since the last run|-><TAB><seconds until the next|->
        <TAB><last exit|-><TAB><events refused in the last run|->
      one line per record; a next-run time already passed is negative, the
      watcher's expiry
  mc-watch.sh stop --program <p>
      stop every armed watcher and drop its record, printing
      disarmed<TAB><duty> per watcher; under the runner lock, so with a
      runner live it prints `busy` and exits 1 (stop the runner first). A
      program no longer configured can still be stopped; one with no
      runtime state here exits 3.
  mc-watch.sh loop --program <p> --slot <slot>      (internal)

Exit codes: 0 done; 1 a catalog, budget or store failure, an unresolvable
watcher, a blocked daemon gate, an event, snapshot or wake step that
failed, a process of another install that would not end, or stop beside a
live runner; 2 usage; 3 the program is not configured.

Portable bash 3.2 / BSD tooling.
HELP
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
program=""
slot=""
now=""
once=0
while [ $# -gt 0 ]; do
  case $1 in
    --program | --slot | --now)
      [ $# -ge 2 ] || usage
      case $1 in
        --program) program=$2 ;;
        --slot) slot=$2 ;;
        --now) now=$2 ;;
      esac
      shift 2
      ;;
    --once)
      once=1
      shift
      ;;
    *) usage ;;
  esac
done
[ -n "$program" ] || usage
mc_usable_tmpdir
mc_now_arg "$now"
case $slot in
  *[!a-z0-9.-]*) mc_usage_fail "invalid slot" ;;
esac
# A program dropped from configuration can still be stopped; one that never
# ran here has nothing to stop.
if [ "$verb" = stop ]; then
  mc_valid_program "$program" || mc_usage_fail "invalid program name '$(sanitize_printable "$program")'"
  st_home=$(mc_fleet_home) || mc_fail "cannot resolve the fleet home"
  if [ ! -d "$st_home/mission-control/$program" ]; then
    printf '%s\n' "$prog: program '$program' has no runtime state here" >&2
    exit 3
  fi
else
  mc_require_program "$program"
  PLANWRIGHT_MC_CHECKED=$program
  export PLANWRIGHT_MC_CHECKED
fi
runtime=$(mc_runtime "$program") || mc_fail "cannot create the runtime directory for '$program'"
wdir="$runtime/watchers"
mkdir -p "$wdir" || mc_fail "cannot create the watcher directory"
now_args=()
[ -z "$now" ] || now_args=(--now "$now")

slot_of() { # slot_of <duty> <script>
  printf '%s.%s\n' "$1" "$(printf '%s\t%s' "$1" "$2" | cksum | awk '{ print $1 }')"
}

# slots: the slot of every record, one per line.
slots() {
  set +f
  for sl_f in "$wdir"/*.rec; do
    [ -f "$sl_f" ] || continue
    sl_s=${sl_f##*/}
    printf '%s\n' "${sl_s%.rec}"
  done
  set -f
}

# ours <pid> <slot>: 0 the pid is a runner loop for the slot, 1 it is not,
# 2 the process table could not be read for a live pid. The script's path
# may be spelled any way (a symlinked root, another install), but it is an
# absolute path to an existing mc-watch.sh, run by /bin/bash with exactly the
# loop's arguments after it. A loop whose install was removed since is not
# recognized; it exits at its next wake, its record already gone. On a 0,
# ou_path is the loop's mc-watch.sh, so a pass can tell another install's.
ours() {
  mc_valid_uint "$1" || return 1
  kill -0 "$1" 2>/dev/null || return 1
  # busybox ps takes neither -p nor -ww, so procfs is read where it exists;
  # BSD ps cuts an argument list to the terminal's width without -ww.
  if [ -r "/proc/$1/cmdline" ]; then
    ou_args=$(tr '\0' ' ' 2>/dev/null <"/proc/$1/cmdline") || {
      kill -0 "$1" 2>/dev/null && return 2
      return 1
    }
    ou_args=${ou_args% }
  else
    ou_args=$(ps -ww -o args= -p "$1" 2>/dev/null) || ou_args=$(ps -o args= -p "$1" 2>/dev/null) || {
      kill -0 "$1" 2>/dev/null && return 2
      return 1
    }
  fi
  ou_tail=" loop --program $program --slot $2"
  case $ou_args in
    "/bin/bash "*"/mc-watch.sh$ou_tail") ;;
    *) return 1 ;;
  esac
  ou_path=${ou_args#/bin/bash }
  ou_path=${ou_path%"$ou_tail"}
  case $ou_path in
    /*/mc-watch.sh) [ -f "$ou_path" ] ;;
    *) return 1 ;;
  esac
}

# runs_loop <pid> <slot>: the 0 of ours for a loop started as this script
# starts one, from procfs with no process started, for a reader that asks about
# every watcher at once. A failure says only that ours has to be asked.
runs_loop() {
  mc_valid_uint "$1" && kill -0 "$1" 2>/dev/null && [ -r "/proc/$1/cmdline" ] || return 1
  {
    IFS= read -r -d '' rl_shell && IFS= read -r -d '' rl_path && IFS= read -r -d '' rl_verb \
      && IFS= read -r -d '' rl_p && IFS= read -r -d '' rl_program \
      && IFS= read -r -d '' rl_s && IFS= read -r -d '' rl_slot || return 1
    ! IFS= read -r -d '' rl_more && [ -z "$rl_more" ] || return 1
  } 2>/dev/null <"/proc/$1/cmdline" || return 1
  [ "$rl_shell $rl_verb $rl_p $rl_program $rl_s $rl_slot" = "/bin/bash loop --program $program --slot $2" ] || return 1
  case $rl_path in
    /*/mc-watch.sh) [ -f "$rl_path" ] ;;
    *) return 1 ;;
  esac
}

record_pid() { [ -f "$wdir/$1.rec" ] && cut -f1 "$wdir/$1.rec" | head -n 1; }

stop_slot() {
  ss_pid=$(record_pid "$1")
  rm -f "$wdir/$1.rec" "$wdir/$1.last" "$wdir/$1.stops" "$wdir/$1.failing"
  if [ -n "$ss_pid" ] && ours "$ss_pid" "$1"; then
    kill "$ss_pid" 2>/dev/null || :
  fi
}

# flapping <slot> <duty> <script> <incarnation>: note this stop in
# <slot>.stops and, once FLAP_STOPS stops fall inside FLAP_WINDOW seconds,
# emit watcher-failing. A stop alone is routine and wakes nobody, so a
# watcher that dies on every pass would otherwise stay dead unseen. The
# alert fires once per streak (<slot>.failing marks it raised, cleared when
# the count falls below FLAP_STOPS), and the stop is written only after the
# alert lands, so a failed emit is retried rather than lost. A death seen
# again after a failed pass carries the same incarnation (the dead loop's
# pid and armed epoch) and is not counted twice.
flapping() {
  if [ -n "$now" ]; then fl_now=$NOW; else fl_now=$(mc_now); fi
  fl_file="$wdir/$1.stops"
  fl_mark="$wdir/$1.failing"
  fl_prev=""
  if [ -f "$fl_file" ]; then fl_prev=$(cat "$fl_file") || return 1; fi
  fl_kept=$(
    {
      [ -z "$fl_prev" ] || printf '%s\n' "$fl_prev"
      printf '%s %s\n' "$fl_now" "$4"
    } | N=$fl_now W=$FLAP_WINDOW awk '
      $1 ~ /^[0-9]+$/ && $1 <= ENVIRON["N"] + 0 && ENVIRON["N"] - $1 < ENVIRON["W"] + 0 {
        if ($2 != "" && ($2 in seen)) next
        seen[$2] = 1; print
      }'
  ) || return 1
  fl_n=$(printf '%s\n' "$fl_kept" | awk 'NF { n++ } END { print n + 0 }')
  if [ "$fl_n" -lt "$FLAP_STOPS" ]; then
    rm -f "$fl_mark"
  elif [ ! -f "$fl_mark" ]; then
    fl_id=$(mc_event emit --program "$program" ${now_args[@]+"${now_args[@]}"} -- \
      watcher-failing "$2" "$3 stopped $fl_n times within $((FLAP_WINDOW / 60)) minutes") || return 1
    printf '%s\n' "$fl_now" | mc_write "$fl_mark" || return 1
    printf 'failing\t%s\t%s\t%s\n' "$2" "$3" "$fl_id"
  fi
  printf '%s\n' "$fl_kept" | mc_write "$fl_file"
}

# core_sessions <args...>: one `planwright sessions` call, never waiting on a
# download. Its status is the core's, or the launcher's with none to run.
core_sessions() {
  cs_exe="$script_dir/../libexec/planwright"
  [ -x "$cs_exe" ] || return 1
  PLANWRIGHT_CORE_NO_FETCH=1 "$cs_exe" sessions "$@" 2>"$runtime/core.log"
}

# record_self <kind> <name>: have the core record this process. Nothing here
# depends on the record, so a core that cannot write one stops nothing.
record_self() {
  core_sessions record --program "$program" --kind "$1" --name "$2" --pid "$$" >/dev/null || :
}

# end_other_installs: have the core end this program's runner and loops of
# another install, and drop the record of each loop that ended, which is no
# stop to report. 1 when one would not end.
end_other_installs() {
  eo_out=$(core_sessions move --program "$program")
  eo_rc=$?
  while IFS='	' read -r eo_state eo_kind eo_name eo_pid; do
    case $eo_state/$eo_kind/$eo_name in
      */*/*[!a-z0-9.-]*) continue ;;
      ended/loop/?*) [ "$(record_pid "$eo_name")" != "$eo_pid" ] || rm -f "$wdir/$eo_name.rec" ;;
    esac
  done <<EOF
$eo_out
EOF
  [ "$eo_rc" -ne 3 ]
}

# arm <slot> <duty> <script> <cadence> <cost>: start the loop and record it.
arm() {
  rm -f "$wdir/$1.last"
  if command -v setsid >/dev/null 2>&1; then
    ar_detach=(setsid)
  elif command -v perl >/dev/null 2>&1; then
    # macOS has no setsid command. The exec keeps the pid the record holds.
    # shellcheck disable=SC2016 # perl's variables, not the shell's
    ar_detach=(perl -e 'use POSIX "setsid"; setsid(); exec { $ARGV[0] } @ARGV; exit 127')
  else
    ar_detach=(nohup)
  fi
  "${ar_detach[@]}" /bin/bash "$script_dir/mc-watch.sh" loop --program "$program" --slot "$1" \
    </dev/null >>"$wdir/$1.log" 2>&1 &
  ar_pid=$!
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$ar_pid" "${now:-$(mc_now)}" "$2" "$3" "$4" "$5" \
    | mc_write "$wdir/$1.rec" || {
    kill "$ar_pid" 2>/dev/null
    printf '%s\n' "$prog: cannot record watcher $1" >&2
    return 1
  }
}

# took <step> <from>: log how long a step took since $SECONDS read <from>,
# when that is over SLOW_SECONDS.
took() {
  tk_secs=$((SECONDS - $2))
  [ "$tk_secs" -le "$SLOW_SECONDS" ] || printf 'slow\t%s\t%s\n' "$1" "$tk_secs"
}

# step <prefix> <name> <command...>: run a sub-step, its lines prefixed, its
# exit status kept.
step() {
  st_prefix=$1
  st_name=$2
  shift 2
  st_from=$SECONDS
  st_out=$("$@")
  st_rc=$?
  [ -z "$st_out" ] || printf '%s\n' "$st_out" | sed "s/^/$st_prefix	/"
  took "$st_name" "$st_from"
  return "$st_rc"
}

# wake_step relay|tick [<argument>...]: the wake script's verb as a step, cut
# short at WAKE_SECONDS.
wake_step() {
  step wake "$1" /bin/sh "$script_dir/bounded-run.sh" -k "$WAKE_GRACE" "$WAKE_SECONDS" \
    /bin/bash "$script_dir/mc-wake.sh" "$@" --program "$program"
  ws_rc=$?
  [ "$ws_rc" -ne 124 ] || printf 'wake\tcut\t%s\t%s\n' "$1" "$WAKE_SECONDS"
  return "$ws_rc"
}

# prune_settled: drop the pending-prompt events whose requests are all settled,
# at most once per SETTLED_SECONDS. The stamp is written first, so a removal
# that fails or is cut short is not tried again at every pass.
prune_settled() {
  if [ -n "$now" ]; then ps_now=$NOW; else ps_now=$(mc_now); fi
  ps_last=0
  if [ -f "$runtime/last-settled-prune" ]; then
    IFS= read -r ps_last <"$runtime/last-settled-prune"
    # A stamp from the future (a clock step) never holds the removal back.
    mc_valid_uint "$ps_last" && [ "$ps_last" -le "$ps_now" ] || ps_last=0
  fi
  [ $((ps_now - ps_last)) -ge "$SETTLED_SECONDS" ] || return 0
  printf '%s\n' "$ps_now" | mc_write "$runtime/last-settled-prune" || return 1
  ps_out=$(mc_event prune --program "$program" --gone --kind pending-prompt \
    --older-than "${SETTLED_SECONDS}s" ${now_args[@]+"${now_args[@]}"}) || return 1
  printf 'settled\t%s\n' "$ps_out"
}

pass() {
  if ! mc_gate mc-watch; then
    if [ "$MC_GATE_RC" -eq 1 ]; then
      printf 'paused\n'
      return 0
    fi
    printf 'blocked\t%s\n' "$MC_GATE_RC"
    return 1
  fi
  from=$SECONDS
  rows=$(/bin/bash "$script_dir/mc-duties.sh" watchers --program "$program")
  rc=$?
  took duties "$from"
  [ "$rc" -eq 0 ] || return 1
  from=$SECONDS
  budget=$(/bin/bash "$script_dir/mc-budget.sh" report --program "$program" ${now_args[@]+"${now_args[@]}"})
  rc=$?
  took budget "$from"
  [ "$rc" -eq 0 ] || return 1
  rung=$(printf '%s\n' "$budget" | awk -F '\t' '$1 == "rung" { print $2 }')
  ceiling=$(printf '%s\n' "$budget" | awk -F '\t' '$1 == "spend" && $2 == "ceiling" { print $3 }')
  allowed=3
  case $rung in
    pause-watchers) allowed=2 ;;
    hold-dispatch | handover) allowed=1 ;;
    # The gate closed between this pass's check and the budget's.
    paused) allowed=0 ;;
  esac
  wanted=""
  status=0
  from=$SECONDS
  while IFS='	' read -r duty script cadence cost; do
    [ -n "$duty" ] || continue
    s=$(slot_of "$duty" "$script")
    wanted="$wanted $s"
    own=$(printf '%s\n' "$budget" | D=$duty awk -F '\t' '$1 == "spend" && $2 == ENVIRON["D"] { print $3 }')
    class=${own:-$ceiling}
    reason=""
    if [ "$(mc_cost_rank "$cost")" -gt "$(mc_cost_rank "$class")" ]; then
      reason="above the $class spend class"
    elif [ "$(mc_cost_rank "$cost")" -gt "$allowed" ]; then
      reason="budget rung $rung"
    fi
    if [ -n "$reason" ]; then
      [ ! -f "$wdir/$s.rec" ] || stop_slot "$s"
      printf 'paused\t%s\t%s\t%s\n' "$duty" "$script" "$reason"
      continue
    fi
    # Checked before a live record is accepted too: a script removed since it
    # was armed would otherwise fail at every run behind a `running` line.
    if ! mc_resolve_script "$script" "$program" >/dev/null || ! mc_seconds "$cadence" >/dev/null; then
      [ ! -f "$wdir/$s.rec" ] || stop_slot "$s"
      printf 'unresolvable\t%s\t%s\n' "$duty" "$script"
      status=1
      continue
    fi
    if [ -f "$wdir/$s.rec" ]; then
      pid=$(record_pid "$s")
      ours "$pid" "$s"
      case $? in
        0)
          # A loop reads its cadence once, so a catalog change restarts it.
          # It also runs the install it started from until it exits, so one
          # left by a runner of another install (an upgrade) restarts too.
          # -ef is false for a missing file, so this pass's own install
          # removed mid-pass must not read as another one.
          IFS='	' read -r _ _ _ _ rec_cadence rec_cost <"$wdir/$s.rec"
          if [ "$rec_cadence" != "$cadence" ] || [ "$rec_cost" != "$cost" ] \
            || { [ -f "$script_dir/mc-watch.sh" ] && [ ! "$ou_path" -ef "$script_dir/mc-watch.sh" ]; }; then
            stop_slot "$s"
            arm "$s" "$duty" "$script" "$cadence" "$cost" || return 1
            printf 'updated\t%s\t%s\n' "$duty" "$script"
            continue
          fi
          printf 'running\t%s\t%s\n' "$duty" "$script"
          continue
          ;;
        2)
          printf 'running\t%s\t%s\tunverified\n' "$duty" "$script"
          continue
          ;;
      esac
    fi
    if [ -f "$wdir/$s.rec" ]; then
      # Counted before the stop event, so a failed alert retried on the
      # next pass emits no second stop event for the same death.
      incarnation=$(cut -f1,2 "$wdir/$s.rec" | head -n 1 | tr '\t' ':')
      flapping "$s" "$duty" "$script" "$incarnation" || return 1
      id=$(mc_event emit --program "$program" ${now_args[@]+"${now_args[@]}"} -- \
        watcher-stopped "$duty" "$script stopped; re-armed by the runner") || return 1
      printf 'stopped\t%s\t%s\t%s\n' "$duty" "$script" "$id"
      arm "$s" "$duty" "$script" "$cadence" "$cost" || return 1
      printf 'rearmed\t%s\t%s\n' "$duty" "$script"
    else
      arm "$s" "$duty" "$script" "$cadence" "$cost" || return 1
      printf 'armed\t%s\t%s\n' "$duty" "$script"
    fi
  done <<EOF
$rows
EOF
  for s in $(slots); do
    case " $wanted " in
      *" $s "*) ;;
      *)
        dd=$(cut -f3 "$wdir/$s.rec")
        stop_slot "$s"
        printf 'disarmed\t%s\n' "$(sanitize_printable "$dd")"
        ;;
    esac
  done
  took watchers "$from"
  step event prune mc_event prune --program "$program" ${now_args[@]+"${now_args[@]}"} || status=1
  step snapshot snapshot /bin/bash "$script_dir/mc-snapshot.sh" refresh --program "$program" \
    --rung "$rung" ${now_args[@]+"${now_args[@]}"} || status=1
  # Settled events go only once every follow-up waiting for one was raised.
  step followup followups /bin/bash "$script_dir/mc-followups.sh" raise --program "$program" ${now_args[@]+"${now_args[@]}"} \
    && step event settled prune_settled || status=1
  wake_step relay || status=1
  wake_step tick ${now_args[@]+"${now_args[@]}"} || status=1
  return "$status"
}

runner_child=""
runner_sleeping=0
# runner_exit <status>: a sleep is cut short; a pass in flight finishes first,
# so nothing it started runs on once the lock is released. That holds for a
# signal sent to the runner's pid. One sent to its whole process group (a
# closed terminal, timeout(1), a service manager) also reaches the pass,
# which stops where it is: its subshell cannot ignore the signal, since the
# watcher loops it starts would inherit that and could then never be
# stopped. A pass has no deadline of its own, so one stuck in a hung adapter
# needs a KILL, which leaves that pass running without the lock.
runner_exit() {
  # A second signal must not cut the wait short.
  trap '' TERM INT HUP
  if [ "$runner_sleeping" -eq 1 ]; then
    # The sleep is the one job then, recorded or not yet.
    # shellcheck disable=SC2046 # one pid per word
    kill $(jobs -p) 2>/dev/null
  else
    # Every child: a pass started a moment ago may not be recorded yet. The
    # pass runs in a subshell, so the watcher loops it arms are that
    # subshell's children, never this shell's, and this wait ends with it.
    mc_wait_children
  fi
  pw_lock_release_all
  exit "$1"
}
# take_runner_lock: hold the program's runner lock for this process, or print
# `busy` and exit (0 for a pass, which simply stands aside; 1 for stop, which
# did not do what was asked).
take_runner_lock() {
  trap 'pw_lock_release_all' EXIT
  trap 'runner_exit 130' INT
  trap 'runner_exit 143' TERM
  trap 'runner_exit 129' HUP
  pw_lock_try "$runtime/runner.lock"
  case $? in
    0) return 0 ;;
    1)
      printf 'busy\n'
      [ "$verb" != stop ] || exit 1
      exit 0
      ;;
  esac
  mc_fail "cannot take the runner lock"
}

loop() {
  # The runner records this process's pid just after starting it.
  tries=0
  until [ "$(record_pid "$slot")" = "$$" ]; do
    tries=$((tries + 1))
    [ "$tries" -le 50 ] || exit 0
    sleep 0.1 2>/dev/null || sleep 1
  done
  IFS='	' read -r _ _ duty script cadence _ <"$wdir/$slot.rec" || exit 1
  secs=$(mc_seconds "$cadence") || exit 1
  record_self loop "$slot"
  path=$(mc_resolve_script "$script" "$program") || {
    printf '%s\n' "$prog: watcher script '$script' not found" >&2
    exit 1
  }
  child=""
  out=""
  # Under setsid this loop leads its own process group, so a stop takes the
  # watcher's own children with it; elsewhere it takes the watcher.
  trap 'trap - TERM INT HUP; [ -z "$out" ] || rm -f "$out"; [ -z "$child" ] || kill "$child" 2>/dev/null; kill -TERM -- -$$ 2>/dev/null; exit 0' TERM INT HUP
  while :; do
    [ "$(record_pid "$slot")" = "$$" ] || exit 0
    if mc_gate mc-watch; then
      out=$(mktemp "$wdir/.$slot.out.XXXXXX") || exit 1
      mc_usable_tmpdir
      # Run in the background and waited for, so a TERM stops this run too.
      env -u PLANWRIGHT_MC_CHECKED PLANWRIGHT_MC_PROGRAM="$program" PLANWRIGHT_MC_DUTY="$duty" \
        /bin/bash "$path" </dev/null >"$out" &
      child=$!
      wait "$child"
      rc=$?
      child=""
      refused=0
      while IFS='	' read -r tag kind subject text || [ -n "$tag" ]; do
        [ "$tag" = event ] || continue
        text=${text%"$(printf '\r')"}
        subject=${subject%"$(printf '\r')"}
        if ! mc_event emit --program "$program" -- "$kind" "$subject" ${text:+"$text"} >/dev/null; then
          refused=$((refused + 1))
        fi
      done <"$out"
      rm -f "$out"
      out=""
      printf '%s\t%s\t%s\n' "$(mc_now)" "$rc" "$refused" | mc_write "$wdir/$slot.last" 2>/dev/null || :
    fi
    # A budget file that cannot be read is pressure, as the snapshot seam
    # reads an uncomputable rung.
    lp_rung=$(mc_file_rung "$runtime/budget") || lp_rung=unknown
    sleep $((secs * $(mc_cadence_factor "$lp_rung"))) &
    child=$!
    wait "$child"
    child=""
  done
}

case $verb in
  pass)
    take_runner_lock
    # In a subshell, as `run` makes it, so the loops it arms are not this
    # shell's jobs and a TERM waits for the pass alone.
    (pass) &
    runner_child=$!
    wait "$runner_child" || exit 1
    ;;
  run)
    interval=$(mc_knob mission_control_runner_interval mc_parse_cadence) || exit 1
    secs=$(mc_seconds "$interval")
    # Ahead of the lock, which the runner of the other install holds.
    end_other_installs || mc_fail "a runner or watcher of another planwright install could not be ended, so this one does not start beside it (planwright doctor processes names it)"
    take_runner_lock
    record_self runner runner
    while :; do
      # A subshell, so a failure that exits inside the pass ends the pass,
      # not the daemon; in the background and waited for, so a TERM is
      # taken as soon as the pass ends (and at once during the sleep).
      mc_usable_tmpdir
      (pass) &
      runner_child=$!
      wait "$runner_child"
      pass_rc=$?
      runner_child=""
      if [ "$once" -eq 1 ]; then
        exit "$pass_rc"
      fi
      [ "$pass_rc" -eq 0 ] || printf '%s\n' "$prog: the pass failed; retrying at the next interval" >&2
      runner_sleeping=1
      sleep "$secs" &
      runner_child=$!
      wait "$runner_child"
      runner_child=""
      runner_sleeping=0
    done
    ;;
  status)
    mc_now_arg "$now"
    for s in $(slots); do
      IFS='	' read -r pid _ duty script cadence cost <"$wdir/$s.rec" || continue
      runs_loop "$pid" "$s" || ours "$pid" "$s"
      case $? in
        0) state=running ;;
        2) state=unverified ;;
        *) state=stopped ;;
      esac
      since=-
      next=-
      last_rc=-
      last_refused=-
      if [ -f "$wdir/$s.last" ]; then
        IFS='	' read -r at last_rc last_refused <"$wdir/$s.last"
        if mc_valid_uint "$at" && cad=$(mc_seconds "$cadence"); then
          since=$((NOW - at))
          next=$((cad - since))
        fi
      fi
      # The panel reads this every redraw: a process per field is a fork storm.
      mc_strip_ctl "$duty"
      st_duty=$MC_STRIPPED
      mc_strip_ctl "$script"
      st_script=$MC_STRIPPED
      mc_strip_ctl "$cadence"
      st_cadence=$MC_STRIPPED
      mc_strip_ctl "$cost"
      st_cost=$MC_STRIPPED
      mc_strip_ctl "${last_rc:--}" -
      st_rc=$MC_STRIPPED
      mc_strip_ctl "${last_refused:--}" -
      st_refused=$MC_STRIPPED
      printf 'watcher\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$st_duty" "$st_script" "$st_cadence" \
        "$st_cost" "$state" "$since" "$next" "$st_rc" "$st_refused"
    done
    ;;
  stop)
    take_runner_lock
    for s in $(slots); do
      dd=$(cut -f3 "$wdir/$s.rec")
      stop_slot "$s"
      printf 'disarmed\t%s\n' "$(sanitize_printable "$dd")"
    done
    ;;
  loop) loop ;;
  *) usage ;;
esac
