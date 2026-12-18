#!/bin/bash
# Tests for scripts/run-tests.sh — the bounded-parallel shell-test runner
# behind `mise run test`. The runner must divide suite wall-clock by the
# core count without weakening the gate: any single failing file still
# fails the run, is named, and has its captured output printed at the end
# (no interleaved garbage, no silently skipped siblings).
set -u
unset CDPATH
# Knobs an outer run may carry: a nested run below that inherited one would
# write its report, order its queue or size itself by the outer setting.
unset PLANWRIGHT_TEST_TIMING_REPORT PLANWRIGHT_TEST_DURATIONS PLANWRIGHT_TEST_JOBS \
  PLANWRIGHT_TEST_SLOTS PLANWRIGHT_TEST_FORCE_SERIAL PLANWRIGHT_TEST_PIN_ENV

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUNNER="$REPO_ROOT/scripts/run-tests.sh"

failures=0
assert() {
  if [ "$2" -eq "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected exit $2, got $3)" >&2
    failures=$((failures + 1))
  fi
}
assert_contains() {
  case "$3" in
    *"$2"*) echo "ok: $1" ;;
    *)
      echo "FAIL: $1 (missing '$2' in output; got: $3)" >&2
      failures=$((failures + 1))
      ;;
  esac
}
assert_not_contains() {
  case "$3" in
    *"$2"*)
      echo "FAIL: $1 (unexpected '$2' in output; got: $3)" >&2
      failures=$((failures + 1))
      ;;
    *) echo "ok: $1" ;;
  esac
}

if [ ! -f "$RUNNER" ]; then
  echo "FAIL: runner script missing at $RUNNER" >&2
  exit 1
fi

tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT
# Run standalone, these runs would otherwise queue on the machine's real pool
# (under the suite they carry the nested mark and run unpooled anyway).
export PLANWRIGHT_TEST_SLOT_DIR="$tmp/pool"

# Fixture suite A: all tests pass.
mkdir -p "$tmp/pass"
cat >"$tmp/pass/test-alpha.sh" <<'EOF'
#!/bin/bash
echo "alpha ran"
EOF
cat >"$tmp/pass/test-beta.sh" <<'EOF'
#!/bin/bash
echo "beta ran"
EOF

# Fixture suite B: one multi-line failure among passers, plus an exit-255
# test (the xargs abort code — the runner must not let it cancel siblings).
mkdir -p "$tmp/mixed"
cp "$tmp/pass/test-alpha.sh" "$tmp/mixed/test-alpha.sh"
cat >"$tmp/mixed/test-boom.sh" <<'EOF'
#!/bin/bash
echo "boom-line-one"
echo "boom-line-two" >&2
exit 3
EOF
cat >"$tmp/mixed/test-vanish.sh" <<'EOF'
#!/bin/bash
echo "vanish-detail"
exit 255
EOF

# 1. All-pass suite exits 0 and reports each file.
out="$(/bin/bash "$RUNNER" "$tmp/pass" 2>&1)"
assert "all-pass suite exits 0" 0 $?
assert_contains "passing file alpha reported" "test-alpha.sh" "$out"
assert_contains "passing file beta reported" "test-beta.sh" "$out"

# 2. A failing file fails the gate, is NAMED, and its captured stdout+stderr
#    both appear at the end; siblings still run to completion.
out="$(/bin/bash "$RUNNER" "$tmp/mixed" 2>&1)"
assert "mixed suite exits 1" 1 $?
assert_contains "failing file is named" "test-boom.sh" "$out"
assert_contains "failure log stdout is printed" "boom-line-one" "$out"
assert_contains "failure log stderr is printed" "boom-line-two" "$out"
assert_contains "exit-255 file is named (did not cancel the run)" \
  "test-vanish.sh" "$out"
assert_contains "exit-255 file's log is printed" "vanish-detail" "$out"
assert_contains "passing sibling still ran" "test-alpha.sh" "$out"

# 3. The serial degrade path preserves the same contract.
out="$(PLANWRIGHT_TEST_FORCE_SERIAL=1 /bin/bash "$RUNNER" "$tmp/mixed" 2>&1)"
assert "serial fallback: mixed suite exits 1" 1 $?
assert_contains "serial fallback: failing file named" "test-boom.sh" "$out"
assert_contains "serial fallback: failure log printed" "boom-line-one" "$out"
assert_contains "serial fallback: sibling still ran" "test-alpha.sh" "$out"
out="$(PLANWRIGHT_TEST_FORCE_SERIAL=1 /bin/bash "$RUNNER" "$tmp/pass" 2>&1)"
assert "serial fallback: all-pass suite exits 0" 0 $?

