#!/bin/bash
# Tests for scripts/resolve-overlay-root.sh — the overlay-root resolution
# primitive the three per-kind resolvers (config, doctrine, catalog) share
# (Task 2; REQ-A1.1, REQ-A1.3, REQ-A1.4, REQ-A1.5, REQ-A1.6, REQ-E1.2,
# REQ-E1.5; D-1, D-3, D-4, D-8). Plain bash 3.2, no test framework (the
# sibling suites follow the same inline-assert convention).
set -u
unset CDPATH

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/hermetic-env.sh
. "$REPO_ROOT/tests/lib/hermetic-env.sh"
RESOLVER="$REPO_ROOT/scripts/resolve-overlay-root.sh"

failures=0
assert() {
  # assert <description> <expected-exit> <actual-exit>
  if [ "$2" -eq "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected exit $2, got $3)" >&2
    failures=$((failures + 1))
  fi
}

assert_eq() {
  # assert_eq <description> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected '$2', got '$3')" >&2
    failures=$((failures + 1))
  fi
}

assert_ne() {
  # assert_ne <description> <unexpected> <actual>
  if [ "$2" != "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (got '$3', expected something different)" >&2
    failures=$((failures + 1))
  fi
}

if [ ! -f "$RESOLVER" ]; then
  echo "FAIL: resolver script missing at $RESOLVER" >&2
  exit 1
fi

# Canonicalize the temp dir up front: on macOS /var symlinks to /private/var,
# and the resolver canonicalizes (pwd -P), so expected paths must match the
# canonical form.
tmp="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
trap 'rm -rf "$tmp"' EXIT

# A clean base env: strip every overlay-affecting variable so each case sets
# only what it exercises. (env -i would also drop PATH, so unset explicitly.)
base() {
  env -u PLANWRIGHT_ROOT -u CLAUDE_PLUGIN_ROOT -u CLAUDE_DIR \
    -u PLANWRIGHT_ADOPTER_OVERLAY -u CLAUDE_PLUGIN_DATA \
    -u PLANWRIGHT_REPO_ROOT "$@"
}

# ---------------------------------------------------------------------------
# core layer
# ---------------------------------------------------------------------------
mkdir -p "$tmp/core/config" "$tmp/core/doctrine"
out="$(base PLANWRIGHT_ROOT="$tmp/core" /bin/bash "$RESOLVER" core)"
assert "core resolves via PLANWRIGHT_ROOT" 0 $?
assert_eq "core root is the planwright root" "$tmp/core" "$out"

# core falls through to the plugin root when PLANWRIGHT_ROOT is unset.
mkdir -p "$tmp/plugin/config" "$tmp/plugin/scripts"
out="$(base CLAUDE_PLUGIN_ROOT="$tmp/plugin" /bin/bash "$RESOLVER" core)"
assert "core resolves via CLAUDE_PLUGIN_ROOT" 0 $?
assert_eq "core root is the plugin root" "$tmp/plugin" "$out"

# core skips a set-but-nonexistent root and falls through to the next arm.
out="$(base PLANWRIGHT_ROOT="$tmp/no-such-core" CLAUDE_PLUGIN_ROOT="$tmp/plugin" \
  /bin/bash "$RESOLVER" core)"
assert "core skips a nonexistent PLANWRIGHT_ROOT" 0 $?
assert_eq "core falls through to the plugin root" "$tmp/plugin" "$out"

# core skips an arm holding neither doctrine/ nor scripts/, and says so.
mkdir -p "$tmp/contentless/config"
out="$(base PLANWRIGHT_ROOT="$tmp/contentless" CLAUDE_PLUGIN_ROOT="$tmp/plugin" \
  /bin/bash "$RESOLVER" core 2>"$tmp/core.err")"
assert "core skips a content-less PLANWRIGHT_ROOT" 0 $?
assert_eq "core falls past the content-less arm" "$tmp/plugin" "$out"
case $(cat "$tmp/core.err") in
  *WARNING*"$tmp/contentless"*) echo "ok: core warns about the skipped content-less arm" ;;
  *)
    echo "FAIL: core did not warn about the content-less arm: $(cat "$tmp/core.err")" >&2
    failures=$((failures + 1))
    ;;
esac

# core position 3: with the first two arms unset, the writer-mode arm
# (<claude-dir>/planwright) resolves core. CLAUDE_DIR derives the claude dir.
mkdir -p "$tmp/cdir/planwright/config" "$tmp/cdir/planwright/scripts"
out="$(base CLAUDE_DIR="$tmp/cdir" /bin/bash "$RESOLVER" core)"
assert "core resolves via the writer-mode claude dir" 0 $?
assert_eq "core root is <claude-dir>/planwright" "$tmp/cdir/planwright" "$out"

# core position 4: with no env arm derivable (no PLANWRIGHT_ROOT, no plugin
# root, and no CLAUDE_DIR/HOME so the writer-mode arm is skipped), core falls
# through to the script's own parent — the install root holding this resolver.
# It always exists, so core never degrades to absent on a sane checkout. HOME
# is unset explicitly: base keeps it, and a real ~/.claude/planwright would
# otherwise satisfy the writer-mode arm before the fall-through is reached.
script_parent="$(cd "$(dirname "$RESOLVER")/.." && pwd -P)"
out="$(base env -u HOME /bin/bash "$RESOLVER" core)"
assert "core falls through to the script-dir parent" 0 $?
assert_eq "core root is the resolver's install root" "$script_parent" "$out"

