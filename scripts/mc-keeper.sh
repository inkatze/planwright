#!/usr/bin/env bash
# mc-keeper.sh — the session-keeper duty: track each launched session's pull
# request, retire the session and reclaim its worktree once the pull request
# lands, keep workers short-lived (retire the idle, hand over the old), and
# name the next ready unit to dispatch while others wait.
#
# `mc-keeper.sh --help` prints the contract: verbs, outputs, exit codes.
set -u
set -f
LC_ALL=C
export LC_ALL
unset CDPATH

prog=mc-keeper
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
mc-keeper.sh — the session-keeper duty: track each launched session's pull
request, retire the session and reclaim its worktree once the pull request
lands, keep workers short-lived (retire the idle, hand over the old), and
name the next ready unit to dispatch while others wait.

Driving a session to done (answering what the record settles, relaying only
forks and operator-only blockers) is the mission-control session's
judgment; this script holds the mechanics around it.

THE LEDGER is <runtime>/keeper.tsv, "# format: 1" then one line per
tracked session:
  <session><TAB><owner/name><TAB><pr><TAB><worktree|-><TAB><stage>
the stage `-`, or `retired` once a sweep retired the session and only its
worktree is left to reclaim (so a relaunch under the same name is never
retired for the old pull request).

Usage:
  mc-keeper.sh track --program <p> --session <name> --repo <owner/name>
                     --pr <n> [--worktree <dir>]
      record the session's pull request; a later track replaces the
      session's active line, while a line already retired and waiting to
      reclaim its worktree stays until that is done
  mc-keeper.sh sweep --program <p>
      for each tracked session whose pull request is MERGED or CLOSED (one
      gh read each, bounded): retire it (scripts/mission-control-launch.sh
      retire), then reclaim its worktree (scripts/mc-reclaim.sh reclaim),
      and drop its exact line once both are done and, under the runner,
      the landing is in the event store; a line a later track replaced
      meanwhile is left alone; a tmux window the retire left open is named
      on stderr with the reason (under the runner once per landing), and
      where that is what held the session the held line says so; one line
      per act:
        landed<TAB><session><TAB><state>
        retired<TAB><session>                the retire just done
        reclaimed<TAB><session><TAB><worktree>
        held<TAB><session><TAB><what stayed>
        dropped<TAB><session>                the line, once nothing is left
        open<TAB><session>
        unknown<TAB><session><TAB><why>      the read failed; kept
      first, it clears the decision-queue row of each visual flight parked
      for the operator (scripts/flight-lifecycle.sh) from one of the
      program's repositories, once its branch's pull request has merged or
      closed and none is open (a tmux flight only once its completion was
      pushed); a failed read never fails the run, and stops the pass:
        settled<TAB><handle><TAB>MERGED|CLOSED
        park-unknown<TAB><handle><TAB><why>  not read; kept
  mc-keeper.sh next --program <p> --spec <dir> [--now <epoch>]
      the units of the spec bundle at <dir> (scripts/orchestrate-state.sh,
      run from the directory's repository) that can start now:
        dispatch<TAB><spec>:task-<id>        ready and held by no session
        waiting<TAB><spec>:task-<id><TAB>in-progress
        held<TAB><spec>:task-<id><TAB><why>  ready, but a launched session
                                             holds its scope, or the budget
                                             does not admit a session
                                             (scripts/mc-budget.sh admit,
                                             its reason after a colon)
      a unit in progress never holds back a ready one; a session holds a
      unit when the launcher lists the scope <spec>:task-<id> for this
      program, or for another program whose repositories include the
      spec's own, matched by git common directory (or one that cannot be
      told: no longer configured, or a row naming none)
  mc-keeper.sh bounds --program <p> [--now <epoch>]
      the worker, reviewer and ad-hoc sessions of the program a bound ends,
      one line each, read-only:
        retire<TAB><session><TAB><launched><TAB>idle <n>s, bound <b>s
        handover<TAB><session><TAB><launched><TAB>lived <n>s, bound <b>s
      idle past mission_control_worker_idle retires a tmux session whose
      pane has sat at the prompt that long, by the stall scan's last
      sample; a stream-json session whose last turn completed (status
      `completed`, any result) past mission_control_worker_completed_grace
      retires too, its line naming that result:
        retire<TAB><session><TAB><launched><TAB>completed result=<r> <n>s ago, grace <g>s
      so a finished worker stops holding a host slot. Otherwise, lived past
      mission_control_worker_lifetime since its launch hands over. A
      session whose last line is a question (a tmux pane the stall scan reads idle-question, a stream-json turn whose
      final text ends in `?`) is parked on the operator and never retired
      here (without jq a stream-json one cannot be told apart, so none is
      retired), nor is a session whose registry row records a live wait
      (operator, ci or ready-flip: parked, never idle), and a kickoff relay (scope kickoff-<spec>) is never bound
  mc-keeper.sh watch [--program <p>] [--now <epoch>]
      the duty's watcher (also what a run with no arguments does under the
      runner): first, where a worker was launched on another host from here,
      scripts/mc-remote.sh watch, started and not waited for, which raises
      the prompts of such workers; then the stall scan (scripts/mc-stall.sh scan, which emits its own
      events); the removal of every panel activation record whose session
      has no live process (scripts/mc-panel.sh prune); the pending-prompt
      sweep (scripts/fleet-streamjson.sh alarm-scan --once over every stream-json worker on the machine,
      whatever version or verb launched it, so a request past the pending age
      is a high queue item pushed once and a dead worker's is settled), each
      request still waiting three minutes on, well inside that age, one
      pending-prompt-overdue event, subject the worker, announced once per
      request (a worker the launcher records for
      another program left to that program, a row-less one's program being
      the owner its dispatch record keeps while that program is configured,
      else its parent's row or record read the same way, else the
      configured program its name carries as
      mc-<program>-<kind>-<10 hex>[-<suffix>], as a polish session a worker
      spawns does; each request of one none of them owns, or of one whose
      program has no live mission control (no launched mission-control row,
      or every one positively dead by mc-stall.sh liveness), is raised once
      as a stream-json-worker-unowned event under the hub program
      mission_control_escalation_hub names, or under the program whose
      keeper found it when none is configured, never to every
      program), and a request that has just
      arrived one pending-prompt event per pass that sees it (the requests
      new to that pass batched into the one event, which names every
      request still waiting, worker and request id, so a repeat ask is never
      folded into an event already read), and a dead worker this
      scan settled one stream-json-worker-dead
      event, whatever its program. A live worker with a request waiting, no
      launcher row and a program its record, parent or name gives is raised
      once more, as a stream-json-worker-unregistered event under that
      program; not while the launcher's list, the program list or the
      session kinds cannot be read, nor for a worker whose
      registry file the list skipped (another format's row). The
      orphan sweep: each process
      scripts/mc-stall.sh orphans has listed for a minute is one
      stream-json-worker-orphaned event, announced once for the machine
      under the hub program, else the program whose keeper found it, and
      never signalled; the park sweep: each stream-json worker, reviewer or ad-hoc session
      of the program parked on the operator (its registry row records an
      operator wait, a pidfile is left, and its event log still ends at
      the clean result of a turn of this launch; the park starts at the
      later of that result and the wait's own epoch) past
      mission_control_worker_completed_grace is one
      worker-parked-on-operator event, subject the session, raised once
      per park and ending with the first lines of that result; a kickoff
      relay is left out, and a wait on ci or a ready flip is no park;
      printing
        announced<TAB>pending-prompt|pending-prompt-overdue|stream-json-worker-dead|stream-json-worker-unowned|stream-json-worker-unregistered|stream-json-worker-orphaned|worker-parked-on-operator<TAB><worker>
      a PLANWRIGHT_STREAMJSON_PENDING_AGE that is not a positive number of
      seconds, or a pending, orphan or park sweep that ends non-zero, is said on stderr and
      raised once as a keeper-sweep-failed event (the default age, 900,
      stands in for a bad one)
      then the bounds, under their own lock: each retire done (re-checked
      first, a tmux pane sampled again; no tmux one on a pass whose stall
      scan failed) one worker-retired-idle event, raised again on a later
      pass when the store refused it, a tmux window it left open named on
      stderr with the reason, one that holds the session said once per
      launch, there and as a worker-retire-held event nobody has to act on,
      and tried again on every pass, and
      each handover one worker-handover-due event, the handover requested
      once per launch through scripts/session-handover.sh request where it
      is installed (mission control retires the session and launches its
      successor otherwise),
      printing
        announced<TAB>worker-retired-idle|worker-retire-held|worker-handover-due<TAB><session>
      then sweep, each landing one session-landed event in the
      program's event store, subject the session, text
      `<owner/name>#<pr> <state>, retired|held[: <what stayed>]`, printing
        announced<TAB>session-landed<TAB><session>
      once per pull request, state and outcome while it stays tracked,
      so a landing held run after run wakes the session once for a tmux
      window that stays open and once for any other hold (that record,
      <runtime>/keeper-announced, is also what the panel's health line reads
      for a worker still live after its landing); the program from
      PLANWRIGHT_MC_PROGRAM when --program is absent
  mc-keeper.sh arrival --worker <name> [--now <epoch>]
      what a stream-json worker's supervisor (scripts/fleet-streamjson.sh)
      runs when it records a request, so the request is raised now rather
      than at the watcher's next pass. It reads the fleet daemon gate and
      the program list from the core and the adopter overlay alone,
      whatever checkout it runs in and whatever machine-local file its
      environment names, so a program or a pause only a repository's own
      layers or such a file configure is not seen here. The worker's
      program is read in the watch's order (launcher row, dispatch record,
      parent, name), except that a dispatch record, the worker's or its
      parent's, naming a program those layers do not configure ends the
      read there, where a watch whose layers lack it too goes on to the
      parent or the name. The
      watch's arrival sweep runs once as that program over that worker's
      requests alone, and when it announced a pending-prompt the
      program's wake is relayed (scripts/mc-wake.sh relay), printing the
      sweep's announced line and the relay's own prefixed `wake`. Its
      event names the worker's waiting requests and no other worker's:
      only the watch settles a dead worker's requests before naming what
      waits, and what it raises as unowned or unregistered, and its
      pruning of what was announced, stay the watch's too. The sweep is
      held under one lock per program, here and in the watch, and both
      read one record of what was announced, so the two never race to
      raise one request twice. While that lock is held one arrival per
      worker waits for it, for every request the worker records meanwhile;
      a later one exits 0 at once, and what a waiter that died or gave up
      leaves is the watch's to raise. A request can still be raised again after
      a pass that stores its event and stops or fails before recording it
      announced, or after a watch pass that cannot read the launcher list
      (docs/fleet.md names the cases). The
      arrival prints nothing more and exits 0, leaving the watch's pass to
      raise what is left, unowned requests included, as it does without
      this verb, for: a worker no program owns or whose program those
      layers do not configure; one with nothing waiting, every waiting
      request already announced or past the pending age, or whose journal
      is missing or a link; a journal, fleet state home, launcher list,
      launcher session kinds or program list that cannot be read, which
      stderr (the worker's supervisor.log) names; and a
      paused fleet daemon gate, which prints `paused`. A broken gate
      prints `blocked<TAB><exit>` and exits 1.

Exit codes: 0 done; 1 a store, a read, a retire or reclaim that failed or
is still held (a launch or retire in flight, a worktree not yet
reclaimable; not an idle session its tmux window holds), an event the store
refused, a lock held past its budget, a relay that failed, or a blocked
daemon gate; 2 usage; 3 the program is not configured (never for arrival).

Portable bash 3.2 / BSD tooling.
HELP
}

usage() {
  mc_usage_fail "usage: mc-keeper.sh track|sweep|next|bounds|watch --program <p> ... | arrival --worker <name>; mc-keeper.sh --help for each verb"
}

case ${1:-} in
  --help | -h)
    help_text
    exit 0
    ;;
esac
if [ $# -eq 0 ] && [ -n "${PLANWRIGHT_MC_PROGRAM:-}" ]; then
  set -- watch
fi
[ $# -ge 1 ] || usage
verb=$1
shift
program=""
session=""
slug=""
pr=""
worktree="-"
spec=""
now=""
worker=""
# Read by worker_program_own, set by an arrival alone, never taken from the
# environment.
wp_keep_unlisted=""
while [ $# -gt 0 ]; do
  case $1 in
    --program | --session | --repo | --pr | --worktree | --spec | --now | --worker)
      [ $# -ge 2 ] || usage
      mc_valid_text "$2" || mc_usage_fail "$1 takes text with no control byte"
      case $1 in
        --program) program=$2 ;;
        --session) session=$2 ;;
        --repo) slug=$2 ;;
        --pr) pr=$2 ;;
        --worktree) worktree=$2 ;;
        --spec) spec=$2 ;;
        --worker) worker=$2 ;;
        --now)
          mc_valid_uint "$2" || mc_usage_fail "--now takes an epoch"
          now=$2
          ;;
      esac
      shift 2
      ;;
    *) usage ;;
  esac