# 4. PLANWRIGHT_TEST_JOBS bounds the pool; a garbage value degrades to a
#    sane default instead of breaking the run.
out="$(PLANWRIGHT_TEST_JOBS=1 /bin/bash "$RUNNER" "$tmp/pass" 2>&1)"
assert "explicit jobs=1 passes" 0 $?
out="$(PLANWRIGHT_TEST_JOBS=banana /bin/bash "$RUNNER" "$tmp/pass" 2>&1)"
assert "non-numeric jobs value degrades sanely" 0 $?

# 5. An empty suite directory is a loud usage error, not a silent green.
mkdir -p "$tmp/empty"
/bin/bash "$RUNNER" "$tmp/empty" >/dev/null 2>&1
assert "empty suite dir is a usage error" 2 $?

# 6. A missing suite directory is the same usage error.
/bin/bash "$RUNNER" "$tmp/no-such-dir" >/dev/null 2>&1
assert "missing suite dir is a usage error" 2 $?

# 7. Concurrent output stays per-file: two chatty passers each keep their
#    own line intact (no split/interleaved fragments of the marker lines).
mkdir -p "$tmp/chatty"
i=1
while [ "$i" -le 6 ]; do
  cat >"$tmp/chatty/test-chat$i.sh" <<EOF
#!/bin/bash
j=1
while [ "\$j" -le 50 ]; do
  echo "chat$i-marker-\$j"
  j=\$((j + 1))
done
EOF
  i=$((i + 1))
done
out="$(/bin/bash "$RUNNER" "$tmp/chatty" 2>&1)"
assert "chatty concurrent suite exits 0" 0 $?
# A passing file's noise stays in its log, not on the runner's stream.
assert_not_contains "passing files' raw output is not interleaved" \
  "chat1-marker-25" "$out"

# 8. Load headroom: the runner saturates every core, so the suite gets a
#    generous SPEC_WALKTHROUGH_DOT_TIMEOUT default (spec-graph's 5s `dot`
#    watchdog fires spuriously mid-run otherwise); an explicit caller
#    value still wins.
mkdir -p "$tmp/env"
cat >"$tmp/env/test-timeout.sh" <<'EOF'
#!/bin/bash
[ "${SPEC_WALKTHROUGH_DOT_TIMEOUT:-}" = "${EXPECTED_DOT_TIMEOUT:?}" ]
EOF
EXPECTED_DOT_TIMEOUT=60 /bin/bash "$RUNNER" "$tmp/env" >/dev/null 2>&1
assert "suite runs get the generous dot-watchdog default" 0 $?
SPEC_WALKTHROUGH_DOT_TIMEOUT=7 EXPECTED_DOT_TIMEOUT=7 \
  /bin/bash "$RUNNER" "$tmp/env" >/dev/null 2>&1
assert "an explicit dot-watchdog value is not overridden" 0 $?

# 9. A filename with a space survives dispatch intact.
mkdir -p "$tmp/space"
cat >"$tmp/space/test with space.sh" <<'EOF'
#!/bin/bash
echo "space ran"
exit 4
EOF
out="$(/bin/bash "$RUNNER" "$tmp/space" 2>&1)"
assert "spaced filename failure fails the gate" 1 $?
assert_contains "spaced filename is named" "test with space.sh" "$out"

# 10. Gate integrity: a worker killed before it can record a verdict (here
#     the test SIGKILLs its own worker bash) must fail the run and be named
#     as never-completed. Marker absence is not proof of success: without
#     positive completion accounting this is a false green (the exact
#     regression the serial loop's `|| exit 1` never had).
mkdir -p "$tmp/killer"
cp "$tmp/pass/test-alpha.sh" "$tmp/killer/test-alpha.sh"
cat >"$tmp/killer/test-killer.sh" <<'EOF'
#!/bin/bash
kill -9 $PPID
sleep 1
EOF
out="$(/bin/bash "$RUNNER" "$tmp/killer" 2>&1)"
assert "killed-worker suite fails the gate" 1 $?
assert_contains "killed-worker file is named as not completed" \
  "test-killer.sh" "$out"
out="$(PLANWRIGHT_TEST_FORCE_SERIAL=1 /bin/bash "$RUNNER" "$tmp/killer" 2>&1)"
assert "serial fallback: killed-worker suite fails the gate" 1 $?
assert_contains "serial fallback: killed-worker file is named" \
  "test-killer.sh" "$out"

# 11. The success contract in full: summary line, per-file duration
#     suffix, and the requested job count reflected in the header.
out="$(PLANWRIGHT_TEST_JOBS=3 /bin/bash "$RUNNER" "$tmp/pass" 2>&1)"
assert "success-contract run exits 0" 0 $?
assert_contains "success summary counts every file" \
  "all 2 test files passed" "$out"
