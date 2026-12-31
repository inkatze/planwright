#!/bin/bash
# Bounded-parallel shell-test runner behind `mise run test`. Runs every
# <suite-dir>/*.sh under /bin/bash (the bash 3.2 floor), up to N files at a
# time (N = hw.ncpu / nproc), further bounded by the machine-wide ticket pool
# below, capturing each file's stdout+stderr to a per-file
# log so the tests' own concurrent output never interleaves (the runner's
# one-line ok/FAIL markers share the parent's streams and stay whole
# under PIPE_BUF). The gate semantics match the old serial loop: any failing
# file fails the run; every failing file is named and its captured log is
# printed at the end. Short of a cancel (see Cancel), the run never aborts
# midway: every file runs, to its end or its deadline, so one failure never
# hides another. Completion accounting is positive: a file that never
# produced a verdict marker (worker killed, never dispatched) is a failure,
# never a silent green.
#
# The one mid-run stop besides a cancel is the runner's own breakage. Every
# worker checks the run's scratch directory (the per-file logs and verdict
# markers) before and after its file; once that directory is gone, unwritable
# or unsearchable no verdict can be recorded, so files not yet started are
# skipped, and the run ends with exit 2 naming the cause rather than blaming
# test files for the loss.
#
# Parallelism comes from `xargs -P` (POSIX-optional but present on macOS
# and GNU userlands alike); when the probe finds no working -P — or
# PLANWRIGHT_TEST_FORCE_SERIAL=1 — the runner degrades to a serial loop
# with the same capture-and-summarize contract.
#
# Machine-wide ticket pool: every run on the host shares one per-user pool of
# tickets, and a worker holds one for as long as its test file runs, so the
# fleet's concurrent suites together execute at most the pool's capacity of
# files at once instead of each saturating every core. A ticket is a numbered
# scripts/lock-lib.sh lock under the pool directory, held by the worker
# process; a ticket whose holder is gone (a killed run) is broken and retaken
# by the next worker that needs one. Runs that set different capacities take
# tickets numbered up to their own value, so the machine-wide bound is the
# LARGEST capacity in use, not the smallest. PLANWRIGHT_TEST_JOBS still caps
# one run's own parallelism beneath the pool. A pool that cannot be used (no
# home to resolve, a symbolic link, another user's directory, unwritable, a
# lock-library error) costs one warning naming the cause and an unpooled run,
# never a blocked or failed one. A runner started from inside a pooled test
# file finds the internal mark and runs unpooled without a warning: its
# parent's ticket already counts the file's work, and waiting on the pool
# there could wait on a ticket its own ancestor holds.
#
# Timing capture: every worker records its own file's wall-clock at
# sub-second resolution in its own record (no shared-file append race under
# the parallel pool), and the parent aggregates the records into one report
# after the pool drains, written atomically to a stable path beside the suite
# (<suite-dir>/.timing-report.tsv, gitignored; override with
# PLANWRIGHT_TEST_TIMING_REPORT). A file's time starts once it holds its
# ticket; the time it waited for one is its own column, so a busy machine
# never makes a file look slow. The suite wall-clock row does include
# waiting. scripts/check-test-time.sh reads that report against the committed
# budgets instead of re-running the suite. The accounting is positive here
# too: a file with a verdict but no timing record fails the run, so the
# report never carries a silent hole.
#
# Per-file deadline: each file runs under timeout(1), or gtimeout where only
# Homebrew's coreutils provides it, or scripts/bounded-run.sh where a host has
# neither (stock macOS), so one file that never returns cannot hold
# its ticket, or the whole-suite lock its run sits under, indefinitely. The
# bound counts from the moment the file holds its ticket. A file still running
# at the deadline gets TERM, then KILL ten seconds later if the file itself is
# still running, and is recorded as failed with a message naming it and the
# deadline; its ticket is returned as for any other file. GNU timeout signals
# the file's whole process group; busybox's signals the file alone, leaving
# anything it started to run on, and passes on its status, so a file that
# traps that TERM and exits 0 counts as passed. bounded-run.sh signals the
# file and every process under it, read from the process table, so a process
# that left the tree before the deadline is out of its reach. GNU's group is
# not the terminal's, so a worker that gets INT, TERM or HUP passes TERM on to
# its file, and KILL ten seconds later, before it releases the ticket and dies
# of the signal itself. A host with no usable tool (none installed, or none
# taking -k, and no bounded-run.sh beside the runner) costs one warning and
# unbounded files. A nested runner inherits PLANWRIGHT_TEST_FILE_DEADLINE and
# bounds its own files the same way.
#
# Sharding: --shard <i>/<N> runs only shard i of N, so CI can split the suite
# across parallel jobs. The split is longest-first onto the least-loaded
# shard (ties to the lower shard) by the same duration table the queue order
# reads, an untimed file weighing the mean of the timed ones, so it depends
# only on the file names and the table: every job of one run computes the
# same split, and each file lands in exactly one shard. Within a shard the
# queue keeps the unsharded order, and the report holds the shard's files
# only, its header naming the shard; scripts/check-test-time.sh takes every
# shard's report at once and requires the union to cover the suite.
#
# Named files: --only <name>, repeatable, runs just those files of the suite.
# Its report holds their rows alone, so scripts/check-test-time.sh refuses it
# as the suite's.
#
# Planning: --plan-shards runs nothing. It predicts the suite's time from the
# same table (an untimed file again weighing the mean), divides it by this
# machine's parallelism times shard_target_seconds from the budget file, and
# prints the shard list CI's matrix takes, `[1,2,...,N]`, N rounded up and
# capped at shard_count_max. Run it on the runner type the shards use, since
# the parallelism is this machine's.
#
# Usage: run-tests.sh [--shard <i>/<N> | --only <name>... | --plan-shards]
#          [suite-dir]
#        (default suite: <repo-root>/tests)
# Exit:  0 all pass · 1 any test failed or lost · 2 usage or environment
#        error (bad suite dir, mktemp or self-path resolution failure, a
#        timing report that cannot be persisted, the scratch directory gone,
#        unwritable or unsearchable mid-run, the core not building: the
#        runner stages it with `go`, so go must be on PATH) · 128+signal a
#        cancelled run.
#
# Cancel: INT, TERM or HUP to the runner ends the run and takes its whole
# worker tree with it (dispatcher, workers, files and what they started); the
# runner re-executes itself first with INT and QUIT at their defaults, since
# a shell without job control starts an asynchronous job with them ignored and
# bash 3.2 cannot reset an inherited ignore. Only the runner's own tree is
# ever signalled.
#
# Environment:
#   PLANWRIGHT_TEST_JOBS           override the job count (default: core count)
#   PLANWRIGHT_TEST_SLOTS          the pool's capacity (default: core count);
#                                  set it in mise.local.toml, not per run
#   PLANWRIGHT_TEST_SLOT_DIR       the pool directory, for the runner's own
#                                  tests (default: ${XDG_STATE_HOME:-$HOME/
#                                  .local/state}/planwright/test-slots)
#   PLANWRIGHT_TEST_FILE_DEADLINE  seconds a file may run (default 900); an
#                                  empty or non-numeric value, 0, or one past
#                                  nine digits warns once and uses the default
#   PLANWRIGHT_TEST_FORCE_SERIAL   1 forces the serial fallback path
#   PLANWRIGHT_TEST_TIMING_REPORT  where to persist the timing report
#                                  (default: <suite-dir>/.timing-report.tsv)
#   PLANWRIGHT_TEST_DURATIONS      the duration table the queue is ordered
#                                  by (default: <repo-root>/config/
#                                  test-durations.tsv; empty disables it)
#   PLANWRIGHT_TEST_BUDGET         the budget file --plan-shards reads
#                                  (default: <repo-root>/config/
#                                  test-time-budget.yml)
#   the variables tests/lib/hermetic-env.sh lists
#                                  pinned per file: the cleared ones unset (the
#                                  armed ones then set to the staged core), the
#                                  fleet home's chain (PLANWRIGHT_FLEET_STATE_DIR
#                                  and CLAUDE_DIR, and CLAUDE_PLUGIN_DATA when
#                                  set) replaced by a sentinel home; a file that
#                                  creates anything in that home fails
#   PLANWRIGHT_TEST_PIN_ENV        0 turns that pinning off, so the caller's
#                                  values reach every file (the perturbed run);
#                                  the switch itself is not passed on, so a
#                                  nested run pins by default
#   PLANWRIGHT_TEST_REAL_CLAUDE    1 on a call lets it through the refusing
#                                  claude the runner puts first on every
#                                  file's PATH (pinning on or off); any other
#                                  call that reaches it fails the file. A file
#                                  sets it itself: one exported to the runner
#                                  is cleared, whatever PLANWRIGHT_TEST_PIN_ENV
#   SPEC_WALKTHROUGH_DOT_TIMEOUT   exported to every test (default 60 here:
#                                  suite load headroom; caller value wins)
#   PLANWRIGHT_TEST_CORE_RELEASE   a core fixture release already staged by
#   PLANWRIGHT_TEST_CORE_HOME      scripts/stage-core-release.sh, and the core
#                                  home its shims install into; unset, the
#                                  runner stages one from this tree per run
#   PLANWRIGHT_TEST_IN_POOLED_FILE internal: the mark a pooled worker gives
#                                  its test file; a runner that sees it runs
#                                  unpooled
#   PLANWRIGHT_TEST_POOL_DIR       internal: parent-to-worker pool handoff
#   PLANWRIGHT_TEST_POOL_SLOTS     (both empty for an unpooled run)
#   PLANWRIGHT_TEST_LOG_DIR        internal: parent-to-worker log dir handoff
#   PLANWRIGHT_TEST_CLOCK          internal: parent-to-worker clock handoff
#   PLANWRIGHT_TEST_BOUND_SECONDS  internal: parent-to-worker deadline and
#   PLANWRIGHT_TEST_BOUND_TOOL     bounding tool handoff (tool empty:
#                                  unbounded)
#   PLANWRIGHT_TEST_BOUND_ENV      internal: an env taking --default-signal,
#                                  or empty
#   PLANWRIGHT_TEST_SIGNALS_RESET  internal: the mark that a runner just
#                                  re-executed itself with INT and QUIT at
#                                  their defaults (dropped at once)
set -u
unset CDPATH