done
[ "$verb" != watch ] || [ -n "$program" ] || program=${PLANWRIGHT_MC_PROGRAM:-}
mc_usable_tmpdir
# keeper_paths: the program's runtime directory and the stores under it.
keeper_paths() {
  runtime=$(mc_runtime "$program") || mc_fail "cannot resolve the runtime directory"
  ledger="$runtime/keeper.tsv"
  seen="$runtime/keeper-announced"
}
if [ "$verb" = arrival ]; then
  # The program is the worker's, read once the helpers below are defined.
  [ -z "$program" ] || usage
  mc_valid_handle "$worker" || mc_usage_fail "--worker takes a stream-json worker's name"
else
  [ -n "$program" ] || usage
  mc_require_program "$program"
  keeper_paths
fi

launcher() { /bin/bash "$script_dir/mission-control-launch.sh" "$@"; }

# left_open_said <launcher output>: pass on to stderr the launcher's word on a
# tmux window its retire left open, where the session may still run unrecorded.
left_open_said() {
  printf '%s\n' "$1" | while IFS= read -r lo_line; do
    case $lo_line in
      "mission-control-launch: left @"*) printf '%s\n' "$prog: $(printf '%s' "${lo_line#*: }" | mc_clean)" >&2 ;;
    esac
  done
}

# retire_said <launcher output>: the line that says how a retire ended: its own
# record where it printed one, which a word on stderr may precede.
retire_said() {
  printf '%s\n' "$1" | awk -F '\t' '
    NR == 1 { first = $0 }
    $1 == "retire" { said = $0; exit }
    END { print (said == "" ? first : said) }'
}

# held_open <launcher output>: the launcher's word on the tmux window that kept
# a retire from releasing its session: the first it left open, where its record
# says the pane was held; nothing otherwise.
held_open() {
  case $1 in *"	partial	"*"	held=pane,"*) ;; *) return 0 ;; esac
  printf '%s\n' "$1" | sed -n 's/^mission-control-launch: \(left @[0-9 @]* open: .*\)/\1/p' | head -n 1 | mc_clean
}

# A forge read that hangs must not stall the stall scan sharing this run.
GH_BOUND=60
gh_bounded() { /bin/sh "$script_dir/bounded-run.sh" "$GH_BOUND" gh "$@"; }

# rows: the ledger's rows, after its format line.
rows() {
  [ -f "$ledger" ] || return 0
  mc_store_ok "$ledger" || mc_fail "the ledger has a missing or unknown format: $ledger"
  awk 'NR > 1' "$ledger" || mc_fail "cannot read $ledger"
}

# row_live <row>: the exact ledger row is still there (a later track may
# have re-pointed the session).
row_live() {
  rl_rows=$(rows) || exit 1
  printf '%s\n' "$rl_rows" | R=$1 awk 'BEGIN { r = ENVIRON["R"] } $0 == r { f = 1 } END { exit !f }'
}

# The ledger has its own lock, never the fleet lock: a retire runs inside
# its critical section, and the retire's own steps take the fleet lock.
ledger_lock() {
  pw_lock_acquire "$runtime/keeper.lock" || mc_fail "cannot take the ledger lock"
}
ledger_unlock() { pw_lock_release "$runtime/keeper.lock" >/dev/null 2>&1; }

# replace_row <row> [<new row>]: put <new row> in place of that exact row,
# or drop it; the caller holds the ledger lock.
replace_row() {
  rr_rows=$(rows) || exit 1
  rr_kept=$(printf '%s\n' "$rr_rows" | R=$1 N=${2:-} awk 'BEGIN { r = ENVIRON["R"]; n = ENVIRON["N"] } $0 == r { if (n != "") print n; next } NF { print }')
  { printf '# format: 1\n' && { [ -z "$rr_kept" ] || printf '%s\n' "$rr_kept"; }; } | mc_write "$ledger" || mc_fail "cannot rewrite $ledger"
}

# say_key <session> <outcome>: the key a landing's outcome is announced under.
say_key() { printf '%s\n' "$1	$sw_r#$sw_p	$sw_state	$2"; }

# say <tag> <session> [<text>]: a sweep line, or under the runner the
# session's landing as an event, once per pull request, state and outcome. A
# hold over a tmux window that stays open is an outcome of its own, so one an
# unanswered tmux caused first never keeps the window from being named.
say() {
  if [ "$events" = 0 ]; then
    printf '%s\t%s%s\n' "$1" "$2" "${3:+	$3}"
    return 0
  fi
  case $1 in
    retired | held) ;;
    *) return 0 ;;
  esac
  say_as=$1
  case ${3:-} in "session (left @"*) say_as='held-open' ;; esac
  mc_announce "$program" "$seen" "$(say_key "$2" "$say_as")" session-landed "$2" "$sw_r#$sw_p $sw_state, $1${3:+: $3}"
}

