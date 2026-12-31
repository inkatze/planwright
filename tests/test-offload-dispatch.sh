#!/bin/bash
# Tests for scripts/offload-dispatch.sh — the /offload dispatch primitive
# (execution-backends Task 6; D-1, REQ-C1.5).
#
# Contract under test (the fixture half of REQ-C1.5's verification path):
#   - `report <backend> <handle>` emits the standardized worker report: the
#     handle plus an observe/attach hint appropriate to the backend's
#     advertised set, under `status reported` (grammar validated, dispatch and
#     liveness NOT verified). tmux (can_observe=true, interactive=true) gets a
#     single-quoted capture-pane observe hint and a window attach hint;
#     subagent (can_observe=false, interactive=false) reports the
#     no-observe-surface fact (act on the completion signal) and the
#     not-human-attachable fact — a rung with no observe surface reports that
#     fact, never an invented hint.
#   - `dispatch tmux <prompt-file>` spawns the worker via `tmux new-window`
#     (never send-keys; the petition travels as a FILE READ of an absolutized
#     path, never spliced into the command line, and `--` pins it as the
#     prompt so leading-dash content can never become a `claude` option),
#     captures the window-id handle from STDOUT ONLY (stderr chatter on a
#     successful spawn must not corrupt the handle), and emits the report
#     with `status  dispatched`.
#   - a FAILED dispatch produces a visible failure report (`status  failed` +
#     reason, `(no output)` when tmux was silent) and exit 1 — never a silent
#     drop (REQ-C1.5).
#   - `dispatch print <prompt-file>` prepares the manual launch: it prints the
#     exact wrapped `claude -- "$(cat -- '<abs-path>')"` launch command, reports that
#     no process exists until the human runs it, and reports the
#     spawn-deferred observe fact.
#   - harness-native rungs (`subagent`) and inline work (`in-session`) are
#     visibly refused by `dispatch` (the harness dispatches those; `report`
#     covers the post-dispatch subagent report), and the session-grade
#     contract rows (`stream-json-persistent`, `headless-oneshot`) are
#     visibly refused because `/offload` drives only the tmux and print
#     rungs; the session-grade backends dispatch through `/orchestrate`'s
#     own primitives, not this skill.
#   - hostile handles (charset, leading dash, over-length, empty), unsafe
#     prompt-file paths (single quote, control bytes, unreadable), unknown
#     backends, and usage errors are refused before use, never interpolated,
#     with sanitized diagnostics (REQ-K1.5 posture, mirroring
#     orchestrate-relay.sh).
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -u
# The usage gate reads the status-line mirror when present; a fixture never
# reads the host's real one.
export PLANWRIGHT_USAGE_MIRROR=""
LC_ALL=C
export LC_ALL
unset CDPATH
# A headless host session must not leak its launch identity into the cases.
unset PLANWRIGHT_SESSION_BACKEND PLANWRIGHT_WORKER_SESSION_RECORD

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../scripts/offload-dispatch.sh"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/offload-dispatch-test.XXXXXX")" || {
  echo "FAIL: mktemp could not create a work dir" >&2
  exit 1
}
trap 'rm -rf "$tmp"' EXIT

failures=0

fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}

ok() {
  echo "ok: $1"
}

# Dispatch now resolves a launch tier, which reaches the allocation store and
# the config overlays. Every invocation is therefore pinned to this test's own
# sandbox: without this the suite would read the developer's repo config (so a
# local `allocation_model_offload:` would flip the exact-launch assertions) and
# WRITE REAL LEDGER ROWS into the operator's state directory on any machine
# where a fleet home resolves.
sandbox_env() {
  PLANWRIGHT_FLEET_STATE_DIR="$tmp/fleet-home" \
    PLANWRIGHT_CONFIG_DEFAULTS="$tmp/core-defaults.yml" \
    PLANWRIGHT_ADOPTER_OVERLAY="$tmp/adopter" \
    PLANWRIGHT_REPO_ROOT=none \
    PLANWRIGHT_LOCAL_CONFIG="" \
    "$@"
}
mkdir -p "$tmp/fleet-home" "$tmp/adopter" "$tmp/repo-root/.claude"
cp "$here/../config/defaults.yml" "$tmp/core-defaults.yml" || {
  echo "FAIL: cannot seed the core config" >&2
  exit 1
}

run() {
  sandbox_env /bin/sh "$script" "$@"
}

# PATH-stub invocation confined to a function-local command prefix (never a
# bare `PATH=... fn` prefix on a function call, whose persistence is
# shell-dependent).
stubbin="$tmp/bin"
run_stub() {
  PATH="$stubbin:$PATH" sandbox_env /bin/sh "$script" "$@"
}

if [ ! -x "$script" ]; then
  echo "FAIL: scripts/offload-dispatch.sh missing or not executable at $script" >&2
  exit 1
fi

promptfile="$tmp/petition.txt"
printf 'Summarize the release notes since v0.29.0\n' >"$promptfile" || {
  echo "FAIL: cannot write the petition fixture" >&2
  exit 1
}

# 1. report tmux: status reported, handle, quoted observe/attach hints.
out=$(run report tmux @5) || fail "report tmux exited nonzero"
printf '%s\n' "$out" | grep -q "status	reported" || fail "report tmux: status must be 'reported', not an unverified 'dispatched'"
printf '%s\n' "$out" | grep -q "handle	@5" || fail "report tmux: handle line missing"
printf '%s\n' "$out" | grep -q "capture-pane -p -t '@5'" || fail "report tmux: observe hint missing or -t target unquoted"
printf '%s\n' "$out" | grep -q "select-window -t '@5'" || fail "report tmux: attach hint missing or -t target unquoted"
printf '%s\n' "$out" | grep -q 'send-keys' && fail "report tmux: emitted a send-keys path (never-impersonate)"
ok "report tmux carries status reported, handle, quoted observe/attach hints"

# 2. report subagent: no observe surface reported as fact; not attachable.
out=$(run report subagent agent-abc.1) || fail "report subagent exited nonzero"
printf '%s\n' "$out" | grep -q "status	reported" || fail "report subagent: status line missing"
printf '%s\n' "$out" | grep -q "handle	agent-abc.1" || fail "report subagent: handle line missing"
printf '%s\n' "$out" | grep -qi 'no observe surface' || fail "report subagent: no-observe-surface fact missing"
printf '%s\n' "$out" | grep -qi 'completion' || fail "report subagent: completion-signal guidance missing"
printf '%s\n' "$out" | grep -qi 'not human-attachable' || fail "report subagent: not-attachable fact missing"
ok "report subagent states the no-observe-surface and not-attachable facts"