# Sub-second clock, the same probe scripts/measure-test-time.sh uses: a real
# 9-digit nanosecond field from `date +%N` (GNU and BSD date both have it;
# GNU's `%3N` precision modifier is not portable), else python3, else whole
# seconds as a last resort that says so. The parent probes once and hands the
# choice to every worker so the suite is timed on one clock.
probe_clock() {
  _probe="$(date +%N 2>/dev/null)"
  case "$_probe" in
    [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) echo date-ns ;;
    *)
      if command -v python3 >/dev/null 2>&1; then
        echo python3
      else
        echo seconds
      fi
      ;;
  esac
}

# Milliseconds since the epoch on the chosen clock, or nothing at all when
# the clock cannot be read: an empty reading leaves no timing record, which
# the parent's accounting turns into a named failure rather than a guess.
now_ms() {
  case "$clock" in
    date-ns)
      _t="$(date '+%s %N' 2>/dev/null)"
      case "$_t" in
        [0-9]*' '[0-9]*) echo "$((${_t%% *} * 1000 + 10#${_t##* } / 1000000))" ;;
        *) echo "" ;;
      esac
      ;;
    python3)
      python3 -c 'import time; print(int(time.time() * 1000))' 2>/dev/null || echo ""
      ;;
    *)
      _s="$(date +%s 2>/dev/null)"
      case "$_s" in
        [0-9]*) echo "$((_s * 1000))" ;;
        *) echo "" ;;
      esac
      ;;
  esac
}

# ms_to_seconds <ms> — "12.345", the report's unit. A negative interval (the
# wall clock stepped back mid-measurement) reads as zero: printf would render
# it as "0.-500", which the budget gate rightly refuses as non-numeric.
ms_to_seconds() {
  _ms=$1
  [ "$_ms" -ge 0 ] || _ms=0
  printf '%d.%03d' "$((_ms / 1000))" "$((_ms % 1000))"
}

# scratch_fault <dir> — 0 with scratch_cause set when the run's scratch
# directory can no longer hold logs and markers, else 1. Test builtins only:
# it runs before and after every file.
scratch_fault() {
  if [ ! -d "$1" ]; then
    scratch_cause="is gone"
  elif [ ! -w "$1" ]; then
    scratch_cause="is not writable"
  elif [ ! -x "$1" ]; then
    # Writable but unsearchable still refuses every file created in it.
    scratch_cause="is not searchable"
  else
    return 1
  fi
  return 0
}

# _slot_attempt <path> — one pw_lock_try on one ticket. 0 held (slot_path
# set), 1 busy, 2 give up (slot_err set): anything but a held or busy answer,
# 127 from a library that failed to load included, is not going to clear.
_slot_attempt() {
  pw_lock_try "$1" 2>"$_ts_err"
  slot_rc=$?
  case "$slot_rc" in
    0)
      slot_path=$1
      return 0
      ;;
    1) return 1 ;;
  esac
  slot_err="$(cat "$_ts_err" 2>/dev/null)"
  [ -n "$slot_err" ] || slot_err="lock-lib returned $slot_rc for $1"
  slot_rc=2
  return 2
}

# take_slot <pool-dir> <capacity> <stderr-file> — hold one ticket, waiting with
# a bounded backoff for as long as that takes. Sets slot_rc to 0 and slot_path
# to the ticket, or slot_rc to 2 with slot_err naming the lock library's real
# error. Runs in the worker's own shell, never a subshell: the hold belongs to
# the process that takes it.
take_slot() {
  _ts_dir=$1
  _ts_cap=$2
  _ts_err=$3
  _ts_round=0
  _ts_next=$(($$ % _ts_cap + 1))
  slot_path=""
  slot_err=""
  while :; do
    # The log directory is the parent's: gone means the run is over, and a
    # waiter left behind would otherwise spin on a redirect that now fails
    # (an unwritable one too: the failed redirect reads as a busy ticket).
    ! scratch_fault "$PLANWRIGHT_TEST_LOG_DIR" || exit 0
    # Free tickets first, looked at without a fork. A taken one is only worth
    # a liveness probe when none is free, and the probe forks several times,
    # so one holder is examined per stride, rotating through the pool; a dead
    # holder's ticket is still reclaimed within a few strides.
    # Each worker starts its scan at its own offset: workers that all began at
    # ticket 1 collided there, and a lost race costs a liveness probe.
    _ts_k=0
    while [ "$_ts_k" -lt "$_ts_cap" ]; do
      _ts_i=$((($$ + _ts_k) % _ts_cap + 1))
      if [ ! -L "$_ts_dir/slot-$_ts_i" ]; then
        _slot_attempt "$_ts_dir/slot-$_ts_i"
        [ "$?" -eq 1 ] || return 0
      fi
      _ts_k=$((_ts_k + 1))
    done
    if [ $((_ts_round % 5)) -eq 0 ]; then
      _slot_attempt "$_ts_dir/slot-$_ts_next"
      [ "$?" -eq 1 ] || return 0
      _ts_next=$((_ts_next % _ts_cap + 1))
    fi
    # Capped low because a ticket sits idle for as long as its next waiter
    # sleeps; a waking round costs only the sleep itself.
    case "$_ts_round" in
      0) _ts_nap=0.05 ;;
      1) _ts_nap=0.1 ;;
      *) _ts_nap=0.2 ;;
    esac
    sleep "$_ts_nap" 2>/dev/null || sleep 1
    _ts_round=$((_ts_round + 1))
  done
}

# worker_signal <SIG> — end the bounded file (see the header), wait for it so
# its ticket is not handed on while it still runs, release every ticket, then
# die by <SIG> itself.
worker_signal() {
  # The run is ending whichever signal came first, so a later one has nothing
  # to add. Ignored rather than handled again: a handler re-entered mid-release
  # races itself, and the helpers the release forks inherit the ignore, so a
  # signal to the whole tree cannot kill them halfway.
  trap '' INT TERM HUP
  # $! covers a signal landing between the launch and child_pid's assignment.
  ws_pid=$child_pid
  [ -n "$ws_pid" ] || [ "$bounding" -eq 0 ] || ws_pid=$!
  if [ -n "$ws_pid" ]; then
    # TERM whatever arrived: uutils' timeout answers a HUP by killing the file
    # outright, with no chance to clean up. The group is timeout's own; the
    # pid alone is the file under busybox, which makes no group.
    kill -s TERM -- "-$ws_pid" 2>/dev/null || kill -s TERM "$ws_pid" 2>/dev/null
    # busybox's timeout grants no grace for a TERM it did not send. The killer
    # is cancelled by USR1, takes its sleep with it (by KILL, since both ignore
    # TERM), and stays off the run's output, which the sleep would otherwise
    # hold open. The exit trap is off across the fork: a subshell killed before
    # it sets a trap of its own runs the worker's, and a killer cancelled that
    # early would release the ticket beside the worker, then die partway.
    trap - EXIT
    (
      # A USR1 landing before the sleep's pid is known only leaves word.
      wk_sleep=""
      wk_done=0
      trap 'wk_done=1; [ -z "$wk_sleep" ] || { kill -s KILL "$wk_sleep" 2>/dev/null; exit 0; }' USR1
      sleep "$ws_grace" &
      wk_sleep=$!
      [ "$wk_done" -eq 0 ] || {
        kill -s KILL "$wk_sleep" 2>/dev/null
        exit 0
      }
      wait "$wk_sleep" || {
        kill -s KILL "$wk_sleep" 2>/dev/null
        exit 0
      }
      kill -s KILL -- "-$ws_pid" 2>/dev/null || kill -s KILL "$ws_pid" 2>/dev/null
    ) >/dev/null 2>&1 </dev/null &
    ws_killer=$!
    [ "$lock_loaded" -eq 0 ] || trap 'pw_lock_release_all' EXIT
    wait "$ws_pid" 2>/dev/null
    kill -s USR1 "$ws_killer" 2>/dev/null
  fi
  [ "$lock_loaded" -eq 0 ] || pw_lock_release_all
  trap - "$1"
  kill -s "$1" "$$"
}

