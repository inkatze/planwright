#!/bin/bash
# Tests for scripts/fleet-streamjson.sh: the shape a launch pins and what the
# worker is started with (REQ-A1.9, D-12): the argv and prompt, the shipped
# profile by kind, the launcher's registry row, the sandbox profile's launch
# hook, and the spec root, session record and scratch root a worker gets.
#
# Companions: tests/test-fleet-streamjson.sh and
# tests/test-fleet-streamjson-opt-in.sh.
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-streamjson-fixture.sh
. "$here/lib/fleet-streamjson-fixture.sh" || exit 1

# ---------------------------------------------------------------------------
# A recovered mission-control launcher's worker never runs without its launcher
# registry row: the row stays, is restored from the copy the launch kept, or
# the recover is refused; a worker the launcher never launched recovers as before.
# ---------------------------------------------------------------------------
home8r="$tmp/h8r"
rec8r="$tmp/r8r"
ev8r="$tmp/ev8r"
printf '%s\n%s\n' "$line_perm" "$line_result" >"$ev8r"
mkdir -p "$rec8r" "$home8r/dispatch-markers" "$home8r/mission-control/sessions"
row_text="$(printf 'format\t1\nname\tmc-p-worker-0123456789\nstate\tlaunched\ntoken\trowtoken-own\nprogram\tp\nowner\tmission-control:p\nkind\tworker\nscope\tx\nbackend\tstream-json\nlaunched\t1\n')"
mk8r() { # mk8r <worker> [<owner>]: a crashed worker dir, with a dispatch record when an owner is given
  mkdir -p "$home8r/streamjson/$1"
  printf 'execution-backends:4\n' >"$home8r/streamjson/$1/scope"
  printf '%s\n' "$sid" >"$home8r/streamjson/$1/session"
  printf 'worker\n' >"$home8r/streamjson/$1/profile"
  [ -z "${2:-}" ] || printf '%s\tx\t%s\tstream-json-persistent\t%s\t-\n' "$1" "$2" "$home8r/streamjson/$1" >"$home8r/dispatch-markers/$1"
}
w='mc-p-worker-0123456789'
mk8r "$w" mission-control:p
printf '%s\n' "$row_text" >"$home8r/mission-control/sessions/$w"
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w" --foreground >"$tmp/o8r1" 2>&1 \
  || fail "c8r: recovering a launcher-registered worker exited non-zero: $(cat "$tmp/o8r1")"
[ "$(cat "$home8r/mission-control/sessions/$w")" = "$row_text" ] \
  || fail "c8r: a recover must leave the worker's launcher row intact"
rm -f "$home8r/mission-control/sessions/$w"
printf '%s\n' "$row_text" >"$home8r/streamjson/$w/launcher-row"
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w" --foreground >/dev/null 2>&1 \
  || fail "c8r: recovering a worker whose row is gone, its launch's copy kept, exited non-zero"
[ "$(cat "$home8r/mission-control/sessions/$w" 2>/dev/null)" = "$row_text" ] \
  || fail "c8r: a recover must restore the launcher row from the copy its launch kept"
w2='mc-p-worker-9876543210'
mk8r "$w2" mission-control:p
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w2" --foreground >"$tmp/o8r" 2>&1
[ $? -eq 3 ] || fail "c8r: a launcher worker with no row and no copy must be refused (exit 3)"
[ ! -s "$rec8r/argv" ] || fail "c8r: the refused recover must never spawn the worker"
grep -q 'no launcher registry row' "$tmp/o8r" || fail "c8r: the refusal must name its reason: $(cat "$tmp/o8r")"
[ ! -e "$home8r/mission-control/sessions/$w2" ] || fail "c8r: a refused recover must write no row"
w4='mc-p-worker-5555555555'
mk8r "$w4" mission-control:p
printf 'mc-p-orchestrator-0123456789\n' >"$home8r/streamjson/$w4/parent"
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w4" --foreground >"$tmp/o8r4" 2>&1 \
  || fail "c8r: a worker a program's session dispatched, its row never written, must still recover: $(cat "$tmp/o8r4")"
[ -s "$rec8r/argv" ] || fail "c8r: the recover of a dispatched worker never spawned it"
[ ! -e "$home8r/mission-control/sessions/$w4" ] || fail "c8r: a recover must not invent a row for a dispatched worker"
w5='mc-p-worker-6666666666'
mk8r "$w5" mission-control:p
printf 'mc-p-orchestrator-0123456789\n' >"$home8r/streamjson/$w5/parent"
printf 'mission-control:%s\n' "$w5" >"$home8r/streamjson/$w5/tier_unit"
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w5" --foreground >"$tmp/o8r5" 2>&1
[ $? -eq 3 ] || fail "c8r: a launcher's own worker with no row and no copy must be refused even when it records a parent"
grep -q 'no launcher registry row' "$tmp/o8r5" || fail "c8r: the refusal of a launcher's own worker must name its reason: $(cat "$tmp/o8r5")"
[ ! -s "$rec8r/argv" ] || fail "c8r: the refused recover of a launcher's own worker spawned it"
w3=sjw8r-plain
mk8r "$w3" tower-abc
: >"$rec8r/argv"
senv "$home8r" "$rec8r" SHIM_EVENTS="$ev8r" SHIM_READ_FIRST=0 -- recover "$w3" --foreground >/dev/null 2>&1 \
  || fail "c8r: a worker the launcher never launched must still recover"
[ ! -e "$home8r/mission-control/sessions/$w3" ] || fail "c8r: a recover must not invent a row for a worker the launcher never launched"
echo "ok: c8r a recover keeps, restores or refuses on the launcher's registry row"

