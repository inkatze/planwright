#!/bin/sh
# core-install-smoke.sh: a fresh install fetches, verifies and runs the real
# core executable with no toolchain present. It installs this tree as a
# marketplace plugin in a scratch Claude directory, serves the assets
# scripts/core-dist.sh built as a fixture release (its attestation check passes
# everything; on macOS the asset carries the quarantine attribute), runs
# `--version` and `fixtures`, then requires a tampered asset be refused with
# 69, leaving nothing installed. Run it with PATH narrowed to what an adopter
# has: `go` on PATH fails it.
#
# Usage: core-install-smoke.sh <assets-dir>  (what core-dist.sh --out wrote)
# Exit codes: 0 every step held; 1 a step failed (named on stderr); 2 usage.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=core-install-smoke
die() {
  printf '%s\n' "$me: $2" >&2
  exit "$1"
}

[ $# -eq 1 ] && [ -d "$1" ] || die 2 "usage: $me <assets-dir>"
assets=$(cd -- "$1" && pwd -P) || die 2 "cannot enter $1"
src=$(cd "$(dirname "$0")/.." && pwd -P) || die 1 "cannot resolve the source tree"

if command -v go >/dev/null 2>&1; then
  die 1 "go is on PATH ($(command -v go)); run this with PATH narrowed to an adopter's tools"
fi

case $(uname -s) in Linux) os=linux ;; Darwin) os=darwin ;; *) die 1 "unsupported OS $(uname -s)" ;; esac
case $(uname -m) in
  x86_64 | amd64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) die 1 "unsupported architecture $(uname -m)" ;;
esac
version=$(sed -n 's/^  "version":[[:space:]]*"\([^"]*\)".*/\1/p' "$src/.claude-plugin/plugin.json")
asset=planwright-$version-$os-$arch
[ -f "$assets/$asset" ] || die 1 "$assets holds no $asset"

scratch=$(mktemp -d "${TMPDIR:-/tmp}/core-install-smoke.XXXXXX") || die 1 "mktemp -d failed"
trap 'rm -rf "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

inst=$scratch/claude/plugins/cache/planwright/planwright/$version
mkdir -p "$inst" || die 1 "cannot create $inst"
cp -R "$src/." "$inst/" || die 1 "cannot lay out the install"
rm -rf "$inst/.git"

# serve <dir>: the built assets as a fixture release with a pass-through
# attestation check.
serve() {
  mkdir -p -- "$1" || die 1 "cannot create $1"
  cp -- "$assets/$asset" "$assets/release.sha256" "$1/" || die 1 "cannot stage the release"
  printf '{}\n' >"$1/planwright-$version.sigstore.json"
  printf '#!/bin/sh\nexit 0\n' >"$1/attest-verify"
  chmod +x -- "$1/attest-verify"
  if [ "$os" = darwin ] && command -v xattr >/dev/null 2>&1; then
    xattr -w com.apple.quarantine '0081;00000000;core-install-smoke;' "$1/$asset" \
      || die 1 "cannot set the quarantine attribute"
  fi
}

serve "$scratch/release"
home=$scratch/claude/plugins/data/planwright-planwright/core
unset CLAUDE_PLUGIN_DATA PLANWRIGHT_CORE_HOME
export PLANWRIGHT_CORE_FIXTURE_RELEASE="$scratch/release" PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only

out=$("$inst/libexec/planwright" --version 2>"$scratch/err") \
  || die 1 "first use failed: $(cat "$scratch/err")"
[ "$out" = "planwright $version" ] || die 1 "--version printed '$out', want 'planwright $version'"
[ -x "$home/$version/$os-$arch/planwright" ] || die 1 "no executable in the derived data home $home"
printf '%s\n' "$me: fetched, verified and ran $asset"

"$inst/libexec/planwright" fixtures --root "$inst" >"$scratch/fixtures.out" 2>"$scratch/err" \
  || die 1 "the fixtures verb failed: $(tail -n 5 "$scratch/err")"
verdicts=$(wc -l <"$scratch/fixtures.out" | tr -d ' ')
[ "$verdicts" -gt 0 ] || die 1 "the fixtures verb printed no verdicts"
printf '%s\n' "$me: the fixtures verb ran ($verdicts verdicts)"

rm -rf "$home"
serve "$scratch/tampered"
printf 'tampered' >>"$scratch/tampered/$asset"
rc=0
PLANWRIGHT_CORE_FIXTURE_RELEASE="$scratch/tampered" \
  "$inst/libexec/planwright" --version >"$scratch/out" 2>"$scratch/err" || rc=$?
[ "$rc" = 69 ] || die 1 "a tampered asset exited $rc, want the reserved 69"
grep -q 'does not match the checksum pinned' "$scratch/err" \
  || die 1 "a tampered asset was refused for another reason: $(cat "$scratch/err")"
[ ! -e "$home/$version/$os-$arch/planwright" ] || die 1 "a tampered asset was installed"
printf '%s\n' "$me: a tampered $asset was refused"
