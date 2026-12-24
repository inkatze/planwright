#!/bin/bash
# Tests for scripts/mc-event.sh's bounded list and its filtered prune: a
# flooded store is compacted by kind, age or submission, and list stays
# bounded on a large one (mission-control REQ-E1.3).
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-event.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-mc-event.XXXXXX") || exit 1
tmp=$(cd "$tmp" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"

tab=$(printf '\t')
reset_mc_fixture
cat >"$tracked" <<EOF
mission_control_programs: [alpha]
program_alpha_repositories: [$tmp/work]
program_alpha_spec_root: $repo
program_alpha_home: $tmp/mchome
EOF
mkdir -p "$tmp/work"

count_lines() { printf '%s\n' "$1" | grep -c .; }

# Thirty conflict-predicted events and one of another kind, emitted a second
# apart so their ids sort by emission.
for i in $(seq 1 30); do
  mc_run mc-event.sh emit --program alpha --now $((1000 + i)) -- conflict-predicted "conflict-$i" "pair $i"
done
mc_run mc-event.sh emit --program alpha --now 1100 -- pr-ready pr-9 "nine is ready"
other_id=$OUT

mc_run mc-event.sh list --program alpha --limit 5
expect_rc "list takes a limit" 0
if [ "$(count_lines "$OUT")" -eq 5 ]; then
  ok "list stops at its limit"
else
  fail "list printed $(count_lines "$OUT") events under a limit of 5"
fi
case $ERR in
  *"31"*) ok "list says how many events it did not print" ;;
  *) fail "list did not say it stopped at its limit: $ERR" ;;
esac
mc_run mc-event.sh list --program alpha
expect_rc "list with no limit" 0
if [ "$(count_lines "$OUT")" -eq 31 ]; then
  ok "list with no limit prints every event under the default bound"
else
  fail "list printed $(count_lines "$OUT") of 31 events under the default bound"
fi

mc_run mc-event.sh prune --program alpha --kind conflict-predicted --dry-run
expect_out "a dry run names what it would prune" "would-prune${tab}30"
mc_run mc-event.sh list --program alpha
if [ "$(count_lines "$OUT")" -eq 31 ]; then
  ok "a dry run removes nothing"
else
  fail "a dry run changed the store: $(count_lines "$OUT") events left"
fi

mc_run mc-event.sh prune --program alpha --kind conflict-predicted
expect_out "a kind prune removes that kind" "pruned${tab}30"
mc_run mc-event.sh list --program alpha
if [ "$OUT" = "$other_id${tab}1100${tab}pr-ready${tab}pr-9${tab}nine is ready" ]; then
  ok "the other kinds stay"
else
  fail "the store after a kind prune: $OUT"
fi

# Age: events older than the window go; the newer one stays.
mc_run mc-event.sh emit --program alpha --now 1001 -- old-kind old-one "old"
mc_run mc-event.sh emit --program alpha --now 9000 -- old-kind new-one "new"
new_id=$OUT
mc_run mc-event.sh prune --program alpha --older-than 1h --now 10000
expect_out "an age prune removes what is older than its window" "pruned${tab}2"
mc_run mc-event.sh list --program alpha
case $OUT in
  *"$new_id"*) ok "an age prune keeps the newer events" ;;
  *) fail "an age prune removed a newer event: $OUT" ;;
esac

# Submission: only the events a target has marked submitted go.
mc_run mc-event.sh emit --program alpha --now 9100 -- conflict-predicted c-a "a"
a_id=$OUT
mc_run mc-event.sh emit --program alpha --now 9101 -- conflict-predicted c-b "b"
b_id=$OUT
mc_run mc-event.sh emit --program alpha --now 9102 -- conflict-predicted c-c "c"
c_id=$OUT
mc_run mc-event.sh mark --program alpha --target t1 submitted "$a_id" "$b_id"
mc_run mc-event.sh prune --program alpha --kind conflict-predicted --submitted --target t1
expect_out "a submitted prune removes what the target marked submitted" "pruned${tab}2"
mc_run mc-event.sh list --program alpha
case $OUT in
  *"$c_id"*) ok "a submitted prune keeps what the target has not submitted" ;;
  *) fail "a submitted prune removed an event the target had not submitted: $OUT" ;;
