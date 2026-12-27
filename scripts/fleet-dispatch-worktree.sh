#!/bin/sh
# fleet-dispatch-worktree.sh — the tmux-backend dispatch primitive that produces
# a worker worktree on the canonical D-36 branch `planwright/<spec>/task-<id>`
# (or, on its flight arm, a visual flight's `planwright/flight/<flight-id>`)
# DETERMINISTICALLY at launch, with no manual post-launch `git branch -m` rename
# (fleet-hardening Task 10; D-7 amended 2026-07-20; REQ-B1.4, and REQ-C1.1 /
# REQ-C1.2 / REQ-E1.3 for the tower-guard interaction).
#
# Mechanism, in two steps (D-7):
#   1. CREATE the worktree with a SINGLE
#        git worktree add -b planwright/<spec>/task-<id> \
#          .claude/worktrees/<suffix> <base>
#      (the flight arm: `-b planwright/flight/<flight-id>` into
#      `.claude/worktrees/flight-<flight-id>`)
#      call — the narrow, documented never-shell-`git worktree` exception scoped
#      to THIS one dispatch primitive (D-7). `<base>` is the freshly-fetched
#      `origin/main` (never stale local `main` or the tower's HEAD — the
#      fetch-before-act discipline of D-9, via scripts/dispatch-fetch.sh);
#      `<suffix>` is a DETERMINISTIC function of (spec, task-id):
#      `<spec>-task-<id>`. The spec segment is what keeps it unique —
#      `.claude/worktrees/` is one flat namespace, so the bare `task-<id>` form
#      collided between any two specs sharing a task number (`attach` also
#      takes a flight's `flight-<flight-id>` suffix);
#      and `<spec>` / `<id>` / `<suffix>` are VALIDATED against the D-36 grammar
#      BEFORE interpolation and passed to git as ARGV (never spliced into a shell
#      string), so no shell metacharacter or `..` path-traversal can reach the
#      command.
#   2. LAUNCH: create the worker's DETACHED classic tmux session in the
#      already-placed worktree, in one tmux invocation that also turns
#      remain-on-exit off for its window:
#        tmux new-session -d -s <session> -c <physical worktree> \
#          -P -F '#{window_id} <server> #{session_name}:#{window_name}' \
#          -n <session> -- fleet-dispatch-env.sh \
#          <wrapper options> <absolute claude> --name <handle> \
#          --settings <root>/config/worker-settings.json <launch args> \
#          [-- <prompt>] ';' set-window-option -t '=<session>:' remain-on-exit off
#      and return once the session exists, never waiting on the worker and
#      never moving a tmux client. The launch runs ONLY if step 1 exited zero.
#      The worker runs THROUGH scripts/fleet-dispatch-env.sh inside the
#      session, so the ghost-text pin, the dispatcher's root and fleet home,
#      the worker identity, the messaging inbound layer
#      (PLANWRIGHT_MESSAGING_INBOUND=accept, read beside the --settings
#      profile), a per-launch token, and the spec root outside the
#      work repository its guard admits as a write zone (worker-spec-root.sh)
#      reach the worker itself whatever the tmux server's environment holds. The registry record is
#      written once, after the session exists (even when new-session itself
#      failed or hung), its death handle the session name and window id
#      new-session printed, or none when that output does not parse; never a
#      pane-path match. Then CONFIRM: wait, bounded, for the worker's own
#      SessionStart hook to record this launch's token in the attention store
#      (started), or for tmux to say the session is gone (failed-at-startup);
#      a wait that ends on neither is started-unconfirmed, which every caller
#      treats as placed.
#
# Launch safety, all checked before any durable side effect (worktree, branch,
# dispatch marker, registry record) unless named otherwise:
#   - the physical worktree path is on the path charset [A-Za-z0-9._/@+-] and
#     the session name on [A-Za-z0-9_@-], alphanumeric first, at most 128
#     bytes: tmux format-expands both, and an allowlist does not depend on
#     knowing which bytes a given tmux version expands;
#   - `claude` resolves to an absolute executable file and `tmux` resolves;
#   - no live session already holds the session name;
#   - the env wrapper's --check accepts the launch options;
#   - no launch word ends in `;`, which tmux would read as a command separator;
#   - immediately before new-session, the start directory still exists and is
#     exactly <physical repo root>/.claude/worktrees/<suffix>; tmux would
#     otherwise start the pane in its fallback directory without a word.
# The session name is `<base>-<hash6>_<suffix'>`: <base> the primary
# checkout's physical basename with bytes outside [A-Za-z0-9@-] written `-`,
# leading non-alphanumerics dropped (`repo` if none remain), at most 32 bytes;
# <hash6> the first six of the eight zero-padded hex digits of the cksum CRC of
# its physical path; <suffix'> the suffix with `.` written `_`, as tmux would.
# A new-session that loses a race for the name touches nothing the winner
# owns; any other failure after the create undoes only what this run created.
#
# Splitting create-then-launch makes the exact D-36 branch name a guaranteed
# OUTPUT rather than a rename an operator must remember: the mangled
# `worktree-<suffix>` name an operator's hand-launch of the native launcher
# (`claude --worktree <suffix>`) would produce is never this primitive's
# output, so the tasks-PR-sync hook can always map the
# branch back to its task (a merged task never reads as unmerged).
#
# Collision / orphan reconcile (D-7). `<suffix>` and the branch are deterministic
# per task, so a concurrent or repeat dispatch collides. Detection RELIES on
# `git worktree add -b`'s own atomic non-zero exit (git locks the worktrees admin
# dir; `-b` refuses an existing branch) — never a check-then-create pre-check,
# which would race (TOCTOU). On that failure the primitive RECONCILES rather than
# blindly aborting, distinguishing in-flight from stale via this bundle's
# liveness signals (the dispatch marker scripts/orchestrate-marker.sh writes, and
# a live tmux session under the launch's session name or, while workers started
# by the prior launcher (`claude --worktree`) may still run, under that launcher's
# `<repo-basename'>_worktree-<suffix'>` spelling — not a new source of truth; a
# probe that tmux does not answer with a definite "no such session" (a server
# error, a timeout, or a name outside the session charset, never sent) reads
# as live):
#   - LIVE dispatch in flight  -> abort as already-in-flight (exit 3). On the
#     flight arm a registered flight worktree is in flight whatever its
#     session says, so it aborts the same way and is never GC'd below. A
#     worktree list that cannot be read counts as registered, so no removal
#     below acts on a worktree it could not see.
#   - STALE / orphaned branch or worktree with no live session (a prior create
#     that died before its launch, or a finished task whose branch outlived its
#     worktree) -> GC-adopt: remove the leftover worktree checkout; adopt the
#     existing branch when it carries work (place a fresh worktree on it), or
#     roll it back (delete the just-made branch) when it is a bare partial
#     create; then proceed, so a crash does not wedge a task as
#     already-in-flight once tmux can answer (a probe it cannot answer holds
#     the task until it can, which is the safe direction). A leftover EMPTY
#     `.claude/worktrees/<suffix>` dir (which `git worktree add` would
#     otherwise SILENTLY create into) is cleaned, not silently reused.
#   - Branch CHECKED OUT ELSEWHERE (under a registered worktree at some other
#     path: the pre-`<spec>-task-<id>` flat `task-<id>` layout, or a checkout
#     made by hand) -> stop with exit 6 naming that path. It is neither a
#     partial create nor an adoptable orphan: git refuses to check a branch out
#     twice and refuses to delete a checked-out branch, so the GC arms above
#     cannot act on it and would only misreport a roll-back that never ran.
#     Nothing is touched; the message carries the `git worktree move` that
#     brings the checkout to the path this primitive expects. A live session
#     under the old path's name still reads as in-flight (exit 3).
#
# Exception scope (D-7). The `git worktree add` shell-out is confined to THIS
# primitive, its task and flight arms alike (scripts/flight-dispatch.sh places
# a flight through the flight arm rather than shelling out itself): a guard over
# the bundle's dispatch/tower sources (tests/test-fleet-dispatch-worktree.sh)
# asserts no other bundle worktree-creation path shells out to `git worktree`.
# The tower runs this primitive as a planwright script by resolved literal path
# (worker/tower-command-guard `is_repo_script` allowance),
# so the inner `git worktree add` is never a separate PreToolUse Bash string
# exposed to the stochastic auto-mode classifier; the tower deny floor
# (config/tower-settings.json) additionally names the dangerous `git worktree`
# forms (default-branch / detach / `--force`) as defense-in-depth.
#
# No model/API call anywhere in the branch-naming decision path (REQ-E1.3): the
# whole path is deterministic string logic + git plumbing.
#
# Usage (<spec> is the bare identifier or its `specs/<spec>` alias, with or
# without one trailing slash; scripts/spec-id-lib.sh):
#   fleet-dispatch-worktree.sh dispatch <spec> <id> [--brief <abs-file>] \
#       [--backend tmux] [--repo-root <dir>] \
#       [--launch-only | --attach-dry-run | --no-attach] \
#       [-- <extra launch args>...]
#       Validate, fetch `<base>`, reconcile, `git worktree add -b`, wire the
#       hook backstop, launch, then confirm. The report is `dispatch<TAB><key><TAB><value>` lines (branch,
#       worktree, base), `launch` lines (session, window, handle, since,
#       token), and `confirm` lines (outcome, session, handle, reason).
#       Its exit status is the launch outcome (0, 14, or 16 below), never
#       the worker's own.
#       --repo-root      the primary checkout (default: resolve-root.sh repo --primary).
#       --backend tmux   the caller asserts tmux was picked where the
#                        unattended resolution cannot see it (an explicit
#                        /orchestrate --backend tmux, or the tmux-context ask
#                        answered yes). Not a safety gate: never the
#                        remedy for an exit 17.
#                        Without it a task launch (live or --launch-only, not
#                        --attach-dry-run) first resolves the spec's backend
#                        (resolve-dispatch-backend.sh, unattended) and refuses
#                        with exit 17 unless it is tmux. Any other value, or
#                        the flag on the flight arm, is a usage error.
#       --launch-only    launch and report, without the confirm step, for a
#                        caller that releases a lock before confirming (the
#                        flight dispatch); exit 0 once the session exists.
#       --attach-dry-run create for real, but PRINT the launch plan instead of
#                        launching (no `claude` exec, no model/API call).
#       --no-attach      create-only (execution-backends Task 3): the full
#                        create machinery with no worker launched and no plan,
#                        printing the dispatch record only — for a backend
#                        that launches its own worker into the created worktree
#                        (the headless-oneshot rung, fleet-dispatch-headless.sh).
#                        Launches no worker, so it takes no post-`--` launch
#                        args (refused, not dropped), and the tmux rung's
#                        charset does not apply to it.
#       --brief          the task brief (scripts/fleet-task-brief.sh render)
#                        the launch hands the worker, under the flight arm's
#                        confinement below with the unit's own
#                        `<fleet-home>/tasks/<spec>/<id>/brief.md` the only
#                        path accepted, every directory from the fleet home
#                        down private to the user.
#       Everything after `--` is passed through to the `claude` launch argv.
#   fleet-dispatch-worktree.sh dispatch --flight <flight-id> [--brief <abs-file>] \
#       [--repo-root <dir>] [--launch-only | --attach-dry-run | --no-attach] \
#       [-- <extra launch args>...]
#       The same create-then-launch for a visual flight (tower-front-door D-11):
#       branch `planwright/flight/<flight-id>`, worktree `flight-<flight-id>`,
#       no spec bundle and no dispatch marker. A collision on a registered
#       flight worktree aborts as already-in-flight whatever its tmux session
#       says (a print-rung worker has none); only an unregistered remnant is
#       reconciled.
#       --brief          the worker brief the launch hands the worker, as the
#                        one prompt `Read <abs-file> and follow it exactly.`
#                        after `--` (the path, never the content, rides argv).
#                        Only the flight's own `<fleet-home>/flights/<flight-id>/
#                        brief.md` is accepted, after canonicalization, on the
#                        path charset `[A-Za-z0-9._/@+-]`, non-empty, with the
#                        fleet home, its flights directory, and the brief's
#                        own directory private to the user; an empty
#                        `--brief` is refused, and so are `--continue` and
#                        `--resume` beside it.
#       --relaunch       start a new worker in the flight's worktree as it
#                        already stands, for the crash policy's relaunch of a
#                        dead worker: no fetch, no create, no reconcile, and
#                        nothing a failed launch could undo. It needs --brief
#                        and a launch (refused beside --no-attach or
#                        --attach-dry-run), and the flight's branch checked out
#                        at its placed worktree (exit 15 otherwise); a session
#                        still holding the worker's name refuses it as
#                        already-in-flight (exit 3), as any launch is. The new
#                        worker is registered like a dispatched one.
#   fleet-dispatch-worktree.sh attach <suffix> --dry-run [--brief <abs-file>] [-- <extra>...]
#       Print the launch plan for `<repo>/.claude/worktrees/<suffix>` (no
#       exec). A live standalone attach is refused (exit 2): the only live
#       launch is the dispatch arm's, after its path-escape guard. --brief
#       takes a flight's brief, as the dispatch arm does and under the same
#       confinement; the suffix must be `flight-<flight-id>`.
#   fleet-dispatch-worktree.sh confirm --session <name> --handle <handle> \
#       [--since <epoch|unknown>] [--token <hex>]
#       The confirm step a --launch-only caller runs once it has released its
#       lock, given the launch's report values. It polls every
#       CONFIRM_INTERVAL seconds for up to CONFIRM_CAP (defined below); a
#       missing token or an unknown start time can never confirm. It clears
#       no marker (a flight has none); the caller names its own cleanup on
#       failed-at-startup.
#   fleet-dispatch-worktree.sh check-session-name <name>
#       Exit 0 when <name> is on the session-name charset, 10 otherwise.
#
# Exit codes:
#   0  success: the plan printed, the create-only record printed, (with
#      --launch-only) the session created, or started: the worker confirmed
#      its startup.
#   2  usage / invalid input (fail closed — a malformed or hostile token is
#      never interpolated), a launch word ending in `;`, a live standalone
#      attach, or (any subcommand) a broken install missing spec-id-lib.sh.
#   3  already-in-flight: a LIVE concurrent/repeat dispatch, a live session
#      already holding the session name (or a probe tmux could not answer), a
#      new-session that lost the race for it (nothing touched), a registered
#      flight worktree, or on the flight arm a worktree list that cannot be
#      read (the intended collision guard).
#   4  cannot resolve a fresh `<base>`: the remote is present but the fetch
#      failed after retries (stale ref) — the dispatch must not proceed on a
#      stale base.
#   5  create failed for a non-reconcilable reason (fs/lock/internal error), or
#      the path-escape guard refused a symlinked or uncontained worktree root.
#   6  the branch is checked out under another registered worktree path and
#      no live session holds it: nothing was changed; the message names the
#      path and the `git worktree move` that resolves it.
#   7  `claude` does not resolve to an absolute path of an executable file.
#   8  `tmux` does not resolve to an absolute path of an executable file.
#   9  the physical worktree path is outside the path charset; this checkout
#      cannot use the tmux rung (the other rungs are unaffected).
#   10 the session name is outside the session-name charset or over 128 bytes,
#      or cannot be computed for this checkout.
#   11 the start directory is missing or is not the placed worktree; this
#      run's creations are undone.
#   12 the env wrapper is not executable or its --check refused the launch
#      options, a launch token could not be minted, the dispatcher's
#      planwright root or fleet home could not be resolved, the worker
#      settings profile under that root cannot be read (named on stderr; a
#      dry run is refused the same way), or the worktree yields no worker
#      handle or scope to name the session and export as its identity.
#   13 new-session failed for a reason other than a lost race, or did not
#      return within the tmux call bound, and no session can be confirmed to
#      hold the name; or the launch could not get a scratch directory. This
#      run's creations are undone unless a session may run in the worktree,
#      and an undo step that fails is named. (A failed or hung new-session
#      whose session does exist is placed: reported, registered, and
#      confirmed like any launch.)
#   14 started-unconfirmed: the session was created and no startup
#      confirmation arrived within the wait, or tmux or the attention store
#      could not be read. The worker is placed; never re-dispatch over it.
#   15 --relaunch found no worktree of the flight's branch at its placed path;
#      nothing was created.
#   16 failed-at-startup: tmux answered that the worker's session is gone
#      and no confirmation had arrived. The dispatch clears the marker it
#      set; the worktree and branch stay for a retry to adopt.
#   17 the task launch was refused before anything was placed: the spec
#      resolves to a backend other than tmux (the message names it and the
#      rung to use instead), or its backend did not resolve (the message
#      relays the resolver's diagnostics and exit status).
#
# Every tmux call (the liveness probes and new-session) is ended after
# PLANWRIGHT_DISPATCH_TMUX_TIMEOUT seconds (default 10, 1-999, no leading
# zero), so a wedged tmux server cannot hold the launch or a caller's lock
# for more than about three bounds, nor the confirm step for more than one
# bound past its cap. A probe reads as not live only on tmux's
# own answer that the session is absent ("can't find session", "no server running", or no
# socket to connect to); a timeout, any other error, or a PATH-relative tmux
# reads as live.
#
# Portable POSIX sh (bash 3.2 / BSD compatible): no eval, no bashisms, input
# treated as data only.
# set -uf: pathname expansion disabled (the dispatch-path house convention —
# dispatch-fetch.sh / orchestrate-marker.sh / fleet-worktree-track.sh), so a
# stray glob metacharacter is never expanded even though every expansion below
# is already quoted and grammar-validated.
set -uf

