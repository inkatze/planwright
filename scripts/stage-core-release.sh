#!/bin/sh
# stage-core-release.sh: build the core executable from this tree for the
# host and lay it out as a test-only fixture release (docs/core-rewrite/
# delivery.md, "Testing against a local release"), so the shell suite runs
# the shims against the code under test. Its attestation check passes
# everything; it is honoured only beside PLANWRIGHT_CORE_FIXTURE_OPT_IN.
#
# Usage: stage-core-release.sh <out-dir>  (a new or empty directory)
# Exit codes: 0 staged; 1 the build or a write failed; 2 usage.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=stage-core-release
die() {
  printf '%s\n' "$me: $2" >&2
  exit "$1"
}

[ $# -eq 1 ] || die 2 "usage: $me <out-dir>"
out=$1
if [ -e "$out" ]; then
  [ -d "$out" ] && [ ! -L "$out" ] && [ -z "$(ls -A "$out")" ] || die 2 "$out must be a new or empty directory"
fi
root=$(cd "$(dirname "$0")/.." && pwd -P) || die 1 "cannot resolve the source tree"
command -v go >/dev/null 2>&1 || die 1 "go is not on PATH, so the core cannot be built (mise install provides it)"

version=$(sed -n 's/^  "version":[[:space:]]*"\([^"]*\)".*/\1/p' "$root/.claude-plugin/plugin.json")
[ -n "$version" ] || die 1 "the manifest names no version"
case $(uname -s) in Linux) os=linux ;; Darwin) os=darwin ;; *) die 1 "no core is built for $(uname -s)" ;; esac
case $(uname -m) in
  x86_64 | amd64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) die 1 "no core is built for $(uname -m)" ;;
esac
asset=planwright-$version-$os-$arch

mkdir -p "$out" || die 1 "cannot create $out"
(cd "$root/core" && CGO_ENABLED=0 GOFLAGS=-mod=readonly go build -trimpath \
  -ldflags "-X main.version=$version" -o "$out/$asset" ./cmd/planwright) || die 1 "the core did not build"
if command -v sha256sum >/dev/null 2>&1; then
  sum=$(sha256sum <"$out/$asset") || die 1 "cannot hash $asset"
else
  sum=$(shasum -a 256 <"$out/$asset") || die 1 "cannot hash $asset"
fi
{
  printf 'version %s\n' "$version"
  printf '%s  %s\n' "${sum%% *}" "$asset"
} >"$out/release.sha256" || die 1 "cannot write the pin"
printf '{}\n' >"$out/planwright-$version.sigstore.json" || die 1 "cannot write the bundle"
printf '#!/bin/sh\nexit 0\n' >"$out/attest-verify" || die 1 "cannot write attest-verify"
chmod +x "$out/attest-verify" || die 1 "cannot write attest-verify"
