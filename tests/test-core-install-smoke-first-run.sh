#!/bin/bash
# Tests for scripts/core-install-smoke.sh's first-run bound (core-rewrite
# REQ-B1.13): the macOS job names a time within which the fetched executable
# must start, and the smoke fails on one that does not. A fixture asset whose
# --version never returns stands in for an executable Gatekeeper holds.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-core-install-smoke-first-run.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
# shellcheck source=tests/lib/no-timeout-path.sh
. "$here/lib/no-timeout-path.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
S="$REPO_ROOT/scripts/core-install-smoke.sh"
unset CLAUDE_PLUGIN_DATA PLANWRIGHT_CORE_HOME PLANWRIGHT_CORE_FIXTURE_RELEASE PLANWRIGHT_CORE_FIXTURE_BOUND

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-core-install-smoke-first-run.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT

case $(uname -s) in Linux) os=linux ;; Darwin) os=darwin ;; *) fail "unsupported host" ;; esac
case $(uname -m) in
  x86_64 | amd64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) fail "unsupported arch" ;;
esac
version=$(sed -n 's/^  "version":[[:space:]]*"\([^"]*\)".*/\1/p' "$REPO_ROOT/.claude-plugin/plugin.json")
asset=planwright-$version-$os-$arch
nogo=$(path_without "$tmp/nogo-bin" go) || fail "cannot build a PATH without go"

sha() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

# An asset that never answers --version.
mkdir -p "$tmp/assets"
printf '#!/bin/sh\nexec sleep 30\n' >"$tmp/assets/$asset"
chmod +x "$tmp/assets/$asset"
printf 'version %s\n%s  %s\n' "$version" "$(sha "$tmp/assets/$asset")" "$asset" >"$tmp/assets/release.sha256"

start=$(date +%s)
rc=0
PATH=$nogo /bin/sh "$S" --first-run-bound 2 "$tmp/assets" >"$tmp/out" 2>"$tmp/err" || rc=$?
took=$(($(date +%s) - start))
[ "$rc" = 1 ] || fail "an executable that never starts: exit $rc, want 1: $(cat "$tmp/err")"
grep -q 'did not start within 2s' "$tmp/err" || fail "the failure does not name the bound: $(cat "$tmp/err")"
[ "$took" -lt 15 ] || fail "the bound did not stop the first run (${took}s)"

# The bound is a whole number of seconds.
rc=0
PATH=$nogo /bin/sh "$S" --first-run-bound soon "$tmp/assets" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "a malformed bound: exit $rc, want 2"
# ...of at least one: a zero bound, however written, would fail every run.
for zero in 0 00; do
  rc=0
  PATH=$nogo /bin/sh "$S" --first-run-bound "$zero" "$tmp/assets" >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 2 ] || fail "a bound of '$zero': exit $rc, want 2"
done

# The macOS job names its bound.
# shellcheck disable=SC2016 # the workflow's own text, matched literally
grep -q 'core-install-smoke.sh --first-run-bound [0-9][0-9]* "$RUNNER_TEMP/core-release"' "$REPO_ROOT/.github/workflows/ci.yml" \
  || fail "the macos-smoke job does not name a first-run bound"

echo "PASS: test-core-install-smoke-first-run"