# ---------------------------------------------------------------------------
# c9 (REQ-A1.9, D-12): the launch argv carries the pinned non-bare
#    stream-json shape; prompt text reaches the worker as data (a
#    metacharacter fixture never reaches a shell); --bare is refused.
# ---------------------------------------------------------------------------
home="$tmp/h9"
rec="$tmp/r9"
mkdir -p "$rec"
ev="$tmp/ev9"
printf '%s\n%s\n' "$line_init" "$line_result" >"$ev"
cat >"$tmp/prompt9" <<'EOF'
run this: $(touch PWNED-marker) `touch PWNED-marker` "quoted" 'single'
second line	with a tab
EOF
senv "$home" "$rec" SHIM_EVENTS="$ev" PLANWRIGHT_MESSAGING_INBOUND=refuse PLANWRIGHT_WORKER_HANDLE=stale \
  PLANWRIGHT_TOWER_ID=stale-tower PLANWRIGHT_TOWER_PID=1 PLANWRIGHT_TOWER_CHECKOUT=/nonexistent \
  PLANWRIGHT_SESSION_BACKEND=tmux -- \
  launch sjw9 execution-backends:4 --prompt-file "$tmp/prompt9" --foreground \
  || fail "c9: launch exited non-zero"
grep -qx 'tower=<unset>/<unset>/<unset>/<unset>' "$rec/env" \
  || fail "c9: the dispatcher's tower identity reached the worker: $(grep '^tower=' "$rec/env")"
# The background-job guard keys on this: a stream-json session never resumes
# on a background job's completion notice.
grep -qx 'backend=stream-json' "$rec/env" \
  || fail "c9: the worker must be told it runs on the stream-json backend: $(grep '^backend=' "$rec/env")"
argv_line=$(cat "$rec/argv")
case $argv_line in
  *"-p "*"--input-format stream-json"*"--output-format stream-json"*"--verbose"*"--permission-prompt-tool stdio"*) : ;;
  *) fail "c9: the launch argv is missing the pinned stream-json shape: $argv_line" ;;
esac
case $argv_line in
  *--bare*) fail "c9: --bare must never appear in a launch argv (D-12)" ;;
esac
# The worker is launched THROUGH the environment-hardening wrapper (D-10,
# REQ-D1.1). The wrapper execs the CLI, so it never appears in the CLI's own
# argv — what it leaves is the environment. Without a resolvable planwright
# root the worker-settings auto-approve hook cannot find its own script, so the
# worker asks permission for commands the guard would have approved, which
# presents as a hung worker rather than a blocked one.
grep -qx 'ghost=false' "$rec/env" \
  || fail "c9: the launched CLI must inherit the ghost-text pin: $(cat "$rec/env" 2>/dev/null)"
