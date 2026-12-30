#!/bin/sh
# offload-dispatch.sh — the /offload dispatch primitive (execution-backends
# Task 6; D-1, REQ-C1.5).
#
# /offload (skills/offload/SKILL.md) selects a rung per the work-placement
# axioms (doctrine/work-placement.md) and dispatches through the backend seam.
# This script is the seam's shell-drivable half: it performs the dispatch for
# the rungs a script can drive and emits the standardized WORKER REPORT — the
# handle plus an observe/attach hint appropriate to the selected backend, per
# its advertised set in the capability contract
# (doctrine/backend-capability-contract.md). A rung with no observe surface
# reports that FACT (act on the completion signal), never an invented hint;
# a failed dispatch produces a visible failure report and a nonzero exit,
# never a silent drop (REQ-C1.5).
#
# Usage:
#   offload-dispatch.sh dispatch <backend> <prompt-file> [--unit <id>]
#       [--key <selection-key>] [--strict-tier] [--profile <kind>]
#       [--name <name>] [--scope <scope>] [--keep-config-env]
#       [--goal <goal>] [--reason <words>]
#       Dispatch the petition in <prompt-file> to <backend> and emit the
#       report. Drivable rungs:
#         tmux   — `tmux new-window -d` running an interactive `claude` worker
#                  in the caller's cwd, through fleet-dispatch-env.sh, which
#                  turns prompt suggestions off so a pane capture shows only
#                  what someone typed. With or without --profile, the session
#                  is pinned to this install's root (the installed copy's,
#                  when run from an older cached one) and drops the tower
#                  and worker identities and the mission-control row token the
#                  tmux server's environment may carry. The window id is the
#                  handle. The petition travels as a FILE READ inside the
#                  spawned shell (`cat` of a fixed argv path), never spliced
#                  into the command line, and no send-keys path exists here
#                  (the never-impersonate discipline, orchestrate-relay.sh).
#                  Refused (exit 2, nothing recorded) from a working directory
#                  whose path holds a `#`, which tmux does not take literally.
#         print  — spawn deferred to the human: print the exact launch
#                  command, through the same wrapper; no process exists until
#                  the human runs it.
#       Visibly refused (exit 2, diagnostic on stderr): `subagent` (harness-
#       native — the skill dispatches via its harness Agent tool, then calls
#       `report`), `in-session` (inline work, nothing to dispatch), and the
#       session-grade rows `stream-json-persistent` / `headless-oneshot` —
#       `/offload` drives the tmux and print rungs; the session-grade backends
#       have their own dispatch primitives, driven through `/orchestrate`
#       (fleet-dispatch-headless.sh, fleet-streamjson.sh), not this skill.
#
#       --goal names the goal on the operator's list the work moves and
#       --reason why it moves none. Once the core's launch rules are switched
#       on (docs/core-rewrite/launch-rules.md) and a goals list is set, a
#       dispatch under the worker profile, or under none, gives one or takes that of its work or of the
#       session dispatching it, and is refused with neither (exit 7). Under
#       the same switch a task of a signed spec, named by --scope or by the
#       petition's opening /execute-task line, starts only through /orchestrate.
#
#       Options, for a caller that launches a session kind rather than a
#       petition (scripts/mission-control-launch.sh):
#         --key <selection-key>  resolve the launch tier at this allocation
#                    key instead of `offload`
#         --strict-tier  refuse (exit 6) where an unreachable allocation store
#                    would otherwise launch at the ambient tier
#         --profile worker|tower|mission-control  (tmux only) launch with
#                    that shipped settings profile, resolved by
#                    scripts/fleet-launch-profile.sh, and accept inbound
#                    messages, which a launch without it does not ask for; an
#                    unreadable profile refuses the dispatch (exit 2)
#         --mc-token <token>  (tmux only) the mission-control launcher's
#                    row token, letters, digits and . _ -; handed to a
#                    mission-control-profile window alone, and the only
#                    source of one (an inherited PLANWRIGHT_MC_TOKEN is
#                    dropped)
#         --name <name>  (tmux only) the session and window name, in the
#                    stream-json-persistent handle grammar
#         --remote-control <name>  (tmux only, mission-control profile only)
#                    start the session with Remote Control under <name>, in the
#                    stream-json-persistent handle grammar; any other profile
#                    refuses it (exit 2)
#         --keep-config-env  (tmux only) hand the window those of this
#                    process's config overlays that are set
#                    (PLANWRIGHT_LOCAL_CONFIG, PLANWRIGHT_CONFIG_DEFAULTS,
#                    PLANWRIGHT_ADOPTER_OVERLAY, PLANWRIGHT_CONFIG_STRICT_OVERLAYS),
#                    on its command line, since a window starts from the tmux
#                    server's environment
#         --scope <scope>  (tmux only) the worker scope a worker-profile
#                    session's identity carries beside --name (default
#                    offload); no other session is given a worker identity
#
#       A unit session launched headless (its launch record, read through
#       PLANWRIGHT_WORKER_SESSION_RECORD, says launch_backend=stream-json or
#       headless-oneshot and names a unit branch) is refused `tmux` (exit 2): an isolated step takes
#       its unit's own backend, and a tmux window would open in the operator's
#       session.
#
#   offload-dispatch.sh launch-backend
#       Print the backend the calling session was launched on, for an isolated
#       step to inherit: `stream-json-persistent` or `headless-oneshot` for a
#       headless launch, else `interactive`.
#
#   offload-dispatch.sh report <backend> <handle>
#       Emit the standardized report for an already-dispatched worker (the
#       harness-native rungs, or a re-report of a known handle). Backends:
#       tmux, subagent.
#
# Report shape: TAB-separated `key<TAB>value` lines —
#   status    dispatched | prepared | reported | failed
#   backend   <name>
#   handle    <handle>  (or the no-process fact for `print`)
#   server    <pid>.<start time> of the tmux server that issued the window
#             id (tmux dispatch only, when tmux reported it)
#   observe   <read command, or the no-observe-surface fact>
#   attach    <attach hint, or the not-attachable fact>
#   launch    <exact command>            (print only)
#   reason    <failure reason>           (failed only)
# `report` emits `status reported`, never `dispatched`: it validates the
# handle's grammar but verifies no dispatch and no liveness, so its status
# asserts only that a report was produced for a caller-owned handle.
#
# Both launch forms pass `--` before the prompt (end-of-options, verified
# against the running CLI), so petition CONTENT beginning with a dash can
# never be parsed as a `claude` option. The prompt-file path is absolutized
# before dispatch so the later read (the spawned shell's, or the human's for
# `print`) is cwd-independent, and the spawned shell refuses to launch on a
# failed read rather than starting an empty-petition worker. The interactive
# `claude` launches here are not `-p`-family sites, so the non-`--bare`
# launch pin (REQ-A1.5, D-12) does not apply to this script. Bare or safe
# mode asked for in the caller's environment is refused all the same (exit 2,
# before anything is registered), and the tmux window drops both variables.
#
# Exit codes: 0 success; 1 dispatch failed (failure report emitted); 3 the unit
# is withheld by the admission gate (nothing dispatched); 4 a malformed
# repo-tracked knob and 5 a broken install, the first propagated from the
# launch-tier resolver and the second also raised here when its plan is missing
# a row this reads or carries an out-of-enum tier; 2 usage /
# hostile input / refused backend / missing, empty, unreadable, or unsafe
# prompt file / a working directory the tmux rung refuses / a missing or
# unreadable sibling helper, or for print a launch wrapper that is not
# executable / internal resolution failure; 6 the allocation store is
# unreachable under --strict-tier; 7 the core's launch rules hold it (nothing
# dispatched).
#
# Portable POSIX sh + coreutils (bash 3.2 / BSD compatible): no eval, input
# treated as data only (REQ-K1.5). Pathname expansion is disabled (set -f) so
# a token like `*` is taken literally and refused by the grammar, never
# expanded.
set -uf

