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
# shellcheck source=tests/lib/no-timeout-path.sh
. "$here/lib/no-timeout-path.sh"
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
[ -z "${STUB_LOG-}" ] || printf '%s %s %s %s [%s] [%s] [%s]\n' "$1" "${GOENV-unset}" "${GOWORK-unset}" "${GOTOOLCHAIN-unset}" \
  "${GOFLAGS-}" "${GOFIPS140-}" "${GODEBUG-}" >>"$STUB_LOG"
case $1 in
  build)
    [ -z "${STUB_BUILD_LOG-}" ] || printf '%s/%s cgo=%s [%s] [%s] [%s] %s\n' "$GOOS" "$GOARCH" "${CGO_ENABLED-unset}" \
      "${GOAMD64-}" "${GOARM64-}" "${GOEXPERIMENT-}" "$*" >>"$STUB_BUILD_LOG"
    [ "${STUB_FAIL-}" != "$GOOS/$GOARCH" ] || exit 1
    [ -z "${STUB_SLEEP-}" ] || sleep "$STUB_SLEEP"
    while [ $# -gt 0 ]; do
      case $1 in -o) o=$2; shift ;; esac
      shift
    done
    printf 'asset %s %s\n' "$GOOS" "$GOARCH" >"$o"
    ;;
  list) [ -z "${STUB_MODULE-}" ] || printf '%s\n' "$STUB_MODULE" ;;
  env)
    case ${2-} in
      GOVERSION) printf '%s\n' "$STUB_GOVERSION" ;;
      *) printf '%s\n' "$STUB_GOROOT" ;;
    esac
    ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$stub/go"
# The stub reports the toolchain mise.toml pins unless a case says otherwise.
STUB_GOVERSION=go$(sed -n 's/^go[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$REPO_ROOT/mise.toml")
export STUB_GOVERSION

# A PATH of the system tools minus every hasher, for the hasher cases.
nohash=$(path_without "$tmp/nohash-bin" sha256sum shasum 'shasum5*' go) || fail "cannot build a PATH without hashers"

run_d() {
  rc=0
  PATH="$1" STUB_GOROOT="$tmp/goroot" /bin/sh "$D" --version 1.2.3 --out "$2" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

# --- the pin holds one 64-hex sum per platform.
run_d "$stub:$nohash:$PATH" "$tmp/ok"
[ "$rc" = 0 ] || fail "build: exit $rc: $(cat "$tmp/err")"
case $(ls -ld "$tmp/ok") in drwxr-xr-x*) ;; *) fail "build: --out is not mode 755: $(ls -ld "$tmp/ok")" ;; esac
[ "$(grep -c '^version 1.2.3$' "$tmp/ok/release.sha256")" = 1 ] || fail "build: no version line"
lines=$(grep -Ec '^[0-9a-f]{64}  planwright-1\.2\.3-(linux|darwin)-(amd64|arm64)$' "$tmp/ok/release.sha256")
[ "$lines" = 4 ] || fail "build: $lines well-formed sum lines, want 4: $(cat "$tmp/ok/release.sha256")"
# ...each the sum of the asset it names.
for p in linux-amd64 linux-arm64 darwin-amd64 darwin-arm64; do
  a=planwright-1.2.3-$p
  if command -v sha256sum >/dev/null 2>&1; then
    s=$(sha256sum "$tmp/ok/$a")
  else
    s=$(shasum -a 256 "$tmp/ok/$a")
  fi
  grep -qx "${s%% *}  $a" "$tmp/ok/release.sha256" || fail "build: the pin's sum for $a is not its asset's"
done
[ -z "$(find "$tmp" -maxdepth 2 -name '.core-dist.*')" ] || fail "build: its staging directory was left"

# --- a linked module with no licence file fails the build.
mkdir -p "$tmp/mod"
rc=0
STUB_MODULE="example.com/m v1.0.0 $tmp/mod" run_d "$stub:$nohash:$PATH" "$tmp/nolic"
[ "$rc" = 1 ] || fail "unlicensed module: exit $rc, want 1"
grep -q 'example.com/m v1.0.0 ships no licence' "$tmp/err" || fail "unlicensed module: $(cat "$tmp/err")"
! grep -qs 'example.com/m' "$tmp/nolic/NOTICE" || fail "unlicensed module: the NOTICE names it"
# ...and a licensed one lands in the NOTICE.
printf 'module licence\n' >"$tmp/mod/LICENSE"
STUB_MODULE="example.com/m v1.0.0 $tmp/mod" run_d "$stub:$nohash:$PATH" "$tmp/lic"
[ "$rc" = 0 ] || fail "licensed module: exit $rc: $(cat "$tmp/err")"
grep -q '^module licence$' "$tmp/lic/NOTICE" || fail "licensed module: the NOTICE lacks its licence"

