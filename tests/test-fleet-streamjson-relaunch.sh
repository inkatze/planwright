#!/bin/bash
# Tests for the stream-json supervisor's `relaunch` verb (scripts/fleet-streamjson.sh):
# a live worker is stopped and resumed under the profile installed now.
#
#   r1 (REQ-G1.3): refusals leave the worker running and spawn nothing: an
#       unknown handle, a symlinked state directory, a relaunch in flight, a
#       live lock of each release-set class, no persisted session, no or a
#       vanished launch directory, one the tier cannot be resolved in, an
#       unknown recorded profile, a bad grace.
#   r2 (REQ-G1.3, REQ-G1.2): the relaunch stops the worker and resumes it with
#       `--resume <persisted id>` and the installed worker profile's path, in
#       its launch directory wherever it is run from, past a stale lock and a
#       lock the worker's own supervisor holds; the session record is
#       rewritten from current config and the scratch root kept.
#   r3 (REQ-G1.3): a resume that fails after the stop is exit 5 naming the
#       recover to run; a worker that is not running is refused and pointed
#       at `recover`.
#   r7 (REQ-G1.3): a partial stop is exit 6 naming the recover, nothing resumed.
#   r5 (REQ-G1.3): the tier is re-resolved from current allocation config at
#       the recorded or default key; an inherit dimension passes nothing.
#   r4 (REQ-G1.3): the fleet guide states that permissions and the session
#       record load at session start and reach a running worker by relaunch.
#
# Hermetic: the fleet home, work repository and CLI seam are case-local; the
# CLI is a shim recording its argv and environment. Runs under bash 3.2.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
SJ="$here/../scripts/fleet-streamjson.sh"
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
# Every wait here is on a detached supervisor's record, and a loaded macOS
# runner has taken past the helper's 60s default to reach one.
POLL_UNTIL_DEFAULT_DEADLINE=${POLL_UNTIL_DEFAULT_DEADLINE:-300}
# shellcheck source=tests/lib/fixture-procs.sh
. "$here/lib/fixture-procs.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$SJ" ] || fail "scripts/fleet-streamjson.sh missing or not executable"
command -v jq >/dev/null 2>&1 || fail "jq is required: the launch preflight runs the auto-approve hook"

tmp=$(fixture_scratch) || fail "no scratch directory to run in"
tmp=$(cd -P -- "$tmp" && pwd -P) || fail "cannot canonicalize the scratch directory"
home="$tmp/h"
rec="$tmp/r"
wdir="$home/streamjson/sjr1"
cleanup() {
  trap '' INT TERM
  trap - EXIT
  fixture_is_owner || return 0
  senv -- stop sjr1 --grace 2 >/dev/null 2>&1
  fixture_reap "$tmp/"
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

sid='11111111-2222-3333-4444-555555555555'

# The shim worker: records its argv, cwd and environment, announces the
# session, then keeps reading until stdin closes or the watchdog fires.
mkdir -p "$tmp/bin" "$rec"
cat >"$tmp/bin/claude" <<'SHIM'
#!/bin/sh
printf '%s\n' "$*" >>"$SHIM_RECORD_DIR/argv"
printf 'cwd=%s\n' "$(pwd -P)" >>"$SHIM_RECORD_DIR/env"
printf 'record=%s\n' "${PLANWRIGHT_WORKER_SESSION_RECORD-<unset>}" >>"$SHIM_RECORD_DIR/env"
printf 'tmpdir=%s\n' "${TMPDIR-<unset>}" >>"$SHIM_RECORD_DIR/env"
printf 'session_handle=%s\n' "${PLANWRIGHT_SESSION_HANDLE-<unset>}" >>"$SHIM_RECORD_DIR/env"
printf '{"type":"system","subtype":"init","cwd":"/x","session_id":"%s","tools":[]}\n' "$SHIM_SID"
(sleep "${SHIM_WATCHDOG:-120}" && kill "$$" 2>/dev/null) &
while IFS= read -r line; do :; done
SHIM
chmod +x "$tmp/bin/claude"

env_scrub=(
  -u CLAUDE_PLUGIN_DATA -u CLAUDE_PLUGIN_ROOT -u CLAUDE_DIR -u HOME
  -u PLANWRIGHT_ROOT -u PLANWRIGHT_ADOPTER_OVERLAY -u PLANWRIGHT_REPO_ROOT
  -u PLANWRIGHT_LOCAL_CONFIG -u PLANWRIGHT_CONFIG_DEFAULTS
  -u PLANWRIGHT_STREAMJSON_PENDING_AGE -u PLANWRIGHT_STREAMJSON_ALARM_TICK
  -u PLANWRIGHT_STREAMJSON_GUARD_PREFLIGHT
  -u PLANWRIGHT_WORKER_HANDLE -u PLANWRIGHT_WORKER_SCOPE -u PLANWRIGHT_MC_TOKEN
  -u PLANWRIGHT_WORKER_SESSION_RECORD -u PLANWRIGHT_WORKER_SPEC_ROOT
  -u PLANWRIGHT_SESSION_HANDLE
)

# senv -- <args...> — the supervisor under the case-local home and shim, with
# git's discovery and config pinned so no host repository or config leaks in.
senv() {
  shift
  env "${env_scrub[@]}" \
    PLANWRIGHT_FLEET_STATE_DIR="$home" \
    PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" \
    SHIM_RECORD_DIR="$rec" SHIM_SID="$sid" \
    GIT_CEILING_DIRECTORIES="$tmp" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    /bin/sh "$SJ" "$@"
}

argv_lines() {
  if [ -f "$rec/argv" ]; then wc -l <"$rec/argv" | tr -d ' '; else echo 0; fi
}

pid_of() {
  cat "$wdir/$1" 2>/dev/null
}

alive() {
  [ -n "$1" ] && kill -0 "$1" 2>/dev/null
}

wt="$tmp/wt"
git -c init.defaultBranch=main init -q "$wt" || fail "cannot create the work repository"
mkdir -p "$wt/.claude"
printf 'worker_self_approval: own-branch\n' >"$wt/.claude/planwright.yml"
printf 'begin\n' >"$tmp/prompt"

senv -- launch sjr1 worker-permission-ergonomics:task-13 --prompt-file "$tmp/prompt" --cwd "$wt" >/dev/null \
  || fail "setup: the launch exited non-zero"
poll_until --what 'the persisted session' -- test -s "$wdir/session" \
  || fail "setup: the worker never persisted its session"
wpid=$(pid_of worker.pid)
alive "$wpid" || fail "setup: the worker is not running"
record=$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)
[ -f "$record" ] || fail "setup: the worker got no session record"
grep -qx 'policy=own-branch' "$record" || fail "setup: the session record does not carry the launch-time policy"
root=$(sed -n 's/^scratch_root=//p' "$record")
[ -d "$root" ] || fail "setup: the worker got no scratch root"
: >"$root/kept"

