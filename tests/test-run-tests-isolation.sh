#!/bin/bash
# Tests for what scripts/run-tests.sh keeps a test file from reaching: the
# caller's fleet home and claude dir, its exported variables, and the real
# claude CLI. Also a scratch directory that breaks mid-run. The runner's
# verdicts and report are in tests/test-run-tests.sh.
set -u
unset CDPATH
# shellcheck source=tests/lib/run-tests-fixture.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/run-tests-fixture.sh"

# 20. Fleet-home isolation: a file that writes fleet state into the home it
#     inherited fails the run by name, and the caller's real home (here a
#     stand-in) is never reached, through the override, plugin-data or
#     writer arm, the writer arm unset included. A file that pins a home of
#     its own passes. The stand-ins are exported for the whole block so a
#     regressed runner writes them, never the home this suite itself
#     inherited.
export PLANWRIGHT_FLEET_STATE_DIR="$tmp/operator-fleet"
export CLAUDE_PLUGIN_DATA="$tmp/operator-data"
mkdir -p "$tmp/leak-override" "$tmp/leak-plugin" "$tmp/leak-marker" "$tmp/leak-ledger" "$tmp/leak-link" "$tmp/leak-writer" "$tmp/leak-plugin-other" "$tmp/leak-writer-other" "$tmp/unset-arms" "$tmp/read-home" "$tmp/leak-home" "$tmp/pinned"
cat >"$tmp/leak-override/test-leaky.sh" <<'EOF'
#!/bin/bash
mkdir -p "$PLANWRIGHT_FLEET_STATE_DIR"
printf 'leaked\n' >>"$PLANWRIGHT_FLEET_STATE_DIR/registry"
EOF
cat >"$tmp/leak-plugin/test-leaky.sh" <<'EOF'
#!/bin/bash
mkdir -p "$CLAUDE_PLUGIN_DATA/fleet"
printf 'leaked\n' >>"$CLAUDE_PLUGIN_DATA/fleet/registry"
EOF
cat >"$tmp/leak-marker/test-leaky.sh" <<'EOF'
#!/bin/bash
mkdir -p "$PLANWRIGHT_FLEET_STATE_DIR/dispatch-markers"
printf 'm\n' >"$PLANWRIGHT_FLEET_STATE_DIR/dispatch-markers/w"
EOF
cat >"$tmp/leak-ledger/test-leaky.sh" <<'EOF'
#!/bin/bash
mkdir -p "$PLANWRIGHT_FLEET_STATE_DIR/allocation"
printf 'row\n' >"$PLANWRIGHT_FLEET_STATE_DIR/allocation/offload.tsv"
EOF
cat >"$tmp/leak-link/test-leaky.sh" <<'EOF'
#!/bin/bash
mkdir -p "${PLANWRIGHT_FLEET_STATE_DIR%/*}"
ln -s /nonexistent-fleet-home "$PLANWRIGHT_FLEET_STATE_DIR"
EOF
cat >"$tmp/leak-writer/test-leaky.sh" <<'EOF'
#!/bin/bash
mkdir -p "$CLAUDE_DIR/planwright/planwright/fleet"
printf 'leaked\n' >>"$CLAUDE_DIR/planwright/planwright/fleet/registry"
EOF
cat >"$tmp/leak-plugin-other/test-leaky.sh" <<'EOF'
#!/bin/bash
mkdir -p "$CLAUDE_PLUGIN_DATA/other-state"
printf 'x\n' >"$CLAUDE_PLUGIN_DATA/other-state/f"
EOF
cat >"$tmp/leak-writer-other/test-leaky.sh" <<'EOF'
#!/bin/bash
mkdir -p "$CLAUDE_DIR"
printf '{}\n' >"$CLAUDE_DIR/settings.json"
EOF
cat >"$tmp/unset-arms/test-unset.sh" <<'EOF'
#!/bin/bash
[ -z "${CLAUDE_PLUGIN_DATA+set}" ] && [ -n "${CLAUDE_DIR:-}" ]
EOF
# The two below reach the claude dir the way the scripts under test do: the
# variable, else the home's.
cat >"$tmp/read-home/test-reads.sh" <<'EOF'
#!/bin/bash
[ ! -e "${CLAUDE_DIR:-$HOME/.claude}/plugins/data/planwright-planwright/planwright.local.yml" ]
EOF
cat >"$tmp/leak-home/test-leaky.sh" <<'EOF'
#!/bin/bash
mkdir -p "${CLAUDE_DIR:-$HOME/.claude}/planwright"
printf 'leaked\n' >"${CLAUDE_DIR:-$HOME/.claude}/planwright/plugin.json"
EOF
cat >"$tmp/pinned/test-pinned.sh" <<'EOF'
#!/bin/bash
own=$(mktemp -d) || exit 1
trap 'rm -rf "$own"' EXIT
PLANWRIGHT_FLEET_STATE_DIR="$own/fleet"
mkdir -p "$PLANWRIGHT_FLEET_STATE_DIR"
printf 'mine\n' >>"$PLANWRIGHT_FLEET_STATE_DIR/registry"
EOF
out="$(/bin/bash "$RUNNER" "$tmp/leak-override" 2>&1)"
assert "a registry write to the inherited fleet home fails the run" 1 $?
assert_contains "the leaking file is named" "test-leaky.sh" "$out"
assert_contains "the failure says what leaked" "fleet home" "$out"
if [ -e "$tmp/operator-fleet" ]; then
  echo "FAIL: the inherited fleet home was written through the override" >&2
  failures=$((failures + 1))