LC_ALL=C
export LC_ALL
unset CDPATH

script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
# Guarded source with an inline fallback, matching dispatch-fetch.sh: a missing
# echo-safety.sh must not turn every sanitize_printable on an error path into a
# "command not found" (set -e is unset, so the source would not otherwise abort).
if [ -f "$script_dir/echo-safety.sh" ] && [ -r "$script_dir/echo-safety.sh" ]; then
  # shellcheck source=scripts/echo-safety.sh
  . "$script_dir/echo-safety.sh"
else
  sanitize_printable() {
    printf '%s' "$1" | tr -d '\000-\037\177\200-\237'
  }
fi

# Unlike echo-safety.sh the mapper has no fallback, so a missing copy is a
# broken install, refused with exit 2: a failed `.` ends the shell with a
# status of the shell's choosing (1 under bash's sh), which this script's exit
# codes give another meaning or none.
if [ -r "$script_dir/spec-id-lib.sh" ]; then
  # shellcheck source=scripts/spec-id-lib.sh
  . "$script_dir/spec-id-lib.sh"
else
  printf '%s\n' "fleet-dispatch-worktree: broken install: $(sanitize_printable "$script_dir")/spec-id-lib.sh is missing or not readable" >&2
  exit 2
fi
if [ -r "$script_dir/tmux-identity-lib.sh" ]; then
  # shellcheck source=scripts/tmux-identity-lib.sh
  . "$script_dir/tmux-identity-lib.sh"
else
  printf '%s\n' "fleet-dispatch-worktree: broken install: $(sanitize_printable "$script_dir")/tmux-identity-lib.sh is missing or not readable" >&2
  exit 2
fi

FETCH="$script_dir/dispatch-fetch.sh"
ENVWRAP="$script_dir/fleet-dispatch-env.sh"
LAUNCH_SPEC_ROOT=""
LAUNCH_RECORD=""
LAUNCH_TMPDIR=""
MARKER="$script_dir/orchestrate-marker.sh"
TRACK="$script_dir/fleet-worktree-track.sh"
WIRE="$script_dir/wire-githooks.sh"
FLEET_STATE="$script_dir/fleet-state.sh"

# How recent an orchestrate-marker must be to count as a LIVE dispatch when no
# tmux session is present. A marker older than this (a crashed dispatch that
# never cleared its marker) is treated as stale and reconciled, so a crash never
# wedges a task. Overridable for tests.
LIVENESS_TTL="${PLANWRIGHT_DISPATCH_LIVENESS_TTL:-900}"
# A non-numeric override must not make the age comparison error and degrade
# toward the unsafe (treat-live-as-stale) direction — fall back to the default.
case $LIVENESS_TTL in
  '' | *[!0-9]*) LIVENESS_TTL=900 ;;
esac

warn() {
  # Untrusted values are sanitized before they reach stderr.
  printf '%s\n' "fleet-dispatch-worktree: $(sanitize_printable "$1")" >&2
}

usage() {
  cat >&2 <<'EOF'
usage: fleet-dispatch-worktree.sh dispatch <spec> <id> [--brief <abs-file>] [--backend tmux] [--repo-root <dir>] [--launch-only | --attach-dry-run | --no-attach] [-- <extra launch args>...]
       fleet-dispatch-worktree.sh dispatch --flight <flight-id> [--brief <abs-file>] [--relaunch] [--repo-root <dir>] [--launch-only | --attach-dry-run | --no-attach] [-- <extra launch args>...]
       fleet-dispatch-worktree.sh attach <suffix> --dry-run [--brief <abs-file>] [-- <extra launch args>...]
       fleet-dispatch-worktree.sh confirm --session <name> --handle <handle> [--since <epoch|unknown>] [--token <hex>]
       fleet-dispatch-worktree.sh check-session-name <name>
EOF
  exit 2
}

REGISTER="$script_dir/fleet-register.sh"
TAB=$(printf '\t')

# The one prompt a brief launch hands its worker (dispatch --brief); empty for
# every other launch.
ATTACH_PROMPT=''

# --- Session names --------------------------------------------------------
# SESSION_PREFIX and PRIOR_BASE are set by init_session_names from the primary
# checkout; every name below derives from them.
SESSION_PREFIX=''
PRIOR_BASE=''

# valid_session_name <name> — the session-name charset: the registry's tmux
# token grammar without `.`, which tmux rewrites, so every name the launch
# creates is also a valid death handle.
valid_session_name() {
  case $1 in
    '' | [!A-Za-z0-9]* | *[!A-Za-z0-9_@-]*) return 1 ;;
  esac
  [ "${#1}" -le 128 ]
}

# valid_launch_path <path> — the path charset the start directory handed to tmux must
# hold to, since tmux format-expands a start directory.
valid_launch_path() {
  case $1 in
    /*) ;;
    *) return 1 ;;
  esac
  case $1 in
    *[!A-Za-z0-9._/@+-]*) return 1 ;;
  esac
  return 0
}

# init_session_names <primary-physical> — the checkout's name prefix
# `<base>-<hash6>` and the prior launcher's basename spelling. The hash keeps
# two clones with one directory name apart; it is disambiguation, not
# security, and two checkouts colliding on it fail closed as a live name.
init_session_names() {
  isn_base=$(printf '%s' "${1##*/}" | tr -c 'A-Za-z0-9@-' '-' | sed 's/^[^A-Za-z0-9]*//' | cut -c1-32)
  [ -n "$isn_base" ] || isn_base=repo
  isn_crc=$(printf '%s' "$1" | cksum | awk '{ print $1 }')
  case $isn_crc in
    '' | *[!0-9]*) return 1 ;;
  esac
  SESSION_PREFIX="$isn_base-$(printf '%08x' "$isn_crc" | cut -c1-6)"
  PRIOR_BASE=$(printf '%s' "${1##*/}" | tr '.:' '__')
}

# worker_session <suffix> — the session the launch creates for <suffix>; the
# `.` of a dotted task id written `_`, as tmux would store it.
worker_session() {
  printf '%s_%s' "$SESSION_PREFIX" "$(printf '%s' "$1" | tr . _)"
}

# prior_session <suffix> — the session the prior launcher (`claude --worktree`)
# created for <suffix>, as tmux stored it.
prior_session() {
  printf '%s_worktree-%s' "$PRIOR_BASE" "$(printf '%s' "$1" | tr '.:' '__')"
}

# The most any one tmux call on the dispatch path may take, in whole seconds:
# a healthy call takes a fraction of one, and a wedged server must not hold
# the flight lock (or the dispatch) with it. A wedged server can cost a
# dispatch about three bounds: new-session, the probe of its session, then
# the undo's probe of the prior launcher's spelling.
# Overridable for tests, within a sane range.
TMUX_CALL_BOUND="${PLANWRIGHT_DISPATCH_TMUX_TIMEOUT:-10}"
case $TMUX_CALL_BOUND in
  '' | *[!0-9]* | 0* | ????*) TMUX_CALL_BOUND=10 ;;
esac

# SCRATCH — this run's private scratch directory, made on first use and
# removed on exit. No signal trap is set, which would delay a signal behind
# the running command, so whether a signal runs the removal is the shell's
# call (bash does, dash does not).
SCRATCH=''
scratch_dir() {
  [ -n "$SCRATCH" ] && return 0
  SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/fleet-dispatch.XXXXXX") || {
    SCRATCH=''
    return 1
  }
}
cleanup_scratch() {
  [ -z "$SCRATCH" ] || rm -rf "$SCRATCH"
}
trap cleanup_scratch EXIT

# tmux_bounded <out> <err> <tmux> <args...> — one tmux call, stdout to <out>
# and stderr to <err>, ended once it outlives TMUX_CALL_BOUND. Sets TB_RC to
# its exit status, or 124 when the bound ended it.
TB_RC=0
tmux_bounded() {
  tb_out=$1
  tb_err=$2
  shift 2
  tb_flag="$tb_err.timeout"
  rm -f "$tb_flag"
  "$@" </dev/null >"$tb_out" 2>"$tb_err" &
  tb_pid=$!
  # The flag is written with `true`, not `:`: a failed redirection on a
  # special builtin would end this subshell before its kills.
  (
    tb_i=0
    while [ "$tb_i" -lt "$TMUX_CALL_BOUND" ]; do
      sleep 1
      kill -0 "$tb_pid" 2>/dev/null || exit 0
      tb_i=$((tb_i + 1))
    done
    true >"$tb_flag"
    kill -TERM "$tb_pid" 2>/dev/null
    sleep 1
    kill -KILL "$tb_pid" 2>/dev/null
  ) </dev/null >/dev/null 2>&1 &
  tb_dog=$!
  TB_RC=0
  # Braced so the shell's own "Terminated" job notice is silenced too.
  { wait "$tb_pid"; } 2>/dev/null || TB_RC=$?
  kill "$tb_dog" 2>/dev/null
  { wait "$tb_dog"; } 2>/dev/null
  # A call that succeeded as the bound came up keeps its success; any other
  # status after the bound fired is the bound's (a tmux client handles TERM
  # itself and exits 1 rather than by the signal).
  if [ -e "$tb_flag" ] && [ "$TB_RC" -ne 0 ]; then
    TB_RC=124
  fi
  rm -f "$tb_flag"
  return 0
}

