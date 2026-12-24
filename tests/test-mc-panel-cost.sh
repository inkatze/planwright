#!/bin/bash
# Tests for what one panel digest costs (scripts/mc-panel.sh digest, which the
# panel asks for every few seconds): the number of programs it starts does not
# grow with the rows of any store it reads, and the configuration is read once
# for all of its fields and knobs. Counted in programs started, never in seconds, so a loaded host
# cannot fail it.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-panel-cost.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)

# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

tmp=$(mktemp -d) || exit 1
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
  echo "FAIL: mktemp -d produced no usable directory" >&2
  exit 1
fi
loops=""
cleanup() {
  # shellcheck disable=SC2086 # one pid per word
  [ -z "$loops" ] || kill $loops 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"
# shellcheck source=tests/lib/mc-snapshot-fixture.sh
. "$here/lib/mc-snapshot-fixture.sh"

T=$(date +%s)
home=$fixhome/.config/planwright/mission-control/alpha
runtime=$fleet/mission-control/alpha

# ---------------------------------------------------------------------------
# The counter: a copy of the scripts in which each logs its own start, and a
# PATH whose every program logs its name before the real one runs.
# ---------------------------------------------------------------------------
PROGRAM_LOG=$tmp/programs
export PROGRAM_LOG
counted=$tmp/counted
mkdir -p "$counted" "$tmp/shims"
cp -R "$repo_root/scripts" "$repo_root/config" "$counted/"
for f in "$repo_root"/scripts/*.sh; do
  awk 'NR == 1 && !/^#!/ { exit }
    { print }
    NR == 1 { n = FILENAME; sub(/.*\//, "", n); print "printf \"%s\\n\" " n " >>\"$PROGRAM_LOG\"" }' "$f" >"$tmp/one"
  # A sourced library has no first line of its own to log from.
  [ ! -s "$tmp/one" ] || cat "$tmp/one" >"$counted/scripts/${f##*/}"
done
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"
stage_shell_bodies "$counted"
for p in awk basename cat cksum cut date dirname env expr find git grep head jq ls mkdir mktemp mv \
  ps readlink rm sed sleep sort stat tail tmux tr uname uniq wc xargs; do
  real=$(command -v "$p") || continue
  # shellcheck disable=SC2016 # the shim expands them, not this line
  printf '#!/bin/sh\nprintf "%%s\\n" %s >>"$PROGRAM_LOG"\nexec %s "$@"\n' "$p" "$real" >"$tmp/shims/$p"