else
  echo "ok: the inherited fleet home is untouched (override arm)"
fi
out="$(env -u PLANWRIGHT_FLEET_STATE_DIR /bin/bash "$RUNNER" "$tmp/leak-plugin" 2>&1)"
assert "a registry write through the plugin-data arm fails the run" 1 $?
if [ -e "$tmp/operator-data" ]; then
  echo "FAIL: the inherited plugin data was written through the plugin-data arm" >&2
  failures=$((failures + 1))
else
  echo "ok: the inherited fleet home is untouched (plugin-data arm)"
fi
out="$(env -u PLANWRIGHT_FLEET_STATE_DIR -u CLAUDE_PLUGIN_DATA CLAUDE_DIR="$tmp/operator-claude" \
  /bin/bash "$RUNNER" "$tmp/leak-writer" 2>&1)"
assert "a registry write through the writer arm fails the run" 1 $?
if [ -e "$tmp/operator-claude" ]; then
  echo "FAIL: the inherited claude dir was written through the writer arm" >&2
  failures=$((failures + 1))
else
  echo "ok: the inherited fleet home is untouched (writer arm)"
fi
# The check covers each redirected arm whole, not the leaves the resolver
# happens to derive under it today, so a renamed leaf cannot quietly let a
# write through.
out="$(env -u PLANWRIGHT_FLEET_STATE_DIR /bin/bash "$RUNNER" "$tmp/leak-plugin-other" 2>&1)"
assert "a write anywhere under the redirected plugin-data arm fails the run" 1 $?
out="$(env -u PLANWRIGHT_FLEET_STATE_DIR -u CLAUDE_PLUGIN_DATA CLAUDE_DIR="$tmp/operator-claude" \
  /bin/bash "$RUNNER" "$tmp/leak-writer-other" 2>&1)"