# write_claude_guard <dir>: the file's stand-in for the claude CLI, in <dir>.
# A refused call is recorded beside <dir> as <dir>.hit, where the worker
# finds it once the file exits, whatever the file did with the stderr.
write_claude_guard() {
  # not-a-lock: the guard's directory is the file's own, made once
  mkdir -m 700 -- "$1" || return 1
  cat >"$1/claude" <<'GUARD' || return 1
#!/bin/sh
here=${0%/*}
# Every runner's guard is skipped, a nested run's outer one included, which
# would otherwise hand the call straight back.
if [ "${PLANWRIGHT_TEST_REAL_CLAUDE:-}" = 1 ]; then
  set -f
  IFS=:
  for d in $PATH; do
    case $d in '' | *.claude-guard) continue ;; esac
    [ -f "$d/claude" ] && [ -x "$d/claude" ] || continue
    unset IFS
    exec "$d/claude" "$@"
  done
  printf '%s\n' "run-tests: PLANWRIGHT_TEST_REAL_CLAUDE=1, but no claude CLI is on PATH past the runner's guard" >&2
  exit 127
fi
printf '%s\n' "$*" >>"$here.hit" 2>/dev/null
printf '%s\n' "run-tests: refused the real claude CLI (claude $*): stub it, or set PLANWRIGHT_TEST_REAL_CLAUDE=1 on a call meant to reach it" >&2
exit 126
GUARD
  chmod -- 755 "$1/claude"
}

# Worker mode: run ONE test file, capturing its output to the log dir the
# parent exported. Always exits 0 — a test's own exit code (255 included,
# which would otherwise make xargs abort the whole run) is recorded as a
# .done or .fail marker for the parent's summary, never propagated to
# xargs. The parent requires a marker per input file, so a worker that
# dies before writing one (SIGKILL, ENOSPC, never dispatched) is a
# failure, never a silent green.
if [ "${1:-}" = "--run-one" ]; then
  t="$2"
  name="${t##*/}"
  # The list of variables pinned below; a file run without it is a failure,
  # never a run against whatever the caller exported.
  # shellcheck source=tests/lib/hermetic-env.sh
  if ! _hermetic_env_defer=1 . "${0%/*}/../tests/lib/hermetic-env.sh"; then
    printf '%s\n' "run-tests: could not load tests/lib/hermetic-env.sh; $name not run" \
      >"$PLANWRIGHT_TEST_LOG_DIR/$name.log"
    : >"$PLANWRIGHT_TEST_LOG_DIR/$name.norun"
    : >"$PLANWRIGHT_TEST_LOG_DIR/$name.fail"
    echo "FAIL: $name (log printed at end)" >&2
    exit 0
  fi
  clock="${PLANWRIGHT_TEST_CLOCK:-}"
  [ -n "$clock" ] || clock="$(probe_clock)"
  wait_started="$(now_ms)"
  slot_path=""
  child_pid=""
  bounding=0
  ws_grace=10
  lock_loaded=0
  # The parent hands over a normalized value; anything else runs unbounded.
  deadline="${PLANWRIGHT_TEST_BOUND_SECONDS:-}"
  deadline_tool="${PLANWRIGHT_TEST_BOUND_TOOL:-}"
  deadline_env="${PLANWRIGHT_TEST_BOUND_ENV:-}"
  case "$deadline" in
    '' | *[!0-9]* | 0*) deadline_tool="" ;;
  esac
  # The traps pass an interrupt on to a bounded file and release the ticket; a
  # SIGKILL leaves the ticket to the next run's dead-holder reclaim. They
  # re-raise rather than exit (pw_lock_trap_install's form): a serial parent
  # that sees a plain exit assumes the file handled the interrupt and runs on.
  if [ -n "${PLANWRIGHT_TEST_POOL_DIR:-}" ] || [ -n "$deadline_tool" ]; then
    trap 'worker_signal INT' INT
    trap 'worker_signal TERM' TERM
    trap 'worker_signal HUP' HUP
  fi
  if [ -n "${PLANWRIGHT_TEST_POOL_DIR:-}" ]; then
    # shellcheck source=scripts/lock-lib.sh
    if . "${0%/*}/lock-lib.sh"; then
      lock_loaded=1
      trap 'pw_lock_release_all' EXIT
      take_slot "$PLANWRIGHT_TEST_POOL_DIR" "$PLANWRIGHT_TEST_POOL_SLOTS" \
        "$PLANWRIGHT_TEST_LOG_DIR/$name.lockerr"
    else
      slot_rc=2
      slot_err="could not load ${0%/*}/lock-lib.sh"
    fi
    if [ "$slot_rc" -ne 0 ]; then
      # The parent reports these once, after the pool drains.
      printf '%s\n' "$slot_err" >"$PLANWRIGHT_TEST_LOG_DIR/$name.poolerr"
    fi
  fi
  # Checked once the ticket is held, so a waiter does not start its file on a
  # directory already broken. It exits with no marker; the parent names it.
  ! scratch_fault "$PLANWRIGHT_TEST_LOG_DIR" || exit 0
  [ -z "$slot_path" ] || export PLANWRIGHT_TEST_IN_POOLED_FILE=1
  # A run started from a fleet worker inherits the operator's real fleet home,
  # so each file gets a home of its own that nothing should ever touch: a file
  # that has created anything there by the time it exits wrote fleet state (a
  # registry record, a dispatch marker, a ledger row) without pinning a fixture
  # home, and fails for it. A detached child writing later still lands in the
  # sentinel, inside this run's log dir, just undetected. Which arms are
  # redirected when unset, and why, is hermetic_env_sentinel's to say. Each
  # redirected arm is checked whole rather than at the leaf the resolver
  # derives under it, so the check never depends on that layout: anything
  # written there would have landed in the caller's own directory.
  #
  # The cleared variables are unset for the same reason: a root or overlay
  # path inherited from the caller would decide what the file reads. Turning
  # the pinning off hands the caller's values through untouched and skips the
  # sentinel check, so the perturbed run's decoys reach the suites.
  fleet_sentinel="$PLANWRIGHT_TEST_LOG_DIR/$name.fleet"
  pin_env=1
  [ "${PLANWRIGHT_TEST_PIN_ENV:-1}" != 0 ] || pin_env=0
  # The switch is this run's alone: a suite that drives a nested runner must
  # get its default pinning, not the outer run's opt-out.
  unset PLANWRIGHT_TEST_PIN_ENV
  pin_failed=0
  if [ "$pin_env" -eq 1 ]; then
    hermetic_env_clear
    hermetic_env_sentinel "$fleet_sentinel" || pin_failed=1
    # Workers' scratch roots lie outside the fleet home, under /tmp by default
    # (scripts/fleet-scratch.sh), where a fixture home's would outlive it. Not
    # `mkdir -p`: that would recreate a run directory something removed, which
    # the checks around the file must see gone.
    # not-a-lock: a sentinel that exists already keeps its own
    mkdir -m 700 -- "$fleet_sentinel" "$fleet_sentinel/scratch-base" 2>/dev/null || :
    export PLANWRIGHT_FLEET_SCRATCH_BASE="$fleet_sentinel/scratch-base"
    # The usage gate prefers the operator's status-line mirror, which a fixture
    # must never read; a suite that tests the mirror names its own.
    export PLANWRIGHT_USAGE_MIRROR=""
  fi
  # A launcher that falls through a suite's stub reaches the installed claude
  # CLI: a session that spends tokens, and that a killed file leaves running.
  # A refusing `claude` heads PATH instead, so a file's own stub (earlier on
  # PATH, or named through PLANWRIGHT_STREAMJSON_CLI) still answers and any
  # other call fails the file; PLANWRIGHT_TEST_REAL_CLAUDE=1 on a call is the
  # one way through, so one the caller exported is not passed on.
  unset PLANWRIGHT_TEST_REAL_CLAUDE
  claude_guard="$PLANWRIGHT_TEST_LOG_DIR/$name.claude-guard"
  if cg_err=$(write_claude_guard "$claude_guard" 2>&1); then
    PATH="$claude_guard:$PATH"
    export PATH
  else
    # A directory broken under the run is the run's fault, not this file's.
    ! scratch_fault "$PLANWRIGHT_TEST_LOG_DIR" || exit 0
    [ "$pin_failed" -ne 0 ] || pin_failed=2
  fi
  started="$(now_ms)"
  past_deadline=0
  file_rc=0
  if [ "$pin_failed" -eq 1 ]; then
    printf '%s\n' "run-tests: could not pin the fleet home for $name (a pinned variable in tests/lib/hermetic-env.sh has no arm); not run" \
      >"$PLANWRIGHT_TEST_LOG_DIR/$name.log"
    : >"$PLANWRIGHT_TEST_LOG_DIR/$name.norun"
    file_rc=1
  elif [ "$pin_failed" -eq 2 ]; then
    printf '%s\n' "run-tests: could not write the claude guard for $name ($(printf '%s' "$cg_err" | tr '\n' ' ' | cut -c1-200)); not run" \
      >"$PLANWRIGHT_TEST_LOG_DIR/$name.log"
    : >"$PLANWRIGHT_TEST_LOG_DIR/$name.norun"
    file_rc=1
  # A sibling can break the directory between the check above and these
  # redirects, so the shell's own complaint about a redirect is held back
  # until the directory is known to be healthy.
  elif [ -n "$deadline_tool" ]; then
    # In the background, so a trapped signal ends the wait at once and the trap
    # can pass it on: timeout's process group is not the terminal's, and the
    # worker's trap would otherwise wait for the file. An asynchronous command
    # starts with INT and QUIT ignored; the reset hands the file the defaults,
    # and an env taking --default-signal restores them where an old bash (macOS
    # /bin/bash) refuses the reset, since GNU timeout keeps an inherited ignore.
    # Its stdin is /dev/null, as xargs gives it, so a read cannot stop the
    # background group, timeout and its alarm included, on a terminal.
    bounding=1
    # bounded-run.sh starts its command asynchronously from a POSIX sh, which
    # ignores INT and QUIT for it, so the reset goes between the two.
    inner=()
    bound_secs=$deadline
    case "${deadline_tool##*/}" in
      bounded-run.sh)
        # Its own KILL follows its grace of ten seconds, counted in polls of
        # the process table, so it comes later where that read is slow. The
        # worker's backup KILL, which would end it first and leave the file
        # running, is for a wedged runner only and waits well past that.
        ws_grace=120
        # It takes at most six digits of seconds, where the knob takes nine.
        [ "$deadline" -le 999999 ] || bound_secs=999999
        if [ -n "$deadline_env" ]; then
          # shellcheck disable=SC2054 # one env option, not array elements
          inner=("$deadline_env" --default-signal=INT,QUIT)
        elif command -v perl >/dev/null 2>&1; then
          # shellcheck disable=SC2016 # perl source, not shell
          inner=(perl -e '$SIG{INT} = "DEFAULT"; $SIG{QUIT} = "DEFAULT"; exec @ARGV or exit 127' --)
        fi
        ;;
    esac
    {
      (
        trap - INT QUIT
        exec ${deadline_env:+"$deadline_env" --default-signal=INT,QUIT} \
          "$deadline_tool" -k 10 "$bound_secs" ${inner[@]+"${inner[@]}"} /bin/bash "$t"
      ) >"$PLANWRIGHT_TEST_LOG_DIR/$name.log" 2>&1 </dev/null &
    } 2>/dev/null
    child_pid=$!
    wait "$child_pid"
    file_rc=$?
    child_pid=""
    bounding=0
    # A failed file that ran the whole deadline was ended: busybox's timeout
    # passes on the file's own status, so 124 alone would miss it there. A
    # passing file stays passed whatever the wall clock did (timeout's alarm
    # does not follow a clock step). Without a clock reading, the statuses
    # timeout and busybox give an ended file stand in.
    ended="$(now_ms)"
    if [ "$file_rc" -ne 0 ]; then
      if [ -n "$started" ] && [ -n "$ended" ]; then
        [ $((ended - started)) -lt $((deadline * 1000)) ] || past_deadline=1
      else
        case "$file_rc" in
          124 | 137 | 143) past_deadline=1 ;;
        esac
      fi
    fi
  else
    { /bin/bash "$t" >"$PLANWRIGHT_TEST_LOG_DIR/$name.log" 2>&1; } 2>/dev/null
    file_rc=$?
  fi
  if [ "$file_rc" -eq 0 ]; then
    verdict="done"
  else
    verdict="fail"
  fi
  ! scratch_fault "$PLANWRIGHT_TEST_LOG_DIR" || exit 0
  [ -e "$PLANWRIGHT_TEST_LOG_DIR/$name.log" ] \
    || echo "run-tests: could not open the log for $name" >&2
  if [ "$past_deadline" -eq 1 ]; then
    printf '%s\n' "run-tests: $name ran past its ${deadline}s deadline (PLANWRIGHT_TEST_FILE_DEADLINE) and was ended" \
      >>"$PLANWRIGHT_TEST_LOG_DIR/$name.log"
  fi
  if [ "$pin_env" -eq 1 ] && [ "$pin_failed" -eq 0 ] && hermetic_env_sentinel_written "$fleet_sentinel"; then
    verdict="fail"
    printf '%s\n' "run-tests: $name wrote into the fleet home it inherited (under a fleet worker, the operator's real one); pin a fixture home per case (fleet_home_pin, tests/lib/hermetic-env.sh)" \
      >>"$PLANWRIGHT_TEST_LOG_DIR/$name.log"
  fi
  if [ -e "$claude_guard.hit" ]; then
    verdict="fail"
    printf '%s\n' "run-tests: the runner refused the real claude CLI to $name (claude $(head -n 1 "$claude_guard.hit" | cut -c1-200)); stub it, or set PLANWRIGHT_TEST_REAL_CLAUDE=1 on a call meant to reach it" \
      >>"$PLANWRIGHT_TEST_LOG_DIR/$name.log"
  fi
  finished="$(now_ms)"
  [ -z "$slot_path" ] || pw_lock_release "$slot_path" 2>/dev/null || :
  # The timing record is this worker's own file, written before the verdict
  # marker so a marker never exists without its record having been attempted.
  elapsed=""
  if [ -n "$wait_started" ] && [ -n "$started" ] && [ -n "$finished" ]; then
    elapsed="$(ms_to_seconds $((finished - started)))"
    printf '%s\t%s\n' "$elapsed" "$(ms_to_seconds $((started - wait_started)))" \
      >"$PLANWRIGHT_TEST_LOG_DIR/$name.time"
  fi
  : >"$PLANWRIGHT_TEST_LOG_DIR/$name.$verdict"
  if [ "$verdict" = "done" ]; then
    echo "ok: $name (${elapsed:-?}s)"
  elif [ "$past_deadline" -eq 1 ]; then
    echo "FAIL: $name (ran past its ${deadline}s deadline; log printed at end)" >&2
  else
    echo "FAIL: $name (log printed at end)" >&2
  fi
  exit 0
