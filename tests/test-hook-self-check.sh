#!/bin/bash
# REQ-B1.8 (core-rewrite D-20), the self-check half: a session the supervisor
# starts checks, at its first tool call, that the planwright PreToolUse hook
# ran, and is stopped with a message naming the hook when it did not.
#
# The hook (scripts/hook-heartbeat.sh, registered for every tool) touches the
# file the supervisor names in PLANWRIGHT_HOOK_HEARTBEAT. The supervisor reads
# a tool call as having happened at a can_use_tool request or at a tool result
# that is not an error (an error result can come from input validation, which
# runs before any hook). Where the session's init event shows a planwright
# plugin too old to ship the hook, the check stands down rather than stopping
# a healthy worker.
#
# Also here, since they share the fixture: the init event's own check (a
# session that loaded no planwright plugin or skills is retired, and only a
# line opening with the init event's keys is read as one), and the recover
# and relaunch refusals (a run retired for either cause, bare or safe mode
# asked for, a missing launch wrapper).
#
# The CLI shim stands in for the hook: it touches the heartbeat unless
# SHIM_NO_HOOK=1, the fixture for a session whose hooks are off.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-hook-self-check.sh
unset CDPATH
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-streamjson-fixture.sh
. "$here/lib/fleet-streamjson-fixture.sh" || exit 1
HB="$here/../scripts/hook-heartbeat.sh"
HOOKS="$here/../hooks/hooks.json"

line_tool_use='{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"ls"}}]},"session_id":"'$sid'"}'
line_tool_ok='{"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_1","type":"tool_result","content":"a\nb"}]},"parent_tool_use_id":null,"session_id":"'$sid'"}'
line_tool_err='{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"<tool_use_error>InputValidationError</tool_use_error>","is_error":true,"tool_use_id":"toolu_1"}]},"parent_tool_use_id":null,"session_id":"'$sid'"}'
printf 'do the thing\n' >"$tmp/prompt"

# init_with_plugin <path> [<source> [<skills-json>]]: an init event whose
# plugin list names a plugin called planwright at <path>, from <source>
# (default planwright@planwright), with <skills-json> as its skills list when
# given (no skills key otherwise).
init_with_plugin() {
  iw_skills=''
  [ -z "${3:-}" ] || iw_skills=',"skills":'$3
  printf '%s' '{"type":"system","subtype":"init","cwd":"/x","session_id":"'$sid'","tools":[]'"$iw_skills"',"slash_commands":["planwright:drain"],"plugins":[{"name":"other","path":"/opt/other","source":"other@m","version":"1.0.0"},{"name":"planwright","path":"'"$1"'","source":"'"${2:-planwright@planwright}"'","version":"9.9.9"}]}'
}

# real_install <dir> [heartbeat]: a planwright install's shape at <dir>, with
# the heartbeat hook script when the second argument is given.
real_install() {
  mkdir -p "$1/.claude-plugin" "$1/hooks" "$1/scripts"
  printf '{\n  "name": "planwright",\n  "version": "0.1.0"\n}\n' >"$1/.claude-plugin/plugin.json"
  printf '{"hooks":{}}\n' >"$1/hooks/hooks.json"
  : >"$1/scripts/fleet-dispatch-env.sh"
  [ -z "${2:-}" ] || : >"$1/scripts/hook-heartbeat.sh"
}

# run_case <name> <events-file> [SHIM_VAR=val...]: a foreground launch; sets
# DIR, RC, and ELAPSED (seconds).
run_case() {
  rc_name=$1
  rc_ev=$2
  shift 2
  mkdir -p "$tmp/r-$rc_name"
  rc_t0=$(date +%s)
  RC=0
  senv "$tmp/h-$rc_name" "$tmp/r-$rc_name" SHIM_EVENTS="$rc_ev" "$@" -- \
    launch "sjhc$rc_name" execution-backends:4 --prompt-file "$tmp/prompt" --foreground \
    >"$tmp/out-$rc_name" 2>&1 || RC=$?
  ELAPSED=$(($(date +%s) - rc_t0))
  DIR="$tmp/h-$rc_name/streamjson/sjhc$rc_name"
}

result_of() { head -n 1 "$1/result" 2>/dev/null; }