esac
case $OUT in
  *"$a_id"* | *"$b_id"*) fail "a submitted prune kept a submitted event" ;;
  *) ok "a submitted prune removes its submitted events" ;;
esac

# A submitted prune keeps an event a target that holds marks has not submitted.
mc_run mc-event.sh emit --program alpha --now 9200 -- conflict-predicted c-d "d"
d_id=$OUT
mc_run mc-event.sh mark --program alpha --target t2 staged "$d_id"
mc_run mc-event.sh mark --program alpha --target t1 submitted "$d_id"
mc_run mc-event.sh prune --program alpha --kind conflict-predicted --submitted --target t1
expect_out "a submitted prune skips an event another target has not submitted" "pruned${tab}0"
mc_run mc-event.sh list --program alpha
case $OUT in
  *"$d_id"*) ok "the event another target has not submitted stays" ;;
  *) fail "a submitted prune removed an event another target has not submitted" ;;
esac

# An empty filter value is refused, never read as no filter.
mc_run mc-event.sh prune --program alpha --kind ""
expect_rc "an empty kind is refused" 2
mc_run mc-event.sh prune --program alpha --kind conflict-predicted --older-than ""
expect_rc "an empty age is refused" 2

# The default bound on a store larger than it.
rm -rf "$fleet/attention/mission-control/alpha"
ev="$fleet/attention/mission-control/alpha/events"
mkdir -p "$ev"
for i in $(seq 1 501); do
  printf '2000\tbulk-kind\tbulk-%s\tbulk\n' "$i" >"$ev/e2000.$(printf '%x' "$i")"
done
mc_run mc-event.sh list --program alpha
expect_rc "list over a larger store" 0
if [ "$(printf '%s\n' "$OUT" | grep -c .)" -eq 500 ]; then
  ok "the default bound prints 500 of a larger store"
else
  fail "the default bound printed $(printf '%s\n' "$OUT" | grep -c .) of 501 events"
fi
case $ERR in
  *"listed the first 500 of 501"*) ok "and says how many it left out" ;;
  *) fail "the default bound did not say what it left out: $ERR" ;;
esac

# Events raised in the same second list in the order they were raised, and an
# id written before the sequence existed still lists.
for i in $(seq 1 12); do
  mc_run mc-event.sh emit --program alpha --now 70000 -- same-second "same-$i" "raised $i"
done
mc_run mc-event.sh list --program alpha --limit 5000
want=""
got=""
for i in $(seq 1 12); do
  want="$want same-$i"
done
for s in $(printf '%s\n' "$OUT" | awk -F'\t' '$3 == "same-second" { print $4 }'); do
  got="$got $s"
done
if [ "$got" = "$want" ]; then
  ok "events raised in one second list in raise order"
else
  fail "events raised in one second listed as:$got"
fi
printf '70000\told-format\told-one\told text\n' >"$fleet/attention/mission-control/alpha/events/e70000.00ff" || fail "could not write an old-format event"
mc_run mc-event.sh list --program alpha --limit 5000
case $OUT in
  *"e70000.00ff${tab}70000${tab}old-format${tab}old-one${tab}old text"*) ok "an id from before the sequence still lists" ;;
  *) fail "an old-format id did not list: $OUT" ;;
esac

# Emitters racing in one second each take their own sequence number.
race_dir=$tmp/race
mkdir -p "$race_dir"
i=0
while [ "$i" -lt 16 ]; do
  mc_env /bin/bash "$repo_root/scripts/mc-event.sh" emit --program alpha --now 75000 -- racer "racer-$i" "r" >"$race_dir/out.$i" 2>&1 &
  i=$((i + 1))
done
wait
dupes=$(cat "$race_dir"/out.* | sed -n 's/^e75000\.\([0-9]\{4\}\).*/\1/p' | sort | uniq -d | wc -l)
if [ "$dupes" -eq 0 ] && [ "$(cat "$race_dir"/out.* | grep -c '^e75000\.')" -eq 16 ]; then
  ok "racing emitters in one second never share a sequence number"
else
  fail "racing emitters shared a sequence number or lost an event ($dupes duplicated)"
fi