done
chmod +x "$tmp/shims"/*

# digest_cost <file>: one digest through the counting copy, its programs in
# <file> as `<count> <name>` lines; OUT, ERR and RC are the digest's.
digest_cost() {
  : >"$PROGRAM_LOG"
  OUT=$(PATH="$tmp/shims:$PATH" mc_env /bin/bash "$counted/scripts/mc-panel.sh" digest --program alpha --target mc-alpha --now "$T" 2>"$tmp/stderr")
  RC=$?
  ERR=$(cat "$tmp/stderr")
  sort "$PROGRAM_LOG" | uniq -c | awk '{ print $1, $2 }' >"$1"
}
started() { awk -v p="$2" '$2 == p { n = $1 } END { print n + 0 }' "$1"; }

# ---------------------------------------------------------------------------
# A store with <n> rows of everything the digest reads. The first row of each
# is already out of its bound, so both sizes flag the same health checks.
# ---------------------------------------------------------------------------
# A stand-in for a watcher's loop, told by its argument list as the real one
# is: it only waits, with no process of its own.
mkdir -p "$tmp/fake"
mkfifo "$tmp/fake/never"
printf '#!/bin/bash\nexec 3<>"%s"\nread -r _ <&3\n' "$tmp/fake/never" >"$tmp/fake/mc-watch.sh"

watcher() { # watcher <n> <script>
  /bin/bash "$tmp/fake/mc-watch.sh" loop --program alpha --slot "duty-$1.$1" >"$tmp/fake/log" 2>&1 &
  loops="$loops $!"
  printf '%s\t%s\tduty-%s\t%s\t5m\tlow\n' "$!" $((T - 9000)) "$1" "$2" >"$runtime/watchers/duty-$1.$1.rec"
  printf '%s\t0\t0\n' $((T - 60)) >"$runtime/watchers/duty-$1.$1.last"
}

store() { # store <n> <sources>
  setup
  # shellcheck disable=SC2086 # one pid per word
  [ -z "$loops" ] || kill $loops 2>/dev/null
  loops=""
  rm -rf "$home"
  sed "s/^program_alpha_sources:.*/program_alpha_sources: {$2}/" "$tracked" >"$tmp/tracked" && cat "$tmp/tracked" >"$tracked"
  mkdir -p "$home/kb/throughput" "$runtime/watchers" "$runtime/snapshots" "$fleet/attention" \
    "$fleet/attention/mission-control/alpha/events" "$fleet/attention/mission-control/alpha/marks/mc-alpha"
  : >"$home/kb/index.md"
  printf 'format\t1\nprogram\talpha\ntaken\t%s\nrung\tnormal\tfine\n' "$T" >"$runtime/budget"
  printf 'format\t1\nsession\tmc-alpha\nsince\t%s\ngeneration\t1\nkind\tregistry\n' "$T" >"$runtime/holder"
  printf 'format\t1\ntaken\t%s\ninterruptions_per_hour\t1\n' "$T" >"$runtime/measures"
  printf 'format\t1\ntaken\t%s\nstate\tok\n' "$T" >"$runtime/reviews"
  printf '# format: 1\nmeasured\t%s\nsource\tci\tok\n' "$T" >"$home/kb/throughput/measure.tsv"
  printf '# format: 1\n' >"$home/kb/decisions-2023-11.log"
  printf '# format: 1\n' >"$home/kb/decisions-2023-12.log"
  printf '# format: 1\n' >"$runtime/keeper.tsv"
  printf 'state\tok\t%s\n' "$T" >"$runtime/merge-ready.tsv"
  st_i=1
  while [ "$st_i" -le "$1" ]; do
    {
      printf '%s\tw-old-%s\tflight:x\t-\tstream-json\t-\tprocess %s\n' $((T - 90000)) "$st_i" "$$"
      printf '%s\tw-ask-%s\tflight:x\t-\tstream-json\t-\tprocess %s\n' "$T" "$st_i" "$$"
      printf '%s\tw-merged-%s\tflight:x\t-\tstream-json\t-\tprocess %s\n' "$T" "$st_i" "$$"
      printf '%s\tw-gone-%s\tflight:x\t-\tstream-json\t-\tprocess 2147483646\n' "$T" "$st_i"
    } >>"$fleet/registry"
    {
      printf 'w-old-%s\tflight:x\tidle\t%s\n' "$st_i" $((T - 90000))
      printf 'w-ask-%s\tflight:x\tawaiting-input\t%s\tnormal\tq\tq\tWhich one?\n' "$st_i" "$T"
      printf 'w-perm-%s\tflight:x\tawaiting-input\t%s\t\t\t\t\tpermission\n' "$st_i" $((T - 90000))
      printf 'w-merged-%s\tflight:x\tmerged\t%s\n' "$st_i" $((T - 90000))
    } >>"$fleet/attention/state"
    printf 'w-ask-%s\tacme/w#%s\tCLOSED\theld\n' "$st_i" "$st_i" >>"$runtime/keeper-announced"
    if [ "$st_i" -gt 1 ]; then
      mkdir -p "$fleet/mission-control/other-$st_i"
      printf 'format\t1\nwritten\t%s\npercent\t50\nthreshold\t40\npid\t%s\n' "$T" "$$" >"$fleet/mission-control/other-$st_i/context"
    fi
    printf 'acme/w#%s\t%s|k\tready\t%s\tsquash\t-\ta/%s\n' "$st_i" "$head1" "$T" "$st_i" >>"$runtime/merge-ready.tsv"
    printf 'mine\tacme/w\t%s\tready\tpass\t0\tno\tbob\tA title\n' "$st_i" >>"$runtime/reviews"
    printf 'waiting\tacme/w\t%s\tready\tbob\t%s\tOther\n' "$st_i" "$T" >>"$runtime/reviews"
    printf 'ci\tjob-%s\t9\t900\t1\t1\t60\n' "$st_i" >>"$home/kb/throughput/measure.tsv"
    printf 'd-%s\t2023-11-0%sT01:02:03Z\ts\ta\tg\n' "$st_i" "$((st_i % 9 + 1))" >>"$home/kb/decisions-2023-11.log"
    printf 'd-%s\t2023-12-0%sT01:02:03Z\ts\ta\tg\n' "$st_i" "$((st_i % 9 + 1))" >>"$home/kb/decisions-2023-12.log"
    printf '%s\tunit-parked\ttask-%s\ttext\n' "$T" "$st_i" >"$fleet/attention/mission-control/alpha/events/e$T.$(printf '%012x' "$st_i")"
    # Without procfs the watcher runner asks ps about each loop, so only a
    # host that has it grows this store.
    if [ "$st_i" -eq 1 ] || [ -r "/proc/$$/cmdline" ]; then watcher "$st_i" scripts/watch-it.sh; fi
    st_i=$((st_i + 1))
  done
  printf 'format\t1\nwritten\t%s\npercent\t50\nthreshold\t40\npid\t%s\n' "$T" "$$" >"$runtime/context"
  for st_s in forge tracker third fourth fifth; do
    printf 'format\t1\nsource\t%s\ntaken\t%s\nrow\n' "$st_s" $((T - 30)) >"$runtime/snapshots/$st_s"
  done
}

