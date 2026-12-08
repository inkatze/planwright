#!/bin/sh
# core-dist.sh — build the core executable's release assets reproducibly and
# write the checksum pin the launcher verifies them against: one
# planwright-<version>-<os>-<arch> per platform from core/, with mise.toml's
# Go, no cgo, trimmed paths and no VCS stamp, so any host builds the same bytes.
#
# Usage: core-dist.sh [--version <v>] (--out <dir> | --pin)
#   --out      write the assets, release.sha256 and NOTICE into an empty <dir>
#   --pin      rewrite core/release.sha256 from a fresh build
#   --version  default the manifest's (.claude-plugin/plugin.json)
# Exit codes: 0 written; 1 a build or write failed, leaving no <dir>; 2 usage.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
# The caller's go env file, workspace, toolchain switching, flags, FIPS
# module and GODEBUG would each change what is built or listed, so none
# applies.
GOENV=off GOWORK=off GOTOOLCHAIN=local GOFLAGS='' GOFIPS140='' GODEBUG=''
export GOENV GOWORK GOTOOLCHAIN GOFLAGS GOFIPS140 GODEBUG

me=core-dist
# The Go linker ad-hoc signs darwin/arm64 itself, as Apple silicon requires.
platforms='linux/amd64 linux/arm64 darwin/amd64 darwin/arm64'
root=$(cd "$(dirname "$0")/.." && pwd -P) || exit 2

usage() {
  printf '%s\n' "usage: $me [--version <v>] (--out <dir> | --pin)" >&2
  exit 2
}

version='' out='' pin=''
while [ $# -gt 0 ]; do
  case $1 in
    --version)
      [ $# -ge 2 ] || usage
      version=$2
      shift 2
      ;;
    --out)
      [ $# -ge 2 ] || usage
      out=$2
      shift 2
      ;;
    --pin)
      pin=yes
      shift
      ;;
    *) usage ;;
  esac
done
[ -n "$out" ] && [ -n "$pin" ] && usage
[ -n "$out" ] || [ -n "$pin" ] || usage

if [ -z "$version" ]; then
  version=$(sed -n 's/^  "version":[[:space:]]*"\([^"]*\)".*/\1/p' "$root/.claude-plugin/plugin.json")
fi
case $version in
  *'
'*) version="$(printf '%s' "$version" | tr '\n' ' ')" ;;
esac
printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$' || {
  printf '%s\n' "$me: '$version' is not a release version" >&2
  exit 2
}
command -v go >/dev/null 2>&1 || {
  printf '%s\n' "$me: go is not on PATH (mise install go)" >&2
  exit 1
}
# Another toolchain builds other bytes, which would read as a stale pin.
want_go=$(sed -n 's/^go[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$root/mise.toml" | sed -n 1p)
[ -n "$want_go" ] || {
  printf '%s\n' "$me: cannot read the pinned go version from $root/mise.toml" >&2
  exit 1
}
have_go=$(go env GOVERSION) || have_go=unknown
[ "$have_go" = "go$want_go" ] || {
  printf '%s\n' "$me: go is $have_go but mise.toml pins go $want_go, which alone reproduces the pin (mise install go)" >&2
  exit 1
}

scratch='' stage='' pin_tmp=''
trap 'rm -rf ${stage:+"$stage"} ${scratch:+"$scratch"} ${pin_tmp:+"$pin_tmp"}' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
if [ -n "$pin" ]; then
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/core-dist.XXXXXX") || exit 1
  out=$scratch/dist
fi
if [ -e "$out" ] && { [ ! -d "$out" ] || [ -n "$(ls -A "$out")" ]; }; then
  printf '%s\n' "$me: --out $out must be a new or empty directory" >&2
  exit 2
fi
parent=$(dirname -- "$out") && base=$(basename -- "$out") || exit 1
mkdir -p "$parent" || exit 1
parent=$(cd "$parent" && pwd -P) || exit 1
out=$parent/$base
# Everything is written here first and renamed to <dir> whole once complete,
# so <dir> holds all of a build or nothing of it.
stage=$(mktemp -d "$parent/.core-dist.XXXXXX") || exit 1

# sha256_of <file>: its SHA-256; a missing or failing hasher, or output that
# is no SHA-256, fails naming the hasher.
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    hasher=sha256sum
  elif command -v shasum >/dev/null 2>&1; then
    hasher='shasum -a 256'
  else
    printf '%s\n' "$me: no SHA-256 tool (sha256sum or shasum) is on PATH" >&2
    return 1
  fi
  # From stdin, so the file name never reaches the output, which a hasher
  # escapes when the name holds a backslash or newline.
  # shellcheck disable=SC2086 # the hasher's command words
  sum=$($hasher <"$1") || {
    printf '%s\n' "$me: $hasher failed on $1" >&2
    return 1
  }
  sum=${sum%% *}
  case $sum in
    *[!0-9a-f]* | '') sum=bad ;;
  esac
  [ ${#sum} -eq 64 ] || {
    printf '%s\n' "$me: $hasher printed no SHA-256 for $1" >&2
    return 1
  }
  printf '%s\n' "$sum"
}