# ---------------------------------------------------------------------------
# adopter layer
# ---------------------------------------------------------------------------
# Explicit override wins over everything.
mkdir -p "$tmp/data/id1" "$tmp/claude/planwright"
echo '{"name": "planwright"}' >"$tmp/claude/planwright/plugin.json"
out="$(base PLANWRIGHT_ADOPTER_OVERLAY="$tmp/explicit" \
  CLAUDE_PLUGIN_DATA="$tmp/data/id1" CLAUDE_DIR="$tmp/claude" \
  /bin/bash "$RESOLVER" adopter)"
assert "adopter explicit override resolves" 0 $?
assert_eq "adopter override wins" "$tmp/explicit" "$out"

# Plugin mode: $CLAUDE_PLUGIN_DATA/overlay.
out="$(base CLAUDE_PLUGIN_DATA="$tmp/data/id1" CLAUDE_DIR="$tmp/claude" \
  /bin/bash "$RESOLVER" adopter)"
assert "adopter plugin-mode resolves" 0 $?
assert_eq "adopter plugin path" "$tmp/data/id1/overlay" "$out"

# Two distinct CLAUDE_PLUGIN_DATA ids resolve to distinct adopter roots
# (REQ-A1.5 multi-install coexistence).
out1="$(base CLAUDE_PLUGIN_DATA="$tmp/data/id1" /bin/bash "$RESOLVER" adopter)"
out2="$(base CLAUDE_PLUGIN_DATA="$tmp/data/id2" /bin/bash "$RESOLVER" adopter)"
assert_ne "distinct plugin-data ids give distinct adopter roots" "$out1" "$out2"

# Writer mode: namespace derived from the manifest name.
out="$(base CLAUDE_DIR="$tmp/claude" /bin/bash "$RESOLVER" adopter)"
assert "adopter writer-mode resolves" 0 $?
assert_eq "adopter writer path" "$tmp/claude/planwright/planwright/overlay" "$out"

# Writer mode honors HOME when CLAUDE_DIR is unset.
mkdir -p "$tmp/home/.claude/planwright"
echo '{"name": "planwright"}' >"$tmp/home/.claude/planwright/plugin.json"
out="$(base HOME="$tmp/home" /bin/bash "$RESOLVER" adopter)"
assert "adopter writer-mode via HOME resolves" 0 $?
assert_eq "adopter writer path via HOME" "$tmp/home/.claude/planwright/planwright/overlay" "$out"

# The manifest `name` is extracted even when displayName precedes it.
mkdir -p "$tmp/claude2/planwright"
cat >"$tmp/claude2/planwright/plugin.json" <<'JSON'
{
  "displayName": "Planwright Display",
  "name": "workfork",
  "version": "0.1.0"
}
JSON
out="$(base CLAUDE_DIR="$tmp/claude2" /bin/bash "$RESOLVER" adopter)"
assert "adopter writer-mode resolves with displayName present" 0 $?
assert_eq "manifest name not confused by displayName" \
  "$tmp/claude2/planwright/workfork/overlay" "$out"

# The parser must select the TOP-LEVEL name even when a nested object's "name"
# (e.g. author.name) appears earlier in the manifest and is itself a valid
# identifier. A non-depth-aware parser would pick the first "name" it sees
# (the nested one) and resolve the wrong adopter namespace — an isolation bug.
mkdir -p "$tmp/claude-nested/planwright"
cat >"$tmp/claude-nested/planwright/plugin.json" <<'JSON'
{
  "author": { "name": "diego" },
  "name": "workfork",
  "version": "0.1.0"
}
JSON
out="$(base CLAUDE_DIR="$tmp/claude-nested" /bin/bash "$RESOLVER" adopter)"
assert "adopter writer-mode ignores an earlier nested name" 0 $?
assert_eq "top-level name wins over an earlier nested author.name" \
  "$tmp/claude-nested/planwright/workfork/overlay" "$out"

# Same, compact single-line manifest with the nested name first.
mkdir -p "$tmp/claude-nested-compact/planwright"
printf '{"author":{"name":"diego"},"name":"workfork"}\n' \
  >"$tmp/claude-nested-compact/planwright/plugin.json"
out="$(base CLAUDE_DIR="$tmp/claude-nested-compact" /bin/bash "$RESOLVER" adopter)"
assert "adopter writer-mode ignores nested name (compact manifest)" 0 $?
assert_eq "top-level name wins over nested name (compact)" \
  "$tmp/claude-nested-compact/planwright/workfork/overlay" "$out"

# Absent manifest: adopter layer degrades to absent (empty, zero exit) —
# REQ-A1.5 / REQ-A1.4 / F9.
mkdir -p "$tmp/claude-nomanifest/planwright"
out="$(base CLAUDE_DIR="$tmp/claude-nomanifest" /bin/bash "$RESOLVER" adopter)"
assert "absent manifest degrades to absent (zero exit)" 0 $?
assert_eq "absent manifest yields empty adopter root" "" "$out"

# Manifest present but no name field: degrade to absent.
mkdir -p "$tmp/claude-noname/planwright"
echo '{"version": "1.0.0"}' >"$tmp/claude-noname/planwright/plugin.json"
out="$(base CLAUDE_DIR="$tmp/claude-noname" /bin/bash "$RESOLVER" adopter)"
assert "manifest without name degrades to absent" 0 $?
assert_eq "name-less manifest yields empty adopter root" "" "$out"