sweep() {
  sw_rc=0
  sw_rows=$(rows) || exit 1
  while IFS= read -r sw_row; do
    [ -n "$sw_row" ] || continue
    IFS='	' read -r sw_s sw_r sw_p sw_w sw_stage <<EOF
$sw_row
EOF
    sw_state=$(gh_bounded pr view "$sw_p" --repo "$sw_r" --json state --jq .state 2>/dev/null) || {
      [ "$events" = 1 ] || printf 'unknown\t%s\tthe pull request read failed\n' "$sw_s"
      sw_rc=1
      continue
    }
    case $sw_state in
      MERGED | CLOSED) ;;
      OPEN)
        say open "$sw_s"
        continue
        ;;
      *)
        [ "$events" = 1 ] || printf 'unknown\t%s\tstate %s\n' "$sw_s" "$(sanitize_printable "$sw_state")"
        sw_rc=1
        continue
        ;;
    esac
    sw_held=""
    # A session retired on an earlier sweep is not retired again: the name
    # may since belong to a relaunch of the same scope. The row is re-read,
    # the retire run and its retired stage written in one hold of the
    # ledger lock, so a track re-pointing the session meanwhile is never
    # retired for this pull request, nor drops the line still owed a
    # reclaim.
    if [ "$sw_stage" != retired ]; then
      ledger_lock
      if ! row_live "$sw_row"; then
        ledger_unlock
        continue
      fi
      say landed "$sw_s" "$sw_state"
      # A landed unit ends any wait its session held, so the wait never holds it.
      sw_out=$(launcher retire "$sw_s" --force-parked 2>&1)
      sw_retire=$?
      sw_open=$(held_open "$sw_out")
      # Judged again on every pass, a window is said to stay open once.
      if [ -z "$sw_open" ] || [ "$events" = 0 ] || ! has_key "$seen" "$(say_key "$sw_s" held-open)"; then
        left_open_said "$sw_out"
      fi
      case $sw_retire in
        0) ;;
        3)
          # Neither a row nor a stream-json worker means already gone, or
          # never launched on a rung retire can close; a row still listed,
          # or a refusal naming an operation in flight, is one to wait out.
          case $sw_out in
            *"in flight"*) sw_held="session ($(printf '%s' "$sw_out" | head -n 1 | mc_clean))" ;;
          esac
          if [ -z "$sw_held" ]; then
            if sw_list=$(launcher list 2>/dev/null); then
              if printf '%s\n' "$sw_list" | S=$sw_s awk -F '\t' '$1 == ENVIRON["S"] { f = 1 } END { exit !f }'; then
                sw_held="session ($(printf '%s' "$sw_out" | head -n 1 | mc_clean))"
              fi
            else
              sw_held="session (the launcher's list cannot be read)"
            fi
          fi
          ;;
        *) sw_held="session (${sw_open:-$(retire_said "$sw_out" | mc_clean)})" ;;
      esac
      if [ -z "$sw_held" ]; then
        [ "$events" = 1 ] || printf 'retired\t%s\n' "$sw_s"
        sw_next="$sw_s	$sw_r	$sw_p	$sw_w	retired"
        replace_row "$sw_row" "$sw_next"
        sw_row=$sw_next
      fi
      ledger_unlock
    else
      row_live "$sw_row" || continue
      say landed "$sw_s" "$sw_state"
    fi
    # A worktree already gone needs no reclaim; any other path, even one that
    # cannot be read, goes to the reclaim, whose refusal holds the line. A
    # path is gone only when its nearest existing ancestor can be entered
    # and shows it missing.
    sw_gone=0
    case $sw_w in
      /*)
        if [ ! -e "$sw_w" ] && [ ! -L "$sw_w" ]; then
          # A dangling link stops the walk: what it points at may come back.
          sw_up=${sw_w%/*}
          while [ -n "$sw_up" ] && [ ! -e "$sw_up" ] && [ ! -L "$sw_up" ]; do sw_up=${sw_up%/*}; done
          ! (cd "${sw_up:-/}" 2>/dev/null) || sw_gone=1
        fi
        ;;
    esac
    if [ -z "$sw_held" ] && [ "$sw_w" != "-" ] && [ "$sw_gone" = 0 ]; then
      if sw_out=$(/bin/bash "$script_dir/mc-reclaim.sh" reclaim --program "$program" "$sw_w" 2>&1); then
        [ "$events" = 1 ] || printf 'reclaimed\t%s\t%s\n' "$sw_s" "$sw_w"
      elif ! row_live "$sw_row"; then
        # Another sweep took the line and its worktree meanwhile.
        continue
      else
        sw_held="worktree ($(printf '%s' "$sw_out" | tail -n 1 | mc_clean))"
      fi
    fi
    if [ -n "$sw_held" ]; then
      say held "$sw_s" "$sw_held"
      sw_rc=1
      continue
    fi
    # The row goes only once the store holds the landing, so a refused
    # event is raised again on the next sweep.
    if [ "$events" = 0 ] || say retired "$sw_s"; then
      ledger_lock
      replace_row "$sw_row"
      ledger_unlock
      [ "$events" = 1 ] || printf 'dropped\t%s\n' "$sw_s"
    else
      sw_rc=1
    fi
  done <<EOF
$sw_rows
EOF
  # The announced set keeps only the pull requests still tracked.
  if [ "$events" = 1 ] && [ -f "$seen" ]; then
    sw_cur=$(rows) || exit 1
    sw_live=$(printf '%s\n' "$sw_cur" | awk -F '\t' 'NF { print $1 "\t" $2 "#" $3 }')
    sw_kept=$(LIVE=$sw_live awk -F '\t' 'BEGIN { n = split(ENVIRON["LIVE"], l, "\n"); for (i = 1; i <= n; i++) live[l[i]] = 1 } (($1 "\t" $2) in live)' "$seen") || return 1
    { [ -z "$sw_kept" ] || printf '%s\n' "$sw_kept"; } | mc_write "$seen" || return 1
  fi
  return "$sw_rc"
}

# flight_parks: a visual flight parked for the operator whose branch's pull
# request has since merged or closed waits on nobody, but nothing else clears
# its queue row: a flight placed outside mission control has no ledger line,
# and its own retire waits for a worktree removal that may never come. Each
# such row of a flight from one of the program's repositories (its checkout
# the repository or a worktree under it) is cleared, only while it is still
# the row judged. One still open, none, or a read that fails keeps it, and
# the first failed read stops the pass, so a hung forge costs one bound.
#
# A tmux flight whose completion was never pushed (no landing reference
# beside its brief) keeps its park: the park is what stops the crash sweep
# (scripts/flight-lifecycle.sh supervise) relaunching its dead worker.
flight_parks() {
  fp_home=$(mc_fleet_home) || return 0
  fp_store=$fp_home/attention/state
  [ -f "$fp_store" ] && [ ! -L "$fp_store" ] || return 0
  fp_rows=$(awk -F '\t' '$3 == "awaiting-input" && index($9, "flight-parked: ") == 1 && index($2, "flight:") == 1 {
      id = substr($2, 8)
      if (id ~ /^[a-z0-9][a-z0-9-]*$/ && ($1 == "tmux-flight-" id || $1 == "print-flight-" id)) print $1 "\t" id "\t" $4
    }' "$fp_store" 2>/dev/null) || return 0
  [ -n "$fp_rows" ] || return 0
  fp_repos=$(/bin/bash "$script_dir/mc-program.sh" get "$program" repositories 2>/dev/null) || return 0
  # Each repository as written and as resolved, each naming the resolved
  # directory the forge is asked from.
  fp_mine=""
  while IFS= read -r fp_r; do
    [ -n "$fp_r" ] || continue
    fp_rr=$(cd -- "$fp_r" 2>/dev/null && pwd -P) || continue
    fp_mine="$fp_mine$fp_r	$fp_rr
$fp_rr	$fp_rr
"
  done <<EOF
$fp_repos
EOF
  fp_failed=0
  while IFS='	' read -r fp_h fp_id fp_stamp; do
    [ -n "$fp_h" ] || continue
    fp_fd=$fp_home/flights/$fp_id
    fp_ck=$fp_fd/checkout
    [ -f "$fp_ck" ] && [ ! -L "$fp_ck" ] || continue
    case $fp_h in
      tmux-flight-*) [ -e "$fp_fd/landing" ] || [ -L "$fp_fd/landing" ] || continue ;;
    esac
    fp_dir=$(head -n 1 "$fp_ck" 2>/dev/null)
    case $fp_dir in /*) ;; *) continue ;; esac
    # A worktree removed since keeps its recorded path.
    fp_dir=$(cd -- "$fp_dir" 2>/dev/null && pwd -P) || fp_dir=$(head -n 1 "$fp_ck" 2>/dev/null)
    fp_repo=$(printf '%s' "$fp_mine" | D=$fp_dir awk -F '\t' '
      $1 != "" && (ENVIRON["D"] == $1 || index(ENVIRON["D"], $1 "/") == 1) { print $2; exit }')
    [ -n "$fp_repo" ] || continue
    if [ "$fp_failed" = 1 ]; then
      [ "$events" = 1 ] || printf 'park-unknown\t%s\tan earlier pull request read failed\n' "$fp_h"
      continue
    fi
    # A fork's pull request on a same-named branch is never the flight's. The
    # open ones are asked for apart, so no result cap can hide one.
    fp_states=''
    for fp_q in open closed; do
      if ! fp_got=$(cd -- "$fp_repo" && gh_bounded pr list --head "planwright/flight/$fp_id" --state "$fp_q" --limit 100 \
        --json state,isCrossRepository --jq '.[] | select(.isCrossRepository | not) | .state' 2>/dev/null); then
        fp_failed=1
        break
      fi
      fp_states="$fp_states$fp_got
"
      [ -z "$fp_got" ] || [ "$fp_q" != open ] || break
    done
    if [ "$fp_failed" = 1 ]; then
      [ "$events" = 1 ] || printf 'park-unknown\t%s\tthe pull request read failed\n' "$fp_h"
      continue
    fi
    case $fp_states in *OPEN*) continue ;; esac
    fp_state=$(printf '%s\n' "$fp_states" | awk '$0 == "MERGED" || $0 == "CLOSED" { s = (s == "MERGED" ? s : $0) } END { print s }')
    [ -n "$fp_state" ] || continue
    /bin/sh "$script_dir/fleet-attention.sh" clear "$fp_h" --if-row "flight:$fp_id" awaiting-input "$fp_stamp" >/dev/null 2>&1 </dev/null || continue
    [ "$events" = 1 ] || printf 'settled\t%s\t%s\n' "$fp_h" "$fp_state"
  done <<EOF
$fp_rows
EOF
  return 0
}

# pending_age_setting: PLANWRIGHT_STREAMJSON_PENDING_AGE must be a positive
# whole number of seconds. Both pending sweeps read it, and a value they cannot
# (15m, 0) made them end non-zero with nothing said, so no prompt was ever
# announced. A bad value is named on stderr and raised once as a
# keeper-sweep-failed event, and the shipped default stands in for it.
pending_age_setting() {
  pg_seen="$runtime/keeper-settings"
  pg_raw=${PLANWRIGHT_STREAMJSON_PENDING_AGE:-}
  pg_live=""
  if [ -n "$pg_raw" ] && { ! mc_valid_uint "$pg_raw" || [ "$pg_raw" -eq 0 ]; }; then
    pg_bad=$(printf '%s' "$pg_raw" | tr -c 'A-Za-z0-9._-' '?' | cut -c1-40)
    PLANWRIGHT_STREAMJSON_PENDING_AGE=900
    export PLANWRIGHT_STREAMJSON_PENDING_AGE
    printf '%s\n' "$prog: PLANWRIGHT_STREAMJSON_PENDING_AGE is '$pg_bad', not a positive number of seconds; using 900" >&2
    pg_live="pending-age	$pg_bad
"
    mc_announce "$program" "$pg_seen" "pending-age	$pg_bad" keeper-sweep-failed pending-age-setting \
      "PLANWRIGHT_STREAMJSON_PENDING_AGE is '$pg_bad', not a positive number of seconds; the keeper's pending-prompt sweeps use 900 until it is fixed" \
      || pg_rc=1
  fi
  mc_announce_prune "$pg_seen" "$pg_live" || return 1
  return "${pg_rc:-0}"
}

# run_sweep <name> <function>: run one of the watch's sweeps; one that
# ends non-zero, whatever the cause, is said on stderr and raised once as a
# keeper-sweep-failed event, cleared when the sweep runs clean again, so a
# silent stop of the alerts it raises cannot go unnoticed.
run_sweep() {
  rs_seen="$runtime/keeper-sweep-$1"
  "$2" && {
    mc_announce_prune "$rs_seen" ""
    return $?
  }
  printf '%s\n' "$prog: the $1 sweep failed" >&2
  mc_announce "$program" "$rs_seen" "$1" keeper-sweep-failed "$1" \
    "the keeper's $1 sweep ended with an error, so what it covers may not be announced; run mc-keeper.sh watch by hand to see why" || true
  return 1
}

# listed <word> <list>: true when <word> is a whole line of <list>.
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

# owner_inputs: what owner_of reads, once per watch pass and in this shell
# rather than the subshells worker_program runs in: the configured programs
# and the launcher's session kinds. OI_OK is empty when either could not be
# read.
owner_inputs() {
  [ -z "${oi_read:-}" ] || return 0
  oi_read=1
  OI_OK=1
  oi_programs=$(/bin/bash "$script_dir/mc-program.sh" list 2>/dev/null) || OI_OK=""
  oi_kinds=$(launcher kinds 2>/dev/null) || OI_OK=""
  oi_kinds=$(printf '%s\n' "$oi_kinds" | awk -F '\t' 'NF { print $1 }')
}

# worker_program <worker> <launcher list> <fleet home>: the program a
# stream-json worker belongs to and where that was read, as
# <program><TAB>row|record|parent|name: its launcher row's; else the owner
# its dispatch record keeps (mission-control:<program>), which outlives a row
# that was removed; else its parent's (the session it was launched from
# inside, as fleet-streamjson.sh records it), but only from the parent's own
# row or record, never the parent's parent: the launching process sets the
# parent, so it counts only while a record the launcher wrote vouches for it,
# and a retired parent has neither; else the program its name carries under
# the grammar mission-control-launch.sh's session_name builds,
# mc-<program>-<kind>-<10 hex>, a sub-session (a polish pass) adding a
# -<suffix>. A record or name must give a program still configured: a removed
# one would send the prompt to a keeper that no longer runs. An arrival waives
# that for a record (worker_program_own), so its caller checks the program
# itself. A name two programs could parse gives none. Prints nothing when none
# names one. Needs owner_inputs.
worker_program() {
  wp_own=$(worker_program_own "$1" "$2" "$3")
  if [ -z "$wp_own" ]; then
    wp_f="$3/streamjson/$1/parent"
    if [ -f "$wp_f" ] && [ ! -L "$wp_f" ]; then
      wp_par=$(head -n 1 "$wp_f")
      if mc_valid_handle "$wp_par" && [ "$wp_par" != "$1" ]; then
        wp_own=$(worker_program_own "$wp_par" "$2" "$3")
        [ -z "$wp_own" ] || wp_own="${wp_own%%	*}	parent"
      fi
    fi
  fi
  [ -n "$wp_own" ] || wp_own=$(worker_program_name "$1")
  [ -z "$wp_own" ] || printf '%s\n' "$wp_own"
  return 0
}

# worker_program_own <worker> <launcher list> <fleet home>: worker_program's
# row and record reads for the worker itself. With wp_keep_unlisted set (an
# arrival) a record's program counts even when not configured, the worker's
# or its parent's, so the caller stops on it rather than passing the worker
# on to its parent's or its name's program.
worker_program_own() {
  wp_p=$(printf '%s\n' "$2" | W=$1 awk -F '\t' 'NF && $1 == ENVIRON["W"] { print $2; exit }')
  wp_src=row
  if [ -z "$wp_p" ]; then
    wp_src=record
    wp_m="$3/dispatch-markers/$1"
    if [ -f "$wp_m" ] && [ ! -L "$wp_m" ]; then
      wp_p=$(awk -F '\t' 'NR == 1 && index($3, "mission-control:") == 1 { print substr($3, 17) }' "$wp_m")
    fi
    [ -n "$wp_keep_unlisted" ] || listed "$wp_p" "$oi_programs" || wp_p=""
  fi
  mc_valid_program "$wp_p" && printf '%s\t%s\n' "$wp_p" "$wp_src"
  return 0
}

# worker_program_name <worker>: worker_program's name read.
worker_program_name() {
  wn_p=$(N=$1 P=$oi_programs K=$oi_kinds awk 'BEGIN {
    n = ENVIRON["N"]; np = split(ENVIRON["P"], p, "\n"); nk = split(ENVIRON["K"], k, "\n")
    for (i = 1; i <= np; i++) for (j = 1; j <= nk; j++) {
      if (p[i] == "" || k[j] == "") continue
      pre = "mc-" p[i] "-" k[j] "-"
      if (substr(n, 1, length(pre)) != pre) continue
      h = substr(n, length(pre) + 1, 10)
      after = substr(n, length(pre) + 11, 1)
      if (length(h) != 10 || h ~ /[^0-9a-f]/ || (after != "" && after != "-")) continue
      if (!(p[i] in hit)) { hit[p[i]] = 1; c++; m = p[i] }
    }
    if (c == 1) print m
  }')
  listed "$wn_p" "$oi_programs" || return 0
  mc_valid_program "$wn_p" && printf '%s\tname\n' "$wn_p"
  return 0
}

# owner_of <worker> <launcher list> <list read> <fleet home> [<no raise>],
# <list read> non-empty when the launcher's list was read: sets OW_PROGRAM,
# the program that hears the worker's prompts (empty: none, so each request
# is raised as unowned), and OW_LABEL, the label its prompt events carry after
# its name. A live worker no row names whose record, parent or name gives
# this program also has its one-time stream-json-worker-unregistered event
# raised here, unless <no raise> is non-empty (an arrival, which raises
# nothing but its worker's requests). With the launcher's list or
# owner_inputs' reads failed, no one-time event is raised. With the list
# unreadable a row cannot be told from its absence, so a worker nothing else
# owns is this program's (heard twice beats never); with only owner_inputs
# failed it stays unowned, raised once per request, and owner_of fails, so
# the sweep says so. A registry file the list skipped (another format's row)
# still counts as a row for that event.
owner_of() {
  owner_inputs
  OW_LABEL=""
  ow_got=$(worker_program "$1" "$2" "$4")
  OW_PROGRAM=${ow_got%%	*}
  ow_src=${ow_got#*	}
  if [ -z "$3" ] || [ -z "$OI_OK" ]; then
    [ -n "$OW_PROGRAM" ] || [ -n "$3" ] || OW_PROGRAM=$program
    if [ -n "$OI_OK" ]; then return 0; fi
    return 1
  fi
  [ -n "$OW_PROGRAM" ] && [ "$ow_src" != row ] || return 0
  ow_once=1
  if [ -e "$4/mission-control/sessions/$1" ] || [ -L "$4/mission-control/sessions/$1" ]; then
    ow_once=""
  fi
  # A record or a parent is the launcher's own write; a name is the worker's
  # say-so, so only its prompts are marked.
  [ "$ow_src" != name ] || [ -z "$ow_once" ] || OW_LABEL=" (no launcher row)"
  [ "$OW_PROGRAM" = "$program" ] && [ -n "$ow_once" ] && [ -z "${5:-}" ] || return 0
  case $ow_src in
    record) ow_by="its dispatch record" ;;
    parent) ow_by="its parent's row or record" ;;
    *) ow_by="its name" ;;
  esac
  announce_once "$1" "$4" "$program" unregistered \
    "stream-json worker $1 is live with no launcher row of its own, so the launcher does not retire or relaunch it; its prompts are raised here, since $ow_by gives $program; mission-control-launch.sh retire $1 closes it, a fresh launch replaces it"
}

# shellcheck disable=SC2329 # mc_knob calls it by name
parse_hub() {
  [ "$1" = none ] || mc_valid_program "$1" || return 1
  printf '%s\n' "$1"
}

# keeper_target: the program a raise that belongs to no program goes to, as
# KT_TARGET: the hub program (mission_control_escalation_hub), whose mission
# control sees every program; with none configured, the program whose keeper
# found it, KT_NOTE then saying so. A hub setting or program list that cannot
# be read fails.
keeper_target() {
  kt_hub=$(mc_knob mission_control_escalation_hub parse_hub) || return 1
  kt_known=$(/bin/bash "$script_dir/mc-program.sh" list) || return 1
  KT_TARGET=$program
  KT_NOTE=""
  if [ "$kt_hub" = none ]; then
    KT_NOTE=" (no hub program is configured, so it is raised under $program, whose keeper found it)"
  elif listed "$kt_hub" "$kt_known"; then
    KT_TARGET=$kt_hub
  else
    KT_NOTE=" (the hub program $kt_hub is not a configured program, so it is raised under $program, whose keeper found it)"
  fi
}

# announce_once <worker> <fleet home> <program> <stem> <text>: the one-time
# stream-json-worker-<stem> event about a live worker, raised under <program>
# by the pass that takes the <stem>-announced claim in the worker's
# directory, so no later pass raises it again; a refused announce releases
# the claim so a later pass retries. The claim is the dedupe, so the
# seen file mc_announce needs, keeper-<stem>, is emptied after each raise
# rather than growing by every row-less worker. A worker the rung does not
# report waiting on a request is left to a later pass, since a dead one's
# requests are the pending-age scan's to settle.
announce_once() {
  ao_dir="$2/streamjson/$1"
  ao_claim="$ao_dir/$4-announced"
  ao_seen="$2/mission-control/$3/keeper-$4"
  [ -d "$ao_dir" ] && [ ! -L "$ao_dir" ] || return 0
  [ ! -e "$ao_claim" ] && [ ! -L "$ao_claim" ] || return 0
  case $(/bin/sh "$script_dir/fleet-streamjson.sh" status "$1" 2>/dev/null) in
    "status $1 awaiting-input"*) ;;
    *) return 0 ;;
  esac
  mkdir -p -- "$2/mission-control/$3" || return 1
  # Claimed by linking a fresh file into place, which never opens what is
  # already there (a FIFO there would block an open for good).
  ao_t=$(mktemp "$ao_dir/.claim.XXXXXX" 2>/dev/null) || {
    [ -d "$ao_dir" ] || return 0
    return 1
  }
  if ! ln "$ao_t" "$ao_claim" 2>/dev/null; then
    rm -f "$ao_t"
    if [ -e "$ao_claim" ] || [ -L "$ao_claim" ] || [ ! -d "$ao_dir" ]; then
      return 0
    fi
    return 1
  fi
  rm -f "$ao_t"
  # A directory raced into place takes the link inside it: not this claim.
  [ -f "$ao_claim" ] && [ ! -L "$ao_claim" ] || return 0
  mc_announce "$3" "$ao_seen" "$1" "stream-json-worker-$4" "$1" "$5" || {
    rm -f "$ao_claim"
    return 1
  }
  mc_announce_prune "$ao_seen" ""
}

# announce_unowned <worker> <fleet home> <request id> [<program>]: a request
# no mission control can answer, on a worker worker_program gives no program or
# whose <program> has no live mission control (owner_reachable), is raised as
# one stream-json-worker-unowned event, however many programs' keepers see
# it: the first to take the request's claim in the worker's directory raises
# it, and a refused announce releases the claim so a later pass retries. Each
# request has a claim of its own, so one arriving after the first is raised
# too. The event goes to keeper_target's program, or to this keeper's own
# when that would be <program> itself. Its failure fails the pass
# before the claim, since the claim would fix a guessed destination for good.
announce_unowned() {
  au_dir="$2/streamjson/$1"
  au_claim="$au_dir/unowned-announced.$3"
  case $3 in
    '' | *[!A-Za-z0-9-]*) return 0 ;;
  esac
  [ -d "$au_dir" ] && [ ! -L "$au_dir" ] || return 0
  [ ! -e "$au_claim" ] || return 0
  keeper_target || return 1
  au_target=$KT_TARGET
  au_note=$KT_NOTE
  # A program never escalates to itself: its own queue is the one no live
  # mission control reads, and a claim taken for it would keep every other
  # keeper from raising the request where it is heard.
  if [ -n "${4:-}" ] && [ "$au_target" = "$4" ]; then
    [ "$program" != "$4" ] || return 0
    au_target=$program
    au_note=" (its program $4 is the hub program, so it is raised under $program, whose keeper found it)"
  fi
  mkdir -p -- "$2/mission-control/$au_target" || return 1
  if ! (
    set -C
    : >"$au_claim"
  ) 2>/dev/null; then
    [ -e "$au_claim" ] && return 0
    return 1
  fi
  if [ -n "${4:-}" ]; then
    au_why="the mission control of its program $4 is gone (no launched row, or every one positively dead), so none answers it"
  else
    au_why="no launcher row, dispatch record, parent or name gives the program it belongs to, so it is raised here as unowned"
  fi
  mc_announce "$au_target" "$2/mission-control/$au_target/keeper-unowned" "$1	$3" stream-json-worker-unowned "$1" \
    "stream-json worker $1 has request $3 waiting but $au_why; fleet-streamjson.sh pending $1 shows it, fleet-streamjson.sh answer $1 $3 --allow or --deny settles it, mission-control-launch.sh retire $1 closes the worker$au_note" \
    || {
      rm -f "$au_claim"
      return 1
    }
}

# unowned_claims_prune <worker dir> <pending ids>: drop the claims of requests
# no longer pending (newline separated ids), and the one-per-worker claim
# earlier keepers left, so a worker's directory holds a claim only while its
# request waits.
unowned_claims_prune() {
  # A linked worker directory would aim the removals somewhere else.
  [ -d "$1" ] && [ ! -L "$1" ] || return 0
  rm -f -- "$1/unowned-announced"
  set +f
  for uc_f in "$1"/unowned-announced.*; do
    [ -f "$uc_f" ] && [ ! -L "$uc_f" ] || continue
    case "
$2
" in
      *"
${uc_f##*/unowned-announced.}
"*) ;;
      *) rm -f "$uc_f" ;;
    esac
  done
  set -f
}

