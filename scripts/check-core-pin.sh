#!/bin/sh
# check-core-pin.sh — the committed checksum pin (core/release.sha256) is the
# one the launcher can trust (core-rewrite REQ-B1.7, D-2).
#
# Always: the pin holds one `version` line and, unless that version is
# `none` (no release pinned yet), exactly one `<sha256>  <asset>` line per
# platform scripts/core-dist.sh builds, and nothing else but comments; a
# pinned version is the manifest's.
#
# On a release change (the manifest version differs from the one at the
# merge base with --base, as on the release pull request), the pin must equal,
# byte for byte, the release.sha256 a fresh reproducible build of this tree
# writes. Otherwise the tree has moved on since the release it pins, so no
# rebuild is compared.
#
# Usage: check-core-pin.sh [--root <dir>] [--base <rev>]
#   --root  the repository to check; default the one holding this script.
#   --base  the branch a change is judged against; default origin/main.
# PLANWRIGHT_CORE_DIST names the build command in place of
#   scripts/core-dist.sh (tests); it is called as
#   `<cmd> --version <v> --out <dir>`.
# Exit codes: 0 the pin holds; 1 a finding, named on stderr; 2 usage, or the
#   base does not resolve.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=check-core-pin
platforms='linux-amd64 linux-arm64 darwin-amd64 darwin-arm64'
root='' base=origin/main
while [ $# -gt 0 ]; do
  case $1 in
    --root | --base)
      [ $# -ge 2 ] || {
        printf '%s\n' "$me: $1 needs a value" >&2
        exit 2
      }
      if [ "$1" = --root ]; then root=$2; else base=$2; fi
      shift 2
      ;;
    *)
      printf '%s\n' "usage: $me [--root <dir>] [--base <rev>]" >&2
      exit 2
      ;;
  esac
done
script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2
[ -n "$root" ] || root=$(cd "$script_dir/.." && pwd -P) || exit 2
dist=${PLANWRIGHT_CORE_DIST:-$script_dir/core-dist.sh}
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
if [ "$before" = "$current" ]; then
  printf '%s\n' "$me: pin holds (version $pinned; no release change against $base)"
  exit 0
fi

[ "$pinned" = "$current" ] \
  || fail "this change releases $current but core/release.sha256 pins $pinned; $remedy"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/check-core-pin.XXXXXX") || exit 2
trap 'rm -rf "$scratch"' EXIT
"$dist" --version "$current" --out "$scratch/dist" >"$scratch/log" 2>&1 \
  || fail "the reproducible build failed: $(tail -n 5 "$scratch/log")"
cmp -s "$scratch/dist/release.sha256" "$pin" \
  || fail "core/release.sha256 does not match a fresh build of this tree; $remedy"
printf '%s\n' "$me: pin holds (version $pinned matches a fresh build)"