# Manifest with the name key and its value hand-split across lines: the parser
# anchors "name": "value" on one line (every JSON serializer emits this), so a
# split key/value reads as no name and degrades to absent — never a misparse.
# Locks the one-line-key/value assumption documented in the resolver.
mkdir -p "$tmp/claude-split/planwright"
printf '{\n"name":\n"splitname"\n}\n' >"$tmp/claude-split/planwright/plugin.json"
out="$(base CLAUDE_DIR="$tmp/claude-split" /bin/bash "$RESOLVER" adopter)"
assert "split-line manifest name degrades to absent" 0 $?
assert_eq "split-line manifest yields empty adopter root" "" "$out"

# Hostile manifest name: never interpolated into a path; degrade to absent
# with a stderr warning (REQ-E1.2 charset validation, F9 degrade).
mkdir -p "$tmp/claude-evil/planwright"
echo '{"name": "../escape"}' >"$tmp/claude-evil/planwright/plugin.json"
err="$(base CLAUDE_DIR="$tmp/claude-evil" /bin/bash "$RESOLVER" adopter 2>&1 >/dev/null)"
rc=$?
assert "hostile manifest name degrades (zero exit)" 0 "$rc"
out="$(base CLAUDE_DIR="$tmp/claude-evil" /bin/bash "$RESOLVER" adopter 2>/dev/null)"
assert_eq "hostile manifest name yields empty adopter root" "" "$out"
case "$err" in
  *name*) echo "ok: hostile manifest name warns on stderr" ;;
  *)
    echo "FAIL: hostile manifest name did not warn: $err" >&2
    failures=$((failures + 1))
    ;;
esac

# A set-but-nonexistent CLAUDE_DIR has no readable manifest: degrade to absent.
out="$(base CLAUDE_DIR="$tmp/no-such-claude" /bin/bash "$RESOLVER" adopter)"
assert "nonexistent CLAUDE_DIR degrades adopter to absent" 0 $?
assert_eq "nonexistent CLAUDE_DIR yields empty adopter root" "" "$out"

# No adopter arm derivable at all (no override, no plugin data, no HOME/CLAUDE_DIR):
# absent, zero exit. HOME is unset explicitly (base keeps it): a real
# ~/.claude/planwright/plugin.json would otherwise satisfy the writer-mode arm
# and resolve a non-empty root, mirroring the core fall-through case above.
out="$(base env -u HOME /bin/bash "$RESOLVER" adopter)"
assert "no adopter arm derivable degrades (zero exit)" 0 $?
assert_eq "no adopter arm yields empty root" "" "$out"

# ---------------------------------------------------------------------------
# adopter: the plugin-data arm for a shell never handed CLAUDE_PLUGIN_DATA
# ---------------------------------------------------------------------------
pd="$tmp/pd-claude"
# install_record <marketplace>...: every named marketplace's cached copy is
# current at user scope, and each copy carries the resolver scripts.
install_record() {
  ir_json='{"plugins": {'
  ir_sep=''
  for ir_m in "$@"; do
    ir_root="$pd/plugins/cache/$ir_m/planwright/1.0.0"
    mkdir -p "$ir_root/scripts"
    cp "$REPO_ROOT/scripts/resolve-overlay-root.sh" "$REPO_ROOT/scripts/resolve-root.sh" \
      "$REPO_ROOT/scripts/resolve-installed-roots.sh" "$ir_root/scripts/"
    ir_json="$ir_json$ir_sep\"planwright@$ir_m\": [{\"installPath\": \"$ir_root\", \"scope\": \"user\"}]"
    ir_sep=', '
  done
  printf '%s}}\n' "$ir_json" >"$pd/plugins/installed_plugins.json"
}
pd_env() { base env -u CLAUDE_PROJECT_DIR CLAUDE_DIR="$pd" HOME="$tmp/pd-home" "$@"; }
mkdir -p "$pd/plugins" "$tmp/pd-home"

# A cached copy never reads the installed record, so these run without jq.
# Every dot is hyphenated, under bash and under the /bin/sh that
# resolve-catalog.sh and resolve-card.sh run the resolver with.
install_record acme.dev.io
mkdir -p "$pd/plugins/data/planwright-acme-dev-io/overlay"
for pd_sh in /bin/bash /bin/sh; do
  out="$(pd_env "$pd_sh" "$pd/plugins/cache/acme.dev.io/planwright/1.0.0/scripts/resolve-overlay-root.sh" adopter)"
  assert_eq "a cached copy run under $pd_sh hyphenates every dot of its marketplace" \
    "$pd/plugins/data/planwright-acme-dev-io/overlay" "$out"
done
rm -rf "$pd/plugins/data" "$pd/plugins/cache/acme.dev.io"

