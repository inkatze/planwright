#!/bin/sh
# fleet-dispatch-headless.sh — the headless-oneshot dispatch primitive
# (execution-backends Task 3; D-3, D-12; REQ-A1.2, REQ-A1.5, REQ-A1.9).
#
# Launches one detached one-shot worker — `claude --print` in an existing
# worktree — and gives the tower two things the advertised set promises
# (doctrine/backend-capability-contract.md, `headless-oneshot` row): a
# COMPLETION SIGNAL it can consume, and POSITIVE-EVIDENCE-OF-DEATH liveness.
# There is no observe and no steer on this rung (can_observe=false,
# can_steer_inflight=false): the tower acts on the completion signal plus the
# liveness verdict, and ambiguity routes to the decision queue.
#
# WHAT A LAUNCH DOES.
#   1. Validates every token (spec/id grammars, worktree presence) BEFORE any
#      side effect; screens the passthrough args as a strict ALLOWLIST (see the
#      pins below); refuses a symlinked worktree (path-escape guard); and
#      fail-fast pre-checks that the launch can actually run (the wrapper is
#      executable and the worker CLI resolves) so a broken install is refused
#      HERE, not reported as a phantom dispatch that later reads as a death.
#   2. Guards the destructive reclaim against symlinked path components, sets a
#      077 umask (state files are owner-only), then writes the prompt (stdin) to
#      the unit's state dir — the prompt and task text travel as DATA end to end
#      (REQ-A1.9): stdin -> file -> the worker's stdin redirect. No token is
#      ever re-parsed by a shell: the runner re-invocation and the worker launch
#      are argv-vector calls, and fleet-dispatch-env.sh finishes with
#      `exec "$@"`.
#   3. Writes the durable `launched` marker, then re-invokes itself as the
#      detached RUNNER (`nohup ... &`), records the runner pid, and waits (a
#      bounded handshake) for the runner to signal readiness before reporting a
#      successful dispatch. Where full_suite_command is set, it also waits,
#      bounded, for the runner's session record, to show that option's warning
#      on its own stderr. The runner cds into the worktree, exports the
#      dispatch-time identity env
#      (PLANWRIGHT_WORKER_HANDLE=headless-<spec>-task-<id>,
#      PLANWRIGHT_WORKER_SCOPE=<spec>:<id>) so the worker's own session fires
#      hook-push liveness (hook_registration=true — fleet-liveness.sh
#      push-capable reads it from the contract), exports the spec root outside
#      the work repository its guard admits as a write zone
#      (worker-spec-root.sh; an inherited value is dropped), wraps the launch in
#      fleet-dispatch-env.sh (the ghost-text pin), feeds the prompt file on
#      stdin, and captures stdout/stderr.
#   4. The runner SUPERVISES the worker as a background child (not exec): it
#      traps TERM/INT to forward the signal to the worker, reap it, and write a
#      terminal completion record (143), so a graceful kill of the runner reads
#      as a completion rather than orphaning a live worker. When the worker
#      exits, the runner atomically writes the completion signal: `exit` =
#      `<rc> <epoch>`. `result.json` (the `--output-format json` result:
#      is_error, result text, session_id — the session persists and is
#      resumable) and `stderr.log` sit beside it. Only an untrappable SIGKILL of
#      the runner leaves the positive-evidence `died` verdict (the residual the
#      C1 torn-launch guard and /orchestrate's dispatch serialization contain).
#
# THE PINS (REQ-A1.5, D-12; the one-shot permission posture, REQ-A1.2).
#   - Passthrough args are a strict ESCALATION-PIN ALLOWLIST (REQ-A1.9), the
#     same policy as the sibling fleet-dispatch-worktree.sh: only `--model` /
#     `--effort` / `--fallback-model` / `--continue` / `--resume` are
#     sanctioned; every other flag — a permission escalation, a
#     sandbox-widening `--add-dir`, and the two posture-breakers below — is
#     refused (exit 2), never forwarded to the detached worker. The sanctioned
#     set is exactly the flags that select capability and cost; nothing that
#     touches permission or trust is ever on it.
#   - The launch NEVER passes `--bare`: at the verified CLI there is no
#     explicit inverse flag, so pinning non-`--bare` means never emitting the
#     flag, enforced here (a passthrough `--bare` is refused, exit 2, and
#     the dispatch-env wrapper's --check refuses `--safe-mode` and a true
#     CLAUDE_CODE_SIMPLE or CLAUDE_CODE_SAFE_MODE the same way) and by
#     the static launch-pin guard (tests/test-dispatch-launch-pin.sh), which
#     discovers `-p`-family launch sites by the long `--print` form this
#     primitive deliberately uses.
#   - The launch passes the worker profile (`--settings`, from the root the
#     env wrapper pins the worker to) and names the session after its handle
#     (`--name headless-<spec>-task-<id>`), with
#     PLANWRIGHT_MESSAGING_INBOUND=accept exported beside the identity; an
#     unreadable profile refuses the launch (exit 2) before anything is
#     placed (fleet-messaging D-8, D-19).
#   - The launch NEVER attaches a permission prompt tool (a passthrough
#     `--permission-prompt-tool` is refused): a one-shot has no pend path. An
#     unauthorized ask fails under `--print`'s non-interactive default and the
#     failure is VISIBLE — it lands in the captured result and the completion
#     signal fires — never an indefinite pend (verified live at CLI 2.1.218).
#
# WORKTREES. This primitive NEVER creates a worktree (the D-7 `git worktree`
# exception stays scoped to fleet-dispatch-worktree.sh): the tower creates the
# unit's worktree first — `fleet-dispatch-worktree.sh dispatch <spec> <id>
# --no-attach`, which creates the worktree without launching a worker — and
# passes it via --worktree.
#
# STATE. One dir per unit:
#   ${PLANWRIGHT_HEADLESS_STATE_DIR:-<spec-root>/<spec>/.orchestrate/headless}/<id>/
#     launched     launch epoch seconds (written BEFORE the runner backgrounds,
#                  so a torn launch is still ageable by the collision guard)
#     prompt       the worker's stdin (written from launch stdin)
#     pid          the detached runner's pid (the process liveness supervises)
#     started      the runner's readiness marker (its first durable act)
#     suite-warning  the recorder's full_suite_command warning, empty when none
#     recorded     the runner is past writing the session record
#     result.json  the worker's stdout (the --output-format json result)
#     stderr.log   the worker's stderr
#     exit         `<rc> <epoch>` — the completion signal (atomic, written last)
#     finish-error (only on a failed exit write) — marks a completed-but-
#                  unrecordable worker so status reports `unknown`, not `died`
#     scratch-root the worktree scratch root handed the worker as its TMPDIR,
#                  which only a final close removes
# All files are owner-only (umask 077). The default base sits under
# <spec-root>/<spec>/.orchestrate/ (gitignored runtime state, like the dispatch
# markers), so nothing here is ever committed.
#
# Usage (<spec> is the bare identifier or its `specs/<spec>` alias, with or
# without one trailing slash; scripts/spec-id-lib.sh):
#   fleet-dispatch-headless.sh launch <spec> <id> --worktree <dir>
#       [--repo-root <dir>] [-- <extra claude args...>]
#     Prompt text on stdin (required, non-empty). Prints the dispatch record:
#       headless<TAB>handle<TAB>headless-<spec>-task-<id>
#       headless<TAB>pid<TAB><runner-pid>
#       headless<TAB>state-dir<TAB><unit dir>
#     PLANWRIGHT_HEADLESS_CLAUDE overrides the worker CLI (default `claude`
#     on PATH) — the test shim seam, mirroring PLANWRIGHT_ORACLE_CLAUDE.
#   fleet-dispatch-headless.sh status <spec> <id> [--repo-root <dir>]
#     Consume the completion signal / liveness for one unit. Prints exactly
#     one line; the exit code is the verdict channel (sibling of
#     fleet-death-evidence.sh):
#       0  completed <rc>   completion signal present (rc = worker exit code;
#                           a non-zero rc is still a completed one-shot — the
#                           failure detail is in result.json/stderr.log)
#       6  ended <rc> <cause>    completion signal present, but result.json
#                           flags is_error: the run died on an error, named
#                           as scripts/worker-death.sh reads it
#       7  limited <rc> <vendor> the same, the error a vendor limit: the
#                           runner held the unit and engaged the throttle
#       1  running <pid>    positive evidence of life
#       3  died <pid>       the runner is demonstrably gone with no
#                           completion record (positive evidence via
#                           fleet-death-evidence.sh — never silence)
#       4  unknown          lost observability or a garbled record; the
#                           caller must refuse to treat this as death
#       5  absent           no dispatch record for this unit
#   fleet-dispatch-headless.sh stop <worker> [--repo-root <dir>] [--grace <secs>]
#       [--expect-dir <dir>] [--observe] [--final]
#     --final also removes, once the close completes, the worktree scratch
#     root the run recorded in <unit>/scratch-root (the close a reap makes);
#     an earlier-layout root a stream-json session still uses is left
#     (scripts/fleet-stop-lib.sh).
#     Close the worker named by its handle (`headless-<spec>-task-<id>`, the
#     handle `launch` prints): terminate the runner and everything under it,
#     SIGTERM then SIGKILL after the grace, and release its scratch temp and
#     attention record. The handle names a unit in whichever checkout the repo
#     root resolves to, so a caller holding evidence about one run passes its
#     unit directory as --expect-dir, and a handle resolving anywhere else is
#     refused (exit 2) before anything is signalled. The same verb, output, and exit codes as
#     `fleet-streamjson.sh stop`, through the close both rungs share
#     (scripts/fleet-stop-lib.sh): `stop <worker> stopped released=<classes>`,
#     `stop <worker> already-closed`, or
#     `stop <worker> partial released=<classes> held=<classes>`. A unit this
#     close terminated reads `completed 143` in `status`, the record the runner
#     writes when it is terminated gracefully; a unit whose run had already
#     ended keeps its own record, a `died` verdict included. The runner's pid
#     file seeds a close only on a host whose `ps` truncates argv, and never
#     once the unit carries a record. --observe is the same verb's
#     release-nothing form, as on the stream-json rung:
#     `stop <worker> would-release=<classes>` or `stop <worker> already-closed`.
#   (run-worker is the internal detached-runner entry point, not an API.)
#
# Exit codes: launch 0 dispatched; 2 usage / refused input (hostile token, an
# unsanctioned/posture-violating passthrough arg, a symlinked worktree or state
# path, a broken install — missing wrapper or CLI, empty prompt, missing
# worktree) — nothing launched; 3 already-in-flight (a live runner, an unknown
# liveness, or a recent torn-launch window — refuse to double-dispatch); 4 the
# runner failed to start (it exited before signalling readiness) — the state
# dir is cleaned. status: per the verdict table above. stop: 0 stopped,
# already-closed, or (--observe) would-release; 2 an invalid or unknown handle, a bad grace, a symlinked
# state path, a unit other than --expect-dir, or a process table the close could not read; 3 a close asked for
# from inside the worker's own process tree, refused rather than attempted; 6 a
# partial close, some class still held. Every subcommand exits 2 on a broken
# install missing spec-id-lib.sh.
#
# Portable POSIX sh + coreutils (bash 3.2 / BSD compatible): no eval, no jq
# (REQ-K1.5); every input treated as data. Pathname expansion is disabled
# (set -f), matching the dispatch-path house convention.
set -uf