# A landed event holding number 1 while number 0 is still unwritten (its
# emitter in flight) leaves the count at one: the next emitter must not take
# number 1 again.
gap_events=$fleet/attention/mission-control/alpha/events
printf '75100\tgap\tgap-0\tg\n' >"$gap_events/e75100.0001abcd1234"
OUT=$(mc_env /bin/bash "$repo_root/scripts/mc-event.sh" emit --program alpha --now 75100 -- gap gap-1 g)
case $OUT in
  e75100.0001*) fail "an emitter took a sequence number a landed event already held: $OUT" ;;
  e75100.*) ok "an emitter skips a sequence number a landed event holds" ;;
  *) fail "gap emit printed no id: $OUT" ;;
esac

# A second already holding 10000 events cannot take another: the count is four
# digits wide and the refusal comes before anything is written.
events_dir=$fleet/attention/mission-control/alpha/events
i=0
while [ "$i" -lt 10000 ]; do
  : >"$events_dir/e80000.full$i" || fail "could not fill second 80000"
  i=$((i + 1))
done
before=$(find "$events_dir" -type f | wc -l)
mc_run mc-event.sh emit --program alpha --now 80000 -- over-cap over "one too many"
expect_rc "a full second refuses another event" 1
case $ERR in
  *"more than 9999 events raised in second 80000"*) ok "and says why" ;;
  *) fail "the full second's refusal did not say why: $ERR" ;;
esac
if [ "$(find "$events_dir" -type f | wc -l)" -eq "$before" ]; then
  ok "and writes nothing"
else
  fail "a refused event left a file behind"
fi

# list sanitizes each row's text and mark without starting a process per row:
# a store of hundreds of events is read on every panel redraw, so a fork per
# row is a fork storm. The shim logs every tr start; none may happen, and the
# bytes printed are the ones the sanitizing tr gave.
shim=$tmp/shim
mkdir -p "$shim" "$fleet/attention/mission-control/alpha/marks/worker-1"
real_tr=$(command -v tr)
cat >"$shim/tr" <<EOF
#!/bin/sh
echo started >>"$tmp/tr.log"
exec "$real_tr" "\$@"
EOF
chmod +x "$shim/tr"
store_ev=$fleet/attention/mission-control/alpha/events
store_mk=$fleet/attention/mission-control/alpha/marks/worker-1
printf '90000\tsan-kind\tsan-one\ta\205b\237c\200\240d\n' >"$store_ev/e90000.0001ab"
printf '90000\tsan-kind\tsan-two\tplain\n' >"$store_ev/e90000.0002ab"
printf '90000\tsan-kind\tsan-three\tplain\n' >"$store_ev/e90000.0003ab"
printf '90000\tsan-kind\tsan-four\tplain\n' >"$store_ev/e90000.0004ab"
printf '\001\177\200\205\237\n' >"$store_mk/e90000.0001ab"
printf 'sta\001\033g\177\205\037\200ed\n' >"$store_mk/e90000.0002ab"
printf 'submitted\n' >"$store_mk/e90000.0003ab"
# The shim must be able to fail the check below: a direct tr run logs.
rm -f "$tmp/tr.log"
printf 'x' | PATH="$shim:$PATH" tr x y >/dev/null
if [ -s "$tmp/tr.log" ]; then
  ok "the tr shim logs a tr start"
else
  fail "the tr shim did not log a direct tr run, so a quiet log proves nothing"
fi
rm -f "$tmp/tr.log"
PATH="$shim:$PATH" mc_run mc-event.sh list --program alpha --target worker-1 e90000.0001ab e90000.0002ab e90000.0003ab e90000.0004ab
expect_rc "list with a target over sanitized rows" 0
want=$(printf 'e90000.0001ab\t90000\tsan-kind\tsan-one\tabc\240d\t-\ne90000.0002ab\t90000\tsan-kind\tsan-two\tplain\tstaged\ne90000.0003ab\t90000\tsan-kind\tsan-three\tplain\tsubmitted\ne90000.0004ab\t90000\tsan-kind\tsan-four\tplain\t-')
if [ "$OUT" = "$want" ]; then
  ok "list strips control and C1 bytes from text and mark, and a mark with none left reads -"
else
  fail "list sanitized rows differently: got $(printf '%s' "$OUT" | od -An -c | tr -s ' ' | head -c 600)"
fi
if [ ! -s "$tmp/tr.log" ]; then
  ok "list starts no tr per row"
else
  fail "list started tr $(grep -c . "$tmp/tr.log") times over four rows"