# --- --pin writes the pin into the tree it belongs to.
mkdir -p "$tmp/tree/scripts" "$tmp/tree/core"
cp "$D" "$tmp/tree/scripts/core-dist.sh"
cp "$REPO_ROOT/mise.toml" "$tmp/tree/"
rc=0
PATH="$stub:$nohash:$PATH" STUB_GOROOT="$tmp/goroot" /bin/sh "$tmp/tree/scripts/core-dist.sh" --version 1.2.3 --pin \
  >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "--pin: exit $rc: $(cat "$tmp/err")"
diff "$tmp/tree/core/release.sha256" "$tmp/ok/release.sha256" >"$tmp/out" || fail "--pin: the pin differs from --out's: $(cat "$tmp/out")"
[ "$(ls -A "$tmp/tree/core")" = release.sha256 ] || fail "--pin: left beside the pin: $(ls -A "$tmp/tree/core")"

# --- usage errors exit 2, run from the copied tree and inside the scratch
# directory, so no regression can write into this repository. Each case names
# a valid version, so only the check under test can refuse it.
for args in '--version 1.2.3 --out x --pin' '--pin --version 1.2' '--pin --version ../1.2.3' '--version 1.2.3' '--version 1.2.3 --bogus'; do
  rc=0
  # shellcheck disable=SC2086 # the words of each case's arguments
  (cd "$tmp" && PATH="$stub:$nohash:$PATH" STUB_GOROOT="$tmp/goroot" /bin/sh "$tmp/tree/scripts/core-dist.sh" $args) >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 2 ] || fail "usage ($args): exit $rc, want 2"
  grep -q '^usage: \|is not a release version' "$tmp/err" || fail "usage ($args): refused for another reason: $(cat "$tmp/err")"
done
[ ! -e "$tmp/x" ] || fail "usage (--out x --pin): a build ran"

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
  [ -z "$(find "$tmp" -maxdepth 2 -name '.core-dist.*')" ] || fail "hasher $mode: its staging directory was left"
  if [ "$mode" = fail ]; then
    grep -q 'sha256sum failed on' "$tmp/err" || fail "hasher fail: $(cat "$tmp/err")"
  else
    grep -q 'sha256sum printed no SHA-256' "$tmp/err" || fail "hasher junk: $(cat "$tmp/err")"
  fi
done

# --- every go build and list runs with the caller's go env file, workspace,
# toolchain switching, flags, FIPS module and GODEBUG off, so none can change
# the bytes or the module list.
printf 'module licence\n' >"$tmp/mod/LICENSE"
STUB_LOG="$tmp/env.log" GOENV="$tmp/goenv" GOWORK="$tmp/go.work" GOTOOLCHAIN=go1.99.0 \
  GOFLAGS=-mod=mod GOFIPS140=latest GODEBUG=x=1 STUB_MODULE="example.com/m v1.0.0 $tmp/mod" \
  run_d "$stub:$nohash:$PATH" "$tmp/env"
[ "$rc" = 0 ] || fail "go env: exit $rc: $(cat "$tmp/err")"
grep -v '^env ' "$tmp/env.log" | grep -v ' off off local \[\] \[\] \[\]$' >"$tmp/out" && fail "go env: a call ran with the caller's settings: $(cat "$tmp/out")"
grep -q '^build ' "$tmp/env.log" || fail "go env: no build was logged"
grep -q '^list ' "$tmp/env.log" || fail "go env: no module list was logged"

# --- every platform builds without cgo, with the caller's microarchitecture
# levels and experiments cleared, paths trimmed, no VCS stamp, no build id and
# the version stamped: what lets two hosts build the same bytes.
STUB_BUILD_LOG="$tmp/build.log" CGO_ENABLED=1 GOAMD64=v3 GOARM64=v9.0 GOEXPERIMENT=boringcrypto \
  run_d "$stub:$nohash:$PATH" "$tmp/flags"
[ "$rc" = 0 ] || fail "build flags: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c '' "$tmp/build.log")" = 4 ] || fail "build flags: want 4 builds, got: $(cat "$tmp/build.log")"
for p in linux/amd64 linux/arm64 darwin/amd64 darwin/arm64; do
  grep -q "^$p cgo=0 \[\] \[\] \[\] " "$tmp/build.log" || fail "build flags: $p kept the caller's cgo or levels: $(cat "$tmp/build.log")"
done
for want in ' -trimpath ' ' -buildvcs=false ' ' -buildid= ' ' -X main.version=1.2.3' \
  ' -X github.com/inkatze/planwright/core/internal/store.release=true'; do
  [ "$(grep -c -e "$want" "$tmp/build.log")" = 4 ] || fail "build flags: not every build carries '$want': $(cat "$tmp/build.log")"
done