# owner_reachable <program> <launcher list>: 0 while the program has a
# mission control that may answer: a launched mission-control row whose
# session is alive, or whose liveness cannot be told (mc-stall.sh liveness),
# since silence is never death. 1 when no such row is left. A row the
# launcher listed but mc-stall no longer finds launched counts as gone.
# Each program is read once per pass (OR_SEEN).
OR_SEEN=''
owner_reachable() {
  case "
$OR_SEEN
" in
    *"
$1 live
"*) return 0 ;;
    *"
$1 gone
"*) return 1 ;;
  esac
  or_state=gone
  or_names=$(printf '%s\n' "$2" | P=$1 awk -F '\t' 'NF && $2 == ENVIRON["P"] && $3 == "mission-control" { print $1 }')
  for or_n in $or_names; do
    mc_valid_handle "$or_n" || continue
    or_out=$(/bin/bash "$script_dir/mc-stall.sh" liveness --program "$1" "$or_n" 2>/dev/null)
    case $? in
      0) ;;
      3) continue ;;
      *)
        or_state=live
        break
        ;;
    esac
    case $or_out in
      *"	dead	"*) ;;
      *)
        or_state=live
        break
        ;;
    esac
  done
  OR_SEEN="$OR_SEEN
$1 $or_state"
  [ "$or_state" = live ]
}

# orphan_sweep: every stream-json process of this user's that nothing can
# reach any more, and every holder init adopted (scripts/mc-stall.sh
# orphans), is raised once, as a
# stream-json-worker-orphaned event under keeper_target's program, and never
# signalled: whether one is abandoned is the operator's call. A process is
# raised only once it has been listed for ORPHAN_SETTLE seconds across
# passes, since a supervisor a suite is tearing down, or one a stop is
# ending, reads as orphaned for an instant, and every program's keeper shares
# these machine-wide stores, so two passes can be seconds apart.
ORPHAN_SETTLE=60
orphan_sweep() {
  os_home=$(mc_fleet_home) || return 1
  os_store="$os_home/mission-control"
  os_seen="$os_store/keeper-orphans"
  os_prev="$os_store/keeper-orphans-listed"
  os_lock="$os_store/.lock.keeper-orphans"
  os_now=${now:-$(mc_now)}
  mkdir -p -- "$os_store" || return 1
  pw_lock_acquire "$os_lock" || return 1
  os_rc=0
  if os_out=$(/bin/bash "$script_dir/mc-stall.sh" orphans); then
    case $os_out in
      *orphan*) orphan_raise "$os_out" || os_rc=1 ;;
      *) if [ -s "$os_prev" ] || [ -s "$os_seen" ]; then orphan_raise "" || os_rc=1; fi ;;
    esac
  else
    os_rc=1
  fi
  pw_lock_release "$os_lock" || os_rc=1
  return "$os_rc"
}

# orphan_raise <orphans rows>: orphan_sweep's pass, under its lock, on the
# stores and clock orphan_sweep set (os_store, os_seen, os_prev, os_now). A
# raise it cannot route keeps every row listed, so no settle time is lost.
orphan_raise() {
  or_nl='
'
  or_live=""
  or_listed=""
  or_target=""
  or_rc=0
  while IFS='	' read -r or_tag or_pid or_start or_role or_worker or_why; do
    [ "$or_tag" = orphan ] || continue
    or_key="$or_pid	$or_start"
    or_live="$or_live$or_key$or_nl"
    or_first=''
    [ ! -f "$os_prev" ] || or_first=$(K=$or_key awk -F '\t' 'BEGIN { k = ENVIRON["K"] } ($1 "\t" $2) == k { print $3; exit }' "$os_prev")
    if ! mc_valid_uint "$or_first" || [ "$or_first" -gt "$os_now" ]; then
      or_first=$os_now
    fi
    or_listed="$or_listed$or_key	$or_first$or_nl"
    [ $((os_now - or_first)) -ge "$ORPHAN_SETTLE" ] || continue
    ! has_key "$os_seen" "$or_key" || continue
    [ "$or_target" != - ] || continue
    if [ -z "$or_target" ]; then
      if ! keeper_target || ! mkdir -p -- "$os_store/$KT_TARGET"; then
        or_rc=1
        or_target=-
        continue
      fi
      or_target=$KT_TARGET
    fi
    or_subject=$or_worker
    mc_valid_handle "$or_subject" || or_subject=$(mc_subject orphan "$or_pid")
    # The start is the one the listing read: a procfs tick count, else ps's
    # lstart with its spaces turned to dashes.
    case $or_start in
      t*) or_check="once field 22 of /proc/$or_pid/stat still reads ${or_start#t} and /proc/$or_pid/cmdline shows it abandoned, kill $or_pid ends it" ;;
      *) or_check="once ps -o pid,lstart,args -p $or_pid shows it started $(printf '%s' "$or_start" | sed 's/-/ /g') and abandoned, kill $or_pid ends it" ;;
    esac
    or_what="stream-json $or_role pid $or_pid ($or_worker)"
    case $or_role in
      claude) or_check="it may be a session someone started by hand; $or_check" ;;
      holder) or_what="held-open process pid $or_pid" ;;
    esac
    mc_announce "$or_target" "$os_seen" "$or_key" stream-json-worker-orphaned "$or_subject" \
      "orphaned $or_what, which nothing reaps or stops; $or_check$KT_NOTE. $or_why" \
      || or_rc=1
  done <<EOF