# 3. hostile handles refused with a diagnostic, never interpolated.
check_refused_report() {
  rc=0
  out=$(run report "$1" "$2" 2>"$tmp/err") || rc=$?
  [ "$rc" -eq 2 ] || fail "$3: expected exit 2, got $rc"
  [ -z "$out" ] || fail "$3: emitted a report"
  [ -s "$tmp/err" ] || fail "$3: refusal carried no diagnostic"
}
check_refused_report tmux '@5;rm -rf /' "hostile tmux handle (metacharacters)"
check_refused_report tmux '-x' "leading-dash handle (option injection)"
check_refused_report tmux '' "empty handle"
check_refused_report subagent '@5' "tmux-charset handle against the stricter subagent grammar"
long_handle=$(printf 'a%.0s' $(seq 1 129))
check_refused_report tmux "$long_handle" "over-length (129-char) handle"
for b in print in-session nosuch; do
  check_refused_report "$b" whatever "report for unsupported backend '$b'"
done
ok "hostile handles and unsupported report backends refused (exit 2, diagnostic, no report)"

# 4. dispatch tmux via a PATH stub: report carries the stub's window id; the
#    petition travels as an absolutized file-read argv, pinned behind `--`.
mkdir -p "$stubbin" || {
  echo "FAIL: cannot create the stub bin dir" >&2
  exit 1
}
cat >"$stubbin/tmux" <<EOF || exit 1
#!/bin/sh
printf '%s\n' "\$@" >>"$tmp/tmux-argv"
echo '@7'
EOF
chmod +x "$stubbin/tmux" || exit 1
resolved=$(PATH="$stubbin:$PATH" command -v tmux)
[ "$resolved" = "$stubbin/tmux" ] || {
  echo "FAIL: tmux stub did not shadow the real tmux (resolved: $resolved)" >&2
  exit 1
}

out=$(run_stub dispatch tmux "$promptfile") || fail "dispatch tmux exited nonzero"
printf '%s\n' "$out" | grep -q "status	dispatched" || fail "dispatch tmux: status line missing"
printf '%s\n' "$out" | grep -q "handle	@7" || fail "dispatch tmux: handle from tmux not reported"
printf '%s\n' "$out" | grep -q "capture-pane -p -t '@7'" || fail "dispatch tmux: quoted observe hint missing"
printf '%s\n' "$out" | grep -q "select-window -t '@7'" || fail "dispatch tmux: quoted attach hint missing"
grep -q 'new-window' "$tmp/tmux-argv" || fail "dispatch tmux: did not use new-window"
grep -q 'offload-' "$tmp/tmux-argv" || fail "dispatch tmux: window not named with the offload- prefix"
grep -q 'send-keys' "$tmp/tmux-argv" && fail "dispatch tmux: used send-keys (never-impersonate)"
# The petition text must travel as a file read, never inline in the argv...
grep -q 'Summarize the release notes' "$tmp/tmux-argv" && fail "dispatch tmux: prompt content spliced into argv"
# ...and the (absolute) prompt-file path must actually be passed to the worker.
grep -qF "$promptfile" "$tmp/tmux-argv" || fail "dispatch tmux: prompt-file path absent from the worker argv"
# `--` pins the prompt as a positional: leading-dash petition content can
# never be parsed as a claude option. Any resolved launch-tier flags arrive as
# argv the spawned shell forwards through "$@", ahead of that pin, so they are
# never spliced into the script text.
# shellcheck disable=SC2016 # the spawned shell's literal text is the needle
grep -q 'exec "$@" -- "$p"' "$tmp/tmux-argv" \
  || fail "dispatch tmux: the launch is not pinned with -- end-of-options"
grep -qx 'claude' "$tmp/tmux-argv" || fail "dispatch tmux: claude is not the launched command word"
grep -qx -- '--settings' "$tmp/tmux-argv" \
  && fail "dispatch tmux: a petition with no --profile must launch with no profile"
grep -qx -e '--inbound' -e '--identity' "$tmp/tmux-argv" \
  && fail "dispatch tmux: a petition with no --profile must neither ask for inbound messages nor carry a worker identity"
ok "dispatch tmux reports the spawned window handle; petition rides an absolutized file read behind --"

# 4a. a session-kind launch: --profile goes through the dispatch-env wrapper
#     with the shipped fragment, --name names the window and the session, and
#     --key resolves the tier at that allocation key.
: >"$tmp/tmux-argv"
out=$(PATH="$stubbin:$PATH" sandbox_env env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT /bin/sh "$script" \
  dispatch tmux "$promptfile" --profile mission-control --name mc-alpha-reviewer-1 --key execution) \
  || fail "dispatch tmux --profile exited nonzero"
grep -q 'fleet-dispatch-env.sh$' "$tmp/tmux-argv" || fail "dispatch tmux --profile: not launched through fleet-dispatch-env.sh"
grep -q '/config/mission-control-settings.json$' "$tmp/tmux-argv" || fail "dispatch tmux --profile: the mission-control fragment is not passed"
grep -qx -- '--settings' "$tmp/tmux-argv" || fail "dispatch tmux --profile: no --settings word"
[ "$(grep -cx 'mc-alpha-reviewer-1' "$tmp/tmux-argv")" = 2 ] \
  || fail "dispatch tmux --name: the name must name both the window and the session"
if ! grep -qx -- '--model' "$tmp/tmux-argv" || ! grep -qx 'opus' "$tmp/tmux-argv"; then
  fail "dispatch tmux --key execution: the execution key's model is not applied"
fi
root_real=$(cd "$here/.." && pwd -P)
if ! grep -qx -- '--root' "$tmp/tmux-argv" || ! grep -qxF "$root_real" "$tmp/tmux-argv"; then
  fail "dispatch tmux --profile: the wrapper is not pinned to this install's root"
fi
if ! grep -qx -- '--inbound' "$tmp/tmux-argv" || ! grep -qx 'accept' "$tmp/tmux-argv"; then
  fail "dispatch tmux --profile: the session does not accept inbound messages"
fi
grep -qx -- '--identity' "$tmp/tmux-argv" && fail "dispatch tmux --profile mission-control: a non-worker profile carried the worker identity"
for v in PLANWRIGHT_WORKER_HANDLE PLANWRIGHT_WORKER_SCOPE PLANWRIGHT_WORKER_LAUNCH_TOKEN PLANWRIGHT_SESSION_HANDLE; do
  grep -qx -- "$v" "$tmp/tmux-argv" || fail "dispatch tmux --profile mission-control: an inherited $v is not dropped"
done
# A window starts from the tmux server's environment, which may carry some
# mission-control session's row token; a window handed none drops it.
grep -A1 -x -- '-u' "$tmp/tmux-argv" | grep -qx PLANWRIGHT_MC_TOKEN \
  || fail "dispatch tmux --profile mission-control with no token: an inherited PLANWRIGHT_MC_TOKEN is not dropped"
# The token is taken only as the launcher's explicit argument, never from
# the dispatcher's own environment.
: >"$tmp/tmux-argv"
PATH="$stubbin:$PATH" sandbox_env env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT PLANWRIGHT_MC_TOKEN=tok-env /bin/sh "$script" \
  dispatch tmux "$promptfile" --profile mission-control --name mc-alpha-mc-1 --scope spec:alpha-3 >/dev/null \
  || fail "dispatch tmux --profile mission-control with an inherited token exited nonzero"