fi
rm -f "$tmp/tr.log"
PATH="$shim:$PATH" mc_run mc-event.sh list --program alpha e90000.0001ab
expect_rc "list with no target over a sanitized row" 0
if [ "$OUT" = "$(printf 'e90000.0001ab\t90000\tsan-kind\tsan-one\tabc\240d')" ] && [ ! -s "$tmp/tr.log" ]; then
  ok "list without a target strips the same bytes and starts no tr"
else
  fail "list without a target: got $(printf '%s' "$OUT" | od -An -c | head -c 300), tr log: $(cat "$tmp/tr.log" 2>&1)"
fi

# A mark file past the bound is sanitized by one tr rather than by the
# quadratic expansion; the answer is the same.
printf '90000\tsan-kind\tsan-five\tplain\n' >"$store_ev/e90000.0005ab"
printf '%05000d\n' 0 | "$real_tr" 0 '\205' >"$store_mk/e90000.0005ab"
rm -f "$tmp/tr.log"
PATH="$shim:$PATH" mc_run mc-event.sh list --program alpha --target worker-1 e90000.0005ab
if [ "$OUT" = "$(printf 'e90000.0005ab\t90000\tsan-kind\tsan-five\tplain\t-')" ] && [ -s "$tmp/tr.log" ]; then
  ok "a mark past the bound reads the same and is stripped by tr"
else
  fail "a long mark: got $(printf '%s' "$OUT" | od -An -c | head -c 200), tr log: $(cat "$tmp/tr.log" 2>&1)"
fi

# A row is judged the same whichever way it is read: a store mixing plain
# events with every odd shape lists the plain ones, strips or skips the rest,
# and names each skip, in id order.
odd_ev=$fleet/attention/mission-control/odd/events
odd_mk=$fleet/attention/mission-control/odd/marks
mkdir -p "$odd_ev" "$odd_mk/w1" "$odd_ev/e100.0009ab"
long=$(printf '%0512d' 0)
printf '100\tk-one\ts.1\tplain text\n' >"$odd_ev/e100.0000ab"
printf '100\tk-two\ts@2\t\n' >"$odd_ev/e100.0001ab"
printf '100\tk-two\ts@3\n' >"$odd_ev/e100.0002ab"
printf '100\tk-one\ts4\tno newline' >"$odd_ev/e100.0003ab"
printf '100\tk-one\ts5\tcaf\303\251 \302\205x\377\205y\n' >"$odd_ev/e100.0004ab"
printf '100\tk-one\ts6\tbell\007\n' >"$odd_ev/e100.0005ab"
printf '100\tK-one\ts7\tupper kind\n' >"$odd_ev/e100.0006ab"
printf '100\tk-one\t-s8\tdash subject\n' >"$odd_ev/e100.0007ab"
: >"$odd_ev/e100.0008ab"
printf '100\tk-one\ts10\t%s\n' "$long" >"$odd_ev/e100.0010ab"
printf '100\tk-one\ts11\t%s0\n' "$long" >"$odd_ev/e100.0011ab"
printf '100\tk-one\ts12\ta\tb\n' >"$odd_ev/e100.0012ab"
printf '\t100\t\tk-one\ts13\tgaps\n' >"$odd_ev/e100.0013ab"
printf '0100\tk-one\ts14\tzero-led epoch\n' >"$odd_ev/e100.0014ab"
printf '100\tk-one\ts15\tback\\slash "q" %%x\nsecond line\n' >"$odd_ev/e100.0015ab"
ln -s "$odd_ev/e100.0000ab" "$odd_ev/e100.0016ab"
ln -s "$odd_ev/nowhere" "$odd_ev/e100.0017ab"
printf '100\tk-one\ts18\tnot an id\n' >"$odd_ev/e100.XYZ"
printf '100\tk-one\t..\tdots\n' >"$odd_ev/e100.0019ab"
printf '99\tk-one\ts20\tsorts last\n' >"$odd_ev/e99.0000ab"
printf 'submitted\n' >"$odd_mk/w1/e100.0000ab"
printf 'staged\n' >"$odd_mk/w1/e100.0001ab"
odd_rows=$(
  printf 'e100.0000ab\t100\tk-one\ts.1\tplain text\n'
  printf 'e100.0001ab\t100\tk-two\ts@2\t\n'
  printf 'e100.0002ab\t100\tk-two\ts@3\t\n'
  printf 'e100.0003ab\t100\tk-one\ts4\tno newline\n'
  printf 'e100.0004ab\t100\tk-one\ts5\tcaf\303\251 \302x\377y\n'
  printf 'e100.0010ab\t100\tk-one\ts10\t%s\n' "$long"
  printf 'e100.0013ab\t100\tk-one\ts13\tgaps\n'
  printf 'e100.0015ab\t100\tk-one\ts15\tback\\slash "q" %%x\n'
  printf 'e99.0000ab\t99\tk-one\ts20\tsorts last\n'
)
odd_err=$(
  for i in 05 06 07 11 12 14; do
    printf 'mc-event: skipping e100.00%sab: its stored fields break the event grammar\n' "$i"
  done
  printf 'mc-event: skipping e100.0016ab: a symbolic link\n'
  printf 'mc-event: skipping e100.0017ab: a symbolic link\n'
  printf 'mc-event: skipping e100.0019ab: its stored fields break the event grammar\n'
)
odd_is() { # odd_is <label> <rows> <stderr>
  if [ "$OUT" = "$2" ] && [ "$ERR" = "$3" ] && [ "$RC" -eq 0 ]; then
    ok "$1"
  else
    fail "$1: exit $RC"
    printf '%s\n' "----- want -----" "$2" "$3" "----- got -----" "$OUT" "$ERR" >&2
  fi
}
mc_run mc-event.sh list --program odd
odd_is "a mixed store lists every sound event and names every skipped one" "$odd_rows" "$odd_err"
mc_run mc-event.sh list --program odd --limit 3
odd_is "a limit counts only the sound events of a mixed store" "$(printf '%s\n' "$odd_rows" | head -n 3)" \
  "$odd_err