# ---------------------------------------------------------------------------
# r1: refusals touch nothing.
# ---------------------------------------------------------------------------
n=$(argv_lines)
senv -- relaunch sjr-nobody >/dev/null 2>&1
[ $? -eq 2 ] || fail "r1: an unknown handle must be a usage error (exit 2)"
mkdir -p "$tmp/elsewhere"
ln -s "$tmp/elsewhere" "$home/streamjson/sjr-link"
senv -- relaunch sjr-link >/dev/null 2>&1
[ $? -eq 2 ] || fail "r1: a symlinked state directory must be refused (exit 2)"

# refused <what> <expected-exit> [<stderr-needle>] — relaunch sjr1 and require
# the exit and, when given, the needle in its stderr.
refused() {
  rf_err=$(senv -- relaunch sjr1 2>&1 >/dev/null)
  rf_rc=$?
  [ "$rf_rc" -eq "$2" ] || fail "r1: $1 must refuse the relaunch (exit $2), got $rf_rc: $rf_err"
  [ -z "${3:-}" ] || case $rf_err in
    *"$3"*) ;;
    *) fail "r1: the refusal for $1 must name '$3': $rf_err" ;;
  esac
}

ln -s "$$-$(date +%s)-1" "$wdir/relaunch.lock" || fail "r1: cannot plant the relaunch election"
refused 'a relaunch in flight' 3 'already in flight'
rm -f "$wdir/relaunch.lock"
for l in journal.lock recover.lock launch.lock; do
  ln -s "$$-$(date +%s)-1" "$wdir/$l" || fail "r1: cannot plant $l"
  refused "a live $l" 3 "$l"
  rm -f "$wdir/$l"
done

mv "$wdir/session" "$tmp/aside"
refused 'no persisted session' 4
mv "$tmp/aside" "$wdir/session"

mv "$wdir/cwd" "$tmp/aside"
refused 'no recorded launch directory' 3 'launch directory'
printf '%s\n' "$tmp/gone" >"$wdir/cwd"
refused 'a vanished launch directory' 3 'launch directory'
mv "$tmp/aside" "$wdir/cwd"

chmod 000 "$wt"
wt_denied=0
if hermetic_access_denied r "$wt"; then wt_denied=1; fi
if [ "$wt_denied" -eq 1 ]; then
  refused 'a launch directory the tier cannot be resolved in' 3 'no launch tier resolves'
else
  echo "skip: a launch directory the tier cannot be resolved in: the running user still reads $wt under mode 000"
fi
chmod 755 "$wt"

