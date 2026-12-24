#!/bin/bash
# Tests for events whose subject is gone: the wake leaves them out and marks
# them submitted, and `mc-event.sh prune --gone` removes them from the store.
# The forge is a gh shim on PATH reading its answers from a file.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-event-gone.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC2034 # read by the sourced fixture
repo_root=$(cd "$here/.." && pwd)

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
tmp=$(cd "$tmp" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"

tab=$(printf '\t')

mkdir -p "$tmp/fakebin"
cat >"$tmp/fakebin/gh" <<'GHEOF'
#!/bin/sh
# gh pr view <n> --repo <slug> --json state --jq .state
[ "$1 $2" = "pr view" ] || {
  [ ! -f "$GH_SLOW" ] || exec sleep 60
  exit 2
}
printf '%s\n' "$3" >>"$GH_LOG"
[ "$4 $5" = "--repo acme/widgets" ] || exit 1
[ ! -f "$GH_FAIL" ] || exit 1
[ ! -f "$GH_SLOW" ] || exec sleep 60
awk -v n="$3" '$1 == n { print $2; f = 1 } END { exit !f }' "$GH_STATES"
GHEOF
chmod +x "$tmp/fakebin/gh"
export GH_STATES="$tmp/gh-states" GH_FAIL="$tmp/gh-fail" GH_LOG="$tmp/gh-log" GH_SLOW="$tmp/gh-slow"
printf '%s\n' "11 OPEN" "12 MERGED" "13 CLOSED" >"$GH_STATES"
PATH="$tmp/fakebin:$PATH"

setup() {
  reset_mc_fixture
  rm -rf "$fleet"
  rm -f "$GH_FAIL" "$GH_SLOW"
  cat >"$tracked" <<EOF
mission_control_programs: [alpha]
program_alpha_repositories: [$repo]
program_alpha_spec_root: $repo
program_alpha_sources: {work-items: specs:record}
EOF
  sess=$fleet/mission-control/sessions
  mkdir -p "$sess"
  printf 'format\t1\nprogram\talpha\nkind\tworker\nscope\ts\nbackend\tstream-json\nlaunched\t1\n' >"$sess/mc-live-1"
  mc_run fleet-state.sh register regw mission-control:alpha --backend stream-json
  mc_run fleet-state.sh register retw mission-control:alpha --backend stream-json
  mc_run fleet-state.sh retire retw mission-control:alpha --backend stream-json
  mkdir -p "$fleet/mission-control/alpha"
  printf 'format\t1\nsession\tmc-holder-2\nkind\tattended\nsince\t1\ngeneration\t2\n' >"$fleet/mission-control/alpha/holder"
  chmod 600 "$fleet/mission-control/alpha/holder"
  mc_run mc-wake.sh target add --program alpha tw
}

emit() { mc_run mc-event.sh emit --program alpha "$@"; }

# A backlog mixing gone and live subjects.
backlog() {
  emit pending-prompt mc-live-1 "live launched worker"
  live_a=$OUT
  emit pending-prompt-overdue regw "live registry worker"
  live_b=$OUT
  emit pending-prompt-overdue mc-retired-9 "retired worker"
  gone_a=$OUT
  emit pending-prompt mc-retired-8 "a chunk that also names a live worker's request"
  live_i=$OUT
  emit merge-ready acme:widgets:11 "open pr"
  live_c=$OUT
  emit merge-ready acme:widgets:12 "merged pr"
  gone_b=$OUT
  emit readiness-due acme:widgets:13 "closed pr"
  gone_c=$OUT
  emit handover-requested mc-holder-2 "ask the live holder"
  live_d=$OUT
  emit mission-control-announce mc-old-holder-1 "a past generation"
  gone_d=$OUT
  emit merge-ready pr-123456 "subject outside the grammar, unresolvable"
  live_e=$OUT
  emit merge-ready acme:widgets:99 "the forge does not know it"
  live_f=$OUT
  emit decision-queued some-item "a kind the filter does not read"
  live_g=$OUT
  emit pr-merged acme:widgets:12 "the landing notice itself"
  live_h=$OUT
  emit pending-prompt-overdue retw "a retired registry worker"
  gone_e=$OUT
  live_ids="$live_a $live_b $live_c $live_d $live_e $live_f $live_g $live_h $live_i"
  gone_ids="$gone_a $gone_b $gone_c $gone_d $gone_e"
}

count_events() {
  mc_run mc-event.sh list --program alpha
  printf '%s\n' "$OUT" | awk 'NF { n++ } END { print n + 0 }'
}

# A backlog mixing gone and live subjects relays only the live ones.
setup
backlog
mc_run mc-wake.sh compose --program alpha tw
case $OUT in
  "wake${tab}9${tab}"*) ok "the wake carries the live events only" ;;
  *) fail "expected a wake of 9 events, got: $OUT" ;;
