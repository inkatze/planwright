#!/bin/bash
# Tests for scripts/sandbox-launch.sh — a worker or mission-control launch
# runs under the sandbox profile only when core_sandbox_launch is on and the
# core says the profile's switch covers it (core-rewrite Task 7.1's launch
# path, merged off).
#
# Each case stages a tree holding the script under test, a resolver stub
# answering the setting, and a core stub recording its arguments.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-sandbox-launch.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
# A mission-control session exports its tower id, which names the program;
# the cases set it themselves.
unset PLANWRIGHT_TOWER_ID

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-sandbox-launch.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT

tree="$tmp/tree"
mkdir -p "$tree/scripts" "$tree/libexec" "$tmp/wt" "$tmp/scratch" "$tmp/state"
cp "$REPO_ROOT/scripts/sandbox-launch.sh" "$tree/scripts/"
# The setting's value comes from SANDBOX_TEST_SETTING; unset reads off. The
# stub records what it was asked.
cat >"$tree/scripts/resolve-config-knob.sh" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$SANDBOX_TEST_KNOB_ARGS"
printf 'repo_root=%s\nlocal_config=%s\n' "${PLANWRIGHT_REPO_ROOT-<unset>}" "${PLANWRIGHT_LOCAL_CONFIG-<unset>}" >>"$SANDBOX_TEST_KNOB_ARGS"
printf 'moved=%s|%s|%s\n' "${PLANWRIGHT_CONFIG_DEFAULTS-<unset>}" "${PLANWRIGHT_ADOPTER_OVERLAY-<unset>}" "${CLAUDE_PLUGIN_DATA-<unset>}" >>"$SANDBOX_TEST_KNOB_ARGS"
printf 'located=%s|%s|%s|%s\n' "${CLAUDE_DIR-<unset>}" "${HOME-<unset>}" "${PLANWRIGHT_ROOT-<unset>}" "${CLAUDE_PLUGIN_ROOT-<unset>}" >>"$SANDBOX_TEST_KNOB_ARGS"
printf '%s\n' "${SANDBOX_TEST_SETTING:-off}"
EOF
export SANDBOX_TEST_KNOB_ARGS="$tmp/knob-args"
# The core records its arguments and exits SANDBOX_TEST_CORE, writing the
# --out file on 0.
cat >"$tree/libexec/planwright" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$SANDBOX_TEST_ARGS"
rc=${SANDBOX_TEST_CORE:-0}
if [ "$rc" = 0 ]; then
  while [ $# -gt 0 ]; do
    [ "$1" = --out ] && printf '{}\n' >"$2"
    shift
  done
  printf 'admitted\tsandbox\tthe session runs under the host'"'"'s sandbox\n'
fi
exit "$rc"
EOF
chmod +x "$tree/scripts/sandbox-launch.sh" "$tree/scripts/resolve-config-knob.sh" "$tree/libexec/planwright"
export SANDBOX_TEST_ARGS="$tmp/args"

run_l() {
  rc=0
  rm -f "$SANDBOX_TEST_ARGS"
  "$tree/scripts/sandbox-launch.sh" --kind "${KIND:-worker}" --worktree "$tmp/wt" --scratch "${SCRATCH-$tmp/scratch}" \
    --settings "$tmp/base.json" --state "$tmp/state" >"$tmp/out" 2>"$tmp/err" </dev/null || rc=$?
}

# As merged, the setting is off: no launch asks the core, and nothing is
# written.
unset SANDBOX_TEST_SETTING
PLANWRIGHT_LOCAL_CONFIG="$tmp/wt/.claude/planwright.local.yml" PLANWRIGHT_CONFIG_DEFAULTS="$tmp/wt/d.yml" \
  PLANWRIGHT_ADOPTER_OVERLAY="$tmp/wt/o" CLAUDE_PLUGIN_DATA="$tmp/wt/p" CLAUDE_DIR="$tmp/wt/c" \
  PLANWRIGHT_ROOT="$tmp/wt/r" CLAUDE_PLUGIN_ROOT="$tmp/wt/pr" run_l
# A worker writes its worktree's config files, so the setting is never read
# from them: the repository's layers are left out and no machine-local file
# a caller names is read.
grep -qx 'repo_root=none' "$SANDBOX_TEST_KNOB_ARGS" || fail "the setting was read with the worktree's layers: $(cat "$SANDBOX_TEST_KNOB_ARGS")"
grep -qx 'local_config=<unset>' "$SANDBOX_TEST_KNOB_ARGS" || fail "the setting was read with a named machine-local file: $(cat "$SANDBOX_TEST_KNOB_ARGS")"
# Nor from a default or an overlay an inherited variable points elsewhere.
grep -qx 'moved=<unset>|<unset>|<unset>' "$SANDBOX_TEST_KNOB_ARGS" || fail "the setting was read through a moved default or overlay: $(cat "$SANDBOX_TEST_KNOB_ARGS")"
# A copy outside a plugin cache locates no Claude directory: the overlay is
# found from no home, Claude directory or root the environment names.
grep -qx 'located=<unset>|<unset>|<unset>|<unset>' "$SANDBOX_TEST_KNOB_ARGS" || fail "the setting was read with an inherited location: $(cat "$SANDBOX_TEST_KNOB_ARGS")"
[ "$rc" = 3 ] || fail "setting off: exit $rc, want 3"
[ ! -e "$SANDBOX_TEST_ARGS" ] || fail "setting off: the core was asked"
[ ! -s "$tmp/out" ] || fail "setting off: printed $(cat "$tmp/out")"
echo "ok: with the setting off no launch asks the core"

# A copy installed in a plugin cache finds the overlay under the Claude
# directory it is installed in, whatever the environment names.
cached="$tmp/claude/plugins/cache/mkt/planwright/1.0"
mkdir -p "$cached"
cp -R "$tree/scripts" "$tree/libexec" "$cached/"
claude_phys=$(cd "$tmp/claude" && pwd -P)
rc=0
CLAUDE_DIR="$tmp/wt/c" "$cached/scripts/sandbox-launch.sh" --kind worker --worktree "$tmp/wt" --scratch "$tmp/scratch" \
  --settings "$tmp/base.json" --state "$tmp/state" >"$tmp/out" 2>"$tmp/err" </dev/null || rc=$?
[ "$rc" = 3 ] || fail "cached copy, setting off: exit $rc, want 3"
grep -qx "located=$claude_phys|<unset>|<unset>|<unset>" "$SANDBOX_TEST_KNOB_ARGS" \
  || fail "a cached copy did not locate its own Claude directory: $(cat "$SANDBOX_TEST_KNOB_ARGS")"
echo "ok: a cached copy reads the overlay under the Claude directory it is installed in"

# The script asks for core_sandbox_launch as an off/on enum, and the shipped
# default is off.
grep -qx -- core_sandbox_launch "$SANDBOX_TEST_KNOB_ARGS" || fail "knob: the key asked was not core_sandbox_launch: $(cat "$SANDBOX_TEST_KNOB_ARGS")"
grep -qx -- 'off on' "$SANDBOX_TEST_KNOB_ARGS" || fail "knob: the values asked were not off on"
grep -qx 'core_sandbox_launch: "off"' "$REPO_ROOT/config/defaults.yml" || fail "the shipped default of core_sandbox_launch is not off"
echo "ok: the setting asked is core_sandbox_launch, off as shipped"

export SANDBOX_TEST_SETTING=on

# On, with the profile's switch off for the launch, the launch runs as before.
SANDBOX_TEST_CORE=3 run_l
[ "$rc" = 3 ] || fail "switch off: exit $rc, want 3"
[ ! -e "$tmp/scratch/record-spool" ] || fail "switch off: a spool was made"
echo "ok: a launch the switch does not cover runs as before"

# On and covered: the merged settings and a fresh owner-only spool.
mkdir -p "$tmp/scratch/record-spool"
: >"$tmp/scratch/record-spool/stale.req"
PLANWRIGHT_TOWER_ID=mission-control:planwright SANDBOX_TEST_CORE=0 run_l
[ "$rc" = 0 ] || fail "covered: exit $rc: $(cat "$tmp/err")"
grep -qx "settings	$tmp/state/sandbox-settings.json" "$tmp/out" || fail "covered: no settings line in $(cat "$tmp/out")"
grep -qx "spool	$tmp/scratch/record-spool" "$tmp/out" || fail "covered: no spool line in $(cat "$tmp/out")"
grep -q '^admitted	sandbox	' "$tmp/out" || fail "covered: the admission is not passed on"
[ -d "$tmp/scratch/record-spool" ] && [ ! -e "$tmp/scratch/record-spool/stale.req" ] || fail "covered: the spool is not fresh"
case $(ls -ld "$tmp/scratch/record-spool") in drwx------*) ;; *) fail "covered: the spool is not owner-only" ;; esac
grep -qx -- planwright "$SANDBOX_TEST_ARGS" || fail "covered: the program was not passed: $(cat "$SANDBOX_TEST_ARGS")"
grep -qx -- worker "$SANDBOX_TEST_ARGS" || fail "covered: the kind was not passed"
echo "ok: a covered launch gets the merged settings and a fresh spool"