root_line=$(grep '^plugin_root=' "$rec/env" | tail -n 1)
case ${root_line#plugin_root=} in
  /*) [ -f "${root_line#plugin_root=}/scripts/fleet-streamjson.sh" ] \
    || fail "c9: CLAUDE_PLUGIN_ROOT does not point at a planwright root: $root_line" ;;
  *) fail "c9: the launched CLI must inherit an absolute CLAUDE_PLUGIN_ROOT, got: $root_line" ;;
esac
# The permission-mode source is structural, not a caller's responsibility:
# Claude Code honors `defaultMode: "auto"` from the operator's own user
# settings, so a launch carrying no readable --settings fragment silently
# inherits it and fleet-dispatch-guard.sh refuses the argv (risk row 20).
case $argv_line in
  *"--settings "*worker-settings.json*) : ;;
  *) fail "c9: the launch argv must pin --settings <worker-settings fragment>: $argv_line" ;;
esac
# shellcheck disable=SC2086 # the recorded argv must re-split into the guard's argument vector
"$here/../scripts/fleet-dispatch-guard.sh" check-launch $argv_line >/dev/null 2>&1 \
  || fail "c9: the pinned launch argv must pass fleet-dispatch-guard check-launch"
# The session is named after the worker handle, which the relay's
# stream-json-persistent grammar owns, and the worker identity and inbound
# layer reach the worker's environment (fleet-messaging D-8, D-17, D-19).
case "$argv_line " in
  *" --name sjw9 "*) : ;;
  *) fail "c9: the launch argv must name the session after its handle: $argv_line" ;;
esac
"$here/../scripts/orchestrate-relay.sh" validate-handle stream-json-persistent sjw9 \
  || fail "c9: the derived name fails the stream-json-persistent grammar"
for want in handle=sjw9 scope=execution-backends:4 inbound=accept; do
  grep -qx "$want" "$rec/env" || fail "c9: the worker's environment lacks $want: $(cat "$rec/env")"
done
# A handle the stream-json-persistent grammar refuses names no session: the
# launch is refused before anything is spawned.
: >"$rec/argv"
senv "$home" "$rec" -- \
  launch "sjw9=x" execution-backends:4 --prompt-file "$tmp/prompt9" --foreground >/dev/null 2>"$tmp/c9name.err"
[ $? -eq 2 ] || fail "c9: a handle outside the session-name grammar must be refused (exit 2)"
[ ! -s "$rec/argv" ] || fail "c9: the refused name must never spawn the worker"
# A caller-supplied --name would override the session name the handle sets.
for nm in --name --name=other -n; do
  : >"$rec/argv"
  senv "$home" "$rec" -- \
    launch sjw9n execution-backends:4 --prompt-file "$tmp/prompt9" --foreground -- "$nm" other >/dev/null 2>&1
  [ $? -eq 2 ] || fail "c9: a caller-supplied '$nm' must be refused (exit 2)"
  [ ! -s "$rec/argv" ] || fail "c9: the refused '$nm' launch must never spawn the worker"
done
# A relaunch whose launch persisted no scope has no worker scope to export: it
# is refused, naming the missing variable, rather than launched unidentified.
: >"$rec/argv"
senv "$home" "$rec" -- \
  launch sjw9r --resume-session 11111111-2222-3333-4444-555555555555 --foreground >/dev/null 2>"$tmp/c9scope.err"
[ $? -eq 2 ] || fail "c9: a relaunch with no recorded scope must be refused (exit 2)"
grep -q PLANWRIGHT_WORKER_SCOPE "$tmp/c9scope.err" || fail "c9: the scope refusal must name the variable: $(cat "$tmp/c9scope.err")"
[ ! -s "$rec/argv" ] || fail "c9: the scope-less relaunch must never spawn the worker"
# shellcheck disable=SC2016 # matching the literal '$(touch' substring, not expanding it
grep -q '\$(touch PWNED-marker)' "$rec/stdin" \
  || fail "c9: the metacharacter prompt must reach the worker as literal data"
grep -q '\\t' "$rec/stdin" || fail "c9: tab should arrive JSON-escaped"
[ ! -e "PWNED-marker" ] && [ ! -e "$tmp/PWNED-marker" ] \
  || fail "c9: prompt text reached a shell (command substitution executed)"
# The posture refusal: a pinned fragment is not a pinned posture if a caller can
# append a flag that overrides it. Each of these either outranks the fragment's
# defaultMode or removes the allowlist from the approval path entirely.
for _flag in --permission-mode --permission-mode=auto --dangerously-skip-permissions; do
  : >"$rec/argv"
  senv "$home" "$rec" -- \
    launch "sjw9m$$" execution-backends:4 --prompt-file "$tmp/prompt9" --foreground -- "$_flag" \
    >/dev/null 2>&1
  [ $? -eq 2 ] || fail "c9: a caller-supplied '$_flag' must be refused (exit 2)"
  [ ! -s "$rec/argv" ] || fail "c9: the refused launch ('$_flag') must never spawn the worker"
done

# The structural refusal: a caller-supplied --bare never launches.
: >"$rec/argv"
senv "$home" "$rec" -- \
  launch sjw9b execution-backends:4 --prompt-file "$tmp/prompt9" --foreground -- --bare \
  >/dev/null 2>&1
[ $? -eq 2 ] || fail "c9: a caller-supplied --bare must be refused (exit 2)"
[ ! -s "$rec/argv" ] || fail "c9: the refused launch must never spawn the worker"
# The same structure for the mode source: a caller-supplied --settings (either
# spelling) would let a second fragment override the pinned one.
for sj_settings in "--settings" "--settings=$tmp/other.json"; do
  : >"$rec/argv"
  senv "$home" "$rec" -- \
    launch sjw9c execution-backends:4 --prompt-file "$tmp/prompt9" --foreground -- \
    "$sj_settings" "$tmp/other.json" >/dev/null 2>&1
  [ $? -eq 2 ] || fail "c9: a caller-supplied $sj_settings must be refused (exit 2)"
  [ ! -s "$rec/argv" ] || fail "c9: the refused --settings launch must never spawn the worker"
done
# Fail closed when the fragment cannot be read: a copy of scripts/ with no
# config/ sibling has no mode source, and must refuse rather than launch a
# worker that inherits the operator's permission mode.
mkdir -p "$tmp/nocfg"
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"
cp -R "$here/../scripts" "$tmp/nocfg/scripts"
stage_shell_bodies "$tmp/nocfg/scripts"
: >"$rec/argv"
env "${env_scrub[@]}" PLANWRIGHT_FLEET_STATE_DIR="$home" \
  PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" SHIM_RECORD_DIR="$rec" \
  /bin/sh "$tmp/nocfg/scripts/fleet-streamjson.sh" \
  launch sjw9d execution-backends:4 --prompt-file "$tmp/prompt9" --foreground \
  >/dev/null 2>"$tmp/nocfg.err"
[ $? -eq 7 ] || fail "c9: a missing worker-settings fragment must refuse the launch (exit 7)"
grep -q "worker-settings.json" "$tmp/nocfg.err" \
  || fail "c9: the fragment refusal must name the resolved path"
[ ! -s "$rec/argv" ] || fail "c9: the fragment-less launch must never spawn the worker"
# The same refusal through the planwright-root override: PLANWRIGHT_ROOT names a
# copy of the root whose worker profile cannot be read.
mkdir -p "$tmp/badroot/config" "$tmp/badroot/scripts"
cp "$here/../config/worker-settings.json" "$tmp/badroot/config/"
chmod 000 "$tmp/badroot/config/worker-settings.json"
if [ -r "$tmp/badroot/config/worker-settings.json" ]; then
  echo "skip: c9 unreadable profile: mode 000 does not make a file unreadable to this user"
else
  : >"$rec/argv"
  env "${env_scrub[@]}" PLANWRIGHT_FLEET_STATE_DIR="$home" PLANWRIGHT_ROOT="$tmp/badroot" \
    PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" SHIM_RECORD_DIR="$rec" \
    /bin/sh "$here/../scripts/fleet-streamjson.sh" \
    launch sjw9e execution-backends:4 --prompt-file "$tmp/prompt9" --foreground \
    >/dev/null 2>"$tmp/badroot.err"
  [ $? -eq 7 ] || fail "c9: an unreadable profile under PLANWRIGHT_ROOT must refuse the launch (exit 7)"
  grep -qF "$tmp/badroot/config/worker-settings.json" "$tmp/badroot.err" \
    || fail "c9: the unreadable-profile refusal must name the profile: $(cat "$tmp/badroot.err")"
  [ ! -s "$rec/argv" ] || fail "c9: the unreadable-profile launch must never spawn the worker"
fi
chmod 644 "$tmp/badroot/config/worker-settings.json"
echo "ok: c9 pinned non-bare launch shape with the settings pin, prompt-as-data, --bare and --settings refused, missing fragment fails closed (REQ-A1.9, D-12, D-19)"

# ---------------------------------------------------------------------------
# c9p (mission-control REQ-G1.1): --profile pins another shipped fragment by
#    kind, a recover relaunches under the recorded one, and anything else is
#    refused.
# ---------------------------------------------------------------------------
for kind in tower mission-control; do
  : >"$rec/argv"
  senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
    launch "sjw9p-$kind" mission-control:3 --prompt-file "$tmp/prompt9" --profile "$kind" --foreground \
    || fail "c9p: a --profile $kind launch exited non-zero"
  case $(cat "$rec/argv") in
    *"--settings "*"/config/$kind-settings.json"*) : ;;
    *) fail "c9p: a --profile $kind launch must pin $kind-settings.json: $(cat "$rec/argv")" ;;
  esac
  [ "$(cat "$home/streamjson/sjw9p-$kind/profile" 2>/dev/null)" = "$kind" ] \
    || fail "c9p: the launch must record the $kind profile for its recover"
done
: >"$rec/argv"
senv "$home" "$rec" -- \
  launch sjw9q mission-control:3 --prompt-file "$tmp/prompt9" --profile "$tmp/other.json" --foreground >/dev/null 2>&1
[ $? -eq 2 ] || fail "c9p: a --profile that is not a shipped kind must be refused (exit 2)"
[ ! -s "$rec/argv" ] || fail "c9p: the refused --profile launch must never spawn the worker"
mkdir -p "$home/streamjson/sjw9t"
printf 'mission-control:3\n' >"$home/streamjson/sjw9t/scope"
printf 'tower\n' >"$home/streamjson/sjw9t/profile"
: >"$rec/argv"
senv "$home" "$rec" SHIM_READ_FIRST=0 -- \
  launch sjw9t --resume-session "$sid" --foreground >/dev/null 2>&1
case $(cat "$rec/argv") in
  *"--settings "*"/config/tower-settings.json"*) : ;;
  *) fail "c9p: a relaunch must pin the recorded tower profile: $(cat "$rec/argv")" ;;
esac
printf 'bogus\n' >"$home/streamjson/sjw9t/profile"
: >"$rec/argv"
senv "$home" "$rec" SHIM_READ_FIRST=0 -- \
  launch sjw9t --resume-session "$sid" --foreground >/dev/null 2>&1
[ $? -eq 7 ] || fail "c9p: a relaunch with an unknown recorded profile must be refused (exit 7)"
[ ! -s "$rec/argv" ] || fail "c9p: the refused relaunch must never spawn the worker"
# Only a worker carries the worker identity.
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" PLANWRIGHT_WORKER_HANDLE=stale PLANWRIGHT_WORKER_LAUNCH_TOKEN=aaaaaaaaaaaaaaaa PLANWRIGHT_MC_TOKEN=callertoken-other -- \
  launch sjw9i mission-control:3 --prompt-file "$tmp/prompt9" --profile tower --foreground \
  || fail "c9p: the identity-case tower launch exited non-zero"
if ! grep -qx 'handle=<unset>' "$rec/env" || ! grep -qx 'scope=<unset>' "$rec/env"; then
  fail "c9p: a tower-profile session must carry no worker identity: $(cat "$rec/env")"
fi
grep -qx 'inbound=accept' "$rec/env" || fail "c9p: a tower-profile session must still accept inbound messages"
grep -qx 'launch_token=<unset>' "$rec/env" || fail "c9p: a tower-profile session must carry no worker launch token"
grep -qx 'mc_token=<unset>' "$rec/env" || fail "c9p: a tower-profile session must drop an inherited mission-control token"
[ "$(cat "$home/streamjson/sjw9i/profile")" = tower ] && [ ! -e "$home/streamjson/sjw9i/profile.tmp" ] \
  || fail "c9p: the profile record must be written whole, with no temporary left"
# A fresh mission-control launch holds a token only as the launcher's
# explicit argument: one inherited from the caller is dropped.
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" PLANWRIGHT_MC_TOKEN=callertoken-other -- \
  launch sjw9m mission-control:3 --prompt-file "$tmp/prompt9" --profile mission-control --foreground \
  || fail "c9p: the inherited-token mission-control launch exited non-zero"
grep -qx 'mc_token=<unset>' "$rec/env" \
  || fail "c9p: a mission-control launch must drop an inherited token: $(grep '^mc_token=' "$rec/env")"
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" PLANWRIGHT_MC_TOKEN=callertoken-other -- \
  launch sjw9n mission-control:3 --prompt-file "$tmp/prompt9" --profile mission-control --mc-token argtoken-own --foreground \
  || fail "c9p: the --mc-token mission-control launch exited non-zero"
grep -qx 'mc_token=argtoken-own' "$rec/env" \
  || fail "c9p: a mission-control launch must hold the --mc-token it was given: $(grep '^mc_token=' "$rec/env")"
: >"$rec/env"
senv "$home" "$rec" SHIM_EVENTS="$ev" -- \
  launch sjw9o mission-control:3 --prompt-file "$tmp/prompt9" --profile tower --mc-token argtoken-own --foreground \
  || fail "c9p: the --mc-token tower launch exited non-zero"
grep -qx 'mc_token=<unset>' "$rec/env" \
  || fail "c9p: a tower-profile launch must not take a --mc-token: $(grep '^mc_token=' "$rec/env")"
# A recover with no recorded profile: a worker's from before the record
# existed keeps the worker fragment, a mission-control launch's is refused.
mkdir -p "$home/streamjson/sjw9old"
printf 'mission-control:3\n' >"$home/streamjson/sjw9old/scope"
: >"$rec/argv"
senv "$home" "$rec" SHIM_READ_FIRST=0 -- launch sjw9old --resume-session "$sid" --foreground >/dev/null 2>&1
case $(cat "$rec/argv") in
  *"--settings "*"/config/worker-settings.json"*) : ;;
  *) fail "c9p: a recover with no record must keep the worker fragment: $(cat "$rec/argv")" ;;
esac
mkdir -p "$home/streamjson/mc-alpha-tower-0123456789"
printf 'mission-control:3\n' >"$home/streamjson/mc-alpha-tower-0123456789/scope"
: >"$rec/argv"
senv "$home" "$rec" SHIM_READ_FIRST=0 -- launch mc-alpha-tower-0123456789 --resume-session "$sid" --foreground >/dev/null 2>&1
[ $? -eq 7 ] || fail "c9p: a mission-control recover with no recorded profile must be refused (exit 7)"
[ ! -s "$rec/argv" ] || fail "c9p: the refused mission-control recover must never spawn"
# A mission-control recover holds its own row's token, never the caller's,
# and none at all when the row carries none.
mc='mc-beta-tower-0123456789'
mkdir -p "$home/streamjson/$mc" "$home/mission-control/sessions"
printf 'mission-control:3\n' >"$home/streamjson/$mc/scope"
printf 'mission-control\n' >"$home/streamjson/$mc/profile"
printf 'backend\tstream-json\ntoken\trowtoken-own\n' >"$home/mission-control/sessions/$mc"
: >"$rec/env"
senv "$home" "$rec" SHIM_READ_FIRST=0 PLANWRIGHT_MC_TOKEN=callertoken-other -- \
  launch "$mc" --resume-session "$sid" --foreground >/dev/null 2>&1
grep -qx 'mc_token=rowtoken-own' "$rec/env" \
  || fail "c9p: a mission-control recover must hold its own row's token, not the caller's: $(grep '^mc_token=' "$rec/env")"
printf 'backend\tstream-json\n' >"$home/mission-control/sessions/$mc"
: >"$rec/env"
senv "$home" "$rec" SHIM_READ_FIRST=0 PLANWRIGHT_MC_TOKEN=callertoken-other -- \
  launch "$mc" --resume-session "$sid" --foreground >/dev/null 2>&1
grep -qx 'mc_token=<unset>' "$rec/env" \
  || fail "c9p: a mission-control recover whose row has no token must hold none: $(grep '^mc_token=' "$rec/env")"
rm -f "$home/mission-control/sessions/$mc"
: >"$rec/env"
senv "$home" "$rec" SHIM_READ_FIRST=0 PLANWRIGHT_MC_TOKEN=callertoken-other -- \
  launch "$mc" --resume-session "$sid" --foreground >/dev/null 2>&1
grep -qx 'mc_token=<unset>' "$rec/env" \
  || fail "c9p: a mission-control recover with no registry row must hold no token: $(grep '^mc_token=' "$rec/env")"
# The preflight proves the worker guard, so only a worker launch needs it.
mkdir -p "$tmp/nowg"
cp -R "$here/../scripts" "$tmp/nowg/scripts"
stage_shell_bodies "$tmp/nowg/scripts"
cp -R "$here/../config" "$tmp/nowg/config"
rm -f "$tmp/nowg/scripts/worker-command-guard.sh"
for kind in worker tower; do
  : >"$rec/argv"
  env "${env_scrub[@]}" PLANWRIGHT_FLEET_STATE_DIR="$home" PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" \
    SHIM_RECORD_DIR="$rec" SHIM_EVENTS="$ev" /bin/sh "$tmp/nowg/scripts/fleet-streamjson.sh" \
    launch "sjw9g-$kind" mission-control:3 --prompt-file "$tmp/prompt9" --profile "$kind" --foreground >/dev/null 2>&1
  pf_rc=$?
  case $kind in
    worker) [ "$pf_rc" -eq 9 ] || fail "c9p: a worker launch with no worker guard must fail its preflight (exit 9), got $pf_rc" ;;
    tower) [ "$pf_rc" -eq 0 ] || fail "c9p: a tower launch must not run the worker-guard preflight, got $pf_rc" ;;
  esac
done
echo "ok: c9p --profile pins a shipped fragment by kind and a recover keeps it (mission-control REQ-G1.1)"

# ---------------------------------------------------------------------------
# c9s: the sandbox profile's launch hook. When scripts/sandbox-launch.sh admits
#     a worker or mission-control launch, the session's own process starts the
#     record broker as its child, then runs under the merged settings, with the broker's spool exported; when
#     it says the profile does not apply, the launch is unchanged and an
#     inherited spool is dropped; when it refuses, nothing starts. A tower
#     never asks.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/sbx/libexec" "$rec/sbx"
cp -R "$here/../scripts" "$tmp/sbx/scripts"
stage_shell_bodies "$tmp/sbx/scripts"
cp -R "$here/../config" "$tmp/sbx/config"
cat >"$tmp/sbx/scripts/sandbox-launch.sh" <<'EOF'
printf '%s\n' "$*" >"$SBX_REC/asked"
[ "$SBX_RC" = 0 ] || exit "$SBX_RC"
printf 'settings\t%s\n' "$SBX_REC/merged.json"
printf 'spool\t%s\n' "$SBX_REC/spool"
printf 'admitted\tsandbox\tstub\n'
EOF
cat >"$tmp/sbx/libexec/planwright" <<'EOF'
#!/bin/sh
printf '%s parent=%s\n' "$*" "$PPID" >"$SBX_REC/broker.tmp"
mv "$SBX_REC/broker.tmp" "$SBX_REC/broker"
[ "${SBX_BROKER_FAILS:-0}" = 1 ] && exit 1
mkdir -p "$3" && : >"$3/.ready"
EOF
chmod +x "$tmp/sbx/libexec/planwright"
sbx_launch() {
  rm -rf "$rec/sbx/asked" "$rec/sbx/broker" "$rec/sbx/spool"
  : >"$rec/argv"
  : >"$rec/env"
  sbx_rc=0
  env "${env_scrub[@]}" PLANWRIGHT_FLEET_STATE_DIR="$home" PLANWRIGHT_FLEET_SCRATCH_BASE="$tmp/scratch-base" \
    PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude" SHIM_RECORD_DIR="$rec" SHIM_EVENTS="$ev" SBX_REC="$rec/sbx" SBX_RC="$1" \
    PLANWRIGHT_RECORD_SPOOL="$tmp/inherited-spool" /bin/sh "$tmp/sbx/scripts/fleet-streamjson.sh" \
    launch "sjw9s-$2-$1" mission-control:3 --prompt-file "$tmp/prompt9" --profile "$2" --foreground \
    >"$tmp/sbx.out" 2>"$tmp/sbx.err" || sbx_rc=$?
}
for kind in worker mission-control; do
  sbx_launch 0 "$kind"
  [ "$sbx_rc" -eq 0 ] || fail "c9s: an admitted $kind launch failed ($sbx_rc): $(cat "$tmp/sbx.err")"
  grep -q -- "--kind $kind " "$rec/sbx/asked" || fail "c9s: the $kind launch asked as $(cat "$rec/sbx/asked")"
  poll_until --what "the $kind launch's record broker" -- test -s "$rec/sbx/broker" \
    || fail "c9s: an admitted $kind launch started no record broker"
  sbx_b=$(cat "$rec/sbx/broker")
  sbx_session=$(printf '%s\n' "$sbx_b" | sed -n 's/^record-broker --spool [^ ]* --worktree [^ ]* --scratch [^ ]* --session \([0-9][0-9]*\) parent=.*/\1/p')
  case $sbx_b in
    "record-broker --spool $rec/sbx/spool "*" parent=$sbx_session") ;;
    *) fail "c9s: an admitted $kind launch did not start the broker as the session's child: $sbx_b" ;;
  esac
  [ -n "$sbx_session" ] || fail "c9s: the broker names no session: $sbx_b"
  grep -q -- "--settings $rec/sbx/merged.json " "$rec/argv" \
    || fail "c9s: an admitted $kind launch kept its settings: $(cat "$rec/argv")"
  grep -qx "record_spool=$rec/sbx/spool" "$rec/env" \
    || fail "c9s: an admitted $kind launch did not export its spool: $(grep '^record_spool=' "$rec/env")"