assert_contains "requested job count appears in the header" \
  "2 files, 3 jobs" "$out"
case "$out" in
  *"ok: test-alpha.sh ("*"s)"*) echo "ok: ok-line carries a duration suffix" ;;
  *)
    echo "FAIL: ok-line duration suffix missing; got: $out" >&2
    failures=$((failures + 1))
    ;;
esac

# 12. Genuine concurrency: two tests that each drop a beacon and wait for
#     the other's can only both pass when they overlap. The serial run of
#     the same fixture is the negative control — it must time out and
#     fail, proving the fixture detects serialized execution (and so that
#     the parallel path is not accidentally serial). The control's wait is
#     an absence (the peer never appears while a file runs alone), so it
#     keeps a short window instead of the generous one.
mkdir -p "$tmp/overlap" "$tmp/sync"
for pair in one:two two:one; do
  me="${pair%%:*}"
  peer="${pair##*:}"
  cat >"$tmp/overlap/test-$me.sh" <<EOF
#!/bin/bash
. "$REPO_ROOT/tests/lib/poll-until.sh"
: >"$tmp/sync/$me.here"
poll_until --deadline "\${OVERLAP_DEADLINE:-\$POLL_UNTIL_DEFAULT_DEADLINE}" --interval 0.25 \\
  --what 'the peer beacon' -- test -e "$tmp/sync/$peer.here"
