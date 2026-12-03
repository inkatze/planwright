#!/bin/bash
# Tests for scripts/core-dist.sh's checksum pin — every line it writes carries
# a real SHA-256, and a missing or failing hasher, or one printing no SHA-256,
# fails the build rather than write a pin without one (core-rewrite REQ-B1.7).
#
# A stub go stands in for the toolchain, so no toolchain is needed; the real
# build runs in CI's core-dist job and in check:core-pin on a release change.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-core-dist.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
D="$REPO_ROOT/scripts/core-dist.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -r "$D" ] || fail "scripts/core-dist.sh missing"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-core-dist.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT

# A stub go: `build ... -o <file>` writes a per-platform file, `list` links
# no modules, and `env GOROOT` names a root holding a LICENSE.
stub="$tmp/stub-bin"
mkdir -p "$stub" "$tmp/goroot"
printf 'Go licence\n' >"$tmp/goroot/LICENSE"
cat >"$stub/go" <<'EOF'
#!/bin/sh
case $1 in
  build)
    while [ $# -gt 0 ]; do
      case $1 in -o) o=$2; shift ;; esac
      shift
    done
    printf 'asset %s %s\n' "$GOOS" "$GOARCH" >"$o"
    ;;
  list) ;;
  env) printf '%s\n' "$STUB_GOROOT" ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$stub/go"

# A PATH of the system tools minus every hasher, for the hasher cases.
nohash="$tmp/nohash-bin"
mkdir -p "$nohash"
for d in /usr/bin /bin; do
  for f in "$d"/*; do
    n=${f##*/}
    case $n in sha256sum | shasum | shasum5* | go) continue ;; esac
    [ -e "$nohash/$n" ] || ln -s "$f" "$nohash/$n"
  done
done

run_d() {
  rc=0
  PATH="$1" STUB_GOROOT="$tmp/goroot" /bin/sh "$D" --version 1.2.3 --out "$2" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

# --- the pin holds one 64-hex sum per platform.
run_d "$stub:$nohash:$PATH" "$tmp/ok"
[ "$rc" = 0 ] || fail "build: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c '^version 1.2.3$' "$tmp/ok/release.sha256")" = 1 ] || fail "build: no version line"
lines=$(grep -Ec '^[0-9a-f]{64}  planwright-1\.2\.3-(linux|darwin)-(amd64|arm64)$' "$tmp/ok/release.sha256")
[ "$lines" = 4 ] || fail "build: $lines well-formed sum lines, want 4: $(cat "$tmp/ok/release.sha256")"

# --- no hasher on PATH fails, naming it, and writes no pin.
run_d "$stub:$nohash" "$tmp/none"
[ "$rc" = 1 ] || fail "no hasher: exit $rc, want 1"
grep -q 'SHA-256' "$tmp/err" || fail "no hasher: stderr names no hasher: $(cat "$tmp/err")"
[ ! -e "$tmp/none/release.sha256" ] || fail "no hasher: a pin was written: $(cat "$tmp/none/release.sha256")"

# --- a failing hasher, or one printing no SHA-256, fails and writes no pin.
for mode in fail junk; do
  fh="$tmp/fakehash-$mode"
  mkdir -p "$fh"
  if [ "$mode" = fail ]; then
    printf '#!/bin/sh\necho "sha256sum: read error" >&2\nexit 1\n' >"$fh/sha256sum"
  else
    # shellcheck disable=SC2016 # the stub's own $1
    printf '#!/bin/sh\necho "abc  $1"\n' >"$fh/sha256sum"
  fi
  chmod +x "$fh/sha256sum"
  run_d "$fh:$stub:$nohash" "$tmp/h-$mode"
  [ "$rc" = 1 ] || fail "hasher $mode: exit $rc, want 1"
  grep -q 'sha256sum' "$tmp/err" || fail "hasher $mode: stderr names no hasher: $(cat "$tmp/err")"
  [ ! -e "$tmp/h-$mode/release.sha256" ] || fail "hasher $mode: a pin was written: $(cat "$tmp/h-$mode/release.sha256")"
done

echo "PASS: test-core-dist.sh"