mc-event: listed the first 3 of 9 events (--limit 3); prune the store or raise --limit"
mc_run mc-event.sh list --program odd --target w1 --limit 2
odd_is "a target's marks print beside the events" \
  "$(printf 'e100.0000ab\t100\tk-one\ts.1\tplain text\tsubmitted\ne100.0001ab\t100\tk-two\ts@2\t\tstaged')" \
  "$odd_err
mc-event: listed the first 2 of 9 events (--limit 2); prune the store or raise --limit"
mc_run mc-event.sh list --program odd --target w1 --pending --limit 2
odd_is "--pending leaves a submitted event out of the rows and the count" \
  "$(printf 'e100.0001ab\t100\tk-two\ts@2\t\tstaged\ne100.0002ab\t100\tk-two\ts@3\t\t-')" \
  "$odd_err
mc-event: listed the first 2 of 8 events (--limit 2); prune the store or raise --limit"
mc_run mc-event.sh list --program odd e99.0000ab e100.0016ab e100.0004ab e99.0000ab e100.0fff
odd_is "named events list once each, in id order, one that is gone passed over" \
  "$(printf '%s\n' "$odd_rows" | grep -e '^e99' -e '0004ab')" "mc-event: skipping e100.0016ab: a symbolic link"
# A mark cut short of its newline still says submitted, and a submitted link is
# passed over without a warning, by name as in a whole listing.
printf 'submitted' >"$odd_mk/w1/e100.0003ab"
printf 'submitted\n' >"$odd_mk/w1/e100.0016ab"
mc_run mc-event.sh list --program odd --target w1 --pending e100.0000ab e100.0001ab e100.0003ab e100.0016ab
odd_is "--pending judges a named event's mark as a whole listing does" \
  "$(printf 'e100.0001ab\t100\tk-two\ts@2\t\tstaged')" ""

# A marks file named over two lines is not two ids: its second line neither
# brings in an event nobody named nor hides one.
printf 'submitted\n' >"$odd_mk/w1/e98.0
e99.0000ab"
printf 'submitted\n' >"$odd_mk/w1/e98.1
- e100.0002ab"
mc_run mc-event.sh list --program odd --target w1 --pending e100.0002ab
odd_is "a mark's second line names no event" "$(printf 'e100.0002ab\t100\tk-two\ts@3\t\t-')" ""

