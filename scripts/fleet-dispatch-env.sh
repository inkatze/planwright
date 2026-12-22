#!/bin/sh
# fleet-dispatch-env.sh — the dispatch-time environment-hardening wrapper
# (fleet-autonomy Task 6; D-10, REQ-D1.1).
#
# Emits: shell
#
# Every fleet-launched Claude Code session that another session reads via pane
# capture (a dispatched worker, and a tower the watchdog relaunches) is
# launched THROUGH this wrapper. The wrapper pins
# CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false into the launched process's
# environment, disabling input-line ghost-text (prompt suggestions) at the
# source so a pane capture is never ambiguous between real input and a rendered
# suggestion (D-10). This is prevention at the launch environment — the tower
# already controls the launch environment of every session it dispatches — not
# a runtime detection heuristic. The backspace-probe disambiguation (REQ-D1.2)
# stays a documented, undispatched defense-in-depth fallback (see docs/fleet.md);
# no required code path depends on it.
#
# The pin is unconditional: an inherited `...=true` in the parent environment is
# overridden to `false`, so prevention cannot be defeated by an outer value.
#
# Usage:
#   fleet-dispatch-env.sh <cmd> [args...]   exec <cmd> with the hardened
#                                           environment (the normal path: a
#                                           backend spawns the session through
#                                           this)
#   fleet-dispatch-env.sh --print           print the KEY=VALUE assignments,
#                                           one per line, for a launcher that
#                                           cannot wrap the exec (e.g. a tmux
#                                           relay that prepends it to the
#                                           launch command). Values are printed
#                                           RAW, so a caller that re-splits them
#                                           through a shell must quote them
#                                           itself: the root is a filesystem
#                                           path and may contain spaces. A
#                                           caller that can wrap the exec should
#                                           prefer --emit-launch, which quotes
#                                           every token for exactly this reason.
#   fleet-dispatch-env.sh [--check] [<launch options>] <cmd> [args...]
#                                           the tmux rung's session command: the
#                                           wrapper runs INSIDE the worker's
#                                           detached session, so the environment
#                                           it builds is the worker's own whatever
#                                           the tmux server's environment holds
#                                           (fleet-hardening D-10, D-11). The
#                                           fleet tower launches use this form
#                                           too, with --inbound accept alone,
#                                           under which the wrapper keeps the
#                                           pins below (fleet-tower-launch.sh
#                                           drops the tower identity itself).
#                                           The options, each at most once:
#                                             --identity <handle> <scope>
#                                               exported as PLANWRIGHT_WORKER_HANDLE
#                                               and PLANWRIGHT_WORKER_SCOPE; both
#                                               on the identity-gate grammar
#                                               fleet-liveness.sh enforces, and
#                                               neither starting with `-`
#                                             --launch-token <hex>
#                                               16-64 lowercase hex digits, exported
#                                               as PLANWRIGHT_WORKER_LAUNCH_TOKEN
#                                             --root <dir>
#                                               an absolute directory, exported as
#                                               PLANWRIGHT_ROOT and
#                                               CLAUDE_PLUGIN_ROOT, replacing any
#                                               inherited value
#                                             --fleet-home <dir>
#                                               an absolute path, exported as
#                                               PLANWRIGHT_FLEET_STATE_DIR
#                                             --inbound accept
#                                               exported as
#                                               PLANWRIGHT_MESSAGING_INBOUND,
#                                               the command-line layer the
#                                               messaging probe reads beside a
#                                               launch's --settings profile
#                                               (`accept` is the one value)
#                                             --spec-root <dir>
#                                               an existing absolute directory,
#                                               exported as
#                                               PLANWRIGHT_WORKER_SPEC_ROOT: the
#                                               spec root outside the work
#                                               repository the worker's command
#                                               guard admits as its write zone
#                                               (scripts/worker-spec-root.sh);
#                                               the guard ignores a directory
#                                               without its regular-file
#                                               planwright-spec-root.yml
#                                             --session-record <file>
#                                               an existing regular file by
#                                               its absolute path, exported as
#                                               PLANWRIGHT_WORKER_SESSION_RECORD:
#                                               the record the worker's command
#                                               guard reads its self-approval
#                                               policy and unit identity from
#                                               (scripts/worker-session-record.sh)
#                                             --tmpdir <dir>
#                                               an existing absolute directory,
#                                               exported as TMPDIR: the
#                                               worker's scratch root its
#                                               session record names
#                                           With --session-record, the record's
#                                           hook_exclude list is also exported as
#                                           LEFTHOOK_EXCLUDE unless one is already
#                                           set, so a worker's commit needs no
#                                           variable prefix.
#                                           A malformed or half-supplied option is
#                                           refused (exit 2) before anything runs.
#                                           Any launch option but --inbound
#                                           also drops the tower identity and
#                                           repository pins
#                                           (PLANWRIGHT_TOWER_ID,
#                                           PLANWRIGHT_TOWER_SESSION_ID,
#                                           PLANWRIGHT_TOWER_PID,
#                                           PLANWRIGHT_TOWER_CHECKOUT,
#                                           PLANWRIGHT_REPO_ROOT,
#                                           PLANWRIGHT_ORCH_STATE_DIR, and an
#                                           inherited
#                                           PLANWRIGHT_WORKER_SPEC_ROOT,
#                                           PLANWRIGHT_WORKER_SESSION_RECORD or
#                                           PLANWRIGHT_SESSION_HANDLE) the tmux
#                                           server's environment may carry from
#                                           whichever session started it: a
#                                           worker is not a tower, and resolves
#                                           its repository from its worktree.
#                                           --check validates the options and the
#                                           presence of <cmd>, then exits 0
#                                           without exec, so the dispatch reports
#                                           a refusal before it creates a session.
#                                           Both forms, and --emit-launch,
#                                           refuse bare and safe mode (exit 2):
#                                           `--bare`, `-b`, `--bare=…`,
#                                           `--safe-mode` or `--safe-mode=…`
#                                           anywhere in the argv, or a true
#                                           CLAUDE_CODE_SIMPLE or
#                                           CLAUDE_CODE_SAFE_MODE in the
#                                           environment, since either skips every
#                                           plugin hook.
#                                           A `--settings` file or inline
#                                           document in the argv that sets
#                                           `disableAllHooks` or either
#                                           variable is refused the same way.
#                                           A launch (neither --check nor
#                                           --emit-launch) also warns on
#                                           stderr, without refusing, when the
#                                           project's or the user's settings
#                                           file does.
#   fleet-dispatch-env.sh --emit-launch <launch-argv...>
#                                           print the pin-carrying WRAPPED launch
#                                           command line — this wrapper's own
#                                           resolved path followed by the launch
#                                           argv — so the dispatch primitive
#                                           CONSTRUCTS the launch as a code path
#                                           (fleet-hardening Task 5; D-5,
#                                           REQ-B1.1, REQ-B1.2). The emitted
#                                           prefix is the mechanism of record for
#                                           applying the pin: the pin is a
#                                           structural property of dispatch, not a
#                                           SKILL-prose step the model must
#                                           remember, and the emitted verb is the
#                                           repo-contained scripts/*.sh the
#                                           worker-command-guard auto-approves
#                                           (REQ-A1.10), so the launch never
#                                           floods and never falls back to the
#                                           2026-07-19 bare launch that dropped
#                                           the pin.
#
# Every exec'ing form also drops an inherited PLANWRIGHT_COPY_CHECKED,
# PLANWRIGHT_MC_PROGRAM, PLANWRIGHT_MC_TARGET, PLANWRIGHT_MC_DUTY and
# PLANWRIGHT_SESSION_BACKEND, then sets PLANWRIGHT_SESSION_BACKEND=stream-json
# only when PLANWRIGHT_LAUNCH_BACKEND (dropped too) asks for it, as the
# stream-json rung does. PLANWRIGHT_ROOT and CLAUDE_PLUGIN_ROOT, when they come
# from the environment or this wrapper's own location rather than --root, are
# swapped for the installed root where they name an older plugin-cache copy.
#
# The command is exec'd directly (exec "$@") — no shell, no eval — so arguments
# pass through unmangled and there is no injection surface; the wrapper only
# adds fixed assignments (with launch options, the validated values they name)
# and hands control to the operator-supplied command. `--emit-launch` is pure
# string construction (no exec, no model/API call — REQ-E1.3): it prints the
# launch line for a backend to run, the wrapper prefix applying the pin only
# when that emitted line is later exec'd. Its tokens
# are single-quote-wrapped, so a repo path or dispatch token carrying a space or
# shell metacharacter survives re-splitting and adds no injection surface — the
# same argument-boundary safety the exec path gets from `exec "$@"` — while
# staying accepted by the worker-command-guard tokenizer. An embedded single
# quote uses the backslash-free `'"'"'` concatenation form the guard accepts (so
# an apostrophe in the checkout path still auto-approves); only a newline, which
# cannot sit in a single-line launch, is refused (exit 2).
#
# Exit: execs <cmd> (adopting its exit status); a failed exec follows the
# shell's not-found/not-executable convention (typically 127/126, but
# shell-dependent — a bash acting as /bin/sh reports 126 for a missing file);
# --print, --emit-launch, and an accepted --check exit 0; a no-command or otherwise malformed
# invocation is a usage error, exit 2, as is a refused bare or safe mode.
set -u