fi

self="$(cd "$(dirname "$0")" && pwd)/${0##*/}"
if [ ! -f "$self" ]; then
  echo "run-tests: cannot resolve own path (got: $self)" >&2
  exit 2
fi

self_dir="${self%/*}"
repo_root="$(cd "$(dirname "$0")/.." && pwd)"

# A runner started asynchronously by a shell without job control (a CI
# runner's cancel path among them) inherits INT and QUIT ignored, which bash
# cannot trap or reset, and everything it starts would inherit the ignore, so
# an interrupt would never reach the run. The first pass re-executes itself
# with the defaults restored; the mark is dropped at once so a nested runner
# resets for itself.
if [ -n "${PLANWRIGHT_TEST_SIGNALS_RESET:-}" ]; then
  unset PLANWRIGHT_TEST_SIGNALS_RESET
else
  export PLANWRIGHT_TEST_SIGNALS_RESET=1
  for env_name in env genv; do
    env_path="$(command -v "$env_name" 2>/dev/null)" || continue
    if "$env_path" --default-signal=INT,QUIT true >/dev/null 2>&1; then
      exec "$env_path" --default-signal=INT,QUIT /bin/bash "$self" "$@"
    fi
  done
  if command -v perl >/dev/null 2>&1; then
    exec perl -e '$SIG{INT} = "DEFAULT"; $SIG{QUIT} = "DEFAULT"; exec @ARGV or exit 127' \
      -- /bin/bash "$self" "$@"
  fi
  unset PLANWRIGHT_TEST_SIGNALS_RESET
fi

# A dispatched command starts with INT and QUIT at their defaults: through an
# env taking --default-signal, else perl, else as inherited. reset_cmd is that
# prefix.
reset_cmd=()
for env_name in env genv; do
  env_path="$(command -v "$env_name" 2>/dev/null)" || continue
  if "$env_path" --default-signal=INT,QUIT true >/dev/null 2>&1; then
    # shellcheck disable=SC2054 # one env option, not array elements
    reset_cmd=("$env_path" --default-signal=INT,QUIT)
    break
  fi