cp "$wdir/profile" "$tmp/aside"
printf 'bogus\n' >"$wdir/profile"
refused 'an unknown recorded profile' 7
mv "$tmp/aside" "$wdir/profile"

# Bare or safe mode asked for in the caller's environment: the resume would
# be refused, so the relaunch is, with the worker still up.
for bare_env in CLAUDE_CODE_SIMPLE=1 CLAUDE_CODE_SAFE_MODE=1; do
  rf_err=$(export "${bare_env?}" && senv -- relaunch sjr1 2>&1 >/dev/null)
  rf_rc=$?
  [ "$rf_rc" -eq 2 ] || fail "r1: a relaunch under $bare_env must be refused (exit 2), got $rf_rc: $rf_err"
  [ ! -e "$wdir/relaunch.lock" ] && [ ! -L "$wdir/relaunch.lock" ] \
    || fail "r1: a relaunch refused under $bare_env left its election behind"
done

senv -- relaunch sjr1 --grace abc >/dev/null 2>&1
[ $? -eq 2 ] || fail "r1: a bad grace must be refused (exit 2)"
senv -- relaunch sjr1 --grace '' >/dev/null 2>&1
[ $? -eq 2 ] || fail "r1: an empty grace must be refused, not dropped (exit 2)"

for bad in '' 9key "k$(printf '%064d' 0)"; do
  senv -- launch sjr-badkey worker-permission-ergonomics:task-13 --prompt-file "$tmp/prompt" --cwd "$wt" \
    --tier-key "$bad" >/dev/null 2>&1
  [ $? -eq 2 ] || fail "r1: a launch must refuse a tier key the allocator would refuse ($bad)"
done

alive "$wpid" || fail "r1: a refused relaunch stopped the worker"
[ "$(argv_lines)" = "$n" ] || fail "r1: a refused relaunch spawned a session"
echo "ok: r1 every refusal comes before the stop and leaves the worker running (REQ-G1.3)"

# ---------------------------------------------------------------------------
# r2: the relaunch, run from outside the worktree, after a config change, past
# a stale lock and one the worker's own supervisor holds.
# ---------------------------------------------------------------------------
printf 'worker_self_approval: own-branch scratch\n' >"$wt/.claude/planwright.yml"
profile=$(env "${env_scrub[@]}" /bin/sh "$here/../scripts/fleet-launch-profile.sh" worker) \
  || fail "r2: cannot resolve the installed worker profile"
ln -s "999999999-$(date +%s)-1" "$wdir/recover.lock" || fail "r2: cannot plant a stale lock"
ln -s "$(pid_of supervisor.pid)-$(date +%s)-1" "$wdir/journal.lock" || fail "r2: cannot plant the supervisor's lock"
out=$(cd "$tmp" && senv -- relaunch sjr1 --grace 2 2>"$tmp/err") || fail "r2: the relaunch exited non-zero: $(cat "$tmp/err")"
printf '%s\n' "$out" | grep -qx "relaunched sjr1 session $sid" || fail "r2: no relaunched line in: $out"
alive "$wpid" && fail "r2: the original worker is still running"
npid=$(pid_of worker.pid)
alive "$npid" || fail "r2: the resumed worker is not running"
[ "$npid" != "$wpid" ] || fail "r2: the resumed worker has the original's pid"
last=$(tail -n 1 "$rec/argv")
case " $last " in
  *" --resume $sid "*) ;;
  *) fail "r2: the resume argv does not carry --resume $sid: $last" ;;
esac
case " $last " in
  *" --settings $profile "*) ;;
  *) fail "r2: the resume argv does not pass the installed profile $profile: $last" ;;
esac
[ "$(sed -n 's/^cwd=//p' "$rec/env" | tail -n 1)" = "$wt" ] \
  || fail "r2: the resumed worker did not run in its launch directory"
[ "$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)" = "$record" ] \
  || fail "r2: the resumed worker got a different session record"
grep -qx 'policy=own-branch scratch' "$record" \
  || fail "r2: the session record was not rewritten from current config: $(cat "$record")"
[ "$(sed -n 's/^tmpdir=//p' "$rec/env" | tail -n 1)" = "$root" ] && [ -f "$root/kept" ] \
  || fail "r2: the resumed worker lost its scratch root or its contents"
[ ! -L "$wdir/relaunch.lock" ] || fail "r2: the relaunch left its election behind"
case " $last " in
  *" --model "* | *" --effort "*) fail "r2: an unconfigured tier must pass no --model or --effort: $last" ;;
esac
echo "ok: r2 a relaunch resumes the persisted session under the installed profile in its launch directory, rewriting the record and keeping the scratch root (REQ-G1.3, REQ-G1.2)"