# Pin C for byte-stable behavior, consistent with the sibling scripts. A
# CDPATH-resolved cd would echo its destination into a command substitution.
# The caller's LC_ALL is kept for the session, which this pin is not for.
caller_lc_all_set=${LC_ALL+x}
caller_lc_all=${LC_ALL-}
LC_ALL=C
export LC_ALL
unset CDPATH

# The single hardened assignment this wrapper applies. Fixed literal, not a
# config knob: D-10/REQ-D1.1 pin the value, so it is never overlay-tunable.
GHOST_TEXT_KEY=CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION
GHOST_TEXT_VALUE=false

usage() {
  echo "usage: fleet-dispatch-env.sh <cmd> [args...]           (exec <cmd> with the hardened dispatch env)" >&2
  echo "       fleet-dispatch-env.sh --print                   (print the KEY=VALUE assignment(s), one per line)" >&2
  echo "       fleet-dispatch-env.sh --emit-launch <argv...>   (print the pin-carrying wrapped launch command line)" >&2
  echo "       fleet-dispatch-env.sh [--check] [--identity <handle> <scope>] [--launch-token <hex>] [--root <dir>] [--fleet-home <dir>] [--spec-root <dir>] [--session-record <file>] [--tmpdir <dir>] [--inbound accept] <cmd> [args...]" >&2
  exit 2
}