grep -q 'PLANWRIGHT_MC_TOKEN=' "$tmp/tmux-argv" && fail "dispatch tmux --profile mission-control: a token from the environment reached the window"
: >"$tmp/tmux-argv"
PATH="$stubbin:$PATH" sandbox_env env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT PLANWRIGHT_MC_TOKEN=tok-env /bin/sh "$script" \
  dispatch tmux "$promptfile" --profile mission-control --mc-token tok-arg --name mc-alpha-mc-2 --scope spec:alpha-3 >/dev/null \
  || fail "dispatch tmux --profile mission-control --mc-token exited nonzero"
grep -qx 'PLANWRIGHT_MC_TOKEN=tok-arg' "$tmp/tmux-argv" || fail "dispatch tmux --mc-token: the window does not hold the token it was given"
# --keep-config-env hands the window the overlays that are set, a value with
# a space intact, and no others; without it none rides the argv.
: >"$tmp/tmux-argv"
mkdir -p "$tmp/over lay"
PATH="$stubbin:$PATH" sandbox_env env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT -u PLANWRIGHT_CONFIG_STRICT_OVERLAYS \
  PLANWRIGHT_ADOPTER_OVERLAY="$tmp/over lay" /bin/sh "$script" \
  dispatch tmux "$promptfile" --profile mission-control --name mc-alpha-mc-3 --keep-config-env >/dev/null \
  || fail "dispatch tmux --keep-config-env exited nonzero"
if ! grep -qxF "PLANWRIGHT_ADOPTER_OVERLAY=$tmp/over lay" "$tmp/tmux-argv" \
  || ! grep -qxF "PLANWRIGHT_CONFIG_DEFAULTS=$tmp/core-defaults.yml" "$tmp/tmux-argv" \
  || ! grep -qx 'PLANWRIGHT_LOCAL_CONFIG=' "$tmp/tmux-argv"; then
  fail "dispatch tmux --keep-config-env: the window is not handed each set overlay whole: $(cat "$tmp/tmux-argv")"
fi
grep -q '^PLANWRIGHT_CONFIG_STRICT_OVERLAYS=' "$tmp/tmux-argv" \
  && fail "dispatch tmux --keep-config-env: an overlay that is not set reached the window"
# run_window <bin-dir> <server-env>: run the window's own command (everything
# after `-c <dir>`) against the fake claude in <bin-dir>, under an assignment
# the tmux server's environment would carry. The stub logs every tmux call to
# one file, so the read stops where the dispatcher's next call begins.
run_window() {
  rw_bin=$1
  rw_env=$2
  rw_seen=0
  set --
  while IFS= read -r rw_a; do
    [ "$rw_a" != display-message ] || break
    if [ "$rw_seen" = 0 ]; then
      [ "$rw_a" = /bin/sh ] || continue
      rw_seen=1
    fi
    set -- "$@" "$rw_a"
  done <"$tmp/tmux-argv"
  # With no command, env would print the whole environment and exit 0.
  [ "$#" -gt 0 ] || {
    fail "run_window: no window command was recorded"
    return 1
  }
  env "PATH=$rw_bin:$PATH" "$rw_env" "$@"
}
# The kept overlay must be in the launched session's environment, not merely
# present on the argv.
: >"$tmp/tmux-argv"
mkdir -p "$tmp/keepbin"
cat >"$tmp/keepbin/claude" <<EOF || exit 1
#!/bin/sh
printf '%s\n' "\${PLANWRIGHT_ADOPTER_OVERLAY-<unset>}" >"$tmp/keep-session-overlay"
EOF
chmod +x "$tmp/keepbin/claude" || exit 1
PATH="$stubbin:$PATH" sandbox_env env PLANWRIGHT_ADOPTER_OVERLAY="$tmp/over lay" /bin/sh "$script" \
  dispatch tmux "$promptfile" --keep-config-env >/dev/null \
  || fail "dispatch tmux --keep-config-env without a profile exited nonzero"
run_window "$tmp/keepbin" PLANWRIGHT_ADOPTER_OVERLAY=from-the-server
[ "$(cat "$tmp/keep-session-overlay" 2>&1)" = "$tmp/over lay" ] \
  || fail "dispatch tmux --keep-config-env: the launched session holds '$(cat "$tmp/keep-session-overlay" 2>&1)', not the kept overlay"
: >"$tmp/tmux-argv"
PATH="$stubbin:$PATH" sandbox_env env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT PLANWRIGHT_ADOPTER_OVERLAY="$tmp/overlay" /bin/sh "$script" \
  dispatch tmux "$promptfile" --profile mission-control --name mc-alpha-mc-4 >/dev/null \
  || fail "dispatch tmux without --keep-config-env exited nonzero"
grep -q '^PLANWRIGHT_ADOPTER_OVERLAY=' "$tmp/tmux-argv" && fail "dispatch tmux: an overlay reached the window without --keep-config-env"
PATH="$stubbin:$PATH" sandbox_env /bin/sh "$script" dispatch print "$promptfile" --keep-config-env >/dev/null 2>"$tmp/keep-print.err"
kp_rc=$?
if [ "$kp_rc" != 2 ] || ! grep -q 'tmux rung only' "$tmp/keep-print.err"; then
  fail "dispatch print --keep-config-env is not refused as tmux-only (exit $kp_rc): $(cat "$tmp/keep-print.err")"
fi
: >"$tmp/tmux-argv"
PATH="$stubbin:$PATH" sandbox_env env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT PLANWRIGHT_MC_TOKEN=tok-1 /bin/sh "$script" \
  dispatch tmux "$promptfile" --profile worker --name mc-alpha-worker-1 --scope spec:alpha-3 >/dev/null \
  || fail "dispatch tmux --profile worker exited nonzero"
grep -q 'PLANWRIGHT_MC_TOKEN=' "$tmp/tmux-argv" && fail "dispatch tmux --profile worker: a worker window was handed a mission-control token"
grep -A1 -x -- '-u' "$tmp/tmux-argv" | grep -qx PLANWRIGHT_MC_TOKEN \
  || fail "dispatch tmux --profile worker: an inherited PLANWRIGHT_MC_TOKEN is not dropped"
if ! grep -A2 -x -- '--identity' "$tmp/tmux-argv" | tr '\n' ' ' | grep -q 'mc-alpha-worker-1 spec:alpha-3'; then
  fail "dispatch tmux --profile worker: the worker identity is not name and scope"
fi
for bad in '--profile /tmp/x.json' '--profile bogus' '--name bad=name' '--key Bad-Key' '--scope a/b' '--scope ..' '--scope .'; do
  rc=0
  # shellcheck disable=SC2086 # the option and its value, split on purpose
  run_stub dispatch tmux "$promptfile" $bad >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 2 ] || fail "dispatch tmux $bad: expected exit 2, got $rc"