done
sbx_launch 3 worker
[ "$sbx_rc" -eq 0 ] || fail "c9s: a launch the profile does not cover failed ($sbx_rc): $(cat "$tmp/sbx.err")"
[ -s "$rec/sbx/asked" ] || fail "c9s: a worker launch did not ask"
[ ! -e "$rec/sbx/broker" ] || fail "c9s: a launch the profile does not cover started a broker"
grep -q -- "--settings $rec/sbx/merged.json" "$rec/argv" && fail "c9s: a launch the profile does not cover took the merged settings"
grep -qx 'record_spool=<unset>' "$rec/env" \
  || fail "c9s: a launch the profile does not cover kept an inherited spool: $(grep '^record_spool=' "$rec/env")"
# A broker that does not start stops the session before it runs, saying so.
SBX_BROKER_FAILS=1
export SBX_BROKER_FAILS
sbx_launch 0 worker
unset SBX_BROKER_FAILS
[ ! -s "$rec/argv" ] || fail "c9s: the session ran with no record broker beside it"
grep -q 'record broker did not start' "$home/streamjson/sjw9s-worker-0/stderr.log" \
  || fail "c9s: a broker that did not start was not reported: $(cat "$home/streamjson/sjw9s-worker-0/stderr.log" 2>&1)"
