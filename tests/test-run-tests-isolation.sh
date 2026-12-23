#!/bin/bash
# Tests that scripts/run-tests.sh keeps a test file from writing or reading
# the caller's fleet home and claude dir. The variables it clears or pins and
# the real claude CLI are in tests/test-run-tests-pinning.sh.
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

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all run-tests isolation tests passed"