# When event_files fails, so do list and prune: never an empty store.
broken=$tmp/broken
mkdir -p "$broken"
refused() { # refused <label> <args...>
  rf_label=$1
  shift
  PATH="$broken:$PATH" mc_run mc-event.sh "$@"
  case $RC/$OUT/$ERR in
    1//*"cannot list the events of 'odd'"*) ok "$rf_label" ;;
    *) fail "$rf_label: exit $RC, stdout '$OUT', stderr '$ERR'" ;;
  esac
}
for tool in find sort; do
  for rc in 127 1; do
    printf '#!/bin/sh\nexit %s\n' "$rc" >"$broken/$tool"
    chmod +x "$broken/$tool"
    refused "a listing fails when $tool exits $rc with nothing read" list --program odd
    refused "a prune fails when $tool exits $rc with nothing read" prune --program odd --older-than 1h --dry-run
  done
  [ "$tool" = find ] || refused "a listing by id fails when $tool does" list --program odd e99.0000ab
  rm -f "$broken/$tool"
done
# find also exits 1 over an event pruned while it reads, having read the rest.
real_find=$(type -P find)
printf '#!/bin/sh\n"%s" "$@"\nexit 1\n' "$real_find" >"$broken/find"
chmod +x "$broken/find"
PATH="$broken:$PATH" mc_run mc-event.sh list --program odd
odd_is "an event pruned during the read fails no listing" "$odd_rows" "$odd_err"

# What a read costs does not follow the store's size: the shell lines traced
# for a listing by id, a limited listing and a prune with nothing old are the
# same over a store of ten events and one of two hundred.
fill() { # fill <program> <n>
  mkdir -p "$fleet/attention/mission-control/$1/events" "$fleet/attention/mission-control/$1/marks"
  for i in $(seq 1 "$2"); do
    printf -v fill_n '%04d' "$i"
    printf '5000\tfill-kind\tfill-%s\ttext %s\n' "$i" "$i" >"$fleet/attention/mission-control/$1/events/e5000.${fill_n}ab"
  done
}
fill small 10
fill large 200
traced() { # traced <args...>: how many lines the shell ran, 0 when it failed
  if (mc_env /bin/bash -x "$repo_root/scripts/mc-event.sh" "$@") >"$tmp/traced.out" 2>"$tmp/traced.err"; then
    grep -c '^+' "$tmp/traced.err"
  else
    echo 0
  fi
}
same_cost() { # same_cost <label> <verb> [<args>...]
  sc_label=$1 sc_verb=$2
  shift 2
  sc_small=$(traced "$sc_verb" --program small "$@")
  sc_large=$(traced "$sc_verb" --program large "$@")
  if [ "$sc_small" -gt 20 ] && [ "$sc_large" -gt 20 ] && [ "$sc_large" -le "$((sc_small + 5))" ]; then
    ok "$sc_label runs no more shell over a larger store"
  else
    fail "$sc_label ran $sc_small shell lines over 10 events and $sc_large over 200"
  fi
}
same_cost "a listing by id" list e5000.0003ab e5000.0007ab
same_cost "a limited listing" list --limit 3
same_cost "a prune with nothing old" prune --now 5001

# Nor does a prune's work grow faster than what it removes: the text the shell
# traces for it, which holds every value it builds, is compared between a store
# and one four times its size. A list copied whole for each event it gains
# makes that text grow by the square.
fill grow-100 100
fill grow-400 400
grows() { # grows <label> <prune arguments...>
  gr_label=$1
  shift
  traced prune --program grow-100 "$@" >"$tmp/traced.lines"
  gr_small=$(wc -c <"$tmp/traced.err" | tr -d ' ')
  traced prune --program grow-400 "$@" >"$tmp/traced.lines"
  gr_large=$(wc -c <"$tmp/traced.err" | tr -d ' ')
  gr_out=$(cat "$tmp/traced.out")
  if [ "$gr_out" = "pruned${tab}400" ] && [ "$gr_small" -gt 10000 ] && [ "$gr_large" -le "$((gr_small * 6))" ]; then
    ok "$gr_label handles in step with what it removes"
  else
    fail "$gr_label printed '$gr_out' and traced $gr_small bytes over 100 events, $gr_large over 400"
  fi
}
grows "a filtered prune" --kind fill-kind --older-than 1s --now 6000
fill grow-100 100
fill grow-400 400
grows "a prune by retention" --now 9000000