assert "a write anywhere under the redirected writer arm fails the run" 1 $?
out="$(/bin/bash "$RUNNER" "$tmp/leak-marker" 2>&1)"
assert "a dispatch-marker write to the inherited fleet home fails the run" 1 $?
out="$(/bin/bash "$RUNNER" "$tmp/leak-ledger" 2>&1)"
assert "an allocation-ledger write to the inherited fleet home fails the run" 1 $?
out="$(/bin/bash "$RUNNER" "$tmp/leak-link" 2>&1)"
assert "a dangling link left at the inherited fleet home fails the run" 1 $?
out="$(env -u CLAUDE_PLUGIN_DATA -u CLAUDE_DIR /bin/bash "$RUNNER" "$tmp/unset-arms" 2>&1)"
assert "an unset plugin-data arm stays unset for the file and an unset writer arm is pinned" 0 $?
# With the writer arm unset the claude dir falls back to the caller's home,
# where the operator's installed plugins and overlays live.
mkdir -p "$tmp/operator-home/.claude/plugins/data/planwright-planwright"
printf 'fleet_max_parallel_units: 99\n' >"$tmp/operator-home/.claude/plugins/data/planwright-planwright/planwright.local.yml"
out="$(env -u CLAUDE_PLUGIN_DATA -u CLAUDE_DIR HOME="$tmp/operator-home" /bin/bash "$RUNNER" "$tmp/read-home" 2>&1)"
assert "with the writer arm unset a file cannot read the overlay under the caller's home" 0 $?
out="$(env -u CLAUDE_PLUGIN_DATA -u CLAUDE_DIR HOME="$tmp/operator-home" /bin/bash "$RUNNER" "$tmp/leak-home" 2>&1)"
assert "with the writer arm unset a write to the claude dir fails the run" 1 $?
if [ -e "$tmp/operator-home/.claude/planwright" ]; then
  echo "FAIL: the caller's claude dir was written with the writer arm unset" >&2
  failures=$((failures + 1))
else
  echo "ok: the caller's claude dir is untouched (writer arm unset)"
fi
out="$(/bin/bash "$RUNNER" "$tmp/pinned" 2>&1)"
assert "a file that pins its own fleet home passes" 0 $?

# 21. The cleared variables the clearing library lists are unset for every
#     file, and PLANWRIGHT_TEST_PIN_ENV=0 hands the caller's values through
#     untouched, every arm included, so the perturbed run's decoys reach the
#     suites. Each listed cleared variable is checked, read from the library.
mkdir -p "$tmp/cleared" "$tmp/unpinned"
# shellcheck disable=SC2016
cleared=$(_hermetic_env_defer=1 /bin/bash -c '. "$1/tests/lib/hermetic-env.sh"; printf "%s " $hermetic_env_cleared' _ "$REPO_ROOT")
case $cleared in
  *[A-Z]*) ;;
  *) assert "the library yields its cleared variables" 0 1 ;;
esac
# shellcheck disable=SC2016
armed=$(_hermetic_env_defer=1 /bin/bash -c '. "$1/tests/lib/hermetic-env.sh"; printf "%s " $hermetic_env_armed' _ "$REPO_ROOT")
# An armed variable holds the runner's own core release, never the caller's.
{
  printf '#!/bin/bash\nfor v in %s; do\n' "$cleared"
  # shellcheck disable=SC2016 # the generated file expands these, not this one
  printf '  case " %s " in *" $v "*) eval "[ \\"\\${$v-}\\" != /decoy ]" || { printf "inherited %%s\\n" "$v"; exit 1; }; continue ;; esac\n' "$armed"
  # shellcheck disable=SC2016 # the generated file expands these, not this one
  printf '  eval "[ -z \\"\\${$v+set}\\" ]" || { printf "inherited %%s\\n" "$v"; exit 1; }\ndone\n'
} >"$tmp/cleared/test-cleared.sh"
decoys=""
for v in $cleared; do decoys="$decoys $v=/decoy"; done
# shellcheck disable=SC2086
out="$(env $decoys /bin/bash "$RUNNER" "$tmp/cleared" 2>&1)"
assert "every cleared variable reaches a file unset" 0 $?
cat >"$tmp/unpinned/test-unpinned.sh" <<EOF
#!/bin/bash
[ "\$PLANWRIGHT_ROOT" = /decoy ] && [ "\$PLANWRIGHT_FLEET_STATE_DIR" = "$tmp/operator-fleet" ] \\
  && [ "\$CLAUDE_PLUGIN_DATA" = "$tmp/operator-data" ] && [ "\$CLAUDE_DIR" = "$tmp/operator-claude" ] \\
  && [ -z "\${PLANWRIGHT_TEST_PIN_ENV+set}" ]