refuse_option() {
  printf '%s\n' "fleet-dispatch-env.sh: $1; nothing was launched" >&2
  exit 2
}

# The identity-gate grammar fleet-liveness.sh's valid_field enforces, minus a
# leading `-`: a flag-shaped value is the next option, so the option before it
# was half-supplied.
valid_identity_field() {
  case $1 in
    '' | . | .. | -* | *[!A-Za-z0-9._=@:-]*) return 1 ;;
  esac
  [ "${#1}" -le 128 ]
}

# An absolute path with no control byte: it becomes an exported value the
# worker's hooks resolve against.
valid_abs_path() {
  case $1 in
    /*) ;;
    *) return 1 ;;
  esac
  [ "$(printf '%s' "$1" | tr -d '\000-\037\177')" = "$1" ]
}

opt_check=0
opt_handle=''
opt_scope=''
opt_token=''
opt_root=''
opt_home=''
opt_spec_root=''
opt_record=''
opt_tmpdir=''
opt_inbound=''
while [ "$#" -gt 0 ]; do
  case $1 in
    --check)
      [ "$opt_check" -eq 0 ] || refuse_option "--check given twice"
      opt_check=1
      shift
      ;;
    --identity)
      [ -z "$opt_handle" ] || refuse_option "--identity given twice"
      if [ "$#" -lt 3 ] || ! valid_identity_field "$2" || ! valid_identity_field "$3"; then
        refuse_option "--identity needs a handle and a scope on the identity-gate grammar [A-Za-z0-9._=@:-] (at most 128 bytes each)"
      fi
      opt_handle=$2
      opt_scope=$3
      shift 3
      ;;
    --launch-token)
      [ -z "$opt_token" ] || refuse_option "--launch-token given twice"
      [ "$#" -ge 2 ] || refuse_option "--launch-token needs a value"
      case $2 in
        '' | *[!0-9a-f]*) refuse_option "--launch-token must be 16 to 64 lowercase hex digits" ;;
      esac
      [ "${#2}" -ge 16 ] && [ "${#2}" -le 64 ] \
        || refuse_option "--launch-token must be 16 to 64 lowercase hex digits"
      opt_token=$2
      shift 2
      ;;
    --root)
      [ -z "$opt_root" ] || refuse_option "--root given twice"
      if [ "$#" -lt 2 ] || ! valid_abs_path "$2" || [ ! -d "$2" ]; then
        refuse_option "--root must name an existing directory by its absolute path"
      fi
      opt_root=$2
      shift 2
      ;;
    --fleet-home)
      [ -z "$opt_home" ] || refuse_option "--fleet-home given twice"
      if [ "$#" -lt 2 ] || ! valid_abs_path "$2"; then
        refuse_option "--fleet-home must be an absolute path"
      fi
      opt_home=$2
      shift 2
      ;;
    --spec-root)
      [ -z "$opt_spec_root" ] || refuse_option "--spec-root given twice"
      if [ "$#" -lt 2 ] || ! valid_abs_path "$2" || [ ! -d "$2" ]; then
        refuse_option "--spec-root must name an existing directory by its absolute path"
      fi
      opt_spec_root=$2
      shift 2
      ;;
    --session-record)
      [ -z "$opt_record" ] || refuse_option "--session-record given twice"
      if [ "$#" -lt 2 ] || ! valid_abs_path "$2" || [ ! -f "$2" ]; then
        refuse_option "--session-record must name an existing file by its absolute path"
      fi
      opt_record=$2
      shift 2
      ;;
    --tmpdir)
      [ -z "$opt_tmpdir" ] || refuse_option "--tmpdir given twice"
      if [ "$#" -lt 2 ] || ! valid_abs_path "$2" || [ ! -d "$2" ]; then
        refuse_option "--tmpdir must name an existing directory by its absolute path"
      fi
      opt_tmpdir=$2
      shift 2
      ;;
    --inbound)
      [ -z "$opt_inbound" ] || refuse_option "--inbound given twice"
      [ "$#" -ge 2 ] && [ "$2" = accept ] || refuse_option "--inbound takes the one value accept"
      opt_inbound=$2
      shift 2
      ;;
    *) break ;;
  esac
done

# env_truthy <value>: the CLI's own reading of a boolean variable (1, true,
# yes or on, any case), read wider on purpose. The CLI trims a value as
# JavaScript does (a form feed, a vertical tab, a no-break space and more),
# so every byte that is not a letter or a digit is dropped before the
# compare: a value the CLI calls false may read true here, never the reverse.
env_truthy() {
  [ -n "$1" ] || return 1
  et_v=$(printf '%s' "$1" | tr -cd 'A-Za-z0-9' | tr '[:upper:]' '[:lower:]')
  case $et_v in
    1 | true | yes | on) return 0 ;;
  esac
  return 1
}

# refuse_hookless_args <argv...>: bare mode and safe mode skip every plugin
# hook, so a session launched in either runs with no planwright guard and its
# PreToolUse hook self-check never fires. Every argument is read, a `--`
# notwithstanding: an option that takes a value swallows a `--` put after it,
# and the CLI then reads the next word as a flag. The CLI accepts only the two
# long words today; the short and attached-value spellings are refused too,
# so a parser that one day reads them cannot reopen the gap.
refuse_hookless_args() {
  for rh_a in "$@"; do
    case $rh_a in
      --bare | --bare=* | -b) refuse_option "refusing bare mode ($(printf '%s' "$rh_a" | tr -d '\000-\037\177' | cut -c1-32)): it skips every plugin hook, so no planwright guard would run in the session" ;;
      --safe-mode | --safe-mode=*) refuse_option "refusing safe mode ($(printf '%s' "$rh_a" | tr -d '\000-\037\177' | cut -c1-32)): it skips every plugin hook, so no planwright guard would run in the session" ;;
    esac
  done
}

refuse_hookless_env() {
  if env_truthy "${CLAUDE_CODE_SIMPLE:-}"; then
    refuse_option "refusing bare mode: CLAUDE_CODE_SIMPLE is set to a true value in the launch environment, and bare mode skips every plugin hook, so no planwright guard would run in the session (unset it)"
  fi
  if env_truthy "${CLAUDE_CODE_SAFE_MODE:-}"; then
    refuse_option "refusing safe mode: CLAUDE_CODE_SAFE_MODE is set to a true value in the launch environment, and safe mode skips every plugin hook, so no planwright guard would run in the session (unset it)"
  fi
}

# settings_hookless <json-text>: print, space-separated, what in a settings
# document switches plugin hooks off (disableAllHooks, CLAUDE_CODE_SIMPLE,
# CLAUDE_CODE_SAFE_MODE); nothing when it leaves them on. Read as text, wider
# than the CLI and never narrower: a key counts outside the `env` block and
# at each place it appears, and a setting that cannot be read here (a
# variable's value written with a JSON escape, or any when its reader fails)
# counts as set.
settings_hookless() {
  sh_doc=$(printf '%s' "$1" | tr '\n\r\t' '   ')
  sh_hit=''
  case $sh_doc in
    *'"disableAllHooks"'*)
      # Only a clean "no match" clears it: a grep that cannot run cannot tell.
      printf '%s\n' "$sh_doc" | grep -Eq '"disableAllHooks"[[:space:]]*:[[:space:]]*true'
      [ "$?" -eq 1 ] || sh_hit=disableAllHooks
      ;;
  esac
  for sh_k in CLAUDE_CODE_SIMPLE CLAUDE_CODE_SAFE_MODE; do
    case $sh_doc in
      *"\"$sh_k\""*) ;;
      *) continue ;;
    esac
    # One value a line: what follows each `"KEY"`, past a colon when there is
    # one, a string or a bare word.
    sh_vals=$(printf '%s\n' "$sh_doc" | awk -v k="\"$sh_k\"" '{
      n = split($0, p, k)
      for (i = 2; i <= n; i++) {
        v = p[i]
        sub(/^[[:space:]]*:[[:space:]]*/, "", v)
        if (v ~ /^"/) { v = substr(v, 2); sub(/".*/, "", v) } else sub(/[]",}[:space:]].*/, "", v)
        print v
      }
    }') || sh_vals="\\" # a reader that failed: the backslash arm below counts it as true
    # Split on newlines only and glob nothing: a value can hold blanks or a `*`.
    sh_ifs=$IFS
    IFS='