$1
EOF
  printf '%s' "$or_listed" | mc_write "$os_prev" || or_rc=1
  mc_announce_prune "$os_seen" "$or_live" || or_rc=1
  return "$or_rc"
}

# pending_prompts: the stream-json pending-age sweep over every worker on
# this machine, whatever planwright version or verb launched it, since one
# the launcher never registered has no other watcher once its own supervisor
# is older than the tick. The scan itself queues each overdue request high,
# pushes it once and settles a dead worker's; each request still overdue is
# then one event, announced once, and a dead worker the scan settled is one
# stream-json-worker-dead event, since its request row has just left the
# queue. An overdue prompt of a worker the launcher records for another
# program is that program's to announce, owner_of deciding whose; each
# request of one nothing owns, or of one whose program has no live mission
# control, is raised once as unowned, never to every program. The event comes
# at PROMPT_REWAKE seconds, well inside the pending age: a prompt whose first
# raise or wake was lost has only this left, and it costs mission control a
# turn, not the operator a push. It is a second raise, so a request inside the
# pending age that no pass has announced yet is left to pending_arrivals,
# which runs next, and so are unowned requests that young. One asked again
# under its own id is a new request here too, by the age and key PENDING_ROWS
# gives it.
PROMPT_REWAKE=180

# prune_waiting <seen file> <live keys> <unreadable workers>: mc_announce_prune,
# keeping also the file's request keys of the workers whose journal could not
# be read, or their requests would be raised again once it reads; every other
# key it still judges, since one that settled must be forgotten for its
# worker's next request to be heard. The workers are listed both before the
# journals are read and at the prune: one whose journal opened in between is
# in neither the live keys nor the later list. Without either list, or the
# keys to keep, nothing is pruned.
prune_waiting() {
  [ -f "$1" ] || return 0
  pw_keep=$(U=$3 awk -F '\t' '
    BEGIN { n = split(ENVIRON["U"], u, "\n"); for (i = 1; i <= n; i++) if (u[i] != "") unread[u[i]] = 1 }
    $1 in unread' "$1") || return 1
  mc_announce_prune "$1" "$2
$pw_keep"
}

pending_prompts() {
  NL='
'
  pp_seen="$runtime/keeper-prompts"
  pp_out=$(/bin/sh "$script_dir/fleet-streamjson.sh" alarm-scan --once --waiting "$PROMPT_REWAKE" ${now:+--now "$now"} 2>/dev/null) || return 1
  pp_home=$(mc_fleet_home) || return 1
  pp_now=${now:-$(mc_now)}
  pp_thr=${PLANWRIGHT_STREAMJSON_PENDING_AGE:-900}
  # What is remembered as announced is judged by the journals, whoever owns
  # the worker: a pass that could not read an owner, or whose scan passed a
  # busy worker over, must not forget a request and raise it again.
  pp_known=1
  pp_unread=$(mc_unread_workers "$pp_home") || pp_known=''
  pp_rows=$(mc_pending_rows "$pp_home")
  [ $? -ne 2 ] || pp_known=''
  pp_live=$(printf '%s\n' "$pp_rows" | awk -F '\t' 'NF { print $1 "\t" $2 ($4 == "" ? "" : "\t" $4) }')
  pp_listed=1
  if pp_list=$(launcher list 2>/dev/null); then
    keeper_list=$pp_list
  else
    pp_list=""
    pp_listed=''
  fi
  pp_rc=0
  while read -r pp_tag pp_w pp_id pp_age; do
    case $pp_tag in
      alarm | waiting | dead) ;;
      *) continue ;;
    esac
    mc_valid_handle "$pp_w" || continue
    # A settle prints its line once, to whichever scan made it, so a death is
    # announced here whatever program the worker belongs to.
    if [ "$pp_tag" = dead ]; then
      mc_announce "$program" "$pp_seen" "dead	$pp_w" stream-json-worker-dead "$pp_w" \
        "stream-json worker $pp_w has ended with $pp_id request(s) it left pending, now closed since nothing can answer them; mission-control-launch.sh retire $pp_w closes what is left" \
        || pp_rc=1
      continue
    fi
    owner_of "$pp_w" "$pp_list" "$pp_listed" "$pp_home" || pp_rc=1
    if [ -z "$OW_PROGRAM" ]; then
      [ "$pp_tag" = waiting ] || announce_unowned "$pp_w" "$pp_home" "$pp_id" || pp_rc=1
      continue
    fi
    if [ "$pp_tag" = alarm ] && [ -n "$pp_listed" ] && ! owner_reachable "$OW_PROGRAM" "$pp_list"; then
      announce_unowned "$pp_w" "$pp_home" "$pp_id" "$OW_PROGRAM" || pp_rc=1
    fi
    [ "$OW_PROGRAM" = "$program" ] || continue
    # From the worker's own journal: the bulk read may have failed, and a
    # request that no longer waits there was settled since the scan.
    pp_row=$(awk -F '\t' "$PENDING_ROWS" "$pp_home/streamjson/$pp_w/journal" 2>/dev/null | I=$pp_id awk -F '\t' '$1 == ENVIRON["I"] { print "row\t" $3; exit }')
    [ -n "$pp_row" ] || continue
    pp_again=${pp_row#*	}
    pp_key="$pp_w	$pp_id${pp_again:+	$pp_again}"
    if mc_valid_uint "$pp_again"; then pp_age=$((pp_now - pp_again)); fi
    if [ "$pp_age" -le "$pp_thr" ] \
      && { [ "$pp_age" -le "$PROMPT_REWAKE" ] || ! has_key "$runtime/keeper-arrivals" "$pp_key"; }; then
      continue
    fi
    mc_announce "$program" "$pp_seen" "$pp_key" pending-prompt-overdue "$pp_w" \
      "stream-json worker $pp_w$OW_LABEL has waited ${pp_age}s on request $(printf '%s' "$pp_id" | cut -c1-8); fleet-streamjson.sh pending $pp_w shows it, fleet-streamjson.sh answer $pp_w $pp_id --allow or --deny settles it" \
      || pp_rc=1
  done <<EOF
$pp_out
EOF
  pp_late=$(mc_unread_workers "$pp_home") || pp_known=''
  [ -z "$pp_known" ] || prune_waiting "$pp_seen" "$pp_live" "$pp_unread$NL$pp_late" || pp_rc=1
  return "$pp_rc"
}

# bound_secs <knob>: the knob's cadence in seconds.
bound_secs() {
  bs_raw=$(mc_knob "$1" mc_parse_cadence) || return 1
  mc_seconds "$bs_raw"
}

# idle_since_tmux <session> <launched> <cutoff>: the epoch the session's
# pane has sat idle at its prompt since, by the stall scan's sample
# (scripts/mc-stall.sh writes <launch> <hash> <since> <state>), when that is
# at or before <cutoff>; else nothing. A sample of an earlier launch under
# the same name says nothing of this one.
idle_since_tmux() {
  it_f="$runtime/stall/$1"
  [ -f "$it_f" ] && [ ! -L "$it_f" ] || return 0
  it_launch="" it_at="" it_state=""
  IFS='	' read -r it_launch _ it_at it_state _ <"$it_f" || :
  [ "${it_launch%%:*}" = "$2" ] && [ "$it_state" = idle ] && mc_valid_uint "$it_at" && [ "$it_at" -le "$3" ] || return 0
  printf '%s\n' "$it_at"
}

# idle_since_streamjson <session> <launched> <cutoff>: the epoch the
# session's last turn completed at, from the rung's result record
# (scripts/fleet-streamjson.sh writes result <subtype> <epoch> <is_error>),
# when that is at or before <cutoff>; else nothing: when the session is not
# idle, the record predates this launch, or the turn ended on a question
# (its final text's last line ends in `?`, the tmux pane's rule), which
# parks it on the operator. The event log's last line must be that result:
# a steer queued during a turn leaves the earlier turn's record reading
# completed until the session reads the steer, which retires the record; the
# steer's events follow the result.
# Without jq the question cannot be told, so it is never idle. The record is
# read first, so a recent turn costs no status call or log read.
idle_since_streamjson() {
  if [ -z "${sj_root:-}" ]; then
    sj_root=$(mc_fleet_home) || return 0
    sj_root="$sj_root/streamjson"
  fi
  is_dir="$sj_root/$1"
  [ -f "$is_dir/result" ] && [ ! -L "$is_dir/result" ] || return 0
  is_kind="" is_at=""
  IFS='	' read -r is_kind _ is_at _ <"$is_dir/result" || :
  [ "$is_kind" = result ] && mc_valid_uint "$is_at" && [ "$is_at" -ge "$2" ] && [ "$is_at" -le "$3" ] || return 0
  is_st=$(/bin/sh "$script_dir/fleet-streamjson.sh" status "$1" 2>/dev/null) || return 0
  case $is_st in "status $1 completed"*) ;; *) return 0 ;; esac
  command -v jq >/dev/null 2>&1 || return 0
  is_ev=$(tail -n 1 "$is_dir/events.jsonl" 2>/dev/null)
  case $is_ev in *'"type":"result"'*) ;; *) return 0 ;; esac
  is_text=$(printf '%s\n' "$is_ev" | jq -r '.result // empty' 2>/dev/null) || return 0
  is_last=$(printf '%s\n' "$is_text" | awk '{ sub(/[[:space:]]+$/, "") } $0 != "" { l = $0 } END { print l }')
  case $is_last in *'?') return 0 ;; esac
  printf '%s\n' "$is_at"
}

# parked_on <session>: the wait (operator, ci or ready-flip) the session's
# registry row records, else nothing; `unknown` when the fleet home cannot be
# resolved, which callers read as parked. A session with a live wait is parked
# on someone, so no bound retires it, whatever its last turn looked like.
parked_on() {
  pn_home=$(mc_fleet_home) || {
    printf 'unknown'
    return 0
  }
  pn_row="$pn_home/mission-control/sessions/$1"
  [ -f "$pn_row" ] && [ ! -L "$pn_row" ] || return 0
  mc_kv "$pn_row" waiting 2>/dev/null || :
}

# last_result <session>: the subtype of the session's last recorded result
# (the second field of the rung's result record), sanitised for a line.
last_result() {
  lr_sub=$(awk -F '\t' 'NR == 1 { print $2 }' "$sj_root/$1/result" 2>/dev/null | mc_clean)
  printf '%s' "${lr_sub:-unknown}"
}

# bounds: one retire or handover line per session a bound ends.
# Repository-changing kinds only: a tower, an orchestrator and mission
# control itself hand over through scripts/mc-handover.sh. A kickoff relay
# (scope kickoff-<spec>) waits on the operator by design and is never bound.
# A watch pass reuses the list pending_prompts read moments before.
bounds() {
  if [ -n "${keeper_list+x}" ]; then
    bd_list=$keeper_list
  else
    bd_list=$(launcher list) || {
      printf '%s\n' "$prog: the launcher's sessions cannot be listed" >&2
      return 1
    }
  fi
  # mc_park_candidates (scripts/mc-lib.sh) holds to these same kinds; change both.
  bd_rows=$(printf '%s\n' "$bd_list" | P=$program awk -F '\t' '
    $2 == ENVIRON["P"] && ($3 == "worker" || $3 == "reviewer" || $3 == "ad-hoc") && index($4, "kickoff-") != 1 { print $1 "\t" $5 "\t" $6 }') || return 1
  [ -n "$bd_rows" ] || return 0
  bd_life=$(bound_secs mission_control_worker_lifetime) || return 1
  bd_idle=$(bound_secs mission_control_worker_idle) || return 1
  bd_now=${now:-$(mc_now)}
  bd_cut=$((bd_now - bd_idle))
  bd_grace=$(bound_secs mission_control_worker_completed_grace) || return 1
  bd_gcut=$((bd_now - bd_grace))
  [ -n "${sj_root:-}" ] || sj_root="$(mc_fleet_home)/streamjson" || return 1
  while IFS='	' read -r bd_s bd_b bd_l; do
    mc_valid_handle "$bd_s" || continue
    mc_valid_uint "$bd_l" || continue
    case $bd_b in
      tmux) bd_since=$(idle_since_tmux "$bd_s" "$bd_l" "$bd_cut") ;;
      stream-json) bd_since=$(idle_since_streamjson "$bd_s" "$bd_l" "$bd_gcut") ;;
      *) bd_since="" ;;
    esac
    [ -z "$bd_since" ] || [ -z "$(parked_on "$bd_s")" ] || bd_since=""
    if [ -n "$bd_since" ] && [ "$bd_b" = stream-json ]; then
      printf 'retire\t%s\t%s\tcompleted result=%s %ss ago, grace %ss\n' "$bd_s" "$bd_l" "$(last_result "$bd_s")" $((bd_now - bd_since)) "$bd_grace"
    elif [ -n "$bd_since" ]; then
      printf 'retire\t%s\t%s\tidle %ss, bound %ss\n' "$bd_s" "$bd_l" $((bd_now - bd_since)) "$bd_idle"
    elif [ $((bd_now - bd_l)) -ge "$bd_life" ]; then
      printf 'handover\t%s\t%s\tlived %ss, bound %ss\n' "$bd_s" "$bd_l" $((bd_now - bd_l)) "$bd_life"
    fi
  done <<EOF