# What a prune drops is exactly what its filters name: every event is checked
# against a list made here, not by the script.
mixed() { # mixed <n>: a store of n events, a third each old, young and old of another kind
  mx_ev=$fleet/attention/mission-control/mixed/events
  rm -rf "$fleet/attention/mission-control/mixed"
  mkdir -p "$mx_ev" "$fleet/attention/mission-control/mixed/marks/t1"
  : >"$tmp/mixed.keep"
  for i in $(seq 1 "$1"); do
    printf -v mx_n '%04d' "$i"
    case $((i % 3)) in
      0) mx_at=5000 mx_kind=drop-kind ;;
      1) mx_at=9000 mx_kind=drop-kind ;;
      2) mx_at=5000 mx_kind=keep-kind ;;
    esac
    printf '%s\t%s\tmixed-%s\ttext\n' "$mx_at" "$mx_kind" "$i" >"$mx_ev/e$mx_at.${mx_n}ab"
    printf 'submitted\n' >"$fleet/attention/mission-control/mixed/marks/t1/e$mx_at.${mx_n}ab"
    [ $((i % 3)) -eq 0 ] || printf '%s\n' "e$mx_at.${mx_n}ab" >>"$tmp/mixed.keep"
  done
  sort -o "$tmp/mixed.keep" "$tmp/mixed.keep"
}
left_in() { find "$1" -type f -name 'e*' | sed 's,.*/,,' | sort; }
drops_exactly() { # drops_exactly <label> <n>
  mixed "$2"
  mc_run mc-event.sh prune --program mixed --kind drop-kind --older-than 1h --now 9001
  left_in "$mx_ev" >"$tmp/mixed.events"
  left_in "$fleet/attention/mission-control/mixed/marks/t1" >"$tmp/mixed.marks"
  if [ "$OUT" = "pruned${tab}$(($2 / 3))" ] && cmp -s "$tmp/mixed.keep" "$tmp/mixed.events" && cmp -s "$tmp/mixed.keep" "$tmp/mixed.marks"; then
    ok "$1"
  else
    fail "$1: said '$OUT', kept $(grep -c . "$tmp/mixed.events") events and $(grep -c . "$tmp/mixed.marks") marks of $(grep -c . "$tmp/mixed.keep")"
  fi
}
drops_exactly "a prune keeps every event its filters do not name, with its mark" 60

# Links are named to the listing without a process each.
link_ev=$fleet/attention/mission-control/links/events
mkdir -p "$link_ev"
printf '100\tk-one\ts1\tplain\n' >"$link_ev/e100.0000ab"
for i in 1 2 3 4 5 6; do ln -s "$link_ev/e100.0000ab" "$link_ev/e100.000${i}ab"; done
real_printf=$(type -P printf)
cat >"$shim/printf" <<EOF
#!/bin/sh
echo started >>"$tmp/printf.log"
exec "$real_printf" "\$@"
EOF
chmod +x "$shim/printf"
: >"$tmp/printf.log"
PATH="$shim:$PATH" mc_run mc-event.sh list --program links
rm -f "$shim/printf"
printf_n=$(grep -c . "$tmp/printf.log")
if [ "$OUT" = "$(printf 'e100.0000ab\t100\tk-one\ts1\tplain')" ] && [ "$printf_n" -le 1 ] \
  && [ "$(printf '%s\n' "$ERR" | grep -c ': a symbolic link$')" -eq 6 ]; then
  ok "a store of links is listed with no printf per link, each link named"
else
  fail "listing six links started printf $printf_n times: $OUT / $ERR"
fi

# A pruned event takes its marks with it in one removal, however many targets
# the store holds, and leaves the other events' marks alone.
for t in t1 t2 t3 t4 t5 t6; do
  mkdir -p "$fleet/attention/mission-control/small/marks/$t"
  printf 'submitted\n' >"$fleet/attention/mission-control/small/marks/$t/e5000.0001ab"
  printf 'submitted\n' >"$fleet/attention/mission-control/small/marks/$t/e5000.0002ab"
done
printf '4000\told-kind\told-1\told\n' >"$fleet/attention/mission-control/small/events/e4000.0000ab"
for t in t1 t2 t3 t4 t5 t6; do
  printf 'submitted\n' >"$fleet/attention/mission-control/small/marks/$t/e4000.0000ab"