# A worker launched with both opt-ins keeps them across a relaunch: the
# per-launch profile is regenerated from the recorded opt-ins and the session
# record carries both fields again.
# plant_opt_in <lines>: the launch opt-in record a launch writes for <lines>,
# under its own blob id, in place of any earlier one.
plant_opt_in() {
  find "$wdir" -maxdepth 1 -name 'planwright-opt-in.*' -exec rm -f {} +
  printf '%s\n' "$1" >"$wdir/opt-in.new"
  po_id=$(cd "$wdir" && git hash-object --no-filters -- opt-in.new) || return 1
  mv "$wdir/opt-in.new" "$wdir/planwright-opt-in.$po_id"
}
plant_opt_in "mise_task_edit=1
lefthook_edit=1"
out=$(cd "$tmp" && senv -- relaunch sjr1 --grace 2 2>"$tmp/err") || fail "r2: the opted-in relaunch exited non-zero: $(cat "$tmp/err")"
alive "$npid" && fail "r2: the pre-opt-in worker is still running"
npid=$(pid_of worker.pid)
alive "$npid" || fail "r2: the opted-in resumed worker is not running"
last=$(tail -n 1 "$rec/argv")
case " $last " in
  *" --settings $wdir/worker-settings.json "*) ;;
  *) fail "r2: the opted-in relaunch must pass the worker's per-launch profile: $last" ;;
esac
jq -e '.permissions.deny | (index("Edit(//**/lefthook.*)") == null) and (index("Edit(//**/mise.toml)") == null)' "$wdir/worker-settings.json" >/dev/null \
  || fail "r2: the regenerated profile must replace the mise and the lefthook broad denies"
jq -e '[.hooks.PreToolUse[].hooks[].command] | any(endswith("worker-mise-edit-guard.sh '"'$wt'"' mise lefthook"))' "$wdir/worker-settings.json" >/dev/null \
  || fail "r2: the regenerated profile's hook must judge both name sets"
{ grep -qx 'lefthook_edit=1' "$record" && grep -qx 'mise_task_edit=1' "$record"; } \
  || fail "r2: the rewritten session record must carry both opt-in fields: $(cat "$record")"
# A marker of the layout the record replaced, which a worker could write, is
# never read: the relaunch refuses (exit 7) with the worker left running.
printf '1\n' >"$wdir/lefthook-edit"
n=$(argv_lines)
rx_err=$(cd "$tmp" && senv -- relaunch sjr1 --grace 2 2>&1 >"$tmp/out-legacy")
rx_rc=$?
{ [ "$rx_rc" -eq 7 ] && alive "$npid" && [ "$(argv_lines)" = "$n" ]; } \
  || fail "r2: a legacy lefthook-edit marker must refuse the relaunch (exit 7) with the worker running, got $rx_rc: $rx_err"
rm -f "$wdir/lefthook-edit"
plant_opt_in lefthook_edit=1
# A relaunch whose hook root's file-tool hook ignores the lefthook argument is
# refused before it regenerates the profile the running worker reads.
mkdir -p "$tmp/oldeh"
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"
cp -R "$here/../scripts" "$tmp/oldeh/scripts"
stage_shell_bodies "$tmp/oldeh/scripts"
cp -R "$here/../config" "$tmp/oldeh/config"
mv "$tmp/oldeh/scripts/worker-mise-edit-guard.sh" "$tmp/oldeh/scripts/worker-mise-edit-guard.real.sh"
# shellcheck disable=SC2016 # expanded by the stub when it runs
printf '#!/bin/sh\nexec /bin/sh "$(dirname "$0")/worker-mise-edit-guard.real.sh" "$1" mise\n' \
  >"$tmp/oldeh/scripts/worker-mise-edit-guard.sh"
chmod +x "$tmp/oldeh/scripts/worker-mise-edit-guard.sh"
cp "$wdir/worker-settings.json" "$tmp/settings-before"
n=$(argv_lines)
rx_err=$(cd "$tmp" && env "${env_scrub[@]}" PLANWRIGHT_FLEET_STATE_DIR="$home" PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" \
  SHIM_RECORD_DIR="$rec" SHIM_SID="$sid" GIT_CEILING_DIRECTORIES="$tmp" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  /bin/sh "$tmp/oldeh/scripts/fleet-streamjson.sh" relaunch sjr1 --grace 2 2>&1 >/dev/null)
rx_rc=$?
[ "$rx_rc" -eq 9 ] || fail "r2: a relaunch whose file-tool hook ignores the lefthook argument must be refused (exit 9), got $rx_rc: $rx_err"
case $rx_err in
  *"does not judge the opted-in names (failed: lefthook)"*) ;;
  *) fail "r2: the refusal must name the file-tool hook proof: $rx_err" ;;