'
    set -f
    for sh_v in $sh_vals; do
      case $sh_v in
        *\\*) ;;
        *) env_truthy "$sh_v" || continue ;;
      esac
      sh_hit="${sh_hit:+$sh_hit }$sh_k"
      break
    done
    set +f
    IFS=$sh_ifs
  done
  printf '%s\n' "$sh_hit"
}

# refuse_hookless_settings <argv...>: the settings the launch itself names
# (`--settings`, either spelling) are planwright's own, so one that switches
# plugin hooks off is refused. The value is read as a document whether or not
# it also names a file: the CLI trims more than a blank before it looks for
# the opening brace, and takes a value that opens with one as the document.
refuse_hookless_settings() {
  hs_prev=''
  for hs_a in "$@"; do
    hs_val=''
    case $hs_prev in
      --settings) hs_val=$hs_a ;;
    esac
    case $hs_a in
      --settings=*) hs_val=${hs_a#--settings=} ;;
    esac
    hs_prev=$hs_a
    [ -n "$hs_val" ] || continue
    hs_hit=$(settings_hookless "$hs_val")
    [ -z "$hs_hit" ] || refuse_option "refusing a launch whose settings switch plugin hooks off: the inline --settings document sets $hs_hit, so no planwright guard would run in the session"
    [ -f "$hs_val" ] && [ -r "$hs_val" ] || continue
    hs_doc=$(cat -- "$hs_val" 2>/dev/null) || continue
    hs_hit=$(settings_hookless "$hs_doc")
    [ -z "$hs_hit" ] || refuse_option "refusing a launch whose settings switch plugin hooks off: the --settings file $(printf '%s' "$hs_val" | tr -d '\000-\037\177' | cut -c1-200) sets $hs_hit, so no planwright guard would run in the session"
  done
}