# A checkout reads the installed record through jq; without it the checkout
# cases would fail for want of the tool rather than for a defect, so the rest
# is skipped.
if command -v jq >/dev/null 2>&1; then
  # One current install with an overlay: a checkout copy reads it.
  install_record mkt-a
  mkdir -p "$pd/plugins/data/planwright-mkt-a/overlay"
  out="$(pd_env /bin/bash "$RESOLVER" adopter)"
  assert_eq "a checkout reads the one current install's data overlay" \
    "$pd/plugins/data/planwright-mkt-a/overlay" "$out"

  # Two current installs, both with overlays: neither is the session's, so
  # the arm is not taken rather than picking whichever the record lists first.
  install_record mkt-a mkt-b
  mkdir -p "$pd/plugins/data/planwright-mkt-b/overlay"
  out="$(pd_env /bin/bash "$RESOLVER" adopter)"
  assert_eq "two current installs with overlays: the data arm is not taken" "" "$out"

  # Two current installs, only one with an overlay: that one is unambiguous.
  rm -rf "$pd/plugins/data/planwright-mkt-a/overlay"
  out="$(pd_env /bin/bash "$RESOLVER" adopter)"
  assert_eq "two current installs, one overlay: that overlay is read" \
    "$pd/plugins/data/planwright-mkt-b/overlay" "$out"

  # One marketplace current at project and user scope: both roots share its
  # data directory, so that overlay is still unambiguous.
  pd_proj="$tmp/pd-proj"
  mkdir -p "$pd_proj" "$pd/plugins/cache/mkt-b/planwright/2.0.0/scripts"
  pd_b2="{\"installPath\": \"$pd/plugins/cache/mkt-b/planwright/2.0.0\", \"scope\": \"project\", \"projectPath\": \"$pd_proj\"}"
  pd_b1="{\"installPath\": \"$pd/plugins/cache/mkt-b/planwright/1.0.0\", \"scope\": \"user\"}"
  pd_a1="{\"installPath\": \"$pd/plugins/cache/mkt-a/planwright/1.0.0\", \"scope\": \"user\"}"
  printf '{"plugins": {"planwright@mkt-b": [%s, %s]}}\n' "$pd_b2" "$pd_b1" \
    >"$pd/plugins/installed_plugins.json"
  out="$(pd_env CLAUDE_PROJECT_DIR="$pd_proj" /bin/bash "$RESOLVER" adopter)"
  assert_eq "one marketplace current twice: its overlay is read" \
    "$pd/plugins/data/planwright-mkt-b/overlay" "$out"

  # Roots listed b, a, b with both overlays: the pick is cancelled at a and
  # the later b root must not restore it.
  printf '{"plugins": {"planwright@mkt-a": [%s], "planwright@mkt-b": [%s, %s]}}\n' \
    "$pd_a1" "$pd_b2" "$pd_b1" >"$pd/plugins/installed_plugins.json"
  mkdir -p "$pd/plugins/data/planwright-mkt-a/overlay"
  out="$(pd_env CLAUDE_PROJECT_DIR="$pd_proj" /bin/bash "$RESOLVER" adopter)"
  assert_eq "a root after an ambiguity does not restore the pick" "" "$out"
  rm -rf "$pd/plugins/data/planwright-mkt-a/overlay"

  # A writer-mode copy (<claude-dir>/planwright) reads its own overlay, even
  # with one current install's data overlay on disk beside it.
  mkdir -p "$pd/planwright/scripts"
  cp "$REPO_ROOT/scripts/resolve-overlay-root.sh" "$REPO_ROOT/scripts/resolve-root.sh" \
    "$REPO_ROOT/scripts/resolve-installed-roots.sh" "$pd/planwright/scripts/"
  echo '{"name": "planwright"}' >"$pd/planwright/plugin.json"
  out="$(pd_env /bin/bash "$pd/planwright/scripts/resolve-overlay-root.sh" adopter)"
  assert_eq "a writer-mode copy reads its own overlay over a plugin-data one" \
    "$pd/planwright/planwright/overlay" "$out"

  # Another spelling of the claude dir (a symlink to it, as when ~/.claude is
  # one) never turns a writer-mode or cached copy into a checkout.
  # The record spells its roots through the alias too, as Claude Code does
  # when ~/.claude is a symlink.
  ln -s "$pd" "$tmp/pd-alias"
  printf '{"plugins": {"planwright@mkt-a": [%s], "planwright@mkt-b": [%s]}}\n' \
    "{\"installPath\": \"$tmp/pd-alias/plugins/cache/mkt-a/planwright/1.0.0\", \"scope\": \"user\"}" \
    "{\"installPath\": \"$tmp/pd-alias/plugins/cache/mkt-b/planwright/1.0.0\", \"scope\": \"user\"}" \
    >"$pd/plugins/installed_plugins.json"
  out="$(pd_env /bin/bash "$tmp/pd-alias/planwright/scripts/resolve-overlay-root.sh" adopter)"
  assert_eq "a writer-mode copy run through a claude-dir alias reads its own overlay" \
    "$pd/planwright/planwright/overlay" "$out"
  out="$(pd_env CLAUDE_DIR="$tmp/pd-alias" /bin/bash "$pd/planwright/scripts/resolve-overlay-root.sh" adopter)"
  assert_eq "a writer-mode copy under an aliased CLAUDE_DIR reads its own overlay" \
    "$tmp/pd-alias/planwright/planwright/overlay" "$out"
  # A writer-mode directory that is itself a symlink (a linked checkout) is
  # still writer mode when run through <claude-dir>/planwright.
  mv "$pd/planwright" "$tmp/pd-writer-real"
  ln -s "$tmp/pd-writer-real" "$pd/planwright"
  out="$(pd_env /bin/bash "$pd/planwright/scripts/resolve-overlay-root.sh" adopter)"
  assert_eq "a symlinked writer-mode directory reads its own overlay" \
    "$pd/planwright/planwright/overlay" "$out"
  rm -rf "$pd/planwright" "$tmp/pd-writer-real"
  out="$(pd_env /bin/bash "$tmp/pd-alias/plugins/cache/mkt-a/planwright/1.0.0/scripts/resolve-overlay-root.sh" adopter)"
  assert_eq "a cached copy run through a claude-dir alias never reads another install's overlay" "" "$out"
  out="$(pd_env CLAUDE_DIR="$tmp/pd-alias" /bin/bash "$RESOLVER" adopter)"
  assert_eq "a checkout under an aliased CLAUDE_DIR still reads the one current overlay" \
    "$tmp/pd-alias/plugins/data/planwright-mkt-b/overlay" "$out"
  out="$(pd_env /bin/bash "$RESOLVER" adopter)"
  assert_eq "a checkout reads the one current overlay when the record names it through an alias" \
    "$pd/plugins/data/planwright-mkt-b/overlay" "$out"
  rm -f "$tmp/pd-alias"

  # A plugin cache that is itself a symlink still holds cached copies, each
  # reading its own marketplace's overlay.
  mv "$pd/plugins/cache" "$tmp/pd-cache-real"
  ln -s "$tmp/pd-cache-real" "$pd/plugins/cache"
  out="$(pd_env /bin/bash "$pd/plugins/cache/mkt-b/planwright/1.0.0/scripts/resolve-overlay-root.sh" adopter)"
  assert_eq "a cached copy under a symlinked plugin cache reads its own overlay" \
    "$pd/plugins/data/planwright-mkt-b/overlay" "$out"
  rm -f "$pd/plugins/cache"
  mv "$tmp/pd-cache-real" "$pd/plugins/cache"

  # A planwright copy nested deeper inside a marketplace's cache is not that
  # marketplace's planwright install.
  pd_nest="$pd/plugins/cache/mkt-b/other/2.0.0/vendor/planwright/1.0.0"
  mkdir -p "$pd_nest/scripts"
  cp "$REPO_ROOT/scripts/resolve-overlay-root.sh" "$REPO_ROOT/scripts/resolve-root.sh" \
    "$REPO_ROOT/scripts/resolve-installed-roots.sh" "$pd_nest/scripts/"
  out="$(pd_env /bin/bash "$pd_nest/scripts/resolve-overlay-root.sh" adopter)"
  assert_eq "a copy nested inside another plugin's cache reads no data overlay" "" "$out"
  rm -rf "$pd/plugins/cache/mkt-b/other"

  # A marketplace name outside the charset never becomes a data path: not from
  # the cached copy's own location, and not from the installed record.
  install_record "mkt\$bad"
  rm -rf "$pd/plugins/data"
  mkdir -p "$pd/plugins/data/planwright-mkt\$bad/overlay"
  out="$(pd_env /bin/bash "$pd/plugins/cache/mkt\$bad/planwright/1.0.0/scripts/resolve-overlay-root.sh" adopter)"
  assert_eq "a cached copy under a bad marketplace name reads no data overlay" "" "$out"
  out="$(pd_env /bin/bash "$RESOLVER" adopter)"
  assert_eq "a current root under a bad marketplace name reads no data overlay" "" "$out"

  # A dotted marketplace's data directory hyphenates the dot, as Claude Code
  # names it.
  install_record acme.io
  rm -rf "$pd/plugins/data"
  mkdir -p "$pd/plugins/data/planwright-acme-io/overlay"
  out="$(pd_env /bin/bash "$pd/plugins/cache/acme.io/planwright/1.0.0/scripts/resolve-overlay-root.sh" adopter)"
  assert_eq "a cached copy of a dotted marketplace reads its hyphenated data overlay" \
    "$pd/plugins/data/planwright-acme-io/overlay" "$out"
  # resolve-catalog.sh and resolve-card.sh run the resolver under /bin/sh.
  out="$(pd_env /bin/sh "$pd/plugins/cache/acme.io/planwright/1.0.0/scripts/resolve-overlay-root.sh" adopter)"
  assert_eq "a cached copy run under /bin/sh reads its hyphenated data overlay" \
    "$pd/plugins/data/planwright-acme-io/overlay" "$out"
  out="$(pd_env /bin/bash "$RESOLVER" adopter)"
  assert_eq "a checkout reads a dotted marketplace's hyphenated data overlay" \
    "$pd/plugins/data/planwright-acme-io/overlay" "$out"
