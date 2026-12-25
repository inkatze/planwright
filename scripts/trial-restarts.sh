#!/bin/sh
# trial-restarts.sh: name each live-switch slice whose shadow window merging
# this checkout's head restarts, for the check that marks a pull request.
#
# Usage: trial-restarts.sh --base <rev> [--output <file>]
#        trial-restarts.sh --say <slices>
#
# It builds the core of both trees and compares what each judges a slice's
# trial by (`planwright live-switch checks`: the digests of the slice's own
# package, of its rules and of each package that judges its differences). A
# slice whose line differs restarts. One only the head holds has no window to
# end. A base whose core has no such command cannot say, so every slice of the
# head is named. A change outside core, config, doctrine and scripts, which hold
# the core, the rules and what reads them, builds nothing.
#
# Prints one slice a line, and with --output appends `slices=<a>, <b>` to the
# file, empty when none restarts. --say prints the sentence the marking check
# shows for that list, and compares nothing.
#
# Exit: 0 compared; 1 a tree could not be built or read; 2 usage.
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

usage() {
  echo 'usage: trial-restarts.sh --base <rev> [--output <file>] | --say <slices>' >&2
  exit 2
}
die() {
  printf 'trial-restarts: %s\n' "$1" >&2
  exit 1
}

if [ "${1-}" = --say ]; then
  [ "$#" = 2 ] && [ -n "$2" ] || usage
  printf 'Merging this pull request restarts the trial of: %s\n' "$2"
  exit 0
fi

base='' output=''
while [ "$#" -gt 0 ]; do
  [ "$#" -ge 2 ] && [ -n "$2" ] || usage
  case $1 in
    --base) base=$2 ;;
    --output) output=$2 ;;
    *) usage ;;
  esac
  shift 2
done
[ -n "$base" ] || usage

root=$(git rev-parse --show-toplevel) || die 'not a git checkout'
cd "$root" || die 'the checkout cannot be entered'
base=$(git rev-parse --verify --quiet --end-of-options "$base^{commit}") || die 'the base names no commit'

tmp=$(mktemp -d "${TMPDIR:-/tmp}/trial-restarts.XXXXXX") || die 'no scratch directory'
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

# The executable of a tree, and its lines in <tree name>.checks.
checks() { # <name> <tree>
  (cd -- "$2/core" && CGO_ENABLED=0 go build -o "$tmp/$1.bin" ./cmd/planwright) || die "the $1's core does not build"
  "$tmp/$1.bin" live-switch checks --root "$2" >"$tmp/$1.checks" 2>"$tmp/$1.err"
}

git diff --name-only --no-renames "$base" HEAD -- core config doctrine scripts >"$tmp/changed" || die 'the change cannot be listed'
: >"$tmp/restarts"
if [ -s "$tmp/changed" ]; then
  checks head "$root" || die "the head's checks cannot be read: $(cat "$tmp/head.err")"
  mkdir -p "$tmp/base" || die 'no scratch directory'
  git archive --format=tar -o "$tmp/base.tar" "$base" || die 'the base cannot be read'
  tar -xf "$tmp/base.tar" -C "$tmp/base" || die 'the base cannot be unpacked'
  rc=0
  checks base "$tmp/base" || rc=$?
  case $rc in
    0) awk -F '\t' 'NR == FNR { was[$1] = $0; next } ($1 in was) && was[$1] != $0 { print $1 }' \
      "$tmp/base.checks" "$tmp/head.checks" >"$tmp/restarts" ;;
    2) awk -F '\t' '{ print $1 }' "$tmp/head.checks" >"$tmp/restarts" ;;
    *) die "the base's checks cannot be read: $(cat "$tmp/base.err")" ;;
  esac
fi

cat "$tmp/restarts" || exit 1
if [ -n "$output" ]; then
  printf 'slices=%s\n' "$(awk '{ out = out (NR > 1 ? ", " : "") $0 } END { print out }' "$tmp/restarts")" >>"$output" \
    || die 'the output cannot be written'
fi
