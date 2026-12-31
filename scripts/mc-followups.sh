#!/usr/bin/env bash
# mc-followups.sh — the runner pass's due check: every open follow-up in the
# program's ledger whose date has come, or whose event the attention store
# has seen, is raised as a `followup-due` event (items of an old record can
# share one), so a due promise, deferral or open question wakes a turn that
# starts it instead of waiting to be remembered. `list` names what was raised.
#
# `mc-followups.sh --help` prints the contract: verbs, outputs, exit codes.
set -u
set -f
LC_ALL=C
export LC_ALL
unset CDPATH

prog=mc-followups
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
for lib in echo-safety.sh mc-lib.sh; do
  if [ ! -r "$script_dir/$lib" ]; then
    printf '%s\n' "$prog: $lib is missing or unreadable (broken install)" >&2
    exit 2
  fi
done
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh" || exit 2
# shellcheck source=scripts/mc-lib.sh
. "$script_dir/mc-lib.sh" || exit 2

EVENT_TEXT_MAX=300
tab=$(printf '\t')

usage() {
  mc_usage_fail "usage: mc-followups.sh raise|list --program <p> [--now <epoch>]"
}

help_text() {
  cat <<'HELP'
mc-followups.sh — the runner pass's due check: every open follow-up in the
program's ledger (scripts/mc-kb.sh followup) that is due is raised as one
`followup-due` event, so it is started, not remembered.

Usage:
  mc-followups.sh raise --program <p> [--now <epoch>]
      ask the ledger what is due (`mc-kb.sh followup due`) for the UTC day
      of now and every event kind the program's attention store holds, and
      emit one followup-due event per due item, its subject the item's id
      and its text the owner, the trigger and the ask. Prints
      raised<TAB><follow-up id><TAB><event id> per item. An item goes off
      once for each time it is scheduled: once when it is opened, and once
      more after each acknowledgement (mc-kb.sh followup ack), when its new
      date comes or an event of its new class is raised no earlier than the
      acknowledgement. Until it is acknowledged again it stays quiet, even
      once the event is pruned: <runtime>/followups-raised keeps
      id<TAB>acked<TAB>trigger<TAB>event id for the last time it went off.
      Closing the item (mc-kb.sh followup close) ends it. A program with no
      ledger yet raises nothing.

      A line of that file holding only an id is from a version that never
      raised an item twice. Its item is due again when it was acknowledged,
      unless the store holds a followup-due event for it from after that,
      which is then recorded. One such item due in a pass has `due again: `
      ahead of its text; two or more are raised as one event, its subject
      followups-due-again and its text their count and the list command
      below.
  mc-followups.sh list --program <p> [--now <epoch>]
      the open items that went off and were not acknowledged since, and
      those due but not recorded as raised, one line each:
      <event id><TAB><id><TAB><owner><TAB><trigger><TAB><acked><TAB><next>
      <TAB><text>, the event being the one that raised the item, or - when
      none is recorded.

Exit codes: 0 done; 1 the ledger, the event store or the record cannot be
read or written (an alert that could not be recorded is raised again on the
next pass); 2 usage; 3 the program is not configured.

Portable bash 3.2 / BSD tooling.
HELP
}
case ${1:-} in
  --help | -h)
    help_text
    exit 0
    ;;
esac
[ $# -ge 1 ] || usage
verb=$1
shift
case $verb in raise | list) ;; *) usage ;; esac
program=""
now=""
while [ $# -gt 0 ]; do
  case $1 in
    --program | --now)
      [ $# -ge 2 ] || usage
      case $1 in
        --program) program=$2 ;;
        --now) now=$2 ;;
      esac
      shift 2
      ;;
    *) usage ;;
  esac
done
[ -n "$program" ] || usage
mc_now_arg "$now"
mc_require_program "$program"
now_args=()
[ -z "$now" ] || now_args=(--now "$now")

home=$(/bin/bash "$script_dir/mc-program.sh" get "$program" home) || mc_fail "the home of program $program does not resolve"
[ -f "$home/kb/followups.tsv" ] || exit 0
runtime=$(mc_runtime "$program") || mc_fail "cannot create the runtime directory for '$program'"
raised="$runtime/followups-raised"
[ ! -e "$raised" ] || [ -f "$raised" ] || mc_fail "$raised is not a regular file"