done
real_rm=$(command -v rm)
cat >"$shim/rm" <<EOF
#!/bin/sh
echo started >>"$tmp/rm.log"
exec "$real_rm" "\$@"
EOF
chmod +x "$shim/rm"
rm -f "$tmp/rm.log"
PATH="$shim:$PATH" mc_run mc-event.sh prune --program small --older-than 10m --now 5001
expect_out "the old event is pruned" "pruned${tab}1"
rm_n=$(grep -c . "$tmp/rm.log")
left=$(find "$fleet/attention/mission-control/small" -name 'e4000.*' | grep -c .)
kept=$(find "$fleet/attention/mission-control/small/marks" -name 'e5000.*' | grep -c .)
if [ "$left" -eq 0 ] && [ "$kept" -eq 12 ] && [ "$rm_n" -gt 0 ] && [ "$rm_n" -le 2 ]; then
  ok "its marks go in one removal, and no other event's do"
else
  fail "a prune left $left of the event's files, kept $kept other marks of 12, and ran rm $rm_n times"
fi

# A list too long for one command is split over several, and the prune drops the
# same events. The shim makes xargs split at seven names.
real_xargs=$(command -v xargs)
cat >"$shim/xargs" <<EOF
#!/bin/sh
exec "$real_xargs" -n 7 "\$@"
EOF
chmod +x "$shim/xargs"
rm -f "$tmp/rm.log"
had_path=$PATH
PATH="$shim:$PATH"
drops_exactly "a prune whose list is split drops what its filters name and nothing else" 60
PATH=$had_path
rm_n=$(grep -c . "$tmp/rm.log")
if [ "$rm_n" -ge 6 ]; then ok "and it was split"; else fail "the split prune ran rm $rm_n times, so nothing was split"; fi

# Every filter, over events of each age, kind and pair of marks: what goes is
# named here by the event's id, whose digits are its kind and its two marks.
every() { # every: ids e<at>.<kind><t1><t2>0ab, a mark digit 0 submitted, 1 staged, 2 none
  ev_dir=$fleet/attention/mission-control/every
  rm -rf "$ev_dir"
  mkdir -p "$ev_dir/events" "$ev_dir/marks/t1" "$ev_dir/marks/t2"
  for at in 1000 600000 699000; do
    for k in 1 2; do
      for m1 in 0 1 2; do
        for m2 in 0 1 2; do
          ev_id=e$at.$k$m1${m2}0ab
          printf '%s\tkind-%s\ts\ttext\n' "$at" "$k" >"$ev_dir/events/$ev_id"
          case $m1 in 0) echo submitted ;; 1) echo staged ;; esac >"$ev_dir/marks/t1/$ev_id"
          case $m2 in 0) echo submitted ;; 1) echo staged ;; esac >"$ev_dir/marks/t2/$ev_id"
          [ "$m1" -ne 2 ] || rm -f "$ev_dir/marks/t1/$ev_id"
          [ "$m2" -ne 2 ] || rm -f "$ev_dir/marks/t2/$ev_id"
        done
      done
    done
  done
}
prunes() { # prunes <pattern of the ids that go> <prune arguments...>
  pr_go=$1
  shift
  every
  for d in events marks/t1 marks/t2; do left_in "$ev_dir/$d" | grep -Ev "$pr_go" | sed "s,^,$d/,"; done >"$tmp/every.want"
  pr_n=$(left_in "$ev_dir/events" | grep -Ec "$pr_go")
  mc_run mc-event.sh prune --program every --now 700000 "$@"
  for d in events marks/t1 marks/t2; do left_in "$ev_dir/$d" | sed "s,^,$d/,"; done >"$tmp/every.left"
  if [ "$OUT" = "pruned${tab}$pr_n" ] && cmp -s "$tmp/every.want" "$tmp/every.left"; then
    ok "a prune (${*:-by retention}) drops exactly its $pr_n events"
  else
    fail "a prune (${*:-by retention}) said '$OUT' for $pr_n events; $(diff "$tmp/every.want" "$tmp/every.left" | grep -c '^[<>]') files differ $ERR"
  fi
}
prunes '^e1000[.]'
prunes '[.]1' --kind kind-1
prunes '^e(1000|600000)[.]' --older-than 1h
prunes '^e(1000|600000)[.]2' --kind kind-2 --older-than 1h
prunes '[.].00' --target t1 --submitted
prunes '^e(1000|600000)[.]100' --kind kind-1 --older-than 1h --target t2 --submitted
prunes 'none' --kind kind-3
prunes 'none' --gone

if [ "$failures" -ne 0 ]; then
  echo "test-mc-event: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-event: all passed"