esac
for id in $live_ids; do
  case $OUT in *"$id"*) ;; *) fail "live event $id missing from the wake" ;; esac
done
for id in $gone_ids; do
  case $OUT in *"$id"*) fail "gone event $id reached the wake" ;; esac
done
mc_run mc-event.sh list --program alpha --target tw --pending
for id in $gone_ids; do
  case $OUT in *"$id"*) fail "gone event $id is still pending" ;; esac
done
ok "the gone events left the pending set"
if [ "$(count_events)" -eq 14 ]; then ok "and stay listable"; else fail "the wake deleted events"; fi

# The prune mode removes only the gone-subject events.
setup
backlog
mc_run mc-event.sh prune --program alpha --gone --dry-run
case $OUT in "would-prune${tab}5") ok "--gone --dry-run counts the gone events" ;; *) fail "dry run said '$OUT'" ;; esac
if [ "$(count_events)" -eq 14 ]; then ok "a dry run removes nothing"; else fail "a dry run removed events"; fi
mc_run mc-event.sh prune --program alpha --gone
case $OUT in "pruned${tab}5") ok "--gone prunes the gone events" ;; *) fail "prune said '$OUT'" ;; esac
mc_run mc-event.sh list --program alpha
for id in $gone_ids; do
  case $OUT in *"$id"*) fail "gone event $id survived the prune" ;; esac
done
for id in $live_ids; do
  case $OUT in *"$id"*) ;; *) fail "live event $id was pruned" ;; esac
done
ok "only the gone events were pruned"

# A forge read that fails keeps its event, in the prune and in the wake.
setup
backlog
: >"$GH_FAIL"
: >"$GH_LOG"
mc_run mc-event.sh prune --program alpha --gone --dry-run
case $OUT in "would-prune${tab}3") ok "a failing forge keeps every pull request event" ;; *) fail "prune with a failing forge said '$OUT'" ;; esac
if [ "$(wc -l <"$GH_LOG" | tr -d ' ')" -eq 1 ]; then
  ok "and is asked once, the rest kept unread"
else
  fail "a failing forge was asked $(wc -l <"$GH_LOG" | tr -d ' ') times"
fi
mc_run mc-wake.sh compose --program alpha tw
case $OUT in
  *"$gone_b"*"$gone_c"* | *"$gone_c"*"$gone_b"*) ok "the unjudged pull request events still wake" ;;
  *) fail "a pull request event was dropped on a failed forge read: $OUT" ;;
esac

# A forge that hangs never holds a wake past the time the panel mod gives a
# script: the wake still comes, with every unjudged event in it. The merge-ready
# one naming a head is checked apart from the others and left for a later wake.
setup
backlog
emit merge-ready acme:widgets:14 "acme/widgets#14 is ready: --match-head-commit 1111111111111111111111111111111111111111"
hung=$OUT
: >"$GH_SLOW"
slow_from=$SECONDS
mc_run mc-wake.sh compose --program alpha tw
slow_took=$((SECONDS - slow_from))
rm -f "$GH_SLOW"
case $OUT in *"$live_a"*) ok "a hung forge does not cost the session its wake" ;; *) fail "no wake with a hung forge: $OUT" ;; esac
case $OUT in *"$hung"*) fail "a merge-ready event nothing could check was sent" ;; *) ok "and the merge-ready event it could not check waits" ;; esac
if [ "$slow_took" -lt 50 ]; then ok "and does not wait out the hung reads"; else fail "the wake took ${slow_took}s behind a hung forge"; fi