# probe_tmux — the tmux the probes run: the launch's resolved one, else an
# absolute PATH match. Empty when tmux is not installed; a PATH-relative
# match is never run and reads as an unanswered probe.
probe_tmux() {
  if [ -n "$TMUX_BIN" ]; then
    printf '%s' "$TMUX_BIN"
    return 0
  fi
  command -v tmux 2>/dev/null
}

# session_probe <name> — 0 when a session holds <name>, 1 when tmux answered
# that none does (the session missing on a reachable server, no server
# running, or no socket to reach one at), 2 when the answer is unknown (a
# server error, a timed-out call, a PATH-relative tmux, or a name outside the
# charset, which is never sent).
session_probe() {
  valid_session_name "$1" || return 2
  sp_tmux=$(probe_tmux) || sp_tmux=''
  case $sp_tmux in
    '') return 1 ;;
    /*) ;;
    *) return 2 ;;
  esac
  scratch_dir || return 2
  tmux_bounded "$SCRATCH/probe.out" "$SCRATCH/probe.err" "$sp_tmux" has-session -t "=$1"
  [ "$TB_RC" -ne 0 ] || return 0
  sp_err=$(head -c 1024 "$SCRATCH/probe.err" 2>/dev/null)
  case $sp_err in
    *"can't find session"* | *"session not found"*) return 1 ;;
    *"no server running"*) return 1 ;;
    *"error connecting to "*"(No such file or directory)"*) return 1 ;;
  esac
  return 2
}

# session_probe_live <name> — a session holds <name>, or tmux could not say:
# a wrong "not live" lets a reconcile or an undo remove a worktree a worker
# runs in, so only a definite "none" reads as not live.
session_probe_live() {
  session_probe "$1"
  [ "$?" -ne 1 ]
}

# suffix_session_live <suffix> — a session under either spelling, or tmux
# could not say.
suffix_session_live() {
  [ "$LIVENESS_SKIP_TMUX" != 1 ] || return 1
  session_probe_live "$(worker_session "$1")" && return 0
  session_probe_live "$(prior_session "$1")"
}

# register_dispatch <handle> <scope> <worktree> <checkout> [<death-handle>] — write the
# dispatch record through the one registration seam (fleet-lifecycle-closure
# Task 3; REQ-E1.1, REQ-E1.2). Best-effort BY CONTRACT (REQ-E1.4): the exit is
# discarded, because a worktree and a worker that exist are facts, and failing
# a dispatch over its bookkeeping would trade the thing for the record of it.
# stderr is deliberately left alone — a dispatch the fleet has no record of is
# the leak this bundle exists to close, so it has to be visible.
register_dispatch() {
  # Readable, not executable: the call below is `/bin/sh <path>`, so the exec
  # bit is not what it depends on. Gating on `-x` would let a checkout with
  # core.fileMode=false, an unzip, or an `rsync` without `-p` switch
  # registration off fleet-wide with nothing on stderr.
  if [ ! -r "$REGISTER" ]; then
    warn "cannot register $1: $REGISTER is missing or unreadable; this worker will not appear in the fleet inventory"
    return 0
  fi
  rd_death=${5:-}
  set -- --handle "$1" --scope "$2" --backend tmux --state-dir "$3" \
    --checkout "$4"
  [ -n "$rd_death" ] && set -- "$@" --death-handle "$rd_death"
  /bin/sh "$REGISTER" "$@" >/dev/null </dev/null || true
}

# parse_created <file> <session> — set CREATED_WINDOW to the window id
# new-session printed for <session>, from the one line its -P -F format
# writes, and CREATED_PIN to the server and window name that pin it (empty
# when tmux printed none). Fails on anything else: a wrong death handle aims
# a reaper at someone else's window, so no handle beats a guessed one. The
# format holds no tab, which tmux prints as `_` under LC_ALL=C; a session
# name never holds the `:` that ends it.
CREATED_WINDOW=''
CREATED_PIN=''
parse_created() {
  CREATED_WINDOW=''
  CREATED_PIN=''
  [ -s "$1" ] || return 1
  [ "$(wc -l <"$1" | tr -d ' ')" = 1 ] || return 1
  IFS= read -r pc_line <"$1" || return 1
  pc_win=${pc_line%% *}
  pc_rest=${pc_line#* }
  [ "$pc_rest" != "$pc_line" ] || return 1
  pc_server=${pc_rest%% *}
  pc_rest=${pc_rest#* }
  pc_name=${pc_rest%%:*}
  pc_wname=${pc_rest#*:}
  [ "$pc_name" = "$2" ] || return 1
  case $pc_win in
    @*) ;;
    *) return 1 ;;
  esac
  case ${pc_win#@} in
    '' | *[!0-9]*) return 1 ;;
  esac
  [ "${#pc_win}" -le 128 ] || return 1
  CREATED_WINDOW=$pc_win
  if tmux_valid_server "$pc_server" && [ "$pc_wname" = "$2" ] && tmux_valid_name "$pc_wname"; then
    CREATED_PIN="$pc_server $pc_wname"
  fi
}

# --- Token grammars (D-36), validated BEFORE any interpolation ---------------
# A `..` substring is rejected outright (path traversal) in every token, even
# though the charsets below already exclude `/`.

reject_dotdot() {
  case $1 in
    *..*) return 1 ;;
    *) return 0 ;;
  esac
}

# spec id: the REQ-A1.8 identifier charset, <=64 chars.
valid_spec() {
  reject_dotdot "$1" || return 1
  case $1 in
    '' | *[!a-z0-9-]* | [!a-z0-9]*) return 1 ;;
    flight) return 1 ;; # the reserved flight branch segment (tower-front-door D-11)
  esac
  [ "${#1}" -le 64 ] || return 1
  return 0
}

# task id: single or dotted-decimal (`5` or `3.5`).
valid_id() {
  reject_dotdot "$1" || return 1
  case $1 in
    '' | *[!0-9.]*) return 1 ;;
  esac
  printf '%s' "$1" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || return 1
  return 0
}

# flight id: `<slug>-<uid>`, re-encoded from scripts/flight-id.sh (the
# reference check) so this primitive stands alone. `grep` matches per line, so
# the charset screen runs first to keep a newline from smuggling a second one.
valid_flight() {
  reject_dotdot "$1" || return 1
  case $1 in
    '' | *[!a-z0-9-]*) return 1 ;;
  esac
  [ "${#1}" -le 64 ] || return 1
  printf '%s' "$1" | grep -Eq '^[a-z0-9][a-z0-9-]*-[0-9a-f]{8}$'
}

# BRIEF_PATH — the canonical path valid_brief accepted.
BRIEF_PATH=''

# valid_brief <path> <unit-dir> — the brief the launch hands a worker is its
# unit's own `brief.md` under the fleet home (<unit-dir> is `flights/<flight-id>`
# or `tasks/<spec>/<id>`), after canonicalization, on a conservative charset:
# its path rides the prompt argv, so no other file can be handed to a worker as
# its instructions.
valid_brief() {
  case $1 in
    /*) ;;
    *) return 1 ;;
  esac
  reject_dotdot "$1" || return 1
  case $1 in
    *[!A-Za-z0-9._/@+-]*) return 1 ;;
  esac
  [ "$(basename "$1")" = brief.md ] || return 1
  [ -f "$1" ] && [ -r "$1" ] && [ -s "$1" ] && [ ! -L "$1" ] || return 1
  _vb_dir=$(cd -- "$(dirname "$1")" 2>/dev/null && pwd -P) || return 1
  _vb_home=$(/bin/sh "$FLEET_STATE" root 2>/dev/null </dev/null) || return 1
  [ -n "$_vb_home" ] || return 1
  _vb_home=$(cd "$_vb_home" 2>/dev/null && pwd -P) || return 1
  [ "$_vb_dir" = "$_vb_home/$2" ] || return 1
  case $_vb_dir in
    *[!A-Za-z0-9._/@+-]*) return 1 ;;
  esac
  # Anyone who can write one of these directories can swap the brief a
  # worker is told to follow.
  private_dir "$_vb_home" || return 1
  _vb_at=$_vb_home
  _vb_rest=$2/
  while [ -n "$_vb_rest" ]; do
    _vb_at=$_vb_at/${_vb_rest%%/*}
    _vb_rest=${_vb_rest#*/}
    private_dir "$_vb_at" || return 1
  done
  BRIEF_PATH="$_vb_dir/brief.md"
}

# private_dir <dir> — a real directory the invoking user owns that neither
# group nor others can write.
private_dir() {
  [ ! -L "$1" ] && [ -d "$1" ] || return 1
  _pd_uid=$(id -u) || return 1
  [ -n "$(find "$1" -maxdepth 0 -user "$_pd_uid" ! -perm -0020 ! -perm -0002 2>/dev/null)" ]
}

# refuse_resume_beside_brief <launch args...> — a resumed session would carry
# its prior conversation beside the brief, so a brief launch starts fresh.
refuse_resume_beside_brief() {
  for _rb in "$@"; do
    case $_rb in
      --continue | -c | --resume | --resume=* | -r | -r=*)
        warn "refusing $_rb beside a brief: a brief launch starts a fresh session"
        exit 2
        ;;
    esac
  done
}

# worktree suffix: `<spec>-task-<id>`, the bare legacy `task-<id>`, or a
# flight's `flight-<flight-id>`.
#
# The spec segment is load-bearing, not decoration. `.claude/worktrees/` is one
# flat namespace shared by every spec, so a bare `task-<id>` collides whenever
# two specs carry the same task number — which is the common case, not a corner
# one. A collision makes the second dispatch fail on an existing directory, so
# the unit cannot be dispatched at all while the first holds it.
#
# The BARE form is still accepted so `attach --dry-run` keeps working against worktrees
# placed before the spec segment existed; only construction changed.
valid_suffix() {
  reject_dotdot "$1" || return 1
  case $1 in
    '' | *[!a-z0-9.-]* | [!a-z0-9]*) return 1 ;;
  esac
  # A flight worktree, `flight-<flight-id>` (tower-front-door D-11): a kebab
  # slug plus an eight-character hex uid, the id bounded at 64 characters as
  # scripts/flight-id.sh bounds it, so the two screens agree. Past the bound
  # it falls through rather than failing: `flight-<long>-task-12345678` is
  # still a legal task suffix for a spec named `flight-<long>`.
  if printf '%s' "$1" | grep -Eq '^flight-[a-z0-9][a-z0-9-]*-[0-9a-f]{8}$' \
    && [ "${#1}" -le 71 ]; then
    return 0
  fi
  # The spec half must admit the WHOLE spec grammar, which starts [a-z0-9] —
  # requiring a letter here would reject a legal spec like `2fa` before git
  # ever sees it.
  printf '%s' "$1" | grep -Eq '^([a-z0-9][a-z0-9-]*-)?task-[0-9]+(\.[0-9]+)?$' || return 1
  # The spec half is a spec, so the reserved segment is refused here as
  # valid_spec refuses it: the suffix a spec named `flight` would build, not
  # every spec whose name starts with `flight-task-`. An eight-digit id is the
  # exception, already taken above as flight `task-<uid>`.
  if printf '%s' "$1" | grep -Eq '^flight-task-[0-9]+(\.[0-9]+)?$'; then
    return 1
  fi
  # The bound must clear what the grammars upstream of it can actually produce:
  # a spec is up to 64 characters, `-task-` adds 6, and a dotted id adds several
  # more, so the old 72 rejected a legal max-length spec outright — the suffix
  # only started carrying the spec in this change, so 72 predates the overflow.
  [ "${#1}" -le 128 ] || return 1
  return 0
}

# --- Liveness signals (dispatch marker + tmux session) -----------------------
# A dispatch is LIVE iff a tmux session for the suffix exists, OR the
# orchestrate-marker for the task id exists and is younger than LIVENESS_TTL.
#
# Every ambiguous read fails SAFE — toward LIVE — because the cost of a wrong
# "stale" is the reconcile force-removing a genuinely running worker's checkout
# (data loss), while the cost of a wrong "live" is only a spurious
# already-in-flight abort the operator retries. This matches the unparseable-
# marker arm and dispatch-fetch.sh's clock-failure discipline.
#
# The tmux probe reads the session the launch creates and the prior launcher's
# spelling (suffix_session_live), each for the suffix and for an alternate
# name alike.
LIVENESS_SKIP_TMUX="${PLANWRIGHT_DISPATCH_LIVENESS_SKIP_TMUX:-0}"

