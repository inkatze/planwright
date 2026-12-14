#!/bin/sh
# core-install-smoke.sh: a fresh install fetches, verifies and runs the real
# core executable with no toolchain present. It installs this tree as a
# marketplace plugin in a scratch Claude directory, serves the assets
# scripts/core-dist.sh built as a fixture release (its attestation check passes
# everything; on macOS the asset carries the quarantine attribute), runs
# `--version` and `fixtures`, then requires a tampered asset be refused with
# 69, leaving nothing installed. Run it with PATH narrowed to what an adopter
# has: `go` on PATH fails it. The first run, and on macOS a run of the
# installed executable with the quarantine attribute set again, must start
# and answer --version within the --first-run-bound seconds the job names
# (default 60).
#
# Usage: core-install-smoke.sh [--first-run-bound <seconds>] <assets-dir>
#   (<assets-dir>: what core-dist.sh --out wrote)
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

bound=60
if [ "${1-}" = --first-run-bound ]; then
  [ $# -ge 2 ] || die 2 "usage: $me [--first-run-bound <seconds>] <assets-dir>"
  case $2 in
    '' | *[!0-9]*) die 2 "--first-run-bound takes a whole number of seconds, not '$2'" ;;
    *[!0]*) ;;
    *) die 2 "--first-run-bound takes a whole number of seconds, not '$2'" ;;
  esac
  bound=$2
  shift 2
fi
[ $# -eq 1 ] && [ -d "$1" ] || die 2 "usage: $me [--first-run-bound <seconds>] <assets-dir>"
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
# Without it the quarantined first run would be skipped, not failed.
if [ "$os" = darwin ] && ! command -v xattr >/dev/null 2>&1; then
  die 1 "xattr is needed on macOS to set the quarantine attribute"
fi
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
  if [ "$os" = darwin ]; then
    xattr -w com.apple.quarantine '0081;00000000;core-install-smoke;' "$1/$asset" \
      || die 1 "cannot set the quarantine attribute"
  fi
}

serve "$scratch/release"
home=$scratch/claude/plugins/data/planwright-planwright/core
unset CLAUDE_PLUGIN_DATA PLANWRIGHT_CORE_HOME
export PLANWRIGHT_CORE_FIXTURE_RELEASE="$scratch/release" PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only

# first_run <what> <command...>: run it, its stdout to $scratch/out, failing
# the smoke when it has not finished within the bound.
first_run() {
  fr_what=$1
  shift
  "$@" >"$scratch/out" 2>"$scratch/err" &
  fr_pid=$!
  fr_waited=0
  while kill -0 "$fr_pid" 2>/dev/null; do
    if [ "$fr_waited" -ge "$bound" ]; then
      kill -TERM "$fr_pid" 2>/dev/null
      sleep 1
      kill -KILL "$fr_pid" 2>/dev/null
      die 1 "$fr_what did not start within ${bound}s"
    fi
    sleep 1
    fr_waited=$((fr_waited + 1))
  done
  wait "$fr_pid" || die 1 "$fr_what failed: $(cat "$scratch/err")"
}
first_run "the first run of $asset" "$inst/libexec/planwright" --version
out=$(cat "$scratch/out")
[ "$out" = "planwright $version" ] || die 1 "--version printed '$out', want 'planwright $version'"
exe=$home/$version/$os-$arch/planwright
[ -x "$exe" ] || die 1 "no executable in the derived data home $home"
printf '%s\n' "$me: fetched, verified and ran $asset"
if [ "$os" = darwin ]; then
  xattr -w com.apple.quarantine '0081;00000000;core-install-smoke;' "$exe" \
    || die 1 "cannot set the quarantine attribute on $exe"
  first_run "$exe with the quarantine attribute set" "$exe" --version
  [ "$(cat "$scratch/out")" = "planwright $version" ] || die 1 "the quarantined $exe printed '$(cat "$scratch/out")'"
  # Back to the state the launcher leaves it in, for the steps below.
  xattr -d com.apple.quarantine "$exe" || die 1 "cannot clear the quarantine attribute on $exe"
  printf '%s\n' "$me: $asset started within ${bound}s with the quarantine attribute set"
fi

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
