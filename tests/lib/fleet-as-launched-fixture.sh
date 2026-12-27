# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # the fixture reads `here` and sets variables the sourcing suites read
# Shared fixture for the as-launched relaunch suites: a stand-in CLI that keeps
# a conversation file and writes the events the way Claude Code does, a case-
# local fleet home, Claude configuration folder and work repository, and the
# runner `sj`. The sourcing suite sets `here` first. Sourcing creates `tmp`
# and installs the traps that end everything a case left running.
#
# Runs under bash 3.2 and needs jq.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
SJ="$here/../scripts/fleet-streamjson.sh"
# Every wait is on a detached supervisor's record; a loaded macOS runner is slow
# to write one.
POLL_UNTIL_DEFAULT_DEADLINE=${POLL_UNTIL_DEFAULT_DEADLINE:-300}
# shellcheck source=tests/lib/fixture-procs.sh
. "$here/lib/fixture-procs.sh"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}
command -v jq >/dev/null 2>&1 || fail "jq is required"
tab=$(printf '\t')

tmp=$(fixture_scratch) || fail "no scratch directory to run in"
tmp=$(cd -P -- "$tmp" && pwd -P) || fail "cannot canonicalize the scratch directory"
home=$tmp/h
rec=$tmp/rec
claude=$tmp/claude
wt=$tmp/wt
w=sjal
wdir=$home/streamjson/$w
sid=11111111-2222-3333-4444-555555555555
conv=$claude/projects/work/$sid.jsonl
cleanup() {
  trap '' INT TERM
  trap - EXIT
  fixture_is_owner || return 0
  fixture_reap "$tmp/"
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$tmp/bin" "$rec" "$claude" "$tmp/home" "$tmp/scratch-base"
chmod 700 "$tmp/scratch-base"

# The stand-in. SHIM_HOW says how it takes a message, by its place in this
# process: `2:ack` writes the receipt and not the file, `2:file` the file and
# not the receipt; every other one is read in full. It stops reading after
# message SHIM_FREEZE_AT, and ends on SIGTERM, reading one more first when
# SHIM_LAST_READ is set, or writing half a record when SHIM_LAST_HALF is.
# SHIM_BUSY=1 leaves each turn open; SHIM_DEAF=1 never
# reads at all.
cat >"$tmp/bin/claude" <<'SHIM'
#!/bin/sh
d=$SHIM_DIR
printf '%s\n' "$*" >>"$d/argv"
printf 'tower=%s sid=%s\n' "${PLANWRIGHT_TOWER_ID-<unset>}" "$SHIM_SID" >>"$d/env"
printf 'token=%s\n' "${PLANWRIGHT_RESTART_TOKEN-<unset>}" >>"$d/env"
conv=$CLAUDE_CONFIG_DIR/projects/work/$SHIM_SID.jsonl
mkdir -p "${conv%/*}"
(sleep "${SHIM_WATCHDOG:-280}" && kill "$$" 2>/dev/null) &
in_file() { printf '%s\n' "$1" | jq -c '{type:"user",isSidechain:false,uuid,message}' >>"$conv"; }
receipt() { printf '%s\n' "$1" | jq -c --arg s "$SHIM_SID" '{type:"user",message,session_id:$s,uuid,isReplay:true}'; }
last() {
  if [ -n "${SHIM_LAST_READ:-}" ] && IFS= read -r line; then in_file "$line"; fi
  [ -z "${SHIM_LAST_HALF:-}" ] || printf '{"type":"user","uuid":"cut' >>"$conv"
  exit 0
}
trap last TERM
if [ -n "${SHIM_DEAF:-}" ]; then
  sleep 280 &
  wait "$!"
fi
i=0
while IFS= read -r line; do
  i=$((i + 1))
  printf '%s\n' "$line" >>"$d/stdin"
  [ "$i" -gt 1 ] || printf '{"type":"system","subtype":"init","cwd":"/x","session_id":"%s","tools":[],"model":"%s","claude_code_version":"%s"}\n' \
    "$SHIM_SID" "${SHIM_MODEL:-claude-test-1}" "${SHIM_VERSION:-2.1.358}"
  how=read
  for h in ${SHIM_HOW:-}; do [ "${h%%:*}" != "$i" ] || how=${h#*:}; done
  [ "$how" = ack ] || in_file "$line"
  [ "$how" = file ] || receipt "$line"
  [ -n "${SHIM_BUSY:-}" ] || printf '{"type":"result","subtype":"success","is_error":false,"result":"done","session_id":"%s"}\n' "$SHIM_SID"
  if [ "$i" = "${SHIM_FREEZE_AT:-0}" ]; then
    : >"$d/frozen"
    # One child to wait on: a session that hangs starts nothing new.
    sleep 280 &
    wait "$!"
  fi
done
SHIM
chmod +x "$tmp/bin/claude"

git -c init.defaultBranch=main init -q "$wt" || fail "cannot create the work repository"
printf 'kept\n' >"$wt/tracked"
git -C "$wt" add tracked
git -C "$wt" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m init || fail "cannot commit in the work repository"
printf 'first words\nof the launch\n' >"$tmp/prompt"
printf '{"permissions":{"allow":["Bash(true)"]}}\n' >"$claude/settings.json"

# sj [VAR=val...] -- <args...>: the script under the case's own homes.
sj() {
  sj_pre=()
  while [ "$1" != -- ]; do
    sj_pre+=("$1")
    shift
  done
  shift
  env -u CLAUDE_PLUGIN_DATA -u CLAUDE_PLUGIN_ROOT -u CLAUDE_DIR -u CLAUDECODE \
    -u PLANWRIGHT_ROOT -u PLANWRIGHT_ADOPTER_OVERLAY -u PLANWRIGHT_REPO_ROOT \
    -u PLANWRIGHT_LOCAL_CONFIG -u PLANWRIGHT_CONFIG_DEFAULTS \
    -u PLANWRIGHT_STREAMJSON_PENDING_AGE -u PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT \
    -u PLANWRIGHT_WORKER_HANDLE -u PLANWRIGHT_WORKER_SCOPE -u PLANWRIGHT_MC_TOKEN \
    -u PLANWRIGHT_WORKER_SESSION_RECORD -u PLANWRIGHT_WORKER_SPEC_ROOT -u PLANWRIGHT_SESSION_HANDLE \
    -u PLANWRIGHT_TOWER_SESSION_ID -u PLANWRIGHT_TOWER_PID -u PLANWRIGHT_TOWER_CHECKOUT \
    -u ANTHROPIC_BASE_URL -u ANTHROPIC_MODEL -u NODE_OPTIONS -u BASH_ENV -u CLAUDE_ENV_FILE \
    -u CLAUDE_CODE_SHELL -u CLAUDE_CODE_SHELL_PREFIX -u CLAUDE_CODE_PROCESS_WRAPPER \
    -u CLAUDE_CODE_PLUGIN_CACHE_DIR -u CLAUDE_CODE_PLUGIN_DIRS -u CLAUDE_CODE_PLUGIN_SEED_DIR \
    -u PLANWRIGHT_MANAGED_SETTINGS_DIR -u PLANWRIGHT_LAUNCH_RECORD_SECONDS \
    -u PLANWRIGHT_RESTART_RECORD_SECONDS -u PLANWRIGHT_RESTART_READ_SECONDS \
    HOME="$tmp/home" CLAUDE_CONFIG_DIR="$claude" \
    PLANWRIGHT_FLEET_STATE_DIR="$home" PLANWRIGHT_FLEET_SCRATCH_BASE="$tmp/scratch-base" \
    PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" PLANWRIGHT_TOWER_ID=tower-demo \
    PLANWRIGHT_STREAMJSON_ALARM_TICK="${TICK:-60}" \
    SHIM_DIR="$rec" SHIM_SID="$sid" \
    GIT_CEILING_DIRECTORIES="$tmp" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    ${sj_pre[@]+"${sj_pre[@]}"} /bin/sh "$SJ" "$@"
}

# launch [VAR=val...] [-- <extra launch args>...]: a fresh session, read up to
# its launch message.
launch() {
  la_pre=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    la_pre+=("$1")
    shift
  done
  [ $# -eq 0 ] || shift
  rm -rf "$rec" && mkdir -p "$rec"
  sj ${la_pre[@]+"${la_pre[@]}"} -- launch "$w" fleet-autonomy:task-17 --prompt-file "$tmp/prompt" --cwd "$wt" ${1+"$@"} \
    >"$tmp/out" 2>"$tmp/err" || return
  # By its id: an earlier launch of the case may have left the same words.
  poll_until --what 'the launch message in the conversation file' -- conv_holds "$(cat "$wdir/launch-message")"
}

# steer <text> [args...]: one instruction, its id in steer_id.
steer() {
  printf '%s\n' "$1" >"$tmp/steer"
  shift
  sj -- steer "$w" --message-file "$tmp/steer" ${1+"$@"} >"$tmp/out" 2>"$tmp/err" || return
  steer_id=$(tail -n 1 "$wdir/steers" | cut -f4)
}

# no_unread_report <case>: once the turn ended and time passed, the scan reports
# none of the worker's steers. Asked of a copy of its receipts: the same rows
# without the settled ones have to be reported, or the silence shows nothing.
no_unread_report() {
  for nr_how in unsettled settled; do
    nr_dir=$tmp/scan-$1-$nr_how/streamjson/$w
    mkdir -p "$nr_dir"
    for nr_f in steers steer-acks replay-since steers-settled; do
      [ ! -f "$wdir/$nr_f" ] || cp "$wdir/$nr_f" "$nr_dir/" || fail "$1: setup: cannot copy $nr_f"
    done
    [ "$nr_how" = settled ] || rm "$nr_dir/steers-settled" || fail "$1: setup: nothing was settled"
    printf 'result\tsuccess\t%s\n' "$(($(date +%s) + 10))" >"$nr_dir/result"
    sj PLANWRIGHT_FLEET_STATE_DIR="$tmp/scan-$1-$nr_how" -- alarm-scan --now "$(($(date +%s) + 5000))" >"$tmp/scan" 2>&1
    if [ "$nr_how" = unsettled ]; then
      grep -q steer-lost "$tmp/scan" || fail "$1: setup: the scan reports nothing at all: $(cat "$tmp/scan")"
    else
      ! grep -q steer-lost "$tmp/scan" || fail "$1: an unread report follows: $(cat "$tmp/scan")"
    fi
  done
}

# verbs_refused <case> <pattern>: each verb that reaches the session exits 3
# with a match of the pattern, and starts, records and sends nothing.
verbs_left() {
  starts
  cat "$wdir/worker.pid" "$wdir/restart" "$wdir/steers" 2>/dev/null
  wc -c <"$conv"
}
verbs_refused() {
  vr_was=$(verbs_left)
  printf 'from somebody else\n' >"$tmp/other-steer"
  for vr_v in "steer $w --message-file $tmp/other-steer" "recover $w --cwd $wt" "relaunch $w" "relaunch $w --as-launched" \
    "launch $w fleet-autonomy:task-17 --prompt-file $tmp/prompt --cwd $wt"; do
    vr_rc=0
    # shellcheck disable=SC2086 # one word per argument
    sj -- $vr_v >"$tmp/out2" 2>"$tmp/err2" || vr_rc=$?
    { [ "$vr_rc" = 3 ] && grep -qE -- "$2" "$tmp/err2"; } || fail "$1: a refused $vr_v exits $vr_rc: $(cat "$tmp/err2")"
    [ "$(verbs_left)" = "$vr_was" ] || fail "$1: a refused $vr_v started, recorded or sent something"
  done
}

conv_holds() { grep -qF -- "$1" "$conv" 2>/dev/null; }
pid_of() { cat "$wdir/$1" 2>/dev/null; }
alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }
starts() { if [ -f "$rec/argv" ]; then wc -l <"$rec/argv" | tr -d ' '; else echo 0; fi; }