LC_ALL=C
export LC_ALL
unset CDPATH

me=offload-dispatch

# Resolve this script's directory so the sibling echo-safety helper is found
# regardless of the caller's working directory.
script_dir=$(cd "$(dirname "$0")" && pwd) || {
  printf '%s\n' "$me: cannot resolve the script's own directory" >&2
  exit 2
}
echo_safety="$script_dir/echo-safety.sh"
if [ ! -f "$echo_safety" ] || [ ! -r "$echo_safety" ]; then
  printf '%s\n' "$me: required helper echo-safety.sh missing or not readable" >&2
  exit 2
fi
# shellcheck source=scripts/echo-safety.sh
. "$echo_safety"

# The model roster the emission-boundary check below reads. Sourced rather than
# spelled again: a literal copy here would refuse a legitimately-added model as
# "out of enum" the moment the roster grows, which is a broken-install exit on
# a healthy install.
ladder="$script_dir/allocation-ladder.sh"
if [ ! -r "$ladder" ]; then
  printf '%s\n' "$me: required helper $ladder missing or not readable" >&2
  exit 2
fi
# shellcheck source=scripts/allocation-ladder.sh
. "$ladder"
tmux_identity="$script_dir/tmux-identity-lib.sh"
if [ ! -r "$tmux_identity" ]; then
  printf '%s\n' "$me: required helper $tmux_identity missing or not readable" >&2
  exit 2
fi
# shellcheck source=scripts/tmux-identity-lib.sh
. "$tmux_identity"
launch_rules="$script_dir/launch-rules-lib.sh"
if [ ! -r "$launch_rules" ]; then
  printf '%s\n' "$me: required helper $launch_rules missing or not readable" >&2
  exit 2
fi
# shellcheck source=scripts/launch-rules-lib.sh
. "$launch_rules"

# od_in_roster <value> <space-separated roster>: 0 when the value is a member,
# or the `inherit` sentinel — which is not a tier but a legal plan row meaning
# "apply nothing". `set -f` keeps the unquoted $2 word-split from globbing, so
# a token like `*` is compared literally rather than expanded.
od_in_roster() {
  [ "$1" = inherit ] && return 0
  for od_m in $2; do
    [ "$1" = "$od_m" ] && return 0
  done
  return 1
}

# The launch-tier plan comes from the shared apply layer, never from a local
# copy of the selection rules (model-allocation D-5, REQ-B1.1).
apply_helper="$script_dir/allocation-apply.sh"

# A literal newline, for the prompt-file path safety check below.
nl='
'

# The tmux stderr-capture file (cmd_dispatch), cleaned on any exit — including
# a signal landing inside the tmux call — via the sibling trap idiom
# (obs-record.sh): EXIT does the cleanup, INT/TERM route through it.
tmux_err=
trap '[ -z "$tmux_err" ] || rm -f "$tmux_err"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

usage() {
  printf '%s\n' "$me: usage: $me <dispatch <backend> <prompt-file> [--unit <id>] [--key <selection-key>] [--strict-tier] [--profile <kind>] [--mc-token <token>] [--name <name>] [--scope <scope>] [--keep-config-env] [--goal <goal>] [--reason <words>] | report <backend> <handle> | launch-backend>" >&2
}

