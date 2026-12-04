#!/bin/sh
# check-core-pin.sh — the committed checksum pin (core/release.sha256) is the
# one the launcher can trust: one `version` line (the manifest's, or `none`)
# and, unless none, one `<sha256>  <asset>` line per core-dist.sh platform.
# On a release change (the manifest version differs from the --base merge
# base's) it must equal a reproducible build's release.sha256 byte for byte;
# otherwise it must be the merge base's, since only a release rewrites it.
#
# Usage: check-core-pin.sh [--root <dir>] [--base <rev>] [--dist <dir>]
#   --base defaults to origin/main; --dist compares a core-dist.sh --out build.
#   PLANWRIGHT_CORE_PIN_BUILD=status defers the rebuild to the core-pin status.
# Exit codes: 0 holds; 1 a finding, on stderr; 2 usage, bad base, failed build.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=check-core-pin
platforms='linux-amd64 linux-arm64 darwin-amd64 darwin-arm64'
root='' base=origin/main dist_dir=''
while [ $# -gt 0 ]; do
  case $1 in
    --root | --base | --dist)
      [ $# -ge 2 ] || {
        printf '%s\n' "$me: $1 needs a value" >&2
        exit 2
      }
      case $1 in
        --root) root=$2 ;;
        --base) base=$2 ;;
        *) dist_dir=$2 ;;
      esac
      shift 2
      ;;
    *)
      printf '%s\n' "usage: $me [--root <dir>] [--base <rev>] [--dist <dir>]" >&2
      exit 2
      ;;
  esac
done
script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2
[ -n "$root" ] || root=$(cd "$script_dir/.." && pwd -P) || exit 2
# A test-only stand-in for the build, called as `<cmd> --version <v> --out
# <dir>`; release-publish.sh unsets it so a publish always builds for real.
dist=${PLANWRIGHT_CORE_DIST:-$root/scripts/core-dist.sh}
pin=$root/core/release.sha256
remedy='run scripts/core-dist.sh --pin (mise run core:pin) and commit core/release.sha256'

fail() {
  printf '%s\n' "$me: $*" >&2
  exit 1
}

# manifest_version: the top-level version of a manifest on stdin.
manifest_version() {
  sed -n 's/^  "version":[[:space:]]*"\([^"]*\)".*/\1/p' | sed -n 1p
}

[ -r "$pin" ] || fail "core/release.sha256 is missing"
[ -r "$root/.claude-plugin/plugin.json" ] || fail "the manifest .claude-plugin/plugin.json is missing"
current=$(manifest_version <"$root/.claude-plugin/plugin.json")
[ -n "$current" ] || fail "the manifest carries no version"

[ "$(grep -c '^version ' "$pin")" = 1 ] || fail "core/release.sha256 must hold exactly one version line"
pinned=$(awk '$1 == "version" { print $2 }' "$pin")
entries=$(grep -v '^#' "$pin" | grep -v '^version ' | grep -v '^[[:space:]]*$')
if [ "$pinned" = none ]; then
  [ -z "$entries" ] || fail "core/release.sha256 pins no version but carries asset lines"
else
  [ "$pinned" = "$current" ] \
    || fail "core/release.sha256 pins $pinned but the manifest is $current; $remedy"
  want=''
  for p in $platforms; do
    want="$want$p
"
  done
  got=$(printf '%s\n' "$entries" | awk -v v="$pinned" '
    $1 ~ /^[0-9a-f]+$/ && length($1) == 64 && NF == 2 && index($2, "planwright-" v "-") == 1 {
      print substr($2, length("planwright-" v "-") + 1); next
    }
    { print "BAD:" $0 }')
  [ "$(printf '%s\n' "$got" | sort)" = "$(printf '%s' "$want" | sort)" ] \
    || fail "core/release.sha256 must hold exactly one <sha256>  planwright-$pinned-<platform> line for each of: $platforms"
fi

git -C "$root" rev-parse -q --verify "$base^{commit}" >/dev/null 2>&1 || {
  printf '%s\n' "$me: the base $base does not resolve; fetch it or pass --base" >&2
  exit 2
}
mb=$(git -C "$root" merge-base "$base" HEAD) || {
  printf '%s\n' "$me: no merge base between $base and HEAD" >&2
  exit 2
}
before=$(git -C "$root" show "$mb:.claude-plugin/plugin.json" | manifest_version)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/check-core-pin.XXXXXX") || exit 2
trap 'rm -rf "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
if [ "$before" = "$current" ]; then
  if git -C "$root" cat-file -e "$mb:core/release.sha256" 2>/dev/null; then
    git -C "$root" show "$mb:core/release.sha256" >"$scratch/base-pin" || exit 2
    cmp -s "$scratch/base-pin" "$pin" \
      || fail "core/release.sha256 differs from the merge base's with $base, but only a release change rewrites it; restore it with git checkout $mb -- core/release.sha256"
  else
    [ "$pinned" = none ] \
      || fail "core/release.sha256 pins $pinned, but the merge base with $base has no pin and this change releases nothing; introduce it as 'version none'"
  fi
  printf '%s\n' "$me: pin holds (version $pinned; no release change against $base)"
  exit 0
fi

[ "$pinned" = "$current" ] \
  || fail "this change releases $current but core/release.sha256 pins $pinned; $remedy"
if [ -n "$dist_dir" ]; then
  [ -r "$dist_dir/release.sha256" ] || {
    printf '%s\n' "$me: $dist_dir holds no release.sha256, so the pin cannot be judged" >&2
    exit 2
  }
  cmp -s "$dist_dir/release.sha256" "$pin" \
    || fail "core/release.sha256 does not match the build in $dist_dir; $remedy"
  printf '%s\n' "$me: pin holds (version $pinned matches the build in $dist_dir)"
  exit 0
fi
if [ "${PLANWRIGHT_CORE_PIN_BUILD:-}" = status ]; then
  printf '%s\n' "$me: pin is well formed for $pinned; its rebuild is left to the release PR's core-pin status"
  exit 0
fi
"$dist" --version "$current" --out "$scratch/dist" >"$scratch/log" 2>&1 || {
  printf '%s\n' "$me: the reproducible build failed, so the pin cannot be judged: $(tail -n 5 "$scratch/log")" >&2
  exit 2
}
cmp -s "$scratch/dist/release.sha256" "$pin" \
  || fail "core/release.sha256 does not match a fresh build of this tree; $remedy"
printf '%s\n' "$me: pin holds (version $pinned matches a fresh build)"