done
if [ "${#reset_cmd[@]}" -eq 0 ] && command -v perl >/dev/null 2>&1; then
  # shellcheck disable=SC2016 # perl source, not shell
  reset_cmd=(perl -e '$SIG{INT} = "DEFAULT"; $SIG{QUIT} = "DEFAULT"; exec @ARGV or exit 127' --)
fi

# children_of <pid> — direct children, from pgrep where it takes -P, else ps.
children_of() {
  pgrep -P "$1" 2>/dev/null
  # 1 is pgrep's answer for no children; anything above it means no usable -P.
  if [ "$?" -gt 1 ]; then
    ps -A -o pid= -o ppid= 2>/dev/null | awk -v p="$1" '$2 == p { print $1 }'
  fi
}

# tree_of <pid> — <pid> and every descendant, into tree_pids, parents first.
tree_of() {
  tree_pids=""
  tree_frontier="$1"
  while [ -n "$tree_frontier" ]; do
    tree_next=""
    for tree_p in $tree_frontier; do
      tree_pids="$tree_pids $tree_p"
      tree_next="$tree_next $(children_of "$tree_p")"
    done
    # shellcheck disable=SC2086,SC2116 # the echo re-splits the pid list onto one line
    tree_frontier="$(echo $tree_next)"
  done
}

# dispatch_pid is the run's one dispatcher (xargs, or the serial worker);
# everything the run started is below it. reap_dispatch ends that tree: the
# dispatcher is stopped so it starts nothing more, the tree is snapshotted (a
# child reparents to init once its parent dies), every member gets TERM (a
# worker passes it on to its file's group), and survivors of the grace are
# killed. Only pids found below the dispatcher are ever signalled.
dispatch_pid=""
reap_dispatch() {
  [ -n "$dispatch_pid" ] || return 0
  rd_pid=$dispatch_pid
  dispatch_pid=""
  kill -0 "$rd_pid" 2>/dev/null || return 0
  kill -s STOP "$rd_pid" 2>/dev/null
  tree_of "$rd_pid"
  rd_tree=$tree_pids
  # shellcheck disable=SC2086 # a list of pids
  kill -s TERM $rd_tree 2>/dev/null
  kill -s CONT "$rd_pid" 2>/dev/null
  rd_try=0
  rd_alive=""
  while [ "$rd_try" -lt 60 ]; do
    rd_alive=""
    for rd_p in $rd_tree; do
      # A dead child of this shell still answers kill -0 until the wait below.
      [ "$rd_p" != "$rd_pid" ] || continue
      ! kill -0 "$rd_p" 2>/dev/null || rd_alive="$rd_alive $rd_p"
    done
    [ -n "$rd_alive" ] || break
    sleep 0.2
    rd_try=$((rd_try + 1))
  done
  # Waited only after the grace, and killed with the survivors: a serial worker
  # running its file in the foreground holds its TERM trap until that file
  # ends, which a file ignoring TERM never does.
  # shellcheck disable=SC2086 # a list of pids
  [ -z "$rd_alive" ] || kill -s KILL $rd_alive "$rd_pid" 2>/dev/null
  wait "$rd_pid" 2>/dev/null
  return 0
}

# A cancelled run (INT, TERM or HUP) takes its worker tree with it, then ends
# with the conventional 128+signal status; the EXIT trap removes the scratch.
cancel_run() {
  # $! is unbound until the shell has started a background job.
  set +u
  cr_last=$!
  set -u
  trap '' INT TERM HUP
  # A signal can land between the dispatcher's launch and the assignment of
  # its pid; the launch's own pid is then still $!, trusted only while it is
  # this shell's own child.
  if [ -z "$dispatch_pid" ] && [ -n "$cr_last" ]; then
    case " $(children_of "$$" | tr '\n' ' ') " in
      *" $cr_last "*) dispatch_pid=$cr_last ;;
    esac
  fi
  reap_dispatch
  exit "$((128 + $1))"
}

# Display sanitizer for the caller-supplied paths, names and values a message
# quotes. The inline fallback keeps the message safe when the shared helper
# cannot be sourced.
sanitize_printable() {
  _sp=$(printf '%s' "$1" | tr -d '\000-\037\177\200-\237' 2>/dev/null) || _sp=''
  if [ -z "$_sp" ] && [ $# -ge 2 ]; then
    _sp=$2
  fi
  printf '%s' "$_sp"
}
if [ -r "$self_dir/echo-safety.sh" ]; then
  # shellcheck source=scripts/echo-safety.sh
  . "$self_dir/echo-safety.sh"
fi

usage_error() {
  echo "run-tests: $1 (usage: run-tests.sh [--shard <i>/<N> | --only <name>... | --plan-shards] [suite-dir])" >&2
  exit 2
}
shard=""
only=()
plan=0
suite_arg=""
have_suite=0
opts_done=0
while [ "$#" -gt 0 ]; do
  if [ "$opts_done" -eq 0 ]; then
    case "$1" in
      --)
        opts_done=1
        shift
        continue
        ;;
      --shard)
        [ -z "$shard" ] || usage_error "--shard given twice"
        [ "$#" -ge 2 ] || usage_error "--shard needs <i>/<N>"
        shard=$2
        [ -n "$shard" ] || usage_error "--shard needs <i>/<N>"
        shift 2
        continue
        ;;
      --shard=*)
        [ -z "$shard" ] || usage_error "--shard given twice"
        shard=${1#--shard=}
        [ -n "$shard" ] || usage_error "--shard needs <i>/<N>"
        shift
        continue
        ;;
      --only)
        [ "$#" -ge 2 ] || usage_error "--only needs the name of a test file"
        only+=("$2")
        shift 2
        continue
        ;;
      --plan-shards)
        plan=1
        shift
        continue
        ;;
      -*) usage_error "unknown option: $1" ;;
    esac
  fi
  [ "$have_suite" -eq 0 ] || usage_error "more than one suite directory"
  suite_arg=$1
  have_suite=1
  shift
done
[ "$plan" -eq 0 ] || [ -z "$shard" ] || usage_error "--plan-shards and --shard do not combine"
[ "${#only[@]}" -eq 0 ] || [ "$plan$shard" = 0 ] || usage_error "--only does not combine with --shard or --plan-shards"
shard_i=""
shard_n=""
if [ -n "$shard" ]; then
  # Four digits each: a count past that is a typo, and the split's awk pass
  # keeps one load per shard.
  case "$shard" in
    */*/*) ;;
    [1-9]*/[1-9]*)
      shard_i=${shard%/*}
      shard_n=${shard#*/}
      ;;
  esac
  case "$shard_i$shard_n" in
    *[!0-9]*) shard_i="" ;;
  esac
  if [ -z "$shard_i" ] || [ "${#shard_i}" -gt 4 ] || [ "${#shard_n}" -gt 4 ] \
    || [ "$shard_i" -gt "$shard_n" ]; then
    usage_error "--shard must be <i>/<N> with 1 <= i <= N <= 9999, got '$shard'"
  fi
fi
suite_dir="${suite_arg:-$repo_root/tests}"

if [ ! -d "$suite_dir" ]; then
  echo "run-tests: suite directory not found: $suite_dir" >&2
  exit 2
fi

files=("$suite_dir"/*.sh)
if [ "${#files[@]}" -eq 0 ] || [ ! -e "${files[0]}" ]; then
  echo "run-tests: no *.sh test files in $suite_dir" >&2
  exit 2
fi
if [ "${#only[@]}" -gt 0 ]; then
  named=()
  for t in "${files[@]}"; do
    for name in "${only[@]}"; do
      [ "${t##*/}" != "$name" ] || {
        named+=("$t")
        break
      }
    done
  done
  for name in "${only[@]}"; do
    for t in ${named[@]+"${named[@]}"}; do
      [ "${t##*/}" != "$name" ] || continue 2
    done
    usage_error "--only names no test file of the suite: '$(sanitize_printable "$name" "(unprintable)")'"
  done
  files=("${named[@]}")
fi

# Job count: explicit override wins; else the machine's core count
# (sysctl on darwin, nproc on GNU); a missing or garbage value degrades
# to a safe fixed default rather than failing the gate.
cores="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || true)"
jobs="${PLANWRIGHT_TEST_JOBS:-$cores}"
case "$jobs" in
  '' | *[!0-9]*) jobs=4 ;;
esac
[ "$jobs" -ge 1 ] || jobs=1

pool_warn() {
  echo "run-tests: WARNING test pool $1; running unpooled" >&2
}