# --------------------------------------------------------------------------
# Launch-tier resolution (model-allocation Task 6; D-4, D-10, REQ-B1.1,
# REQ-B1.2). Every dispatch consults the shared resolver before it launches,
# and applies what the selected backend advertises it can set. With the shipped
# `inherit` default nothing is applied and the launch is exactly today's, with
# an audit row saying it inherited (D-13).
#
# Sets TIER_MODEL and TIER_EFFORT to a value to apply, or `inherit` to apply
# nothing. Never builds a command line: the caller splices these in as discrete
# argv elements.
# --------------------------------------------------------------------------
TIER_MODEL=inherit
TIER_EFFORT=inherit
D_KEY=offload
D_STRICT=0
D_PROFILE=''
D_MC_TOKEN=''
D_NAME=''
D_REMOTE_CONTROL=''
D_SCOPE=offload
D_SCOPE_SET=0
D_KEEP_ENV=0

resolve_tier() {
  # $1 backend, $2 unit
  if [ ! -r "$apply_helper" ]; then
    printf '%s\n' "$me: required helper $apply_helper missing or not readable" >&2
    exit 2
  fi
  rt_plan=$(/bin/sh "$apply_helper" plan --key "$D_KEY" --backend "$1" --unit "$2")
  rt_rc=$?
  if [ "$rt_rc" -eq 6 ] && [ "$D_STRICT" = 1 ]; then
    printf '%s\n' "$me: dispatch: the allocation store is unreachable, so no launch tier resolves; --strict-tier refuses the dispatch" >&2
    exit 6
  fi
  if [ "$rt_rc" -ne 0 ]; then
    # ONLY an unreachable allocation store degrades, and it says so on its own
    # exit code (6). That is an availability question: refusing to dispatch
    # work because an audit store is missing trades a real capability for a
    # bookkeeping one, so the posture is the ledger's own degraded mode
    # (REQ-F1.1) — launch at the ambient tier, surfaced, never silent.
    #
    # Everything else is FATAL. A rejected argument, a withheld unit, a
    # malformed knob, a broken install and a failed audit write are all
    # different faults, and laundering any of them through the degrade branch
    # would produce exactly the unaudited ambient launch REQ-B1.2 exists to
    # prevent — while blaming a store that was never touched.
    if [ "$rt_rc" -ne 6 ]; then
      case "$rt_rc" in
        3) printf '%s\n' "$me: dispatch: the unit is withheld by the admission gate; not dispatching" >&2 ;;
        *) printf '%s\n' "$me: dispatch: could not resolve a launch tier (allocation-apply exit $rt_rc)" >&2 ;;
      esac
      exit "$rt_rc"
    fi
    printf '%s\n' "$me: dispatch: the allocation store is unreachable; launching at the ambient model and effort with the tier unrecorded (degraded)" >&2
    TIER_MODEL=inherit
    TIER_EFFORT=inherit
    return 0
  fi
  TIER_MODEL=$(printf '%s\n' "$rt_plan" | awk -F '\t' '$1 == "model" { print $2 }')
  TIER_EFFORT=$(printf '%s\n' "$rt_plan" | awk -F '\t' '$1 == "effort" { print $2 }')
  # A plan that exits 0 without the rows this reads is a resolver from another
  # version, not a bad argument. Named before the enum check so the diagnostic
  # says the row is absent rather than calling an empty value out-of-enum.
  if [ -z "$TIER_MODEL" ] || [ -z "$TIER_EFFORT" ]; then
    printf '%s\n' "$me: dispatch: the resolver's plan is missing a model or effort row — broken or outdated install" >&2
    exit 5
  fi
  # Emission-boundary enum check, the same posture as the prompt-file charset
  # check below: these values become argv elements and, for the print rung,
  # words of a command a human runs. A value outside the closed enum means a
  # broken install upstream, and it stops here rather than being emitted — on
  # the install exit code, not the usage one this used to borrow.
  if ! od_in_roster "$TIER_MODEL" "$ALLOC_MODELS"; then
    printf '%s\n' "$me: dispatch: the resolver returned an out-of-enum model — broken or outdated install" >&2
    exit 5
  fi
  if ! od_in_roster "$TIER_EFFORT" "$ALLOC_EFFORTS"; then
    printf '%s\n' "$me: dispatch: the resolver returned an out-of-enum effort — broken or outdated install" >&2
    exit 5
  fi
}

# The unit a dispatch records its allocation against. The caller names it with
# `--unit`; absent that, it is derived from the petition file so a dispatch
# still lands in a ledger of its own rather than a shared bucket.
derive_unit() {
  du_v="offload:$(basename -- "$1")"
  case $du_v in
    *[!A-Za-z0-9._=@:-]*) du_v='' ;;
  esac
  if [ -z "$du_v" ] || [ "${#du_v}" -gt 128 ]; then
    du_v="offload:petition"
  fi
  printf '%s' "$du_v"
}

# Per-backend handle grammar, mirroring orchestrate-relay.sh: input is DATA —
# a case-glob whitelist, never evaluated. Empty, leading-dash (option
# injection), and over-length tokens are refused first; then the per-backend
# charset, which excludes whitespace, quotes, `$`, backtick, `;` `|` `&`,
# parentheses, redirects, glob metacharacters, and the newline.
valid_handle() {
  case "$2" in
    '') return 1 ;;
    -*) return 1 ;;
  esac
  [ "${#2}" -le 128 ] || return 1
  case "$1" in
    tmux)
      case "$2" in
        *[!A-Za-z0-9_@%:./-]*) return 1 ;;
      esac
      ;;
    subagent)
      case "$2" in
        *[!A-Za-z0-9_.-]*) return 1 ;;
      esac
      ;;
    *) return 1 ;;
  esac
  return 0
}

