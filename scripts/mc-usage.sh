#!/usr/bin/env bash
# mc-usage.sh — the usage-window duty: hold a program's launches while an
# account usage window is near its limit, queue the next units, and at the
# window's reset drain the queue and resume the sessions a limit stopped.
# Every step is a script; none calls a model.
#
# `mc-usage.sh --help` prints the contract: verbs, outputs, exit codes.
set -u
set -f
LC_ALL=C
export LC_ALL
unset CDPATH

prog=mc-usage
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
for lib in echo-safety.sh mc-lib.sh lock-lib.sh launch-rules-lib.sh; do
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
# shellcheck source=scripts/launch-rules-lib.sh
. "$script_dir/launch-rules-lib.sh" || exit 2

# A queued launch the launcher refuses for a reason that may pass (a held
# name, the admission gate), or a queued resume that fails, is tried at this
# many counted drains (reset drains, and every drain for a staggered resume)
# before it is reported failed.
MAX_ATTEMPTS=3

usage() {
  mc_usage_fail "usage: mc-usage.sh [watch] [--program <p>] [--now <epoch>] | held --program <p> [--now <epoch>] | list|report --program <p> | drain --program <p> [--now <epoch>] | enqueue --program <p> (--kind <k> --scope <s> --brief <file> [--backend <b>] [--cwd <dir>] [--repo <dir>] [--rules <scope>]... [--goal <goal>] [--reason <words>] | --resume <session> [--brief <file>]) | drop --program <p> <id> (mc-usage.sh --help)"
}

help_text() {
  cat <<'HELP'
mc-usage.sh — the usage-window duty: hold a program's launches while an
account usage window is near its limit, queue the next units, and at the
window's reset drain the queue and resume the sessions a limit stopped.
Every step is a script; none calls a model.

THE WINDOWS are the session (five-hour) and weekly windows with the epoch
each resets at: the status-line mirror (scripts/fleet-usage-gate.sh
windows), and for a window the mirror lacks, the reading the stream-json
workers' frames give (scripts/claude-frames.sh read), so a host running
only headless sessions still reads them; while a hold lasts, only a frame
received after it began counts, and with none, only one received after the
last release (the time the reset record says the watch released, ignored
when it lies ahead of the clock). A held claude quota (scripts/quota-hold.sh,
a session that died on a limit) is a window too, named `quota`, resetting at
the time its refusal stated.

THE HOLD starts when a window reaches mission_control_usage_hold percent
(`off` holds on the quota alone) and lasts until every held window's reset
epoch has passed, or a fresh reading of it is under the threshold, so a
mirror gone stale while the account is held does not hold it past the
reset. A held session or weekly window with no fresh reading also ends
once the frames since the hold began leave it out, as clearance reads them
below (an account switched to without that window, or with no limits at
all). While the newest frame since the hold began reads neither window,
neither a lower reading nor a window left out ends a row (that frame may
have replaced a reading over the threshold), so the row lasts to its reset
unless the hold is `off` and the window has a fresh reading. The quota is
the exception: a stated reset passing is no evidence
its limit cleared, so it lasts until scripts/claude-frames.sh clearance
reads cleared (a reading of each window received after the quota hold
began, under that window's lowest restriction threshold, a window excepted
on an account whose frames since leave it out) or the operator resumes it
(quota-hold.sh resume). Once its stated reset has passed with
nothing else held, the watch probes: it resumes one stopped session alone,
the longest held, so its reading can show whether the limit cleared, and
the rest wait for that reading. Each stated reset is probed once; with no
stopped session to probe it says so once, as a usage-probe event. A quota
that has cleared is released, and its reset acted on, even when no watch
saw it held. While the hold lasts the launcher refuses new sessions
(scripts/mission-control-launch.sh, but for a mission-control launch and
one with --operator-asked, which it records as a usage-bypass event), the
budget reads hold-dispatch
(scripts/mc-budget.sh), and the next units go to the queue instead. It is
kept in <runtime>/usage/hold, the probe in <runtime>/usage/probe.

THE QUEUE is <runtime>/usage/queue/<id>/, one directory per entry holding
its `entry` record and a copy of its brief, so it survives every session.
An entry's trigger is the usage-reset event: it drains at the next reset,
or at the next watch once no hold is left. A launch entry replays the
launcher from the directory it was queued in, after scripts/mc-budget.sh
admit admits a session, as the program's live holder
(scripts/mc-handover.sh holder), whoever started the runner: under a
registry holder's token, under none where the holder is the operator's own
session, and with no live holder as the caller it is. A resume entry, and
every stream-json session the launcher lists for the program whose run
ended on a limit
(scripts/fleet-streamjson.sh status: limited), is resumed with a handover:
steered a user turn carrying the entry's brief, or the default handover,
and when its channel is dead, recovered first (fleet-streamjson.sh recover
--cwd <its launch directory>). An entry that does not start is kept and
tried again at each later drain: a launch the budget does not admit, a
launch the launcher refuses with exit 3 or 4, and a resume that fails.
Only a reset drain counts an attempt (a staggered resume, THE STAGGER,
counts one at every drain), and the launcher's refusal or the failed resume
counted three times is reported failed and dropped; a budget refusal is
never counted. A reset drain's kept and
failed entries go in its reset record, so the report names them; a later
drain records only what it launched, resumed or dropped as failed, and
only prints what it keeps.

THE STAGGER. A session stopped for hours has lost its prompt cache, so its
first resumed turn re-reads its whole context, and resuming every stopped
session at once spends the fresh window in a minute. Resumes therefore go
one at a time host-wide, under <fleet-home>/mission-control/usage-resume.lock,
each recorded in <fleet-home>/mission-control/usage-resume.last: the next
waits mission_control_usage_resume_gap seconds after the last and, where a
mirror written since then or the session reading claude-frames.sh read
takes (the furthest reset) of the frames received since then shows the
window, for the higher of them to be under
mission_control_usage_resume_ceiling percent; a run resumes at most one
session while the gap is on. A probe is a resume too, held back and
recorded alike. A stopped session that has to wait is queued as a resume
entry carrying its handover (a staggered one, dropped unresumed once its
session reads running, awaiting input, completed or parked, or its launcher
row is gone or names another program, and given a later reset's handover at
that reset), and a queued
resume that has to wait stays queued; waiting counts no attempt, but a
staggered resume that fails counts one at every drain. A lock that cannot
be taken at all is gone on without, still after the gap, and a session
whose staggered entry cannot be written resumes at once when the run has
resumed none yet, else is reported failed.

Usage:
  mc-usage.sh [watch] [--program <p>] [--now <epoch>]
      the duty's watcher (what a run with no verb does under the runner,
      the program from PLANWRIGHT_MC_PROGRAM): read the windows, update the
      hold, and at the reset release the claude quota, drain the queue and
      write the reset record; one line per act:
        held<TAB><window><TAB><percent|-><TAB><reset epoch|->
        probe<TAB><session>                               resumed alone
        kept<TAB>probe<TAB><why>                          held by the stagger
        released-quota<TAB>claude
        launched<TAB><id><TAB><session>
        resumed<TAB><session>
        kept<TAB><id><TAB><why>
        failed<TAB><id|session><TAB><why>
        event<TAB>usage-held<TAB><window><TAB><text>      entering a hold
        event<TAB>usage-probe<TAB>quota<TAB><text>         nothing to probe
        event<TAB>usage-reset<TAB><window>[.<window>]<TAB><text>
        event<TAB>usage-drained<TAB><program><TAB><text>  a later drain
                                                          that acted
      or `busy` while another watch or drain holds the duty's lock, and
      `paused` under the fleet daemon pause (`blocked<TAB><exit>` for a
      broken gate)
  mc-usage.sh held --program <p> [--now <epoch>]
      exit 0 printing the hold's `held` lines, a window whose reset has
      passed left out (the quota only once the quota store is clear); exit
      1 printing `clear` when none is left
  mc-usage.sh enqueue --program <p> --kind <k> --scope <s> --brief <file>
                      [--backend <b>] [--cwd <dir>] [--repo <dir>] [--rules <scope>]...
                      [--goal <goal>] [--reason <words>]
  mc-usage.sh enqueue --program <p> --resume <session> [--brief <file>]
      queue a launch (the launcher's own arguments) or a resume (of a
      stream-json session the program launched, its brief at most 64 KiB);
      prints queued<TAB><id>. Once the core's launch rules are switched on
      (docs/core-rewrite/launch-rules.md) a launch they would refuse for its
      purpose is not queued; one that is queued is replayed with the goal or
      reason it was queued with and not asked for one again
  mc-usage.sh list --program <p>
      entry<TAB><id><TAB>launch|resume<TAB><trigger><TAB><scope|session>
  mc-usage.sh drop --program <p> <id>
      prints dropped<TAB><id>
  mc-usage.sh drain --program <p> [--now <epoch>]
      launch the queue and resume the sessions a limit stopped now, as the
      stagger lets them, printing the watch's launched, resumed, kept and
      failed lines; it releases no quota and writes no reset record
      (refused while a hold lasts, a window whose reset has passed aside,
      the quota only once its store is clear)
  mc-usage.sh report --program <p>
      what the first wake after the latest reset tells the operator, and
      nothing else: since the hold began, each landing (session-landed),
      each decision (an operator item of a kind an armed duty declares) and
      each failure (stall-dead, tmux-server-lost, stream-json-worker-dead,
      watcher-stopped, and the drain's own failures), each launch
      --operator-asked took past the hold (usage-bypass), and each entry
      the reset drain kept that still waits, with its reason:
        landed|decision|failed|bypass|kept<TAB><subject><TAB><text>

Exit codes: 0 done (held: held); 1 clear (held), a store that cannot be
read or written, an invalid knob (the hold threshold, the resume gap or
ceiling; a watch fails on one after setting or keeping the hold, but
before releasing one, so launches stay held past the reset, and with no
hold before it drains), a drain
refused under a hold, or a
blocked daemon gate (watch, drain); 2 usage, or a broken install; 3 the
program is not configured, or no such entry (drop); 4 the core's launch
rules hold the launch, so it is not queued (enqueue). Exit 1 is both clear
and a failure, so a caller reads clear only from the printed `clear`.

Portable bash 3.2 / BSD tooling.
HELP
}
case ${1:-} in
  --help | -h)
    help_text
    exit 0
    ;;