# warn_hookless_settings: the project's and the user's settings files are not
# planwright's to refuse, so one that switches plugin hooks off is only said,
# from the directory the session starts in.
warn_hookless_settings() {
  ws_cwd=$(pwd 2>/dev/null) || ws_cwd=''
  for ws_f in "$ws_cwd/.claude/settings.json" "$ws_cwd/.claude/settings.local.json" \
    "${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/settings.json"; do
    [ -f "$ws_f" ] && [ -r "$ws_f" ] || continue
    ws_doc=$(cat -- "$ws_f" 2>/dev/null) || continue
    ws_hit=$(settings_hookless "$ws_doc")
    [ -z "$ws_hit" ] || printf '%s\n' "fleet-dispatch-env.sh: warning: $(printf '%s' "$ws_f" | tr -d '\000-\037\177') switches plugin hooks off ($ws_hit); a session that loads it runs with no planwright guard" >&2
  done
}

case ${1:-} in
  --print) ;;
  *)
    refuse_hookless_env
    refuse_hookless_args "$@"
    refuse_hookless_settings "$@"
    # Only where the session is about to start: its directory and environment.
    [ "$#" -eq 0 ] || [ "$opt_check" -ne 0 ] || [ "${1:-}" = --emit-launch ] || warn_hookless_settings
    ;;
esac

opt_pins=0
[ -z "$opt_handle$opt_token$opt_root$opt_home$opt_spec_root$opt_record$opt_tmpdir" ] || opt_pins=1
opt_any=0
[ "$opt_check" -eq 0 ] && [ "$opt_pins" -eq 0 ] && [ -z "$opt_inbound" ] || opt_any=1
if [ "$opt_any" -eq 1 ]; then
  [ "$#" -ge 1 ] || refuse_option "the launch options need a command to run"
  case $1 in
    --print | --emit-launch) refuse_option "the launch options take a command, not $1" ;;
  esac
  [ "$opt_check" -eq 0 ] || exit 0
fi