else
  echo "skip: jq absent, the plugin-data arm's installed-record cases need it"
fi

# ---------------------------------------------------------------------------
# repo-tracked & machine-local layers (both under <repo>/.claude, per D-4)
# ---------------------------------------------------------------------------
git_q() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@" >/dev/null 2>&1; }
git_q -c init.defaultBranch=main init -q "$tmp/repo"
mkdir -p "$tmp/repo/.claude"
out="$(base PLANWRIGHT_REPO_ROOT="$tmp/repo" /bin/bash "$RESOLVER" repo-tracked)"
assert "repo-tracked resolves" 0 $?
assert_eq "repo-tracked root" "$tmp/repo/.claude" "$out"

out="$(base PLANWRIGHT_REPO_ROOT="$tmp/repo" /bin/bash "$RESOLVER" machine-local)"
assert "machine-local resolves" 0 $?
assert_eq "machine-local root" "$tmp/repo/.claude" "$out"

# The override is honoured only when it names a git toplevel. Any other value
# is refused where the operator can see it, and the layers are absent rather
# than read from wherever the value pointed.
mkdir -p "$tmp/not-a-repo/.claude" "$tmp/repo/sub"
for bad in "$tmp/not-a-repo" "$tmp/repo/sub" relative; do
  for l in repo-tracked machine-local; do
    out="$(base PLANWRIGHT_REPO_ROOT="$bad" /bin/bash "$RESOLVER" "$l" 2>"$tmp/refused.err")"
    assert "$l with a non-toplevel override degrades (zero exit): $bad" 0 $?
    assert_eq "$l with a non-toplevel override is absent: $bad" "" "$out"
    case $(cat "$tmp/refused.err") in
      *"refusing PLANWRIGHT_REPO_ROOT"*) echo "ok: $l names the refused override: $bad" ;;
      *)
        echo "FAIL: $l names the refused override: $bad (stderr: $(cat "$tmp/refused.err"))" >&2
        failures=$((failures + 1))
        ;;
    esac
  done
