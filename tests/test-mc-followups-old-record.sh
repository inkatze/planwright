#!/bin/bash
# Tests for scripts/mc-followups.sh over a record written before it kept the
# schedule: lines that hold only an id are read and none is lost, an item
# acknowledged since it was raised is due again, many of those at once are
# one event whose items the list verb names, and a record that cannot be
# written repeats the alert.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-followups-old-record.sh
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

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-mc-followups-old.XXXXXX") || exit 1
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
  echo "FAIL: mktemp -d produced no usable directory" >&2
  exit 1
fi
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1
tab=$(printf '\t')

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"
# shellcheck source=tests/lib/mc-autonomy-fixture.sh
. "$here/lib/mc-autonomy-fixture.sh"
# shellcheck source=tests/lib/mc-followups-fixture.sh
. "$here/lib/mc-followups-fixture.sh"

# The acknowledgement, and an event a minute after it.
acked="${today_day}T00:00:01Z"
raised_at=$((real - real % 86400 + 61))
mkdir -p "${record%/*}"

# --- ids only --------------------------------------------------------------
row f-1 "date:$today_day" "never acknowledged"
row f-2 "date:$day1" "acknowledged after it was raised" "$acked"
row f-3 "date:$day2" "acknowledged, not due yet" "$acked"
row f-4 "date:$day1" "acknowledged before it was raised" "$acked"
emit_at $((raised_at - 120)) followup-due f-2 "raised before"
emit_at "$raised_at" followup-due f-4 "raised already"
printf 'f-1\nf-2\nf-3\nf-4\nf-9999\n' >"$record"
raise_at "$base"
expect_out "an item acknowledged since goes off again" "raised${tab}f-2${tab}"
expect_no_out "one not acknowledged stays quiet" "raised${tab}f-1${tab}"
expect_no_out "one whose new date has not come stays quiet" "raised${tab}f-3${tab}"
expect_no_out "one the store shows raised since its acknowledgement stays quiet" "raised${tab}f-4${tab}"
for id in f-1 f-3 f-9999; do
  if grep -qx "$id" "$record"; then ok "the line of $id is kept"; else fail "the line of $id is lost"; fi
done
if grep -q "^f-4$tab$acked$tab" "$record"; then ok "the line of f-4 gains its schedule"; else fail "the line of f-4 does not hold its schedule"; fi
raise_at "$base"
expect_eq "the next pass raises nothing" ""
raise_at $((base + 86400))
expect_out "the later one goes off on its date" "raised${tab}f-3${tab}"
expect_no_out "and the first is not raised twice" "raised${tab}f-2${tab}"

# --- quiet by an event the store holds, then the event is pruned -----------
reset_store
row f-1 "date:$day1" "raised since its acknowledgement" "$acked"
emit_at "$raised_at" followup-due f-1 "raised already"
printf 'f-1\n' >"$record"
raise_at "$base"
expect_eq "an item the store shows raised is quiet" ""
expect_rc "and the pass succeeds" 0
rm -rf "$events"
raise_at "$base"
expect_eq "it stays quiet once that event is pruned" ""

# The same for an item whose trigger does not count at that pass: its event
# is pruned already, or is older than the acknowledgement.
for trigger_event in pruned older; do
  reset_store
  row f-1 event:merge-ready "raised since its acknowledgement" "$acked"
  [ "$trigger_event" = pruned ] || emit_at $((raised_at - 120)) merge-ready pr-1
  emit_at "$raised_at" followup-due f-1 "raised already"
  printf 'f-1\n' >"$record"
  raise_at "$base"
  expect_eq "trigger event $trigger_event: an item the store shows raised is quiet" ""
  expect_rc "trigger event $trigger_event: and the pass succeeds" 0
  rm -rf "$events"
  emit_at "$base" merge-ready pr-2
  raise_at "$base"
  expect_eq "trigger event $trigger_event: a later one does not raise it twice" ""
done

# --- an acknowledgement that cannot be read --------------------------------
reset_store
row f-1 "date:$day1" "acknowledged at no readable time" garbage
emit_at "$raised_at" followup-due f-1 "raised already"
printf 'f-1\n' >"$record"
raise_at "$base"
expect_out "an unreadable acknowledgement alerts" "raised${tab}f-1${tab}"
raise_at "$base"
expect_eq "and only once" ""

# --- one item, and a record that cannot be written -------------------------
reset_store
row f-1 "date:$day1" "the only old item due" "$acked"
printf 'f-1\n' >"$record"
chmod 500 "${record%/*}"
if hermetic_access_denied w "${record%/*}"; then
  raise_at "$base"
  expect_rc "one old item: an unwritable record fails the pass" 1
  chmod 700 "${record%/*}"
  raise_at "$base"
  expect_out "one old item: unrecorded, its alert repeats" "raised${tab}f-1${tab}"
  raise_at "$base"
  expect_eq "one old item: recorded, it is quiet" ""