sbx_launch 1 worker
[ "$sbx_rc" -eq 7 ] || fail "c9s: a refused launch must exit 7, got $sbx_rc"
[ ! -s "$rec/argv" ] || fail "c9s: a refused launch started the session"
grep -q 'sandbox profile' "$tmp/sbx.err" || fail "c9s: a refused launch did not say why: $(cat "$tmp/sbx.err")"
sbx_launch 0 tower
[ "$sbx_rc" -eq 0 ] || fail "c9s: a tower launch failed ($sbx_rc): $(cat "$tmp/sbx.err")"
[ ! -e "$rec/sbx/asked" ] || fail "c9s: a tower launch asked about the sandbox profile"
echo "ok: c9s a launch the sandbox profile admits starts beside the record broker; others are unchanged or refused"

# ---------------------------------------------------------------------------
# c39 (custom-spec-location REQ-E1.7): the spec-root hand-off. A worker whose
#     work repository keeps its spec root outside it (here a plain store) gets
#     that root as PLANWRIGHT_WORKER_SPEC_ROOT; a worker whose root is in its
#     own repository gets none, and an inherited value never stands. Every
#     inherited PLANWRIGHT_* variable is dropped, git's discovery and config
#     are pinned and HOME is left unset (senv strips it), since a host overlay
#     or config would hand the resolver a root of its own.
# ---------------------------------------------------------------------------
launch_c39() {
  (
    for _v in $(inherited_planwright_names); do
      unset "$_v"
    done
    export PLANWRIGHT_WORKER_SPEC_ROOT=/stale PLANWRIGHT_WORKER_SESSION_RECORD=/stale \
      GIT_CEILING_DIRECTORIES="$tmp" \
      GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    # The second worker gets the default base, what a worker really gets;
    # its final stop below removes its root. The first keeps the suite's.
    c39_base=$tmp/scratch-base
    [ "$1" != sjw39b ] || c39_base=''
    senv "$tmp/h39" "$tmp/r39" SHIM_EVENTS="$tmp/ev9" PLANWRIGHT_FLEET_SCRATCH_BASE="$c39_base" -- \
      launch "$1" execution-backends:4 --prompt-file "$tmp/prompt9" --cwd "$tmp/wt39" --foreground
  )
}
mkdir -p "$tmp/r39" "$tmp/store39" "$tmp/wt39/.claude"
git -c init.defaultBranch=main init -q "$tmp/wt39" || fail "c39: cannot create the work repository"
printf 'project: fixture\nlayout: 1\n' >"$tmp/store39/planwright-spec-root.yml"
printf 'spec_root: %s\n' "$tmp/store39" >"$tmp/wt39/.claude/planwright.local.yml"
launch_c39 sjw39 >/dev/null || fail "c39: launch exited non-zero"
store39=$(cd "$tmp/store39" && pwd -P)
got39=$(grep '^spec_root=' "$tmp/r39/env" | tail -n 1)
[ "${got39#spec_root=}" = "$store39" ] \
  || fail "c39: the worker got '${got39#spec_root=}' as PLANWRIGHT_WORKER_SPEC_ROOT, expected the store"