$bd_rows
EOF
}

handover_installed() { [ -r "$script_dir/session-handover.sh" ]; }

# request_handover <session> <why>: the seam to the session's own handover,
# scripts/session-handover.sh, which marks it due so the session hands over
# at its next safe point; nothing to do where it is not installed.
request_handover() {
  handover_installed || return 0
  /bin/bash "$script_dir/session-handover.sh" request --session "$1" --reason "$2" >/dev/null
}

# still_due <session> <launched> <backend> <idle-cutoff> <grace-cutoff>: the bounds' verdict
# holds now: the registry row is still the launch decided on, and the
# session is still idle since before the cutoff. A tmux pane is sampled
# again first, so input since the pass's stall scan counts.
still_due() {
  sd_row="$(mc_fleet_home)/mission-control/sessions/$1"
  [ -f "$sd_row" ] && [ ! -L "$sd_row" ] || return 1
  [ "$(mc_kv "$sd_row" launched)" = "$2" ] || return 1
  [ -z "$(parked_on "$1")" ] || return 1
  case $3 in
    tmux)
      /bin/bash "$script_dir/mc-stall.sh" classify --program "$program" ${now:+--now "$now"} "$1" >/dev/null 2>&1 || return 1
      [ -n "$(idle_since_tmux "$1" "$2" "$4")" ]
      ;;
    stream-json) [ -n "$(idle_since_streamjson "$1" "$2" "$5")" ] ;;
    *) return 1 ;;
  esac
}

# retired_event <session> <why>: emit the worker-retired-idle event.
retired_event() {
  mc_event emit --program "$program" ${now:+--now "$now"} -- worker-retired-idle "$1" \
    "$1 retired: $2; new work for it launches a fresh session with a handover brief" >/dev/null || return 1
  printf 'announced\tworker-retired-idle\t%s\n' "$1"
}

# has_key <file> <key>: the file holds the key as a whole line.
has_key() {
  [ -f "$1" ] && K=$2 awk 'BEGIN { k = ENVIRON["K"] } $0 == k { f = 1; exit } END { exit !f }' "$1"
}

# act_bounds <scan-ok>: retire each idle session and request each handover
# once per launch, under one lock so two passes never act on one verdict
# twice. A pass whose stall scan failed retires no tmux session: its samples
# may be stale. A retire event the store refuses is owed and raised again on
# a later pass, since the session is gone from the list by then.
act_bounds() {
  ab_rc=0
  pw_lock_acquire "$runtime/keeper-bounds.lock" || {
    printf '%s\n' "$prog: cannot take the bounds lock" >&2
    return 1
  }
  ab_owed="$runtime/keeper-retired-owed"
  if [ -s "$ab_owed" ]; then
    if ab_due=$(cat "$ab_owed"); then
      ab_still=""
      while IFS='	' read -r ab_s ab_why; do
        [ -n "$ab_s" ] || continue
        retired_event "$ab_s" "$ab_why" && continue
        ab_still="$ab_still$ab_s	$ab_why
"
        ab_rc=1
      done <<EOF
$ab_due
EOF
      printf '%s' "$ab_still" | mc_write "$ab_owed" || {
        printf '%s\n' "$prog: cannot rewrite $ab_owed" >&2
        ab_rc=1
      }
    else
      ab_rc=1
    fi
  fi
  ab_seen="$runtime/keeper-bounds"
  ab_req="$runtime/keeper-handover-requested"
  ab_held="$runtime/keeper-retire-held"
  ab_out=$(bounds) || {
    pw_lock_release "$runtime/keeper-bounds.lock" >/dev/null 2>&1
    return 1
  }
  ab_cut=0 ab_gcut=0
  if [ -n "$ab_out" ]; then
    if ab_idle=$(bound_secs mission_control_worker_idle) && ab_grace=$(bound_secs mission_control_worker_completed_grace); then
      ab_cut=$((${now:-$(mc_now)} - ab_idle))
      ab_gcut=$((${now:-$(mc_now)} - ab_grace))
    else
      ab_rc=1
    fi
    [ -n "${sj_root:-}" ] || sj_root="$(mc_fleet_home)/streamjson" || ab_rc=1
  fi
  ab_live=""
  while IFS='	' read -r ab_tag ab_s ab_l ab_why; do
    [ -n "$ab_tag" ] || continue
    # Every row keeps its handover key, so a retire not carried out never
    # lets the same launch's handover go out again.
    ab_key="$ab_s	$ab_l"
    ab_live="$ab_live$ab_key
"
    case $ab_tag in
      retire)
        ab_b=$(mc_kv "$(mc_fleet_home)/mission-control/sessions/$ab_s" backend 2>/dev/null) || ab_b=""
        if [ "$ab_b" = tmux ] && [ "$1" != 1 ]; then
          printf '%s\n' "$prog: $ab_s is idle past its bound, left for a pass whose stall scan succeeds" >&2
          ab_rc=1
          continue
        fi
        still_due "$ab_s" "$ab_l" "$ab_b" "$ab_cut" "$ab_gcut" || continue
        ab_r=$(launcher retire "$ab_s" 2>&1)
        ab_retire=$?
        ab_open=$(held_open "$ab_r")
        if [ -n "$ab_open" ]; then
          # The window is judged again on every pass and said to stay open once
          # per launch. No failure: planwright closes it once it can.
          has_key "$ab_held" "$ab_key" && continue
          left_open_said "$ab_r"
          mc_announce "$program" "$ab_held" "$ab_key" worker-retire-held "$ab_s" "$ab_open ($ab_s: $ab_why)" || ab_rc=1
          continue
        fi
        left_open_said "$ab_r"
        case $ab_retire in
          4)
            # Parked since the check: the launcher refuses, and the session is
            # left alone. Not a failure.
            continue
            ;;
          0)
            retired_event "$ab_s" "$ab_why" && continue
            printf '%s\t%s\n' "$ab_s" "$ab_why" >>"$ab_owed" \
              || printf '%s\n' "$prog: the worker-retired-idle event for $ab_s was refused and cannot be owed" >&2
            ab_rc=1
            ;;
          3)
            # Gone meanwhile (retired by the landing sweep or by hand) is
            # not a failure; still listed is.
            if ! printf '%s\n' "$ab_r" | grep -q 'in flight' \
              && ab_now_list=$(launcher list 2>/dev/null) \
              && ! printf '%s\n' "$ab_now_list" | S=$ab_s awk -F '\t' '$1 == ENVIRON["S"] { f = 1 } END { exit !f }'; then
              continue
            fi
            printf '%s\n' "$prog: the idle session $ab_s was not retired: $(printf '%s\n' "$ab_r" | head -n 1 | mc_clean)" >&2
            ab_rc=1
            ;;
          *)
            printf '%s\n' "$prog: the idle session $ab_s was not fully retired: $(retire_said "$ab_r" | mc_clean)" >&2
            ab_rc=1
            ;;
        esac
        ;;
      handover)
        if has_key "$ab_seen" "$ab_key"; then
          continue
        fi
        # A request is sent once per launch; a refused event is retried on
        # a later pass without sending the request again.
        if ! has_key "$ab_req" "$ab_key"; then
          if ! request_handover "$ab_s" "$ab_why"; then
            printf '%s\n' "$prog: the handover of $ab_s could not be requested" >&2
            ab_rc=1
            continue
          fi
          if handover_installed; then
            printf '%s\n' "$ab_key" >>"$ab_req" || ab_rc=1
          fi
        fi
        if handover_installed; then
          ab_how="it hands over at its next safe point"
        else
          ab_how="retire it and launch its successor on the same worktree with a handover brief"
        fi
        mc_announce "$program" "$ab_seen" "$ab_key" worker-handover-due "$ab_s" "$ab_s is past its lifetime ($ab_why); $ab_how" \
          || ab_rc=1
        ;;
    esac
  done <<EOF
$ab_out
EOF
  mc_announce_prune "$ab_seen" "$ab_live" || ab_rc=1
  mc_announce_prune "$ab_req" "$ab_live" || ab_rc=1
  # A held launch keeps its key while it is listed, idle or not: input into its
  # window would otherwise have the same window said again.
  if [ -s "$ab_held" ]; then
    if ab_listed=$(launcher list 2>/dev/null); then
      mc_announce_prune "$ab_held" "$(printf '%s\n' "$ab_listed" | awk -F '\t' 'NF { print $1 "\t" $6 }')" || ab_rc=1
    else
      printf '%s\n' "$prog: the launcher's sessions cannot be listed" >&2
      ab_rc=1
    fi
  fi
  pw_lock_release "$runtime/keeper-bounds.lock" >/dev/null 2>&1
  return "$ab_rc"
}

# pending_arrivals: a stream-json request inside the pending bound is announced
# as pending-prompt at the first pass that sees it, so the operator hears of it
# within one watch pass rather than at the overdue bound. The requests new to a
# pass are one event, a burst arriving together included: its subject is the
# first worker and its text names every request still waiting, worker and
# request id, new or not. A request is marked announced only
# once its event is stored, so a refused announce is retried on the next pass.
# Runs after pending_prompts, so a dead worker's requests are already settled
# and not announced here.
#
# The watch and an arrival both run it, so it holds the program's arrivals
# lock from its read of the journals to its prune of the seen set: without it
# both would find one request unannounced, or one would prune the key the
# other had just recorded and the next pass would raise the request again.
pending_arrivals() {
  pw_lock_acquire "$runtime/keeper-arrivals.lock" || {
    printf '%s\n' "$prog: cannot take the arrivals lock" >&2
    return 1
  }
  pending_arrivals_pass
  pa_rc=$?
  pw_lock_release "$runtime/keeper-arrivals.lock" >/dev/null 2>&1 || pa_rc=1
  return "$pa_rc"
}

# arrivals_wait: take the program's arrivals lock, asking less and less often,
# down to once a second: a holder can keep it for minutes, and each look starts
# processes on a host already short of them. Fails once ARRIVALS_WAIT_SECONDS
# are spent, which with the relay's own wait (scripts/mc-wake.sh,
# WAKE_LOCK_SECONDS) fits the bound an arrival runs under
# (scripts/fleet-streamjson.sh, ARRIVAL_BOUND).
ARRIVALS_WAIT_SECONDS=150
arrivals_wait() {
  aw_until=$((SECONDS + ARRIVALS_WAIT_SECONDS))
  aw_nap=0.1
  while :; do
    pw_lock_try "$runtime/keeper-arrivals.lock"
    case $? in
      0) return 0 ;;
      1) [ "$SECONDS" -lt "$aw_until" ] || return 1 ;;
      *) return 1 ;;
    esac
    sleep "$aw_nap" 2>/dev/null || sleep 1
    case $aw_nap in
      0.1) aw_nap=0.2 ;;
      0.2) aw_nap=0.5 ;;
      *) aw_nap=1 ;;
    esac
  done
}

# PENDING_ROWS: the awk program printing a journal's pending requests, one
# `<id><TAB><received>` line each. One asked again under its own id after it
# was settled (its answer was lost with a killed worker) is a new prompt: the
# epoch it was asked again at stands as its received time and is a third
# field, which keeps the first ask's announced key from passing for its own.
# shellcheck disable=SC2016 # awk's own fields
PENDING_ROWS='$4 == "pending" { print $1 "\t" ($5 == "" ? $3 : $5 "\t" $5) }'