# Asked about a session that still runs: the same answer, its spool untouched,
# whatever the core says.
mkdir -p "$tmp/aside"
: >"$tmp/scratch/record-spool/live.req"
for core in 0 3 1; do
  rc=0
  SANDBOX_TEST_CORE=$core "$tree/scripts/sandbox-launch.sh" --kind worker --worktree "$tmp/wt" --scratch "$tmp/scratch" \
    --settings "$tmp/base.json" --state "$tmp/aside" --probe yes >"$tmp/out" 2>"$tmp/err" </dev/null || rc=$?
  [ "$rc" = "$core" ] || fail "probe: exit $rc with the core at $core: $(cat "$tmp/err")"
  [ -e "$tmp/scratch/record-spool/live.req" ] || fail "probe: the live session's spool was touched with the core at $core"
  [ "$core" != 0 ] || grep -qx "settings	$tmp/aside/sandbox-settings.json" "$tmp/out" || fail "probe: no settings line in $(cat "$tmp/out")"
done
rm -f "$tmp/scratch/record-spool/live.req"
echo "ok: a probe answers as the launch would and leaves the spool alone"

# A launch no mission control made names no program.
SANDBOX_TEST_CORE=0 run_l
[ "$rc" = 0 ] || fail "no program: exit $rc"
awk 'p { print; exit } $0 == "--program" { p = 1 }' "$SANDBOX_TEST_ARGS" | grep -qx '' || fail "no program: one was passed"
echo "ok: a launch outside mission control names no program"