{
  printf '%s\n' '# The SHA-256 of each core executable release asset. The launcher'
  printf '%s\n' '# (libexec/planwright) verifies a fetched asset against this file, never'
  printf '%s\n' '# against a checksum served beside the asset. Written by'
  printf '%s\n' '# scripts/core-dist.sh (--out on the release pull request, --pin'
  printf '%s\n' '# locally) and checked by scripts/check-core-pin.sh; never edit it by hand.'
  printf 'version %s\n' "$version"
} >"$stage/release.sha256" || exit 1

for p in $platforms; do
  goos=${p%/*} goarch=${p#*/}
  asset=planwright-$version-$goos-$goarch
  (cd "$root/core" && CGO_ENABLED=0 GOOS=$goos GOARCH=$goarch GOFLAGS='' GOAMD64='' GOARM64='' GOEXPERIMENT='' \
    go build -trimpath -buildvcs=false \
    -ldflags "-s -w -buildid= -X main.version=$version -X github.com/inkatze/planwright/core/internal/store.release=true" \
    -o "$stage/$asset" ./cmd/planwright) || {
    printf '%s\n' "$me: building $asset failed" >&2
    exit 1
  }
  sum=$(sha256_of "$stage/$asset") || exit 1
  printf '%s  %s\n' "$sum" "$asset" >>"$stage/release.sha256" || exit 1
done

if [ -n "$pin" ]; then
  pin_tmp=$(mktemp "$root/core/.release.sha256.XXXXXX") || exit 1
  chmod 644 "$pin_tmp" && cp "$stage/release.sha256" "$pin_tmp" \
    && mv -f "$pin_tmp" "$root/core/release.sha256" || exit 1
  pin_tmp=''
  printf '%s\n' "$me: pinned planwright $version in core/release.sha256"
  exit 0
fi

# Every platform's module set, since a dependency can be linked into one
# platform's asset only.
mods=$(
  for p in $platforms; do
    (cd "$root/core" && CGO_ENABLED=0 GOOS=${p%/*} GOARCH=${p#*/} go list -deps \
      -f '{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}} {{.Dir}}{{end}}{{end}}' \
      ./cmd/planwright) || exit 1
  done
) || {
  printf '%s\n' "$me: listing the linked modules failed" >&2
  exit 1
}
mods=$(printf '%s\n' "$mods" | sort -u)
{
  printf 'planwright %s bundles the Go runtime and these modules; each licence follows.\n' "$version"
  printf '\n== Go (the runtime and standard library)\n\n'
  cat "$(go env GOROOT)/LICENSE"
} >"$stage/NOTICE" || exit 1
set -f
old_ifs=$IFS
IFS='
'
for m in $mods; do
  IFS=$old_ifs
  # Path and version hold no space; the directory may.
  mpath=${m%% *} rest=${m#* }
  mver=${rest%% *} mdir=${rest#* }
  set +f
  lic=''
  for l in "$mdir"/LICENSE "$mdir"/LICENSE.* "$mdir"/LICENSE-* "$mdir"/LICENCE "$mdir"/LICENCE.* \
    "$mdir"/COPYING "$mdir"/COPYING.*; do
    [ -f "$l" ] && lic=$l && break
  done
  [ -n "$lic" ] || {
    printf '%s\n' "$me: $mpath $mver ships no licence file" >&2
    exit 1
  }
  { printf '\n== %s %s\n\n' "$mpath" "$mver" && cat "$lic"; } >>"$stage/NOTICE" || exit 1
  set -f
done
IFS=$old_ifs
set +f

# mktemp -d made the stage 0700; the output is an ordinary directory.
chmod 755 "$stage" || exit 1
[ ! -d "$out" ] || rmdir "$out" || exit 1
mv "$stage" "$out" || exit 1
stage=''
printf '%s\n' "$me: wrote planwright $version assets to $out"