# pending_arrivals_pass [<worker>]: the pass, under the arrivals lock. Given a
# worker (an arrival), only that worker's journal is read: its requests alone
# are raised and named, since only the watch has settled the dead workers
# whose requests a wider read would name as waiting; nothing is raised as
# unowned or unregistered; and no set is pruned, since a prune from one
# journal would drop every other worker's key. All of that stays the watch's.
pending_arrivals_pass() {
  pa_only=${1:-}
  pa_now=${now:-$(date +%s)}
  pa_thr=${PLANWRIGHT_STREAMJSON_PENDING_AGE:-900}
  mc_valid_uint "$pa_now" && mc_valid_uint "$pa_thr" || return 1
  pa_root=$(/bin/sh "$script_dir/fleet-state.sh" root) || return 1
  pa_seen="$runtime/keeper-arrivals"
  NL='
'
  pa_listed=1
  pa_list=$(launcher list 2>/dev/null) || {
    pa_list=""
    pa_listed=''
  }
  pa_fresh=""
  pa_labels=""
  pa_all=""
  pa_rc=0
  pa_live=""
  pa_pend=""
  if [ -n "$pa_only" ]; then
    set -- "$pa_only"
  else
    # Every worker with a request waiting, or with a claim one may have left.
    # The lock is held here, and an arrival waits on it with a prompt in
    # hand, so finished workers must cost nothing.
    pa_known=1
    pa_unread=$(mc_unread_workers "$pa_root") || pa_known=''
    pa_waits=$(mc_pending_rows "$pa_root")
    pa_read=$?
    # The globs need pathname expansion, which this script turns off (set -f).
    set +f
    if [ "$pa_read" -eq 2 ]; then
      set -- "$pa_root"/streamjson/*/journal
    else
      set -- "$pa_root"/streamjson/*/unowned-announced*
    fi
    set -f
    # shellcheck disable=SC2046 # one worker name per word
    set -- $({
      printf '%s\n' "$pa_waits" | awk -F '\t' 'NF { print $1 }'
      printf '%s\n' "$@" | awk -F/ 'NF > 1 { print $(NF - 1) }'
    } | awk '$0 ~ /^[A-Za-z0-9._=@:-]+$/ && !seen[$0]++')
  fi
  for pa_w in "$@"; do
    pa_j="$pa_root/streamjson/$pa_w/journal"
    [ -f "$pa_j" ] && [ -r "$pa_j" ] || continue
    mc_valid_handle "$pa_w" || continue
    pa_rows=$(awk -F '\t' "$PENDING_ROWS" "$pa_j") || continue
    [ -n "$pa_only" ] || unowned_claims_prune "${pa_j%/journal}" "$(printf '%s\n' "$pa_rows" | awk -F '\t' 'NF { print $1 }')"
    [ -n "$pa_rows" ] || continue
    owner_of "$pa_w" "$pa_list" "$pa_listed" "$pa_root" "$pa_only" || pa_rc=1
    [ "$OW_PROGRAM" != "$program" ] || [ -z "$OW_LABEL" ] || pa_labels="$pa_labels$pa_w	$OW_LABEL$NL"
    while IFS='	' read -r pa_id pa_recv pa_again; do
      [ -n "$pa_id" ] || continue
      pa_pend="$pa_pend$pa_w	$pa_id$NL"
      pa_key="$pa_w	$pa_id${pa_again:+	$pa_again}"
      pa_live="$pa_live$pa_key$NL"
      mc_valid_uint "$pa_recv" || continue
      # An unowned worker's overdue request is pending_prompts' to raise,
      # since only its scan knows whether the worker is still alive.
      if [ -z "$OW_PROGRAM" ]; then
        [ -n "$pa_only" ] || [ $((pa_now - pa_recv)) -gt "$pa_thr" ] || announce_unowned "$pa_w" "$pa_root" "$pa_id" || pa_rc=1
        continue
      fi
      # Overdue ones are pending_prompts' to raise, as above.
      if [ -z "$pa_only" ] && [ -n "$pa_listed" ] && [ $((pa_now - pa_recv)) -le "$pa_thr" ] && ! owner_reachable "$OW_PROGRAM" "$pa_list"; then
        announce_unowned "$pa_w" "$pa_root" "$pa_id" "$OW_PROGRAM" || pa_rc=1
      fi
      [ "$OW_PROGRAM" = "$program" ] || continue
      pa_all="$pa_all$pa_key$NL"
      [ $((pa_now - pa_recv)) -le "$pa_thr" ] || continue
      grep -Fxq -- "$pa_key" "$pa_seen" 2>/dev/null && continue
      pa_fresh="$pa_fresh$pa_key$NL"
    done <<EOF
$pa_rows
EOF
  done
  # Fresh requests lead, then every other request still waiting, cut into
  # events whose names fit the event text. Each chunk holding a fresh request
  # is one event naming all of its requests, so a repeat ask is never left to
  # an event mission control has already read.
  pa_chunks=$(
    FRESH=$pa_fresh L=$pa_labels awk -F '\t' '
    BEGIN {
      n = split(ENVIRON["FRESH"], f, "\n"); for (i = 1; i <= n; i++) if (f[i] != "") fresh[f[i]] = 1
      n = split(ENVIRON["L"], l, "\n"); for (i = 1; i <= n; i++) if (split(l[i], lv, "\t") == 2) lab[lv[1]] = lv[2]
    }
    NF { all[++m] = $0 }
    END {
      for (pass = 0; pass < 2; pass++)
        for (i = 1; i <= m; i++) {
          if (((all[i] in fresh) ? 0 : 1) != pass) continue
          split(all[i], kv, "\t")
          w = length(kv[1]) + length(lab[kv[1]]) + length(kv[2]) + 2
          len += w
          if (len > 370 && started) { c++; len = w }
          started = 1
          print c + 0 "\t" (pass ? "-" : "F") "\t" kv[1] "\t" kv[2] "\t" lab[kv[1]] "\t" kv[3]
        }
    }' <<EOF
$pa_all
EOF
  )
  pa_cs=$(printf '%s\n' "$pa_chunks" | awk -F '\t' 'NF && $2 == "F" && !s[$1]++ { print $1 }')
  for pa_c in $pa_cs; do
    pa_rowsc=$(printf '%s\n' "$pa_chunks" | C=$pa_c awk -F '\t' '$1 == ENVIRON["C"]')
    pa_n=$(printf '%s\n' "$pa_rowsc" | awk 'NF { n++ } END { print n + 0 }')
    pa_names=$(printf '%s\n' "$pa_rowsc" | awk -F '\t' 'NF { printf "%s%s%s %s", sep, $3, $5, $4; sep = "; " }')
    pa_fresh_c=$(printf '%s\n' "$pa_rowsc" | awk -F '\t' '$2 == "F" { print $3 "\t" $4 ($6 == "" ? "" : "\t" $6) }')
    pa_first=$(printf '%s\n' "$pa_fresh_c" | awk 'NF { print; exit }')
    pa_fw=${pa_first%%	*}
    pa_plural=s
    [ "$pa_n" -ne 1 ] || pa_plural=""
    pa_text="$pa_n request$pa_plural waiting on a decision: $pa_names; fleet-streamjson.sh answer <worker> <id> --allow or --deny settles one"
    # The rest of the chunk is marked announced only once the event is stored,
    # so a refused announce is retried on the next pass.
    if mc_announce "$program" "$pa_seen" "$pa_first" pending-prompt "$pa_fw" "$pa_text"; then
      pa_rest=$(printf '%s\n' "$pa_fresh_c" | awk -v first="$pa_first" 'NF && $0 != first')
      [ -z "$pa_rest" ] || printf '%s\n' "$pa_rest" >>"$pa_seen" || pa_rc=1
    else
      pa_rc=1
    fi
  done
  [ -z "$pa_only" ] || return "$pa_rc"
  # Whoever owns it: a pass that could not read an owner, or a journal, must
  # not forget a request it had announced, or the next pass would raise it
  # again.
  pa_late=$(mc_unread_workers "$pa_root") || pa_known=''
  [ -n "$pa_known" ] && [ "$pa_read" -ne 2 ] || return "$pa_rc"
  pa_unread="$pa_unread$NL$pa_late"
  prune_waiting "$pa_seen" "$pa_live" "$pa_unread" || pa_rc=1
  # Any keeper may raise into this program's unowned set, so it keeps every
  # request still pending fleet-wide; a request's claim, not this set, is what
  # stops a second raise.
  prune_waiting "$runtime/keeper-unowned" "$pa_pend" "$pa_unread" || pa_rc=1
  return "$pa_rc"
}

# remote_prompts: the prompts of the workers this host launched on others,
# read beside this pass and never waited for (scripts/mc-remote.sh watch), so
# a host that hangs holds up nothing here. With no record nothing is started.
remote_prompts() {
  rp_rows=$(mc_remote_tracked "${runtime%/mission-control/*}" "$program") || return 1
  [ -n "$rp_rows" ] || return 0
  /bin/bash "$script_dir/mc-remote.sh" watch --program "$program" </dev/null >/dev/null 2>"$runtime/remote.log" &
}

PARK_QUOTE_LINES=3
PARK_QUOTE_MAX=280
# park_quote <worker dir>: the first lines of the worker's last result, joined
# with " / ", cut to fit the event, and stripped of the invisible characters
# that could hide, reorder or smuggle part of it: zero-width and joiner
# characters, direction marks, overrides and isolates, the soft hyphen,
# variation selectors, the byte-order mark and the tag block.
park_quote() {
  command -v jq >/dev/null 2>&1 || {
    printf '(reading it needs jq)'
    return 0
  }
  [ -f "$1/events.jsonl" ] && [ ! -L "$1/events.jsonl" ] || {
    printf '(it cannot be read)'
    return 0
  }
  pq_t=$(tail -n 1 "$1/events.jsonl" 2>/dev/null | jq -r '.result // empty' 2>/dev/null \
    | N=$PARK_QUOTE_LINES awk '{
        gsub(/\342\200[\213-\217\250-\256]|\342\201[\240-\257]|\357\273\277|\357\270[\200-\217]|\363\240[\200-\201\204-\207][\200-\277]|\330\234|\341\240\216|\302\255/, "")
        sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, "")
      }
      $0 != "" { printf "%s%s", s, $0; s = " / "; if (++c >= ENVIRON["N"] + 0) exit }' \
    | tr '\t\r' '  ' | mc_clean_text | cut -c1-"$PARK_QUOTE_MAX")
  printf '%s' "${pq_t:-(it has no text)}"
}

# operator_parks: each stream-json session of this program parked on the
# operator (mc_park_candidates, mc_operator_park) past
# mission_control_worker_completed_grace, the bound past which the keeper acts
# on a finished turn, is one worker-parked-on-operator event per park. The
# worker's own words come last, so the event's cap only ever shortens them. A
# park whose state cannot be read keeps its record, so it is not raised again
# once it reads. One still unanswered a window later is scripts/mc-escalate.sh's
# to raise to the hub.
operator_parks() {
  if [ -n "${keeper_list+x}" ]; then
    op_list=$keeper_list
  else
    op_list=$(launcher list) || return 1
  fi
  op_seen="$runtime/keeper-parks"
  op_ws=$(mc_park_candidates "$program" "$op_list")
  if [ -z "$op_ws" ]; then
    mc_announce_prune "$op_seen" ""
    return $?
  fi
  op_home=$(mc_fleet_home) || return 1
  op_now=${now:-$(mc_now)}
  op_grace=""
  op_live=""
  op_rc=0
  for op_w in $op_ws; do
    mc_valid_handle "$op_w" || continue
    op_park=$(mc_operator_park "$op_home" "$op_w")
    case $op_park in
      unknown)
        [ ! -f "$op_seen" ] || op_live="$op_live$(W=$op_w awk -F '\t' '$1 == ENVIRON["W"]' "$op_seen")
"
        continue
        ;;
      parked*) op_since=${op_park#parked	} ;;
      *) continue ;;
    esac
    op_key="$op_w	$op_since"
    # Raised already, whatever the alarm reads now: a longer one set since
    # must not drop the record and raise the same park again.
    if has_key "$op_seen" "$op_key"; then
      op_live="$op_live$op_key