LC_ALL=C
export LC_ALL
unset CDPATH

me=fleet-dispatch-headless
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
SELF="$script_dir/fleet-dispatch-headless.sh"
# The launch wrapper is overridable for tests (the fault-injection seam that
# exercises the launch-time executability pre-check); default is the sibling.
ENVWRAP="${PLANWRIGHT_HEADLESS_ENVWRAP:-$script_dir/fleet-dispatch-env.sh}"
EVIDENCE="$script_dir/fleet-death-evidence.sh"
WDEATH="$script_dir/worker-death.sh"
TAB=$(printf '\t')
FS="$script_dir/fleet-state.sh"
FA="$script_dir/fleet-attention.sh"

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
  printf '%s\n' "fleet-dispatch-headless: broken install: $(sanitize_printable "$script_dir")/spec-id-lib.sh is missing or not readable" >&2
  exit 2
fi

warn() {
  printf '%s\n' "fleet-dispatch-headless: $(sanitize_printable "$1")" >&2
}

usage() {
  cat >&2 <<'EOF'
usage: fleet-dispatch-headless.sh launch <spec> <id> --worktree <dir> [--repo-root <dir>] [-- <extra claude args>...]
       fleet-dispatch-headless.sh status <spec> <id> [--repo-root <dir>]
       fleet-dispatch-headless.sh stop <worker> [--repo-root <dir>] [--grace <secs>] [--expect-dir <dir>] [--observe] [--final]
(prompt text on stdin for launch)
EOF
  exit 2
}

# --- Token grammars (D-36), byte-identical to fleet-dispatch-worktree.sh -----

reject_dotdot() {
  case $1 in
    *..*) return 1 ;;
    *) return 0 ;;
  esac
}

valid_spec() {
  reject_dotdot "$1" || return 1
  case $1 in
    '' | *[!a-z0-9-]* | [!a-z0-9]*) return 1 ;;
    flight) return 1 ;; # the reserved flight branch segment (tower-front-door D-11)
  esac
  [ "${#1}" -le 64 ] || return 1
  return 0
}

valid_id() {
  reject_dotdot "$1" || return 1
  case $1 in
    '' | *[!0-9.]*) return 1 ;;
  esac
  printf '%s' "$1" | grep -Eq '^[0-9]+(\.[0-9]+)?$' || return 1
  return 0
}