# A prompt file must be a readable, non-empty regular file whose path is safe
# to place inside a single-quoted shell literal in an emitted command (no
# single quote, no newline, no control byte) — mirroring orchestrate-relay's
# message-file check. The skill writes the petition to a temp file it
# controls; this guards the emission boundary regardless.
valid_promptfile() {
  [ -f "$1" ] || return 1
  [ -r "$1" ] || return 1
  [ -s "$1" ] || return 1
  case "$1" in
    *"'"*) return 1 ;;
    *"$nl"*) return 1 ;;
  esac
  [ "$(printf '%s' "$1" | tr -d '\000-\037\177\200-\237')" = "$1" ] || return 1
  return 0
}

reject_handle() {
  printf '%s\n' "$me: refusing invalid $1 handle (validated before use, never interpolated)" >&2
  exit 2
}

# register_dispatch <handle> <backend> [<death-handle>] — write the dispatch
# record through the one registration seam (fleet-lifecycle-closure Task 3;
# REQ-E1.1, REQ-E1.4). Best-effort BY CONTRACT: the exit is discarded so a
# registry that cannot be written never fails a dispatch that already
# succeeded, while stderr is deliberately NOT discarded — a dispatch the fleet
# has no record of is exactly the leak this bundle exists to close, and the
# operator has to be able to see it happen.
#
# Readable, not executable: the call is `/bin/sh <path>`, so the exec bit is
# not what it depends on, and gating on `-x` would let a checkout with
# core.fileMode=false silently switch registration off with nothing on stderr.
register_dispatch() {
  rd_reg="$script_dir/fleet-register.sh"
  if [ ! -r "$rd_reg" ]; then
    printf '%s\n' "$me: cannot register $1: $rd_reg is missing or unreadable; this worker will not appear in the fleet inventory" >&2
    return 0
  fi
  rd_death=${3:-}
  set -- --handle "$1" --scope offload --backend "$2"
  [ -n "$rd_death" ] && set -- "$@" --death-handle "$rd_death"
  /bin/sh "$rd_reg" "$@" >/dev/null </dev/null || true
}

# offload_handle <prefix> — a handle unique over TIME, not just within this
# process. A bare `$$` recycles within hours on a busy host, and the registry is
# last-record-wins per handle: a later dispatch drawing the same pid would
# silently mask an earlier record, which for the print rung is the only evidence
# that unit exists at all (REQ-D1.8).
offload_handle() {
  oh_now=$(date +%s 2>/dev/null) || oh_now=0
  case $oh_now in
    '' | *[!0-9]*) oh_now=0 ;;
  esac
  printf '%s-%s-%s\n' "$1" "$oh_now" "$$"
}

# Emit the observe/attach hint pair for a backend, per its advertised set in
# the capability contract: tmux advertises can_observe=true and
# interactive=true; subagent advertises neither, so its report carries the
# facts, not invented hints.
emit_hints() {
  case "$1" in
    tmux)
      printf "observe\ttmux capture-pane -p -t '%s'\n" "$2"
      printf "attach\ttmux select-window -t '%s'  (from outside tmux: tmux attach)\n" "$2"
      ;;
    subagent)
      printf 'observe\tnone: no observe surface on this rung; act on the completion signal\n'
      printf 'attach\tnone: in-harness worker, not human-attachable\n'
      ;;
    *)
      # Defensive: both callers whitelist first, so this arm is unreachable
      # today — it exists so a future backend addition fails loudly rather
      # than silently emitting a report missing its observe/attach lines.
      printf '%s\n' "$me: internal error: no hint arm for backend '$1'" >&2
      exit 2
      ;;
  esac
}

cmd_report() {
  backend=$1
  handle=$2
  case "$backend" in
    tmux | subagent) ;;
    *)
      printf '%s\n' "$me: report: unknown backend '$(sanitize_printable "$backend" "(unprintable)")'" >&2
      exit 2
      ;;
  esac
  valid_handle "$backend" "$handle" || reject_handle "$backend"
  # The subagent rung's ONLY seam (fleet-lifecycle-closure Task 3; REQ-E1.1).
  # Its spawn is harness-native — the skill dispatches through the harness Agent
  # tool and then calls `report` — so this is the single point at which a
  # subagent worker can enter the fleet's inventory, and leaving it out would
  # make "every dispatch seam registers" false for a rung that really does
  # produce a live worker. Its death handle is `none`: the subagent has no
  # separate OS process, it dies with the tower, and the capability contract
  # marks the whole process-tree class trivial for this rung.
  #
  # A `report` for a tmux handle is a RE-report of a worker `dispatch` already
  # registered, so it registers nothing: this subcommand verifies no dispatch
  # and no liveness, and a re-report is not evidence of a new one.
  [ "$backend" = subagent ] && register_dispatch "$handle" subagent none
  # `reported`, never `dispatched`: this subcommand verified no dispatch and
  # no liveness — only the handle's grammar (see the header contract).
  printf 'status\treported\n'
  printf 'backend\t%s\n' "$backend"
  printf 'handle\t%s\n' "$handle"
  emit_hints "$backend" "$handle"
}

# record_value <key>: the value of the one `<key>=` line of the calling
# session's launch record (PLANWRIGHT_WORKER_SESSION_RECORD), empty when there
# is no readable regular record or the key repeats. Read as data, never executed.
record_value() {
  rv_rec=${PLANWRIGHT_WORKER_SESSION_RECORD:-}
  [ -n "$rv_rec" ] && [ -f "$rv_rec" ] && [ ! -L "$rv_rec" ] && [ -r "$rv_rec" ] || return 0
  rv_val=$(sed -n "s/^$1=//p" "$rv_rec" 2>/dev/null)
  # A key the record repeats reads as unset, as the worker command guard reads it.
  case $rv_val in
    *"$nl"*) return 0 ;;
  esac
  printf '%s\n' "$rv_val"
}