EOF
out="$(PLANWRIGHT_ROOT=/decoy CLAUDE_DIR="$tmp/operator-claude" PLANWRIGHT_TEST_PIN_ENV=0 /bin/bash "$RUNNER" "$tmp/unpinned" 2>&1)"
assert "PLANWRIGHT_TEST_PIN_ENV=0 hands the caller's values through untouched, but not the switch itself" 0 $?
out="$(PLANWRIGHT_ROOT=/decoy /bin/bash "$RUNNER" "$tmp/unpinned" 2>&1)"
assert "without the switch the same file sees the pinned values" 1 $?
unset PLANWRIGHT_FLEET_STATE_DIR CLAUDE_PLUGIN_DATA

# 21. REQ-D1.3: a scratch directory that breaks mid-run is an environment
#     error (exit 2, the cause named), never a failure recorded against a
#     test file. The fixture breaks the runner's own log dir from inside a
#     test file. The pooled runs hold one ticket between two jobs, so a
#     worker is still waiting for it when the directory breaks.
mkdir -p "$tmp/scratch-gone" "$tmp/scratch-ro" "$tmp/scratch-nx"
cat >"$tmp/scratch-gone/test-a-break.sh" <<'EOF'
#!/bin/bash
# Renamed first: a plain rm -rf races the siblings still writing there.
mv "${PLANWRIGHT_TEST_LOG_DIR:?}" "$PLANWRIGHT_TEST_LOG_DIR.gone"
rm -rf "$PLANWRIGHT_TEST_LOG_DIR.gone"
EOF
cat >"$tmp/scratch-ro/test-a-break.sh" <<'EOF'
#!/bin/bash
chmod a-w "${PLANWRIGHT_TEST_LOG_DIR:?}"
EOF
cat >"$tmp/scratch-nx/test-a-break.sh" <<'EOF'
#!/bin/bash
chmod a-x "${PLANWRIGHT_TEST_LOG_DIR:?}"
EOF
# Several siblings, so the concurrent runs reliably have one between its
# directory check and its log redirect when the break lands.
for d in scratch-gone scratch-ro scratch-nx; do
  for s in b c d e f g; do
    printf '#!/bin/bash\n' >"$tmp/$d/test-$s-other.sh"
  done
done
scratch_case() { # <label> <suite> <cause> [env assignment...]
  sc_label="$1" sc_suite="$2" sc_cause="$3"
  shift 3
  rm -rf "$tmp/scratch-tmp"
  mkdir -p "$tmp/scratch-tmp"
  out="$(env "$@" TMPDIR="$tmp/scratch-tmp" PLANWRIGHT_TEST_DURATIONS= \
    PLANWRIGHT_TEST_TIMING_REPORT="$tmp/$sc_suite.report.tsv" \
    /bin/bash "$RUNNER" "$tmp/$sc_suite" 2>&1)"
  assert "$sc_label: exits 2" 2 $?
  assert_contains "$sc_label: names the scratch directory" "scratch directory" "$out"
  assert_contains "$sc_label: names the cause" "$sc_cause" "$out"
  assert_not_contains "$sc_label: no test file recorded as failed" "FAIL" "$out"
  # A file started on the broken directory fails its log redirect out loud.
  assert_not_contains "$sc_label: no file started after the break" ".log:" "$out"
  if [ -n "$(ls -A "$tmp/scratch-tmp")" ]; then
    echo "FAIL: $sc_label: the runner left its scratch directory behind" >&2
    failures=$((failures + 1))
    chmod -R u+rwx "$tmp/scratch-tmp"
  else
    echo "ok: $sc_label: the scratch directory was cleaned up"
  fi
}
scratch_cases() { # <label> <suite> <cause>
  scratch_case "pooled: $1" "$2" "$3" -u PLANWRIGHT_TEST_IN_POOLED_FILE \
    PLANWRIGHT_TEST_SLOT_DIR="$tmp/scratch-pool" PLANWRIGHT_TEST_SLOTS=1 PLANWRIGHT_TEST_JOBS=2
  scratch_case "unpooled: $1" "$2" "$3" PLANWRIGHT_TEST_IN_POOLED_FILE=1
  scratch_case "serial: $1" "$2" "$3" PLANWRIGHT_TEST_IN_POOLED_FILE=1 PLANWRIGHT_TEST_FORCE_SERIAL=1
}
scratch_cases "scratch removed mid-run" scratch-gone "is gone"
# Root writes through any mode bits, so neither permission case can be staged.
if [ "$(id -u)" -ne 0 ]; then
  scratch_cases "scratch unwritable mid-run" scratch-ro "is not writable"
  scratch_cases "scratch unsearchable mid-run" scratch-nx "is not searchable"