esac
alive "$npid" || fail "r2: a relaunch refused at the file-tool proof stopped the worker"
[ "$(argv_lines)" = "$n" ] || fail "r2: a relaunch refused at the file-tool proof spawned a session"
cmp -s "$tmp/settings-before" "$wdir/worker-settings.json" \
  || fail "r2: a relaunch refused at the file-tool proof rewrote the running worker's profile"
# A refusal after the profile check (here the approval proof, its command
# guard gone) leaves the running worker's profile as it was too.
mkdir -p "$tmp/nowg"
cp -R "$here/../scripts" "$tmp/nowg/scripts"
stage_shell_bodies "$tmp/nowg/scripts"
cp -R "$here/../config" "$tmp/nowg/config"
rm -f "$tmp/nowg/scripts/worker-command-guard.sh"
# The generator stub records where the relaunch asks for its check profile.
cat >"$tmp/nowg/scripts/worker-settings-generate.sh" <<EOF
#!/bin/sh
for a; do out=\$a; done
printf '%s\n' "\$out" >>'$tmp/gen-out'
printf '{}\n' >"\$out"
EOF
mkdir -p "$tmp/rxtmp"
rx_err=$(cd "$tmp" && env "${env_scrub[@]}" TMPDIR="$tmp/rxtmp" PLANWRIGHT_FLEET_STATE_DIR="$home" PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" \
  SHIM_RECORD_DIR="$rec" SHIM_SID="$sid" GIT_CEILING_DIRECTORIES="$tmp" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  /bin/sh "$tmp/nowg/scripts/fleet-streamjson.sh" relaunch sjr1 --grace 2 2>&1 >/dev/null)
rx_rc=$?
case $rx_rc:$rx_err in
  9:*"auto-approve hook"*"missing or not executable"*) ;;
  *) fail "r2: a relaunch whose command guard is gone must be refused at the approval proof (exit 9), got $rx_rc: $rx_err" ;;
esac
alive "$npid" || fail "r2: a relaunch refused at the approval proof stopped the worker"
[ "$(argv_lines)" = "$n" ] || fail "r2: a relaunch refused at the approval proof spawned a session"
cmp -s "$tmp/settings-before" "$wdir/worker-settings.json" \
  || fail "r2: a relaunch refused after its profile check rewrote the running worker's profile"
# The check profile went to a scratch folder it removed, never beside the
# worker's state where the worker's file tools reach.
case $(cat "$tmp/gen-out" 2>/dev/null) in
  "$tmp/rxtmp/"*/worker-settings.json) ;;
  *) fail "r2: the relaunch must check its profile in a scratch folder under TMPDIR, not $(cat "$tmp/gen-out" 2>/dev/null)" ;;
esac
[ -z "$(ls -A "$tmp/rxtmp")" ] || fail "r2: the relaunch left its scratch behind: $(ls -A "$tmp/rxtmp")"
for f in "$wdir"/*; do
  case ${f##*/} in
    worker-settings.json | planwright-opt-in.*) ;;
    *.json) fail "r2: the relaunch wrote a profile into the worker's state folder: $f" ;;
  esac
done
find "$wdir" -maxdepth 1 -name 'planwright-opt-in.*' -exec rm -f {} +
echo "ok: r2 a relaunch keeps recorded opt-ins, regenerating the profile and the record, and refuses one a stale file-tool hook would leave open"

# ---------------------------------------------------------------------------
# r3: a resume that fails after the stop, then a worker that is not running.
# A worker with no recorded scope passes every check before the stop and
# fails the resumed launch, which has no scope to export.
# ---------------------------------------------------------------------------
mv "$wdir/scope" "$tmp/scope-aside"
err=$(senv -- relaunch sjr1 --grace 2 2>&1 >/dev/null)
rc=$?
mv "$tmp/scope-aside" "$wdir/scope"
[ "$rc" -eq 5 ] || fail "r3: a resume failing after the stop must be exit 5, got $rc: $err"
case $err in
  *"recover sjr1 --cwd $wt"*) ;;
  *) fail "r3: the failure must name the recover to run: $err" ;;
esac
alive "$npid" && fail "r3: the worker is still running after the stop"
n=$(argv_lines)
err=$(senv -- relaunch sjr1 2>&1 >/dev/null)
rc=$?
[ "$rc" -eq 3 ] || fail "r3: a relaunch of a stopped worker must be refused (exit 3), got $rc"
case $err in
  *recover*) ;;
  *) fail "r3: the refusal must point at recover: $err" ;;
esac
[ "$(argv_lines)" = "$n" ] || fail "r3: the refused relaunch spawned a session"
for bad in '' "$tmp/gone"; do
  (cd "$tmp" && senv -- recover sjr1 --cwd "$bad") >/dev/null 2>&1
  rc=$?
  [ "$rc" -eq 2 ] || fail "r3: recover --cwd '$bad' must be refused as a usage error (exit 2), got $rc"