EOF
done
PLANWRIGHT_TEST_JOBS=2 PLANWRIGHT_TEST_SLOTS=2 /bin/bash "$RUNNER" "$tmp/overlap" >/dev/null 2>&1
assert "overlapping fixtures pass: files genuinely run concurrently" 0 $?
rm -f "$tmp/sync"/*.here
OVERLAP_DEADLINE=10 PLANWRIGHT_TEST_FORCE_SERIAL=1 /bin/bash "$RUNNER" "$tmp/overlap" \
  >/dev/null 2>&1
assert "negative control: serialized execution fails the overlap fixture" \
  1 $?

# 13. Serial fallback also names and logs the exit-255 file (the parallel
#     arm of this guarantee is test 2).
out="$(PLANWRIGHT_TEST_FORCE_SERIAL=1 /bin/bash "$RUNNER" "$tmp/mixed" 2>&1)"
assert "serial fallback: mixed suite still exits 1" 1 $?
assert_contains "serial fallback: exit-255 file is named" \
  "test-vanish.sh" "$out"
assert_contains "serial fallback: exit-255 file's log is printed" \
  "vanish-detail" "$out"

# 14. The xargs probe itself degrades to serial when -P is unusable (the
#     FORCE_SERIAL override in test 3 bypasses the probe; this drives it).
mkdir -p "$tmp/shim"
cat >"$tmp/shim/xargs" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod +x "$tmp/shim/xargs"
out="$(PATH="$tmp/shim:$PATH" /bin/bash "$RUNNER" "$tmp/pass" 2>&1)"
assert "broken xargs -P degrades to a passing serial run" 0 $?
assert_contains "probe failure is reported as the serial mode" \
  "serial (no parallel primitive)" "$out"

# 15. A failed log-dir mktemp is a loud environment error, never a green.
TMPDIR="$tmp/no-such-tmp/x" /bin/bash "$RUNNER" "$tmp/pass" >/dev/null 2>&1
assert "log-dir mktemp failure exits 2" 2 $?

# 16. Timing capture round-trip (guard-coverage REQ-E1.1, D-8): after a run
#     the runner persists a per-file timing report beside the suite, one
#     entry per file, at sub-second resolution, plus the suite wall-clock.
#     Each worker writes its own record, so the parallel run below is the
#     concurrency case: every file must still have exactly one entry.
mkdir -p "$tmp/timed"
cp "$tmp/pass/test-alpha.sh" "$tmp/timed/test-alpha.sh"
cat >"$tmp/timed/test-sleepy.sh" <<'EOF'
#!/bin/bash
sleep 0.3
echo "sleepy ran"
EOF
cp "$tmp/pass/test-beta.sh" "$tmp/timed/test-beta.sh"
report="$tmp/timed/.timing-report.tsv"
rm -f "$report"
out="$(PLANWRIGHT_TEST_JOBS=3 /bin/bash "$RUNNER" "$tmp/timed" 2>&1)"
assert "timed suite passes" 0 $?
if [ -f "$report" ]; then
  echo "ok: the timing report is written beside the suite"
else
  echo "FAIL: no timing report at $report" >&2
  failures=$((failures + 1))
fi
header="$(head -n 1 "$report" 2>/dev/null)"
case "$header" in
  "planwright-test-timing	2	"*) echo "ok: the report opens with the versioned header" ;;
  *)
    echo "FAIL: unexpected report header: $header" >&2
    failures=$((failures + 1))
    ;;
esac
for name in test-alpha.sh test-sleepy.sh test-beta.sh; do
  n="$(grep -c "^file	$name	[0-9][0-9]*\(\.[0-9][0-9]*\)\?	[0-9][0-9]*\(\.[0-9][0-9]*\)\?\$" "$report" 2>/dev/null)"
  if [ "$n" -eq 1 ]; then
    echo "ok: exactly one numeric timing entry for $name"
  else
    echo "FAIL: expected one timing entry for $name, found $n" >&2
    failures=$((failures + 1))
  fi
done
sleepy="$(awk -F'\t' '$1=="file" && $2=="test-sleepy.sh"{print $3}' "$report")"
wall="$(awk -F'\t' '$1=="suite" && $2=="wall"{print $3}' "$report")"
case "$header" in
  *"clock=seconds"*)
    echo "ok: no sub-second clock on this host; resolution bound skipped"
    ;;
  *)
    # The upper bound covers a loaded machine; a unit slip lands far past it.
    if awk -v t="$sleepy" 'BEGIN{exit !(t >= 0.25 && t < 60)}'; then
      echo "ok: the sleeping file's time is sub-second and plausibly bounded ($sleepy)"
    else
      echo "FAIL: sleeping file's time is not plausibly bounded: '$sleepy'" >&2
      failures=$((failures + 1))
    fi
    ;;
esac
if awk -v w="$wall" -v t="$sleepy" 'BEGIN{exit !(w != "" && t != "" && w >= t)}'; then
  echo "ok: the suite wall-clock row is present and covers the slowest file ($wall)"
else
  echo "FAIL: suite wall-clock row missing or below the slowest file: '$wall'" >&2
  failures=$((failures + 1))
fi
assert_not_contains "the report contains no verdict-less placeholder" \
  "	-" "$(cat "$report")"

# The serial fallback writes the same report.
rm -f "$report"
PLANWRIGHT_TEST_FORCE_SERIAL=1 /bin/bash "$RUNNER" "$tmp/timed" >/dev/null 2>&1
assert "serial fallback: timed suite passes" 0 $?
n="$(grep -c '^file	' "$report" 2>/dev/null)"
if [ "$n" -eq 3 ]; then
  echo "ok: serial fallback writes one entry per file"
else
  echo "FAIL: serial fallback wrote $n entries, expected 3" >&2
  failures=$((failures + 1))
fi

# 17. The report path is overridable, so a caller can direct it elsewhere
#     without touching the suite directory.
PLANWRIGHT_TEST_TIMING_REPORT="$tmp/elsewhere.tsv" \
  /bin/bash "$RUNNER" "$tmp/pass" >/dev/null 2>&1
assert "an explicit report path is honoured" 0 $?
if grep -q '^file	test-alpha.sh	' "$tmp/elsewhere.tsv" 2>/dev/null; then
  echo "ok: the redirected report holds the entries"
else
  echo "FAIL: redirected report missing or empty" >&2
  failures=$((failures + 1))
fi

# 18. Positive accounting: a file that produced a verdict but no timing entry
#     fails the run. The fault here is real, not injected — with no usable
#     clock at all (date and python3 both broken), the worker cannot time the
#     file, and the run must say so rather than report a green suite whose
#     budget gate would then fail closed on a hole in the report.
mkdir -p "$tmp/noclock"
for bin in date python3; do
  printf '#!/bin/sh\nexit 1\n' >"$tmp/noclock/$bin"
  chmod +x "$tmp/noclock/$bin"
done
out="$(PATH="$tmp/noclock:$PATH" /bin/bash "$RUNNER" "$tmp/pass" 2>&1)"
assert "a verdict without a timing entry fails the run" 1 $?
assert_contains "the timing hole is named" "no timing entry" "$out"
assert_contains "the timing hole names the file" "test-alpha.sh" "$out"

# 19. A report that cannot be persisted is a loud environment error: the
#     budget gate downstream would otherwise fail closed on a missing file
#     with no hint of why.
out="$(PLANWRIGHT_TEST_TIMING_REPORT="$tmp/no-such-dir/report.tsv" \
  /bin/bash "$RUNNER" "$tmp/pass" 2>&1)"
assert "an unwritable report path exits 2" 2 $?
assert_contains "the unwritable-report failure names the path" \
  "no-such-dir/report.tsv" "$out"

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
echo "all run-tests tests passed"