else
  echo "ok: scratch unwritable and unsearchable mid-run (skipped under root)"
fi
# 22. A runner that cannot load the clearing library, or cannot pin a listed
#     variable, runs nothing and fails the file once, never against whatever
#     the caller exported.
mkdir -p "$tmp/rt-nolib/scripts" "$tmp/rt-noarm/scripts" "$tmp/rt-noarm/tests/lib"
cp "$RUNNER" "$tmp/rt-nolib/scripts/run-tests.sh"
cp "$RUNNER" "$tmp/rt-noarm/scripts/run-tests.sh"
{
  cat "$REPO_ROOT/tests/lib/hermetic-env.sh"
  # shellcheck disable=SC2016 # the line is for the generated library
  printf '%s\n' 'hermetic_env_pinned="$hermetic_env_pinned NO_ARM_VAR"'
} >"$tmp/rt-noarm/tests/lib/hermetic-env.sh"
out="$(/bin/bash "$tmp/rt-nolib/scripts/run-tests.sh" "$tmp/pass" 2>&1)"
assert "a runner without the clearing library fails the run" 1 $?
assert_contains "the missing library is named" "could not load tests/lib/hermetic-env.sh" "$out"
assert_contains "each file fails once, with no timing hole on top" "2 of 2 test file" "$out"
assert_not_contains "a refused file reports no timing hole" "no timing entry" "$out"
out="$(PLANWRIGHT_TEST_TIMING_REPORT="$tmp/noarm-report.tsv" /bin/bash "$tmp/rt-noarm/scripts/run-tests.sh" "$tmp/pass" 2>&1)"
assert "a pinned variable with no arm fails the run" 1 $?
if grep -q "^file	test-alpha.sh	" "$tmp/noarm-report.tsv" 2>/dev/null; then
  assert "a file the runner never ran has no timing row" 0 1
else
  assert "a file the runner never ran has no timing row" 0 0
fi
assert_contains "the unpinnable list is named" "could not pin the fleet home" "$out"
assert_not_contains "a file the runner never ran is not blamed for a fleet-home write" "wrote into the fleet home" "$out"
assert_contains "an unpinnable file fails once" "2 of 2 test file" "$out"