done
[ "$(argv_lines)" = "$n" ] || fail "r3: a recover with an unusable --cwd spawned a session"
echo "ok: r3 a failed resume after the stop is exit 5 naming the recover, and a stopped worker is refused toward recover (REQ-G1.3)"

# ---------------------------------------------------------------------------
# r7: a stop that closes only part of the release set is exit 6, naming the
# recover to run, and nothing is resumed. An unreadable journal holds the
# attention class, as the close's own partial case does.
# ---------------------------------------------------------------------------
if [ "$(id -u)" = 0 ]; then
  echo "skip: r7 the unreadable-journal injection needs a non-root user (running as root)"
else
  (cd "$tmp" && senv -- recover sjr1 --cwd "$wt") >/dev/null 2>&1 || fail "r7: setup: the recover exited non-zero"
  poll_until --what 'the recovered worker' -- test -s "$wdir/worker.pid" || fail "r7: setup: no recovered worker"
  [ -f "$wdir/journal" ] || : >"$wdir/journal"
  chmod 000 "$wdir/journal" || fail "r7: setup: cannot make the journal unreadable"
  journal_denied=0
  if hermetic_access_denied r "$wdir/journal"; then journal_denied=1; fi
  if [ "$journal_denied" -eq 1 ]; then
    n=$(argv_lines)
    err=$(senv -- relaunch sjr1 --grace 2 2>&1 >/dev/null)
    rc=$?
    chmod 644 "$wdir/journal"
    [ "$rc" -eq 6 ] || fail "r7: a partial stop must be exit 6, got $rc: $err"
    case $err in
      *"recover sjr1 --cwd $wt"*) ;;
      *) fail "r7: the partial stop must name the recover to run: $err" ;;
    esac
    [ "$(argv_lines)" = "$n" ] || fail "r7: a relaunch whose stop was partial resumed a session"
  else
    chmod 644 "$wdir/journal"
    echo "skip: r7 the running user still reads $wdir/journal under mode 000"
  fi
  senv -- stop sjr1 --grace 2 >/dev/null 2>&1 || fail "r7: the follow-up stop with a readable journal did not close the worker"
  if [ "$journal_denied" -eq 1 ]; then
    echo "ok: r7 a partial stop during a relaunch is exit 6 naming the recover, and nothing is resumed (REQ-G1.3)"
  fi
fi

# ---------------------------------------------------------------------------
# r5: the tier re-resolved from current allocation config reaches the resume.
# ---------------------------------------------------------------------------
(cd "$tmp" && senv -- recover sjr1 --cwd "$wt") >/dev/null 2>&1 || fail "r5: setup: the recover exited non-zero"
poll_until --what 'the recovered worker' -- test -s "$wdir/worker.pid" \
  || fail "r5: setup: the recovered worker never started"
[ ! -e "$wdir/tier_key" ] || fail "r5: a launch that named no tier key recorded one"
cat >"$wt/.claude/planwright.yml" <<'YML'
worker_self_approval: own-branch scratch
allocation_model_orchestrate_dispatch: sonnet
allocation_effort_orchestrate_dispatch: low
allocation_model_execute_step: haiku
YML
out=$(cd "$tmp" && senv -- relaunch sjr1 --grace 2 2>"$tmp/err") || fail "r5: the relaunch exited non-zero: $(cat "$tmp/err")"
last=$(tail -n 1 "$rec/argv")
case " $last " in
  *" --resume $sid "*) ;;
  *) fail "r5: the relaunch did not resume the persisted session: $last" ;;
esac
case " $last " in
  *" --model sonnet --effort low "*) ;;
  *) fail "r5: the resume does not carry the tier at the default key (--model sonnet --effort low): $last" ;;
esac
printf 'execute_step\n' >"$wdir/tier_key"
printf 'mission-control:sjr1\n' >"$wdir/tier_unit"
out=$(cd "$tmp" && senv -- relaunch sjr1 --grace 2 2>"$tmp/err") || fail "r5: the relaunch exited non-zero: $(cat "$tmp/err")"
last=$(tail -n 1 "$rec/argv")
case " $last " in
  *" --model haiku "*) ;;
  *) fail "r5: the resume does not carry the tier at the recorded key (--model haiku): $last" ;;
esac
case " $last " in
  *" --effort "*) fail "r5: an effort resolving to inherit must pass no --effort: $last" ;;
esac
unit_rows=$(find "$home/allocation" -name 'mission-control*' 2>/dev/null)
[ -n "$unit_rows" ] || fail "r5: the plan was not resolved under the recorded unit"
echo "ok: r5 a relaunch re-resolves the tier from current allocation config at the recorded or default key and passes it to the resume (REQ-G1.3)"