else
  chmod 700 "${record%/*}"
  echo "skip: one old item and an unwritable record (the mode does not deny access here)"
fi

# --- two at once, after an event that could not be raised ------------------
reset_store
row f-1 "date:$day1" "by date" "$acked"
row f-2 event:merge-ready "$(printf 'by\302\233 event')" "$acked"
row f-3 event:ci-green "its event is older than the acknowledgement" "$acked"
emit_at $((raised_at - 120)) ci-green pr-1
emit_at "$raised_at" merge-ready pr-1
printf 'f-1\nf-2\nf-3\n' >"$record"
chmod 500 "$events"
if hermetic_access_denied w "$events"; then
  raise_at "$base"
  expect_rc "an event that cannot be written fails the pass" 1
  expect_eq "and nothing is printed as raised" ""
  expect_eq_file "and nothing is recorded" "$record" "$(printf 'f-1\nf-2\nf-3')"
else
  echo "skip: an event that cannot be written (the mode does not deny access here)"
fi
chmod 700 "$events"
raise_at "$base"
group=${OUT##*"$tab"}
expect_eq "two old items share one event" "$(printf 'raised\tf-1\t%s\nraised\tf-2\t%s' "$group" "$group")"
expect_due_count "and only one is raised" 1
mc_run mc-event.sh list --program alpha
expect_out "it counts two" "${tab}followups-due-again${tab}2 follow-ups are due again"
list_at "$base"
expect_eq "the list names both, control characters dropped" "$(printf '%s\tmission-control\t%s\t%s\t-\t%s\n' \
  "$group${tab}f-1" "date:$day1" "$acked" "by date" \
  "$group${tab}f-2" event:merge-ready "$acked" "by event")"

# --- many at once: one event, every item named -----------------------------
reset_store
old=""
n=1
while [ "$n" -le 120 ]; do
  row "f-$n" "date:$day1" "old item $n" "$acked"
  old="$old f-$n"
  n=$((n + 1))
done
row f-121 "date:$day1" "a new item"
# shellcheck disable=SC2086 # the ids are blank-separated words
printf '%s\n' $old >"$record"
cp "$record" "$tmp/old-record"

# all_named <label> <first column>: the listing names every old item, each
# under that first column.
all_named() {
  list_at "$base"
  an_missing=$(printf '%s\n' "$OUT" | OLD=$old BY=$2 awk -F '\t' '
    $1 == ENVIRON["BY"] { seen[$2] = 1 }
    END { n = split(ENVIRON["OLD"], a, " "); for (i = 1; i <= n; i++) if (!(a[i] in seen)) printf " %s", a[i] }')
  if [ -z "$an_missing" ]; then ok "$1"; else fail "$1: not listed under $2:$an_missing"; fi
}

chmod 500 "${record%/*}"
if hermetic_access_denied w "${record%/*}"; then
  raise_at "$base"
  expect_rc "an unwritable record fails the pass" 1
  expect_due_count "the alerts are raised all the same" 2
  all_named "every old item is listed while none is recorded" -
  raise_at "$base"
  expect_out "unrecorded, the new item's alert repeats" "raised${tab}f-121${tab}"
  expect_due_count "and so does the one for the old items" 4
  chmod 700 "${record%/*}"
  if cmp -s "$record" "$tmp/old-record"; then ok "the record is left as it was"; else fail "a failed write changed the record"; fi
  rm -rf "$events"
else
  chmod 700 "${record%/*}"
  echo "skip: an unwritable record (the mode does not deny access here)"
fi

raise_at "$base"
expect_rc "a pass with many old items due" 0
expect_due_count "one event for the old items and one for the new" 2
mc_run mc-event.sh list --program alpha
OUT=$(printf '%s\n' "$OUT" | grep 'follow-ups are due again')
group=${OUT%%"$tab"*}
expect_out "the event says how many there are" "${tab}120 follow-ups are due again"
expect_out "and how to list them" "mc-followups.sh list --program alpha"
all_named "every old item is listed under the event that raised it" "${group:-none}"
raise_at "$base"
expect_eq "the next pass raises none of them again" ""
ack f-1 "date:$day2" "handled for now"
list_at "$base"
expect_out "the list still names the ones not acknowledged" "${tab}f-2${tab}"
expect_no_out "an acknowledged item leaves the list" "${tab}f-1${tab}"

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all mc-followups-old-record tests passed"