# The backend the calling session was launched on, for an isolated step to
# inherit: a headless launch names its backend, anything else is interactive.
cmd_launch_backend() {
  case $(record_value launch_backend) in
    stream-json) printf '%s\n' stream-json-persistent ;;
    headless-oneshot) printf '%s\n' headless-oneshot ;;
    *) printf '%s\n' interactive ;;
  esac
}

# on_rules judge|watch: ask the core's launch rules about this dispatch.
on_rules() {
  case $1 in
    judge)
      set -- offload "$or_home" "$or_name" --kind "$D_PROFILE" --scope "$D_SCOPE" --brief "$promptfile" --dir "$(pwd -P)"
      [ -z "$or_branch" ] || set -- "$@" --branch "$or_branch"
      launch_rules_judge "$@"
      ;;
    watch)
      [ "$lr_off" = 1 ] || return 0
      set -- "$promptfile" offload "$or_home" "$or_name" --kind "$D_PROFILE" --scope "$D_SCOPE" --dir "$(pwd -P)"
      [ -z "$or_branch" ] || set -- "$@" --branch "$or_branch"
      launch_rules_watch "$@"
      ;;
  esac
}

cmd_dispatch() {
  backend=$1
  promptfile=$2
  unit=${3:-}
  # A unit session launched headless hosts its isolated step headless: a tmux
  # window would open in the operator's session. A launcher session (a hub, no
  # unit branch in its record) is not bound by this.
  if [ "$backend" = tmux ] && [ -n "$(record_value unit_branch)" ] \
    && [ "$(cmd_launch_backend)" != interactive ]; then
    printf '%s\n' "$me: dispatch: this session was launched headless ($(cmd_launch_backend)), so its isolated step is hosted headless, never in a tmux window; use the headless backend stream-json-persistent (scripts/fleet-streamjson.sh launch), or run the step in-session" >&2
    exit 2
  fi
  case "$backend" in
    tmux | print) ;;
    subagent)
      printf '%s\n' "$me: dispatch: subagent is harness-native — dispatch via the harness Agent tool, then run: $me report subagent <handle>" >&2
      exit 2
      ;;
    in-session)
      printf '%s\n' "$me: dispatch: in-session is inline work in the caller's own session — nothing to dispatch" >&2
      exit 2
      ;;
    stream-json-persistent | headless-oneshot)
      printf '%s\n' "$me: dispatch: '$backend' is a session-grade rung /offload does not drive (it dispatches the tmux and print rungs); the session-grade backends are dispatched through /orchestrate's own primitives" >&2
      exit 2
      ;;
    *)
      printf '%s\n' "$me: dispatch: unknown backend '$(sanitize_printable "$backend" "(unprintable)")'" >&2
      exit 2
      ;;
  esac
  # Absolutize the prompt-file path BEFORE validation so (a) the emission-
  # boundary charset check covers the exact string that is emitted or passed,
  # and (b) the later read — the spawned shell's, or the human's for `print`,
  # both of which happen in an arbitrary cwd — is cwd-independent.
  case "$promptfile" in
    /*) : ;;
    *)
      pf_dir=$(cd -- "$(dirname -- "$promptfile")" 2>/dev/null && pwd) || {
        printf '%s\n' "$me: dispatch: cannot resolve the prompt file's directory: '$(sanitize_printable "$promptfile" "(unprintable)")'" >&2
        exit 2
      }
      promptfile="$pf_dir/$(basename -- "$promptfile")"
      ;;
  esac
  if ! valid_promptfile "$promptfile"; then
    printf '%s\n' "$me: dispatch: prompt file missing, empty, unreadable, or unsafe: '$(sanitize_printable "$promptfile" "(unprintable)")'" >&2
    exit 2
  fi

  if [ "$backend" = print ] && { [ -n "$D_PROFILE" ] || [ -n "$D_NAME" ] || [ "$D_SCOPE_SET" = 1 ] || [ -n "$D_REMOTE_CONTROL" ] || [ "$D_KEEP_ENV" = 1 ]; }; then
    printf '%s\n' "$me: dispatch: --profile, --name, --scope, --remote-control and --keep-config-env apply to the tmux rung only" >&2
    exit 2
  fi
  if [ -n "$D_REMOTE_CONTROL" ] && [ "$D_PROFILE" != mission-control ]; then
    printf '%s\n' "$me: dispatch: --remote-control is for a mission-control profile session alone" >&2
    exit 2
  fi
  launch_env="$script_dir/fleet-dispatch-env.sh"
  # Every launch, profiled or not, runs through the wrapper: a pane capture
  # carries no colour, so without its pin a supervisor can read a prompt
  # suggestion as the operator's input.
  if [ ! -f "$launch_env" ] || [ ! -r "$launch_env" ]; then
    printf '%s\n' "$me: dispatch: $launch_env is missing or unreadable, so the session would start with prompt suggestions on and no planwright root; refusing" >&2
    exit 2
  fi
  # The tmux window hands the wrapper to /bin/sh; the printed line names it as
  # the command itself.
  if [ "$backend" = print ] && [ ! -x "$launch_env" ]; then
    printf '%s\n' "$me: dispatch: $launch_env is not executable, so the printed launch line would not run; refusing" >&2
    exit 2
  fi
  # Bare and safe mode skip every plugin hook. Neither rung takes launch
  # flags from the caller, so only the caller's environment can ask for one;
  # refused here, before anything is registered or spawned.
  /bin/sh "$launch_env" --check claude </dev/null >/dev/null || exit 2
  launch_settings=''
  if [ "$backend" = tmux ]; then
    cwd=$(pwd) || {
      printf '%s\n' "$me: dispatch: cannot resolve the current directory" >&2
      exit 2
    }
    # tmux does not take a `#` in a window's start directory literally.
    case $cwd in
      *'#'*)
        printf '%s\n' "$me: dispatch: the working directory's path holds a '#', which tmux does not take literally: '$(sanitize_printable "$cwd" "(unprintable)")'; dispatch from a directory without one" >&2
        exit 2
        ;;
    esac
    # A profile and the hooks it names come from this install: the wrapper
    # is pinned to the same root, which also drops a tower identity the tmux
    # server's environment may carry.
    launch_root=$(cd -- "$script_dir/.." 2>/dev/null && pwd -P) || {
      printf '%s\n' "$me: dispatch: cannot resolve this install's root for the launch" >&2
      exit 2
    }
    # Run from an older cached copy, the launch still pins the installed one.
    if [ -f "$script_dir/resolve-installed-roots.sh" ]; then
      lr_fresh=$(/bin/sh "$script_dir/resolve-installed-roots.sh" --fresh "$launch_root" 2>/dev/null </dev/null) || lr_fresh=''
      [ -z "$lr_fresh" ] || launch_root=$lr_fresh
    fi
  fi
  if [ -n "$D_PROFILE" ]; then
    launch_settings=$(/bin/sh "$script_dir/fleet-launch-profile.sh" "$D_PROFILE" --root "$launch_root" </dev/null) || exit 2
  fi

  # The launcher asks nothing of a mission control it is given no purpose for.
  if [ "$D_PROFILE" != mission-control ] || launch_purpose_given; then
    # With no fleet home nothing says the rules were ever live here, and the
    # core answers for them.
    or_home=$(/bin/sh "$script_dir/fleet-state.sh" root 2>/dev/null </dev/null) || or_home=/
    or_name=${D_NAME:-$(offload_handle offload)}
    or_branch=$(git symbolic-ref -q --short HEAD 2>/dev/null </dev/null) || or_branch=''
    on_rules judge || {
      printf '%s\n' "$me: dispatch: $lr_why" >&2
      exit 7
    }
  fi

  [ -n "$unit" ] || unit=$(derive_unit "$promptfile")
  resolve_tier "$backend" "$unit"

  case "$backend" in
    print)
      # Built before the registration, so a wrapper that cannot emit it leaves
      # no fleet record of a launch nobody was given (any launch-tier audit
      # row is already written).
      pf_launch=$(/bin/sh "$launch_env" --emit-launch claude </dev/null) || exit 2
      # A print-rung unit spawns nothing until a human runs the command, so its
      # dispatch record is the ONLY evidence it exists (REQ-D1.8) — which is
      # precisely why it is registered, with `none` as its death handle: this
      # rung has no process to attribute or terminate, and saying so is not the
      # same as leaving the column blank.
      register_dispatch "$(offload_handle print)" print none
      printf 'status\tprepared\n'
      printf 'backend\tprint\n'
      printf 'handle\tnone: no process exists until the human runs the launch command\n'
      # The printed command line IS this rung's launch, so a resolved tier has
      # to travel in it as its own words — that is what `print` advertising
      # tier_control means. The values are enum-checked at resolve_tier, so
      # nothing outside the closed model/effort sets can reach this line.
      pf_tier=''
      [ "$TIER_MODEL" = inherit ] || pf_tier="$pf_tier --model $TIER_MODEL"
      [ "$TIER_EFFORT" = inherit ] || pf_tier="$pf_tier --effort $TIER_EFFORT"
      printf "launch\t%s%s -- \"\$(cat -- '%s')\"\n" "$pf_launch" "$pf_tier" "$promptfile"
      printf 'observe\tnone: spawn deferred to the human\n'
      printf 'attach\trun the launch command in your own terminal\n'
      on_rules watch
      return 0
      ;;
  esac

  # tmux: spawn a detached window running an interactive claude worker in the
  # caller's cwd. The petition is read from the prompt file INSIDE the spawned
  # shell via a fixed argv path — the content never appears on this command
  # line — with `--` pinning it as the prompt (never an option), and a failed
  # read refuses to launch rather than starting an empty-petition worker. The
  # printed window id is the stable handle. tmux's stderr is captured
  # SEPARATELY from the id: folding the streams together would turn a
  # successful spawn with stderr chatter into a false failure report over a
  # live, unreported worker.
  tmux_err=$(mktemp "${TMPDIR:-/tmp}/offload-dispatch-err.XXXXXX") || {
    printf '%s\n' "$me: dispatch: cannot create the stderr capture file" >&2
    exit 2
  }
  # A resolved tier reaches the worker as DISCRETE argv elements appended after
  # the prompt path, consumed by the spawned shell's `"$@"` — never spliced
  # into the `sh -c` script text, which is what the argv-discipline clause of
  # REQ-B1.2 is about. Built with `set --` so each flag and its value stay
  # separate words with no re-splitting anywhere in the path.
  # The launch runs through the dispatch-env wrapper, which turns prompt
  # suggestions off and exports the planwright root a profile's hooks name,
  # then the CLI. It is named to /bin/sh, never as `env`'s own command word:
  # `env` takes a word holding `=` for an assignment and would run the CLI bare.
  win_name="offload-$$"
  [ -z "$D_NAME" ] || win_name=$D_NAME
  set -- offload-worker "$promptfile"
  # The same four the launcher scrubs (mission-control-launch.sh); keep the
  # two lists in step.
  if [ "$D_KEEP_ENV" = 1 ]; then
    set -- "$@" env
    [ -z "${PLANWRIGHT_LOCAL_CONFIG+x}" ] || set -- "$@" "PLANWRIGHT_LOCAL_CONFIG=$PLANWRIGHT_LOCAL_CONFIG"
    [ -z "${PLANWRIGHT_CONFIG_DEFAULTS+x}" ] || set -- "$@" "PLANWRIGHT_CONFIG_DEFAULTS=$PLANWRIGHT_CONFIG_DEFAULTS"
    [ -z "${PLANWRIGHT_ADOPTER_OVERLAY+x}" ] || set -- "$@" "PLANWRIGHT_ADOPTER_OVERLAY=$PLANWRIGHT_ADOPTER_OVERLAY"
    [ -z "${PLANWRIGHT_CONFIG_STRICT_OVERLAYS+x}" ] || set -- "$@" "PLANWRIGHT_CONFIG_STRICT_OVERLAYS=$PLANWRIGHT_CONFIG_STRICT_OVERLAYS"
  fi
  # The window starts from the tmux server's environment, not this one, so a
  # bare or safe mode that server carries from whichever session started it
  # is dropped here rather than checked above.
  set -- "$@" env -u CLAUDE_CODE_SIMPLE -u CLAUDE_CODE_SAFE_MODE
  # The wrapper keeps an identity the tmux server's environment carries, so
  # it is dropped here; a named worker's own is set by --identity below.
  set -- "$@" env -u PLANWRIGHT_WORKER_HANDLE -u PLANWRIGHT_WORKER_SCOPE -u PLANWRIGHT_WORKER_LAUNCH_TOKEN \
    -u PLANWRIGHT_SESSION_HANDLE
  set -- "$@" /bin/sh "$launch_env" --root "$launch_root"
  [ -z "$D_PROFILE" ] || set -- "$@" --inbound accept
  # Only a worker carries the worker identity its hooks key on.
  [ "$D_PROFILE" != worker ] || [ -z "$D_NAME" ] || set -- "$@" --identity "$D_NAME" "$D_SCOPE"
  # The mission-control launcher's row token is taken only as its explicit
  # --mc-token, never from this environment, and rides the argv into a
  # mission-control session alone: a tmux window starts from the server's
  # environment, so every other window drops one that carries it.
  if [ "$D_PROFILE" = mission-control ] && [ -n "$D_MC_TOKEN" ]; then
    set -- "$@" env "PLANWRIGHT_MC_TOKEN=$D_MC_TOKEN"
  else
    set -- "$@" env -u PLANWRIGHT_MC_TOKEN
  fi
  set -- "$@" claude
  [ -z "$D_PROFILE" ] || set -- "$@" --settings "$launch_settings"
  [ -z "$D_NAME" ] || set -- "$@" --name "$D_NAME"
  [ -z "$D_REMOTE_CONTROL" ] || set -- "$@" --remote-control "$D_REMOTE_CONTROL"
  [ "$TIER_MODEL" = inherit ] || set -- "$@" --model "$TIER_MODEL"
  [ "$TIER_EFFORT" = inherit ] || set -- "$@" --effort "$TIER_EFFORT"
  # shellcheck disable=SC2016 # single quotes are deliberate: $1/$@ expand in
  # the SPAWNED shell (argv-passed prompt path and launch words), never here —
  # no content splicing.
  # The id comes back with the server that issued it and the name the window
  # got, so every record of it is pinned to both: a restarted tmux server
  # reissues ids from @0.
  created=$(tmux new-window -d -P -F "#{window_id} $TMUX_SERVER_FORMAT #{window_name}" -n "$win_name" -c "$cwd" \
    /bin/sh -c 'p=$(cat -- "$1") || exit 1; shift; exec "$@" -- "$p"' \
    "$@" 2>"$tmux_err")
  rc=$?
  # Anything but `<id> <server> <name>` is taken whole, so an unusable
  # reply still fails the id check below.
  handle=$created server='' tname=''
  case $created in
    *' '*' '*)
      c_rest=${created#* }
      if tmux_valid_server "${c_rest%% *}"; then
        handle=${created%% *}
        if [ "${c_rest#* }" = "$win_name" ] && tmux_valid_name "$win_name"; then
          server=${c_rest%% *} tname=$win_name
        fi
      fi
      ;;
  esac
  err_text=$(cat "$tmux_err" 2>/dev/null)
  rm -f "$tmux_err"
  if [ "$rc" -ne 0 ]; then
    [ -n "$err_text" ] || err_text="(no output)"
    printf 'status\tfailed\n'
    printf 'backend\ttmux\n'
    printf 'reason\ttmux new-window exited %s: %s\n' "$rc" "$(sanitize_printable "$err_text" "(unprintable)")"
    printf '%s\n' "$me: dispatch failed: tmux new-window exited $rc" >&2
    exit 1
  fi
  if ! valid_handle tmux "$handle"; then
    printf 'status\tfailed\n'
    printf 'backend\ttmux\n'
    printf 'reason\ttmux returned an unusable window id\n'
    printf '%s\n' "$me: dispatch failed: tmux returned an unusable window id: '$(sanitize_printable "$handle" "(unprintable)")'" >&2
    exit 1
  fi
  # The death handle needs the window's SESSION as well as its id, asked of the
  # already-validated window id rather than reconstructed from a listing. A
  # session name outside the death-evidence token charset (it may carry a `:`
  # or `/`, which that predicate refuses) is left out rather than allowed to
  # sink the whole record: an inventory entry with one blank column beats no
  # entry at all.
  death=''
  sess=$(tmux display-message -p -t "$handle" '#{session_name}' 2>/dev/null) || sess=''
  # BOTH halves are checked against the death-evidence token charset, not just
  # the session: `valid_handle tmux` above admits `:` and `/`, which that
  # predicate refuses, so an unchecked window id would build a death handle the
  # store rejects — and a rejected field costs the WHOLE record rather than the
  # one column. An inventory entry with a blank column beats no entry at all.
  for tok in "$sess" "$handle"; do
    case $tok in
      '' | -* | *[!A-Za-z0-9._@%-]*)
        sess=''
        break
        ;;
    esac
    [ "${#tok}" -le 128 ] || {
      sess=''
      break
    }
  done
  [ -n "$sess" ] && death="tmux-window $sess $handle"
  [ -z "$death" ] || [ -z "$server" ] || death="$death $server $tname"
  register_dispatch "$handle" tmux "$death"
  printf 'status\tdispatched\n'
  printf 'backend\ttmux\n'
  printf 'handle\t%s\n' "$handle"
  [ -z "$server" ] || printf 'server\t%s\n' "$server"
  emit_hints tmux "$handle"
  on_rules watch
}

[ "$#" -ge 1 ] || {
  usage
  exit 2
}
sub=$1
shift
case "$sub" in
  dispatch)
    [ "$#" -ge 2 ] || {
      usage
      exit 2
    }
    d_backend=$1
    d_promptfile=$2
    shift 2
    d_unit=''
    while [ "$#" -gt 0 ]; do
      case $1 in
        --unit)
          [ "$#" -ge 2 ] || {
            usage
            exit 2
          }
          d_unit=$2
          shift 2
          ;;
        --key)
          [ "$#" -ge 2 ] || {
            usage
            exit 2
          }
          case $2 in
            '' | *[!a-z_]*)
              printf '%s\n' "$me: dispatch: refusing malformed --key '$(sanitize_printable "$2" "(unprintable)")'" >&2
              exit 2
              ;;
          esac
          D_KEY=$2
          shift 2
          ;;
        --strict-tier)
          D_STRICT=1
          shift
          ;;
        --keep-config-env)
          D_KEEP_ENV=1
          shift
          ;;
        --goal | --reason)
          [ "$#" -ge 2 ] || {
            usage
            exit 2
          }
          launch_purpose_arg "$1" "$2" || {
            printf '%s\n' "$me: dispatch: $lr_why" >&2
            exit 2
          }
          shift 2
          ;;
        --mc-token)
          [ "$#" -ge 2 ] || {
            usage
            exit 2
          }
          case $2 in
            '' | *[!A-Za-z0-9._-]*)
              printf '%s\n' "$me: dispatch: --mc-token is one token of letters, digits and . _ -" >&2
              exit 2
              ;;
          esac
          D_MC_TOKEN=$2
          shift 2
          ;;
        --profile)
          [ "$#" -ge 2 ] || {
            usage
            exit 2
          }
          case $2 in
            worker | tower | mission-control) D_PROFILE=$2 ;;
            *)
              printf '%s\n' "$me: dispatch: --profile names a shipped profile kind (worker, tower, mission-control), never a path" >&2
              exit 2
              ;;
          esac
          shift 2
          ;;
        --scope)
          [ "$#" -ge 2 ] || {
            usage
            exit 2
          }
          case $2 in
            '' | -* | . | .. | *[!A-Za-z0-9._=@:-]*)
              printf '%s\n' "$me: dispatch: refusing malformed --scope '$(sanitize_printable "$2" "(unprintable)")'" >&2
              exit 2
              ;;
          esac
          [ "${#2}" -le 128 ] || {
            printf '%s\n' "$me: dispatch: --scope exceeds 128 bytes" >&2
            exit 2
          }
          D_SCOPE=$2
          D_SCOPE_SET=1
          shift 2
          ;;
        --name)
          [ "$#" -ge 2 ] || {
            usage
            exit 2
          }
          /bin/sh "$script_dir/orchestrate-relay.sh" validate-handle stream-json-persistent "$2" 2>/dev/null || {
            printf '%s\n' "$me: dispatch: refusing a --name outside the session-name grammar" >&2
            exit 2
          }
          D_NAME=$2
          shift 2
          ;;
        --remote-control)
          [ "$#" -ge 2 ] || {
            usage
            exit 2
          }
          /bin/sh "$script_dir/orchestrate-relay.sh" validate-handle stream-json-persistent "$2" 2>/dev/null || {
            printf '%s\n' "$me: dispatch: refusing a --remote-control name outside the session-name grammar" >&2
            exit 2
          }
          D_REMOTE_CONTROL=$2
          shift 2
          ;;
        *)
          usage
          exit 2
          ;;
      esac
    done
    if [ -n "$d_unit" ]; then
      case $d_unit in
        *[!A-Za-z0-9._=@:-]*)
          printf '%s\n' "$me: dispatch: refusing malformed --unit '$(sanitize_printable "$d_unit" "(unprintable)")'" >&2
          exit 2
          ;;
      esac
      if [ "${#d_unit}" -gt 128 ]; then
        printf '%s\n' "$me: dispatch: --unit exceeds 128 bytes" >&2
        exit 2
      fi
    fi
    cmd_dispatch "$d_backend" "$d_promptfile" "$d_unit"
    ;;
  launch-backend)
    [ "$#" -eq 0 ] || {
      usage
      exit 2
    }
    cmd_launch_backend
    ;;
  report)
    [ "$#" -eq 2 ] || {
      usage
      exit 2
    }
    cmd_report "$1" "$2"
    ;;
  *)
    usage
    exit 2
    ;;
esac