# A refusal by the core refuses the launch, and leaves no spool.
rm -rf "$tmp/scratch/record-spool"
SANDBOX_TEST_CORE=1 run_l
[ "$rc" = 1 ] || fail "refused: exit $rc, want 1"
[ ! -e "$tmp/scratch/record-spool" ] || fail "refused: a spool was made"
echo "ok: a launch the core refuses is refused"

# On with no scratch root, the profile has nowhere to put the session's
# temporary files: refused before the core is asked.
SCRATCH='' SANDBOX_TEST_CORE=0 run_l
[ "$rc" = 1 ] || fail "no scratch: exit $rc, want 1"
[ ! -e "$SANDBOX_TEST_ARGS" ] || fail "no scratch: the core was asked"
echo "ok: a launch with no scratch is refused"

# A spool that cannot be made refuses the launch before the core is asked,
# so no admission is logged for a session that never ran.
mkdir -p "$tmp/rscratch"
: >"$tmp/rscratch/record-spool.blocker"
chmod 500 "$tmp/rscratch"
if hermetic_access_denied w "$tmp/rscratch"; then
  SCRATCH="$tmp/rscratch" SANDBOX_TEST_CORE=0 run_l
  chmod 700 "$tmp/rscratch"
  [ "$rc" = 1 ] || fail "no spool: exit $rc, want 1"
  [ ! -e "$SANDBOX_TEST_ARGS" ] || fail "no spool: the core was asked"
  echo "ok: a launch whose spool cannot be made is refused before the core is asked"
else
  chmod 700 "$tmp/rscratch"
  echo "skip: unmakeable spool: the running user still writes $tmp/rscratch under mode 500"
fi

# A tower is never put under the profile.
KIND=tower run_l
[ "$rc" = 2 ] || fail "tower: exit $rc, want usage"
echo "ok: a tower's launch is a usage error"

echo "all sandbox-launch tests passed"