# Pool capacity: the same fallback and clamp as the job count, but a value
# that needed either is a misconfiguration worth one warning. Five digits is
# already far past any core count, and every waiting worker scans each slot.
slots="${PLANWRIGHT_TEST_SLOTS-$cores}"
case "$slots" in
  '' | *[!0-9]* | ??????*)
    [ -z "${PLANWRIGHT_TEST_SLOTS+set}" ] \
      || echo "run-tests: WARNING test pool: PLANWRIGHT_TEST_SLOTS is not a usable count ($(sanitize_printable "$slots" "(unprintable)")); using 4" >&2
    slots=4
    ;;
  *)
    slots=$((10#$slots))
    if [ "$slots" -lt 1 ]; then
      echo "run-tests: WARNING test pool: PLANWRIGHT_TEST_SLOTS is 0; using 1" >&2
      slots=1
    fi
    ;;
esac

# Resolve the pool, or say once why not. Only the directory's own path is
# checked for a link: a home directory reached through one is ordinary.
pool_dir=""
if [ "${PLANWRIGHT_TEST_IN_POOLED_FILE:-}" != 1 ] && [ "$plan" -eq 0 ]; then
  if [ -n "${PLANWRIGHT_TEST_SLOT_DIR:-}" ]; then
    cand="$PLANWRIGHT_TEST_SLOT_DIR"
  elif [ -n "${XDG_STATE_HOME:-}" ]; then
    cand="$XDG_STATE_HOME/planwright/test-slots"
  elif [ -n "${HOME:-}" ]; then
    cand="$HOME/.local/state/planwright/test-slots"
  else
    cand=""
  fi
  # A trailing slash would make the link test below follow a link at the
  # path instead of refusing it.
  while :; do
    case "$cand" in
      ?*/) cand="${cand%/}" ;;
      *) break ;;
    esac
  done
  shown="$(sanitize_printable "$cand" "(unprintable path)")"
  nl='
'
  if [ -z "$cand" ]; then
    pool_warn "has no location: neither HOME nor XDG_STATE_HOME is set"
  else
    case "$cand" in
      /*) ;;
      *)
        pool_warn "directory must be an absolute path: $shown"
        cand=""
        ;;
    esac
  fi
  case "$cand" in
    */. | */..)
      # The link test asks about the last component, and "." or ".." there
      # resolves through whatever link precedes it.
      pool_warn "directory path must not end in '.' or '..': $shown"
      cand=""
      ;;
    *"$nl"*)
      pool_warn "directory path contains a newline, which lock paths refuse: $shown"
      cand=""
      ;;
  esac
  if [ -n "$cand" ]; then
    if [ ! -L "$cand" ] && [ ! -e "$cand" ]; then
      # Owner-only from the first instant, parents included.
      (umask 077 && mkdir -p "$cand") 2>/dev/null
    fi
    # The numeric owner, the one field ls prints the same on BSD and GNU;
    # stat's flags differ between them. A single known path, so SC2012's
    # filename concern does not apply.
    # shellcheck disable=SC2012
    owner="$(ls -ldn "$cand" 2>/dev/null | awk '{ print $3 }')"
    me="$(id -u 2>/dev/null)"
    if [ -L "$cand" ]; then
      pool_warn "directory is a symbolic link, refused: $shown"
    elif [ ! -d "$cand" ]; then
      pool_warn "directory could not be created: $shown"
    elif [ -z "$owner" ] || [ -z "$me" ] || [ "$owner" != "$me" ]; then
      pool_warn "directory is not owned by the running user, refused: $shown"
    elif [ ! -w "$cand" ] || [ ! -x "$cand" ]; then
      pool_warn "directory is not writable: $shown"
    elif [ ! -r "$self_dir/lock-lib.sh" ]; then
      pool_warn "lock library is missing: $(sanitize_printable "$self_dir/lock-lib.sh" "(unprintable path)")"
    else
      pool_dir="$cand"
    fi
  fi
fi
if [ -n "$pool_dir" ]; then
  export PLANWRIGHT_TEST_POOL_DIR="$pool_dir" PLANWRIGHT_TEST_POOL_SLOTS="$slots"
  pool_field="$slots"
  pool_desc="pool $slots slots"
else
  export PLANWRIGHT_TEST_POOL_DIR="" PLANWRIGHT_TEST_POOL_SLOTS=""
  pool_field=off
  pool_desc="unpooled"
fi

# Load headroom: the suite saturates every core, so latency-sensitive
# watchdogs calibrated for an idle interactive run — spec-graph.sh's 5s
# `dot` bound — fire spuriously mid-suite and flake layout/determinism
# assertions. Grant the whole suite a generous bound; an explicit caller
# value still wins. No test asserts the watchdog's default, so this
# weakens no assertion.
export SPEC_WALKTHROUGH_DOT_TIMEOUT="${SPEC_WALKTHROUGH_DOT_TIMEOUT:-60}"

# Explicit template: a bare `mktemp` default template is not portable to
# BSD mktemp (the house pattern, see scripts/spec-graph.sh).
log_dir="$(mktemp -d "${TMPDIR:-/tmp}/run-tests.XXXXXX")" || exit 2
# A file that made the directory unwritable or unsearchable would otherwise
# leave it behind.
on_exit() {
  reap_dispatch
  [ -L "$log_dir" ] || [ ! -d "$log_dir" ] || chmod u+rwx "$log_dir" 2>/dev/null
  rm -rf "$log_dir"
}
trap on_exit EXIT
trap 'cancel_run 2' INT
trap 'cancel_run 15' TERM
trap 'cancel_run 1' HUP
export PLANWRIGHT_TEST_LOG_DIR="$log_dir"

# The shims exec the core, so every file runs the core built from this tree,
# staged once as a fixture release (tests/lib/hermetic-env.sh arms it). A
# caller that already staged one keeps it.
if [ -z "${PLANWRIGHT_TEST_CORE_RELEASE:-}" ]; then
  if ! /bin/sh "$repo_root/scripts/stage-core-release.sh" "$log_dir/core-release" >"$log_dir/core-release.log" 2>&1; then
    echo "run-tests: the core did not build, so no shim can run: $(tail -n 5 "$log_dir/core-release.log")" >&2
    exit 2
  fi
  mkdir "$log_dir/core-home" || exit 2 # not-a-lock: a fresh per-run directory
  # Installed here: with none installed the registry, lock and rule shims run
  # their shell code, and a suite would pass without the core.
  if ! PLANWRIGHT_CORE_FIXTURE_RELEASE="$log_dir/core-release" PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only \
    PLANWRIGHT_CORE_HOME="$log_dir/core-home" "$repo_root/libexec/planwright" --core-fetch >>"$log_dir/core-release.log" 2>&1; then
    echo "run-tests: the core did not install, so no shim can run: $(tail -n 5 "$log_dir/core-release.log")" >&2
    exit 2
  fi
  export PLANWRIGHT_TEST_CORE_RELEASE="$log_dir/core-release" PLANWRIGHT_TEST_CORE_HOME="$log_dir/core-home"
fi

clock="$(probe_clock)"
export PLANWRIGHT_TEST_CLOCK="$clock"
if [ "$clock" = seconds ]; then
  echo "run-tests: WARNING no sub-second clock available; times are whole seconds" >&2
fi
report="${PLANWRIGHT_TEST_TIMING_REPORT:-$suite_dir/.timing-report.tsv}"

# Queue order: longest expected file first (longest-processing-time
# scheduling). In name order a slow file dispatched near the end ran alone
# while the other jobs sat idle, and that tail decided the suite's wall-clock.
# Expected times come from the committed duration table, kept by
# scripts/refresh-test-durations.sh; a file with no usable row is ranked ahead
# of every timed one, since an unmeasured file placed last could be the tail.
# The table only ever reorders: rows for files the suite lacks are ignored,
# every discovered file is queued exactly once, ties keep name order, and a
# missing or unreadable table is name order, never a failure. `files` keeps
# name order for the summary and report below. The order holds at dispatch;
# when the machine-wide pool has fewer free tickets than this run has jobs,
# waiting workers take tickets as they free up, so it is best effort there
# (CI runs alone, every dispatched worker holding a ticket at once).
tab="$(printf '\t')"
durations="${PLANWRIGHT_TEST_DURATIONS-$repo_root/config/test-durations.tsv}"
# The queue is held as indices into `files` until the end, so the shard split
# below can filter it without matching paths.
qidx=()
i=0
while [ "$i" -lt "${#files[@]}" ]; do
  qidx+=("$i")
  i=$((i + 1))