few_sources="code-state: forge:snapshot, work-items: specs:record"
all_sources="work-items: tracker:snapshot, code-state: forge:snapshot, decisions: third:snapshot, deadlines: fourth:snapshot, designs: fifth:snapshot"

# ---------------------------------------------------------------------------
# The configuration is read once for the program's fields, once by the count
# of pull requests ready to merge (which takes no program answer from its
# caller), and once more for every health bound when their cache is cold.
# ---------------------------------------------------------------------------
store 2 "$few_sources"
digest_cost "$tmp/cold"
[ "$RC" -eq 0 ] || fail "the digest of the small store exits $RC: $ERR"
n=$(started "$tmp/cold" config-get.sh)
if [ "$n" -eq 3 ]; then
  ok "a digest with no cached health bounds reads every bound in one more configuration read"
else
  fail "a digest with no cached health bounds ran config-get.sh $n times, not 3"
fi
digest_cost "$tmp/few"
few_out=$OUT
n=$(started "$tmp/few" config-get.sh)
if [ "$n" -eq 2 ]; then
  ok "a digest reads the configuration once for itself and once for the merge-ready count"
else
  fail "a digest ran config-get.sh $n times, not twice"
fi

# ---------------------------------------------------------------------------
# No part's cost grows with its rows.
# ---------------------------------------------------------------------------
store 9 "$all_sources"
digest_cost "$tmp/warm-up"
digest_cost "$tmp/many"
[ "$RC" -eq 0 ] || fail "the digest of the large store exits $RC: $ERR"

# What the comparison rests on: the rows really are read, and more of them.
rows() { printf '%s\n' "$1" | awk -F '\t' -v t="$2" '$1 == t { n++ } END { print n + 0 }'; }
for t in flight queued merge-command review-mine review-waiting; do
  a=$(rows "$few_out" "$t")
  b=$(rows "$OUT" "$t")
  if [ "$a" -gt 0 ] && [ "$b" -gt "$a" ]; then
    ok "the large store has more $t rows ($a, then $b)"
  else
    fail "the $t rows do not grow ($a, then $b)"
  fi
done
for want in "health${tab}worker-age${tab}9" "health${tab}after-merge${tab}18" "health${tab}permissions${tab}9" \
  "health${tab}context${tab}9" "health${tab}ci-queue${tab}9" "health${tab}idle${tab}9" "pending${tab}9" \
  "source${tab}designs${tab}fifth${tab}snapshot${tab}30"; do
  expect_out "the large store's digest says '$want'" "$want"
done
if [ -r "/proc/$$/cmdline" ]; then
  n=$(printf '%s\n' "$OUT" | grep -c "^watcher.*${tab}running${tab}")
  if [ "$n" -eq 9 ]; then ok "every watcher of the large store reads running"; else fail "$n watchers read running, not 9"; fi
fi

if cmp -s "$tmp/few" "$tmp/many"; then
  ok "a digest starts the same programs whatever the number of rows"
else
  fail "the programs a digest starts grow with the rows ('<' few rows, '>' many; count and name):"
  diff "$tmp/few" "$tmp/many" >&2
fi

if [ "$failures" -ne 0 ]; then
  echo "test-mc-panel-cost: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-panel-cost: all passed"
