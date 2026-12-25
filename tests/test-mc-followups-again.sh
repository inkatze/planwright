#!/bin/bash
# Tests for scripts/mc-followups.sh: a follow-up goes off once for each time
# it is scheduled, once when it is opened and once more after each
# acknowledgement, when its new date or event comes. The record of the
# version before is tested in tests/test-mc-followups-old-record.sh.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-followups-again.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-mc-followups-again.XXXXXX") || exit 1
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
  echo "FAIL: mktemp -d produced no usable directory" >&2
  exit 1
fi
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1
tab=$(printf '\t')

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"
# shellcheck source=tests/lib/mc-autonomy-fixture.sh
. "$here/lib/mc-autonomy-fixture.sh"
# shellcheck source=tests/lib/mc-followups-fixture.sh
. "$here/lib/mc-followups-fixture.sh"

# --- a date trigger --------------------------------------------------------
mc_run mc-kb.sh followup add --program alpha --owner mission-control --trigger "date:$today_day" --done operator --text "answer the ask"
id=$OUT
raise_at "$real"
expect_out "date: the item is raised when its date comes" "raised${tab}$id${tab}"
raise_at "$real"
expect_eq "date: not acknowledged, it stays quiet on the next pass" ""
ack "$id" "date:$day1" "look again on the new date"
raise_at "$real"
expect_eq "date: acknowledged, it stays quiet before the new date" ""
raise_at "$base"
expect_out "date: it goes off again when the new date comes" "raised${tab}$id${tab}"
raise_at "$base"
expect_eq "date: and only once for that acknowledgement" ""
# An acknowledgement is stamped to the second, so the next is a second on.
sleep 1.1
ack "$id" "date:$day1" "look once more"
raise_at "$base"
expect_out "date: acknowledged again onto the same date, it goes off once more" "raised${tab}$id${tab}"
raise_at "$base"
expect_eq "date: and once at most for the second acknowledgement" ""

# --- an event trigger ------------------------------------------------------
reset_store
emit_at $((real - 60)) merge-ready pr-1
row f-1 event:merge-ready "check the landing"
raise_at "$real"
expect_out "event: the item is raised by the event" "raised${tab}f-1${tab}"
ack f-1 event:merge-ready "look again at the next landing"
raise_at "$base"
expect_eq "event: an event older than the acknowledgement does not set it off" ""
emit_at "$base" merge-ready pr-2
raise_at "$base"
expect_out "event: it goes off again when the event comes again" "raised${tab}f-1${tab}"
raise_at "$base"
expect_eq "event: and only once for that acknowledgement" ""

# An event counts from the second of the acknowledgement on, and only one of
# the item's own class.
reset_store
ack_at=$((real - real % 86400 + 1))
row f-1 event:merge-ready "at the boundary" "${today_day}T00:00:01Z"
emit_at $((ack_at - 1)) merge-ready pr-1
emit_at "$base" ci-green pr-1
raise_at "$base"
expect_eq "event: one a second older, and a later one of another class, do not set it off" ""
expect_rc "event: and the quiet pass succeeds" 0
emit_at "$ack_at" merge-ready pr-2
raise_at "$base"
expect_out "event: one in the second of the acknowledgement does" "raised${tab}f-1${tab}"

# The store lists its oldest 500 events by default; the one that matters is
# the newest.
reset_store
row f-1 event:merge-ready "behind a long store"
mkdir -p "$events"
n=1000
while [ "$n" -lt 1501 ]; do
  printf '%s\tci-green\tpr-%s\t\n' "$real" "$n" >"$events/e$real.${n}ab"
  n=$((n + 1))
done
emit_at "$base" merge-ready pr-3
raise_at "$base"
expect_out "event: an event past the store's first 500 sets an item off" "raised${tab}f-1${tab}"

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all mc-followups-again tests passed"