# --- State-dir resolution ----------------------------------------------------
# $1 spec, $2 id, $3 repo-root (may be empty: the cwd's checkout, from
# resolve-root.sh repo --checkout, unless the env override names the base
# directly). Sets unit_dir, unit_base, and the containment anchors the guard
# below checks against: unit_root (the PHYSICAL spec root the repo resolves,
# which need not lie inside the repo) and unit_spec_dir. Both are empty under
# the env override — an operator-declared base is its own anchor, with no root
# to contain it within.
resolve_unit_dir() {
  if [ -n "${PLANWRIGHT_HEADLESS_STATE_DIR:-}" ]; then
    rud_base=$PLANWRIGHT_HEADLESS_STATE_DIR
    rud_root=''
    rud_spec_dir=''
  else
    rud_root=$3
    if [ -z "$rud_root" ]; then
      rud_root=$(/bin/sh "$script_dir/resolve-root.sh" repo --checkout 2>/dev/null || true)
    fi
    if [ -z "$rud_root" ] || [ ! -d "$rud_root" ]; then
      warn "cannot resolve repo root (pass --repo-root)"
      exit 2
    fi
    # Normalize to the PHYSICAL root (`pwd -P`, as the sibling
    # fleet-dispatch-worktree.sh does): the containment check in
    # guard_unit_containment compares physical paths, so a legitimate LOGICAL
    # root (macOS $TMPDIR /var -> /private/var, a symlink-reached checkout)
    # would otherwise fail the comparison and be refused.
    rud_phys=$(cd "$rud_root" 2>/dev/null && pwd -P) || {
      warn "repo root does not resolve: $rud_root"
      exit 2
    }
    rud_specs=$(cd "$rud_phys" && env -u PLANWRIGHT_REPO_ROOT /bin/sh "$script_dir/resolve-root.sh" spec) || {
      warn "cannot resolve the spec root for $rud_phys"
      exit 2
    }
    if [ ! -d "$rud_specs/$1" ]; then
      warn "spec bundle not found: $rud_specs/$1"
      exit 2
    fi
    rud_root=$(cd "$rud_specs" && pwd -P) || {
      warn "spec root does not resolve: $rud_specs"
      exit 2
    }
    rud_spec_dir="$rud_specs/$1"
    rud_base="$rud_spec_dir/.orchestrate/headless"
  fi
  unit_base=$rud_base
  unit_dir="$rud_base/$2"
  unit_root=$rud_root
  unit_spec_dir=$rud_spec_dir
}

# --- Launch-arg allowlist (REQ-A1.9, mirrors fleet-dispatch-worktree.sh) ------
# The two posture-breakers are named specifically (they cite the pin they
# violate); every other unsanctioned arg is refused by the default arm. The
# sanctioned set is exactly the sibling's: model selection and session
# continuation. Runs before any side effect, so a refused arg exits 2 with
# nothing launched.
validate_launch_extra() {
  while [ "$#" -gt 0 ]; do
    case $1 in
      --bare | --bare=* | -b)
        warn "refusing bare mode ($1): the non---bare launch pin (REQ-A1.5) forbids it at every worker launch site"
        exit 2
        ;;
      --safe-mode | --safe-mode=*)
        warn "refusing safe mode ($1): it skips every plugin hook, so no planwright guard would run in the session"
        exit 2
        ;;
      --permission-prompt-tool | --permission-prompt-tool=*)
        warn "refusing --permission-prompt-tool: a one-shot has no pend path (REQ-A1.2); an unauthorized ask must fail visibly in the result"
        exit 2
        ;;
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
        warn "launch flag has an empty value: $1"
        exit 2
        ;;
      --model=-* | --fallback-model=-*)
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
        if [ "$#" -ge 1 ]; then
          case $1 in
            -*) ;;
            *) shift ;;
          esac
        fi
        ;;
      --resume=* | -r=*) shift ;;
      *)
        warn "refusing unsanctioned launch arg (escalation-pin, REQ-A1.9): $1"
        exit 2
        ;;
    esac
  done
}