# No holder record keeps the handover and announce events.
setup
backlog
rm -f "$fleet/mission-control/alpha/holder"
mc_run mc-event.sh prune --program alpha --gone
case $OUT in "pruned${tab}4") ok "with no holder the handover and announce events are kept" ;; *) fail "prune with no holder said '$OUT'" ;; esac
mc_run mc-wake.sh compose --program alpha tw
case $OUT in *"$gone_d"*) ok "and still wake" ;; *) fail "an announce event was dropped with no holder" ;; esac

# An unreadable session list keeps the session events (skipped where the
# running user, root among them, still reads it under mode 000).
setup
backlog
chmod 000 "$sess"
if [ ! -r "$sess" ]; then
  mc_run mc-event.sh prune --program alpha --gone
  mc_run mc-event.sh list --program alpha
  case $OUT in *"$gone_a"*) ok "a session event is kept while the session list cannot be read" ;; *) fail "a session event was dropped" ;; esac
else
  echo "skip: unreadable session list: the running user still reads $sess under mode 000"
fi
chmod 755 "$sess"

# An unreadable fleet registry keeps the session events too, though the
# launcher's list alone still names a session.
setup
backlog
chmod 000 "$fleet/registry"
if [ ! -r "$fleet/registry" ]; then
  mc_run mc-event.sh prune --program alpha --gone
  mc_run mc-event.sh list --program alpha
  case $OUT in *"$live_b"*) ok "a live registry worker's event is kept while the registry cannot be read" ;; *) fail "a live registry worker's event was dropped on an unreadable registry" ;; esac
else
  echo "skip: unreadable registry: the running user still reads $fleet/registry under mode 000"
fi
chmod 600 "$fleet/registry"

# An event that cannot be opened is never listed under the fields of the one
# before it, which would have it judged by that one's subject.
setup
emit merge-ready acme:widgets:12 "merged pr"
emit pending-prompt mc-live-1 "a live prompt"
shut=$OUT
chmod 000 "$fleet/attention/mission-control/alpha/events/$shut"
if [ ! -r "$fleet/attention/mission-control/alpha/events/$shut" ]; then
  mc_run mc-event.sh list --program alpha
  case $OUT in *"$shut"*) fail "an unreadable event was listed with another's fields: $OUT" ;; *) ok "an unreadable event takes no other event's fields" ;; esac
else
  echo "skip: unreadable event: the running user still reads it under mode 000"
fi
chmod 600 "$fleet/attention/mission-control/alpha/events/$shut"

# Of one kind, only that kind is judged: settled prompts go with no question to
# the forge, a waiting one and one that cannot be judged stay, and the removal
# starts no process per event.
setup
prompt_tail='; fleet-streamjson.sh answer <worker> <id> --allow or --deny settles one'
sj=$fleet/streamjson
mkdir -p "$sj/pw-1" "$sj/pw-shut"
printf 'dddd4444-0001\tpermission\t1000\tpending\ndddd4444-0002\tpermission\t1000\tanswered\t1001\n' >"$sj/pw-1/journal"
emit merge-ready acme:widgets:12 "merged pr"
emit pending-prompt pw-1 "1 request waiting on a decision: pw-1 dddd4444-0001$prompt_tail"
kp_waits=$OUT
emit pending-prompt pw-1 "1 request waiting on a decision: pw-shut dddd4444-0003$prompt_tail"
kp_shut=$OUT
emit pending-prompt pw-1 "a text the rule does not know"
kp_odd=$OUT
kp_ev=$fleet/attention/mission-control/alpha/events
kp_mk=$fleet/attention/mission-control/alpha/marks/tw
mkdir -p "$kp_mk"
for i in 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29; do
  printf '2000\tpending-prompt\tpw-1\t1 request waiting on a decision: pw-1 dddd4444-0002%s\n' "$prompt_tail" >"$kp_ev/e2000.00${i}ab"
  printf 'submitted\n' >"$kp_mk/e2000.00${i}ab"