"
      continue
    fi
    # Read at the first park, so a bad value fails nothing while none waits;
    # failing, it keeps every record, the prune below never reached.
    if [ -z "$op_grace" ]; then
      op_grace=$(bound_secs mission_control_worker_completed_grace) || return 1
    fi
    op_age=$((op_now - op_since))
    [ "$op_age" -ge "$op_grace" ] || continue
    op_live="$op_live$op_key
"
    mc_announce "$program" "$op_seen" "$op_key" worker-parked-on-operator "$op_w" \
      "worker $op_w has been parked on the operator ${op_age}s, past the ${op_grace}s alarm: relay what it waits on to the operator, then answer it with fleet-streamjson.sh steer $op_w --message-file <file>. Its last result, in its own words, begins: $(park_quote "$op_home/streamjson/$op_w")" \
      || op_rc=1
  done
  mc_announce_prune "$op_seen" "$op_live" || op_rc=1
  return "$op_rc"
}

case $verb in
  bounds)
    bounds || exit 1
    ;;
  track)
    mc_valid_handle "$session" || mc_usage_fail "--session takes a launched session's name"
    mc_valid_slug "$slug" || mc_usage_fail "--repo takes owner/name"
    mc_valid_uint "$pr" && [ "$pr" -gt 0 ] || mc_usage_fail "--pr takes a pull request number"
    case $worktree in
      - | /*) ;;
      *) mc_usage_fail "--worktree takes an absolute path" ;;
    esac
    trap pw_lock_release_all EXIT
    ledger_lock
    current=$(rows) || exit 1
    kept=$(printf '%s\n' "$current" | S=$session awk -F '\t' 'NF && ($1 != ENVIRON["S"] || $5 == "retired")')
    {
      printf '# format: 1\n'
      [ -z "$kept" ] || printf '%s\n' "$kept"
      printf '%s\t%s\t%s\t%s\t-\n' "$session" "$slug" "$pr" "$worktree"
    } | mc_write "$ledger" || mc_fail "cannot write $ledger"
    printf 'tracked\t%s\t%s#%s\n' "$session" "$slug" "$pr"
    ;;
  sweep | watch)
    rc=0
    events=0
    trap pw_lock_release_all EXIT
    if [ "$verb" = watch ]; then
      events=1
      scan_ok=1
      run_sweep remote-prompts remote_prompts || rc=1
      # The stall scan needs no forge, so a missing gh never stops it.
      /bin/bash "$script_dir/mc-stall.sh" scan --program "$program" ${now:+--now "$now"} >/dev/null || {
        rc=1
        scan_ok=0
      }
      /bin/bash "$script_dir/mc-panel.sh" prune >/dev/null || rc=1
      pending_age_setting || rc=1
      run_sweep pending-prompts pending_prompts || rc=1
      run_sweep pending-arrivals pending_arrivals || rc=1
      run_sweep operator-parks operator_parks || rc=1
      run_sweep orphans orphan_sweep || rc=1
      act_bounds "$scan_ok" || rc=1
    fi
    command -v gh >/dev/null 2>&1 || mc_fail "gh is not on PATH"
    # First: the ledger sweep can exit the run on a broken ledger.
    flight_parks
    sweep || rc=1
    exit "$rc"
    ;;
  arrival)
    # An arrival runs in its worker's checkout, seldom its program's, so it
    # and the relay it runs read config from the layers every checkout shares
    # (the core and the adopter overlay), never a repository's own nor a
    # machine-local file the environment names.
    PLANWRIGHT_REPO_ROOT=none
    PLANWRIGHT_LOCAL_CONFIG=''
    export PLANWRIGHT_REPO_ROOT PLANWRIGHT_LOCAL_CONFIG
    mc_gate_or_exit mc-keeper
    # Anything unreadable here is left to the watch's pass, and said on
    # stderr (the worker's supervisor.log): the watch reads it from another
    # environment, so it may never meet the failure.
    ar_leave() {
      printf '%s\n' "$prog: arrival: $1; the request of $worker is left to the keeper's watch" >&2
      exit 0
    }
    ar_home=$(/bin/sh "$script_dir/fleet-state.sh" root 2>/dev/null) || ar_leave "the fleet state home cannot be resolved"
    ar_journal="$ar_home/streamjson/$worker/journal"
    [ -f "$ar_journal" ] && [ ! -L "$ar_journal" ] || exit 0
    # One arrival per worker waits for the arrivals lock, for all of the
    # worker's requests, and any other ends here. The waiter gives up its place
    # before it reads the journal, so a request recorded while the place was
    # taken is one it reads. One left unread (the waiter died, gave up waiting
    # or could not read the journal) is the watch's to raise, if no later
    # arrival does. A place whose arrival died counts as free.
    ar_place="$ar_home/streamjson/$worker/arrival.lock"
    ar_queued() {
      ar_ahead=$(pw_lock_owner "$ar_place")
      [ -n "$ar_ahead" ] && pw_lock_owner_alive "$ar_ahead"
    }
    ! ar_queued || exit 0
    ar_read() {
      ar_pending=$(awk -F '\t' "$PENDING_ROWS" "$ar_journal" 2>/dev/null) || ar_leave "its journal cannot be read"
      [ -n "$ar_pending" ] || exit 0
    }
    ar_read
    ar_list=$(launcher list 2>/dev/null) || ar_leave "the launcher's sessions cannot be listed"
    owner_inputs
    [ -n "$OI_OK" ] || ar_leave "the program list or the session kinds cannot be read"
    # A record naming a program these layers lack is left to the watches: that
    # program's where a repository configures it; for one removed everywhere,
    # the program a watch reaches through the parent or the name, if any.
    wp_keep_unlisted=1
    ar_got=$(worker_program "$worker" "$ar_list" "$ar_home")
    program=${ar_got%%	*}
    mc_valid_program "$program" && listed "$program" "$oi_programs" || exit 0
    keeper_paths
    # Every request of the worker's already announced, by an earlier arrival
    # of its own or by the watch: nothing to raise. Read and checked again
    # under the lock, so an arrival queued behind the pass that announced them
    # stops there too, unless another request came in meanwhile.
    ar_unannounced() {
      while IFS='	' read -r ar_id _ ar_again; do
        has_key "$runtime/keeper-arrivals" "$worker	$ar_id${ar_again:+	$ar_again}" || return 0
      done <<EOF
$ar_pending
EOF
      return 1
    }
    ar_unannounced || exit 0
    # The supervisor's environment, not the watch's: a bad value takes the
    # shipped default here, and the watch's pass names it.
    ar_age=${PLANWRIGHT_STREAMJSON_PENDING_AGE:-900}
    if ! mc_valid_uint "$ar_age" || [ "$ar_age" -eq 0 ]; then
      PLANWRIGHT_STREAMJSON_PENDING_AGE=900
    fi
    trap pw_lock_release_all EXIT
    # Held here, not inside the pass's command substitution: lock-lib names
    # the owner by $$, which there is this shell's pid while the hold is
    # recorded only in the subshell, so nothing here could release it.
    pw_lock_try "$runtime/keeper-arrivals.lock"
    case $? in
      0) ;;
      1)
        # A refusal alone is no reason to end: the place may have been given
        # up since, or still be a dead arrival's. One that cannot be had costs
        # only the sharing.
        ar_try=0
        until pw_lock_try "$ar_place"; do
          ! ar_queued || exit 0
          ar_try=$((ar_try + 1))
          [ "$ar_try" -lt 3 ] || break
        done
        arrivals_wait || mc_fail "cannot take the arrivals lock"
        pw_lock_release "$ar_place" >/dev/null 2>&1
        ;;
      *) mc_fail "cannot take the arrivals lock" ;;
    esac
    ar_read
    ar_unannounced || exit 0
    rc=0
    ar_out=$(pending_arrivals_pass "$worker") || rc=1
    pw_lock_release "$runtime/keeper-arrivals.lock" >/dev/null 2>&1 || rc=1
    [ -z "$ar_out" ] || printf '%s\n' "$ar_out"
    case "
$ar_out" in
      *"
announced	pending-prompt	"*)
        ar_wake=$(/bin/bash "$script_dir/mc-wake.sh" relay --program "$program") || rc=1
        [ -z "$ar_wake" ] || printf '%s\n' "$ar_wake" | awk '{ print "wake\t" $0 }'
        ;;
    esac
    exit "$rc"
    ;;
  next)
    [ -n "$spec" ] && [ -d "$spec" ] || mc_usage_fail "--spec takes a spec bundle directory"
    top=$(git -C "$spec" rev-parse --show-toplevel 2>/dev/null) || mc_fail "the spec bundle is not in a repository"
    abs=$(cd "$spec" && pwd -P) || mc_fail "cannot resolve the spec bundle"
    top=$(cd "$top" && pwd -P) || mc_fail "cannot resolve the repository"
    rel=${abs#"$top"/}
    name=${abs##*/}
    mc_valid_kebab "$name" || mc_fail "the spec bundle's name is outside the identifier grammar"
    state=$(cd "$top" && /bin/bash "$script_dir/orchestrate-state.sh" "$rel" 2>/dev/null) || mc_fail "the unit states of $name cannot be derived"
    sessions=$(launcher list 2>/dev/null) || mc_fail "the launcher's sessions cannot be listed"
    # A unit is never dispatched twice: a session of this program holds it,
    # and so does one of another program whose repositories include the
    # spec's own, compared by git common directory so a spec read from a
    # worktree matches its primary checkout. A session row naming no
    # program, or a program that no longer resolves, cannot be told apart,
    # so it holds too.
    common() { (cd -- "$1" 2>/dev/null && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P); }
    top_common=$(common "$top") || mc_fail "the git directory of the spec's repository cannot be resolved"
    others=$(printf '%s\n' "$sessions" | P=$program N=$name awk -F '\t' '$2 != ENVIRON["P"] && index($4, ENVIRON["N"] ":task-") == 1 { print ($2 == "" ? "-" : $2) }' | sort -u)
    shared=""
    while IFS= read -r op; do
      [ -n "$op" ] || continue
      theirs=""
      [ "$op" = - ] || theirs=$(/bin/bash "$script_dir/mc-program.sh" get "$op" repositories 2>/dev/null) || theirs=""
      if [ -z "$theirs" ]; then
        shared="$shared$op
"
        continue
      fi
      while IFS= read -r tr; do
        [ -n "$tr" ] || continue
        tr_common=$(common "$tr") || tr_common=""
        if [ -n "$tr_common" ] && [ "$tr_common" = "$top_common" ]; then
          shared="$shared$op
"
          break
        fi
      done <<EOF2
$theirs
EOF2
    done <<EOF
$others
EOF
    held=$(printf '%s\n' "$sessions" | P=$program S=$shared N=$name awk -F '\t' '
      BEGIN { n = split(ENVIRON["S"], s, "\n"); for (i = 1; i <= n; i++) if (s[i] != "") sh[s[i]] = 1 }
      ($2 == ENVIRON["P"] || (($2 == "" ? "-" : $2) in sh)) && index($4, ENVIRON["N"] ":task-") == 1 { print $4 }')
    admit=$(/bin/bash "$script_dir/mc-budget.sh" admit --program "$program" session ${now:+--now "$now"} 2>/dev/null)
    case $? in
      0) hold="" ;;
      *)
        # A refusal names its reason on a queued line; an exit with none
        # is a budget that could not be read, which holds dispatch too.
        hold=$(printf '%s\n' "$admit" | awk -F '\t' '$1 == "queued" { print $2; exit }')
        [ -n "$hold" ] || hold="the budget cannot be read"
        ;;
    esac
    printf '%s\n' "$state" | N=$name H=$held Q=$hold awk -F '\t' '
      BEGIN { n = split(ENVIRON["H"], h, "\n"); for (i = 1; i <= n; i++) if (h[i] != "") H[h[i]] = 1 }
      $1 != "task" { next }
      {
        u = ENVIRON["N"] ":task-" $2
        if ($3 == "in-progress") print "waiting\t" u "\tin-progress"
        else if ($3 != "ready") next
        else if (u in H) print "held\t" u "\ta launched session holds it"
        else if (ENVIRON["Q"] != "") print "held\t" u "\tthe budget holds dispatch: " ENVIRON["Q"]
        else print "dispatch\t" u
      }'
    ;;
  *) usage ;;
esac
