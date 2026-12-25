#!/bin/bash
# Refresh config/test-durations.tsv from the shard timing reports of the last
# K main ci runs whose shard jobs all passed (the check verdict is not
# required: a run the timing gate failed still timed a green suite). Each
# run's reports merge into one whole-suite source, skipped unless they are
# shards 1..N of one N, each once; refresh-test-durations.sh then takes each
# file's median over the runs (fewer than K within 4K completed runs warns).
# The runs' shard speeds against that table go to test-group-speeds.tsv beside
# it (refresh-test-group-speeds.sh). The two are only good as a pair, so
# neither is replaced until both are made.
#
# Usage: refresh-test-durations-ci.sh [--runs <K>] [--from <dir>]
#          [--suite <dir>] [--out <path>]
#   --runs K (default 15); --from reads runs already downloaded, one directory
#   per run, named by its run id, holding what `gh run download` leaves;
#   --suite is the test directory, --out the duration table to write.
# Exit: 0 written · 2 usage, gh failure, no usable run, or a refused refresh
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

self_dir="$(cd "$(dirname "$0")" && pwd -P)"

die() {
  printf 'refresh-test-durations-ci: %s\n' "$1" >&2
  exit 2
}

runs=15
from=""
table="$self_dir/../config/test-durations.tsv"
pass=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --runs | --from | --suite | --out)
      [ "$#" -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --runs) runs="$2" ;;
        --from) from="$2" ;;
        --suite) pass=("$1" "$2") ;;
        --out)
          if [ -z "$2" ] || [ -d "$2" ]; then die "--out needs a path that is not a directory"; fi
          table="$2"
          ;;
      esac
      shift 2
      ;;
    --help | -h)
      sed -n '2,/^set -u$/{/^set -u$/d;s/^# \{0,1\}//;p;}' "$0"
      exit 0
      ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
done
case "$runs" in
  '' | *[!0-9]* | 0*) die "--runs must be a positive whole number" ;;
esac

work="$(mktemp -d "${TMPDIR:-/tmp}/refresh-test-durations-ci.XXXXXX")" \
  || die "could not create a temporary directory"
new_table=""
new_speeds=""
trap 'rm -rf "$work"; rm -f ${new_table:+"$new_table"} ${new_speeds:+"$new_speeds"}' EXIT

scanned=0
if [ -z "$from" ]; then
  scanned=1
  command -v gh >/dev/null 2>&1 || die "gh is required (or pass --from)"
  from="$work/runs"
  mkdir -p "$from"
  # Cancelled and in-progress runs carry no complete set of reports, so the
  # scan reads past them, up to a bound.
  ids="$(gh run list --workflow ci.yml --branch main --event push --status completed \
    --limit "$((runs * 4))" --json databaseId --jq '.[].databaseId')" \
    || die "gh run list failed"
  got=0
  for id in $ids; do
    [ "$got" -lt "$runs" ] || break
    case "$id" in
      '' | *[!0-9]*) continue ;;
    esac
    verdicts="$(gh run view "$id" --json jobs \
      --jq '[.jobs[] | select(.name | startswith("test (shard ")) | .conclusion] | if length == 0 then "none" elif all(. == "success") then "green" else "red" end')" \
      || die "gh run view $id failed"
    [ "$verdicts" = green ] || continue
    gh run download "$id" --pattern 'timing-report-*' --dir "$from/$id" >/dev/null \
      || die "gh run download $id failed"
    got=$((got + 1))
  done
fi
[ -d "$from" ] || die "not a directory: $from"

srcs=()
used=()
n=0
for run in "$from"/*/; do
  [ -d "$run" ] || continue
  run="${run%/}"
  name="${run##*/}"
  n=$((n + 1))
  merged="$work/merged-$n.tsv"
  set -- "$run"/timing-report-*/timing-report.tsv
  if [ ! -f "$1" ]; then
    echo "refresh-test-durations-ci: run $name: no timing reports, skipped" >&2
    continue
  fi
  if why="$(RD_MERGED="$merged" awk -F'\t' '
    FNR == 1 {
      sh = ""
      for (i = 3; i <= NF; i++) if ($i ~ /^shard=[0-9]+\/[0-9]+$/) sh = substr($i, 7)
      if ($1 != "planwright-test-timing" || $2 != "2" || sh == "") { print "a report is not a version 2 shard report"; bad = 1; exit }
      split(sh, p, "/")
      if (total == "") total = p[2]
      if (p[2] != total) { print "its reports disagree on the shard count"; bad = 1; exit }
      if (p[1] in seen) { print "shard " p[1] " appears twice"; bad = 1; exit }
      seen[p[1]] = 1
      next
    }
    $1 == "file" { rows = rows $0 "\n"; next }
    $1 == "suite" && $2 == "wall" { wall += $3 }
    END {
      if (bad) exit 1
      for (s = 1; s <= total; s++) if (!(s in seen)) { print "shard " s " of " total " is missing"; exit 1 }
      printf "planwright-test-timing\t2\tmerged=%s\n%ssuite\twall\t%.3f\n", total, rows, wall > ENVIRON["RD_MERGED"]
    }
  ' "$@" 2>&1)"; then
    srcs+=("$merged")
    used+=("$run")
  else
    echo "refresh-test-durations-ci: run $name: ${why:-its reports could not be read}, skipped" >&2
  fi
done
[ "${#srcs[@]}" -gt 0 ] || die "no run with a complete set of shard reports"
if [ "$scanned" -eq 1 ] && [ "${#srcs[@]}" -lt "$runs" ]; then
  echo "refresh-test-durations-ci: WARNING: only ${#srcs[@]} of the $runs requested runs were usable within the last $((runs * 4)) completed main runs; the medians rest on fewer runs" >&2
fi

speeds="$(dirname -- "$table")/test-group-speeds.tsv"
new_table="$(mktemp "$table.XXXXXX")" || die "could not stage the duration table"
new_speeds="$(mktemp "$speeds.XXXXXX")" || die "could not stage the speed table"
/bin/bash "$self_dir/refresh-test-durations.sh" ${pass[@]+"${pass[@]}"} --out "$new_table" "${srcs[@]}" \
  || die "neither table was replaced"
/bin/bash "$self_dir/refresh-test-group-speeds.sh" --durations "$new_table" --out "$new_speeds" "${used[@]}" \
  || die "neither table was replaced"
mv -f "$new_table" "$table" || die "could not write the duration table; neither table was replaced"
mv -f "$new_speeds" "$speeds" || die "could not write the speed table; the duration table is already new, so restore it"
echo "refresh-test-durations-ci: replaced the duration table and the speed table beside it"