done

# A pin marked as already validated (PLANWRIGHT_REPO_ROOT_CHECKED holding the
# same value) is taken as given; a marker naming anything else validates the
# pin as usual, so a stale or mismatched marker never blesses a bad value.
out="$(base PLANWRIGHT_REPO_ROOT="$tmp/repo" PLANWRIGHT_REPO_ROOT_CHECKED="$tmp/repo" /bin/bash "$RESOLVER" repo-tracked)"
assert "a checked pin resolves" 0 $?
assert_eq "a checked pin is taken as given" "$tmp/repo/.claude" "$out"
# Taken as given means not validated: a matching marker carries even a value
# that names no repository, which is why only planwright's own resolvers set it.
out="$(base PLANWRIGHT_REPO_ROOT="$tmp/not-a-repo" PLANWRIGHT_REPO_ROOT_CHECKED="$tmp/not-a-repo" /bin/bash "$RESOLVER" repo-tracked 2>"$tmp/checked.err")"
assert "a checked non-toplevel pin resolves" 0 $?
assert_eq "a checked pin skips validation" "$tmp/not-a-repo/.claude" "$out"
assert_eq "a checked pin says nothing" "" "$(cat "$tmp/checked.err")"
out="$(base PLANWRIGHT_REPO_ROOT="$tmp/not-a-repo" PLANWRIGHT_REPO_ROOT_CHECKED="$tmp/repo" /bin/bash "$RESOLVER" repo-tracked 2>"$tmp/mismatch.err")"
assert_eq "a mismatched marker does not bless a non-toplevel pin" "" "$out"
case $(cat "$tmp/mismatch.err") in
  *"refusing PLANWRIGHT_REPO_ROOT"*) echo "ok: a mismatched marker still refuses the pin" ;;
  *)
    echo "FAIL: a mismatched marker still refuses the pin (stderr: $(cat "$tmp/mismatch.err"))" >&2
    failures=$((failures + 1))
    ;;
esac

# `none` is how a caller reads no repo-side layer: absent, quietly, from
# inside a repository too.
for l in repo-tracked machine-local; do
  out="$(cd "$tmp/repo" && base PLANWRIGHT_REPO_ROOT=none /bin/bash "$RESOLVER" "$l" 2>"$tmp/none.err")"
  assert "$l with PLANWRIGHT_REPO_ROOT=none degrades (zero exit)" 0 $?
  assert_eq "$l with PLANWRIGHT_REPO_ROOT=none is absent" "" "$out"
  assert_eq "$l with PLANWRIGHT_REPO_ROOT=none says nothing" "" "$(cat "$tmp/none.err")"
done

# From a linked worktree, both repo-side layers resolve against the primary
# checkout, so the worktree reads the primary's machine-local overlay.
git_q -C "$tmp/repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
git_q -C "$tmp/repo" worktree add -q "$tmp/repo/.claude/worktrees/wt" -b wt
for l in repo-tracked machine-local; do
  out="$(cd "$tmp/repo/.claude/worktrees/wt" && base /bin/bash "$RESOLVER" "$l")"
  assert "$l from a worktree resolves" 0 $?
  assert_eq "$l from a worktree is the primary checkout's" "$tmp/repo/.claude" "$out"
done

# A worktree of a bare repository has no primary checkout to read: the layers
# degrade to absent, but inside a repository that is not the quiet normal state,
# so the helper's reason reaches stderr.
git_q clone -q --bare "$tmp/repo" "$tmp/bare.git"
git_q -C "$tmp/bare.git" worktree add -q "$tmp/bare-wt" -b bare-wt
for l in repo-tracked machine-local; do
  out="$(cd "$tmp/bare-wt" && base /bin/bash "$RESOLVER" "$l" 2>"$tmp/bare.err")"
  assert "$l in a bare repository's worktree degrades (zero exit)" 0 $?
  assert_eq "$l in a bare repository's worktree is absent" "" "$out"
  case $(cat "$tmp/bare.err") in
    *"no primary working tree"*) echo "ok: $l in a bare repository's worktree says why" ;;
    *)
      echo "FAIL: $l in a bare repository's worktree says why (stderr: $(cat "$tmp/bare.err"))" >&2
      failures=$((failures + 1))
      ;;
  esac
done

# A copy missing the root helper still honours an explicit repo root, which
# never needed the helper.
mkdir -p "$tmp/lone/scripts"
cp "$RESOLVER" "$tmp/lone/scripts/"
out="$(base PLANWRIGHT_REPO_ROOT="$tmp/repo" /bin/bash "$tmp/lone/scripts/resolve-overlay-root.sh" repo-tracked 2>/dev/null)"
assert "repo-tracked without the helper resolves an explicit repo root" 0 $?
assert_eq "repo-tracked without the helper keeps the explicit repo root" "$tmp/repo/.claude" "$out"