done
printf 'submitted\n' >"$kp_mk/$kp_waits"
# A journal that is a directory is one nobody can read, root included.
mkdir "$sj/pw-shut/journal"
mkdir -p "$tmp/countbin"
real_rm=$(type -P rm)
printf '#!/bin/sh\necho started >>"%s"\nexec "%s" "$@"\n' "$tmp/rm.log" "$real_rm" >"$tmp/countbin/rm"
chmod +x "$tmp/countbin/rm"
if real_perl=$(type -P perl); then
  printf '#!/bin/sh\necho started >>"%s"\nexec "%s" "$@"\n' "$tmp/rm.log" "$real_perl" >"$tmp/countbin/perl"
  chmod +x "$tmp/countbin/perl"
  kp_most=5
else
  # Without perl each event takes a removal, and its marks one more.
  kp_most=45
fi
: >"$tmp/rm.log"
: >"$GH_LOG"
PATH="$tmp/countbin:$PATH" mc_run mc-event.sh prune --program alpha --gone --kind pending-prompt
case $OUT in "pruned${tab}20") ok "a prune of one kind drops its settled prompts" ;; *) fail "the prune of settled prompts said '$OUT' $ERR" ;; esac
if [ ! -s "$GH_LOG" ]; then ok "without asking the forge about the other kinds"; else fail "the prune of prompts asked the forge"; fi
rm_n=$(grep -c . "$tmp/rm.log")
if [ "$rm_n" -ge 1 ] && [ "$rm_n" -le "$kp_most" ]; then ok "and in $rm_n removals"; else fail "20 events took $rm_n removals"; fi
if [ -f "$kp_ev/$kp_waits" ] && [ -f "$kp_mk/$kp_waits" ]; then ok "a prompt still waiting stays, with its mark"; else fail "a waiting prompt or its mark was dropped"; fi
if [ -f "$kp_ev/$kp_shut" ]; then ok "a prompt whose journal cannot be read stays"; else fail "a prompt nobody could judge was dropped"; fi
if [ -f "$kp_ev/$kp_odd" ]; then ok "and one whose text names no request"; else fail "a prompt naming no request was dropped"; fi
if [ -z "$(find "$kp_mk" -name 'e2000.*')" ]; then ok "the dropped events' marks go with them"; else fail "marks of dropped events are left"; fi

# A marks folder with a line break in its name is one path to the prune, never
# two: the part after the break names a linked folder the prune skips, and the
# file behind it stays.
setup
emit pr-merged acme:widgets:12 "the landing notice itself"
nl_id=$OUT
nl_marks=$fleet/attention/mission-control/alpha/marks
mkdir -p "$tmp/outside" "$nl_marks/odd
linked"
ln -s "$tmp/outside" "$nl_marks/linked"
printf 'keep me\n' >"$tmp/outside/$nl_id"
printf 'submitted\n' >"$nl_marks/odd
linked/$nl_id"
mc_run mc-event.sh prune --program alpha --kind pr-merged
case $OUT in "pruned${tab}1") ok "a store with an odd marks folder is pruned" ;; *) fail "the prune beside an odd marks folder said '$OUT' $ERR" ;; esac
if [ -f "$tmp/outside/$nl_id" ]; then ok "a file outside the marks survives it"; else fail "the prune deleted a file outside the marks"; fi
if [ -e "$nl_marks/odd
linked/$nl_id" ]; then fail "the odd folder kept its mark"; else ok "and the odd folder's own mark goes"; fi

if [ "$failures" -ne 0 ]; then
  echo "test-mc-event-gone: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-event-gone: all passed"
