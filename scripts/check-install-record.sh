#!/bin/sh
# check-install-record.sh — the fresh-machine install record
# (docs/core-rewrite/install-record.md) is committed and names the machine
# and the date of its run, on lines of the form
#   **Machine:** <what the machine is>
#   **Date:** <YYYY-MM-DD>
# The record is the manual check the CI install jobs cannot replace; this
# check confirms only that it is there and complete, not that it is true.
#
# Usage: check-install-record.sh [--root <dir>]   (default: this script's repo)
# Exit codes: 0 the record is complete; 1 findings, on stderr; 2 usage.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=check-install-record
root=''
while [ $# -gt 0 ]; do
  case $1 in
    --root)
      [ $# -ge 2 ] || {
        printf '%s\n' "$me: --root needs a directory" >&2
        exit 2
      }
      root=$2
      shift 2
      ;;
    *)
      printf '%s\n' "usage: $me [--root <dir>]" >&2
      exit 2
      ;;
  esac
done
if [ -z "$root" ]; then
  root=$(cd "$(dirname "$0")/.." && pwd -P) || exit 2
fi
rel=docs/core-rewrite/install-record.md
f=$root/$rel
if [ ! -f "$f" ] || [ ! -r "$f" ]; then
  printf '%s\n' "$me: $rel is missing: commit the fresh-machine install record" >&2
  exit 1
fi
findings=0
grep -Eq '^\*\*Machine:\*\*[[:space:]]*[^[:space:]]' "$f" || {
  printf '%s\n' "$me: $rel names no machine (a '**Machine:** <machine>' line)" >&2
  findings=$((findings + 1))
}
grep -Eq '^\*\*Date:\*\*[[:space:]]*[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])[[:space:]]*$' "$f" || {
  printf '%s\n' "$me: $rel names no date (a '**Date:** YYYY-MM-DD' line)" >&2
  findings=$((findings + 1))
}
[ "$findings" -eq 0 ] || exit 1
printf '%s\n' "$me: $rel names its machine and date"