esac

verb=watch
case ${1:-} in
  "" | --*) ;;
  *)
    verb=$1
    shift
    ;;
esac
program=${PLANWRIGHT_MC_PROGRAM:-}
now="" kind="" scope="" brief="" backend="" cwd="" repo="" rules="" resume=""
args=()
while [ $# -gt 0 ]; do
  case $1 in
    --program | --now | --kind | --scope | --brief | --backend | --cwd | --repo | --rules | --resume)
      [ $# -ge 2 ] || usage
      case $1 in
        --program) program=$2 ;;
        --now) now=$2 ;;
        --kind) kind=$2 ;;
        --scope) scope=$2 ;;
        --brief) brief=$2 ;;
        --backend) backend=$2 ;;
        --cwd) cwd=$2 ;;
        --repo) repo=$2 ;;
        --rules) rules="$rules $2" ;;
        --resume) resume=$2 ;;
      esac
      shift 2
      ;;
    --goal | --reason)
      [ $# -ge 2 ] || usage
      launch_purpose_arg "$1" "$2" || mc_usage_fail "$lr_why"
      shift 2
      ;;
    *)
      args+=("$1")
      shift
      ;;
  esac
done
[ -n "$program" ] || usage
if launch_purpose_given; then
  [ "$verb" = enqueue ] && [ -z "$resume" ] || usage
fi
mc_now_arg "$now"
mc_require_program "$program"
runtime=$(mc_runtime "$program") || mc_fail "cannot create the runtime directory for '$program'"
udir="$runtime/usage"
queue="$udir/queue"
holdf="$udir/hold"
lastf="$udir/last-reset"
probef="$udir/probe"
mkdir -p "$queue" || mc_fail "cannot create the usage queue"
TAB=$(printf '\t')

parse_hold() {
  case $1 in
    off) printf 'off\n' ;;
    *)
      mc_valid_uint "$1" && [ "$1" -ge 1 ] && [ "$1" -le 100 ] || return 1
      printf '%s\n' "$1"
      ;;
  esac
}

# parse_gap: the resume gap, whole seconds up to a day; 0 turns it off.
parse_gap() {
  mc_valid_uint "$1" && [ "$1" -le 86400 ] || return 1
  printf '%s\n' "$1"
}