rm -f "$tmp/wt39/.claude/planwright.local.yml"
launch_c39 sjw39b >/dev/null || fail "c39: second launch exited non-zero"
got39=$(grep '^spec_root=' "$tmp/r39/env" | tail -n 1)
[ "${got39#spec_root=}" = "<unset>" ] \
  || fail "c39: an inherited PLANWRIGHT_WORKER_SPEC_ROOT reached a same-repo worker: '${got39#spec_root=}'"
echo "ok: c39 the worker gets the outside spec root, and an inherited one never stands (REQ-E1.7)"
# The session record its command guard reads (worker-permission-ergonomics
# REQ-G1.8): written for the worker's own directory, under the fleet home,
# and an inherited path never stands.
rec39=$(grep '^record=' "$tmp/r39/env" | tail -n 1)
rec39=${rec39#record=}
case $rec39 in
  "$(cd "$tmp/h39" 2>/dev/null && pwd -P)"/session-records/*.record) ;;
  *) fail "c39: the worker got '$rec39' as PLANWRIGHT_WORKER_SESSION_RECORD, expected a record under its fleet home" ;;
esac
grep -qx "worktree_root=$(cd "$tmp/wt39" && pwd -P)" "$rec39" 2>/dev/null \
  || fail "c39: the worker's session record does not name its worktree"
grep -qx "launch_backend=stream-json" "$rec39" 2>/dev/null \
  || fail "c39: the worker's session record does not name the stream-json backend"
echo "ok: c39 the worker gets a fresh session record, never an inherited one (REQ-G1.8)"
# The worker's scratch root (worker-permission-ergonomics REQ-G1.2): its
# TMPDIR, and only the worker's, is its own root, which its session record
# names; a recover keeps it, contents and all, and so does a stop, which a
# recover may follow. It is short and outside any .claude directory: Linux
# caps a Unix socket path at 108 bytes, and a path under ~/.claude reads as a
# settings path to the guards a worker's tests exercise.
tmp39=$(grep '^tmpdir=' "$tmp/r39/env" | tail -n 1)
root39=${tmp39#tmpdir=}
if [ ! -d "$root39" ] || ! grep -qx "scratch_root=$root39" "$rec39" 2>/dev/null; then
  fail "c39: the worker's TMPDIR '$root39' is not the scratch root its session record names"
fi
[ "${#root39}" -lt 60 ] || fail "c39: the worker's TMPDIR is ${#root39} characters long: $root39"
case $root39/ in
  */.claude/* | "$(cd "$tmp/h39" 2>/dev/null && pwd -P)"/*) fail "c39: the worker's TMPDIR lies under .claude or the fleet home: $root39" ;;
esac
if command -v python3 >/dev/null 2>&1; then
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.close()' \
    "$root39/rpc.sock" 2>/dev/null \
    || fail "c39: a Unix socket cannot be bound in the worker's TMPDIR $root39"
  rm -f "$root39/rpc.sock"
else
  echo "skip: c39 the socket bind needs python3"
fi
: >"$root39/kept"
recover39() {
  (
    for _v in $(inherited_planwright_names); do
      unset "$_v"
    done
    cd "$tmp/wt39" && senv "$tmp/h39" "$tmp/r39" GIT_CEILING_DIRECTORIES="$tmp" \
      GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 SHIM_EVENTS="$tmp/ev9" SHIM_READ_FIRST=0 -- \
      recover sjw39b --foreground
  ) >/dev/null 2>&1
}
n39=$(grep -c '^tmpdir=' "$tmp/r39/env")
recover39 || fail "c39: the recover exited non-zero"
tmp39=$(grep '^tmpdir=' "$tmp/r39/env" | tail -n 1)
[ "$(grep -c '^tmpdir=' "$tmp/r39/env")" -gt "$n39" ] && [ "${tmp39#tmpdir=}" = "$root39" ] \
  && [ -f "$root39/kept" ] \
  || fail "c39: the recovered worker's TMPDIR was '${tmp39#tmpdir=}', or it never ran, or the root lost its contents"
senv "$tmp/h39" "$tmp/r39" -- stop sjw39b --grace 2 >/dev/null 2>&1 || fail "c39: the stop exited non-zero"
[ -f "$root39/kept" ] || fail "c39: the stop removed the scratch root a recover may still need"
n39=$(grep -c '^tmpdir=' "$tmp/r39/env")
recover39 || fail "c39: the recover after the stop exited non-zero"
[ "$(grep -c '^tmpdir=' "$tmp/r39/env")" -gt "$n39" ] && [ -f "$root39/kept" ] \
  || fail "c39: the recover after a stop did not find the same root"
senv "$tmp/h39" "$tmp/r39" -- stop sjw39b --grace 2 --final >/dev/null 2>&1 || fail "c39: the final stop exited non-zero"
[ ! -e "$root39" ] && [ ! -e "$tmp/h39/streamjson/sjw39b/scratch-root" ] \
  || fail "c39: the final stop left the scratch root or its pointer behind"
! grep -rqxF "$root39" "$tmp/h39/scratch" 2>/dev/null \
  || fail "c39: the final stop left the fleet home's record of the scratch root"
echo "ok: c39 the worker's TMPDIR is its own short scratch root outside .claude, kept across a recover and a stop, removed by the final stop (REQ-G1.2)"
# The final close removes only a root the fleet home records, or one of the
# earlier layout's shapes, <fleet-home>/scratch/<hash> or <hash>/<hash>, and
# never through a symlink; a read-only directory the worker left does not stop
# the removal.
h39r=$(cd "$tmp/h39" && pwd -P)
mkdir -p "$tmp/u39" "$tmp/out39/keep" "$h39r/scratch/$(printf 'a%.0s' $(seq 40))/ro/deep"
chmod 500 "$h39r/scratch/$(printf 'a%.0s' $(seq 40))/ro"
ro39a=0
if hermetic_access_denied w "$h39r/scratch/$(printf 'a%.0s' $(seq 40))/ro"; then ro39a=1; fi
ln -s "$tmp/out39" "$h39r/scratch/$(printf 'b%.0s' $(seq 40))"
release39() {
  printf '%s\n' "$1" >"$tmp/u39/scratch-root"
  (
    script_dir=$here/../scripts
    # shellcheck source=scripts/fleet-stop-lib.sh
    . "$here/../scripts/fleet-stop-lib.sh"
    stop_scratch_root_release "$tmp/u39" "$tmp/h39"
  )
}
mkdir -m 700 "$tmp/base39"
base39=$(cd "$tmp/base39" && pwd -P)
make39() {
  PLANWRIGHT_FLEET_SCRATCH_BASE=$base39 /bin/sh "$here/../scripts/fleet-scratch.sh" make "$tmp/h39" "$1"
}
new39=$(make39 "$(printf 'a%.0s' $(seq 40))") || fail "c39: no recorded root to release"
mkdir -p "$new39/ro/deep" "$base39/0123456789abcdef/keep"
chmod 500 "$new39/ro"
ro39b=0
if hermetic_access_denied w "$new39/ro"; then ro39b=1; fi
! release39 "$base39/0123456789abcdef" && [ -d "$base39/0123456789abcdef/keep" ] \
  || fail "c39: the final close removed a root the fleet home does not record"
if [ "$ro39b" -eq 0 ]; then
  echo "skip: c39: the running user still writes $new39/ro under mode 500, so no read-only directory is held"
elif ! release39 "$new39" || [ -e "$new39" ] || [ -e "$tmp/u39/scratch-root" ] \
  || grep -rqxF "$new39" "$h39r/scratch"; then
  fail "c39: the final close did not remove a recorded root holding a read-only directory, and its record"
fi
for bad39 in "$tmp/out39" "$h39r/scratch/../../out39" "$h39r/scratch/$(printf 'g%.0s' $(seq 40))" \
  "$h39r/scratch/$(printf 'a%.0s' $(seq 39))" "$h39r/scratch/$(printf 'a%.0s' $(seq 40))/ro"; do
  ! release39 "$bad39" && [ -f "$tmp/u39/scratch-root" ] \
    || fail "c39: the final close accepted the pointer '$bad39'"
done
[ -d "$tmp/out39/keep" ] && [ -d "$h39r/scratch/$(printf 'a%.0s' $(seq 40))/ro/deep" ] \
  || fail "c39: a refused pointer removed something"
release39 "$h39r/scratch/$(printf 'b%.0s' $(seq 40))" >/dev/null 2>&1
[ -d "$tmp/out39/keep" ] || fail "c39: the final close followed a symlinked root out of the fleet home"
if [ "$ro39a" -eq 0 ]; then
  echo "skip: c39: the running user still writes the scratch root's ro directory under mode 500, so no read-only directory is held"
else
  release39 "$h39r/scratch/$(printf 'a%.0s' $(seq 40))" && [ ! -e "$h39r/scratch/$(printf 'a%.0s' $(seq 40))" ] \
    && [ ! -e "$tmp/u39/scratch-root" ] \
    || fail "c39: the final close did not remove a root holding a read-only directory"
fi
sess39="$h39r/scratch/$(printf 'c%.0s' $(seq 40))"
mkdir -p "$sess39/$(printf 'd%.0s' $(seq 40))/f" "$sess39/$(printf 'e%.0s' $(seq 40))/f"
release39 "$sess39/$(printf 'd%.0s' $(seq 40))" && [ ! -e "$sess39/$(printf 'd%.0s' $(seq 40))" ] \
  && [ -d "$sess39/$(printf 'e%.0s' $(seq 40))/f" ] \
  || fail "c39: a session's final close must remove its own root and leave its sibling's"
for bad39 in "$sess39/" "$sess39/$(printf 'e%.0s' $(seq 40))/f"; do
  ! release39 "$bad39" || fail "c39: the final close accepted the pointer '$bad39'"
done
[ -d "$sess39/$(printf 'e%.0s' $(seq 40))/f" ] || fail "c39: a refused session pointer removed something"
echo "ok: c39 the final close removes only a scratch root of the writer's shape, through no symlink (REQ-G1.2)"

assert_nothing_left_running

echo "all fleet-streamjson launch tests passed"