is_live() {
  # $1 spec-dir  $2 id  $3 suffix  [$4 alternate name]
  # $4 is the basename of a worktree path that already holds the branch (see
  # branch_checkout_path): a session launched under that older name is as live
  # as one under the current suffix.
  _sd=$1
  _id=$2
  _suffix=$3
  _alt=${4:-}

  suffix_session_live "$_suffix" && return 0
  if [ -n "$_alt" ] && [ "$_alt" != "$_suffix" ]; then
    suffix_session_live "$_alt" && return 0
  fi

  # A flight has no spec dir and no marker; the reconcile treats its
  # registered worktree as live on its own.
  [ -n "$_sd" ] || return 1
  # A bundle that is gone holds no marker, as before the shared home existed;
  # failing live there would wedge the checkout with nothing to age it out.
  [ -d "$_sd" ] || return 1
  # Every dir the writer may have used, the shared home included, so a marker
  # dropped from another worktree of the repository keeps its worker live. A
  # list the helper cannot give for an existing bundle is "cannot tell", which
  # fails safe to live.
  _mdirs=$(/bin/sh "$script_dir/orchestrate-marker-home.sh" read "$_sd" 2>/dev/null) || return 0
  [ -n "$_mdirs" ] || return 0
  while IFS= read -r _mdir; do
    [ -n "$_mdir" ] || continue
    # A shared home reached through a symlink, or a symlink at a marker path in
    # it, is never what the writer put there, so it holds nothing here, as in
    # the state engine; checkout-local dirs keep the symlink tolerance they
    # always had. A shared home that exists but cannot be entered is "cannot
    # tell", which is live.
    _mfile="$_mdir/$_id"
    if [ -z "${PLANWRIGHT_ORCH_STATE_DIR:-}" ]; then
      case "$_mdir" in
        */.orchestrate/markers) ;;
        *)
          if ! _mreal=$(cd -P -- "$_mdir" 2>/dev/null && pwd -P); then
            [ ! -d "$_mdir" ] || [ -L "$_mdir" ] || return 0
            continue
          fi
          [ "$_mreal" = "$_mdir" ] || continue
          [ ! -L "$_mfile" ] || continue
          ;;
      esac
    fi
    [ -f "$_mfile" ] || continue
    _written=$(cat "$_mfile" 2>/dev/null || echo '')
    case $_written in
      '' | *[!0-9]*) return 0 ;; # unparseable marker: fail safe, treat as live
    esac
    # A clock-read failure (empty $_now) fails SAFE to live, not stale — never
    # let a broken `date` degrade a running worker into a reconcile target.
    _now=$(date +%s 2>/dev/null || echo '')
    case $_now in
      '' | *[!0-9]*) return 0 ;;
    esac
    _age=$((_now - _written))
    # age < 0 is a future-dated marker (writer clock ahead / NFS skew): treat as
    # live (fresh), matching dispatch-fetch.sh, not as stale.
    if [ "$_age" -lt 0 ] || [ "$_age" -lt "$LIVENESS_TTL" ]; then
      return 0
    fi
  done <<EOF
$_mdirs
EOF
  return 1
}

# Is <path> a currently-registered git worktree in <repo>? A worktree list
# that cannot be read answers yes: the callers guard a removal or an abort,
# and "cannot tell" must never read as "safe to delete".
is_registered_worktree() {
  # $1 repo-root  $2 abs-path. The porcelain stream emits one `worktree <abs>`
  # line per registered tree; a fixed whole-line match is portable across awks.
  _irw=$(git -C "$1" worktree list --porcelain 2>/dev/null </dev/null) || return 0
  printf '%s\n' "$_irw" | grep -Fxq "worktree $2"
}

# Is <path> provably registered: listed by a worktree list that was read? For
# the one caller that removes a REGISTERED worktree, where "cannot tell" must
# not read as registered either.
is_listed_worktree() {
  _ilw=$(git -C "$1" worktree list --porcelain 2>/dev/null </dev/null) || return 1
  printf '%s\n' "$_ilw" | grep -Fxq "worktree $2"
}

# Does <branch> exist in <repo>?
branch_exists() {
  git -C "$1" show-ref --verify --quiet "refs/heads/$2"
}

# Print the registered worktree path that has <branch> checked out, empty when
# none does. The porcelain stream is one block per worktree (`worktree <abs>`,
# then `HEAD`, then `branch refs/heads/<name>` for an attached checkout); the
# first block whose branch line matches wins. Fixed-string compare on the
# whole line, as is_registered_worktree does, so a branch whose name merely
# extends this one never matches.
branch_checkout_path() {
  # $1 repo-root  $2 branch
  git -C "$1" worktree list --porcelain 2>/dev/null \
    | awk -v want="branch refs/heads/$2" '
        index($0, "worktree ") == 1 { p = substr($0, 10) }
        $0 == want { print p; exit }'
}

# Does <branch> carry commits beyond <base> (real work worth adopting)?
branch_has_work() {
  # $1 repo-root  $2 branch  $3 base-ref
  _n=$(git -C "$1" rev-list --count "$3..$2" 2>/dev/null || echo 0)
  [ "${_n:-0}" -gt 0 ]
}

# Validate the caller-supplied EXTRA launch args against a known-safe flag
# allowlist before they reach `claude`. The tower runs this primitive as a
# resolved-literal-path script, so the tower command-guard approves the whole
# invocation WHOLESALE (is_repo_script) and never applies its per-flag
# `guard_claude` escalation pin to the launch this script constructs. The pin
# must therefore live HERE: a permission/trust-weakening flag
# (`--dangerously-skip-permissions`, `--permission-mode`, `--settings`,
# `--mcp-config`, `--add-dir`, `--agents`, `--plugin-dir`, …) or any stray
# argument is refused (exit 2), so `dispatch … -- <flag>` can never launch a
# worker with its permission layer disabled — the fleet-wide escalation
# REQ-C1.2 exists to stop.
validate_launch_extra() {
  while [ "$#" -gt 0 ]; do
    case $1 in
      --model | --fallback-model)
        [ "$#" -ge 2 ] || {
          warn "launch flag $1 needs a value"
          exit 2
        }
        case $2 in
          -*)
            warn "launch flag $1 has a flag-shaped value: $2"
            exit 2
            ;;
        esac
        shift 2
        ;;
      --model= | --fallback-model=)
        # Empty attached value — inconsistent with the space form (which requires
        # a value) and would pass an empty model to claude.
        warn "launch flag has an empty value: $1"
        exit 2
        ;;
      --model=-* | --fallback-model=-*)
        # Symmetry with the space-separated form: an attached flag-shaped value.
        warn "launch flag has a flag-shaped value: $1"
        exit 2
        ;;
      --model=* | --fallback-model=*) shift ;;
      --effort)
        # The launch-tier effort dimension (model-allocation D-10, REQ-B1.2).
        # Sanctioned for the same reason `--model` is: it selects capability and
        # cost, never permission or trust, so it is outside what the
        # escalation pin exists to stop. Its value is checked against
        # planwright's own effort enum rather than merely shape-checked, because
        # the resolver can emit nothing else and a wider value here could only
        # come from a hand-built launch.
        [ "$#" -ge 2 ] || {
          warn "launch flag $1 needs a value"
          exit 2
        }
        case $2 in
          low | medium | high) ;;
          *)
            warn "launch flag --effort has an out-of-enum value: $2"
            exit 2
            ;;
        esac
        shift 2
        ;;
      --effort=low | --effort=medium | --effort=high) shift ;;
      --effort=*)
        warn "launch flag --effort has an empty or out-of-enum value: $1"
        exit 2
        ;;
      --continue | -c) shift ;;
      --resume | -r)
        shift
        # An optional session-id value that is not itself a flag.
        if [ "$#" -ge 1 ]; then
          case $1 in
            -*) ;;
            *) shift ;;
          esac
        fi
        ;;
      --resume=* | -r=*) shift ;;
      *)
        warn "refusing unsanctioned launch arg (escalation-pin, REQ-C1.2): $1"
        exit 2
        ;;
    esac
  done
}

# --- attach: the launch plan alone ----------------------------------------------

do_attach() {
  # <suffix> --dry-run [--brief <abs-file>] [-- <extra launch args>...].
  # Guard the positional so a bare `attach` fails with the clean usage/exit-2
  # path, not a set -u abort.
  [ "$#" -ge 1 ] || usage
  _suffix=$1
  shift
  _dry=0
  _abrief=''
  _abrief_set=0
  while [ "$#" -gt 0 ]; do
    case $1 in
      --dry-run)
        _dry=1
        shift
        ;;
      --brief)
        [ "$#" -ge 2 ] || usage
        _abrief=$2
        _abrief_set=1
        shift 2
        ;;
      --)
        shift
        break
        ;;
      *) break ;;
    esac
  done
  valid_suffix "$_suffix" || {
    warn "invalid worktree suffix: $_suffix"
    exit 2
  }
  # A standalone attach of a flight plans the brief hand-off, under the
  # dispatch arm's confinement.
  if [ "$_abrief_set" -eq 1 ] && [ -z "$_abrief" ]; then
    warn "--brief is empty: name the flight's own brief.md, or drop --brief"
    exit 2
  fi
  if [ -n "$_abrief" ]; then
    _aflight=${_suffix#flight-}
    if [ "$_aflight" = "$_suffix" ] || ! valid_flight "$_aflight"; then
      warn "--brief is a flight option: the suffix must be flight-<flight-id>"
      exit 2
    fi
    valid_brief "$_abrief" "flights/$_aflight" || {
      warn "--brief must be the flight's own brief.md under the fleet home (flights/<flight-id>/), non-empty, on the path charset [A-Za-z0-9._/@+-], in directories only you can write"
      exit 2
    }
    ATTACH_PROMPT="Read $BRIEF_PATH and follow it exactly."
  fi
  # Refuse any unsanctioned extra launch flag before it reaches claude.
  validate_launch_extra "$@"
  [ -z "$ATTACH_PROMPT" ] || refuse_resume_beside_brief "$@"

  # The only live launch is the dispatch arm's, after its path-escape guard;
  # a second live path would be a second thing to guard.
  if [ "$_dry" -eq 0 ]; then
    warn "a live standalone attach is refused: launch a worker with \`dispatch\`, whose path-escape guard every live launch passes; \`attach <suffix> --dry-run\` prints the plan"
    exit 2
  fi

  _aroot=$(/bin/sh "$script_dir/resolve-root.sh" repo --primary 2>/dev/null || true)
  [ -n "$_aroot" ] && _aroot=$(cd "$_aroot" 2>/dev/null && pwd -P) || _aroot=''
  [ -n "$_aroot" ] || {
    warn "cannot resolve the repo root for the attach plan"
    exit 2
  }
  init_session_names "$_aroot" || {
    warn "cannot compute the session name for $_aroot"
    exit 2
  }
  identity_for_suffix "$_suffix"
  print_plan "$_suffix" "$_aroot/.claude/worktrees/$_suffix" "$ID_HANDLE" "$ID_SCOPE" "$@"
}

# identity_for_suffix <suffix> — set ID_HANDLE and ID_SCOPE to the worker
# identity a dispatch of <suffix> registers, empty for the legacy bare
# `task-<id>` form, which names no spec.
identity_for_suffix() {
  ID_HANDLE=''
  ID_SCOPE=''
  case $1 in
    flight-*)
      if valid_flight "${1#flight-}"; then
        ID_HANDLE="tmux-$1"
        ID_SCOPE="flight:${1#flight-}"
        return 0
      fi
      ;;
  esac
  case $1 in
    task-*) return 0 ;;
    *-task-*)
      ID_HANDLE="tmux-$1"
      ID_SCOPE="${1%-task-*}:${1##*-task-}"
      ;;
  esac
}