done
# tdur[idx]: the table's time for a timed file, the shard split's weight.
tdur=()
if [ -n "$durations" ] && [ -f "$durations" ] && [ -r "$durations" ]; then
  # awk's getline reads a file named `-` as standard input.
  case "$durations" in
    /*) durations_path="$durations" ;;
    *) durations_path="./$durations" ;;
  esac
  ranked="$(
    i=0
    for t in "${files[@]}"; do
      printf '%s\t%s\n' "$i" "${t##*/}"
      i=$((i + 1))
    done | RT_DURATIONS="$durations_path" awk -F'\t' '
      BEGIN {
        # Through ENVIRON, never -v, which would expand backslash escapes in
        # the path.
        table = ENVIRON["RT_DURATIONS"]
        while ((getline line < table) > 0) {
          if (line ~ /^#/) continue
          if (split(line, f, "\t") != 2) continue
          if (f[2] !~ /^[0-9]+(\.[0-9]+)?$/ || (f[1] in dur)) continue
          dur[f[1]] = f[2]
        }
        close(table)
      }
      NF == 2 && $1 ~ /^[0-9]+$/ {
        if ($2 in dur) print 1 "\t" dur[$2] "\t" $1
        else print 0 "\t0\t" $1
      }
    ' | LC_ALL=C sort -t "$tab" -k1,1n -k2,2nr -k3,3n
  )"
  qidx=()
  queued=()
  timed=0
  while IFS="$tab" read -r cls dur idx; do
    case "$idx" in
      '' | *[!0-9]*) continue ;;
    esac
    [ "$idx" -lt "${#files[@]}" ] || continue
    [ -z "${queued[idx]:-}" ] || continue
    queued[idx]=1
    qidx+=("$idx")
    if [ "$cls" = 1 ]; then
      timed=$((timed + 1))
      tdur[idx]=$dur
    fi
  done <<EOF
$ranked
EOF
  # A name the awk pass could not key (a tab in it) is untimed, so it still
  # runs, and ahead of the timed files like any other untimed file.
  unkeyed=()
  i=0
  while [ "$i" -lt "${#files[@]}" ]; do
    [ -n "${queued[i]:-}" ] || unkeyed+=("$i")
    i=$((i + 1))
  done
  # Guarded: bash before 4.4 calls an empty array's expansion unbound under -u.
  if [ "${#unkeyed[@]}" -gt 0 ]; then
    if [ "${#qidx[@]}" -gt 0 ]; then
      qidx=("${unkeyed[@]}" "${qidx[@]}")
    else
      qidx=("${unkeyed[@]}")
    fi
  fi
  order_desc="slowest-first ($timed of ${#files[@]} files timed by $(sanitize_printable "$durations" "(unprintable path)"); untimed files first)"
elif [ -n "$durations" ]; then
  order_desc="name order (no readable duration table at $(sanitize_printable "$durations" "(unprintable path)"))"
else
  order_desc="name order (duration table disabled)"
fi

if [ "$plan" -eq 1 ]; then
  budget_file="${PLANWRIGHT_TEST_BUDGET:-$repo_root/config/test-time-budget.yml}"
  [ -f "$budget_file" ] && [ -r "$budget_file" ] \
    || {
      echo "run-tests: --plan-shards: budget file not readable: $(sanitize_printable "$budget_file" "(unprintable path)")" >&2
      exit 2
    }
  par=$jobs
  [ "$slots" -ge "$par" ] || par=$slots
  i=0
  while [ "$i" -lt "${#files[@]}" ]; do
    printf '%s\n' "${tdur[i]:-}"
    i=$((i + 1))
  done | RT_BUDGET="$budget_file" LC_ALL=C awk -v par="$par" '
    BEGIN {
      budget = ENVIRON["RT_BUDGET"]
      while ((getline line < budget) > 0) {
        if (line !~ /^(shard_target_seconds|shard_count_max):/) continue
        k = line; sub(/:.*/, "", k)
        v = line; sub(/^[^:]*:[ \t]*/, "", v); sub(/[ \t]*(#.*)?$/, "", v)
        if (k in cfg) { print "run-tests: --plan-shards: " k " is set twice" > "/dev/stderr"; bad = 1 }
        cfg[k] = v
      }
      close(budget)
      if (cfg["shard_target_seconds"] !~ /^[0-9]+(\.[0-9]+)?$/ || cfg["shard_target_seconds"] + 0 <= 0) {
        print "run-tests: --plan-shards: shard_target_seconds is missing or not a positive number" > "/dev/stderr"; bad = 1
      }
      if (cfg["shard_count_max"] !~ /^[1-9][0-9]?$/) {
        print "run-tests: --plan-shards: shard_count_max is missing or not a whole number from 1 to 99" > "/dev/stderr"; bad = 1
      }
      if (bad) exit 2
    }
    { n++; if ($1 != "") { sum += $1; cnt++ } }
    END {
      if (bad) exit 2
      mean = cnt ? sum / cnt : 1
      predicted = sum + (n - cnt) * mean
      target = cfg["shard_target_seconds"] + 0
      max = cfg["shard_count_max"] + 0
      want = predicted / (par * target)
      shards = int(want)
      if (shards < want) shards++
      if (shards < 1) shards = 1
      capped = (shards > max)
      if (capped) shards = max
      printf "run-tests: predicted %.0fs of file time over %d files (%d untimed, each weighed at the mean %.1fs) on %d parallel jobs; target %ss per shard -> %d shard(s)%s\n", \
        predicted, n, n - cnt, mean, par, cfg["shard_target_seconds"], shards, \
        (capped ? ", capped at shard_count_max: each shard will run past its target" : "") > "/dev/stderr"
      out = "["
      for (s = 1; s <= shards; s++) out = out (s > 1 ? "," : "") s
      print out "]"
    }
  '
  exit
fi

# The shard split (see the header): weights sorted longest first, ties by
# name in the C locale (glob order follows the runner's collation, which two
# jobs need not share), each placed on the least-loaded shard, ties to the
# lower one.
all_files=("${files[@]}")
total=${#files[@]}
scope_desc="$total files"
shard_field=""
member=()
if [ -n "$shard_i" ]; then
  newline='
'
  # Every file must be placed, the last line counting them: a stage that
  # fails or dies partway would otherwise leave a shard running a subset and
  # passing.
  split_ok=1
  picked="$(
    set -o pipefail
    i=0
    while [ "$i" -lt "$total" ]; do
      # The sort key is the name with any tab or newline flattened, so the
      # line stays three fields.
      key="${files[$i]##*/}"
      key="${key//$tab/ }"
      key="${key//$newline/ }"
      printf '%s\t%s\t%s\n' "$i" "${tdur[i]:-}" "$key"
      i=$((i + 1))
    done | LC_ALL=C awk -F'\t' '
      { idx[NR] = $1; d[NR] = $2; key[NR] = $3; if ($2 != "") { sum += $2; cnt++ } }
      END {
        mean = cnt ? sum / cnt : 1
        for (k = 1; k <= NR; k++) printf "%.6f\t%s\t%s\n", (d[k] == "" ? mean : d[k]), key[k], idx[k]
      }
    ' | LC_ALL=C sort -t "$tab" -k1,1nr -k2,2 -k3,3n | LC_ALL=C awk -F'\t' -v n="$shard_n" -v want="$shard_i" '
      BEGIN { for (s = 1; s <= n; s++) load[s] = 0 }
      {
        best = 1
        for (s = 2; s <= n; s++) if (load[s] < load[best]) best = s
        load[best] += $1
        if (best == want) print $3
      }
      END { print "placed\t" NR }
    '
  )" || split_ok=0
  placed=""
  while IFS= read -r idx; do
    case "$idx" in
      placed"$tab"*) placed=${idx#placed"$tab"} ;;
      '' | *[!0-9]*) continue ;;
      *) member[idx]=1 ;;
    esac
  done <<EOF
$picked
EOF
  if [ "$split_ok" -ne 1 ] || [ "$placed" != "$total" ]; then
    echo "run-tests: could not compute shard $shard_i/$shard_n of $total files (placed: ${placed:-none})" >&2
    exit 2
  fi
  sfiles=()
  i=0
  while [ "$i" -lt "$total" ]; do
    [ -z "${member[i]:-}" ] || sfiles+=("${files[$i]}")
    i=$((i + 1))
  done
  sq=()
  for i in "${qidx[@]}"; do
    [ -z "${member[i]:-}" ] || sq+=("$i")
  done
  if [ "${#sfiles[@]}" -gt 0 ]; then
    files=("${sfiles[@]}")
    qidx=("${sq[@]}")
  else
    files=()
    qidx=()
  fi
  scope_desc="shard $shard_i/$shard_n: ${#files[@]} of $total files"
  shard_field="${tab}shard=$shard_i/$shard_n"
fi
queue=()
for i in ${qidx[@]+"${qidx[@]}"}; do
  queue+=("${all_files[$i]}")
done