valid_scope() {
  [ "${#1}" -le 128 ] || return 1
  case $1 in
    "" | *[!A-Za-z0-9._=@:-]*) return 1 ;;
  esac
}
valid_id() {
  case $1 in
    q[0-9]*.*) ;;
    *) return 1 ;;
  esac
  case $1 in
    *[!a-z0-9.]* | *.*.*) return 1 ;;
  esac
  [ "${#1}" -le 40 ]
}
abs_dir() { # abs_dir <flag> <dir>
  case $2 in
    /*) ;;
    *) mc_usage_fail "$1 takes an absolute directory" ;;
  esac
  case $2 in
    *[[:cntrl:]]*) mc_usage_fail "$1 holds a control character" ;;
  esac
  [ -d "$2" ] || mc_usage_fail "$1 names no directory"
  (cd -- "$2" && pwd -P)
}

# new_entry <action> <brief file|""> <kind> <scope> <backend> <cwd> <repo>
# <rules> <worker> <origin> [<extra record lines>]: stage one queue entry and
# commit it whole, printing its id; fails with nothing left behind, saying
# why on stderr.
new_entry() {
  ne_hex=$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
  case $ne_hex in "" | *[!0-9a-f]*)
    printf '%s\n' "$prog: cannot draw an entry id" >&2
    return 1
    ;;
  esac
  ne_id="q$NOW.$ne_hex"
  ne_stage=$(mktemp -d "$queue/.new.XXXXXX") || {
    printf '%s\n' "$prog: cannot stage the entry" >&2
    return 1
  }
  if {
    [ -z "$2" ] || cp -- "$2" "$ne_stage/brief"
  } && {
    printf 'format\t1\nid\t%s\ntrigger\tusage-reset\naction\t%s\nqueued\t%s\norigin\t%s\n' "$ne_id" "$1" "$NOW" "${10}"
    printf 'kind\t%s\nscope\t%s\nbackend\t%s\ncwd\t%s\nrepo\t%s\n' "${3:--}" "${4:--}" "${5:--}" "${6:--}" "${7:--}"
    printf 'rules\t%s\nworker\t%s\nattempts\t0\n' "${8:--}" "${9:--}"
    [ -z "${11:-}" ] || printf '%s\n' "${11}"
  } >"$ne_stage/entry" && mv "$ne_stage" "$queue/$ne_id"; then
    printf '%s\n' "$ne_id"
    return 0
  fi
  rm -rf "$ne_stage"
  printf '%s\n' "$prog: cannot write the entry" >&2
  return 1
}

# queue_ids: the ids of the queued entries, sorted.
queue_ids() {
  (cd "$queue" && set +f && for d in q*; do [ -f "$d/entry" ] && printf '%s\n' "$d"; done) | sort
}

# field <file> <key>: one entry or record field.
field() { mc_kv "$1" "$2"; }

# windows [since]: WIN, `<window> <percent> <reset>` lines, a window no source
# reads left out. Given <since> (a hold's start or the last release), frames
# received no later are no fresh reading, dropped by read before it picks:
# frames carry no age limit, so an older, lower one would end the hold while
# the account is still near the limit.
windows() {
  wi_mirror=$(/bin/sh "$script_dir/fleet-usage-gate.sh" windows --now "$NOW" 2>/dev/null) || wi_mirror=""
  wi_frames=$(/bin/sh "$script_dir/claude-frames.sh" read ${1:+--since "$1"} --now "$NOW" 2>/dev/null) || wi_frames=""
  WIN=$(printf '%s\n%s\n' "$wi_mirror" "$wi_frames" | awk -F '\t' '
    function ok(p, r) { return p ~ /^[0-9]+([.][0-9]+)?$/ && p + 0 <= 100 && r ~ /^[0-9]+$/ }
    ($1 == "session" || $1 == "weekly") && ok($2, $3) && !($1 in w) { w[$1] = int($2) " " $3 }
    $1 == "window" && ($2 == "session" || $2 == "weekly") && ok($3, $4) && !($2 in w) { w[$2] = int($3) " " $4 }
    END { if ("session" in w) print "session " w["session"]; if ("weekly" in w) print "weekly " w["weekly"] }')
}

# quota: QUOTA held|clear, QUOTA_RESET (an epoch or -) and QUOTA_SINCE (an
# epoch or empty) for claude.
quota() {
  QUOTA=clear
  QUOTA_RESET=-
  QUOTA_SINCE=""
  qu_out=$(/bin/sh "$script_dir/quota-hold.sh" status --vendor claude --now "$NOW" 2>/dev/null) || return 1
  qu_line=$(printf '%s\n' "$qu_out" | awk -F '\t' '$1 == "vendor" && $2 == "claude" { print $3 "\t" $5 "\t" $4 }')
  case $qu_line in
    held"$TAB"*)
      QUOTA=held
      qu_rest=${qu_line#held"$TAB"}
      QUOTA_RESET=${qu_rest%%"$TAB"*}
      QUOTA_SINCE=${qu_rest#*"$TAB"}
      mc_valid_uint "$QUOTA_RESET" || QUOTA_RESET=-
      mc_valid_uint "$QUOTA_SINCE" || QUOTA_SINCE=""
      ;;
  esac
}

# held_rows: the hold's window lines, `<window> <percent|-> <reset|->`.
held_rows() {
  [ -e "$holdf" ] || return 0
  [ -f "$holdf" ] && [ -r "$holdf" ] || return 1
  # A hold that exists but does not parse is unreadable, never clear: a
  # corrupted store must keep launches held.
  awk -F '\t' '
    function num(v) { return v ~ /^[0-9]+$/ }
    NR == 1 { if ($0 != "format\t1") bad = 1; next }
    $1 == "since" && NF == 2 && num($2) { next }
    $1 == "window" && NF == 4 && $2 ~ /^(session|weekly|quota)$/ && ($3 == "-" || num($3)) && ($4 == "-" || num($4)) {
      rows[++n] = $2 " " $3 " " $4; next
    }
    { bad = 1 }
    END {
      if (bad || NR == 0 || n == 0) exit 1
      for (i = 1; i <= n; i++) print rows[i]
    }' "$holdf"
}

# live_rows: the hold's rows still held at NOW, not only at the last watch:
# a watcher that stopped (a disarmed duty, a paused fleet) must not hold
# launches past a reset. The quota row lasts while the quota store holds,
# its stated reset aside, so the operator's resume ends it at once.
live_rows() {
  lr_rows=$(held_rows) || return 1
  lr_quota=clear
  if printf '%s\n' "$lr_rows" | awk '$1 == "quota" { f = 1 } END { exit !f }'; then
    quota || return 1
    lr_quota=$QUOTA
  fi
  printf '%s\n' "$lr_rows" | N=$NOW Q=$lr_quota awk '
    NF == 3 && ($1 == "quota" ? ENVIRON["Q"] == "held" : ($3 == "-" || ENVIRON["N"] + 0 < $3 + 0))'
}

# cleared: QCLEAR 1 on the only evidence that a claude limit cleared, a
# reading of each window received after the quota hold began and under that
# window's lowest restriction threshold, or frames since that leave the
# window out (scripts/claude-frames.sh clearance). A stated
# reset passing is no evidence.
cleared() {
  QCLEAR=0
  [ "$QUOTA" = held ] && [ -n "$QUOTA_SINCE" ] || return 0
  if /bin/sh "$script_dir/claude-frames.sh" clearance --since "$QUOTA_SINCE" --now "$NOW" >/dev/null 2>&1; then
    QCLEAR=1
  fi
  return 0
}

# windows_absent <since>: ABSENT, the windows (session, weekly) the newest
# frame received after <since> leaves out with no frame since at or over its
# threshold and not yet reset (scripts/claude-frames.sh clearance), with a
# space before and after each, as hold_now matches " <window> ": the account
# has no such window, and a row an earlier account left for it holds nothing.
# FRAME_UNKNOWN 1 when that newest frame reads neither window: it may have
# replaced its worker's reading over the threshold, so no lower reading ends
# a row while it stands (a hold turned off still ends one with a reading).
windows_absent() {
  ABSENT=" "
  FRAME_UNKNOWN=0
  [ -n "$1" ] || return 0
  # Exit 1 is clearance not granted, still an answer. Any other failure reads
  # no window absent and no newest frame unknown, so a row still ends at its
  # reset or on a fresh reading under the threshold.
  wa_out=$(/bin/sh "$script_dir/claude-frames.sh" clearance --since "$1" --now "$NOW" 2>/dev/null)
  case $? in 0 | 1) ;; *) return 0 ;; esac
  ABSENT=" $(printf '%s\n' "$wa_out" | awk -F '\t' '$1 == "window" && ($2 == "session" || $2 == "weekly") && $7 == "absent" { printf "%s ", $2 }')"
  if printf '%s\n' "$wa_out" | awk -F '\t' '$1 == "newest" && $2 == "unknown" { f = 1 } END { exit !f }'; then
    FRAME_UNKNOWN=1
  fi
  return 0
}

# hold_now <threshold>: CUR, the windows held at NOW, from the readings, the
# hold so far, the quota and its clearance.
hold_now() {
  CUR=$(printf '%s\n--\n%s\n--\n%s %s %s %s\n' "$WIN" "$PREV" "$QUOTA" "$QUOTA_RESET" "$1" "$QCLEAR" | N=$NOW A="${ABSENT:- }" U=${FRAME_UNKNOWN:-0} awk '
    BEGIN { part = 1; now = ENVIRON["N"] + 0; absent = ENVIRON["A"]; unknown = ENVIRON["U"] == 1 }
    $0 == "--" { part++; next }
    NF == 0 { next }
    part == 1 { pct[$1] = $2; rst[$1] = $3; seen[$1] = 1; next }
    part == 2 { prev[$1] = 1; ppct[$1] = $2; prst[$1] = $3; order[++n] = $1; next }
    part == 3 { qstate = $1; qreset = $2; thr = $3; qclear = $4 }
    END {
      for (w in seen) if (thr != "off" && pct[w] >= thr + 0) cur[w] = pct[w] " " rst[w]
      for (i = 1; i <= n; i++) {
        w = order[i]
        if (w == "quota" || (w in cur)) continue
        if (prst[w] != "-" && now >= prst[w] + 0) continue
        if ((w in seen) && (thr == "off" || (!unknown && pct[w] < thr + 0))) continue
        if (!unknown && index(absent, " " w " ")) continue
        cur[w] = ppct[w] " " prst[w]
      }
      if (qstate == "held" && qclear != 1) cur["quota"] = "- " qreset
      for (w in cur) print w " " cur[w]
    }' | sort)
}

write_hold() { # write_hold <since>
  {
    printf 'format\t1\nsince\t%s\n' "$1"
    printf '%s\n' "$CUR" | awk 'NF == 3 { print "window\t" $1 "\t" $2 "\t" $3 }'
  } | mc_write "$holdf"
}

# outcome <kind> <fields...>: one drain outcome, printed and kept for the
# reset record.
outcome() {
  oc_line=$(printf '%s\t' "$@")
  oc_line=${oc_line%"$TAB"}
  printf '%s\n' "$oc_line"
  OUTCOMES="$OUTCOMES$oc_line
"
}

# handover_text <windows>: the turn a stopped session is resumed with; with
# no windows (a drain outside a reset), it claims no reset, and for a probe
# (`quota`), only that the limit's stated reset passed.
handover_text() {
  if [ "$1" = quota ]; then
    ht_what="The claude usage limit's stated reset passed by $(mc_iso "$NOW"), and your session resumes first, to find out whether the limit cleared."
  elif [ -n "$1" ]; then
    ht_what="The $1 usage window reset at $(mc_iso "$NOW")."
  else
    ht_what="Mission control resumed held work at $(mc_iso "$NOW")."
  fi
  printf '%s\n' "[mission control: usage reset] $ht_what Your run stopped on a usage limit; pick your unit up where it stopped. Re-read its state first (git status and log, the open pull request, your step records), then continue."
}

last_line() { sanitize_printable "$(printf '%s\n' "$1" | tail -n 1)" - | cut -c1-200; }

# detached <command...>: run it in a session of its own where setsid exists.
# The runner's watcher loop leads a process group it stops whole
# (scripts/mc-watch.sh), and a session the drain starts or recovers must
# outlive the loop.
detached() {
  if command -v setsid >/dev/null 2>&1; then
    setsid "$@"
  else
    "$@"
  fi
}

# as_holder: set the mission-control token a launch is checked under to the
# program's live holder's, in the calling subshell. The runner outlives the
# session that started it, and a handover retires that session's registry
# row, so the token inherited from it then fails every posture check. A
# registry holder's row carries its token; the operator's own session has
# none, so an inherited one is dropped. With no live holder the environment
# is left as it is: a token no row carries must still refuse the launch.
as_holder() {
  ah_h=$(/bin/bash "$script_dir/mc-handover.sh" holder --program "$program" --now "$NOW" 2>/dev/null </dev/null \
    | awk -F '\t' '$1 == "holder" && $6 == "live" { print $3 "\t" $2; exit }')
  case $ah_h in
    registry"$TAB"*)
      ah_row="$FH/mission-control/sessions/${ah_h#*"$TAB"}"
      [ -f "$ah_row" ] && [ ! -L "$ah_row" ] || return 0
      # Only a mission-control row vouches for a token (scripts/mc-posture.sh).
      ah_tok=$(awk -F '\t' '$1 == "token" { t = $2 } $1 == "kind" { k = $2 } END { if (k == "mission-control") print t }' "$ah_row") || return 0
      [ -n "$ah_tok" ] || return 0
      PLANWRIGHT_MC_TOKEN=$ah_tok
      export PLANWRIGHT_MC_TOKEN
      ;;
    attended"$TAB"*) unset PLANWRIGHT_MC_TOKEN ;;
  esac
  return 0
}

# resume_session <name> <handover file>: steer the handover in, recovering
# a dead channel first; fails with RS_WHY when it could not.
resume_session() {
  rs_out=$(/bin/sh "$script_dir/fleet-streamjson.sh" steer "$1" --message-file "$2" 2>&1)
  rs_rc=$?
  if [ "$rs_rc" -eq 3 ]; then
    rs_dir="$FH/streamjson/$1"
    rs_cwd=""
    [ -f "$rs_dir/cwd" ] && [ ! -L "$rs_dir/cwd" ] && rs_cwd=$(head -n 1 "$rs_dir/cwd")
    case $rs_cwd in
      /*) ;;
      *)
        RS_WHY="no recorded launch directory to recover it in"
        return 1
        ;;
    esac
    rs_out=$( (cd "$rs_cwd" && detached /bin/sh "$script_dir/fleet-streamjson.sh" recover "$1" --cwd "$rs_cwd") 2>&1 </dev/null)
    rs_rc=$?
    if [ "$rs_rc" -ne 0 ]; then
      RS_WHY="recover exit $rs_rc: $(last_line "$rs_out")"
      return 1
    fi
    # The resumed session takes no prompt of its own; the steer is its turn.
    rs_i=0
    while :; do
      rs_out=$(/bin/sh "$script_dir/fleet-streamjson.sh" steer "$1" --message-file "$2" 2>&1)
      rs_rc=$?
      [ "$rs_rc" -eq 3 ] && [ "$rs_i" -lt 20 ] || break
      rs_i=$((rs_i + 1))
      sleep 1
    done
  fi
  [ "$rs_rc" -ne 0 ] || return 0
  RS_WHY="steer exit $rs_rc: $(last_line "$rs_out")"
  return 1
}

# noted <kind> <fields...>: an outcome a reset drain records, so the reset's
# report names it; a later drain, which retries it every watch, only prints
# it.
noted() {
  if [ "$DR_RESET" = 1 ]; then
    outcome "$@"
  else
    nt_line=$(printf '%s\t' "$@")
    printf '%s\n' "${nt_line%"$TAB"}"
  fi
}

# retry <entry dir> <id> <why>: a queued entry that may succeed later is
# kept. Only a reset drain counts the attempt, but a staggered resume counts
# one at every drain, since only drains after its reset ever try it; the
# MAX_ATTEMPTS-th counted reports the entry failed and drops it.
retry() {
  if [ "$DR_RESET" = 1 ] || [ "$(field "$1/entry" staggered)" = 1 ]; then
    rt_n=$(field "$1/entry" attempts)
    mc_valid_uint "$rt_n" || rt_n=0
    rt_n=$((rt_n + 1))
    if [ "$rt_n" -ge "$MAX_ATTEMPTS" ]; then
      outcome failed "$2" "refused at $rt_n counted drains: $3"
      rm -rf -- "$1"
      return 0
    fi
    # Kept even when the attempt cannot be counted: the next drain tries it
    # again, and the rest of this drain goes on.
    # Rewritten only from a whole read: a failed one must not empty the entry.
    if rt_new=$(awk -F '\t' -v n="$rt_n" 'BEGIN { OFS = "\t" } $1 == "attempts" { $2 = n } { print }' "$1/entry") && [ -n "$rt_new" ]; then
      printf '%s\n' "$rt_new" | mc_write "$1/entry" || printf '%s\n' "$prog: cannot record the attempt on $2" >&2
    else
      printf '%s\n' "$prog: cannot record the attempt on $2" >&2
    fi
  fi
  noted kept "$2" "$3"
}

# file_mtime <file>: its modification epoch, or nothing.
# shell-gnu-only-flag: BSD stat -f is the fallback when GNU stat -c fails
file_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

# stopped: `<since> <session> <entry|->` for each session a probe may
# resume, longest held first: a queued resume (since its queueing), then
# each stream-json session the program launched whose run ended on a limit
# (since that run ended).
stopped() {
  st_q=""
  for st_id in $(queue_ids); do
    valid_id "$st_id" || continue
    [ "$(field "$queue/$st_id/entry" action)" = resume ] || continue
    # A staggered entry carries an earlier reset's handover; its session,
    # if still stopped, is listed below with the time it stopped.
    [ "$(field "$queue/$st_id/entry" staggered)" != 1 ] || continue
    st_w=$(field "$queue/$st_id/entry" worker)
    st_t=$(field "$queue/$st_id/entry" queued)
    { mc_valid_handle "$st_w" && mc_valid_uint "$st_t"; } || continue
    st_q="$st_q$st_t $st_w $st_id
"
  done
  st_list=$(/bin/bash "$script_dir/mission-control-launch.sh" list 2>/dev/null) || st_list=""
  for st_w in $(printf '%s\n' "$st_list" | P=$program awk -F '\t' '$2 == ENVIRON["P"] && $5 == "stream-json" { print $1 }'); do
    mc_valid_handle "$st_w" || continue
    case $(/bin/sh "$script_dir/fleet-streamjson.sh" status "$st_w" 2>/dev/null) in
      "status $st_w limited "*) ;;
      *) continue ;;
    esac
    st_t=$(file_mtime "$FH/streamjson/$st_w/result")
    mc_valid_uint "$st_t" || st_t=$NOW
    st_q="$st_q$st_t $st_w -
"
  done
  printf '%s' "$st_q" | awk 'NF == 3 && !seen[$2]++' | sort -n -k1,1 -k2,2
}

# resume_knobs: GAP and CEIL, the stagger's knobs; fails naming the invalid
# one. Read on every watch, not only at a reset, so a bad one shows at once.
resume_knobs() {
  GAP=$(mc_knob mission_control_usage_resume_gap parse_gap) || return 1
  CEIL=$(mc_knob mission_control_usage_resume_ceiling parse_hold) || return 1
}

# fresh_session <since>: FS_PCT, the higher session-window percent of the
# mirror, when written after <since>, and the reading claude-frames.sh read
# takes (the furthest reset) of the frames received after <since>; empty with
# none.
fresh_session() {
  fs_frames=$(/bin/sh "$script_dir/claude-frames.sh" read --since "$1" --now "$RO_NOW" 2>/dev/null) || fs_frames=""
  fs_mirror=""
  fs_path=$(/bin/sh "$script_dir/fleet-usage-gate.sh" mirror-path 2>/dev/null) || fs_path=""
  if [ -n "$fs_path" ] && [ -f "$fs_path" ]; then
    # shell-gnu-only-flag: BSD stat -f is the fallback when GNU stat -c fails
    fs_t=$(stat -L -c %Y "$fs_path" 2>/dev/null || stat -L -f %m "$fs_path" 2>/dev/null)
    if mc_valid_uint "$fs_t" && [ "$fs_t" -gt "$1" ]; then
      fs_mirror=$(/bin/sh "$script_dir/fleet-usage-gate.sh" windows --now "$RO_NOW" 2>/dev/null) || fs_mirror=""
    fi
  fi
  FS_PCT=$(printf '%s\n%s\n' "$fs_mirror" "$fs_frames" | awk -F '\t' '
    function num(v) { return v ~ /^[0-9]+([.][0-9]+)?$/ }
    $1 == "session" && num($2) { p = int($2); if (m == "" || p > m) m = p }
    $1 == "window" && $2 == "session" && num($3) { p = int($3); if (m == "" || p > m) m = p }
    END { print m }')
}

# resume_gate: the stagger's state for one run, set once the fleet home is.
resume_gate() {
  # The record's name holds a dot, so no program's runtime directory takes it.
  RO_REC="$FH/mission-control/usage-resume.last"
  RO_LOCK="$FH/mission-control/usage-resume.lock"
  RO_SHUT=""
  RO_DONE=0
  RO_NOW=$NOW
}

# resume_open: 0 when the stagger lets a stopped session resume now, with the
# host's resume lock held (release it with resume_close); 1 with RO_WHY and
# no lock. A lock that cannot be taken at all is gone on without, still after
# the gap: the stagger must never strand a session. A refusal, and a resume
# made, shut the gate for the rest of the run (RO_SHUT).
resume_open() {
  RO_WHY=""
  if [ -n "$RO_SHUT" ]; then
    RO_WHY=$RO_SHUT
    return 1
  fi
  pw_lock_try "$RO_LOCK"
  case $? in
    0) ;;
    1)
      RO_WHY="another program holds the host's resume gate; this one waits"
      RO_SHUT=$RO_WHY
      return 1
      ;;
    *) printf '%s\n' "$prog: cannot take the host's resume lock; going on without it" >&2 ;;
  esac
  # A run can reach its resume long after it read NOW, so the gap is measured
  # on a fresh clock unless the caller pinned one.
  RO_NOW=$NOW
  if [ -z "$now" ]; then
    RO_NOW=$(mc_now)
    mc_valid_uint "$RO_NOW" || RO_NOW=$NOW
  fi
  ro_last=$(field "$RO_REC" at 2>/dev/null)
  # A last resume more than a gap ahead is a clock stepped back, no gap to
  # wait; one less ahead is another program's, whose run read the clock later.
  if mc_valid_uint "$ro_last" && [ "$ro_last" -le $((RO_NOW + GAP)) ]; then
    if [ "$RO_NOW" -lt $((ro_last + GAP)) ]; then
      RO_WHY=$(gap_why "$ro_last")
    elif [ "$CEIL" != off ]; then
      fresh_session "$ro_last"
      if [ -n "$FS_PCT" ] && [ "$FS_PCT" -ge "$CEIL" ]; then
        RO_WHY="the session window read $FS_PCT% after the last resume, at or over the $CEIL% resume ceiling"
      fi
    fi
  fi
  [ -n "$RO_WHY" ] || return 0
  RO_SHUT=$RO_WHY
  resume_close
  return 1
}

# gap_why <at>: why a resume waits out the gap after the one at <at>.
gap_why() {
  printf 'waiting out the resume gap: the last resume was at %s, the next goes from %s' "$(mc_iso "$1")" "$(mc_iso $(($1 + GAP)))"
}

# record_resume <session>: record a resume as the host's latest, which the
# next resume_open measures its gap from, and shut the gate for the run even
# when the record cannot be written. The clock and the record are read again
# here, since a resume made without the lock may follow another program's,
# and the record never moves back within a gap (a writer that read the clock
# earlier).
record_resume() {
  rr_at=$RO_NOW
  if [ -z "$now" ]; then
    rr_t=$(mc_now)
    ! mc_valid_uint "$rr_t" || [ "$rr_t" -le "$rr_at" ] || rr_at=$rr_t
  fi
  rr_last=$(field "$RO_REC" at 2>/dev/null)
  if mc_valid_uint "$rr_last" && [ "$rr_last" -gt "$rr_at" ] && [ "$rr_last" -le $((rr_at + GAP)) ]; then
    rr_at=$rr_last
  fi
  printf 'format\t1\nat\t%s\nprogram\t%s\nsession\t%s\n' "$rr_at" "$program" "$1" | mc_write "$RO_REC" \
    || printf '%s\n' "$prog: cannot record the resume of $1; another program may resume before its gap" >&2
  RO_DONE=1
  [ "$GAP" -eq 0 ] || RO_SHUT=$(gap_why "$rr_at")
}

resume_close() { pw_lock_release "$RO_LOCK" || :; }

# probe: a claude quota hold's stated reset has passed with nothing else
# held, and a stated reset is no evidence, so one stopped session, the
# longest held, is resumed alone to bring the reading that is; the rest wait
# for it (quota-handling REQ-B1.4, REQ-B1.5). Each stated reset is probed
# once: a probe the vendor refuses again renews the hold, and only a later
# stated reset probes again. A probe that cannot start tries the next
# session, and with none started the next watch tries again.
probe() {
  [ "$(field "$probef" reset 2>/dev/null)" != "$QUOTA_RESET" ] || return 0
  FH=$(mc_fleet_home) || mc_fail "cannot resolve the fleet home"
  OUTCOMES=""
  resume_gate
  # Every program on the account may reach its probe in the same tick; the
  # stagger lets one through, and the rest try again at the next watch.
  if ! resume_open; then
    printf 'kept\tprobe\t%s\n' "$RO_WHY"
    return 0
  fi
  pb_list=$(stopped)
  if [ -z "$pb_list" ]; then
    resume_close
    printf 'format\t1\nreset\t%s\nat\t%s\nsession\t-\n' "$QUOTA_RESET" "$NOW" | mc_write "$probef" \
      || mc_fail "cannot record the probe"
    printf 'event\tusage-probe\tquota\t%s\n' "the claude limit's stated reset passed with no stopped session to probe; launches stay held until a session's reading shows it cleared, or the operator runs quota-hold.sh resume --vendor claude"
    return 0
  fi
  pb_msg=$(mktemp "$udir/.handover.XXXXXX") || {
    resume_close
    mc_fail "cannot write the probe's handover"
  }
  handover_text quota >"$pb_msg" || {
    rm -f "$pb_msg"
    resume_close
    mc_fail "cannot write the probe's handover"
  }
  pb_rest=$pb_list
  while [ -n "$pb_rest" ]; do
    pb_line=${pb_rest%%"
"*}
    case $pb_rest in *"
"*) pb_rest=${pb_rest#*"
"} ;; *) pb_rest="" ;; esac
    # shellcheck disable=SC2086 # since, session, entry
    set -- $pb_line
    pb_file=$pb_msg
    [ "$3" = - ] || [ ! -s "$queue/$3/brief" ] || pb_file="$queue/$3/brief"
    if ! resume_session "$2" "$pb_file"; then
      printf 'failed\t%s\t%s\n' "$2" "$RS_WHY"
    else
      [ "$3" = - ] || rm -rf "${queue:?}/$3"
      rm -f "$pb_msg"
      record_resume "$2"
      resume_close
      printf 'format\t1\nreset\t%s\nat\t%s\nsession\t%s\n' "$QUOTA_RESET" "$NOW" "$2" | mc_write "$probef" \
        || printf '%s\n' "$prog: cannot record the probe of $2; the next watch may probe again" >&2
      printf 'probe\t%s\n' "$2"
      return 0
    fi
  done
  resume_close
  rm -f "$pb_msg"
}

# drain <windows>: launch the queue's entries and resume the sessions a
# limit stopped. Sets OUTCOMES.
drain() {
  dr_windows=$1
  DR_RESET=0
  [ -z "$1" ] || DR_RESET=1
  OUTCOMES=""
  FH=$(mc_fleet_home) || mc_fail "cannot resolve the fleet home"
  resume_gate
  dr_resumed=" "
  dr_listed=1
  dr_list=$(/bin/bash "$script_dir/mission-control-launch.sh" list 2>/dev/null) || {
    noted failed sessions "cannot list the sessions a limit stopped"
    dr_listed=0
    dr_list=""
  }
  dr_ws=" $(printf '%s\n' "$dr_list" | P=$program awk -F '\t' '$2 == ENVIRON["P"] && $5 == "stream-json" { printf "%s ", $1 }')"
  dr_ids=$(queue_ids)
  for id in $dr_ids; do
    valid_id "$id" || continue
    e="$queue/$id"
    case $(field "$e/entry" action) in
      resume)
        w=$(field "$e/entry" worker)
        mc_valid_handle "$w" || {
          outcome failed "$id" "the entry names no valid session"
          rm -rf "$e"
          continue
        }
        dr_resumed="$dr_resumed$w "
        dr_stag=$(field "$e/entry" staggered)
        if [ "$dr_stag" = 1 ]; then
          # A resume the stagger queued is moot once its session is no longer
          # the program's (retired while it waited, or moved to another). The
          # list also leaves out a row it cannot read, so a session it misses
          # is dropped only once its row is gone or names another program.
          if [ "$dr_listed" = 1 ]; then
            case $dr_ws in
              *" $w "*) ;;
              *)
                dr_row="$FH/mission-control/sessions/$w"
                if [ ! -e "$dr_row" ] || { dr_rp=$(field "$dr_row" program 2>/dev/null) && [ -n "$dr_rp" ] && [ "$dr_rp" != "$program" ]; }; then
                  rm -rf "$e"
                  continue
                fi
                ;;
            esac
          fi
          # Met at a later reset, it carries the earlier reset's handover and
          # takes this one's, kept or not; a failed write leaves the old one.
          [ "$DR_RESET" = 0 ] || handover_text "$dr_windows" | mc_write "$e/brief" || :
        fi
        if [ -n "$RO_SHUT" ]; then
          noted kept "$id" "$RO_SHUT"
          continue
        fi
        if [ "$dr_stag" = 1 ]; then
          # Moot too once its session has run again; a status that cannot say
          # so keeps it. An ended run may be this resume's own failed
          # recovery, so it is tried and counted.
          case $(/bin/sh "$script_dir/fleet-streamjson.sh" status "$w" 2>/dev/null) in
            "status $w "running* | "status $w "awaiting-input* | "status $w "completed* | "status $w "parked*)
              rm -rf "$e"
              continue
              ;;
          esac
        fi
        dr_file=""
        if [ -s "$e/brief" ]; then
          dr_file="$e/brief"
        elif handover_text "$dr_windows" >"$e/handover"; then
          dr_file="$e/handover"
        else
          RS_WHY="cannot write the handover for $w"
        fi
        if [ -z "$dr_file" ]; then
          retry "$e" "$id" "$RS_WHY"
          continue
        fi
        if ! resume_open; then
          noted kept "$id" "$RO_WHY"
          continue
        fi
        if resume_session "$w" "$dr_file"; then
          record_resume "$w"
          resume_close
          outcome resumed "$w"
          rm -rf "$e"
        else
          resume_close
          retry "$e" "$id" "$RS_WHY"
        fi
        ;;
      launch)
        if ! dr_adm=$(/bin/bash "$script_dir/mc-budget.sh" admit --program "$program" session --now "$NOW" 2>&1); then
          noted kept "$id" "the budget did not admit it: $(sanitize_printable "$(printf '%s' "$dr_adm" | awk -F '\t' 'NR == 1 { print ($2 != "" ? $2 : $0) }' | cut -c1-200)" -)"
          continue
        fi
        set -- --program "$program" --kind "$(field "$e/entry" kind)" --scope "$(field "$e/entry" scope)" --brief "$e/brief"
        for k in backend cwd repo; do
          v=$(field "$e/entry" "$k")
          [ "$v" = - ] || [ -z "$v" ] || set -- "$@" "--$k" "$v"
        done
        for r in $(field "$e/entry" rules); do
          [ "$r" = - ] || set -- "$@" --rules "$r"
        done
        for k in goal reason reason-held; do
          v=$(field "$e/entry" "$k")
          [ "$v" = - ] || [ -z "$v" ] || set -- "$@" "--$k" "$v"
        done
        set -- "$@" --queued "$id"
        origin=$(field "$e/entry" origin)
        dr_errf=$(mktemp "$udir/.launch.err.XXXXXX") || {
          noted kept "$id" "cannot stage the launch"
          continue
        }
        dr_out=$( (as_holder && cd "$origin" && detached /bin/bash "$script_dir/mission-control-launch.sh" launch "$@") 2>"$dr_errf" </dev/null)
        dr_rc=$?
        dr_err=$(tail -n 1 "$dr_errf" 2>/dev/null | cut -c1-200)
        rm -f "$dr_errf"
        case $dr_rc in
          0)
            name=$(printf '%s\n' "$dr_out" | awk -F '\t' '$1 == "launch" && $2 == "name" { print $3 }')
            outcome launched "$id" "${name:--}"
            rm -rf "$e"
            ;;
          3 | 4) [ ! -d "$e" ] || retry "$e" "$id" "launch exit $dr_rc: $(sanitize_printable "$dr_err" -)" ;;
          *)
            outcome failed "$id" "launch exit $dr_rc: $(sanitize_printable "$dr_err" -)"
            rm -rf "$e"
            ;;
        esac
        ;;
      *) printf '%s\n' "$prog: skipping queue entry $id: no action it knows" >&2 ;;
    esac
  done
  for w in $dr_ws; do
    mc_valid_handle "$w" || continue
    case $dr_resumed in *" $w "*) continue ;; esac
    case $(/bin/sh "$script_dir/fleet-streamjson.sh" status "$w" 2>/dev/null) in
      "status $w limited "*) ;;
      *) continue ;;
    esac
    dr_msg=$(mktemp "$udir/.handover.XXXXXX") || {
      noted failed "$w" "cannot write the handover"
      continue
    }
    if ! handover_text "$dr_windows" >"$dr_msg"; then
      noted failed "$w" "cannot write the handover"
      rm -f "$dr_msg"
      continue
    fi
    # Queued with its handover when it must wait, so a later drain resumes it
    # in its turn. One that cannot be queued resumes now, since no later drain
    # would find it, but only while this run has resumed none: a queue that
    # cannot be written (a full disk) must not turn into the burst.
    dr_go=1
    if ! resume_open; then
      if dr_id=$(new_entry resume "$dr_msg" "" "" "" "" "" "" "$w" "$udir" "staggered${TAB}1"); then
        noted kept "$dr_id" "$RO_WHY"
        dr_go=0
      elif [ "$RO_DONE" = 1 ]; then
        noted failed "$w" "cannot queue its staggered resume"
        dr_go=0
      else
        printf '%s\n' "$prog: cannot queue the staggered resume of $w; resuming it now" >&2
      fi
    fi
    if [ "$dr_go" = 1 ]; then
      if resume_session "$w" "$dr_msg"; then
        record_resume "$w"
        outcome resumed "$w"
      else
        noted failed "$w" "$RS_WHY"
      fi
      resume_close
    fi
    rm -f "$dr_msg"
  done
}

summary() { # summary <lead>
  printf '%s' "$OUTCOMES" | L=$1 awk -F '\t' '
    $1 == "launched" { l++ } $1 == "resumed" { r++ } $1 == "failed" { f++ } $1 == "kept" { k++ }
    END { printf "%s: %d queued unit(s) launched, %d session(s) resumed, %d failed, %d kept for a later drain", ENVIRON["L"], l, r, f, k }'
}

take_lock() {
  pw_lock_try "$udir/lock"
  case $? in
    0) trap 'pw_lock_release_all' EXIT ;;
    1)
      printf 'busy\n'
      exit 0
      ;;
    *) mc_fail "cannot take the usage lock" ;;
  esac
}

watch() {
  mc_gate_or_exit mc-usage
  take_lock
  thr=$(mc_knob mission_control_usage_hold parse_hold) || exit 1
  # An invalid stagger knob fails the watch only once the hold is up to date
  # (set or kept), so a setting that matters after a reset never keeps
  # launches unheld; it fails before a release, whose drain needs the knobs,
  # so the hold stays, and with no hold, before draining.
  knobs_bad=""
  resume_knobs || knobs_bad=1
  PREV=$(held_rows) || mc_fail "cannot read the usage hold"
  since=""
  [ -z "$PREV" ] || since=$(field "$holdf" since)
  quota || mc_fail "cannot read the claude quota hold"
  cleared
  # A held quota with no usage hold recorded began at its own since. With no
  # hold, a frame from before the last release is no fresh reading either: a
  # stopped worker's from an account switched away from would hold again at
  # every watch until its reset.
  release_floor=$(field "$lastf" reset 2>/dev/null) || release_floor=""
  mc_valid_uint "$release_floor" || release_floor=""
  # A release dated ahead of the clock (a clock stepped back) would floor out
  # every reading until the clock caught up, launching unheld meanwhile.
  [ -z "$release_floor" ] || [ "$release_floor" -le "$NOW" ] || release_floor=""
  windows "${since:-${QUOTA_SINCE:-$release_floor}}"
  ABSENT=" "
  FRAME_UNKNOWN=0
  if printf '%s\n' "$PREV" | awk '$1 == "session" || $1 == "weekly" { f = 1 } END { exit !f }'; then
    windows_absent "$since"
  fi
  hold_now "$thr"
  printf '%s\n' "$CUR" | awk 'NF == 3 { print "held\t" $1 "\t" $2 "\t" $3 }'
  # A held quota that has cleared is a reset even with no hold recorded: its
  # clearing reading can arrive before any watch sees it held (a paused
  # fleet, the doubled cadence), and nothing else releases it.
  if [ -z "$CUR" ] && { [ -n "$PREV" ] || [ "$QUOTA" = held ]; }; then
    [ -z "$knobs_bad" ] || exit 1
    gone=$(printf '%s\n' "$PREV" | awk 'NF { printf "%s%s", s, $1; s = "." }')
    [ -n "$gone" ] || gone=quota
    [ -n "$since" ] || since=$QUOTA_SINCE
    rm -f "$holdf" "$probef" || mc_fail "cannot clear the usage hold"
    if [ "$QUOTA" = held ]; then
      /bin/sh "$script_dir/quota-hold.sh" resume --vendor claude --reason "the usage window reset" --now "$NOW" >/dev/null \
        || mc_fail "cannot release the claude quota hold"
      printf 'released-quota\tclaude\n'
    fi
    drain "$(printf '%s' "$gone" | tr . ' ')"
    {
      printf 'format\t1\nsince\t%s\nreset\t%s\nwindows\t%s\n' "${since:-$NOW}" "$NOW" "$gone"
      printf '%s' "$OUTCOMES" | awk 'NF { print "outcome\t" $0 }'
    } | mc_write "$lastf" || mc_fail "cannot write the reset record"
    printf 'event\tusage-reset\t%s\t%s; tell the operator what mc-usage.sh report prints\n' "$gone" \
      "$(summary "the $(printf '%s' "$gone" | tr . ' ') usage window reset")"
    return 0
  fi
  if [ -n "$CUR" ]; then
    if [ -z "$PREV" ]; then
      write_hold "$NOW" || mc_fail "cannot write the usage hold"
      first=$(printf '%s\n' "$CUR" | head -n 1)
      # shellcheck disable=SC2086 # the window, its percent and its reset
      set -- $first
      if [ "$1" = quota ]; then
        text="launches held: a session stopped on the claude usage limit"
      else
        text="launches held: the $1 usage window is at $2%"
      fi
      [ "$3" = - ] || text="$text until $(mc_iso "$3")"
      printf 'event\tusage-held\t%s\t%s; queue the next units with mc-usage.sh enqueue\n' "$1" "$text"
    else
      write_hold "$since" || mc_fail "cannot write the usage hold"
    fi
    [ -z "$knobs_bad" ] || exit 1
    if [ "$CUR" = "quota - $QUOTA_RESET" ] && mc_valid_uint "$QUOTA_RESET" && [ "$NOW" -ge "$QUOTA_RESET" ]; then
      probe
    fi
    return 0
  fi
  # No hold: an entry still queued (a launch the budget did not admit at the
  # reset, one queued since) drains now.
  [ -z "$knobs_bad" ] || exit 1
  if [ -n "$(queue_ids)" ]; then
    drain ""
    if [ -n "$OUTCOMES" ]; then
      if [ -f "$lastf" ]; then
        printf '%s' "$OUTCOMES" | awk 'NF { print "outcome\t" $0 }' >>"$lastf" || mc_fail "cannot extend the reset record"
      fi
      printf 'event\tusage-drained\t%s\t%s\n' "$program" "$(summary "the usage queue drained")"
    fi
  fi
}

report() {
  [ -f "$lastf" ] || return 0
  rp_since=$(field "$lastf" since)
  mc_valid_uint "$rp_since" || mc_fail "the reset record is unreadable"
  rp_kinds=""
  rp_duties=$(/bin/bash "$script_dir/mc-duties.sh" files --program "$program" 2>/dev/null) || rp_duties=""
  for d in $(printf '%s\n' "$rp_duties" | cut -f1); do
    rp_kinds="$rp_kinds $(/bin/bash "$script_dir/mc-duties.sh" get "$d" kinds 2>/dev/null | tr -d '[],')"
  done
  rp_events=$(mc_event list --program "$program" --limit 100000 2>/dev/null) || mc_fail "cannot read the events"
  printf '%s\n' "$rp_events" | S=$rp_since K="$rp_kinds" awk -F '\t' '
    BEGIN { n = split(ENVIRON["K"], k, " "); for (i = 1; i <= n; i++) dk[k[i]] = 1 }
    NF >= 4 && $2 + 0 >= ENVIRON["S"] + 0 {
      c = ""
      if ($3 == "session-landed") c = "landed"
      else if ($3 == "usage-bypass") c = "bypass"
      else if ($3 == "stall-dead" || $3 == "tmux-server-lost" || $3 == "stream-json-worker-dead" || $3 == "watcher-stopped") c = "failed"
      else if ($3 in dk) c = "decision"
      if (c != "") { t = $5; gsub(/[^[:print:]]/, "", t); print c "\t" $4 "\t" t }
    }'
  # A kept entry is named only while it still waits, its latest reason only.
  awk -F '\t' '$1 == "outcome" && ($2 == "failed" || $2 == "kept") {
      t = $4; gsub(/[^[:print:]]/, "", t)
      if ($2 == "failed") { print "failed\t" $3 "\t" t; next }
      if (!($3 in why)) order[++n] = $3
      why[$3] = t
    }
    END { for (i = 1; i <= n; i++) print "kept\t" order[i] "\t" why[order[i]] }' "$lastf" | while IFS= read -r rp_line; do
    case $rp_line in
      kept"$TAB"*)
        rp_id=${rp_line#kept"$TAB"}
        rp_id=${rp_id%%"$TAB"*}
        valid_id "$rp_id" && [ -d "$queue/$rp_id" ] || continue
        ;;
    esac
    printf '%s\n' "$rp_line"
  done
}

case $verb in
  watch)
    [ "${#args[@]}" -eq 0 ] || usage
    watch
    ;;
  held)
    [ "${#args[@]}" -eq 0 ] || usage
    rows=$(live_rows) || mc_fail "cannot read the usage hold"
    if [ -z "$rows" ]; then
      printf 'clear\n'
      exit 1
    fi
    printf '%s\n' "$rows" | awk 'NF == 3 { print "held\t" $1 "\t" $2 "\t" $3 }'
    ;;
  enqueue)
    [ "${#args[@]}" -eq 0 ] || usage
    if [ -n "$resume" ]; then
      [ -z "$kind$scope$backend$cwd$repo$rules" ] || usage
      mc_valid_handle "$resume" || mc_usage_fail "invalid session '$(sanitize_printable "$resume")'"
      # The drain steers the session, so it must be a stream-json one this
      # program launched, and the brief one steer takes (scripts/fleet-streamjson.sh).
      sessions=$(/bin/bash "$script_dir/mission-control-launch.sh" list 2>/dev/null) || mc_fail "cannot list the sessions"
      printf '%s\n' "$sessions" | P=$program W=$resume awk -F '\t' '$1 == ENVIRON["W"] && $2 == ENVIRON["P"] && $5 == "stream-json" { f = 1 } END { exit !f }' \
        || mc_usage_fail "$resume is no stream-json session program $program launched"
      if [ -n "$brief" ] && [ -f "$brief" ] && [ -r "$brief" ]; then
        [ "$(head -c 65537 <"$brief" | wc -c | tr -d ' ')" -le 65536 ] || mc_usage_fail "--brief exceeds the 64 KiB a steered turn takes"
        [ "$(tr -d '[:space:]' <"$brief" | wc -c | tr -d ' ')" != 0 ] || mc_usage_fail "--brief holds only blanks"
      fi
      action=resume
    else
      action=launch
      kinds=$(/bin/bash "$script_dir/mission-control-launch.sh" kinds 2>/dev/null) || mc_fail "cannot list the session kinds"
      kinds=$(printf '%s\n' "$kinds" | cut -f1)
      case " $(printf '%s' "$kinds" | tr '\n' ' ') " in
        *" $kind "*) [ -n "$kind" ] || mc_usage_fail "--kind is required" ;;
        *) mc_usage_fail "unknown session kind '$(sanitize_printable "$kind")'" ;;
      esac
      valid_scope "$scope" || mc_usage_fail "refusing the scope '$(sanitize_printable "$scope")'"
      [ -n "$brief" ] || mc_usage_fail "--brief is required"
      case $backend in '' | stream-json | tmux) ;; *) mc_usage_fail "--backend is stream-json or tmux" ;; esac
      [ -z "$cwd" ] || cwd=$(abs_dir --cwd "$cwd") || exit 2
      [ -z "$repo" ] || repo=$(abs_dir --repo "$repo") || exit 2
      for r in $rules; do
        case $r in duty:* | repo:*) valid_scope "$r" && continue ;; esac
        mc_usage_fail "--rules takes a duty:<id> or repo:<name> rule scope"
      done
      FH=$(mc_fleet_home) || mc_fail "cannot resolve the fleet home"
      # One the launcher has no name for is refused by its replay.
      eq_name=$(/bin/sh "$script_dir/mission-control-launch.sh" name --program "$program" --kind "$kind" --scope "$scope" 2>/dev/null </dev/null) || {
        lr_mark="$FH/mission-control/launch-rules-live"
        ! launch_rules_marked || mc_fail "cannot name the launch, which the core's launch rules would judge"
        eq_name=''
      }
      set -- --program "$program" --kind "$kind" --scope "$scope"
      # Where the launcher places it (launch_place, mission-control-launch.sh).
      eq_branch=''
      if [ -n "$cwd" ]; then
        eq_branch=$(git -C "$cwd" symbolic-ref -q --short HEAD 2>/dev/null </dev/null) || eq_branch=''
      else
        case $scope in
          *:*:*) ;;
          *:task-*) eq_branch="planwright/${scope%:task-*}/task-${scope##*:task-}" ;;
        esac
      fi
      [ -z "$eq_branch" ] || set -- "$@" --branch "$eq_branch" --dir "${cwd:-${repo:-$(pwd -P)}}"
      [ -z "$eq_name" ] || launch_rules_judge queue "$FH" "$eq_name" "$@" || {
        printf '%s\n' "$prog: $lr_why; nothing was queued" >&2
        exit 4
      }
      # Its own words as they were given, else what it takes from its work. A
      # goal the core judged is the one it keeps.
      if launch_purpose_given; then
        [ "${lr_first:-}" = admitted ] || lr_goal=$LP_GOAL
        lr_reason=$LP_REASON lr_held=''
      fi
    fi
    if [ -n "$brief" ]; then
      [ -f "$brief" ] && [ -r "$brief" ] && [ -s "$brief" ] || mc_usage_fail "--brief must name a readable, non-empty regular file"
    fi
    origin=$(pwd -P) || mc_fail "cannot resolve the current directory"
    case $origin in *[[:cntrl:]]*) mc_usage_fail "the current directory holds a control character" ;; esac
    id=$(new_entry "$action" "$brief" "$kind" "$scope" "$backend" "$cwd" "$repo" "${rules# }" "$resume" "$origin" \
      "goal${TAB}${lr_goal:--}
reason${TAB}${lr_reason:--}
reason-held${TAB}${lr_held:--}") || exit 1
    printf 'queued\t%s\n' "$id"
    ;;
  list)
    [ "${#args[@]}" -eq 0 ] || usage
    queue_ids | while IFS= read -r id; do
      valid_id "$id" || continue
      e="$queue/$id/entry"
      a=$(field "$e" action)
      s=$(field "$e" scope)
      [ "$a" != resume ] || s=$(field "$e" worker)
      printf 'entry\t%s\t%s\t%s\t%s\n' "$id" "$(sanitize_printable "$a" -)" "$(sanitize_printable "$(field "$e" trigger)" -)" "$(sanitize_printable "$s" -)"
    done
    ;;
  drop)
    [ "${#args[@]}" -eq 1 ] || usage
    valid_id "${args[0]}" || mc_usage_fail "invalid entry id"
    [ -d "$queue/${args[0]}" ] || {
      printf '%s\n' "$prog: no queue entry ${args[0]}" >&2
      exit 3
    }
    rm -rf "${queue:?}/${args[0]}" || mc_fail "cannot drop the entry"
    printf 'dropped\t%s\n' "${args[0]}"
    ;;
  drain)
    [ "${#args[@]}" -eq 0 ] || usage
    mc_gate_or_exit mc-usage
    take_lock
    rows=$(live_rows) || mc_fail "cannot read the usage hold"
    [ -z "$rows" ] || mc_fail "launches are held until the usage window resets; the watch drains the queue then"
    resume_knobs || exit 1
    drain ""
    ;;
  report)
    [ "${#args[@]}" -eq 0 ] || usage
    report
    ;;
  *) usage ;;
esac
