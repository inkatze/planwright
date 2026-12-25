#!/bin/bash
# Write config/test-group-speeds.tsv: how fast each shard of main's recent ci
# runs ran, measured against the duration table, for check-test-time.sh to
# compare a run with. refresh-test-durations-ci.sh calls it after every table
# refresh, because the speeds only mean something against that table.
#
# Usage: refresh-test-group-speeds.sh [--durations <path>] [--out <path>] <run-dir>...
#   Each run directory is as `gh run download` leaves it, its name the run id.
# Exit: 0 written · 2 usage, or a run whose speeds cannot be measured
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

self_dir="$(cd "$(dirname "$0")" && pwd -P)"
durations="$self_dir/../config/test-durations.tsv"
out="$self_dir/../config/test-group-speeds.tsv"

die() {
  printf 'refresh-test-group-speeds: %s\n' "$1" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --durations | --out)
      [ "$#" -ge 2 ] || die "$1 needs a value"
      if [ "$1" = --out ]; then out="$2"; else durations="$2"; fi
      shift 2
      ;;
    -*) die "unknown option (see the header)" ;;
    *) break ;;
  esac
done
[ "$#" -gt 0 ] || die "a run directory is required"
[ -f "$durations" ] && [ -r "$durations" ] || die "duration table not readable"
[ ! -d "$out" ] || die "--out is a directory"
case "$durations" in /*) ;; *) durations="./$durations" ;; esac

tmp="$(mktemp "$out.XXXXXX")" || die "could not stage the table"
trap 'rm -f "$tmp"' EXIT
{
  printf '%s\n' \
    "# How fast each shard of main's recent ci runs ran: one row per run, one speed" \
    "# per shard in file-name order (1, 10, 2 and so on), 1 being the times in" \
    "# config/test-durations.tsv and 2 twice as slow." \
    "# check:test-time compares a run's shards with these. Generated with that table" \
    "# by mise run test:refresh-durations; regenerate both rather than hand-edit."
  printf 'runs\t%s\n' "$#"
  for run in "$@"; do
    id="${run%/}"
    id="${id##*/}"
    case "$id" in '' | *[!0-9]*) die "a run directory is not named by its run id" ;; esac
    row="$(GS_DURATIONS="$durations" awk -f "$self_dir/group-speeds.awk" "${run%/}"/timing-report-*/timing-report.tsv \
      | awk -F'\t' '
        $2 == 0 { next }
        $6 == "-" || $6 + 0 <= 0 || $4 * 2 < $3 { bad = 1 }
        { printf "\t%.3f", $6; n++ }
        END { exit bad || !n }')" || die "run $id: its speeds could not be measured"
    printf 'run\t%s%s\n' "$id" "$row"
  done
} >"$tmp" || die "could not write the table"
if ! chmod 644 "$tmp" || ! mv -f "$tmp" "$out"; then
  die "could not write the table"
fi
echo "refresh-test-group-speeds: wrote $# run(s)"