# --- a licence file named LICENSE-<kind>, and a module directory holding a
# space, still land in the NOTICE.
mkdir -p "$tmp/mod mit"
printf 'mit licence\n' >"$tmp/mod mit/LICENSE-MIT"
STUB_MODULE="example.com/mit v1.0.0 $tmp/mod mit" run_d "$stub:$nohash:$PATH" "$tmp/mit"
[ "$rc" = 0 ] || fail "LICENSE-MIT in a spaced path: exit $rc: $(cat "$tmp/err")"
grep -q '^mit licence$' "$tmp/mit/NOTICE" || fail "LICENSE-MIT in a spaced path: the NOTICE lacks it"

# --- an --out that already holds files is refused before any build, since
# its contents could not be replaced all at once.
mkdir -p "$tmp/full"
: >"$tmp/full/keep"
run_d "$stub:$nohash:$PATH" "$tmp/full"
[ "$rc" = 2 ] || fail "non-empty --out: exit $rc, want 2"
[ "$(ls -A "$tmp/full")" = keep ] || fail "non-empty --out: its contents changed: $(ls -A "$tmp/full")"

# --- --pin builds no NOTICE: nothing lists the linked modules.
: >"$tmp/pin.log"
rc=0
PATH="$stub:$nohash:$PATH" STUB_LOG="$tmp/pin.log" STUB_GOROOT="$tmp/goroot" \
  /bin/sh "$tmp/tree/scripts/core-dist.sh" --version 1.2.3 --pin >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "--pin without NOTICE: exit $rc: $(cat "$tmp/err")"
! grep -q '^list ' "$tmp/pin.log" || fail "--pin listed the linked modules for a NOTICE it discards"

# --- a manifest with two top-level-looking version lines is refused, not
# read as a two-line version.
mkdir -p "$tmp/tree/.claude-plugin"
printf '{\n  "version": "1.2.3",\n  "version": "9.9.9"\n}\n' >"$tmp/tree/.claude-plugin/plugin.json"
rc=0
(cd "$tmp" && PATH="$stub:$nohash:$PATH" STUB_GOROOT="$tmp/goroot" /bin/sh "$tmp/tree/scripts/core-dist.sh" --out "$tmp/twov") \
  >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "two version lines: exit $rc, want 2"
grep -q 'is not a release version' "$tmp/err" || fail "two version lines: $(cat "$tmp/err")"

# --- a failed build leaves nothing of itself in --out.
STUB_FAIL=darwin/amd64 run_d "$stub:$nohash:$PATH" "$tmp/failed"
[ "$rc" = 1 ] || fail "failed build: exit $rc, want 1"
[ ! -e "$tmp/failed" ] || fail "failed build: left $(ls -A "$tmp/failed")"

# --- a Go other than the one mise.toml pins fails naming both, rather than
# build bytes that read as a stale pin, and writes nothing.
STUB_GOVERSION=go1.0.0 run_d "$stub:$nohash:$PATH" "$tmp/othergo"
[ "$rc" = 1 ] || fail "another go: exit $rc, want 1"
grep -q "go1.0.0 but mise.toml pins go ${STUB_GOVERSION#go}" "$tmp/err" || fail "another go: $(cat "$tmp/err")"
[ -z "$(ls -A "$tmp/othergo" 2>/dev/null)" ] || fail "another go: left $(ls -A "$tmp/othergo")"

# --- an --out path a hasher would escape (a backslash) still pins, since
# each asset is hashed from stdin.
run_d "$stub:$nohash:$PATH" "$tmp/back\\slash"
[ "$rc" = 0 ] || fail "backslash out: exit $rc: $(cat "$tmp/err")"

# --- a terminated --pin run removes its scratch build.
mkdir -p "$tmp/tmpdir"
(
  PATH="$stub:$nohash:$PATH" STUB_SLEEP=2 STUB_GOROOT="$tmp/goroot" TMPDIR="$tmp/tmpdir" \
    /bin/sh "$tmp/tree/scripts/core-dist.sh" --version 1.2.3 --pin >"$tmp/out" 2>"$tmp/err" &
  pid=$!
  i=0
  while [ -z "$(ls -A "$tmp/tmpdir")" ] && [ "$i" -lt 100 ]; do
    sleep 0.05
    i=$((i + 1))
  done
  seen=no
  [ -z "$(ls -A "$tmp/tmpdir")" ] || seen=yes
  kill -TERM "$pid"
  wait "$pid"
  printf '%s %s\n' "$seen" "$?" >"$tmp/term.status"
) || :
[ "$(cat "$tmp/term.status")" = "yes 143" ] || fail "terminated --pin: scratch seen and exit status: $(cat "$tmp/term.status"), want yes 143"
[ -z "$(ls -A "$tmp/tmpdir")" ] || fail "terminated --pin left its scratch: $(ls -A "$tmp/tmpdir")"

echo "PASS: test-core-dist.sh"