# Outside any git repo and with no override: both degrade to absent, quietly.
out="$(cd "$tmp" && base /bin/bash "$RESOLVER" repo-tracked 2>"$tmp/norepo.err")"
assert "repo-tracked outside a repo degrades (zero exit)" 0 $?
assert_eq "repo-tracked absent yields empty root" "" "$out"
assert_eq "repo-tracked outside a repo says nothing" "" "$(cat "$tmp/norepo.err")"

out="$(cd "$tmp" && base /bin/bash "$RESOLVER" machine-local)"
assert "machine-local outside a repo degrades (zero exit)" 0 $?
assert_eq "machine-local absent yields empty root" "" "$out"

# ---------------------------------------------------------------------------
# layer-argument validation
# ---------------------------------------------------------------------------
base /bin/bash "$RESOLVER" >/dev/null 2>&1
assert "no layer argument is a usage error" 2 $?

base /bin/bash "$RESOLVER" bogus-layer >/dev/null 2>&1
assert "unknown layer is rejected" 2 $?

for hostile in "../escape" "core/sub" "UPPER" "core layer"; do
  out="$(base /bin/bash "$RESOLVER" "$hostile" 2>/dev/null)"
  rc=$?
  assert "hostile layer name refused: $hostile" 2 "$rc"
  assert_eq "hostile layer prints nothing on stdout: $hostile" "" "$out"
done

# ---------------------------------------------------------------------------
# --contain: canonicalize-then-contain path-confinement helper (D-8, REQ-E1.5)
# ---------------------------------------------------------------------------
mkdir -p "$tmp/root/doctrine" "$tmp/outside"
echo "inside" >"$tmp/root/doctrine/ok.md"
echo "outside" >"$tmp/outside/evil.md"

# The candidate is relative to the root by contract (D-8, REQ-E1.5): --contain
# joins it onto the root, canonicalizes, and confirms containment.
out="$(base /bin/bash "$RESOLVER" --contain "$tmp/root" "doctrine/ok.md")"
assert "contained path accepted" 0 $?
assert_eq "contained path canonicalized" "$tmp/root/doctrine/ok.md" "$out"

# A not-yet-existing file whose parent is inside the root is accepted
# (confinement is checked before the read, the file need not exist yet).
out="$(base /bin/bash "$RESOLVER" --contain "$tmp/root" "doctrine/new.md")"
assert "contained nonexistent path accepted" 0 $?
assert_eq "contained nonexistent path canonicalized" "$tmp/root/doctrine/new.md" "$out"

# A ../ traversal escaping the root is rejected.
base /bin/bash "$RESOLVER" --contain "$tmp/root" "../outside/evil.md" >/dev/null 2>&1
assert "dotdot traversal rejected" 2 $?

# An absolute candidate is rejected outright — the contract requires a path
# relative to the root, and an absolute path bypasses the root join entirely.
base /bin/bash "$RESOLVER" --contain "$tmp/root" "$tmp/outside/evil.md" >/dev/null 2>&1
assert "absolute path outside root rejected" 2 $?

# An absolute candidate that *would* resolve inside the root is ALSO rejected:
# the rejection is categorical (absolute paths are not permitted), not a mere
# containment check. This is the strict-contract guard (D-8 / REQ-E1.5).
base /bin/bash "$RESOLVER" --contain "$tmp/root" "$tmp/root/doctrine/ok.md" >/dev/null 2>&1
assert "absolute path inside root rejected" 2 $?

# A symlink that escapes the root after canonicalization is rejected.
ln -s "$tmp/outside/evil.md" "$tmp/root/doctrine/escape.md"
base /bin/bash "$RESOLVER" --contain "$tmp/root" "doctrine/escape.md" >/dev/null 2>&1
assert "symlink escape rejected" 2 $?

# A symlink that stays within the root is accepted.
ln -s "$tmp/root/doctrine/ok.md" "$tmp/root/doctrine/alias.md"
out="$(base /bin/bash "$RESOLVER" --contain "$tmp/root" "doctrine/alias.md")"
assert "contained symlink accepted" 0 $?
assert_eq "contained symlink resolves to its target" "$tmp/root/doctrine/ok.md" "$out"

# A symlink within the root whose target does not yet exist but stays inside the
# root is accepted: canon_path resolves the link, then canonicalizes the
# (existing) parent of the not-yet-existing target. Exercises the symlink branch
# feeding the file-fallback branch together — confinement is checked before the
# read, so the target need not exist.
ln -s "$tmp/root/doctrine/not-created-yet.md" "$tmp/root/doctrine/dangling.md"
out="$(base /bin/bash "$RESOLVER" --contain "$tmp/root" "doctrine/dangling.md")"
assert "contained symlink to nonexistent in-root target accepted" 0 $?
assert_eq "dangling in-root symlink canonicalizes to its target" \
  "$tmp/root/doctrine/not-created-yet.md" "$out"