day=$(mc_iso "$NOW") || mc_fail "cannot read the date of now"
day=${day%%T*}

# The event kinds the store holds are the events the pass has seen; the
# followup-due events this script wrote are left out, so an item never
# triggers itself. The limit is far past any store: the listing starts at the
# oldest event, and the one an item waits on is among the newest.
events=$(mc_event list --program "$program" --limit 1000000 2>/dev/null) || mc_fail "cannot read the event store"
event_args=()
for kind in $(printf '%s\n' "$events" | awk -F '\t' '$3 != "followup-due" && $3 != "" { print $3 }' | sort -u); do
  event_args+=(--event "$kind")
done

due=$(mc_kb followup due --program "$program" --date "$day" ${event_args[@]+"${event_args[@]}"}) \
  || mc_fail "cannot read the follow-up ledger"
seen=""
if [ -f "$raised" ]; then seen=$(cat "$raised") || mc_fail "cannot read $raised"; fi
# While the record holds an id-only line, raise reads the whole ledger too:
# what the store shows went off is recorded even when it is not due now.
rows=""
if [ "$verb" = list ] || printf '%s\n' "$seen" | grep -q "^[^$tab][^$tab]*\$"; then
  rows=$(mc_kb followup list --program "$program") || mc_fail "cannot read the follow-up ledger"
fi
[ "$verb" = list ] || [ -n "$due$rows" ] || exit 0

# tagged <tag> <rows>: the rows, each with the tag as a first field.
tagged() { [ -z "$2" ] || printf '%s\n' "$2" | T=$1 awk '{ print ENVIRON["T"] "\t" $0 }'; }

# The one reading of what went off: the events (E), the record (R), the due
# rows (D) and, when it was read, the whole ledger (L). For raise, one
# <again|new><TAB><id><TAB><acked><TAB><trigger><TAB><owner><TAB><text> line
# per due item that has not gone off for its present schedule, `again` for
# one an id-only line holds, and one went<TAB><id><TAB><acked><TAB><trigger>
# <TAB><event id> line per open item, due or not, only the store shows went
# off for it; for list, the lines the help describes.
items=$(
  {
    tagged E "$events"
    tagged R "$seen"
    tagged D "$due"
    tagged L "$rows"
  } | V=$verb awk -F '\t' -v OFS='\t' '
    # at <time stamp>: its epoch; 0 for one that is no time stamp, so an
    # unreadable acknowledgement alerts rather than hides. Civil-date
    # arithmetic, since the date flags differ across GNU, BSD and busybox.
    function at(s,   a, y, m, era, yoe, doy) {
      if (s !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z$/) return 0
      split(s, a, /[-T:Z]/)
      y = a[1] + 0; m = a[2] + 0
      if (m <= 2) y--
      era = int(y / 400); yoe = y - era * 400
      doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + a[3] - 1
      return (era * 146097 + yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy - 719468) * 86400 + a[4] * 3600 + a[5] * 60 + a[6]
    }
    # bare: whether the record holds only the id of the item.
    function bare(id) { return (id in old) && !(id in kept) }
    # went_off: whether the item went off for its present schedule, BY the
    # event that raised it.
    function went_off(id, acked, trig) {
      BY = "-"
      if ((id, acked, trig) in rec) { BY = rec[id, acked, trig]; return 1 }
      if (!bare(id)) return 0
      if (id in last && (acked == "-" || (at(acked) && last[id] > at(acked)))) { BY = by[id]; return 1 }
      return acked == "-"
    }
    # came: whether a due trigger came for this schedule. A date did; an
    # event raised before the acknowledgement is the one it answered.
    function came(acked, trig) {
      return trig !~ /^event:/ || acked == "-" || newest[substr(trig, 7)] + 0 >= at(acked)
    }
    { acked = $11 == "" ? "-" : $11 }
    # A `due again` event is this version raising an id-only item. While the
    # line still holds only the id, that event was not recorded, so it does
    # not count and the alert repeats.
    $1 == "E" && $4 == "followup-due" && $6 !~ /^due again: / { if (!($5 in last) || $3 + 0 >= last[$5]) { last[$5] = $3 + 0; by[$5] = $2 } }
    $1 == "E" && $4 != "followup-due" { if ($3 + 0 > newest[$4] + 0) newest[$4] = $3 + 0 }
    $1 == "R" && NF == 2 { old[$2] = 1 }
    $1 == "R" && NF > 2 { kept[$2] = 1; rec[$2, $3, $4] = $5 }
    $1 == "D" && came(acked, $5) {
      due[$2, acked, $5] = 1
      if (ENVIRON["V"] == "raise" && !went_off($2, acked, $5)) print (bare($2) ? "again" : "new"), $2, acked, $5, $4, $7
    }
    $1 == "L" && ENVIRON["V"] == "raise" {
      if ($6 == "open" && bare($2) && acked != "-" && went_off($2, acked, $5)) print "went", $2, acked, $5, BY
      next
    }
    $1 == "L" && $6 == "open" && (went_off($2, acked, $5) || (($2, acked, $5) in due)) { print BY, $2, $4, $5, acked, $12, $7 }
  '
) || mc_fail "cannot tell which follow-ups are due"
[ -n "$items" ] || exit 0
if [ "$verb" = list ]; then
  printf '%s\n' "$items" | mc_clean_text
  exit 0