# r5b: a per-launch tier recorded by the launch survives the relaunch, over the
# key's own knob.
printf 'fable\n' >"$wdir/tier_model"
printf 'high\n' >"$wdir/tier_effort"
printf 'yes\n' >"$wdir/tier_reserved"
out=$(cd "$tmp" && senv -- relaunch sjr1 --grace 2 2>"$tmp/err") || fail "r5b: the relaunch exited non-zero: $(cat "$tmp/err")"
last=$(tail -n 1 "$rec/argv")
case " $last " in
  *" --model fable --effort high "*) ;;
  *) fail "r5b: the resume does not carry the recorded per-launch tier (--model fable --effort high): $last" ;;
esac
rm -f "$wdir/tier_model" "$wdir/tier_effort" "$wdir/tier_reserved"
echo "ok: r5b a relaunch keeps the per-launch tier its launch recorded"

# ---------------------------------------------------------------------------
# r6: a fresh launch that cannot record its directory drops the one a previous
# launch of the handle left, so the relaunch refuses rather than resume there.
# ---------------------------------------------------------------------------
senv -- stop sjr1 --grace 2 >/dev/null 2>&1 || fail "r6: setup: the stop exited non-zero"
mkdir -p "$wdir/cwd.tmp" || fail "r6: setup: cannot block the directory record"
printf '%s\n' "$tmp" >"$wdir/cwd"
senv -- launch sjr1 worker-permission-ergonomics:task-13 --prompt-file "$tmp/prompt" --cwd "$wt" >/dev/null 2>&1 \
  || fail "r6: setup: the launch exited non-zero"
poll_until --what 'the relaunched worker' -- test -s "$wdir/worker.pid" \
  || fail "r6: setup: the worker never started"
rmdir "$wdir/cwd.tmp"
[ ! -e "$wdir/cwd" ] || fail "r6: a launch that could not record its directory kept a previous launch's: $(cat "$wdir/cwd")"
err=$(senv -- relaunch sjr1 --grace 2 2>&1 >/dev/null)
rc=$?
[ "$rc" -eq 3 ] || fail "r6: a relaunch with no recorded directory must be refused (exit 3), got $rc: $err"
echo "ok: r6 a launch that cannot record its directory leaves none, so the relaunch refuses (REQ-G1.3)"

# ---------------------------------------------------------------------------
# r4: the fleet guide carries the load-at-session-start statement.
# ---------------------------------------------------------------------------
guide=$(tr '\n' ' ' <"$here/../docs/fleet.md")
case $guide in
  *'once, at session start'*) ;;
  *) fail "r4: docs/fleet.md does not state that the profile is read at session start" ;;
esac
case $guide in
  *'reaches a running worker only by relaunch'*) ;;
  *) fail "r4: docs/fleet.md does not state that a change reaches a running worker only by relaunch" ;;
esac
case $guide in
  *'relaunch <worker> [--grace <secs>]'*) ;;
  *) fail "r4: docs/fleet.md does not document the relaunch verb" ;;
esac
echo "ok: r4 the fleet guide states that permissions load at session start and documents relaunch (REQ-G1.3)"

# ---------------------------------------------------------------------------
# r8: a fresh launch from inside a worker records that worker as its parent;
# one from outside a worker records none, and a recover keeps what the launch
# recorded.
# ---------------------------------------------------------------------------
[ ! -e "$wdir/parent" ] || fail "r8: a launch from outside a worker recorded a parent: $(cat "$wdir/parent")"
wt2="$tmp/wt2"
git -c init.defaultBranch=main init -q "$wt2" || fail "r8: cannot create the second work repository"
sdir="$home/streamjson/sjr-step"
# senv scrubs the worker identity, so the launching worker's is set after it.
step_env() {
  env "${env_scrub[@]}" PLANWRIGHT_WORKER_HANDLE="$1" \
    PLANWRIGHT_FLEET_STATE_DIR="$home" PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" \
    SHIM_RECORD_DIR="$rec" SHIM_SID="$sid" \
    GIT_CEILING_DIRECTORIES="$tmp" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    /bin/sh "$SJ" "${@:2}"
}
step_env sjr1 launch sjr-step flight-step --prompt-file "$tmp/prompt" --cwd "$wt2" >/dev/null \
  || fail "r8: the launch from inside a worker exited non-zero"
if [ "$(cat "$sdir/parent" 2>/dev/null)" = sjr1 ]; then
  echo "ok: r8 a launch from inside a worker records it as the parent"
else
  fail "r8: the launch from inside worker sjr1 recorded parent '$(cat "$sdir/parent" 2>&1)'"