# resolve_launch_tools — set WORKER_CLI and TMUX_BIN, or refuse: each must
# resolve to an absolute path of an executable file (exit 7 for the worker
# CLI, 8 for tmux), never a PATH-relative file in whatever directory the
# dispatch runs from.
WORKER_CLI=''
TMUX_BIN=''
resolve_launch_tools() {
  WORKER_CLI=$(command -v claude 2>/dev/null) || WORKER_CLI=''
  case $WORKER_CLI in
    /*) ;;
    *) WORKER_CLI='' ;;
  esac
  if [ -z "$WORKER_CLI" ] || [ ! -f "$WORKER_CLI" ] || [ ! -x "$WORKER_CLI" ]; then
    warn "refusing the tmux rung: claude does not resolve to an absolute path of an executable file (resolved: $(command -v claude 2>/dev/null || echo none))"
    exit 7
  fi
  resolve_tmux_bin || {
    warn "refusing the tmux rung: tmux does not resolve to an absolute path of an executable file"
    exit 8
  }
}

# resolve_tmux_bin — set TMUX_BIN to tmux's absolute executable path, or
# empty and fail.
resolve_tmux_bin() {
  TMUX_BIN=$(command -v tmux 2>/dev/null) || TMUX_BIN=''
  case $TMUX_BIN in
    /*) [ -f "$TMUX_BIN" ] && [ -x "$TMUX_BIN" ] && return 0 ;;
  esac
  TMUX_BIN=''
  return 1
}

# launch_roots [<repo>] — set LAUNCH_ROOT and LAUNCH_HOME to the dispatcher's
# resolved planwright root and fleet home, which the worker is pinned to, and
# LAUNCH_SPEC_ROOT to the spec root outside <repo> its guard admits as a write
# zone (empty for a same-repo root, or when it does not resolve: the posture
# never blocks a dispatch). A root naming an older plugin-cache copy, a pin the
# dispatching session kept across an upgrade, resolves to the installed root.
launch_roots() {
  LAUNCH_ROOT=$(/bin/sh "$script_dir/resolve-root.sh" install 2>/dev/null </dev/null) || LAUNCH_ROOT=''
  if [ -n "$LAUNCH_ROOT" ] && [ -f "$script_dir/resolve-installed-roots.sh" ]; then
    lr_fresh=$(/bin/sh "$script_dir/resolve-installed-roots.sh" --fresh "$LAUNCH_ROOT" 2>/dev/null </dev/null) || lr_fresh=''
    [ -z "$lr_fresh" ] || LAUNCH_ROOT=$lr_fresh
  fi
  LAUNCH_HOME=$(/bin/sh "$FLEET_STATE" root 2>/dev/null </dev/null) || LAUNCH_HOME=''
  LAUNCH_SPEC_ROOT=''
  [ -z "${1:-}" ] || LAUNCH_SPEC_ROOT=$(/bin/sh "$script_dir/worker-spec-root.sh" "$1" 2>/dev/null </dev/null) || LAUNCH_SPEC_ROOT=''
}

# resolve_launch_profile — set LAUNCH_PROFILE to the worker settings profile
# under LAUNCH_ROOT (the root chain's when that is empty), or fail with the
# profile named on stderr: a worker launched without it would run under the
# operator's own settings (fleet-messaging D-19, obs:eea622de).
LAUNCH_PROFILE=''
resolve_launch_profile() {
  set -- worker
  [ -z "$LAUNCH_ROOT" ] || set -- worker --root "$LAUNCH_ROOT"
  LAUNCH_PROFILE=$(/bin/sh "$script_dir/fleet-launch-profile.sh" "$@" </dev/null) || LAUNCH_PROFILE=""
  [ -n "$LAUNCH_PROFILE" ]
}

# print_plan <suffix> <worktree> <handle> <scope> [<extra launch args>...] —
# the launch plan, for a dry run: no tmux call, no `claude` exec, no
# model/API call. Every token is sanitized: a validated `--model` VALUE can
# still carry control bytes, and the plan prints to the operator's terminal.
print_plan() {
  pp_suffix=$1
  pp_wt=$2
  pp_handle=$3
  pp_scope=$4
  shift 4
  pp_session=$(worker_session "$pp_suffix")
  pp_claude=$(command -v claude 2>/dev/null) || pp_claude=claude
  launch_roots "${_repo_root:-${_aroot:-}}"
  LAUNCH_RECORD='<session-record>'
  LAUNCH_TMPDIR='<scratch-root>'
  resolve_launch_profile || exit 12
  # A plan with no identity would be refused at launch; refuse it before a
  # word of it is printed (the bare legacy `task-<id>` suffix names no spec).
  if [ -z "$pp_handle" ] || [ -z "$pp_scope" ]; then
    warn "refusing the plan: $pp_suffix yields no worker handle or scope (PLANWRIGHT_WORKER_HANDLE, PLANWRIGHT_WORKER_SCOPE) to name the session after"
    exit 12
  fi
  printf 'attach-plan\tsuffix\t%s\n' "$(sanitize_printable "$pp_suffix")"
  printf 'attach-plan\tsession\t%s\n' "$(sanitize_printable "$pp_session")"
  printf 'attach-plan\tlaunch'
  tmux_launch plan tmux "$pp_session" "$pp_wt" "$pp_handle" "$pp_scope" '<launch-token>' \
    "$pp_claude" "$@"
  printf '\n'
}

# tmux_launch <plan|check|run> <tmux> <session> <worktree> <handle> <scope>
#   <token> <claude> [<launch args>...] — the one place the launch is built.
# plan prints its words, tab-led, without a newline; check exits 2 itself on a
# word ending in `;`, then runs the env wrapper's --check over the same
# options and command and returns its status; run executes it under the tmux
# call bound (status 124 when the bound ended it), the -P -F line to
# LAUNCH_OUT and stderr to LAUNCH_ERR. The command after `--` is
# always several argv words, which tmux runs directly rather than through a
# shell, and which it passes through unexpanded.
tmux_launch() {
  tl_mode=$1
  tl_tmux=$2
  tl_session=$3
  tl_wt=$4
  tl_handle=$5
  tl_scope=$6
  tl_token=$7
  shift 7
  # A worker with no identity could neither be addressed nor register itself,
  # and its hooks would write no attention rows; refuse rather than launch one.
  if [ -z "$tl_handle" ] || [ -z "$tl_scope" ]; then
    [ -n "$tl_handle" ] || warn "refusing the tmux rung: cannot derive the worker handle (PLANWRIGHT_WORKER_HANDLE) for this worktree"
    [ -n "$tl_scope" ] || warn "refusing the tmux rung: cannot derive the worker scope (PLANWRIGHT_WORKER_SCOPE) for this worktree"
    exit 12
  fi
  if ! /bin/sh "$script_dir/orchestrate-relay.sh" validate-handle tmux "$tl_handle" 2>/dev/null; then
    warn "refusing the tmux rung: the session name $tl_handle fails the tmux handle grammar"
    exit 12
  fi
  # The session is named after the registry handle, and the worker profile
  # rides --settings with the inbound layer the messaging probe reads beside it
  # (fleet-messaging D-8, D-17, D-19).
  tl_cli=$1
  shift
  set -- "$tl_cli" --name "$tl_handle" --settings "$LAUNCH_PROFILE" "$@"
  [ -z "$ATTACH_PROMPT" ] || set -- "$@" -- "$ATTACH_PROMPT"
  set -- --inbound accept "$@"
  [ -z "$LAUNCH_SPEC_ROOT" ] || set -- --spec-root "$LAUNCH_SPEC_ROOT" "$@"
  [ -z "$LAUNCH_RECORD" ] || set -- --session-record "$LAUNCH_RECORD" "$@"
  [ -z "$LAUNCH_TMPDIR" ] || set -- --tmpdir "$LAUNCH_TMPDIR" "$@"
  [ -z "$LAUNCH_HOME" ] || set -- --fleet-home "$LAUNCH_HOME" "$@"
  [ -z "$LAUNCH_ROOT" ] || set -- --root "$LAUNCH_ROOT" "$@"
  [ -z "$tl_token" ] || set -- --launch-token "$tl_token" "$@"
  [ -z "$tl_handle" ] || set -- --identity "$tl_handle" "$tl_scope" "$@"
  case $tl_mode in
    check)
      # tmux splits its argv into commands before parsing options, so a word
      # ending in `;` would end the launch command there, after `--` too.
      for tl_a in "$ENVWRAP" "$@"; do
        case $tl_a in
          *';')
            warn "refusing a launch word ending in ';', which tmux reads as a command separator: $tl_a"
            exit 2
            ;;
        esac
      done
      /bin/sh "$ENVWRAP" --check "$@" </dev/null >/dev/null
      return
      ;;
  esac
  # The window is named after the session, which also turns automatic
  # renaming off, so the name its death handle is pinned to stays put.
  set -- "$tl_tmux" new-session -d -s "$tl_session" -c "$tl_wt" \
    -P -F "#{window_id} $TMUX_SERVER_FORMAT #{session_name}:#{window_name}" -n "$tl_session" -- "$ENVWRAP" "$@" \
    ';' set-window-option -t "=$tl_session:" remain-on-exit off
  case $tl_mode in
    plan)
      for tl_a in "$@"; do
        printf '\t%s' "$(sanitize_printable "$tl_a")"
      done
      ;;
    run)
      tmux_bounded "$LAUNCH_OUT" "$LAUNCH_ERR" "$@"
      return "$TB_RC"
      ;;
  esac
}

# --- dispatch: create-then-launch --------------------------------------------

do_dispatch() {
  _spec=''
  _id=''
  _flight=''
  _brief=''
  _brief_set=0
  _repo_root=''
  _attach_dry=0
  _no_attach=0
  _launch_only=0
  _relaunch=0
  _backend=''
  _backend_set=0
  # Collect extra launch args (after `--`) verbatim.
  _have_extra=0

  # Positional + flag parse. `<spec> <id>` are the first two non-flag args.
  while [ "$#" -gt 0 ]; do
    case $1 in
      --)
        shift
        _have_extra=1
        break
        ;;
      --repo-root)
        [ "$#" -ge 2 ] || usage
        _repo_root=$2
        shift 2
        ;;
      --attach-dry-run)
        _attach_dry=1
        shift
        ;;
      --no-attach)
        _no_attach=1
        shift
        ;;
      --launch-only)
        _launch_only=1
        shift
        ;;
      --relaunch)
        _relaunch=1
        shift
        ;;
      --flight)
        [ "$#" -ge 2 ] || usage
        _flight=$2
        shift 2
        ;;
      --brief)
        [ "$#" -ge 2 ] || usage
        _brief=$2
        _brief_set=1
        shift 2
        ;;
      --backend)
        [ "$#" -ge 2 ] || usage
        _backend=$2
        _backend_set=1
        shift 2
        ;;
      --*)
        warn "unknown flag: $1"
        usage
        ;;
      *)
        if [ -z "$_spec" ]; then
          _spec=$1
        elif [ -z "$_id" ]; then
          _id=$1
        else
          warn "unexpected argument: $1"
          usage
        fi
        shift
        ;;
    esac
  done
  # Remaining "$@" (only meaningful when _have_extra=1) are the extra launch args.
  [ "$_have_extra" -eq 1 ] || set --

  # --launch-only, --attach-dry-run, and --no-attach are documented alternatives
  # (`[--launch-only | --attach-dry-run | --no-attach]`), and the arms below are checked in a
  # fixed order, so passing both silently discards one of them — the caller
  # cannot even pick which by reordering argv. Refuse the combination, same
  # refuse-rather-than-silently-drop discipline as the passthrough-args check
  # below. Post-parse, so the refusal is order-independent and pre-side-effect.
  if [ "$((_attach_dry + _no_attach + _launch_only))" -gt 1 ]; then
    warn "--launch-only, --attach-dry-run, and --no-attach are alternatives; pass at most one"
    usage
  fi

  # --no-attach launches no worker, so it cannot honor passthrough launch args;
  # accepting them silently would drop them (the launch and dry-run arms forward
  # them, this arm cannot). Refuse rather than silently discard.
  if [ "$_no_attach" -eq 1 ] && [ "$_have_extra" -eq 1 ] && [ "$#" -gt 0 ]; then
    warn "--no-attach launches no worker; it takes no post-\`--\` launch args"
    usage
  fi

  if [ -n "$_flight" ]; then
    [ -z "$_spec" ] && [ -z "$_id" ] || {
      warn "--flight takes no <spec> <id>"
      usage
    }
  else
    [ -n "$_spec" ] && [ -n "$_id" ] || usage
  fi
  if [ "$_brief_set" -eq 1 ] && [ -z "$_brief" ]; then
    warn "--brief is empty: name the unit's own brief.md, or drop --brief"
    exit 2
  fi
  if [ -n "$_brief" ] && [ "$_no_attach" -eq 1 ]; then
    warn "--no-attach launches no worker; it takes no --brief"
    usage
  fi
  if [ "$_backend_set" -eq 1 ]; then
    [ "$_backend" = tmux ] || {
      warn "--backend takes only tmux: this primitive launches the tmux rung; place another rung's worktree with --no-attach and launch it through that rung"
      usage
    }
    [ -z "$_flight" ] || {
      warn "--backend is a task option; a flight's rung is chosen by its own dispatch"
      usage
    }
  fi
  if [ "$_relaunch" -eq 1 ]; then
    [ -n "$_flight" ] || {
      warn "--relaunch is a flight option (--flight <flight-id>)"
      usage
    }
    [ -n "$_brief" ] || {
      warn "--relaunch hands the new worker the flight's brief: pass --brief"
      usage
    }
    [ "$_no_attach" -eq 0 ] && [ "$_attach_dry" -eq 0 ] || {
      warn "--relaunch launches a worker; it takes neither --no-attach nor --attach-dry-run"
      usage
    }
  fi

  # Validate every token BEFORE it appears in any path or command (D-36).
  if [ -n "$_flight" ]; then
    valid_flight "$_flight" || {
      warn "invalid flight id (expected <slug>-<uid>)"
      exit 2
    }
    if [ -n "$_brief" ]; then
      valid_brief "$_brief" "flights/$_flight" || {
        warn "--brief must be the flight's own brief.md under the fleet home (flights/<flight-id>/), non-empty, on the path charset [A-Za-z0-9._/@+-], in directories only you can write"
        exit 2
      }
      ATTACH_PROMPT="Read $BRIEF_PATH and follow it exactly."
    fi
    _suffix="flight-$_flight"
    _branch="planwright/flight/$_flight"
  else
    spec_id_canon "$_spec"
    _spec=$SPEC_ID
    valid_spec "$_spec" || {
      if [ "$_spec" = flight ]; then
        warn "reserved spec id 'flight' (the flight branch segment, tower-front-door D-11)"
      else
        warn "invalid spec id (D-36 grammar): $_spec"
      fi
      exit 2
    }
    valid_id "$_id" || {
      warn "invalid task id (D-36 grammar): $_id"
      exit 2
    }
    if [ -n "$_brief" ]; then
      valid_brief "$_brief" "tasks/$_spec/$_id" || {
        warn "--brief must be the unit's own brief.md under the fleet home (tasks/<spec>/<id>/), non-empty, on the path charset [A-Za-z0-9._/@+-], in directories only you can write"
        exit 2
      }
      ATTACH_PROMPT="Read $BRIEF_PATH and follow it exactly."
    fi
    _suffix="$_spec-task-$_id"
    _branch="planwright/$_spec/task-$_id"
  fi
  valid_suffix "$_suffix" || {
    warn "invalid worktree suffix (D-36 grammar): $_suffix"
    exit 2
  }

  # Validate the extra launch args (the escalation-pin allowlist) NOW — before
  # any side effect — so a refused flag exits 2 without ever creating a worktree,
  # marker, or registry entry. (do_attach validates them as defense-in-depth for a
  # direct `attach` invocation.)
  validate_launch_extra "$@"
  [ -z "$ATTACH_PROMPT" ] || refuse_resume_beside_brief "$@"

  # Resolve the repo root: the primary checkout, so a dispatch from inside a
  # worktree places the new worktree beside it rather than nested in it.
  if [ -z "$_repo_root" ]; then
    _repo_root=$(/bin/sh "$script_dir/resolve-root.sh" repo --primary 2>/dev/null || true)
  fi
  [ -n "$_repo_root" ] && [ -d "$_repo_root" ] || {
    warn "cannot resolve repo root (pass --repo-root)"
    exit 2
  }
  # Resolve to the PHYSICAL path (`pwd -P`): `git worktree list --porcelain`
  # reports physical paths, so the reconcile's fixed-string match must compare
  # against the same (on macOS a symlinked $TMPDIR /var -> /private/var otherwise
  # mismatches the porcelain path).
  _repo_root=$(cd "$_repo_root" && pwd -P) || exit 2
  # The tmux rung's arms: a live launch and its dry-run plan.
  _tmux_rung=1
  [ "$_no_attach" -eq 0 ] || _tmux_rung=0
  if [ "$_tmux_rung" -eq 1 ] && ! valid_launch_path "$_repo_root/.claude/worktrees/$_suffix"; then
    warn "refusing the tmux rung: the worktree path $_repo_root/.claude/worktrees/$_suffix is outside the path charset [A-Za-z0-9._/@+-], which tmux would format-expand; this checkout cannot use the tmux rung (the other rungs are unaffected)"
    exit 9
  fi
  _spec_dir=''
  if [ -z "$_flight" ]; then
    _spec_root=$(cd "$_repo_root" && env -u PLANWRIGHT_REPO_ROOT /bin/sh "$script_dir/resolve-root.sh" spec) || {
      warn "cannot resolve the spec root for $_repo_root"
      exit 2
    }
    _spec_dir="$_spec_root/$_spec"
  fi
  # Fail closed when the spec bundle dir is missing: a task is only ever
  # dispatched within an existing spec, and without `<root>/<spec>` the dispatch
  # marker cannot be written, which would degrade liveness to "not live" and let
  # a later collision reconcile force-remove an actually-running worker.
  if [ -z "$_flight" ] && [ ! -d "$_spec_dir" ]; then
    warn "spec bundle not found: $_spec_dir (dispatch requires an existing spec)"
    exit 2
  fi
  _wt_root="$_repo_root/.claude/worktrees"
  _worktree="$_wt_root/$_suffix"

  # Path-escape guard. `git worktree add` (and the reconcile `rm -rf`) FOLLOW a
  # symlink component, so a repo carrying a malicious `.claude` /
  # `.claude/worktrees` symlink (a compromised or untrusted checkout) could make
  # the primitive read/write/delete OUTSIDE the repo root. Refuse a symlinked
  # `.claude`, `.claude/worktrees`, or leaf worktree dir; materialize the root as
  # a REAL directory; and confirm it physically resolves UNDER the repo root
  # (catching a deeper symlink escape), fail-closed. Mirrors the canon-contained
  # discipline the command guards and fleet-cleanup already apply.
  if [ -L "$_repo_root/.claude" ]; then
    warn "refusing: $_repo_root/.claude is a symlink (path-escape guard)"
    exit 5
  fi
  mkdir -p "$_repo_root/.claude" 2>/dev/null || true
  if [ -L "$_wt_root" ]; then
    warn "refusing: $_wt_root is a symlink (path-escape guard)"
    exit 5
  fi
  mkdir -p "$_wt_root" 2>/dev/null || true
  _wt_root_phys=$(cd "$_wt_root" 2>/dev/null && pwd -P || echo '')
  case "$_wt_root_phys/" in
    "$_repo_root"/*) ;; # contained under the repo root
    *)
      warn "refusing: worktrees root does not resolve under the repo root (path-escape guard)"
      exit 5
      ;;
  esac
  if [ -L "$_worktree" ]; then
    warn "refusing: $_worktree is a symlink (path-escape guard)"
    exit 5
  fi

  if [ -n "$_flight" ]; then
    _handle="tmux-flight-$_flight"
    _scope="flight:$_flight"
  else
    _handle="tmux-$_spec-task-$_id"
    _scope="$_spec:$_id"
  fi

  # --- Launch checks, before any durable side effect -------------------------
  _session=''
  _token=''
  LAUNCH_ROOT=''
  LAUNCH_HOME=''
  LAUNCH_SPEC_ROOT=''
  # Every arm needs the names: the collision reconcile probes them for the
  # create-only arm too, and an empty prefix would read as a live session.
  init_session_names "$_repo_root" || {
    warn "cannot compute the session name for $_repo_root"
    exit 10
  }
  if [ "$_tmux_rung" -eq 1 ]; then
    _session=$(worker_session "$_suffix")
    valid_session_name "$_session" || {
      warn "refusing the tmux rung: the session name $_session is outside the session-name charset [A-Za-z0-9_@-] (alphanumeric first, at most 128 bytes)"
      exit 10
    }
  fi
  [ "$_tmux_rung" -eq 0 ] || [ "$_attach_dry" -eq 1 ] || resolve_launch_tools
  if [ "$_tmux_rung" -eq 1 ] && [ "$LIVENESS_SKIP_TMUX" != 1 ] \
    && command -v tmux >/dev/null 2>&1 && session_probe_live "$_session"; then
    warn "already-in-flight: a tmux session holds $_session, or tmux could not say whether one does (aborting before anything is placed)"
    exit 3
  fi
  if [ "$_tmux_rung" -eq 1 ] && [ "$_attach_dry" -eq 0 ]; then
    launch_roots "$_repo_root"
    if [ -z "$LAUNCH_ROOT" ] || [ -z "$LAUNCH_HOME" ]; then
      warn "refusing the tmux rung: cannot resolve the planwright root and fleet home to pin the worker to"
      exit 12
    fi
    # tmux execs the wrapper directly, where --check below runs it through sh,
    # so its exec bit is checked here; without it the pane would die unseen.
    if [ ! -f "$ENVWRAP" ] || [ ! -x "$ENVWRAP" ]; then
      warn "refusing the tmux rung: $ENVWRAP is not an executable file"
      exit 12
    fi
    _token=$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n') || _token=''
    case $_token in
      '' | *[!0-9a-f]*)
        warn "refusing the tmux rung: cannot mint a launch token"
        exit 12
        ;;
    esac
    resolve_launch_profile || exit 12
    if ! tmux_launch check "$TMUX_BIN" "$_session" "$_worktree" "$_handle" "$_scope" \
      "$_token" "$WORKER_CLI" "$@"; then
      warn "refusing the tmux rung: the dispatch environment wrapper refused the launch options; nothing was placed"
      exit 12
    fi
  fi
  # A dry run prints the profile it would pass, so it is held to the same
  # refusal before anything is placed.
  if [ "$_tmux_rung" -eq 1 ] && [ "$_attach_dry" -eq 1 ]; then
    launch_roots "$_repo_root"
    resolve_launch_profile || exit 12
  fi
  # A tmux worker placed for a spec configured for another rung parks on
  # prompts that rung's supervisor never sees. Checked after the launch
  # checks, so a missing tool or a live session keeps its own exit code.
  if [ -z "$_flight" ] && [ "$_tmux_rung" -eq 1 ] && [ "$_attach_dry" -eq 0 ] && [ "$_backend" != tmux ]; then
    _resolve_rc=0
    _resolve_out=$(cd "$_repo_root" && env -u PLANWRIGHT_REPO_ROOT /bin/sh "$script_dir/resolve-dispatch-backend.sh" resolve "$_spec_dir" 2>&1 </dev/null) || _resolve_rc=$?
    _resolved_backend=$(printf '%s\n' "$_resolve_out" | awk -F"$TAB" '$1 == "backend" { print $2; exit }')
    if [ "$_resolve_rc" -ne 0 ] || [ "$_resolved_backend" != tmux ]; then
      # The resolver's own diagnostics (a malformed overlay, an unadvertised
      # backend, a degrade note) say why; its TSV rows do not. Each carries
      # its writer's own prefix.
      printf '%s\n' "$_resolve_out" | grep -v -e "^configured$TAB" -e "^ask$TAB" -e "^backend$TAB" \
        | while IFS= read -r _resolve_line; do
          [ -z "$_resolve_line" ] || warn "$_resolve_line"
        done
      if [ "$_resolve_rc" -ne 0 ] || [ -z "$_resolved_backend" ]; then
        warn "refusing the tmux launch: the backend for spec $_spec did not resolve (resolve-dispatch-backend exit $_resolve_rc, its reason above); nothing was placed"
      else
        warn "refusing the tmux launch: spec $_spec resolves to backend $_resolved_backend, whose supervisor would never see this worker's prompts; nothing was placed. Dispatch through that rung (orchestrate-meta-step.sh dispatch for stream-json-persistent or headless-oneshot), or create the worktree alone with --no-attach"
      fi
      exit 17
    fi
  fi

  _made_branch=0
  _made_worktree=0
  _made_marker=0
  if [ "$_relaunch" -eq 1 ]; then
    # A relaunch starts a worker in the worktree as it stands, so it creates
    # nothing, and a failed launch's undo finds nothing of this run's to remove.
    if ! is_listed_worktree "$_repo_root" "$_worktree" \
      || [ "$(branch_checkout_path "$_repo_root" "$_branch")" != "$_worktree" ]; then
      warn "refusing to relaunch: $_branch is not checked out at its placed worktree $_worktree; nothing was created"
      exit 15
    fi
    _base=$(git -C "$_worktree" rev-parse --verify --quiet 'HEAD^{commit}' 2>/dev/null </dev/null || true)
    [ -n "$_base" ] || {
      warn "refusing to relaunch: cannot read the head of $_worktree"
      exit 5
    }
  else
    # --- Resolve <base>: the freshly-fetched origin/main (D-9) ---------------
    # dispatch-fetch.sh updates refs/remotes/origin/main without advancing local
    # main; we then read the fetched SHA. exit 0 fetched/fresh-within-ttl (use
    # origin/main); exit 3 no-remote (degrade to local main with a NOTE); exit 4
    # stale-transient (must NOT proceed on a stale ref); exit 2 usage/internal
    # (fail closed); other -> fail closed.
    # Redirect stdin from /dev/null: a dispatch primitive must never block on an
    # inherited open stdin (an interactive tty or a still-open pipe), which a
    # config/overlay read down the fetch path can otherwise wait on forever.
    "$FETCH" "$_repo_root" >/dev/null 2>&1 </dev/null
    _frc=$?
    case $_frc in
      0)
        # `rev-parse --verify <ref>^{commit}` errors cleanly when the ref does not
        # resolve, instead of the bare `rev-parse <ref>` that ECHOES the literal
        # argument (`origin/main`) on failure — which would defeat the emptiness
        # guard below and hand git a bogus non-SHA base.
        _base=$(git -C "$_repo_root" rev-parse --verify --quiet "origin/main^{commit}" 2>/dev/null </dev/null || true)
        if [ -z "$_base" ]; then
          warn "origin/main unresolved after a successful fetch; cannot base the worktree"
          exit 4
        fi
        ;;
      3)
        _base=$(git -C "$_repo_root" rev-parse --verify --quiet "main^{commit}" 2>/dev/null </dev/null || true)
        [ -n "$_base" ] || {
          warn "no remote and no local main to base on"
          exit 4
        }
        warn "NOTE: no remote reachable; basing on local main (degraded, D-9)"
        ;;
      2)
        warn "dispatch-fetch reported a usage/internal error (exit 2); refusing to dispatch"
        exit 5
        ;;
      *)
        warn "cannot resolve a fresh base (dispatch-fetch exit $_frc); refusing to base on a stale ref"
        exit 4
        ;;
    esac

    # --- Filesystem-orphan hygiene: a leftover EMPTY <suffix> dir --------------
    # `git worktree add` would silently create into an empty dir (verified), so a
    # stale empty leftover must be removed first, not silently reused. This is fs
    # hygiene, not a branch-collision pre-check (that stays git's atomic exit).
    if [ -d "$_worktree" ] \
      && ! is_registered_worktree "$_repo_root" "$_worktree" \
      && [ -z "$(ls -A "$_worktree" 2>/dev/null)" ]; then
      rmdir "$_worktree" 2>/dev/null || true
    fi

    # --- Create: the SINGLE scoped `git worktree add -b` call (argv, no shell) --
    # Its atomic non-zero exit IS the collision detector (no TOCTOU pre-check).
    # `</dev/null` on every git worktree call: `add` runs a checkout that may fire
    # a repo `post-checkout` hook, which can read stdin and would otherwise block
    # on an inherited tty/pipe (the same hazard the FETCH redirect guards).
    # What this run creates is recorded (above), so a failed launch undoes only that.
    if git -C "$_repo_root" worktree add -b "$_branch" "$_worktree" "$_base" \
      >/dev/null 2>&1 </dev/null; then
      _created=1
      _made_branch=1
      _made_worktree=1
    else
      _created=0
    fi

    if [ "$_created" -eq 0 ]; then
      # Reconcile: distinguish LIVE (abort) from STALE (GC-adopt / roll back).
      # A checkout of the branch at some OTHER registered path counts toward
      # liveness under that path's own session name (the old flat layout named
      # its sessions after `task-<id>`).
      _held_at=$(branch_checkout_path "$_repo_root" "$_branch")
      [ "$_held_at" != "$_worktree" ] || _held_at=''
      _held_name=''
      [ -z "$_held_at" ] || _held_name=$(basename "$_held_at")
      if is_live "$_spec_dir" "$_id" "$_suffix" "$_held_name"; then
        warn "already-in-flight: a live dispatch holds $_branch, or tmux could not say whether its session runs (aborting)"
        exit 3
      fi
      # A flight has no marker, and a print-rung worker has no tmux session, so a
      # missing session proves nothing: its registered worktree is in flight.
      if [ -n "$_flight" ] && is_registered_worktree "$_repo_root" "$_worktree"; then
        warn "already-in-flight: flight worktree $_worktree is registered (or the worktree list could not be read), and a flight worktree is never force-removed (remove it with git worktree remove, then dispatch again)"
        exit 3
      fi

      # Checked out elsewhere and not live: the GC arms below cannot act on it
      # (git refuses a second checkout of a branch and refuses to delete a
      # checked-out one), so stop here with the state named, before anything is
      # removed or rolled back.
      if [ -n "$_held_at" ]; then
        warn "branch $_branch is already checked out at $_held_at, not at $_worktree; nothing was changed. Bring the checkout to the expected path: git worktree move '$_held_at' '$_worktree' (or remove it: git worktree remove '$_held_at'), then dispatch again"
        exit 6
      fi

      # Stale orphan. Remove any leftover worktree checkout (disposable).
      if is_listed_worktree "$_repo_root" "$_worktree"; then
        git -C "$_repo_root" worktree remove --force "$_worktree" >/dev/null 2>&1 </dev/null || true
      fi
      if [ -d "$_worktree" ] && [ -z "$(ls -A "$_worktree" 2>/dev/null)" ]; then
        rmdir "$_worktree" 2>/dev/null || true
      fi
      # A NON-EMPTY, unregistered leftover that is a dead git-worktree remnant (a
      # crashed `add` that populated files + a `.git` gitlink but never registered)
      # is cleaned so it cannot permanently wedge the path; a non-empty dir that is
      # NOT a worktree remnant is foreign data and is refused, never destroyed.
      if [ -d "$_worktree" ] \
        && ! is_registered_worktree "$_repo_root" "$_worktree" \
        && [ -n "$(ls -A "$_worktree" 2>/dev/null)" ]; then
        # A git worktree's `.git` is a gitlink FILE (`gitdir: …`), not a directory;
        # require `-f` so a standalone git repo (whose `.git` is a DIRECTORY) that
        # happens to sit under the path is treated as foreign data and refused,
        # never rm -rf'd.
        if [ -f "$_worktree/.git" ]; then
          rm -rf "$_worktree" 2>/dev/null || true
        else
          warn "refusing to reuse a non-empty non-worktree dir at $_worktree (clear it manually)"
          exit 5
        fi
      fi
      git -C "$_repo_root" worktree prune >/dev/null 2>&1 </dev/null || true

      if branch_exists "$_repo_root" "$_branch"; then
        if branch_has_work "$_repo_root" "$_branch" "$_base"; then
          # ADOPT the existing branch's work: place a fresh worktree on it (no
          # -b, no base re-apply, no data loss). Unwedges without discarding work.
          if ! git -C "$_repo_root" worktree add "$_worktree" "$_branch" \
            >/dev/null 2>&1 </dev/null; then
            warn "failed to adopt stale branch $_branch onto a worktree"
            exit 5
          fi
          _made_worktree=1
        else
          # Bare partial create (branch made, no commits): roll it back and
          # recreate on the fresh base.
          git -C "$_repo_root" branch -D "$_branch" >/dev/null 2>&1 </dev/null || true
          if ! git -C "$_repo_root" worktree add -b "$_branch" "$_worktree" "$_base" \
            >/dev/null 2>&1 </dev/null; then
            warn "failed to recreate $_branch after rolling back a partial create"
            exit 5
          fi
          _made_branch=1
          _made_worktree=1
        fi
      else
        # No branch, but the create still failed (e.g. a leftover path we just
        # cleaned). Retry once now that hygiene has run.
        if ! git -C "$_repo_root" worktree add -b "$_branch" "$_worktree" "$_base" \
          >/dev/null 2>&1 </dev/null; then
          warn "worktree create failed for $_branch (non-reconcilable)"
          exit 5
        fi
        _made_branch=1
        _made_worktree=1
      fi
    fi
  fi

  # A worktree this run placed is wired to the tracked hook backstop rather
  # than trusted to inherit the clone's core.hooksPath, which Claude Code's
  # own worktree creation rewrites to an absolute path. Every note the wire
  # step prints is relayed, so a replaced or re-enabled value stays visible; a
  # failure does not fail the dispatch, since check:githooks reports it inside
  # the worktree. The write is clone-wide, so a failed launch's undo leaves it.
  if [ "$_made_worktree" -eq 1 ]; then
    _wrc=0
    _werr=$(cd "$_worktree" && "$WIRE" --if-tracked 2>&1 >/dev/null </dev/null) || _wrc=$?
    while IFS= read -r _wline; do
      [ -z "$_wline" ] || warn "$_wline"
    done <<WERR
$_werr
WERR
    [ "$_wrc" -eq 0 ] || warn "the hook backstop was not wired in $_worktree (exit $_wrc)"
  fi

  # Push the worktree into the registry and stamp the dispatch marker (the
  # liveness signals a later collision reconcile reads). Best-effort: a tracking
  # failure must not fail an otherwise-good dispatch.
  #
  # Concurrency scope (two known, bounded residuals): the marker is stamped AFTER
  # the create, and it is an ownerless timestamp, so this primitive does not by
  # itself serialize two concurrent dispatches of the SAME task — the real
  # /orchestrate flow provides that serialization (it records the marker under
  # the per-spec lock BEFORE dispatching, so a concurrent B sees A's marker and
  # aborts). Giving the marker an owner token to close the direct-invocation race
  # is a marker-discipline change, not resolved here: the lock family carries
  # owner tokens, the dispatch marker does not. A
  # failed launch clears the marker this run set, so a retry is not read as
  # in-flight.
  if [ "$_relaunch" -eq 0 ] && [ -x "$TRACK" ]; then
    "$TRACK" record-create "$_worktree" >/dev/null 2>&1 </dev/null || true
  fi
  if [ -x "$MARKER" ] && [ -n "$_spec_dir" ] && [ -d "$_spec_dir" ]; then
    # The writer's warnings (a skipped shared home) and its failure reach the
    # operator: a dispatch with no marker reads as not live to a later reconcile.
    _mrc=0
    _merr=$("$MARKER" write "$_spec_dir" "$_id" 2>&1 >/dev/null </dev/null) || _mrc=$?
    while IFS= read -r _mline; do
      [ -z "$_mline" ] || warn "$_mline"
    done <<MERR
$_merr
MERR
    if [ "$_mrc" -eq 0 ]; then
      _made_marker=1
    else
      warn "the dispatch marker was not written; this unit may read as not in flight"
    fi
  fi

  # Sanitized like the plan tokens: a checkout path carrying control bytes would
  # otherwise inject terminal sequences into the operator's output.
  printf 'dispatch\tbranch\t%s\n' "$(sanitize_printable "$_branch")"
  printf 'dispatch\tworktree\t%s\n' "$(sanitize_printable "$_worktree")"
  printf 'dispatch\tbase\t%s\n' "$(sanitize_printable "$_base")"

  # Neither the create-only nor the dry-run arm registers. The first launches
  # no worker — the rung that does launch into this worktree registers its own,
  # which a record here would double. The second exists to PRINT what a launch
  # would do; a mode whose whole point is to change nothing must not leave a
  # permanent record of a worker that was never started, in an append-only
  # store with no retraction.
  if [ "$_no_attach" -eq 1 ]; then
    return 0
  fi
  if [ "$_attach_dry" -eq 1 ]; then
    print_plan "$_suffix" "$_worktree" "$_handle" "$_scope" "$@"
    return 0
  fi

  # --- Launch (gated on create success) --------------------------------------
  if ! start_dir_ok "$_worktree" "$_repo_root/.claude/worktrees/$_suffix"; then
    warn "refusing to launch: the start directory $_worktree is missing or is not the placed worktree"
    undo_launch
    exit 11
  fi
  scratch_dir || {
    warn "cannot create a scratch directory for the launch"
    undo_launch
    exit 13
  }
  LAUNCH_OUT="$SCRATCH/launch.out"
  LAUNCH_ERR="$SCRATCH/launch.err"
  # The dispatch start the startup confirmation is measured from, taken
  # immediately before the session exists.
  _since=$(date +%s 2>/dev/null) || _since=''
  case $_since in
    '' | *[!0-9]*) _since=unknown ;;
  esac
  # The session record the worker's command guard reads its policy and unit
  # identity from, written once the worktree holds the unit branch; without
  # one the guard keeps to its read-only arm, so it never blocks a launch.
  # The record is this launch's own, so losing the session race below
  # rewrites nothing the winner reads.
  # The worker's scratch root, its TMPDIR, is the worktree's, kept for
  # every later launch there and removed when the worktree is reclaimed
  # (fleet-cleanup.sh worktree). A worktree this run created starts with an
  # empty one: a root left there belonged to an earlier worktree at the path.
  _scratch_opt=--scratch
  [ "$_made_worktree" -ne 1 ] || _scratch_opt=--fresh-scratch
  # A closed stderr cannot be duplicated, and the failed redirect would skip
  # the recorder.
  LAUNCH_RECORD=$({ (: 3>&2) || exec 2>/dev/null; } && /bin/sh "$script_dir/worker-session-record.sh" write "$_worktree" "$_token" "$_scratch_opt" \
    ${LAUNCH_ROOT:+--root "$LAUNCH_ROOT"} --quiet 3>&2 2>/dev/null </dev/null) || LAUNCH_RECORD=''
  LAUNCH_TMPDIR=''
  [ -z "$LAUNCH_RECORD" ] || LAUNCH_TMPDIR=$(sed -n 's/^scratch_root=//p' "$LAUNCH_RECORD" 2>/dev/null) || LAUNCH_TMPDIR=''
  tmux_launch run "$TMUX_BIN" "$_session" "$_worktree" "$_handle" "$_scope" \
    "$_token" "$WORKER_CLI" "$@"
  _ns_rc=$?
  _death_parsed=1
  parse_created "$LAUNCH_OUT" "$_session" || _death_parsed=0
  _ns_err=$(head -c 2048 "$LAUNCH_ERR" 2>/dev/null)
  if [ "$_ns_rc" -ne 0 ]; then
    if [ "$_ns_rc" -eq 124 ]; then
      _ns_why="did not return within ${TMUX_CALL_BOUND}s and was ended"
    else
      _ns_why="failed (exit $_ns_rc): ${_ns_err:-no message}"
      case $_ns_err in
        *'duplicate session'*)
          # Everything this dispatch would own is the winner's: remove,
          # clear, and write nothing.
          warn "already-in-flight: another dispatch created $_session first; its worktree, branch, and marker are left as they are"
          launch_record_drop keep-scratch
          exit 3
          ;;
      esac
    fi
    # The session can exist although the call failed or hung: a worker that
    # exists is placed and registered, never undone and reported as a
    # failure that invites a re-dispatch over it. A session tmux cannot
    # confirm either way is neither registered nor undone.
    _ns_state=1
    if [ "$_death_parsed" -eq 1 ]; then
      _ns_state=0
    elif [ "$LIVENESS_SKIP_TMUX" != 1 ]; then
      session_probe "$_session"
      _ns_state=$?
    fi
    case $_ns_state in
      0) warn "new-session $_ns_why, but the worker session $_session exists; it is placed" ;;
      2)
        # Asked once: a second probe could answer differently and leave a
        # running worker undone yet unregistered.
        warn "new-session $_ns_why"
        undo_launch unanswered
        exit 13
        ;;
      *)
        warn "new-session $_ns_why"
        undo_launch
        exit 13
        ;;
    esac
  fi

  # Registered once, after the session exists, so no failure arm ever has a
  # record to retract. The handle is the task identity the worker's own
  # environment carries, so a record and a heartbeat agree by construction.
  _death=''
  if [ "$_death_parsed" -eq 1 ]; then
    _death="tmux-window $_session $CREATED_WINDOW${CREATED_PIN:+ $CREATED_PIN}"
  else
    warn "new-session did not print $_session and one window id; registering no death handle"
  fi
  register_dispatch "$_handle" "$_scope" "$_worktree" "$_repo_root" "$_death"

  printf 'launch\tsession\t%s\n' "$_session"
  [ -z "$CREATED_WINDOW" ] || printf 'launch\twindow\t%s\n' "$CREATED_WINDOW"
  printf 'launch\thandle\t%s\n' "$_handle"
  printf 'launch\tsince\t%s\n' "$_since"
  printf 'launch\ttoken\t%s\n' "$_token"
  [ "$_launch_only" -eq 0 ] || return 0
  confirm_wait "$_session" "$_handle" "$_token" "$_since" "$LAUNCH_HOME"
  # A worker that died at startup is not in flight: the marker this run set
  # would make a retry read as one until it aged out.
  if [ "$CONFIRM_OUTCOME" = failed-at-startup ] && [ "$_made_marker" -eq 1 ]; then
    "$MARKER" clear "$_spec_dir" "$_id" >/dev/null 2>&1 </dev/null \
      || warn "could not clear the dispatch marker for task $_id under $_spec_dir; a retry may read as in flight until it ages out"
  fi
  confirm_report "$_session" "$_handle"
  confirm_exit
}

# start_dir_ok <dir> <expected-physical> — the start directory exists, is a
# real directory, and is exactly the placed worktree.
start_dir_ok() {
  [ ! -L "$1" ] && [ -d "$1" ] || return 1
  sdo_phys=$(cd -- "$1" 2>/dev/null && pwd -P) || return 1
  [ "$sdo_phys" = "$2" ]
}

# launch_record_drop [keep-scratch] — remove this launch's own session record,
# for a launch whose worker never ran, and the worktree's scratch root with
# it unless told to keep it: a launch that lost the race leaves it to the
# winner, and an undo removes it with the worktree.
launch_record_drop() {
  [ -z "$LAUNCH_RECORD" ] || rm -f -- "$LAUNCH_RECORD"
  [ "${1-}" != keep-scratch ] || return 0
  case $LAUNCH_TMPDIR in
    /?*)
      _ld_home=$(/bin/sh "$script_dir/fleet-state.sh" root 2>/dev/null </dev/null) || _ld_home=''
      if [ -z "$_ld_home" ] \
        || ! /bin/sh "$script_dir/fleet-scratch.sh" release "$_ld_home" "$LAUNCH_TMPDIR" >/dev/null 2>&1 </dev/null; then
        warn "could not remove the scratch root $LAUNCH_TMPDIR"
      fi
      ;;
  esac
}

# undo_launch [unanswered] — after a post-create failure, remove only what
# this run created: its worktree and its branch (never a branch it adopted),
# then the marker it set, and none of them while a session may run in the
# worktree (a live probe, or one tmux could not answer). `unanswered` says the
# caller's own probe of the session name already could not be answered. A
# step that fails is named with what it left; the caller keeps its own exit
# status.
undo_launch() {
  ul_wt_left=0
  ul_maybe_live=0
  if [ "${1:-}" = unanswered ] || suffix_session_live "$_suffix"; then
    ul_maybe_live=1
    if [ "${1:-}" = unanswered ] || valid_session_name "$(prior_session "$_suffix")"; then
      warn "undo skipped: a tmux session may run in $_worktree (live, or tmux could not say); its worktree, branch, and dispatch marker stay"
    else
      warn "undo skipped: the prior launcher's session name for this checkout cannot be probed (outside the session charset), so a session may run in $_worktree; its worktree, branch, and dispatch marker stay"
    fi
    ul_wt_left=1
  elif [ "$_made_worktree" -eq 1 ]; then
    launch_record_drop
    if [ -L "$_worktree" ]; then
      ul_wt_left=1
    elif [ -d "$_worktree" ]; then
      git -C "$_repo_root" worktree remove --force "$_worktree" >/dev/null 2>&1 </dev/null || ul_wt_left=1
    fi
    git -C "$_repo_root" worktree prune >/dev/null 2>&1 </dev/null || true
    if [ "$ul_wt_left" -eq 1 ]; then
      warn "undo failed: could not remove the worktree this dispatch created; it is left at $_worktree"
    else
      [ ! -x "$TRACK" ] || "$TRACK" record-remove "$_worktree" >/dev/null 2>&1 </dev/null || true
    fi
  fi
  if [ "$_made_branch" -eq 1 ] && [ "$ul_maybe_live" -eq 0 ]; then
    if [ "$ul_wt_left" -eq 1 ]; then
      warn "undo failed: the branch this dispatch created stays with its worktree: $_branch"
    elif ! git -C "$_repo_root" branch -D "$_branch" >/dev/null 2>&1 </dev/null; then
      warn "undo failed: could not delete the branch this dispatch created: $_branch"
    fi
  fi
  # A marker kept beside a session that may be running keeps a retry from
  # starting a second worker over it until the marker ages out.
  if [ "$_made_marker" -eq 1 ] && [ "$ul_maybe_live" -eq 0 ]; then
    "$MARKER" clear "$_spec_dir" "$_id" >/dev/null 2>&1 </dev/null \
      || warn "undo failed: could not clear the dispatch marker for task $_id under $_spec_dir"
  fi
  return 0
}

# --- confirm: the launch's outcome --------------------------------------------

# The startup wait: a poll every CONFIRM_INTERVAL seconds, for at most
# CONFIRM_CAP seconds. A real worker reaches SessionStart within a few seconds;
# the cap leaves room for a slow plugin load without holding an /orchestrate
# dispatch for long. The seams only shorten them, for the launch fixtures.
CONFIRM_INTERVAL=1
case ${PLANWRIGHT_DISPATCH_CONFIRM_INTERVAL:-} in
  0.[1-9]) CONFIRM_INTERVAL=$PLANWRIGHT_DISPATCH_CONFIRM_INTERVAL ;;
esac
CONFIRM_CAP=30
case ${PLANWRIGHT_DISPATCH_CONFIRM_CAP:-} in
  [1-9] | [12][0-9]) CONFIRM_CAP=$PLANWRIGHT_DISPATCH_CONFIRM_CAP ;;
esac

# store_confirms <fleet-home> <handle> <token> <since> — 0 when the attention
# store holds a row for <handle> carrying `launch:<token>`, stamped no earlier
# than <since>; 1 when it does not (a missing store is an empty one); 2 when
# the store cannot be read.
store_confirms() {
  [ -n "$1" ] || return 2
  sc_store="$1/attention/state"
  [ -e "$sc_store" ] || return 1
  [ -f "$sc_store" ] && [ -r "$sc_store" ] || return 2
  sc_hit=$(awk -F "$TAB" -v w="$2" -v r="launch:$3" -v s="$4" '
    ($1 "") == (w "") && ($9 "") == r && $4 ~ /^[0-9]+$/ && ($4 + 0) >= (s + 0) { f = 1 }
    END { print (f ? "y" : "") }' "$sc_store" 2>/dev/null) || return 2
  [ "$sc_hit" = y ]
}

# confirm_wait <session> <handle> <token> <since> <fleet-home> — wait for the
# worker's startup confirmation (D-15); sets CONFIRM_OUTCOME to started,
# failed-at-startup, or started-unconfirmed, and CONFIRM_WHY. Each poll reads
# the store first, then asks tmux about the session. Only tmux's definite
# answer that no session holds the name ends the wait as failed; no server
# left running counts, since the server that just created the session has
# exited with it. A silent server or an unreadable store is never taken for
# death, and once a tmux call outlives its bound tmux is not asked again, so
# a wedged server costs the wait one bound, not one per poll.
# An empty token or an unknown <since> can never confirm. A worker that
# confirms and exits between two polls has already replaced its token row
# with a later state, so it reads as failed; the poll keeps that window short.
confirm_wait() {
  cw_session=$1
  cw_handle=$2
  cw_token=$3
  cw_since=$4
  cw_home=$5
  cw_can=1
  [ -n "$cw_token" ] && [ "$cw_since" != unknown ] || cw_can=0
  cw_deadline=''
  cw_now=$(now_seconds)
  [ -z "$cw_now" ] || cw_deadline=$((cw_now + CONFIRM_CAP))
  cw_polls=$(awk -v c="$CONFIRM_CAP" -v i="$CONFIRM_INTERVAL" 'BEGIN { print int(c / i) + 1 }')
  cw_tmux_hung=0
  while :; do
    cw_unsure=''
    cw_store=1
    if [ "$cw_can" -eq 1 ]; then
      store_confirms "$cw_home" "$cw_handle" "$cw_token" "$cw_since"
      cw_store=$?
    fi
    if [ "$cw_store" -eq 0 ]; then
      CONFIRM_OUTCOME=started
      CONFIRM_WHY="the worker confirmed its startup"
      return 0
    fi
    if [ "$cw_store" -eq 2 ]; then
      cw_unsure="the attention store could not be read"
    elif [ -z "$TMUX_BIN" ] || [ "$LIVENESS_SKIP_TMUX" = 1 ] || [ "$cw_tmux_hung" -eq 1 ]; then
      cw_unsure="tmux could not be asked about the session"
    else
      session_probe "$cw_session"
      case $? in
        1)
          CONFIRM_OUTCOME=failed-at-startup
          CONFIRM_WHY="the worker's session ended before the worker confirmed its startup"
          return 0
          ;;
        2)
          cw_unsure="tmux could not say whether the session runs"
          [ "$TB_RC" -ne 124 ] || cw_tmux_hung=1
          ;;
      esac
    fi
    cw_polls=$((cw_polls - 1))
    [ "$cw_polls" -gt 0 ] || break
    if [ -n "$cw_deadline" ]; then
      cw_now=$(now_seconds)
      [ -z "$cw_now" ] || [ "$cw_now" -lt "$cw_deadline" ] || break
    fi
    sleep "$CONFIRM_INTERVAL"
  done
  CONFIRM_OUTCOME=started-unconfirmed
  if [ -n "$cw_unsure" ]; then
    CONFIRM_WHY="no startup confirmation arrived within ${CONFIRM_CAP}s and $cw_unsure"
  elif [ "$cw_can" -eq 0 ]; then
    CONFIRM_WHY="the launch token or start time is unknown, so the startup cannot be confirmed"
  else
    CONFIRM_WHY="the session is up but no startup confirmation arrived within ${CONFIRM_CAP}s"
  fi
  CONFIRM_WHY="$CONFIRM_WHY; the worker is placed and must not be re-dispatched"
}

# now_seconds — the epoch in whole seconds, or empty when the clock cannot be
# read.
now_seconds() {
  ns_t=$(date +%s 2>/dev/null) || ns_t=''
  case $ns_t in
    '' | *[!0-9]*) ns_t='' ;;
  esac
  printf '%s' "$ns_t"
}

# confirm_report — print the confirm lines for the last confirm_wait.
confirm_report() {
  printf 'confirm\toutcome\t%s\n' "$CONFIRM_OUTCOME"
  printf 'confirm\tsession\t%s\n' "$1"
  printf 'confirm\thandle\t%s\n' "$2"
  printf 'confirm\treason\t%s\n' "$CONFIRM_WHY"
}

# confirm_exit — the exit status of the last confirm_wait's outcome.
confirm_exit() {
  case $CONFIRM_OUTCOME in
    started) exit 0 ;;
    failed-at-startup) exit 16 ;;
    *) exit 14 ;;
  esac
}

do_confirm() {
  dc_session=''
  dc_handle=''
  dc_since=''
  dc_token=''
  while [ "$#" -gt 0 ]; do
    case $1 in
      --session | --handle | --since | --token)
        [ "$#" -ge 2 ] || usage
        case $1 in
          --session) dc_session=$2 ;;
          --handle) dc_handle=$2 ;;
          --since) dc_since=$2 ;;
          --token) dc_token=$2 ;;
        esac
        shift 2
        ;;
      *) usage ;;
    esac
  done
  valid_session_name "$dc_session" || {
    warn "confirm: invalid session name"
    exit 2
  }
  case $dc_handle in
    '' | -* | *[!A-Za-z0-9._=@:-]*)
      warn "confirm: invalid handle"
      exit 2
      ;;
  esac
  case $dc_since in
    '') dc_since=unknown ;;
    unknown) ;;
    *[!0-9]*)
      warn "confirm: --since must be epoch seconds"
      exit 2
      ;;
  esac
  case $dc_token in
    '') ;;
    *[!0-9a-f]*)
      warn "confirm: --token must be 16 to 64 lowercase hex digits"
      exit 2
      ;;
    *)
      [ "${#dc_token}" -ge 16 ] && [ "${#dc_token}" -le 64 ] || {
        warn "confirm: --token must be 16 to 64 lowercase hex digits"
        exit 2
      }
      ;;
  esac
  # tmux as the launch resolved it; one that does not resolve is never asked,
  # so its silence cannot read as a dead session.
  resolve_tmux_bin || :
  dc_home=$(/bin/sh "$FLEET_STATE" root 2>/dev/null </dev/null) || dc_home=''
  confirm_wait "$dc_session" "$dc_handle" "$dc_token" "$dc_since" "$dc_home"
  confirm_report "$dc_session" "$dc_handle"
  confirm_exit
}

# --- Entry -------------------------------------------------------------------

[ "$#" -ge 1 ] || usage
sub=$1
shift
case $sub in
  dispatch) do_dispatch "$@" ;;
  attach) do_attach "$@" ;;
  confirm) do_confirm "$@" ;;
  check-session-name)
    [ "$#" -eq 1 ] || usage
    valid_session_name "$1" || exit 10
    ;;
  *)
    warn "unknown subcommand: $sub"
    usage
    ;;
esac