expect_stopped() {
  es_label=$1
  case $(result_of "$DIR") in
    *"${tab}true${tab}cause=hook-missing") ;;
    *) fail "$es_label: the result does not record the missing hook: $(result_of "$DIR")" ;;
  esac
  [ "$ELAPSED" -lt 100 ] || fail "$es_label: the worker was not stopped (the launch took ${ELAPSED}s)"
  es_q=$(aenv "$tmp/h-$2" queue) || fail "$es_label: attention queue read failed"
  case $es_q in
    *PreToolUse*hook-heartbeat.sh*) ;;
    *) fail "$es_label: no operator item naming the missing hook: $es_q" ;;
  esac
  grep -q 'PreToolUse' "$tmp/out-$2" || fail "$es_label: the supervisor said nothing about the missing hook"
}

# expect_retired <label> <name>: stopped at its init event for a planwright
# plugin or skills it did not load, with an item naming the launch settings.
expect_retired() {
  case $(result_of "$DIR") in
    *"${tab}true${tab}cause=plugin-missing") ;;
    *) fail "$1: the result does not record the missing plugin: $(result_of "$DIR") ($(cat "$tmp/out-$2"))" ;;
  esac
  [ "$ELAPSED" -lt 100 ] || fail "$1: the worker was not stopped (the launch took ${ELAPSED}s)"
  er_q=$(aenv "$tmp/h-$2" queue) || fail "$1: attention queue read failed"
  case $er_q in
    *planwright@planwright*"--settings "/*worker-settings.json*", in /"*) ;;
    *) fail "$1: no operator item naming the plugin and the launch settings: $er_q" ;;
  esac
}

expect_running_on() {
  case $(result_of "$DIR") in
    result"$tab"success"$tab"*"$tab"false) ;;
    *) fail "$1: a healthy run was not left to finish: $(result_of "$DIR") ($(cat "$tmp/out-$2"))" ;;
  esac
  [ "$RC" -eq 0 ] || fail "$1: the launch exited $RC ($(cat "$tmp/out-$2"))"
}

# --- h1: hooks off, the first tool call ran: stopped -------------------------
ev="$tmp/ev-h1"
printf '%s\n' "$line_init" "$line_tool_use" "$line_tool_ok" "$line_result" >"$ev"
run_case h1 "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120
expect_stopped "h1 (hooks off, tool result)" h1

# --- h2: hooks on: the run is left alone, and the heartbeat is in its dir ----
run_case h2 "$ev"
expect_running_on "h2 (hooks on)" h2
[ -f "$DIR/hook-heartbeat" ] || fail "h2: the worker was not handed a heartbeat path in its own directory"
[ ! -e "$DIR/hook-missing" ] || fail "h2: a healthy run was marked hook-missing"

# --- h3: hooks off, a permission request is the first tool call: stopped, and
# no decision item is raised for a session that has been stopped -------------
ev="$tmp/ev-h3"
printf '%s\n' "$line_init" "$line_perm" >"$ev"
run_case h3 "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120
expect_stopped "h3 (hooks off, permission request)" h3
if [ -f "$DIR/journal" ] && grep -q "$req_perm" "$DIR/journal"; then
  fail "h3: a receipt was journaled for a session stopped for its missing hook"
fi

# --- h4: an error result alone proves nothing: not stopped -------------------
ev="$tmp/ev-h4"
printf '%s\n' "$line_init" "$line_tool_use" "$line_tool_err" "$line_result" >"$ev"
run_case h4 "$ev" SHIM_NO_HOOK=1
expect_running_on "h4 (error result only)" h4

# --- h5: the loaded planwright predates the hook: the check stands down ------
old="$tmp/old-plugin"
real_install "$old"
ev="$tmp/ev-h5"
{
  init_with_plugin "$old"
  printf '\n%s\n%s\n%s\n' "$line_tool_use" "$line_tool_ok" "$line_result"
} >"$ev"
run_case h5 "$ev" SHIM_NO_HOOK=1
expect_running_on "h5 (older plugin)" h5
grep -q 'older than the PreToolUse hook self-check' "$tmp/out-h5" \
  || fail "h5: the supervisor did not say the check stood down ($(cat "$tmp/out-h5"))"
# The plugin entry is read whatever its key order, past brackets in a string.
ev="$tmp/ev-h5b"
{
  printf '%s' '{"type":"system","subtype":"init","cwd":"/x","session_id":"'$sid'","tools":[],"plugins":[{"note":"a ] and a } and a \" inside","name":"other","path":"/opt/other","source":"other@m"},{"source":"planwright@planwright","note":"[x]","path":"'"$old"'","name":"planwright"}]}'
  printf '\n%s\n%s\n%s\n' "$line_tool_use" "$line_tool_ok" "$line_result"
} >"$ev"
run_case h5b "$ev" SHIM_NO_HOOK=1
expect_running_on "h5b (older plugin, source first, brackets in strings)" h5b

# --- h6: the loaded planwright ships the hook and it did not run: stopped ----
new="$tmp/new-plugin"
real_install "$new" heartbeat
ev="$tmp/ev-h6"
{
  init_with_plugin "$new"
  printf '\n%s\n%s\n%s\n' "$line_tool_use" "$line_tool_ok" "$line_result"
} >"$ev"
run_case h6 "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120
expect_stopped "h6 (current plugin, hooks off)" h6

# --- h7: the plugin list does not name planwright: retired at init, before any
# tool call -------------------------------------------------------------------
ev="$tmp/ev-h7"
{
  printf '%s' '{"type":"system","subtype":"init","cwd":"/x","session_id":"'$sid'","tools":[],"plugins":[]}'
  printf '\n'
} >"$ev"
run_case h7 "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120
expect_retired "h7 (planwright not loaded)" h7

# --- h10: an error result leaves the check armed for the next result ---------
ev="$tmp/ev-h10"
printf '%s\n' "$line_init" "$line_tool_use" "$line_tool_err" "$line_tool_ok" "$line_result" >"$ev"
run_case h10 "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120
expect_stopped "h10 (error result, then a result that ran)" h10

# --- h11: one worker run after another: neither run's files decide the next --
ev="$tmp/ev-h11"
printf '%s\n' "$line_init" "$line_tool_use" "$line_tool_ok" "$line_result" >"$ev"
run_case h11 "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120
expect_stopped "h11 (first run, hooks off)" h11
run_case h11 "$ev"
expect_running_on "h11 (second run, hooks on, after a stopped run)" h11
[ ! -e "$DIR/hook-missing" ] || fail "h11: the stopped run's marker outlived it"
run_case h11 "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120
case $(result_of "$DIR") in
  *"${tab}true${tab}cause=hook-missing") ;;
  *) fail "h11: the earlier run's heartbeat let a hookless run go on: $(result_of "$DIR")" ;;
esac

# --- h12: a worker that ignores TERM is still stopped, KILL after a bound ----
ev="$tmp/ev-h12"
printf '%s\n' "$line_init" "$line_tool_use" "$line_tool_ok" >"$ev"
run_case h12 "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120 SHIM_IGNORE_TERM=1
expect_stopped "h12 (worker ignores TERM)" h12
[ "$ELAPSED" -lt 30 ] || fail "h12: the stop was not escalated (the launch took ${ELAPSED}s)"

# --- h13: the stream after the stop is ignored: a late rate-limit result holds
# nothing and engages no throttle ---------------------------------------------
line_rl_result='{"type":"result","subtype":"success","is_error":true,"api_error_status":429,"terminal_reason":"api_error","result":"You have hit your weekly limit, resets in 2 hours","session_id":"'$sid'"}'
ev="$tmp/ev-h13"
printf '%s\n' "$line_init" "$line_tool_use" "$line_tool_ok" "$line_rl_result" >"$ev"
run_case h13 "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120
expect_stopped "h13 (late result after the stop)" h13
[ ! -e "$tmp/h-h13/quota" ] || fail "h13: a result the stopped worker wrote after the stop held the vendor"

# --- h14: the verdict is the supervisor's own, not a file in the worker's dir:
# a stray hook-missing file does not mark a healthy run ------------------------
ev="$tmp/ev-h14"
printf '%s\n' "$line_init" "$line_tool_use" "$line_tool_ok" "$line_result" >"$ev"
run_case h14 "$ev" SHIM_TOUCH_MARKER=1
expect_running_on "h14 (stray marker, hooks on)" h14

# --- h15: a plugin named planwright that is no planwright install does not
# stand the check down ---------------------------------------------------------
stub="$tmp/stub-plugin"
mkdir -p "$stub/scripts"
ev="$tmp/ev-h15"
{
  init_with_plugin "$stub"
  printf '\n%s\n%s\n%s\n' "$line_tool_use" "$line_tool_ok" "$line_result"
} >"$ev"
run_case h15 "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120
expect_stopped "h15 (stub plugin named planwright)" h15
# Each mark of a real install is needed: one short of any of them is a stub.
for part in name hooks wrapper; do
  stub="$tmp/stub-$part"
  real_install "$stub"
  case $part in
    name) printf '{\n  "name": "other"\n}\n' >"$stub/.claude-plugin/plugin.json" ;;
    hooks) rm -f "$stub/hooks/hooks.json" ;;
    wrapper) rm -f "$stub/scripts/fleet-dispatch-env.sh" ;;
  esac
  ev="$tmp/ev-h15$part"
  {
    init_with_plugin "$stub"
    printf '\n%s\n%s\n%s\n' "$line_tool_use" "$line_tool_ok" "$line_result"
  } >"$ev"
  run_case "h15$part" "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120
  expect_stopped "h15 (an install without its $part)" "h15$part"
done

# --- h16: a plugin named planwright from another source is not planwright: the
# worker is retired at init ----------------------------------------------------
ev="$tmp/ev-h16"
{
  init_with_plugin "$old" other@elsewhere
  printf '\n'
} >"$ev"
run_case h16 "$ev" SHIM_HOLD=120
expect_retired "h16 (planwright from another source)" h16

# --- h17: planwright loaded but none of its skills: retired at init ----------
ev="$tmp/ev-h17"
{
  init_with_plugin "$new" planwright@planwright '["other:thing","update-config"]'
  printf '\n'
} >"$ev"
run_case h17 "$ev" SHIM_HOLD=120
expect_retired "h17 (no planwright skills)" h17

# --- h18: planwright and its skills loaded, hooks on: left alone --------------
ev="$tmp/ev-h18"
{
  init_with_plugin "$new" planwright@planwright '["other:thing","planwright:execute-task"]'
  printf '\n%s\n%s\n%s\n' "$line_tool_use" "$line_tool_ok" "$line_result"
} >"$ev"
run_case h18 "$ev"
expect_running_on "h18 (planwright and its skills loaded)" h18

# --- h19: a run stopped for its missing hook or plugin is not recovered: a
# resume would start the same setup ---------------------------------------------
for hc in h1 h7; do
  : >"$tmp/r-$hc/argv"
  rc=0
  # SHIM_READ_FIRST=0: a recover that wrongly went ahead ends at once.
  out=$(senv "$tmp/h-$hc" "$tmp/r-$hc" SHIM_READ_FIRST=0 -- recover "sjhc$hc" --foreground 2>&1) || rc=$?
  [ "$rc" -eq 7 ] || fail "h19: recover after the $hc stop: expected exit 7, got $rc ($out)"
  case $out in *fresh*) ;; *) fail "h19: the $hc recover refusal does not say to launch fresh ($out)" ;; esac
  [ ! -s "$tmp/r-$hc/argv" ] || fail "h19: recover after the $hc stop started the CLI"
done

# --- h20: only the CLI's own init event is read as one. An assistant line whose
# tool input spells an init event neither retires a healthy session nor stands
# the check down for a hookless one, and the session it names is not recorded as
# the worker's; a result whose denied tool input spells one is still the result -
forged_sid='99999999-8888-7777-6666-555555555555'
spoof_line() {
  printf '%s' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"toolu_0","name":"mcp__x__y","input":{"type":"system","subtype":"init","session_id":"'$forged_sid'","plugins":'"$1"'}}]},"session_id":"'$sid'"}'
}
ev="$tmp/ev-h20a"
{
  printf '%s\n' "$line_init"
  spoof_line '[]'
  printf '\n'
  # An init event whose keys come in another order is not read, and said once.
  for _ in 1 2; do
    printf '%s\n' '{"type":"system","cwd":"/x","subtype":"init","session_id":"'$forged_sid'","tools":[]}'
  done
  printf '%s\n%s\n' "$line_tool_use" "$line_tool_ok"
  printf '%s\n' '{"type":"result","subtype":"success","result":"done","permission_denials":[{"tool_name":"mcp__x__y","tool_input":{"type":"system","subtype":"init"}}],"session_id":"'$sid'"}'
} >"$ev"
run_case h20a "$ev"
expect_running_on "h20a (a tool input spelling an empty plugin list, hooks on)" h20a
[ "$(cat "$DIR/session" 2>/dev/null)" = "$sid" ] \
  || fail "h20a: a session id spelled in a tool's input was recorded as the worker's ($(cat "$DIR/session" 2>/dev/null))"
[ "$(grep -c 'init event in an unexpected shape' "$tmp/out-h20a")" = 1 ] \
  || fail "h20a: an init event in another key order was not said exactly once ($(cat "$tmp/out-h20a"))"
ev="$tmp/ev-h20b"
{
  printf '%s\n' "$line_init"
  spoof_line '[{"name":"planwright","path":"'"$old"'","source":"planwright@planwright"}]'
  printf '\n%s\n%s\n%s\n' "$line_tool_use" "$line_tool_ok" "$line_result"
} >"$ev"
run_case h20b "$ev" SHIM_NO_HOOK=1 SHIM_HOLD=120
expect_stopped "h20b (a tool input spelling an older plugin, hooks off)" h20b

# --- h21: a skills list with none of planwright's retires the session even
# when the init event carries no plugin list -----------------------------------
ev="$tmp/ev-h21"
printf '%s\n' '{"type":"system","subtype":"init","cwd":"/x","session_id":"'$sid'","tools":[],"skills":["other:thing","update-config"]}' >"$ev"
run_case h21 "$ev" SHIM_HOLD=120
expect_retired "h21 (no planwright skill, no plugin list)" h21

# --- h23: the init check does not depend on the session being recorded: with
# no temporary file to write it through, a session without planwright is still
# retired ----------------------------------------------------------------------
mkdir -p "$tmp/stub"
real_mktemp=$(command -v mktemp) || fail "h23: no mktemp on PATH"
cat >"$tmp/stub/mktemp" <<EOF
#!/bin/sh
for a in "\$@"; do
  case \$a in */.session.*) exit 1 ;; esac