# Per-file deadline (see the header). Nine digits keeps the worker's
# millisecond arithmetic far from overflow, and is already decades.
deadline_default=900
deadline=$deadline_default
if [ -n "${PLANWRIGHT_TEST_FILE_DEADLINE+set}" ]; then
  case "$PLANWRIGHT_TEST_FILE_DEADLINE" in
    '' | *[!0-9]* | ??????????*) deadline=0 ;;
    *) deadline=$((10#$PLANWRIGHT_TEST_FILE_DEADLINE)) ;;
  esac
  if [ "$deadline" -lt 1 ]; then
    echo "run-tests: WARNING PLANWRIGHT_TEST_FILE_DEADLINE is not a positive whole number of seconds ($(sanitize_printable "$PLANWRIGHT_TEST_FILE_DEADLINE" "(empty or unprintable)")); using the default of $deadline_default" >&2
    deadline=$deadline_default
  fi
fi
# Probed by running it: a timeout that refuses -k (an old busybox) is no
# bound the workers can use.
deadline_tool=""
for tool_name in timeout gtimeout; do
  tool_path="$(command -v "$tool_name" 2>/dev/null)" || continue
  if "$tool_path" -k 1 5 true >/dev/null 2>&1; then
    deadline_tool=$tool_path
    break
  fi
done
# Neither found: the sh bounder beside the runner, which takes timeout's
# arguments and exit contract.
if [ -z "$deadline_tool" ] && [ -x "$self_dir/bounded-run.sh" ] \
  && "$self_dir/bounded-run.sh" -k 1 5 true >/dev/null 2>&1; then
  deadline_tool="$self_dir/bounded-run.sh"
fi
if [ -n "$deadline_tool" ]; then
  deadline_desc="deadline ${deadline}s per file"
else
  # Worded so scripts/classify-ci-failure.sh does not read a bare "timeout"
  # in it as a network failure.
  echo "run-tests: WARNING no usable timeout(1) or gtimeout (none installed, or none taking -k, and no bounded-run.sh beside the runner); test files run with no per-file deadline" >&2
  deadline_desc="no per-file deadline"
fi
# GNU env (env, or genv beside Homebrew's gtimeout), for a bounded file's
# default INT and QUIT where the worker's bash cannot reset them.
deadline_env=""
for env_name in env genv; do
  env_path="$(command -v "$env_name" 2>/dev/null)" || continue
  if "$env_path" --default-signal=INT,QUIT true >/dev/null 2>&1; then
    deadline_env=$env_path
    break
  fi
done
export PLANWRIGHT_TEST_BOUND_SECONDS="$deadline" PLANWRIGHT_TEST_BOUND_TOOL="$deadline_tool" \
  PLANWRIGHT_TEST_BOUND_ENV="$deadline_env"

# Probe for a working `xargs -P` before relying on it; degrade to the
# serial loop when it is absent or explicitly disabled.
parallel=1
if [ "${PLANWRIGHT_TEST_FORCE_SERIAL:-0}" = "1" ]; then
  parallel=0
elif ! printf 'x\0' | xargs -0 -n 1 -P 2 true >/dev/null 2>&1; then
  parallel=0
fi

# A non-zero dispatcher exit (xargs aborting on a signal-killed worker, a
# failed exec) is a gate failure in its own right; the reconciliation
# below then names the files that never produced a verdict.
dispatch_failed=0
suite_started="$(now_ms)"
if [ "$parallel" -eq 1 ]; then
  mode=parallel
  echo "run-tests: $scope_desc, $jobs jobs, $pool_desc, $deadline_desc"
  echo "run-tests: queue $order_desc"
  # A shard can be empty when it outnumbers the files, and xargs would still
  # run its command once on no input.
  if [ "${#queue[@]}" -gt 0 ]; then
    printf '%s\0' "${queue[@]}" >"$log_dir/.queue" || {
      echo "run-tests: cannot write the queue under the scratch directory $(sanitize_printable "$log_dir" "(unprintable path)")" >&2
      exit 2
    }
    # In the background, so a trapped signal is acted on at once rather than
    # once xargs ends; its stdin is the queue file, where it was a pipe.
    # The group's 2>/dev/null only silences job-control noise: the dispatcher
    # gets the run's own stderr back through fd 3.
    {
      (
        exec ${reset_cmd[@]+"${reset_cmd[@]}"} \
          xargs -0 -n 1 -P "$jobs" /bin/bash "$self" --run-one <"$log_dir/.queue"
      ) 2>&3 3>&- &
    } 3>&2 2>/dev/null
    dispatch_pid=$!
    wait "$dispatch_pid" || dispatch_failed=1
    dispatch_pid=""
  fi
else
  mode=serial
  echo "run-tests: $scope_desc, serial (no parallel primitive), $pool_desc, $deadline_desc"
  echo "run-tests: queue $order_desc"
  for t in ${queue[@]+"${queue[@]}"}; do
    {
      (
        exec ${reset_cmd[@]+"${reset_cmd[@]}"} /bin/bash "$self" --run-one "$t"
      ) 2>&3 3>&- &
    } 3>&2 2>/dev/null
    dispatch_pid=$!
    wait "$dispatch_pid" || dispatch_failed=1
    dispatch_pid=""
  done
fi
suite_finished="$(now_ms)"

# Checked before any verdict is read: with the scratch directory broken, the
# missing markers say nothing about the test files.
if scratch_fault "$log_dir"; then
  echo "run-tests: the runner's scratch directory $(sanitize_printable "$log_dir" "(unprintable path)") $scratch_cause mid-run; files not yet started were skipped and no verdict is recorded (an environment error, not a test failure)" >&2
  exit 2
fi

# A worker whose ticket the lock library refused ran its file unpooled and
# left the cause behind; one warning covers them all.
unpooled=0
pool_cause=""
for t in ${files[@]+"${files[@]}"}; do
  name="${t##*/}"
  if [ -s "$log_dir/$name.poolerr" ]; then
    unpooled=$((unpooled + 1))
    [ -n "$pool_cause" ] || IFS= read -r pool_cause <"$log_dir/$name.poolerr"
  fi
done
if [ "$unpooled" -gt 0 ]; then
  echo "run-tests: WARNING test pool refused a ticket ($(sanitize_printable "$pool_cause" "(unprintable)")); $unpooled file(s) ran unpooled" >&2
fi

# Summary with positive accounting: every input file must have produced a
# verdict marker. A .fail names a real test failure (log replayed); a file
# with neither marker never completed — its worker died or was never
# dispatched — and marker absence must count as failure, never success.
# The timing report is aggregated from the per-worker records only now,
# after the pool has drained, so no two writers ever touch it. A file with a
# verdict marker but no record is a hole the budget gate would fail closed
# on; naming it here is the honest half of that contract.
# Staged beside its destination under an explicit mktemp template (a
# predictable name would be a symlink target for anyone sharing the
# directory), then moved into place in one step.
report_tmp="$(mktemp "$report.XXXXXX" 2>/dev/null)" || report_tmp=""
if [ -n "$report_tmp" ]; then
  printf 'planwright-test-timing\t2\tclock=%s\tmode=%s\tjobs=%s\tpool=%s%s\n' "$clock" "$mode" "$jobs" "$pool_field" "$shard_field" >"$report_tmp" \
    || report_tmp=""
fi

fails=0
for t in ${files[@]+"${files[@]}"}; do
  name="${t##*/}"
  if [ -e "$log_dir/$name.fail" ]; then
    fails=$((fails + 1))
    echo ""
    echo "=== FAIL: $name ==="
    cat "$log_dir/$name.log" 2>/dev/null || echo "(no captured log)"
    # A file refused before it ran has no timing to account for.
    [ ! -e "$log_dir/$name.norun" ] || continue
  elif [ ! -e "$log_dir/$name.done" ]; then
    fails=$((fails + 1))
    echo ""
    echo "=== FAIL: $name (never completed: worker died or was not dispatched) ==="
    cat "$log_dir/$name.log" 2>/dev/null || echo "(no captured log)"
    continue
  fi
  if [ -s "$log_dir/$name.time" ]; then
    if [ -n "$report_tmp" ]; then
      IFS="$(printf '\t')" read -r elapsed waited <"$log_dir/$name.time"
      printf 'file\t%s\t%s\t%s\n' "$name" "$elapsed" "$waited" >>"$report_tmp"
    fi
  else
    fails=$((fails + 1))
    echo ""
    echo "=== FAIL: $name (verdict recorded but no timing entry: the clock could not be read) ==="
  fi
done

report_failed=0
if [ -n "$report_tmp" ] && [ -n "$suite_started" ] && [ -n "$suite_finished" ]; then
  printf 'suite\twall\t%s\n' "$(ms_to_seconds $((suite_finished - suite_started)))" >>"$report_tmp"
fi
if [ -z "$report_tmp" ] || ! mv -f "$report_tmp" "$report" 2>/dev/null; then
  rm -f "$report_tmp"
  echo "run-tests: could not persist the timing report at $report" >&2
  report_failed=1
fi

if [ "$fails" -gt 0 ]; then
  echo ""
  echo "run-tests: $fails of ${#files[@]} test file(s) failed" >&2
  exit 1
fi
if [ "$dispatch_failed" -ne 0 ]; then
  echo "run-tests: dispatcher exited non-zero with no per-file failure recorded" >&2
  exit 1
fi
if [ "$report_failed" -ne 0 ]; then
  exit 2
fi
echo "run-tests: all ${#files[@]} test files passed${shard_i:+ (shard $shard_i/$shard_n)}"
