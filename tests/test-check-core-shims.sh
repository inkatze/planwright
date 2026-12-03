#!/bin/bash
# Tests for scripts/check-core-shims.sh — every scripts/<name>.sh whose body
# moved into the core is a shim that execs the stable command name
# (core-rewrite REQ-B1.5).
#
# Each case builds a small tree; the real tree is covered by
# `mise run check:core-shims`.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-check-core-shims.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
G="$REPO_ROOT/scripts/check-core-shims.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$G" ] || fail "scripts/check-core-shims.sh missing or not executable"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-check-core-shims.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT

# new_tree <dir>: the launcher, one ordinary script, and one good shim.
new_tree() {
  mkdir -p "$1/bin" "$1/scripts"
  cp "$REPO_ROOT/bin/planwright" "$1/bin/"
  printf '#!/bin/sh\necho plain\n' >"$1/scripts/plain.sh"
  cat >"$1/scripts/replay.sh" <<'EOF'
#!/bin/sh
# planwright-core-shim: replay
# Replays a window of recorded prompts through the core.
bin=$(cd "$(dirname "$0")/../bin" && pwd -P) || exit 69
PATH=$bin:$PATH
export PATH
exec planwright replay "$@"
EOF
  chmod +x "$1/scripts/plain.sh" "$1/scripts/replay.sh"
}

run_g() {
  rc=0
  "$G" --root "$1" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

# --- a tree of good shims passes.
new_tree "$tmp/ok"
run_g "$tmp/ok"
[ "$rc" = 0 ] || fail "good tree: exit $rc: $(cat "$tmp/err")"

# --- a shim that execs the executable by its versioned path fails.
new_tree "$tmp/bypass"
cat >"$tmp/bypass/scripts/replay.sh" <<'EOF'
#!/bin/sh
# planwright-core-shim: replay
exec "$HOME/.claude/plugins/data/planwright-planwright/core/1.0.0/linux-amd64/planwright" replay "$@"
EOF
run_g "$tmp/bypass"
[ "$rc" = 1 ] || fail "bypassing shim: exit $rc, want 1"
grep -q 'scripts/replay.sh' "$tmp/err" || fail "bypassing shim: the finding does not name the file"

# --- a shim doing anything beside the exec fails.
new_tree "$tmp/extra"
awk '{ print } /^export PATH$/ { print "rm -f \"$HOME/x\"" }' "$tmp/extra/scripts/replay.sh" >"$tmp/s"
mv "$tmp/s" "$tmp/extra/scripts/replay.sh"
run_g "$tmp/extra"
[ "$rc" = 1 ] || fail "shim with an extra command: exit $rc, want 1"

# --- a shim exec'ing a verb other than its marker names fails.
new_tree "$tmp/verb"
sed 's/^exec planwright replay/exec planwright fixtures/' "$tmp/verb/scripts/replay.sh" >"$tmp/s"
mv "$tmp/s" "$tmp/verb/scripts/replay.sh"
run_g "$tmp/verb"
[ "$rc" = 1 ] || fail "shim with a mismatched verb: exit $rc, want 1"

# --- a shim resolving the launcher from PATH alone (no ../bin) fails: it
# could reach another install's launcher and its version check.
new_tree "$tmp/path"
grep -v '^bin=\|^PATH=\|^export PATH' "$tmp/path/scripts/replay.sh" >"$tmp/s"
mv "$tmp/s" "$tmp/path/scripts/replay.sh"
run_g "$tmp/path"
[ "$rc" = 1 ] || fail "shim without its own bin: exit $rc, want 1"

# --- a malformed marker fails rather than being skipped.
new_tree "$tmp/marker"
sed 's/^# planwright-core-shim: replay$/# planwright-core-shim: Replay;rm/' "$tmp/marker/scripts/replay.sh" >"$tmp/s"
mv "$tmp/s" "$tmp/marker/scripts/replay.sh"
run_g "$tmp/marker"
[ "$rc" = 1 ] || fail "malformed marker: exit $rc, want 1"

# --- no launcher, or one not executable, fails closed.
new_tree "$tmp/nolauncher"
chmod -x "$tmp/nolauncher/bin/planwright"
run_g "$tmp/nolauncher"
[ "$rc" = 1 ] || fail "launcher not executable: exit $rc, want 1"

# --- a shim runs through the launcher: with a fixture release served, the
# good shim reaches the verb.
case $(uname -s) in Linux) os=linux ;; Darwin) os=darwin ;; esac
case $(uname -m) in x86_64 | amd64) arch=amd64 ;; *) arch=arm64 ;; esac
t="$tmp/run"
new_tree "$t"
mkdir -p "$t/.claude-plugin" "$t/rel"
cp "$REPO_ROOT/scripts/lock-lib.sh" "$t/scripts/"
printf '{\n  "name": "planwright",\n  "version": "1.0.0"\n}\n' >"$t/.claude-plugin/plugin.json"
cat >"$t/rel/planwright-1.0.0-$os-$arch" <<'EOF'
#!/bin/sh
case $1 in --version) echo "planwright 1.0.0" ;; *) echo "verb: $*" ;; esac
EOF
printf '{}\n' >"$t/rel/planwright-1.0.0.sigstore.json"
printf '#!/bin/sh\nexit 0\n' >"$t/rel/attest-verify"
chmod +x "$t/rel/attest-verify"
if command -v sha256sum >/dev/null 2>&1; then
  s=$(sha256sum "$t/rel/planwright-1.0.0-$os-$arch" | awk '{print $1}')
else
  s=$(shasum -a 256 "$t/rel/planwright-1.0.0-$os-$arch" | awk '{print $1}')
fi
printf 'version 1.0.0\n%s  planwright-1.0.0-%s-%s\n' "$s" "$os" "$arch" >"$t/rel/release.sha256"
out=$(PATH=/usr/bin:/bin PLANWRIGHT_CORE_HOME="$tmp/home" PLANWRIGHT_CORE_FIXTURE_RELEASE="$t/rel" \
  "$t/scripts/replay.sh" --window 1h) || fail "shim through the launcher: exit $?"
[ "$out" = "verb: replay --window 1h" ] || fail "shim through the launcher printed: $out"

echo "PASS: test-check-core-shims.sh"