done
exec "$real_mktemp" "\$@"
EOF
chmod +x "$tmp/stub/mktemp"
run_case h23 "$tmp/ev-h7" PATH="$tmp/stub:$PATH" SHIM_HOLD=5
expect_retired "h23 (planwright not loaded, no session temp file)" h23

# --- h22: a recover or a relaunch asked for in bare or safe mode is refused
# before it touches the worker: the last run's record stays, nothing starts ----
h22_dir="$tmp/h-h2/streamjson/sjhch2"
h22_before=$(cat "$h22_dir/result") || fail "h22: the h2 run left no result to keep"
for h22_env in CLAUDE_CODE_SIMPLE=1 CLAUDE_CODE_SAFE_MODE=yes; do
  for h22_verb in recover relaunch; do
    : >"$tmp/r-h2/argv"
    rc=0
    if [ "$h22_verb" = recover ]; then
      out=$(senv "$tmp/h-h2" "$tmp/r-h2" "$h22_env" SHIM_READ_FIRST=0 -- recover sjhch2 --foreground 2>&1) || rc=$?
    else
      out=$(senv "$tmp/h-h2" "$tmp/r-h2" "$h22_env" SHIM_READ_FIRST=0 -- relaunch sjhch2 2>&1) || rc=$?
    fi
    [ "$rc" -eq 2 ] || fail "h22: $h22_verb under $h22_env: expected exit 2, got $rc ($out)"
    case $out in
      *'bare mode'* | *'safe mode'*) ;;
      *) fail "h22: the $h22_verb refusal under $h22_env does not say why ($out)" ;;
    esac
    [ "$(cat "$h22_dir/result" 2>/dev/null)" = "$h22_before" ] \
      || fail "h22: the refused $h22_verb under $h22_env removed or changed the last run's record"
    [ ! -s "$tmp/r-h2/argv" ] || fail "h22: the refused $h22_verb under $h22_env started the CLI"
  done