# A path under the filesystem root resolves correctly when the overlay root is
# "/" itself: pwd -P returns "/" (the one canonical root carrying a trailing
# slash), so the containment prefix must not become "//*" and reject real
# children. Everything absolute is under "/". The expected value is derived
# with an independent cd+pwd -P oracle rather than hardcoded: on a usr-merged
# Linux box /bin is a symlink to usr/bin (canonical /usr/bin), while on macOS
# /bin is a real directory (canonical /bin) — both must be accepted and must
# canonicalize without a "//" double slash (the relative-symlink-under-"/" join).
fsroot_child="$(cd /bin && pwd -P)"
out="$(base /bin/bash "$RESOLVER" --contain / bin)"
assert "filesystem-root containment accepts a real child" 0 $?
assert_eq "filesystem-root child canonicalized" "$fsroot_child" "$out"
case "$out" in
  //*)
    echo "FAIL: filesystem-root child has a leading double slash: $out" >&2
    failures=$((failures + 1))
    ;;
  *) echo "ok: filesystem-root child has no leading double slash" ;;
esac

# A *nonexistent* leaf directly under the filesystem root exercises canon_path's
# file-fallback concatenation (the /bin case above takes the directory branch and
# never reaches it). Its parent canonicalizes to "/", so the concatenation must
# not emit a "//leaf" double slash (F2/F3).
out="$(base /bin/bash "$RESOLVER" --contain / planwright-nonexist-leaf.md)"
assert "filesystem-root nonexistent child accepted" 0 $?
assert_eq "filesystem-root nonexistent child has no double slash" \
  "/planwright-nonexist-leaf.md" "$out"

# A sibling dir that merely shares the root's string prefix is NOT contained:
# the prefix match is boundary-aware (root + "/"), not a bare string prefix.
mkdir -p "$tmp/root-sibling"
echo "x" >"$tmp/root-sibling/evil.md"
base /bin/bash "$RESOLVER" --contain "$tmp/root" "../root-sibling/evil.md" >/dev/null 2>&1
assert "prefix-sharing sibling dir is rejected" 2 $?

# A root whose name contains glob metacharacters ([ ] ? *) must still enforce
# containment as a LITERAL prefix. The containment `case` quotes "$canon_root"
# and "$under", so bash matches their contents literally and only the explicit
# trailing '*' is a wildcard; without that quoting, a root named "g[x]r" could
# glob-match an escaping sibling "gxr". Security boundary — locked here on the
# bash 3.2 floor so a future rewrite cannot silently reintroduce a glob match.
mkdir -p "$tmp/g[x]r" "$tmp/gxr"
echo "ok" >"$tmp/g[x]r/in.md"
echo "evil" >"$tmp/gxr/evil.md"
out="$(base /bin/bash "$RESOLVER" --contain "$tmp/g[x]r" "in.md")"
assert "glob-metachar root accepts a real child" 0 $?
assert_eq "glob-metachar root child canonicalized" "$tmp/g[x]r/in.md" "$out"
base /bin/bash "$RESOLVER" --contain "$tmp/g[x]r" "../gxr/evil.md" >/dev/null 2>&1
assert "glob-metachar root rejects an escape to a glob-matching sibling" 2 $?

# --contain with a missing argument is a usage error.
base /bin/bash "$RESOLVER" --contain "$tmp/root" >/dev/null 2>&1
assert "--contain missing path is a usage error" 2 $?

# --contain against a nonexistent root is an error (the root must exist).
base /bin/bash "$RESOLVER" --contain "$tmp/no-such-root" "x" >/dev/null 2>&1
assert "--contain nonexistent root errors" 2 $?

# ---------------------------------------------------------------------------
# core: a candidate that exists but cannot be entered must be skipped
# ---------------------------------------------------------------------------
# An existing-but-unsearchable candidate (e.g. chmod 000) must not be treated as
# the resolved core root: the loop falls through to the next usable candidate
# rather than degrading core to absent (F1).
mkdir -p "$tmp/core-noexec" "$tmp/core-fallback/config" "$tmp/core-fallback/scripts"
chmod 000 "$tmp/core-noexec"
if hermetic_access_denied r "$tmp/core-noexec"; then
  out="$(base PLANWRIGHT_ROOT="$tmp/core-noexec" CLAUDE_PLUGIN_ROOT="$tmp/core-fallback" \
    /bin/bash "$RESOLVER" core 2>/dev/null)"
  rc=$?
  assert "core skips an unsearchable candidate (zero exit)" 0 "$rc"
  assert_eq "core falls through past an unsearchable dir" "$tmp/core-fallback" "$out"
else
  echo "skip: core unsearchable candidate: the running user still reads $tmp/core-noexec under mode 000"
fi
chmod 755 "$tmp/core-noexec"

# ---------------------------------------------------------------------------
# --contain: a candidate beginning with '-' is handled lexically
# ---------------------------------------------------------------------------
# A relative candidate beginning with '-' is joined onto the root before
# canonicalization, so the dash segment is interior to an absolute path and
# cd/dirname/basename (which carry the '--' option terminator) never read it as
# an option. It is rejected here because its parent does not exist under the
# root, and crucially WITHOUT leaking an "illegal option" / "invalid option"
# error from the canonicalizer (F5).
err="$(base /bin/bash "$RESOLVER" --contain "$tmp/root" "-dashleading/x" 2>&1 >/dev/null)"
rc=$?
assert "dash-leading candidate is rejected" 2 "$rc"
case "$err" in
  *"illegal option"* | *"invalid option"*)
    echo "FAIL: dash-leading path leaked an option-parsing error: $err" >&2
    failures=$((failures + 1))
    ;;
  *) echo "ok: dash-leading path handled without an option-parsing error" ;;
esac

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all resolve-overlay-root tests passed"