fi

# record <lines>: the record lines of items that went off, each in place of
# its item's line before. Called after the event lands, so a failed write
# repeats the event on the next pass instead of losing the alert.
record() {
  [ -n "$1" ] || return 1
  rc_kept=""
  if [ -e "$raised" ]; then
    rc_kept=$(printf '%s\n' "$1" | awk -F '\t' 'NR == FNR { drop[$1] = 1; next } !($1 in drop)' - "$raised") || return 1
  fi
  printf '%s\n' "${rc_kept:+$rc_kept
}$1" | mc_write "$raised"
}

status=0
# An item only the store shows went off is recorded, so it stays quiet once
# its event is pruned.
went=$(printf '%s\n' "$items" | grep "^went$tab" | cut -f 2-)
if [ -n "$went" ]; then
  if ! record "$went"; then
    printf '%s\n' "$prog: cannot record the items the store shows raised" >&2
    status=1
  fi
  items=$(printf '%s\n' "$items" | grep -v "^went$tab")
fi

# raise_items <subject> <text> <items>: one event for the items, recorded
# and printed.
raise_items() {
  ri_ev=$(mc_event emit --program "$program" ${now_args[@]+"${now_args[@]}"} -- followup-due "$1" "$2") || {
    status=1
    return
  }
  if ! record "$(printf '%s\n' "$3" | E=$ri_ev awk -F '\t' -v OFS='\t' '{ print $2, $3, $4, ENVIRON["E"] }')"; then
    printf '%s\n' "$prog: cannot record $1 as raised" >&2
    status=1
  fi
  printf '%s\n' "$3" | E=$ri_ev awk -F '\t' '{ print "raised\t" $2 "\t" ENVIRON["E"] }'
}

# Items an id-only line holds can fall due by the hundred on the first pass
# of this version, so they share one event instead of a wake each.
again=$(printf '%s\n' "$items" | grep "^again$tab")
again_n=$(printf '%s\n' "$again" | grep -c .)
if [ "$again_n" -ge 2 ]; then
  raise_items followups-due-again \
    "$again_n follow-ups are due again, each acknowledged with no later alert known. List them: mc-followups.sh list --program $program (first column: this event; - means no event is recorded for the item, as when this one could not be)" \
    "$again"
  items=$(printf '%s\n' "$items" | grep "^new$tab")
fi
while IFS="$tab" read -r state id acked trigger owner text; do
  [ -n "$id" ] || continue
  text=$(sanitize_printable "$text")
  text=$(printf '%s' "$text" | cut -c "1-$EVENT_TEXT_MAX")
  mark=""
  [ "$state" != again ] || mark="due again: "
  raise_items "$id" "$mark$owner, trigger $trigger: $text" "$state$tab$id$tab$acked$tab$trigger"
done <<ITEMS
$items
ITEMS
exit "$status"