# 23. A file never reaches the real claude CLI: the runner refuses it and
#     fails the file, a stub of the file's own still answers, and only an
#     explicit PLANWRIGHT_TEST_REAL_CLAUDE=1 passes through to the real one,
#     past every runner's guard. The refusing file hides the guard's own
#     stderr, so the failure line can only be the runner's.
mkdir -p "$tmp/realbin" "$tmp/calls-claude" "$tmp/own-stub" "$tmp/opts-in"
cat >"$tmp/realbin/claude" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$tmp/real-claude-ran"
EOF
chmod +x "$tmp/realbin/claude"
cat >"$tmp/calls-claude/test-calls.sh" <<'EOF'
#!/bin/bash
claude -p --resume fixture-session 2>/dev/null
exit 0
EOF
cat >"$tmp/own-stub/test-stubbed.sh" <<'EOF'
#!/bin/bash
own=$(mktemp -d) || exit 1
trap 'rm -rf "$own"' EXIT
printf '#!/bin/sh\necho stub\n' >"$own/claude"
chmod +x "$own/claude"
[ "$(PATH="$own:$PATH" claude -p)" = stub ]
EOF
cat >"$tmp/opts-in/test-live.sh" <<'EOF'
#!/bin/bash
PLANWRIGHT_TEST_REAL_CLAUDE=1 claude --version
EOF
out="$(PATH="$tmp/realbin:$PATH" /bin/bash "$RUNNER" "$tmp/calls-claude" 2>&1)"
assert "a file that runs the real claude CLI fails the run" 1 $?
assert_contains "the failure names the file" "test-calls.sh" "$out"
assert_contains "the failure says the real claude CLI was refused" "refused the real claude CLI" "$out"
if [ -e "$tmp/real-claude-ran" ]; then
  echo "FAIL: the real claude CLI ran under the runner" >&2
  failures=$((failures + 1))
else
  echo "ok: the real claude CLI never ran"
fi
out="$(PATH="$tmp/realbin:$PATH" PLANWRIGHT_TEST_REAL_CLAUDE=1 /bin/bash "$RUNNER" "$tmp/calls-claude" 2>&1)"
assert "an opt-in the caller exported reaches no file" 1 $?
if [ -e "$tmp/real-claude-ran" ]; then
  echo "FAIL: an exported opt-in let the real claude CLI run" >&2
  failures=$((failures + 1))
else
  echo "ok: an exported opt-in never reaches the real claude CLI"
fi
out="$(PATH="$tmp/realbin:$PATH" /bin/bash "$RUNNER" "$tmp/own-stub" 2>&1)"
assert "a file whose own stub is first on PATH passes" 0 $?
mkdir -p "$tmp/outer.claude-guard"
printf '#!/bin/sh\nexit 9\n' >"$tmp/outer.claude-guard/claude"
chmod +x "$tmp/outer.claude-guard/claude"
out="$(PATH="$tmp/outer.claude-guard:$tmp/realbin:$PATH" /bin/bash "$RUNNER" "$tmp/opts-in" 2>&1)"
assert "a file that opts in explicitly reaches the real claude CLI, past an outer run's guard" 0 $?
assert_contains "the opt-in passed the real CLI its arguments" "--version" "$(cat "$tmp/real-claude-ran" 2>&1)"
# A guard the runner cannot write leaves the file unrun, its line naming why.
mkdir -p "$tmp/guard-blocked" "$tmp/guard-blocked-log"
printf '#!/bin/bash\necho blocked-file-ran\n' >"$tmp/guard-blocked/test-blocked.sh"
: >"$tmp/guard-blocked-log/test-blocked.sh.claude-guard"
PLANWRIGHT_TEST_LOG_DIR="$tmp/guard-blocked-log" /bin/bash "$RUNNER" --run-one "$tmp/guard-blocked/test-blocked.sh" >"$tmp/guard-blocked.out" 2>&1
gb_log=$(cat "$tmp/guard-blocked-log/test-blocked.sh.log" 2>&1)
assert_contains "an unwritable guard is named with its cause" "could not write the claude guard for test-blocked.sh (" "$gb_log"
assert_contains "the cause is the guard write's own error" "File exists" "$gb_log"
assert_not_contains "a file whose guard could not be written never runs" "blocked-file-ran" "$gb_log"
if [ -e "$tmp/guard-blocked-log/test-blocked.sh.norun" ] && [ -e "$tmp/guard-blocked-log/test-blocked.sh.fail" ]; then
  echo "ok: the unrun file is marked not run and failed"
else
  echo "FAIL: the unrun file lacks its norun and fail markers" >&2
  failures=$((failures + 1))
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all run-tests isolation tests passed"