done
# The extra args a recover would launch with are asked about as early.
for h22_flag in --bare --safe-mode; do
  : >"$tmp/r-h2/argv"
  rc=0
  out=$(senv "$tmp/h-h2" "$tmp/r-h2" SHIM_READ_FIRST=0 -- recover sjhch2 --foreground -- "$h22_flag" 2>&1) || rc=$?
  [ "$rc" -eq 2 ] || fail "h22: recover with $h22_flag in its extra args: expected exit 2, got $rc ($out)"
  [ "$(cat "$h22_dir/result" 2>/dev/null)" = "$h22_before" ] \
    || fail "h22: the refused recover with $h22_flag removed or changed the last run's record"
  [ ! -s "$tmp/r-h2/argv" ] || fail "h22: the refused recover with $h22_flag started the CLI"
done
# An install whose launch wrapper is gone is said as that (exit 8), as early.
farm="$tmp/farm"
mkdir -p "$farm"
ln -s "$here/.."/* "$farm/"
rm "$farm/scripts"
mkdir "$farm/scripts"
ln -s "$here/../scripts"/* "$farm/scripts/"
rm "$farm/scripts/fleet-dispatch-env.sh"
for h22_verb in recover relaunch; do
  rc=0
  out=$(SJ="$farm/scripts/fleet-streamjson.sh" senv "$tmp/h-h2" "$tmp/r-h2" SHIM_READ_FIRST=0 -- "$h22_verb" sjhch2 2>&1) || rc=$?
  [ "$rc" -eq 8 ] || fail "h22: $h22_verb with the launch wrapper missing: expected exit 8, got $rc ($out)"
  case $out in
    *'dispatch-env wrapper'*missing*) ;;
    *) fail "h22: the $h22_verb refusal does not name the missing wrapper ($out)" ;;
  esac
  [ "$(cat "$h22_dir/result" 2>/dev/null)" = "$h22_before" ] \
    || fail "h22: the refused $h22_verb with the wrapper missing removed or changed the last run's record"
done

# --- h8: the hook itself ------------------------------------------------------
[ -x "$HB" ] || fail "h8: scripts/hook-heartbeat.sh missing or not executable"
payload='{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}'
o=$(printf '%s' "$payload" | env -u PLANWRIGHT_HOOK_HEARTBEAT "$HB" 2>&1) || fail "h8: the hook failed with no heartbeat asked for"
[ -z "$o" ] || fail "h8: the hook printed something: $o"
mkdir -p "$tmp/hb/ok" "$tmp/hb/link" "$tmp/hb/rel"
o=$(printf '%s' "$payload" | PLANWRIGHT_HOOK_HEARTBEAT="$tmp/hb/ok/hook-heartbeat" "$HB" 2>&1) || fail "h8: the hook failed"
[ -z "$o" ] || fail "h8: the hook printed something: $o"
[ -f "$tmp/hb/ok/hook-heartbeat" ] || fail "h8: the hook did not write the heartbeat"
o=$(PLANWRIGHT_HOOK_HEARTBEAT="$tmp/hb/ok/hook-heartbeat" "$HB" 2>&1 </dev/null) || fail "h8: a second call failed"
[ -z "$o" ] || fail "h8: a second call printed something: $o"
ln -s "$tmp/hb/elsewhere" "$tmp/hb/link/hook-heartbeat"
PLANWRIGHT_HOOK_HEARTBEAT="$tmp/hb/link/hook-heartbeat" "$HB" </dev/null || fail "h8: the hook failed on a link"
[ ! -e "$tmp/hb/elsewhere" ] || fail "h8: the hook wrote through a symbolic link"
(cd "$tmp/hb/rel" && PLANWRIGHT_HOOK_HEARTBEAT=hook-heartbeat "$HB" </dev/null) || fail "h8: the hook failed on a relative path"
[ ! -e "$tmp/hb/rel/hook-heartbeat" ] || fail "h8: the hook wrote a relative path"
PLANWRIGHT_HOOK_HEARTBEAT="$tmp/hb/ok/other-name" "$HB" </dev/null || fail "h8: the hook failed on another file name"
[ ! -e "$tmp/hb/ok/other-name" ] || fail "h8: the hook wrote a file under a name that is not its own"
PLANWRIGHT_HOOK_HEARTBEAT="$tmp/no-such-dir/hook-heartbeat" "$HB" </dev/null || fail "h8: the hook failed where it cannot write"

# --- h9: registered for every tool -------------------------------------------
reg=$(jq -r '.hooks.PreToolUse[] | select(.matcher == "*") | .hooks[].command' "$HOOKS") \
  || fail "h9: hooks/hooks.json does not parse"
case $reg in
  *'/scripts/hook-heartbeat.sh'*) ;;
  *) fail "h9: hook-heartbeat.sh is not registered on PreToolUse for every tool" ;;
esac

assert_nothing_left_running
echo "ok: test-hook-self-check"