# --- Destructive-path containment guard (REQ-A1.9, mirrors the sibling) -------
# `rm -rf`/`mkdir -p` on the unit dir FOLLOW a symlinked path component, so a
# compromised checkout carrying a symlinked `<spec-root>/<spec>`, `.orchestrate`,
# or `headless` (or a hostile PLANWRIGHT_HEADLESS_STATE_DIR) could make the
# reclaim delete or create OUTSIDE the intended base. Refuse a symlinked
# component or leaf, materialize the base as a REAL directory, and confirm the
# base physically resolves UNDER the spec root — fail closed. $1 = base dir,
# $2 = unit dir, $3 = physical spec root (empty under the env override, which
# has no anchor), $4 = spec dir (same). Runs before any rm/mkdir.
guard_unit_containment() {
  guc_base=$1
  guc_unit=$2
  guc_root=$3
  guc_spec_dir=$4
  # Default (git-derived) base only: refuse a symlinked INTERMEDIATE component
  # BEFORE the mkdir below, so a redirected path never gets materialized at the
  # target. The physical containment check further down is the catch-all for any
  # deeper escape; these are the cheap, precise refusals that fire first, and
  # they mirror the sibling's stepwise `.claude` / `.claude/worktrees` checks.
  if [ -n "$guc_spec_dir" ]; then
    if [ -L "$guc_spec_dir" ]; then
      warn "refusing: $guc_spec_dir is a symlink (path-escape guard)"
      exit 2
    fi
    if [ -L "$guc_spec_dir/.orchestrate" ]; then
      warn "refusing: $guc_spec_dir/.orchestrate is a symlink (path-escape guard)"
      exit 2
    fi
  fi
  if [ -L "$guc_base" ]; then
    warn "refusing: state base $guc_base is a symlink (path-escape guard)"
    exit 2
  fi
  mkdir -p "$guc_base" 2>/dev/null || {
    warn "cannot create state base: $guc_base"
    exit 2
  }
  guc_base_phys=$(cd "$guc_base" 2>/dev/null && pwd -P) || {
    warn "state base does not resolve: $guc_base"
    exit 2
  }
  if [ -L "$guc_unit" ]; then
    warn "refusing: unit state dir $guc_unit is a symlink (path-escape guard)"
    exit 2
  fi
  # The reclaim target is "$guc_base_phys/<validated task id>": the id grammar
  # admits no separator and no dot-dot, and a symlinked leaf is refused just
  # above, so containing the BASE contains the `rm -rf`. Absolute is asserted
  # first (a relative base would make the comparison below meaningless).
  case "$guc_base_phys/" in
    /*) ;;
    *)
      warn "refusing: state base is not an absolute path after resolution"
      exit 2
      ;;
  esac
  # The containment check itself, on PHYSICAL paths (both sides normalized with
  # `pwd -P`): this is what catches a symlink anywhere in the path redirecting
  # the base out of the spec root. Skipped under the env override, where the
  # operator names the base directly and no root bounds it.
  if [ -n "$guc_root" ]; then
    case "$guc_base_phys/" in
      "$guc_root"/*) ;; # contained under the physical spec root
      *)
        warn "refusing: state base $guc_base_phys does not resolve under the spec root $guc_root (path-escape guard)"
        exit 2
        ;;
    esac
  fi
}

# --- launch ------------------------------------------------------------------

do_launch() {
  l_spec=''
  l_id=''
  l_worktree=''
  l_repo_root=''
  l_have_extra=0
  while [ "$#" -gt 0 ]; do
    case $1 in
      --)
        shift
        l_have_extra=1
        break
        ;;
      --worktree)
        [ "$#" -ge 2 ] || usage
        l_worktree=$2
        shift 2
        ;;
      --repo-root)
        [ "$#" -ge 2 ] || usage
        l_repo_root=$2
        shift 2
        ;;
      --*)
        warn "unknown flag: $1"
        usage
        ;;
      *)
        if [ -z "$l_spec" ]; then
          l_spec=$1
        elif [ -z "$l_id" ]; then
          l_id=$1
        else
          warn "unexpected argument: $1"
          usage
        fi
        shift
        ;;
    esac
  done
  [ "$l_have_extra" -eq 1 ] || set --

  [ -n "$l_spec" ] && [ -n "$l_id" ] && [ -n "$l_worktree" ] || usage
  spec_id_canon "$l_spec"
  l_spec=$SPEC_ID
  valid_spec "$l_spec" || {
    if [ "$l_spec" = flight ]; then
      warn "reserved spec id 'flight' (the flight branch segment, tower-front-door D-11)"
    else
      warn "invalid spec id (D-36 grammar)"
    fi
    exit 2
  }
  valid_id "$l_id" || {
    warn "invalid task id (D-36 grammar)"
    exit 2
  }
  # Refuse a symlinked worktree leaf before resolving it (path-escape parity
  # with the sibling): the worker is cd'd into this dir, and a symlink would
  # silently redirect the run's cwd outside the intended checkout.
  if [ -L "$l_worktree" ]; then
    warn "refusing: worktree $l_worktree is a symlink (path-escape guard)"
    exit 2
  fi
  [ -d "$l_worktree" ] || {
    warn "worktree not found: $l_worktree (create it first: fleet-dispatch-worktree.sh dispatch $l_spec $l_id --no-attach)"
    exit 2
  }
  l_worktree=$(cd "$l_worktree" && pwd -P) || exit 2

  # Screen the passthrough args BEFORE any side effect (REQ-A1.5, REQ-A1.9),
  # as a strict ESCALATION-PIN ALLOWLIST — byte-for-byte the sibling
  # fleet-dispatch-worktree.sh `validate_launch_extra` policy (REQ-C1.2), so the
  # two worker-launch sites enforce the same containment. Only the model and
  # session-continuation flags are sanctioned; anything else (permission
  # escalation like `--dangerously-skip-permissions` / `--allowedTools`, sandbox
  # widening like `--add-dir`, and the two posture-breakers `--bare` /
  # `--permission-prompt-tool`) is refused, never forwarded to the detached
  # worker. The two posture-breakers keep their specific diagnostics (they name
  # the pin they violate); everything else off the allowlist is the default
  # unsanctioned-arg refusal.
  validate_launch_extra "$@"
  # The bare- and safe-mode environment refusal belongs to the real wrapper,
  # asked even when a test points ENVWRAP elsewhere.
  /bin/sh "$script_dir/fleet-dispatch-env.sh" --check claude "$@" </dev/null >/dev/null || exit 2

  resolve_unit_dir "$l_spec" "$l_id" "$l_repo_root"

  # Fail-fast infrastructure pre-check (C9/C10): a launch that cannot possibly
  # run must be refused HERE, not reported as a successful dispatch that later
  # masquerades as a worker death or a `completed 127`. The wrapper must be
  # executable and the worker CLI must resolve; either missing is a broken
  # install, exit 2, nothing dispatched.
  if [ ! -x "$ENVWRAP" ]; then
    warn "launch wrapper missing or not executable: $ENVWRAP (broken install)"
    exit 2
  fi
  l_bin="${PLANWRIGHT_HEADLESS_CLAUDE:-claude}"
  if ! command -v "$l_bin" >/dev/null 2>&1; then
    warn "worker CLI not found on PATH: $l_bin (nothing to dispatch)"
    exit 2
  fi

  # The session is named after the handle, which the relay's headless-oneshot
  # grammar owns, and the worker profile rides --settings: the one under the
  # root the core root chain names (fleet-launch-profile.sh), refused when
  # unreadable rather than launched without (fleet-messaging D-8, D-19).
  l_handle="headless-$l_spec-task-$l_id"
  l_scope="$l_spec:$l_id"
  if ! /bin/sh "$script_dir/orchestrate-relay.sh" validate-handle headless-oneshot "$l_handle" 2>/dev/null; then
    warn "refusing: the session name $l_handle is outside the headless-oneshot grammar"
    exit 2
  fi
  l_profile=$(/bin/sh "$script_dir/fleet-launch-profile.sh" worker </dev/null) || exit 2

  # Collision guard: never double-dispatch a unit whose runner may be live.
  # Death is decided by positive evidence only; UNKNOWN refuses too (lost
  # observability is not a license to double-dispatch). A dead or completed
  # prior record is cleaned and re-dispatched (a legitimate retry). The TORN
  # LAUNCH window (C1): a prior launch backgrounded but was killed before it
  # recorded its pid leaves a state dir with a `launched` marker and no pid —
  # ambiguous, so it fails SAFE toward live (refuse) until the marker ages past
  # the TTL, exactly as the sibling fleet-dispatch-worktree.sh treats its
  # dispatch marker.
  l_ttl="${PLANWRIGHT_HEADLESS_LIVENESS_TTL:-900}"
  case $l_ttl in
    '' | *[!0-9]*) l_ttl=900 ;;
  esac
  if [ -d "$unit_dir" ] && [ ! -f "$unit_dir/exit" ]; then
    if [ -f "$unit_dir/pid" ]; then
      l_old_pid=$(cat "$unit_dir/pid" 2>/dev/null || true)
      case $l_old_pid in
        '' | *[!0-9]* | 0*)
          warn "unit $l_spec/$l_id has an unreadable dispatch record; refusing to double-dispatch (inspect $unit_dir)"
          exit 3
          ;;
        *)
          l_verdict_rc=0
          "$EVIDENCE" process "$l_old_pid" >/dev/null 2>&1 || l_verdict_rc=$?
          case $l_verdict_rc in
            0) ;; # dead: positive evidence — safe to reclaim below
            1)
              warn "unit $l_spec/$l_id already has a live headless runner (pid $l_old_pid); refusing to double-dispatch"
              exit 3
              ;;
            *)
              warn "unit $l_spec/$l_id runner liveness is unknown (lost observability); refusing to double-dispatch"
              exit 3
              ;;
          esac
          ;;
      esac
    else
      # No pid yet, no exit: either a torn launch mid-flight or a crashed
      # launch that never got going. Disambiguate by the `launched` marker's
      # age — younger than the TTL is treated as possibly-live (refuse), older
      # is stale and reclaimable. An absent or unreadable marker is ambiguous,
      # NOT reclaimable: an empty read joins the non-numeric/clock-failure arm
      # below and fails safe toward live (refuse).
      l_born=$(cat "$unit_dir/launched" 2>/dev/null || true)
      l_now=$(date +%s 2>/dev/null || echo '')
      case ${l_born:-x}${l_now:-x} in
        *[!0-9]*)
          # Unreadable/unparseable marker or clock failure: fail safe toward
          # live, exactly like the sibling's ambiguous-read discipline.
          warn "unit $l_spec/$l_id has an in-flight-looking state dir with no readable launch time; refusing to double-dispatch (inspect $unit_dir)"
          exit 3
          ;;
        *)
          if [ "$((l_now - l_born))" -lt "$l_ttl" ]; then
            warn "unit $l_spec/$l_id has a recent in-flight launch with no pid yet (torn-launch window); refusing to double-dispatch"
            exit 3
          fi
          ;;
      esac
    fi
  fi

  # Containment guard BEFORE the destructive reclaim (S2): the rm -rf / mkdir
  # below follow symlinked path components, so refuse a symlinked component or
  # leaf and require the base to physically resolve under the repo root.
  guard_unit_containment "$unit_base" "$unit_dir" "$unit_root" "$unit_spec_dir"

  # State files carry the worker's brief (prompt) and the model's output
  # (result.json, session_id) — restrict them to the owner (S3): a subprocess
  # umask so the dir and every file below are 0700/0600, never world-readable
  # on a multi-user host. Scoped to this function via a subshell would lose the
  # side effects, so set it here; do_launch exits the process either way.
  umask 077

  rm -rf "$unit_dir"
  mkdir -p "$unit_dir" || {
    warn "cannot create state dir: $unit_dir"
    exit 2
  }

  # The prompt arrives on stdin and is stored as DATA (REQ-A1.9). Empty is a
  # usage error: a one-shot with no task is a caller bug, not a dispatch.
  cat >"$unit_dir/prompt" || {
    warn "cannot write prompt file"
    exit 2
  }
  [ -s "$unit_dir/prompt" ] || {
    warn "empty prompt on stdin; a one-shot needs its task text"
    rm -rf "$unit_dir"
    exit 2
  }

  # Write the durable `launched` timestamp BEFORE backgrounding (C1): it is the
  # marker the collision guard ages against, so even a launch killed in the
  # window before the pid is recorded leaves a marker that reads as in-flight
  # (fail safe) rather than as a reclaimable stale dir a concurrent launch
  # would rm -rf out from under a live runner.
  if ! date +%s >"$unit_dir/launched"; then
    # Nothing is backgrounded yet, so a failed marker write is a clean abort:
    # a state store that cannot take the marker (disk full, gone read-only)
    # would otherwise leave a dir the collision guard can neither age nor trust.
    warn "cannot write launch marker: $unit_dir/launched (broken state store)"
    rm -rf "$unit_dir"
    exit 2
  fi

  # Detach: re-invoke self as the runner under nohup so the worker survives
  # the tower's death (session-grade: the one-shot is its own top-level
  # session). Every token is an argv element end to end — never re-parsed by
  # a shell (REQ-A1.9). The runner (not the worker) is the recorded pid: it
  # traps signals, owns the completion write, and forwards its own death into a
  # terminal `exit` record (see do_run_worker), so a graceful kill reads as a
  # completion, and only an untrappable SIGKILL leaves the positive-evidence
  # `died` verdict.
  nohup /bin/sh "$SELF" run-worker "$unit_dir" "$l_worktree" "$l_handle" "$l_scope" -- \
    "$l_bin" --print --output-format json --settings "$l_profile" --name "$l_handle" "$@" \
    >/dev/null 2>&1 </dev/null &
  l_pid=$!
  if ! printf '%s\n' "$l_pid" >"$unit_dir/pid"; then
    # The runner is already live but its pid could not be recorded, so status
    # would read `unknown` forever (lost observability) and the collision guard
    # could rm -rf a live runner's dir. Kill the just-launched runner and abort
    # rather than report a phantom dispatch; wait reaps it before the cleanup.
    warn "cannot record runner pid for $l_spec/$l_id; killing the just-launched runner and aborting"
    kill "$l_pid" 2>/dev/null || true
    wait "$l_pid" 2>/dev/null || true
    rm -rf "$unit_dir"
    exit 2
  fi

  # Register the dispatch (fleet-lifecycle-closure Task 3; REQ-E1.1, REQ-E1.2)
  # HERE, before the start handshake below, for two reasons. The runner is
  # already detached under nohup and survives this process, so every second
  # before the record lands is a second in which a tower death leaves a live
  # worker that nothing in the fleet knows about. And the handshake can exit
  # because the runner ALREADY FINISHED — a fast failure writes `exit` in
  # milliseconds — at which point `$l_pid` names a reaped process, and recording
  # it would hand a later reaper a pid the OS is free to reissue.
  #
  # The runner pid is the death handle, matching what this rung already treats
  # as the unit's liveness subject: it owns the completion write and forwards
  # its own death into a terminal record, so it, not the worker, is what a close
  # verb acts on. Best-effort by contract (REQ-E1.4): the exit is discarded so a
  # registry failure never fails a launch that has already produced a live
  # runner, while the warning stays on stderr where the operator sees it.
  # Readable, not executable: the call is `/bin/sh <path>`, so a dropped exec
  # bit must not silently switch registration off — that would be the one
  # degrade on this path with no diagnostic at all.
  l_reg="$script_dir/fleet-register.sh"
  if [ -r "$l_reg" ]; then
    /bin/sh "$l_reg" --handle "$l_handle" --scope "$l_scope" \
      --backend headless-oneshot --state-dir "$unit_dir" \
      --death-handle "process $l_pid" >/dev/null </dev/null || true
  else
    warn "cannot register $l_handle: $l_reg is missing or unreadable; this worker will not appear in the fleet inventory"
  fi

  # Runner-start handshake (C9): confirm the runner actually got going before
  # reporting a successful dispatch. The runner writes a `started` marker as its
  # first durable act; wait a bounded interval for `started`, `exit` (a very
  # fast worker), or positive evidence the runner is already gone. A runner that
  # dies with none of those never started (bad exec / instant crash) — clean up
  # and report a launch failure, not a phantom dispatch that later reads `died`.
  l_waited=0
  while [ ! -e "$unit_dir/started" ] && [ ! -e "$unit_dir/exit" ]; do
    if ! kill -0 "$l_pid" 2>/dev/null; then
      # Runner gone; give the filesystem a beat in case it wrote-then-exited.
      [ -e "$unit_dir/started" ] || [ -e "$unit_dir/exit" ] && break
      warn "unit $l_spec/$l_id runner failed to start (exited before signalling readiness)"
      rm -rf "$unit_dir"
      exit 4
    fi
    [ "$l_waited" -ge 100 ] && break # ~10s cap: proceed, status will observe it
    sleep 0.1
    l_waited=$((l_waited + 1))
  done

  # The runner writes the session record next, and only this process has the
  # launcher's stderr, so its full_suite_command warning is shown from here.
  # Where the option names nothing there is no warning to wait for.
  l_suite=$(cd -- "$l_worktree" && /bin/sh "$script_dir/full-suite-command.sh" 2>&1 </dev/null) || l_suite=unusable
  l_waited=0
  while [ -n "$l_suite" ] && [ ! -e "$unit_dir/recorded" ] && [ ! -e "$unit_dir/exit" ] && kill -0 "$l_pid" 2>/dev/null; do
    [ "$l_waited" -ge 600 ] && { # ~60s cap, past the record's own bounds
      warn "unit $l_spec/$l_id has no session record yet; a full_suite_command warning would be in $unit_dir/suite-warning"
      break
    }
    sleep 0.1
    l_waited=$((l_waited + 1))
  done
  [ ! -s "$unit_dir/suite-warning" ] \
    || (trap '' PIPE && exec >&2 && printf '%s\n' "$(sanitize_printable "$(cat "$unit_dir/suite-warning")")") || :

  printf 'headless\thandle\t%s\n' "$l_handle"
  printf 'headless\tpid\t%s\n' "$l_pid"
  printf 'headless\tstate-dir\t%s\n' "$(sanitize_printable "$unit_dir")"
  return 0
}

# --- run-worker (internal) ---------------------------------------------------
# $1 unit-dir, $2 worktree, $3 handle, $4 scope, then `--` and the launch argv.

do_run_worker() {
  [ "$#" -ge 6 ] || exit 2
  r_unit=$1
  r_wt=$2
  r_handle=$3
  r_scope=$4
  shift 4
  [ "$1" = "--" ] || exit 2
  shift

  # umask parity with the launch side (S3): the runner writes result.json /
  # stderr.log / exit under the same owner-only mode as the prompt.
  umask 077

  # The completion signal is written ATOMICALLY (temp + rename in the same dir)
  # and LAST, so a torn write can never present a half-completed unit. On a
  # write failure (C7 — ENOSPC, a read-only dir), the completion outcome must
  # NOT be silently lost: drop a `finish-error` marker so status reports
  # `unknown` (refuse to guess) rather than the runner's death later reading as
  # `died` for a worker that actually finished. Both writes are best-effort;
  # if even the marker cannot land the reconcile backstop still applies.
  finish() {
    if printf '%s %s\n' "$1" "$(date +%s)" >"$r_unit/exit.tmp" 2>/dev/null \
      && mv -f "$r_unit/exit.tmp" "$r_unit/exit" 2>/dev/null; then
      return 0
    fi
    : >"$r_unit/finish-error" 2>/dev/null || true
    return 1
  }

  # Readiness marker (C9 handshake counterpart): the runner's first durable act,
  # so launch can distinguish "started" from "never got going".
  : >"$r_unit/started" 2>/dev/null || true

  cd "$r_wt" || {
    finish 125
    exit 0
  }

  # The spec root outside the work repository, which the worker's command
  # guard admits as its write zone (custom-spec-location D-15); an inherited
  # value never stands in for it.
  unset PLANWRIGHT_WORKER_SPEC_ROOT
  r_spec_root=$(/bin/sh "$script_dir/worker-spec-root.sh" "$r_wt" 2>/dev/null </dev/null) || r_spec_root=''
  if [ -n "$r_spec_root" ]; then
    PLANWRIGHT_WORKER_SPEC_ROOT=$r_spec_root
    export PLANWRIGHT_WORKER_SPEC_ROOT
  fi

  # The session record the worker's command guard reads its self-approval
  # policy and unit identity from; without one the guard keeps to its
  # read-only arm. An inherited path never stands in. The record also names
  # the worktree's scratch root, which becomes the worker's TMPDIR, and only
  # the worker's: the runner's own temp files stay out of a directory the
  # worker may write to.
  unset PLANWRIGHT_WORKER_SESSION_RECORD
  r_scratch=''
  # Neither file may cost the worker its record or its run: a failed redirect
  # skips the command it is on, and ends the shell when that is a bare `:`.
  r_warning=$r_unit/suite-warning
  (: >"$r_warning") 2>/dev/null || r_warning=/dev/null
  r_record=$(PLANWRIGHT_LAUNCH_BACKEND=headless-oneshot /bin/sh "$script_dir/worker-session-record.sh" write "$r_wt" --scratch \
    --quiet 3>"$r_warning" 2>/dev/null </dev/null) || r_record=''
  # The launch waits for this marker to show the warning on its own stderr.
  (: >"$r_unit/recorded") 2>/dev/null || true
  if [ -n "$r_record" ]; then
    PLANWRIGHT_WORKER_SESSION_RECORD=$r_record
    export PLANWRIGHT_WORKER_SESSION_RECORD
    r_scratch=$(sed -n 's/^scratch_root=//p' "$r_record" 2>/dev/null) || r_scratch=''
    [ -z "$r_scratch" ] || printf '%s\n' "$r_scratch" >"$r_unit/scratch-root" \
      || warn "cannot record the scratch root for $r_unit; a final close will leave it to the worktree reclaim"
  fi

  # The dispatch-time identity env (fleet-liveness.sh hook contract): the
  # worker session inherits these, so its plugin hooks push liveness for
  # exactly this unit (hook_registration=true on the contract row).
  # The inbound layer the messaging probe reads beside the --settings profile
  # (fleet-messaging D-17).
  PLANWRIGHT_WORKER_HANDLE=$r_handle
  PLANWRIGHT_WORKER_SCOPE=$r_scope
  PLANWRIGHT_MESSAGING_INBOUND=accept
  export PLANWRIGHT_WORKER_HANDLE PLANWRIGHT_WORKER_SCOPE PLANWRIGHT_MESSAGING_INBOUND
  # Its dispatcher's handle is not its own; only the stream-json rung sets one.
  unset PLANWRIGHT_SESSION_HANDLE

  # Trap-forward supervision (C2): run the worker as a background child and wait
  # on it, so the runner (the recorded pid) can FORWARD a graceful kill into the
  # worker and record a terminal completion instead of orphaning it. On TERM/INT
  # the trap kills the worker, reaps it, and writes a terminal exit record
  # (143 = 128+SIGTERM), so `kill <runner>` reads as `completed 143`, never a
  # `died` verdict over a still-running orphan. An untrappable SIGKILL of the
  # runner is the one residual (the worker orphans, no exit record → `died`) —
  # the same limit fleet-death-evidence.sh already accepts, and /orchestrate's
  # dispatch serialization plus the C1 torn-launch guard keep a retry from
  # double-dispatching into the live worktree.
  #
  # The trap goes in before the fork: installed after it, a TERM landing in
  # between kills the runner by default action and orphans a worker that no
  # longer carries anything a close can match it by.
  r_worker=''
  trap '[ -z "$r_worker" ] || { kill "$r_worker" 2>/dev/null; wait "$r_worker" 2>/dev/null; }; finish 143; exit 0' TERM INT
  if [ -n "$r_scratch" ]; then
    (
      TMPDIR=$r_scratch
      export TMPDIR
      exec "$ENVWRAP" "$@"
    ) <"$r_unit/prompt" >"$r_unit/result.json" 2>"$r_unit/stderr.log" &
  else
    "$ENVWRAP" "$@" <"$r_unit/prompt" >"$r_unit/result.json" 2>"$r_unit/stderr.log" &
  fi
  r_worker=$!
  r_rc=0
  wait "$r_worker" || r_rc=$?
  # Ignore, not reset, for the final write: the worker's own exit code is
  # already in hand, and a TERM that interrupted the write (the default action)
  # or re-entered the trap would record 143 over it, or nothing at all.
  trap '' TERM INT
  # An API error leaves a zero exit and a flagged result. Classified before the
  # completion record lands, so a rate-limited unit is already held, and the
  # throttle engaged, by the time a reader sees the run end.
  if head -c 1048576 "$r_unit/result.json" 2>/dev/null | grep -Eq '"is_error"[[:space:]]*:[[:space:]]*true'; then
    # A hold or throttle that did not land is surfaced to the operator, never
    # swallowed: the run still died on the limit, so the record says so.
    if ! /bin/sh "$WDEATH" record --unit "$r_scope" --result-json "$r_unit/result.json" \
      >/dev/null 2>>"$r_unit/stderr.log"; then
      r_msg="worker $r_handle died on an API error, but its classification, hold, or throttle did not complete; see $r_unit/stderr.log and check scripts/fleet-throttle.sh check before dispatching"
      /bin/sh "$FA" decide "$r_handle" "$r_scope" "$r_msg" acknowledge "acknowledge|investigate" high >/dev/null 2>&1 || :
      /bin/sh "$FA" notify "$r_msg" >/dev/null 2>&1 || :
    fi
  fi
  finish "$r_rc"
  exit 0
}

# --- status ------------------------------------------------------------------

do_status() {
  s_spec=''
  s_id=''
  s_repo_root=''
  while [ "$#" -gt 0 ]; do
    case $1 in
      --repo-root)
        [ "$#" -ge 2 ] || usage
        s_repo_root=$2
        shift 2
        ;;
      --*)
        warn "unknown flag: $1"
        usage
        ;;
      *)
        if [ -z "$s_spec" ]; then
          s_spec=$1
        elif [ -z "$s_id" ]; then
          s_id=$1
        else
          warn "unexpected argument: $1"
          usage
        fi
        shift
        ;;
    esac
  done
  [ -n "$s_spec" ] && [ -n "$s_id" ] || usage
  spec_id_canon "$s_spec"
  s_spec=$SPEC_ID
  valid_spec "$s_spec" || {
    if [ "$s_spec" = flight ]; then
      warn "reserved spec id 'flight' (the flight branch segment, tower-front-door D-11)"
    else
      warn "invalid spec id (D-36 grammar)"
    fi
    exit 2
  }
  valid_id "$s_id" || {
    warn "invalid task id (D-36 grammar)"
    exit 2
  }
  resolve_unit_dir "$s_spec" "$s_id" "$s_repo_root"

  if [ ! -d "$unit_dir" ]; then
    printf 'absent\n'
    exit 5
  fi
  # read_exit: print `completed <rc>` (exit 0) if a well-formed exit record
  # exists, `unknown` (exit 4) if it is garbled; return 1 if there is no record
  # yet. Factored out so the death branch can re-check it (C5). A result.json
  # flagging is_error is a run that died on an error whatever its exit code:
  # `limited <rc> <vendor>` (exit 7) for a limit, else `ended <rc> <cause>`
  # (exit 6), as scripts/worker-death.sh classifies it.
  read_exit() {
    [ -f "$unit_dir/exit" ] || return 1
    re_line=$(cat "$unit_dir/exit" 2>/dev/null || true)
    re_rc=${re_line%% *}
    case $re_rc in
      '' | *[!0-9]*)
        printf 'unknown\n'
        exit 4
        ;;
    esac
    if head -c 1048576 "$unit_dir/result.json" 2>/dev/null | grep -Eq '"is_error"[[:space:]]*:[[:space:]]*true'; then
      re_v=$(/bin/sh "$WDEATH" classify --result-json "$unit_dir/result.json" 2>/dev/null) || re_v=''
      case $re_v in
        limited"$TAB"*)
          re_v=${re_v#limited"$TAB"}
          printf 'limited %s %s\n' "$re_rc" "${re_v%%"$TAB"*}"
          exit 7
          ;;
        failed"$TAB"*)
          printf 'ended %s %s\n' "$re_rc" "${re_v#failed"$TAB"}"
          exit 6
          ;;
      esac
      printf 'ended %s unclassified\n' "$re_rc"
      exit 6
    fi
    printf 'completed %s\n' "$re_rc"
    exit 0
  }
  read_exit
  # A completed-but-unrecordable worker (C7): the runner finished but its exit
  # write failed and left a finish-error marker — refuse to guess `died`.
  if [ -f "$unit_dir/finish-error" ]; then
    printf 'unknown\n'
    exit 4
  fi
  if [ ! -f "$unit_dir/pid" ]; then
    # A torn launch (dir exists, no pid recorded): observability lost.
    printf 'unknown\n'
    exit 4
  fi
  s_pid=$(cat "$unit_dir/pid" 2>/dev/null || true)
  case $s_pid in
    '' | *[!0-9]* | 0*)
      printf 'unknown\n'
      exit 4
      ;;
  esac
  s_rc=0
  "$EVIDENCE" process "$s_pid" >/dev/null 2>&1 || s_rc=$?
  case $s_rc in
    1)
      printf 'running %s\n' "$s_pid"
      exit 1
      ;;
    0)
      # Positive evidence the runner is gone. RE-CHECK the completion record
      # first (C5): the runner writes `exit` and THEN terminates, so a probe
      # that raced that window would otherwise pronounce `died` over a worker
      # that in fact just completed. Only with no exit record and no
      # finish-error marker is this a genuine death (never inferred from
      # silence — the death-evidence predicate's own verdict).
      read_exit
      if [ -f "$unit_dir/finish-error" ]; then
        printf 'unknown\n'
        exit 4
      fi
      printf 'died %s\n' "$s_pid"
      exit 3
      ;;
    *)
      printf 'unknown\n'
      exit 4
      ;;
  esac
}

# --- stop (the close) ----------------------------------------------------------
# The release set is the runtime this rung acquires: the runner's process tree,
# its scratch temp, and the worker's attention record. Two classes of the floor
# are declared absent rather than left silently out: this rung opens no tmux
# window, and it takes no lock of its own (the store locks its worker's scripts
# take are the store's, closed by their holder or broken at their bound). The
# prompt, the captured result, stderr.log, and the launch and readiness markers
# are the durable record of the run and are kept, as are the worktree, the
# branch, and the unit's fence.

release_classes='process scratch attention'

# stop_seedfiles <unit-dir> — the pid files that seed the process match: the
# runner's, and only where the host's `ps` truncates argv and the unit has no
# completion record.
#
# The runner never removes its pid file, and nothing else on this rung does, so
# once the runner is gone that pid names nothing of ours for as long as the unit
# directory exists, and the host is free to reissue it to anything, an
# operator's own session included. A completion record cannot be the whole test:
# a runner that died leaves none. Where argv is readable the seed adds nothing,
# since the runner carries `run-worker <unit-dir>` in its argv for as long as it
# lives. Where it is truncated the seed is the only way to find the runner at
# all, and the close accepts the reissued-pid exposure there rather than report
# a live runner closed. Which of the two the host is decides per snapshot, in
# the library (`stop_seed_narrow_only`); this only answers the record half.
# shellcheck disable=SC2034 # read by the library's stop_candidates
stop_seed_narrow_only=1
stop_seedfiles() {
  if [ -e "$1/exit" ] || [ -e "$1/finish-error" ]; then
    return 0
  fi
  printf 'pid'
}

# The completion write's staging temp, and the close's own.
scratch_patterns='exit.tmp .exit.*'

# stop_match <unit-dir> — the argv the runner is re-exec'd with. The trailing
# space is what keeps unit `5` from matching unit `5.1`, whose directory this
# one prefixes; nothing but the runner carries the verb and the directory.
stop_match() {
  printf 'run-worker %s ' "$1"
}

# stop_marker <unit-dir> — the launch marker, read only from a regular file:
# the worker can replace it with a fifo, and a blocking read would stall the
# close.
stop_marker() {
  [ -f "$1/launched" ] || return 0
  cat "$1/launched" 2>/dev/null || :
}

# stop_process_closed <unit-dir> — once a tree this close terminated is gone,
# record the termination the runner could not.
#
# A runner stopped gracefully writes `exit 143` itself; one the escalation had
# to SIGKILL writes nothing, and `status` would read that as `died`. Writing the
# same 143 makes every unit this close terminated read `completed 143`, however
# far the escalation went. Nothing else is written: a record already there, a
# `finish-error` from a runner that finished but could not record it, and a
# death that happened before this close are the run's own account, and a close
# that signalled nothing has no termination of its own to record. The pid file
# stays too: `status` and the launch collision guard read it, and once the unit
# carries a record it no longer seeds a close (`stop_seedfiles`).
#
# A unit relaunched while this close ran is a different run, so its launch
# marker is checked against the one the close started with. `do_stop` sets
# that marker (`t_launched`) and the failed-write flag `stop_held` reads
# (`t_record_unwritten`) before the walk calls either hook.
stop_process_closed() {
  [ "$stop_signalled" = 1 ] || return 0
  [ "$(stop_marker "$1")" = "$t_launched" ] || return 0
  [ ! -e "$1/exit" ] && [ ! -e "$1/finish-error" ] || return 0
  if spc_tmp=$(mktemp -- "$1/.exit.XXXXXX") \
    && printf '143 %s\n' "$(date +%s)" >"$spc_tmp" \
    && mv -f -- "$spc_tmp" "$1/exit"; then
    return 0
  fi
  [ -z "${spc_tmp:-}" ] || rm -f "$spc_tmp" 2>/dev/null
  # Held rather than released: the tree is gone, but a unit left with no record
  # reads `died` and would be re-dispatched over as if it had crashed.
  t_record_unwritten=1
  printf '%s\n' "$me: cannot record the termination in $1/exit; the process class is left held" >&2
  return 1
}

# stop_held / stop_release <class> <dir> <worker> <attention-store> <grace>.
# The unknown-class arms are not defensive filler: a class added to
# `release_classes` without both arms would otherwise report itself
# permanently held, or silently released, with nothing on stderr.
stop_held() {
  case $1 in
    # No residue argument: the pid file is the run's record (see stop_seedfiles).
    process)
      held_process "$2" "$(stop_match "$2")" "$(stop_seedfiles "$2")" '' \
        || [ "$t_record_unwritten" = 1 ]
      ;;
    scratch) stop_scratch_walk "$2" probe "$scratch_patterns" ;;
    attention) held_attention "$4" "$3" ;;
    *)
      printf '%s\n' "$me: no held-probe for release class '$1'" >&2
      return 0
      ;;
  esac
}

stop_release() {
  case $1 in
    process) release_processes "$2" "$(stop_match "$2")" "$(stop_seedfiles "$2")" "$5" ;;
    scratch) stop_scratch_release "$2" "$scratch_patterns" ;;
    # No receipt journal to settle first: a one-shot has no pend path, so
    # nothing on this rung re-queues a decision from a closed worker.
    attention) /bin/sh "$FA" clear "$3" >/dev/null ;;
    *)
      printf '%s\n' "$me: no release for class '$1'" >&2
      return 1
      ;;
  esac
}

do_stop() {
  [ "$#" -ge 1 ] || usage
  # The close this rung shares with the stream-json one, loaded here rather than
  # at the top so a missing library costs `stop` and never `launch` or `status`,
  # whose exit codes are a verdict channel. Required rather than degraded:
  # without it the close has no process match at all.
  if [ ! -r "$script_dir/fleet-stop-lib.sh" ]; then
    warn "required helper $script_dir/fleet-stop-lib.sh missing or not readable"
    exit 2
  fi
  # shellcheck source=scripts/fleet-stop-lib.sh
  . "$script_dir/fleet-stop-lib.sh"
  t_worker=$1
  shift
  t_repo_root=''
  t_expect=''
  t_grace=$grace_default
  t_observe=0
  t_final=0
  while [ "$#" -gt 0 ]; do
    case $1 in
      --observe)
        t_observe=1
        shift
        ;;
      --final)
        t_final=1
        shift
        ;;
      --repo-root)
        [ "$#" -ge 2 ] || usage
        t_repo_root=$2
        shift 2
        ;;
      --expect-dir)
        [ "$#" -ge 2 ] || usage
        case $2 in
          /*) ;;
          *)
            warn "--expect-dir must be an absolute directory"
            exit 2
            ;;
        esac
        t_expect=$2
        shift 2
        ;;
      --grace)
        [ "$#" -ge 2 ] || usage
        t_grace=$2
        shift 2
        ;;
      *) usage ;;
    esac
  done
  stop_grace_ok "$t_grace" || {
    stop_grace_refusal
    exit 2
  }
  # The worker is the handle `launch` prints and the worker's hooks push under,
  # `headless-<spec>-task-<id>`. The id grammar admits no hyphen, so the last
  # `-task-` is the separator even when the spec name contains one; the
  # round-trip comparison refuses anything the split would have reshaped.
  t_rest=${t_worker#headless-}
  t_spec=${t_rest%-task-*}
  t_id=${t_rest##*-task-}
  if ! valid_spec "$t_spec" || ! valid_id "$t_id" \
    || [ "headless-$t_spec-task-$t_id" != "$t_worker" ]; then
    warn "invalid worker handle (expected headless-<spec>-task-<id>)"
    exit 2
  fi
  resolve_unit_dir "$t_spec" "$t_id" "$t_repo_root"
  # A close never removes the state directory, so its absence means this handle
  # names no worker — reported as such rather than as `already-closed`, which
  # would read a typo as a successful close.
  [ -d "$unit_dir" ] || {
    warn "unknown worker $t_worker"
    exit 2
  }
  if [ -n "$t_expect" ]; then
    t_have=$(cd "$unit_dir" 2>/dev/null && pwd -P) || t_have=''
    t_want=$(cd "$t_expect" 2>/dev/null && pwd -P) || t_want=''
    if [ -z "$t_have" ] || [ "$t_have" != "$t_want" ]; then
      warn "refusing to close $t_worker: it resolves to $(sanitize_printable "$unit_dir"), not the expected $(sanitize_printable "$t_expect")"
      exit 2
    fi
  fi
  # This verb deletes inside the directory it resolves, so it takes the same
  # path-escape guard the launch's reclaim does.
  guard_unit_containment "$unit_base" "$unit_dir" "$unit_root" "$unit_spec_dir"
  stop_refuse_self_hosted "$unit_dir" "$(stop_match "$unit_dir")" \
    "$(stop_seedfiles "$unit_dir")" "$t_worker"
  t_launched=$(stop_marker "$unit_dir")
  t_record_unwritten=0
  t_root=$(/bin/sh "$FS" root) || exit 2
  if [ "$t_observe" = 1 ]; then
    stop_observe "$unit_dir" "$t_worker" "$t_root/attention/state"
    return
  fi
  t_rc=0
  stop_walk "$unit_dir" "$t_worker" "$t_root/attention/state" "$t_grace" || t_rc=$?
  if [ "$t_final" = 1 ] && [ "$t_rc" = 0 ] && ! stop_scratch_root_release "$unit_dir" "$t_root"; then
    warn "closed $t_worker but could not remove its worktree scratch root"
  fi
  return "$t_rc"
}

# --- Entry -------------------------------------------------------------------

[ "$#" -ge 1 ] || usage
sub=$1
shift
case $sub in
  launch) do_launch "$@" ;;
  run-worker) do_run_worker "$@" ;;
  status) do_status "$@" ;;
  stop) do_stop "$@" ;;
  *)
    warn "unknown subcommand: $sub"
    usage
    ;;
esac
