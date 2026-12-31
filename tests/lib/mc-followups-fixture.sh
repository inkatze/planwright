# shellcheck shell=bash
# shellcheck disable=SC2034 # day1 and day2 are read by the sourcing tests
# Shared fixture for the follow-up due-check tests, sourced after
# tests/lib/mc-autonomy-fixture.sh.
#
# An acknowledgement is stamped with the real clock, so the passes run at
# real days: $real is now, $base the first noon after today (UTC), $day1 its
# day and $day2 the day after. $record is the file of what was raised.

: "${fleet:?}" "${kb:?}" "${tab:?}"

real=$(date -u '+%s')
base=$((real - real % 86400 + 86400 + 43200))
day_of() { # day_of <epoch>: its UTC day
  # shell-gnu-only-flag: BSD date -r is the fallback when GNU date -d fails
  date -u -d "@$1" '+%Y-%m-%d' 2>/dev/null || date -u -r "$1" '+%Y-%m-%d'
}
today_day=$(day_of "$real")
day1=$(day_of "$base")
day2=$(day_of $((base + 86400)))
record="$fleet/mission-control/alpha/followups-raised"
events="$fleet/attention/mission-control/alpha/events"
ledger="$kb/followups.tsv"
ledger_head=$(head -n 2 "$ledger")

raise_at() { mc_run mc-followups.sh raise --program alpha --now "$1"; }
list_at() { mc_run mc-followups.sh list --program alpha --now "$1"; }

# reset_store: an empty ledger, no event and nothing raised.
reset_store() {
  printf '%s\n' "$ledger_head" >"$ledger"
  rm -rf "$events"
  rm -f "$record"
}

# row <id> <trigger> <text> [<acked>]: a ledger row written by hand, which
# costs no process; <acked> is a time stamp, - when it was not acknowledged.
row() {
  printf '%s\t%sT00:00:00Z\tmission-control\t%s\topen\t%s\t-\t-\toperator\t%s\t-\n' \
    "$1" "$today_day" "$2" "$3" "${4:--}" >>"$ledger"
}

ack() { # ack <id> <trigger> <next>
  mc_run mc-kb.sh followup ack --program alpha "$1" --next "$3" --trigger "$2"
  [ "$RC" -eq 0 ] || fail "the fixture cannot acknowledge $1: $ERR"
}

emit_at() { mc_run mc-event.sh emit --program alpha --now "$@"; } # emit_at <epoch> <kind> <subject> [<text>]

expect_eq_file() { # expect_eq_file <label> <file> <want>
  if [ "$(cat "$2")" = "$3" ]; then ok "$1"; else fail "$1: the file differs"; fi
}

# due_count: how many followup-due events the store holds.
due_count() {
  mc_run mc-event.sh list --program alpha
  printf '%s\n' "$OUT" | awk -F '\t' '$3 == "followup-due" { n++ } END { print n + 0 }'
}
expect_due_count() { # expect_due_count <label> <want>
  dc=$(due_count)
  if [ "$dc" = "$2" ]; then ok "$1"; else fail "$1: expected $2 followup-due events, got $dc"; fi
}