# resolve_self — print this wrapper's absolute path.
#
# For a bare name (no directory component), resolve it via PATH first so we have
# a path to absolutize — never `dirname`-of-a-bare-name (`.`), which would
# fabricate a CWD-relative "/<cwd>/<name>". `command -v` may itself return a
# RELATIVE path when PATH holds a relative element (e.g. `PATH=scripts:...`), so
# its result is absolutized below rather than trusted as-is. If a directory
# cannot be resolved, the value is kept rather than collapsed to a broken
# "/<basename>".
resolve_self() {
  rs_self=$0
  case $rs_self in
    */*) ;;
    *)
      rs_found=$(command -v "$rs_self" 2>/dev/null) || rs_found=
      [ -n "$rs_found" ] && rs_self=$rs_found
      ;;
  esac
  case $rs_self in
    /*) ;;
    */*)
      rs_dir=$(cd -- "$(dirname "$rs_self")" 2>/dev/null && pwd) || rs_dir=
      [ -n "$rs_dir" ] && rs_self="$rs_dir/$(basename "$rs_self")"
      ;;
  esac
  printf '%s\n' "$rs_self"
}

# planwright_root — print the installation root this wrapper belongs to, derived
# from its own location (<root>/scripts/fleet-dispatch-env.sh). Self-location is
# what makes it survive a plugin update: a captured version-bearing path, or a
# symlink pointing at one, goes stale the moment the version changes, which is
# exactly the ephemeral-value capture the machine-local-environment rule forbids.
# Prints nothing when the parent cannot be resolved.
planwright_root() {
  pr_self=$(resolve_self)
  case $pr_self in
    */*) (cd -- "$(dirname "$pr_self")/.." 2>/dev/null && pwd -P) ;;
  esac
}

# export_root_vars — publish the resolved root as the two variables that head
# the core root chain the guard trusts (worker-command-guard.sh asks
# resolve-root.sh for it: $PLANWRIGHT_ROOT, then $CLAUDE_PLUGIN_ROOT).
#
# Claude Code exports CLAUDE_PLUGIN_ROOT only for a hook it delivers from plugin
# context; a hook arriving through a `--settings` fragment gets no such context,
# so without this the fragment's hook command resolves against an empty value and
# never runs — every dispatched worker then prompts on every routine command.
#
# Unlike the ghost-text pin, these do NOT override an inherited value: both are
# documented operator overrides (tests, adopters pointing at a checkout), and the
# wrapper must not silently outrank a root the operator chose. --root is that
# choice made explicit by the dispatcher, so it is set before this runs. The
# one exception is a value naming an older plugin-cache copy the installed
# record no longer names (see fresh_root): that is a pin the launching session
# carried across an upgrade, not a choice, so the worker gets the installed
# root instead. An explicit --root is the dispatcher's resolved root and is
# applied as given: the dispatchers resolve it fresh themselves.
# warn_unresolved_root — say so, once, when neither an operator value nor
# self-location produced a root. Not fatal: the launch's own mode source is the
# settings fragment, not this. But never silent, because the only symptom is a
# worker prompting on every routine command, which reads as a hung worker
# rather than as a path that never resolved.
warn_unresolved_root() {
  [ "${root_warned:-0}" = 1 ] && return 0
  root_warned=1
  printf '%s\n' "fleet-dispatch-env.sh: cannot derive the planwright root from $0; the worker's auto-approve hook will not resolve and it will prompt on every command" >&2
}

# fresh_root <name> <value>: print <value>, or the installed root where
# <value> is a stale cached copy, saying so on stderr. Only a path inside the
# plugin cache (once canonical, so a link into it counts) can be stale, so
# nothing else costs a resolver run; with no resolver beside this wrapper the
# value stands.
fresh_root() {
  fr_val=$2
  fr_phys=''
  [ -z "$fr_val" ] || fr_phys=$(cd -P -- "$fr_val" 2>/dev/null && pwd -P) || fr_phys=''
  case $fr_phys in
    */plugins/cache/*) ;;
    *)
      printf '%s\n' "$fr_val"
      return 0
      ;;
  esac
  fr_rir=$(dirname "$(resolve_self)")/resolve-installed-roots.sh
  if [ -f "$fr_rir" ]; then
    fr_new=$(/bin/sh "$fr_rir" --fresh "$fr_val" 2>/dev/null </dev/null) || fr_new=''
    if [ -n "$fr_new" ] && [ "$fr_new" != "$fr_val" ]; then
      printf '%s\n' "fleet-dispatch-env.sh: $1 named $(printf '%s' "$fr_val" | tr -d '\000-\037\177'), a planwright copy the installed record no longer names; the session gets the installed root $(printf '%s' "$fr_new" | tr -d '\000-\037\177') instead" >&2
      fr_val=$fr_new
    fi
  fi
  printf '%s\n' "$fr_val"
}

# fresh_pair <planwright-root> <plugin-root>: FP_PW and FP_CP, the two values
# through fresh_root, the resolver run once when both name the same root.
fresh_pair() {
  FP_PW=$(fresh_root PLANWRIGHT_ROOT "$1")
  if [ "$2" = "$1" ]; then
    FP_CP=$FP_PW
  else
    FP_CP=$(fresh_root CLAUDE_PLUGIN_ROOT "$2")
  fi
}

# An operator value stands on its own: it must survive even when self-location
# fails, since the two are independent answers to the same question and either
# alone is complete. That branch is guarded by construction rather than by a
# test — reaching it needs a $0 that resolves to nothing, which cannot be staged
# from a test that has to invoke this script by a path in the first place.
export_root_vars() {
  er_root=$(planwright_root)
  er_pw=${PLANWRIGHT_ROOT:-$er_root}
  er_cp=${CLAUDE_PLUGIN_ROOT:-$er_root}
  if [ -z "$opt_root" ]; then
    fresh_pair "$er_pw" "$er_cp"
    er_pw=$FP_PW
    er_cp=$FP_CP
  fi
  [ -n "$er_pw" ] && {
    PLANWRIGHT_ROOT=$er_pw
    export PLANWRIGHT_ROOT
  }
  [ -n "$er_cp" ] && {
    CLAUDE_PLUGIN_ROOT=$er_cp
    export CLAUDE_PLUGIN_ROOT
  }
  { [ -n "$er_pw" ] && [ -n "$er_cp" ]; } || warn_unresolved_root
  return 0
}

if [ "$#" -eq 0 ]; then
  usage
fi

if [ "$1" = "--print" ]; then
  [ "$#" -eq 1 ] || usage
  printf '%s=%s\n' "$GHOST_TEXT_KEY" "$GHOST_TEXT_VALUE"
  # Same resolution and the same diagnostic as the exec path: a launcher that
  # cannot wrap the exec builds its environment from these lines alone, so an
  # operator override omitted here is an override lost.
  _root=$(planwright_root)
  fresh_pair "${PLANWRIGHT_ROOT:-$_root}" "${CLAUDE_PLUGIN_ROOT:-$_root}"
  _pw=$FP_PW
  _cp=$FP_CP
  [ -n "$_pw" ] && printf 'PLANWRIGHT_ROOT=%s\n' "$_pw"
  [ -n "$_cp" ] && printf 'CLAUDE_PLUGIN_ROOT=%s\n' "$_cp"
  { [ -n "$_pw" ] && [ -n "$_cp" ]; } || warn_unresolved_root
  exit 0
fi

if [ "$1" = "--emit-launch" ]; then
  shift
  [ "$#" -ge 1 ] || usage
  # Resolve this wrapper's own absolute path. The emitted launch verb must be the
  # repo-contained scripts/*.sh path the worker-command-guard trusts (REQ-A1.10
  # of worker-permission-ergonomics), so the constructed launch is auto-approved
  # without a permission flood (D-5, REQ-B1.2).
  # A value that is still a bare name after resolution means `command -v` found
  # nothing; the guard then resolves it against the launch cwd — the honest
  # fallback, not a fabrication.
  self=$(resolve_self)
  # Construct the launch line: the wrapper prefix (which applies the pin when the
  # line is exec'd) followed by the caller-supplied launch argv. The prefix is
  # emitted by CODE — the pin is a structural property of dispatch, never a prose
  # step the model must remember (REQ-B1.1). Every token is single-quote-wrapped:
  # a single-quoted token is inert to the shell (spaces and metacharacters
  # included), preserving the argument-boundary safety the exec path gets from
  # `exec "$@"`, AND it is accepted by the worker-command-guard tokenizer, so the
  # emitted line stays deterministically auto-approved (D-5, REQ-B1.2).
  #
  # An embedded single quote is emitted with the CONCATENATION form `'"'"'` (close
  # quote, a double-quoted quote, reopen quote) — NOT the `'\''` backslash form,
  # which the guard deliberately DEFERS on. The `'"'"'` form carries no backslash,
  # so the guard tokenizes it cleanly (verified) and a wrapper path or argument
  # containing an apostrophe (e.g. a checkout under /Users/O'Connor) still yields
  # an auto-approved launch. A newline is the one thing that cannot sit in a
  # single-line launch command, so a token containing one is refused (exit 2)
  # before anything is emitted; it is not a valid dispatch token. The message
  # never echoes the token content (mirrors the guard's never-reflect discipline).
  nl=$(printf '\nx')
  nl=${nl%x}
  for _tok in "$self" "$@"; do
    case $_tok in
      *"$nl"*)
        echo "fleet-dispatch-env.sh: --emit-launch: a launch token contains a newline, which cannot be emitted as a single-line launch" >&2
        exit 2
        ;;
    esac
  done
  emit_token() {
    # Single-quote-wrap; an embedded single quote becomes the backslash-free
    # concatenation `'"'"'` the guard accepts. The sed runs only for a token that
    # actually contains a quote (rare — an apostrophe in the checkout path).
    case $1 in
      *\'*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\"'\"'/g")" ;;
      *) printf "'%s'" "$1" ;;
    esac
  }
  emit_token "$self"
  for _arg in "$@"; do
    printf ' '
    emit_token "$_arg"
  done
  printf '\n'
  exit 0
fi

# Normal path: pin the hardened environment, then hand control to the launch
# command. `export` makes the value visible to the launched session and every
# descendant it spawns; the unconditional set overrides any inherited value.
export "$GHOST_TEXT_KEY=$GHOST_TEXT_VALUE"
# The launcher's mark that it already checked its own copy against the record
# would keep the session from hearing that the copy it runs is stale, and its
# backend is not the session's: only the rung launching this session asks for
# one, through PLANWRIGHT_LAUNCH_BACKEND, which goes no further.
launch_backend=${PLANWRIGHT_LAUNCH_BACKEND:-}
unset PLANWRIGHT_COPY_CHECKED PLANWRIGHT_SESSION_BACKEND PLANWRIGHT_LAUNCH_BACKEND
# A mission-control duty runs with its program exported, and a session it
# launches would hand that to the panel mod, which then takes the program's
# wakes in that session. No launched session is activated that way: a
# mission-control session is activated by its own record.
unset PLANWRIGHT_MC_PROGRAM PLANWRIGHT_MC_TARGET PLANWRIGHT_MC_DUTY
if [ "$launch_backend" = stream-json ]; then
  PLANWRIGHT_SESSION_BACKEND=stream-json
  export PLANWRIGHT_SESSION_BACKEND
fi
if [ "$opt_pins" -eq 1 ]; then
  unset PLANWRIGHT_TOWER_ID PLANWRIGHT_TOWER_SESSION_ID PLANWRIGHT_TOWER_PID \
    PLANWRIGHT_TOWER_CHECKOUT PLANWRIGHT_REPO_ROOT PLANWRIGHT_ORCH_STATE_DIR \
    PLANWRIGHT_WORKER_SPEC_ROOT PLANWRIGHT_WORKER_SESSION_RECORD PLANWRIGHT_SESSION_HANDLE
fi
if [ -n "$opt_handle" ]; then
  PLANWRIGHT_WORKER_HANDLE=$opt_handle
  PLANWRIGHT_WORKER_SCOPE=$opt_scope
  export PLANWRIGHT_WORKER_HANDLE PLANWRIGHT_WORKER_SCOPE
fi
if [ -n "$opt_token" ]; then
  PLANWRIGHT_WORKER_LAUNCH_TOKEN=$opt_token
  export PLANWRIGHT_WORKER_LAUNCH_TOKEN
fi
# The dispatcher's root replaces an inherited one here: under a detached
# session "inherited" means the tmux server's environment, which can be stale.
if [ -n "$opt_root" ]; then
  PLANWRIGHT_ROOT=$opt_root
  CLAUDE_PLUGIN_ROOT=$opt_root
  export PLANWRIGHT_ROOT CLAUDE_PLUGIN_ROOT
fi
if [ -n "$opt_home" ]; then
  PLANWRIGHT_FLEET_STATE_DIR=$opt_home
  export PLANWRIGHT_FLEET_STATE_DIR
fi
if [ -n "$opt_spec_root" ]; then
  PLANWRIGHT_WORKER_SPEC_ROOT=$opt_spec_root
  export PLANWRIGHT_WORKER_SPEC_ROOT
fi
if [ -n "$opt_record" ]; then
  PLANWRIGHT_WORKER_SESSION_RECORD=$opt_record
  export PLANWRIGHT_WORKER_SESSION_RECORD
fi
if [ -n "$opt_record" ] && [ -z "${LEFTHOOK_EXCLUDE+x}" ]; then
  he=$(sed -n 's/^hook_exclude=//p' "$opt_record" 2>/dev/null | head -n 1)
  case $he in
    '' | *[!A-Za-z0-9_,-]* | ,* | *, | *,,*) ;;
    *)
      LEFTHOOK_EXCLUDE=$he
      export LEFTHOOK_EXCLUDE
      ;;
  esac
fi
if [ -n "$opt_tmpdir" ]; then
  TMPDIR=$opt_tmpdir
  export TMPDIR
fi
if [ -n "$opt_inbound" ]; then
  PLANWRIGHT_MESSAGING_INBOUND=$opt_inbound
  export PLANWRIGHT_MESSAGING_INBOUND
fi
export_root_vars
if [ -n "$caller_lc_all_set" ]; then
  LC_ALL=$caller_lc_all
else
  unset LC_ALL
fi
exec "$@"