fi
poll_until --what 'the step session' -- test -s "$sdir/session" || fail "r8: setup: the step session never started"
senv -- stop sjr-step --grace 2 >/dev/null 2>&1 || fail "r8: setup: the stop of sjr-step failed"
(cd "$wt2" && senv -- recover sjr-step --cwd "$wt2") >/dev/null 2>&1 || fail "r8: the recover of sjr-step exited non-zero"
[ "$(cat "$sdir/parent" 2>/dev/null)" = sjr1 ] || fail "r8: a recover from outside a worker dropped the recorded parent"
senv -- stop sjr-step --grace 2 >/dev/null 2>&1
step_env sjr-step launch sjr-step flight-step --prompt-file "$tmp/prompt" --cwd "$wt2" >/dev/null \
  || fail "r8: the self-named relaunch exited non-zero"
[ ! -e "$sdir/parent" ] || fail "r8: a launch naming itself as the launching worker recorded a parent"
senv -- stop sjr-step --grace 2 >/dev/null 2>&1
echo "ok: r8 a recover keeps the parent, and a session is never its own parent"

# r8b: every session holds its own handle, so a launch from inside one that is
# no worker (an orchestrator dispatching) records it as the parent; where the
# launching session is a worker, its worker handle names the parent.
session_env() { # session_env <session-handle> <worker-handle or empty> <args...>
  env "${env_scrub[@]}" PLANWRIGHT_SESSION_HANDLE="$1" ${2:+PLANWRIGHT_WORKER_HANDLE="$2"} \
    PLANWRIGHT_FLEET_STATE_DIR="$home" PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" \
    SHIM_RECORD_DIR="$rec" SHIM_SID="$sid" \
    GIT_CEILING_DIRECTORIES="$tmp" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    /bin/sh "$SJ" "${@:3}"
}
: >"$rec/env"
session_env sjr-orch '' launch sjr-step flight-step --prompt-file "$tmp/prompt" --cwd "$wt2" >/dev/null \
  || fail "r8b: the launch from inside a session that is no worker exited non-zero"
[ "$(cat "$sdir/parent" 2>/dev/null)" = sjr-orch ] \
  || fail "r8b: the launch from inside session sjr-orch recorded parent '$(cat "$sdir/parent" 2>&1)'"
poll_until --what 'the session handle the step session holds' -- grep -q '^session_handle=' "$rec/env" \
  || fail "r8b: setup: the step session never started"
[ "$(grep '^session_handle=' "$rec/env" | tail -n 1)" = session_handle=sjr-step ] \
  || fail "r8b: the launched session does not hold its own handle: $(grep '^session_handle=' "$rec/env" | tail -n 1)"
senv -- stop sjr-step --grace 2 >/dev/null 2>&1
session_env sjr-orch sjr1 launch sjr-step flight-step --prompt-file "$tmp/prompt" --cwd "$wt2" >/dev/null \
  || fail "r8b: the launch from inside a worker exited non-zero"
[ "$(cat "$sdir/parent" 2>/dev/null)" = sjr1 ] \
  || fail "r8b: a worker's launch recorded parent '$(cat "$sdir/parent" 2>&1)', not its worker handle"
senv -- stop sjr-step --grace 2 >/dev/null 2>&1
session_env sjr-step '' launch sjr-step flight-step --prompt-file "$tmp/prompt" --cwd "$wt2" >/dev/null \
  || fail "r8b: the launch naming itself as the launching session exited non-zero"
[ ! -e "$sdir/parent" ] || fail "r8b: a launch naming itself as the launching session recorded a parent"
senv -- stop sjr-step --grace 2 >/dev/null 2>&1
echo "ok: r8b every session holds its own handle, and a launch from inside one records it as the parent"

# ---------------------------------------------------------------------------
# r9: a relaunch onto a pull request's worktree records that pull request's
# head branch, the one checked out there, as the unit branch.
# ---------------------------------------------------------------------------
pr_head=planwright/flight/pr-head-0123abcd
git -C "$wt2" checkout -q -b "$pr_head" || fail "r9: setup: cannot check out the pull request's head branch"
(cd "$wt2" && senv -- recover sjr-step --cwd "$wt2") >/dev/null 2>&1 || fail "r9: the recover onto the pull request's worktree exited non-zero"
poll_until --what 'the relaunched step session' -- test -s "$sdir/worker.pid" || fail "r9: setup: the relaunched session never started"
r9_rec=$(sed -n 's/^record=//p' "$rec/env" | tail -n 1)
if [ -f "$r9_rec" ] && grep -qx "unit_branch=$pr_head" "$r9_rec"; then
  echo "ok: r9 a relaunch onto a pull request's worktree records its head branch as the unit branch"
else
  fail "r9: the relaunch recorded: $(tr '\n' ' ' <"$r9_rec" 2>&1)"
fi
senv -- stop sjr-step --grace 2 >/dev/null 2>&1