done
for opt in '--profile worker' '--scope s'; do
  rc=0
  # shellcheck disable=SC2086 # the option and its value, split on purpose
  run dispatch print "$promptfile" $opt >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 2 ] || fail "dispatch print $opt: expected exit 2 (tmux only), got $rc"
done
mkdir -p "$tmp/noprof/scripts"
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"
cp "$here"/../scripts/*.sh "$tmp/noprof/scripts/"
stage_shell_bodies "$tmp/noprof/scripts/"
: >"$tmp/tmux-argv"
rc=0
PATH="$stubbin:$PATH" sandbox_env env PLANWRIGHT_ROOT="$tmp/noprof" /bin/sh "$tmp/noprof/scripts/offload-dispatch.sh" \
  dispatch tmux "$promptfile" --profile tower >/dev/null 2>"$tmp/err4a" || rc=$?
[ "$rc" -eq 2 ] || fail "dispatch tmux --profile with no readable profile: expected exit 2, got $rc"
[ ! -s "$tmp/tmux-argv" ] || fail "dispatch tmux --profile with no readable profile: tmux was still called"
# --strict-tier: an unreachable allocation store (allocation-apply exit 6)
# refuses with exit 6 and no tmux call, where the default degrades.
mkdir -p "$tmp/store6/config"
cp -R "$here/../scripts" "$tmp/store6/scripts"
stage_shell_bodies "$tmp/store6/scripts"
cp "$here/../config/"*-settings.json "$tmp/store6/config/"
printf '#!/bin/sh\nexit 6\n' >"$tmp/store6/scripts/allocation-apply.sh"
: >"$tmp/tmux-argv"
rc=0
PATH="$stubbin:$PATH" sandbox_env /bin/sh "$tmp/store6/scripts/offload-dispatch.sh" dispatch tmux "$promptfile" --strict-tier \
  >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 6 ] || fail "dispatch tmux --strict-tier with an unreachable store: expected exit 6, got $rc"
[ ! -s "$tmp/tmux-argv" ] || fail "dispatch tmux --strict-tier with an unreachable store: tmux was still called"
rc=0
PATH="$stubbin:$PATH" sandbox_env /bin/sh "$tmp/store6/scripts/offload-dispatch.sh" dispatch tmux "$promptfile" \
  >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "dispatch tmux without --strict-tier must degrade past an unreachable store, got $rc"
ok "dispatch tmux --profile/--name/--key launch a session kind under its shipped fragment"

# 4a2. REGRESSION: every launch form starts its session with prompt suggestions
#      off, whatever the tmux server's (or the operator's) environment says, so
#      a pane capture never shows text the operator did not type (fleet-autonomy
#      REQ-D1.1). Asserted on the environment the session is handed.
mkdir -p "$tmp/pinbin"
cat >"$tmp/pinbin/claude" <<EOF || exit 1
#!/bin/sh
printf '%s\n' "\${CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION-<unset>}" >"$tmp/pin-suggestion"
printf '%s\n' "\$@" >"$tmp/pin-argv"
EOF
chmod +x "$tmp/pinbin/claude" || exit 1
check_pinned() {
  [ "$(cat "$tmp/pin-suggestion" 2>&1)" = false ] \
    || fail "$1: the session starts with prompt suggestions '$(cat "$tmp/pin-suggestion" 2>&1)', not false"
  # A plain launch resolves no flags, so its whole argv is known: the petition,
  # behind the session name when it was given one.
  cp_name=''
  case $1 in
    *'(plain)') cp_argv=$(cat "$tmp/pin-argv" 2>&1) ;;
    *' --name pin-plain')
      cp_argv=$(cat "$tmp/pin-argv" 2>&1)
      cp_name="--name
pin-plain
"
      ;;
    *) cp_argv=$(tail -n 2 "$tmp/pin-argv" 2>&1) ;;
  esac
  [ "$cp_argv" = "$cp_name--
$(cat "$promptfile")" ] || fail "$1: the session is not handed its name and the petition behind --, got: $cp_argv"
}
for form in '' '--name pin-plain' '--keep-config-env' '--key execution' \
  '--profile worker --name pin-worker' '--profile tower --name pin-tower' '--profile mission-control --name pin-mc'; do
  : >"$tmp/tmux-argv"
  rm -f "$tmp/pin-suggestion" "$tmp/pin-argv"
  # shellcheck disable=SC2086 # the options and their values, split on purpose
  run_stub dispatch tmux "$promptfile" $form >/dev/null || fail "dispatch tmux $form exited nonzero"
  run_window "$tmp/pinbin" CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=true \
    || fail "dispatch tmux $form: the window's command exited nonzero"
  check_pinned "dispatch tmux ${form:-(plain)}"
done
for form in '' '--key execution'; do
  rm -f "$tmp/pin-suggestion" "$tmp/pin-argv"
  # shellcheck disable=SC2086 # the option and its value, split on purpose
  out=$(run dispatch print "$promptfile" $form) || fail "dispatch print $form exited nonzero"
  env "PATH=$tmp/pinbin:$PATH" CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=true \
    /bin/sh -c "$(printf '%s\n' "$out" | sed -n 's/^launch	//p')" \
    || fail "dispatch print $form: the launch line exited nonzero"
  check_pinned "dispatch print ${form:-(plain)}"
done
ok "every launch form starts its session with prompt suggestions off"

# 4a3. REGRESSION: `env` takes a command word holding `=` for an assignment, so
#      an install path with one in it must not cost the session its wrapper.
eq_od="$tmp/eq=install/scripts/offload-dispatch.sh"
mkdir -p "$tmp/eq=install" || exit 1
cp -R "$here/../scripts" "$here/../config" "$tmp/eq=install/" || exit 1
stage_shell_bodies "$tmp/eq=install/"
for form in 'tmux' 'tmux --profile worker --name eq-worker' 'print'; do
  : >"$tmp/tmux-argv"
  rm -f "$tmp/pin-suggestion" "$tmp/pin-argv"
  # shellcheck disable=SC2086 # the options and their values, split on purpose
  set -- $form
  eq_backend=$1
  shift
  out=$(PATH="$stubbin:$PATH" sandbox_env env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT /bin/sh "$eq_od" \
    dispatch "$eq_backend" "$promptfile" "$@") || fail "dispatch $form from a path holding =: exited nonzero"
  if [ "$eq_backend" = tmux ]; then
    run_window "$tmp/pinbin" CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=true \
      || fail "dispatch $form from a path holding =: the window's command exited nonzero"
  else
    env "PATH=$tmp/pinbin:$PATH" CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=true \
      /bin/sh -c "$(printf '%s\n' "$out" | sed -n 's/^launch	//p')" \
      || fail "dispatch $form from a path holding =: the launch line exited nonzero"
  fi
  check_pinned "dispatch $form from a path holding ="
done
ok "an install path holding = still starts its sessions through the wrapper"

# 4a4. A window starts from the tmux server's environment, which may carry the
#      identity, row token and planwright root of whichever session started it.
#      No launch is one of those sessions, so none keeps them, and each gets
#      this install's root. A named worker carries its own identity instead.
mkdir -p "$tmp/idbin"
cat >"$tmp/idbin/claude" <<EOF || exit 1
#!/bin/sh
env | grep -E '^(PLANWRIGHT_[A-Z_]*|CLAUDE_PLUGIN_ROOT)=' >"$tmp/id-env"
EOF
chmod +x "$tmp/idbin/claude" || exit 1
id_vars='PLANWRIGHT_WORKER_HANDLE PLANWRIGHT_WORKER_SCOPE PLANWRIGHT_WORKER_LAUNCH_TOKEN PLANWRIGHT_SESSION_HANDLE
  PLANWRIGHT_TOWER_ID PLANWRIGHT_TOWER_SESSION_ID PLANWRIGHT_TOWER_CHECKOUT PLANWRIGHT_MC_TOKEN'
for form in '' '--name id-plain' '--profile worker' '--profile worker --name id-worker --scope id-scope' \
  '--profile worker --name id-default' '--profile tower --name id-tower' '--profile mission-control --name id-mc'; do
  : >"$tmp/tmux-argv"
  rm -f "$tmp/id-env"
  # shellcheck disable=SC2086 # the options and their values, split on purpose
  PATH="$stubbin:$PATH" sandbox_env env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT /bin/sh "$script" \
    dispatch tmux "$promptfile" $form >/dev/null || fail "dispatch tmux $form exited nonzero"
  (
    for v in $id_vars; do export "$v=from-the-server"; done
    export CLAUDE_PLUGIN_ROOT="$tmp/server-root"
    run_window "$tmp/idbin" "PLANWRIGHT_ROOT=$tmp/server-root"
  ) || fail "dispatch tmux ${form:-(plain)}: the window's command exited nonzero"
  id_want=''
  case $form in
    *id-worker*) id_want='PLANWRIGHT_WORKER_HANDLE=id-worker PLANWRIGHT_WORKER_SCOPE=id-scope ' ;;
    *id-default*) id_want='PLANWRIGHT_WORKER_HANDLE=id-default PLANWRIGHT_WORKER_SCOPE=offload ' ;;
  esac
  id_got=$(for v in $id_vars; do grep "^$v=" "$tmp/id-env"; done | sort | tr '\n' ' ')
  [ "$id_got" = "$id_want" ] || fail "dispatch tmux ${form:-(plain)}: the session's identity is '$id_got', not '$id_want'"
  for v in PLANWRIGHT_ROOT CLAUDE_PLUGIN_ROOT; do
    grep -qxF "$v=$root_real" "$tmp/id-env" \
      || fail "dispatch tmux ${form:-(plain)}: $v is '$(sed -n "s/^$v=//p" "$tmp/id-env")', not this install's root"
  done
done
ok "no window keeps the tmux server's identities, and each gets this install's root"

# 4a4b. tmux does not take a `#` in a window's start directory literally, so a
#       dispatch from a directory whose path holds one is refused before the
#       launch tier resolves: no window, no record.
esc=$(printf '\033')
odd_dir="$tmp/odd$esc#dir"
mkdir -p "$odd_dir/sub" "$tmp/odd-state" || exit 1
for form in '' '--profile worker --name odd-worker'; do
  # The plain form runs below the directory holding the #, the other in it.
  odd_cwd=$odd_dir
  [ -n "$form" ] || odd_cwd=$odd_dir/sub
  : >"$tmp/tmux-argv"
  rc=0
  # shellcheck disable=SC2086 # the options and their values, split on purpose
  out=$(cd "$odd_cwd" && PATH="$stubbin:$PATH" sandbox_env env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT \
    PLANWRIGHT_FLEET_STATE_DIR="$tmp/odd-state" /bin/sh "$script" dispatch tmux "$promptfile" $form 2>"$tmp/err") || rc=$?
  [ "$rc" -eq 2 ] || fail "dispatch tmux ${form:-(plain)} from a directory holding #: expected exit 2, got $rc"
  [ -z "$out" ] || fail "dispatch tmux ${form:-(plain)} from a directory holding #: still reported: $out"
  grep -q 'working directory' "$tmp/err" || fail "dispatch tmux ${form:-(plain)} from a directory holding #: did not say why, got: $(cat "$tmp/err")"
  grep -q "$esc" "$tmp/err" && fail "dispatch tmux ${form:-(plain)} from a directory holding #: the refusal prints a raw control byte"
  [ ! -s "$tmp/tmux-argv" ] || fail "dispatch tmux ${form:-(plain)} from a directory holding #: tmux was still called"
  [ -z "$(ls -A "$tmp/odd-state")" ] || fail "dispatch tmux ${form:-(plain)} from a directory holding #: something was recorded"
done
out=$(cd "$odd_dir" && run dispatch print "$promptfile") \
  || fail "dispatch print from a directory holding #: was refused"
printf '%s\n' "$out" | grep -qx "status	prepared" \
  || fail "dispatch print from a directory holding #: prepared no launch"
ok "a working directory tmux would not take literally refuses the dispatch before any record"

# 4a5. Launched from a copy the installed record no longer names, a plain window
#      is pinned to the installed root, not to the copy it was launched from.
eq_scripts="$tmp/eq=install/scripts"
eq_state="$tmp/eq-state"
run_eq() {
  PATH="$stubbin:$PATH" sandbox_env env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT \
    PLANWRIGHT_FLEET_STATE_DIR="$eq_state" /bin/sh "$eq_od" "$@"
}
mkdir -p "$tmp/installed-root" "$eq_state" || exit 1
cat >"$eq_scripts/resolve-installed-roots.sh" <<EOF || exit 1
#!/bin/sh
printf '%s\n' "$tmp/installed-root"
EOF
: >"$tmp/tmux-argv"
run_eq dispatch tmux "$promptfile" >/dev/null || fail "dispatch tmux from an older copy exited nonzero"
eq_root=$(awk 'prev == "--root" { print; exit } { prev = $0 }' "$tmp/tmux-argv")
[ "$eq_root" = "$tmp/installed-root" ] \
  || fail "dispatch tmux from an older copy: the window is pinned to '$eq_root', not the installed root"
ok "a plain window launched from an older copy is pinned to the installed root"

# 4a6. A wrapper the rung cannot use refuses the dispatch: missing or unreadable
#      on both rungs, not executable on print alone. One that cannot emit the
#      print line leaves no fleet record of that launch.
run_eq dispatch print "$promptfile" >/dev/null || fail "dispatch print from the copied install exited nonzero"
grep -rq 'print-[0-9]' "$eq_state" || fail "a print dispatch left no fleet record, so the refusals below prove nothing"
check_wrapper_refused() {
  rm -rf "$eq_state"
  mkdir -p "$eq_state" || exit 1
  : >"$tmp/tmux-argv"
  rc=0
  out=$(run_eq dispatch "$1" "$promptfile" 2>"$tmp/err") || rc=$?
  [ "$rc" -eq 2 ] || fail "$2: dispatch $1 exited $rc, not 2"
  [ -z "$out" ] || fail "$2: dispatch $1 still reported: $out"
  [ ! -s "$tmp/tmux-argv" ] || fail "$2: dispatch $1 still called tmux"
  # A launch line that cannot be emitted fails after the launch tier's row.
  if [ "$3" = 'cannot emit' ]; then
    grep -rq 'print-[0-9]' "$eq_state" && fail "$2: dispatch $1 left a fleet record"
  else
    [ -z "$(ls -A "$eq_state")" ] || fail "$2: dispatch $1 recorded something"
  fi
  grep -q "$3" "$tmp/err" || fail "$2: dispatch $1 did not say why, got: $(cat "$tmp/err")"
}
cat >"$eq_scripts/fleet-dispatch-env.sh" <<'EOF' || exit 1
#!/bin/sh
[ "$1" != --emit-launch ] || {
  echo 'cannot emit' >&2
  exit 2
}
EOF
check_wrapper_refused print "a wrapper that cannot emit the launch line" 'cannot emit'
chmod -x "$eq_scripts/fleet-dispatch-env.sh" || exit 1
check_wrapper_refused print "a wrapper that is not executable" 'is not executable'
# The window hands the wrapper to /bin/sh, so it needs no execute bit there.
: >"$tmp/tmux-argv"
run_eq dispatch tmux "$promptfile" >/dev/null 2>"$tmp/err" \
  || fail "a wrapper that is not executable: dispatch tmux was refused: $(cat "$tmp/err")"
[ -s "$tmp/tmux-argv" ] || fail "a wrapper that is not executable: dispatch tmux opened no window"
# Root reads any file, so the unreadable case means nothing there.
chmod 300 "$eq_scripts/fleet-dispatch-env.sh" || exit 1
if [ ! -r "$eq_scripts/fleet-dispatch-env.sh" ]; then
  for b in tmux print; do
    check_wrapper_refused "$b" "an unreadable wrapper" 'missing or unreadable'
  done
fi
rm -f "$eq_scripts/fleet-dispatch-env.sh"
for b in tmux print; do
  check_wrapper_refused "$b" "a missing wrapper" 'missing or unreadable'
done
ok "a wrapper the rung cannot use refuses the dispatch before any record"

# 4b. a RELATIVE prompt-file path is absolutized before dispatch. The
#     expected form is pwd-normalized (a TMPDIR with a trailing slash makes
#     $tmp itself carry a double slash pwd would not).
: >"$tmp/tmux-argv"
printf 'relative petition\n' >"$tmp/rel-petition.txt"
tmp_norm=$(cd "$tmp" && pwd)
(cd "$tmp" && PATH="$stubbin:$PATH" sandbox_env /bin/sh "$script" dispatch tmux rel-petition.txt >/dev/null) || fail "relative-path dispatch exited nonzero"
grep -qF "$tmp_norm/rel-petition.txt" "$tmp/tmux-argv" || fail "relative prompt path was not absolutized in the worker argv"
grep -A1 -x -- '-c' "$tmp/tmux-argv" | grep -qxF "$tmp_norm" || fail "the window does not open in the caller's directory"
ok "a relative prompt-file path is absolutized before dispatch"

# 4b2. REGRESSION: a dash-leading RELATIVE prompt path must absolutize against
#      the cwd, not be swallowed as a `cd` option (cd -- discipline): without
#      `--`, `cd "-P"` resolves against $HOME and the dispatch misresolves.
: >"$tmp/tmux-argv"
mkdir -p "$tmp/-P" || exit 1
printf 'dash-dir petition\n' >"$tmp/-P/pet.txt"
(cd "$tmp" && PATH="$stubbin:$PATH" sandbox_env /bin/sh "$script" dispatch tmux "-P/pet.txt" >/dev/null 2>&1) || fail "dash-leading relative prompt path: dispatch exited nonzero"
grep -qF "$tmp_norm/-P/pet.txt" "$tmp/tmux-argv" || fail "dash-leading relative prompt path was not absolutized against the cwd"
ok "a dash-leading relative prompt path absolutizes against the cwd (cd -- discipline)"

# 4c. REGRESSION: stderr chatter on a SUCCESSFUL spawn must not corrupt the
#     handle into a false failure (streams captured separately).
: >"$tmp/tmux-argv"
cat >"$stubbin/tmux" <<EOF || exit 1
#!/bin/sh
printf '%s\n' "\$@" >>"$tmp/tmux-argv"
echo 'warning: deprecated option in ~/.tmux.conf' >&2
echo '@7'
EOF
chmod +x "$stubbin/tmux" || exit 1
rc=0
out=$(run_stub dispatch tmux "$promptfile") || rc=$?
[ "$rc" -eq 0 ] || fail "stderr chatter on success: expected exit 0, got $rc"
printf '%s\n' "$out" | grep -q "status	dispatched" || fail "stderr chatter on success: reported failure over a live worker"
printf '%s\n' "$out" | grep -q "handle	@7" || fail "stderr chatter on success: handle corrupted by stderr"
ok "stderr chatter on a successful spawn does not corrupt the handle (no false failure)"

# 4d. tmux exits 0 but prints an unusable window id: failure report + exit 1.
cat >"$stubbin/tmux" <<'EOF'
#!/bin/sh
echo 'not a window id !!'
EOF
chmod +x "$stubbin/tmux" || exit 1
rc=0
out=$(run_stub dispatch tmux "$promptfile" 2>"$tmp/err4d") || rc=$?
[ "$rc" -eq 1 ] || fail "unusable window id: expected exit 1, got $rc"
printf '%s\n' "$out" | grep -q "status	failed" || fail "unusable window id: no failure report"
printf '%s\n' "$out" | grep -qi 'unusable window id' || fail "unusable window id: reason missing"
ok "an unusable window id from tmux produces a failure report and exit 1"

# 5. failed dispatch: visible failure report + exit 1 exactly, never silent;
#    tmux's stderr reaches the reason line.
cat >"$stubbin/tmux" <<'EOF'
#!/bin/sh
echo 'tmux: server exited unexpectedly' >&2
exit 1
EOF
chmod +x "$stubbin/tmux" || exit 1
rc=0
out=$(run_stub dispatch tmux "$promptfile" 2>"$tmp/err5") || rc=$?
[ "$rc" -eq 1 ] || fail "failed dispatch: expected exit 1 (the pinned failure code), got $rc"
printf '%s\n' "$out" | grep -q "status	failed" || fail "failed dispatch: no failure report on stdout"
printf '%s\n' "$out" | grep -q "reason	" || fail "failed dispatch: no reason line"
printf '%s\n' "$out" | grep -q 'server exited unexpectedly' || fail "failed dispatch: tmux stderr absent from the reason"
[ -s "$tmp/err5" ] || fail "failed dispatch: no stderr diagnostic"
ok "failed dispatch produces a visible failure report (with tmux stderr) and exit 1"

# 5b. a silent tmux failure labels the empty output honestly.
cat >"$stubbin/tmux" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$stubbin/tmux" || exit 1
rc=0
out=$(run_stub dispatch tmux "$promptfile" 2>/dev/null) || rc=$?
[ "$rc" -eq 1 ] || fail "silent tmux failure: expected exit 1, got $rc"
printf '%s\n' "$out" | grep -q 'no output' || fail "silent tmux failure: empty stderr not labeled '(no output)'"
ok "a silent tmux failure reports '(no output)', not a mislabel"

# 6. dispatch print: exact launch command, spawn-deferred facts, full report.
out=$(run dispatch print "$promptfile") || fail "dispatch print exited nonzero"
printf '%s\n' "$out" | grep -q "status	prepared" || fail "dispatch print: status line missing"
printf '%s\n' "$out" | grep -q "backend	print" || fail "dispatch print: backend line missing"
# The wrapper prints a path bare unless a character in it needs quoting.
wrapper="$(cd "$here/../scripts" && pwd)/fleet-dispatch-env.sh"
case $wrapper in *[!A-Za-z0-9_./:@%,+-]*) wrapper="'$wrapper'" ;; esac
printf '%s\n' "$out" | grep -qF "launch	$wrapper claude -- \"\$(cat -- '$promptfile')\"" || fail "dispatch print: exact launch form (wrapped claude -- + quoted cat of the abs path) not emitted"
printf '%s\n' "$out" | grep -qi 'no process' || fail "dispatch print: no-process-until-run fact missing"
printf '%s\n' "$out" | grep -qi 'spawn deferred' || fail "dispatch print: spawn-deferred observe fact missing"
printf '%s\n' "$out" | grep -q "attach	" || fail "dispatch print: attach line missing"
ok "dispatch print emits the exact -- pinned launch command and the spawn-deferred facts"

# 7. harness-native / inline / session-grade rungs visibly refused.
for b in subagent in-session stream-json-persistent headless-oneshot; do
  rc=0
  run dispatch "$b" "$promptfile" >/dev/null 2>"$tmp/err7" || rc=$?
  [ "$rc" -eq 2 ] || fail "dispatch $b: expected visible refusal (exit 2), got $rc"
  [ -s "$tmp/err7" ] || fail "dispatch $b: refusal carried no diagnostic"
done
ok "non-shell-drivable rungs are refused visibly, never silently"

# 8. unknown backend and missing/empty/unsafe prompt files refused.
check_refused_dispatch() {
  rc=0
  run dispatch "$1" "$2" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 2 ] || fail "$3: expected exit 2, got $rc"
}
check_refused_dispatch nosuch "$promptfile" "unknown backend"
check_refused_dispatch tmux "$tmp/absent.txt" "missing prompt file"
: >"$tmp/empty.txt"
check_refused_dispatch tmux "$tmp/empty.txt" "empty prompt file"
printf 'x\n' >"$tmp/it's.txt"
check_refused_dispatch tmux "$tmp/it's.txt" "prompt path containing a single quote"
ctl_path="$tmp/$(printf 'bad\033name.txt')"
printf 'x\n' >"$ctl_path"
check_refused_dispatch tmux "$ctl_path" "prompt path containing a control byte"
printf 'x\n' >"$tmp/unreadable.txt"
chmod 000 "$tmp/unreadable.txt"
if [ ! -r "$tmp/unreadable.txt" ]; then # skip under root, where -r passes
  check_refused_dispatch tmux "$tmp/unreadable.txt" "unreadable prompt file"
fi
chmod 600 "$tmp/unreadable.txt"
ok "unknown backend and missing/empty/unsafe prompt files refused"

# 9. usage errors fail closed.
for args in '' 'nosuchsub' 'dispatch' 'dispatch tmux' 'report' 'report tmux'; do
  rc=0
  # shellcheck disable=SC2086 # word-splitting the arg string is the point
  run $args >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 2 ] || fail "usage '$args': expected exit 2, got $rc"
done
ok "usage errors (no/unknown subcommand, wrong arity) exit 2"

# 10. a control-byte-laden backend name cannot drive the terminal: the
#     diagnostic is sanitized.
rc=0
run dispatch "$(printf 'bad\033[31mname')" "$promptfile" >/dev/null 2>"$tmp/err10" || rc=$?
[ "$rc" -eq 2 ] || fail "control-byte backend name: expected exit 2, got $rc"
if grep -q "$(printf '\033')" "$tmp/err10"; then
  fail "control-byte backend name: raw ESC byte reached the diagnostic (echo discipline)"
fi
ok "hostile backend-name diagnostics are sanitized (no raw control bytes)"

# 11. a headless unit session never opens a tmux window: its launch record
#     says headless, `dispatch tmux` is refused with a message naming the
#     headless backend, and no tmux is spawned.
cat >"$stubbin/tmux" <<EOF || exit 1
#!/bin/sh
printf '%s\n' "\$@" >>"$tmp/tmux-argv"
echo '@7'
EOF
chmod +x "$stubbin/tmux" || exit 1
: >"$tmp/tmux-argv"
printf 'policy=\nunit_branch=planwright/flight/x-0123abcd\nlaunch_backend=stream-json\n' >"$tmp/headless.record"
printf 'policy=\nlaunch_backend=stream-json\n' >"$tmp/hub.record"
printf 'policy=\n' >"$tmp/interactive.record"
rc=0
out=$(PLANWRIGHT_WORKER_SESSION_RECORD="$tmp/headless.record" run_stub dispatch tmux "$promptfile" 2>"$tmp/err11") || rc=$?
[ "$rc" -eq 2 ] || fail "headless record: dispatch tmux expected exit 2, got $rc"
[ -z "$out" ] || fail "headless record: dispatch tmux emitted a report"
grep -q 'stream-json-persistent' "$tmp/err11" || fail "headless record: refusal does not name the headless backend"
[ ! -s "$tmp/tmux-argv" ] || fail "headless record: tmux was spawned anyway"
# A headless hub (no unit branch in its record) still launches its workers'
# tmux windows: only a unit session is bound to its own backend.
: >"$tmp/tmux-argv"
out=$(PLANWRIGHT_WORKER_SESSION_RECORD="$tmp/hub.record" run_stub dispatch tmux "$promptfile") \
  || fail "a headless hub must still dispatch to tmux"
grep -q 'new-window' "$tmp/tmux-argv" || fail "headless hub: tmux was not spawned"
out=$(PLANWRIGHT_WORKER_SESSION_RECORD="$tmp/interactive.record" run_stub dispatch tmux "$promptfile") \
  || fail "an interactive record must still dispatch to tmux"
printf '%s\n' "$out" | grep -q "status	dispatched" || fail "interactive record: dispatch tmux did not dispatch"
ok "dispatch tmux is refused from a headless launch and still works from an interactive one"

# 12. `launch-backend` names the backend an isolated step inherits.
out=$(PLANWRIGHT_WORKER_SESSION_RECORD="$tmp/headless.record" run launch-backend) || fail "launch-backend exited nonzero (headless)"
[ "$out" = stream-json-persistent ] || fail "launch-backend: a headless record must print stream-json-persistent, got '$out'"
out=$(PLANWRIGHT_WORKER_SESSION_RECORD="$tmp/interactive.record" run launch-backend) || fail "launch-backend exited nonzero (interactive)"
[ "$out" = interactive ] || fail "launch-backend: an interactive record must print interactive, got '$out'"
out=$(run launch-backend) || fail "launch-backend exited nonzero (no record)"
[ "$out" = interactive ] || fail "launch-backend: no record must print interactive, got '$out'"
ok "launch-backend prints the unit's own backend"

# 13. the one-shot headless launch is headless too; an unknown value, a
#     duplicated line, a symlinked record and a stray argument read as
#     interactive or usage errors; `print` and `--profile` follow the rule.
printf 'policy=\nunit_branch=planwright/flight/x-0123abcd\nlaunch_backend=headless-oneshot\n' >"$tmp/oneshot.record"
printf 'policy=\nunit_branch=planwright/flight/x-0123abcd\nlaunch_backend=bogus\n' >"$tmp/bogus.record"
printf 'policy=\nunit_branch=planwright/flight/x-0123abcd\nlaunch_backend=stream-json\nlaunch_backend=stream-json\n' >"$tmp/dup.record"
printf 'policy=\nunit_branch=planwright/flight/x-0123abcd\n' >"$tmp/nobackend.record"
ln -sf "$tmp/headless.record" "$tmp/link.record"
out=$(PLANWRIGHT_WORKER_SESSION_RECORD="$tmp/oneshot.record" run launch-backend) || fail "launch-backend exited nonzero (one-shot)"
[ "$out" = headless-oneshot ] || fail "launch-backend: a one-shot record must print headless-oneshot, got '$out'"
: >"$tmp/tmux-argv"
rc=0
PLANWRIGHT_WORKER_SESSION_RECORD="$tmp/oneshot.record" run_stub dispatch tmux "$promptfile" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "one-shot record: dispatch tmux expected exit 2, got $rc"
[ ! -s "$tmp/tmux-argv" ] || fail "one-shot record: tmux was spawned anyway"
rc=0
PLANWRIGHT_WORKER_SESSION_RECORD="$tmp/headless.record" run_stub dispatch tmux "$promptfile" --profile worker >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "headless record: dispatch tmux --profile expected exit 2, got $rc"
for r in bogus dup nobackend link; do
  out=$(PLANWRIGHT_WORKER_SESSION_RECORD="$tmp/$r.record" run launch-backend) || fail "launch-backend exited nonzero ($r)"
  [ "$out" = interactive ] || fail "launch-backend: a $r record must print interactive, got '$out'"
done
out=$(PLANWRIGHT_WORKER_SESSION_RECORD="$tmp/nobackend.record" run_stub dispatch tmux "$promptfile") \
  || fail "a unit record with no launch_backend must still dispatch to tmux"
printf '%s\n' "$out" | grep -q "status	dispatched" || fail "no-backend unit: dispatch tmux did not dispatch"
rc=0
out=$(PLANWRIGHT_WORKER_SESSION_RECORD="$tmp/headless.record" run dispatch print "$promptfile" 2>/dev/null) || rc=$?
[ "$rc" -eq 0 ] || fail "headless record: dispatch print expected exit 0, got $rc"
rc=0
run launch-backend extra >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "launch-backend with an argument: expected exit 2, got $rc"
ok "one-shot, unknown, duplicated, symlinked and unit-without-backend records, print, --profile and usage"

# REQ-B1.8 (core-rewrite D-20): neither rung launches a session in bare or
# safe mode. A caller asking for either is refused before anything is
# registered or spawned; the window's own environment (the tmux server's) is
# pinned clear of both, on the plain path and the profile path alike.
hl_bin="$tmp/hl-bin"
mkdir -p "$hl_bin" || exit 1
cat >"$hl_bin/tmux" <<EOF || exit 1
#!/bin/sh
printf '%s\n' "\$@" >>"$tmp/hl-tmux-argv"
echo '@9'
EOF
chmod +x "$hl_bin/tmux" || exit 1
for hl_case in tmux:CLAUDE_CODE_SIMPLE=1 tmux:CLAUDE_CODE_SAFE_MODE=yes print:CLAUDE_CODE_SIMPLE=true print:CLAUDE_CODE_SAFE_MODE=1; do
  hl_backend=${hl_case%%:*}
  hl_env=${hl_case#*:}
  hl_home="$tmp/hl-home-$hl_backend-${hl_env%%=*}"
  mkdir -p "$hl_home"
  : >"$tmp/hl-tmux-argv"
  rc=0
  out=$(PATH="$hl_bin:$PATH" sandbox_env env PLANWRIGHT_FLEET_STATE_DIR="$hl_home" "$hl_env" \
    /bin/sh "$script" dispatch "$hl_backend" "$promptfile" 2>"$tmp/hl-err") || rc=$?
  [ "$rc" -eq 2 ] || fail "dispatch $hl_backend under $hl_env: expected exit 2, got $rc ($out)"
  grep -q 'bare mode\|safe mode' "$tmp/hl-err" || fail "dispatch $hl_backend under $hl_env: the refusal does not say why ($(cat "$tmp/hl-err"))"
  printf '%s\n' "$out" | grep -q '^launch' && fail "dispatch $hl_backend under $hl_env: a launch line was printed"
  [ ! -s "$tmp/hl-tmux-argv" ] || fail "dispatch $hl_backend under $hl_env: tmux was called"
  [ -z "$(ls -A "$hl_home")" ] || fail "dispatch $hl_backend under $hl_env: something was registered ($(ls -A "$hl_home"))"
done
for hl_path in plain profile; do
  : >"$tmp/hl-tmux-argv"
  if [ "$hl_path" = plain ]; then
    set -- dispatch tmux "$promptfile"
  else
    set -- dispatch tmux "$promptfile" --profile worker --name hl-worker --scope hl
  fi
  out=$(PATH="$hl_bin:$PATH" sandbox_env env -u CLAUDE_CODE_SIMPLE -u CLAUDE_CODE_SAFE_MODE \
    /bin/sh "$script" "$@" 2>"$tmp/hl-err") || fail "dispatch tmux ($hl_path) exited nonzero: $(cat "$tmp/hl-err")"
  for v in CLAUDE_CODE_SIMPLE CLAUDE_CODE_SAFE_MODE; do
    grep -A1 -x -- '-u' "$tmp/hl-tmux-argv" | grep -qx "$v" \
      || fail "dispatch tmux ($hl_path): the window does not drop a $v the tmux server may carry"
  done
done
ok "dispatch refuses bare and safe mode on both rungs and pins the window clear of both"

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all offload-dispatch tests passed"
