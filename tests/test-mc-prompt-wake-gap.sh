#!/bin/bash
# Tests that no worker prompt goes unheard: each new request raises exactly
# one pending-prompt event and one wake, whatever happened to the session
# that launched the worker, however many finished workers the fleet home
# holds, and however long the program's event history is.
#
# The end-to-end case runs two real supervised sessions over shim CLIs, with
# no keeper pass and no runner.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-prompt-wake-gap.sh
set -u
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
# shellcheck source=tests/lib/mc-keeper-fixture.sh
. "$here/lib/mc-keeper-fixture.sh" || exit 1
# shellcheck source=tests/lib/poll-until.sh
. "$here/lib/poll-until.sh"

shared="$adopter/planwright.yml"
mv "$tracked" "$shared" && : >"$tracked" || exit 1

mc_name=mc-alpha-mission-control-00000000aa
w_name=mc-alpha-worker-00000000bb
req1=aaaa1111-bbbb-cccc-dddd-eeee00000001
req2=aaaa1111-bbbb-cccc-dddd-eeee00000002

sj() { # the supervisor's verbs against the fixture, the scratch directory SJ_TMPDIR
  (MC_ENV_CWD=$repo mc_env env PLANWRIGHT_REPO_ROOT="$repo" TMPDIR="${SJ_TMPDIR:-$tmp}" \
    PLANWRIGHT_STREAMJSON_CLI="$tmp/bin/claude-$SJ_SHIM" SHIM_RECORD_DIR="$tmp/rec-$SJ_SHIM" \
    /bin/sh "$repo_root/scripts/fleet-streamjson.sh" "$@")
}
sj_pids=""
cleanup() {
  for cl_w in $mc_name $w_name; do
    SJ_SHIM=worker sj stop "$cl_w" --grace 2 >/dev/null 2>&1
  done
  # shellcheck disable=SC2086 # one pid per word
  [ -z "$sj_pids" ] || kill $sj_pids 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

row() { # row <name> <program> <kind>: the launcher's registry row
  mkdir -p "$fleet/mission-control/sessions"
  printf 'format\t1\nname\t%s\nstate\tlaunched\nprogram\t%s\nkind\t%s\nscope\tx\nbackend\tstream-json\nhandle\t%s\nlaunched\t1\n' \
    "$1" "$2" "$3" "$1" >"$fleet/mission-control/sessions/$1"
}
events_naming() { # events_naming <kind> <request id>: alpha's events of the kind whose text names the request
  mc_run mc-event.sh list --program alpha --limit 100000
  printf '%s\n' "$OUT" | K=$1 R=$2 awk -F '\t' '$3 == ENVIRON["K"] && index($5, ENVIRON["R"]) { n++ } END { print n + 0 }'
}
expect_events() { # expect_events <label> <want> <kind> <request id>
  ee_n=$(events_naming "$3" "$4")
  if [ "$ee_n" -eq "$2" ]; then ok "$1"; else fail "$1: $ee_n $3 event(s) name $4, expected $2"; fi
}
raised() { [ "$(events_naming pending-prompt "$1")" -ge 1 ]; }
arrival() { # arrival <worker> <now> [<scratch directory>]
  OUT=$(MC_ENV_CWD=$repo mc_env env PATH="$tmp/bin:$PATH" TMPDIR="${3:-$tmp}" PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
    /bin/bash "$repo_root/scripts/mc-keeper.sh" arrival --worker "$1" --now "$2" 2>"$tmp/arrival.err")
  RC=$?
  ERR=$(cat "$tmp/arrival.err")
}
watch_at() { # watch_at <now>: one keeper pass
  OUT=$(cd "$repo" && mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_MC_PROGRAM=alpha PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
    /bin/bash "$repo_root/scripts/mc-keeper.sh" watch --now "$1" 2>"$tmp/watch.err")
}
request() { # request <worker> <request id> <received>: one more pending request on a live worker alpha owns
  mkdir -p "$fleet/streamjson/$1"
  printf '%s\tpermission\t%s\tpending\n' "$2" "$3" >>"$fleet/streamjson/$1/journal"
  printf '%s\n' "$$" >"$fleet/streamjson/$1/supervisor.pid"
  printf '%s\n' "$$" >"$fleet/streamjson/$1/worker.pid"
  printf 'demo:task-9\n' >"$fleet/streamjson/$1/scope"
  own_worker "$1" mission-control:alpha
}
settle() { # settle <worker> <request id> answered|pending <epoch>: the request's state, as the rung rewrites it
  I=$2 S=$3 E=$4 awk -F '\t' -v OFS='\t' '$1 == ENVIRON["I"] { $4 = ENVIRON["S"]; $5 = ENVIRON["E"] } { print }' \
    "$fleet/streamjson/$1/journal" >"$tmp/journal.new" && mv "$tmp/journal.new" "$fleet/streamjson/$1/journal"
}
finished_workers() { # finished_workers <from> <to>: worker directories whose every request is settled
  fw_i=$1
  while [ "$fw_i" -le "$2" ]; do
    mkdir -p "$fleet/streamjson/old-$fw_i"
    printf 'cccc3333-bbbb-cccc-dddd-%012d\tpermission\t100\tanswered\t110\n' "$fw_i" >"$fleet/streamjson/old-$fw_i/journal"
    printf 'result\tsuccess\t200\tfalse\n' >"$fleet/streamjson/old-$fw_i/result"
    fw_i=$((fw_i + 1))
  done
}
# count_tools <file>: from here on every awk, cut and sed the scripts start
# adds a line to the file, so a test can tell work done per worker or per
# event from work done once.
real_awk=$(command -v awk)
count_tools() {
  for ct_t in awk cut sed; do
    printf '#!/bin/sh\nprintf "x\\n" >>"%s"\nexec "%s" "$@"\n' "$1" "$(command -v "$ct_t")" >"$tmp/bin/$ct_t"
    chmod +x "$tmp/bin/$ct_t"
  done
  : >"$1"
}
uncount_tools() { rm -f "$tmp/bin/awk" "$tmp/bin/cut" "$tmp/bin/sed"; }
lines() { "$real_awk" 'END { print NR }' "$1"; }

# ---------------------------------------------------------------------------
# A worker outlives the session that launched it: that session's scratch
# directory, which the supervisor inherited, is gone, and the worker's earlier
# prompt has been answered and its wake delivered. Its next prompt is raised
# and wakes mission control all the same.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/rec-mc" "$tmp/rec-worker" "$tmp/launcher-scratch"
cp "$repo_root"/config/*-settings.json "$core/config/"
cat >"$tmp/bin/claude-mc" <<'SHIM'
#!/bin/sh
while IFS= read -r line; do
  printf '%s\n' "$line" >>"$SHIM_RECORD_DIR/stdin"
done
SHIM
cat >"$tmp/bin/claude-worker" <<'SHIM'
#!/bin/sh
ask() {
  printf '{"type":"control_request","request_id":"%s","request":{"subtype":"can_use_tool","tool_name":"Write","input":{"file_path":"/x/y.txt","content":"hello"},"tool_use_id":"t"}}\n' "$1"
}
IFS= read -r line
[ -z "${PLANWRIGHT_HOOK_HEARTBEAT:-}" ] || : >"$PLANWRIGHT_HOOK_HEARTBEAT"
printf '{"type":"system","subtype":"init","cwd":"/x","session_id":"11111111-2222-3333-4444-555555555555","tools":[]}\n'
ask "$SHIM_REQ1"
until [ -e "$SHIM_RECORD_DIR/go" ]; do sleep 0.2; done
ask "$SHIM_REQ2"
exec cat >"$SHIM_RECORD_DIR/hold.out"
SHIM
chmod +x "$tmp/bin/claude-mc" "$tmp/bin/claude-worker"
printf 'begin\n' >"$tmp/prompt"
row "$mc_name" alpha mission-control
row "$w_name" alpha worker
(SJ_SHIM=mc sj launch "$mc_name" mission-control:alpha --prompt-file "$tmp/prompt" --foreground >"$tmp/mc.out" 2>&1) &
sj_pids="$sj_pids $!"
poll_until --what "mission control's first turn" -- grep -q '"type":"user"' "$tmp/rec-mc/stdin" \
  || fail "the fixture mission-control session never started: $(cat "$tmp/mc.out")"
mc_run mc-wake.sh target add --program alpha "$mc_name"
(SJ_SHIM=worker SJ_TMPDIR="$tmp/launcher-scratch" SHIM_REQ1=$req1 SHIM_REQ2=$req2 \
  sj launch "$w_name" demo:task-9 --prompt-file "$tmp/prompt" --foreground >"$tmp/w.out" 2>&1) &
sj_pids="$sj_pids $!"
if poll_until --what "the first prompt's event" -- raised "$req1"; then
  ok "a worker's first prompt is raised"
else
  fail "the first prompt was never raised: $(cat "$tmp/w.out")"
fi
if [ -d "$fleet/tmp" ]; then
  ok "while the launcher's scratch directory still stands, the supervisor already keeps its own"
else
  fail "the supervisor still uses the scratch directory of the session that launched it"
fi
poll_until --what "the first prompt's wake" -- grep -q "pending-prompt $w_name" "$tmp/rec-mc/stdin" \
  || fail "the first prompt never woke mission control"
wakes_before=$(grep -c "pending-prompt $w_name" "$tmp/rec-mc/stdin")
SJ_SHIM=worker sj answer "$w_name" "$req1" --allow >"$tmp/answer.out" 2>&1 \
  || fail "the first prompt could not be answered: $(cat "$tmp/answer.out")"
rm -rf "$tmp/launcher-scratch"
: >"$tmp/rec-worker/go"
if poll_until --what "the second prompt's event" -- raised "$req2"; then
  ok "its next prompt is raised after the first was answered and its launcher's scratch directory is gone"
else
  fail "the prompt after an answered one was never raised: $(cat "$fleet/streamjson/$w_name/supervisor.log")"
fi
more_wakes() { [ "$(grep -c "pending-prompt $w_name" "$tmp/rec-mc/stdin")" -gt "$wakes_before" ]; }
if poll_until --what "the second prompt's wake" -- more_wakes; then
  ok "and wakes mission control again"
else
  fail "the second prompt never woke mission control"
fi
expect_events "the first prompt has one event" 1 pending-prompt "$req1"
expect_events "and the second has one" 1 pending-prompt "$req2"
for st_w in "$w_name" "$mc_name"; do
  SJ_SHIM=worker sj stop "$st_w" --grace 2 >/dev/null 2>&1
done
# shellcheck disable=SC2086 # one pid per word
poll_until --what "the supervisors' exit" -- pid_gone $sj_pids || fail "a fixture supervisor outlived its stop"
rm -rf "$fleet/streamjson/$w_name" "$fleet/mission-control/sessions/$w_name"
mc_row alpha live

# The verb alone, run by a supervisor started before this change: a scratch
# directory that is gone stops nothing.
request gap-scratch dddd4444-bbbb-cccc-dddd-000000000001 5000
arrival gap-scratch 5005 "$tmp/gone"
expect_rc "an arrival whose scratch directory is gone" 0
expect_out "raises its request" "announced${tab}pending-prompt${tab}gap-scratch"

# What an arrival cannot read is named, since the watch reads it in another
# environment and may never meet the failure.
request gap-quiet dddd4444-bbbb-cccc-dddd-000000000002 5100
chmod 000 "$fleet/mission-control/sessions"
if hermetic_access_denied r "$fleet/mission-control/sessions"; then
  arrival gap-quiet 5105
  chmod 755 "$fleet/mission-control/sessions"
  expect_no_out "an arrival that cannot read the launcher's sessions raises nothing" "announced"
  case $ERR in
    *gap-quiet*) ok "and says on stderr whose request it left" ;;
    *) fail "the arrival gave up without a word: '$ERR'" ;;
  esac
else
  chmod 755 "$fleet/mission-control/sessions"
  echo "skip: the unreadable launcher sessions case (the mode does not deny reading here)"
fi
settle gap-quiet dddd4444-bbbb-cccc-dddd-000000000002 answered 5110

# ---------------------------------------------------------------------------
# Several workers prompt at once, beside a keeper pass and a fleet home full
# of finished workers: every request has exactly one event.
# ---------------------------------------------------------------------------
finished_workers 1 150
burst_pids=""
burst_n=8
i=1
while [ "$i" -le "$burst_n" ]; do
  request "gap-burst-$i" "eeee5555-bbbb-cccc-dddd-00000000000$i" 6000
  i=$((i + 1))
done
(watch_at 6004) &
burst_pids="$burst_pids $!"
i=1
while [ "$i" -le "$burst_n" ]; do
  (arrival "gap-burst-$i" 6005) &
  burst_pids="$burst_pids $!"
  i=$((i + 1))
done
for bp in $burst_pids; do wait "$bp"; done
watch_at 6010
i=1 burst_bad=""
while [ "$i" -le "$burst_n" ]; do
  # An event names every request still waiting, so a request is counted by the
  # event it leads or by the one record of what was announced.
  bn=$(grep -c "eeee5555-bbbb-cccc-dddd-00000000000$i" "$fleet/mission-control/alpha/keeper-arrivals")
  raised "eeee5555-bbbb-cccc-dddd-00000000000$i" && [ "$bn" -eq 1 ] || burst_bad="$burst_bad $i:$bn"
  i=$((i + 1))
done
if [ -z "$burst_bad" ]; then
  ok "a burst from $burst_n workers beside a keeper pass raises every request, each recorded once"
else
  fail "requests of the burst not raised exactly once (worker:records):$burst_bad"
fi
i=1
while [ "$i" -le "$burst_n" ]; do
  settle "gap-burst-$i" "eeee5555-bbbb-cccc-dddd-00000000000$i" answered 6020
  i=$((i + 1))
done

# A keeper pass does its per-worker work only for workers with something
# waiting: finished ones, which pile up for weeks, add none, so the lock an
# arrival waits for is held briefly however many there are.
count_tools "$tmp/count.a"
watch_at 6100
uncount_tools
finished_workers 151 300
count_tools "$tmp/count.b"
watch_at 6110
uncount_tools
grew=$(($(lines "$tmp/count.b") - $(lines "$tmp/count.a")))
if [ "$grew" -lt 50 ]; then
  ok "150 more finished workers add no work to a keeper pass ($grew more tool runs)"
else
  fail "150 more finished workers cost a keeper pass $grew more tool runs"
fi

# ---------------------------------------------------------------------------
# A request asked again under its own id, after its answer was lost with a
# killed worker, is a new prompt.
# ---------------------------------------------------------------------------
again=ffff6666-bbbb-cccc-dddd-000000000001
request gap-again "$again" 7000
arrival gap-again 7005
expect_events "a request is raised when first asked" 1 pending-prompt "$again"
settle gap-again "$again" answered 7010
settle gap-again "$again" pending 7020
arrival gap-again 7025
expect_out "asked again under the same id it is raised again" "announced${tab}pending-prompt${tab}gap-again"
arrival gap-again 7026
expect_no_out "once" "announced"
watch_at 7030
expect_events "the keeper pass after it adds none" 2 pending-prompt "$again"
settle gap-again "$again" answered 7040

# ---------------------------------------------------------------------------
# A keeper pass that cannot read the program list forgets nothing it had
# announced, so the next healthy pass raises nothing twice.
# ---------------------------------------------------------------------------
kept=ffff6666-bbbb-cccc-dddd-000000000002
request gap-kept "$kept" 7100
watch_at 7105
expect_events "a keeper pass raises a request" 1 pending-prompt "$kept"
printf 'mission_control_programs: [alpha\n' >"$tracked"
mc_run mc-program.sh list
[ "$RC" -ne 0 ] || fail "the program list still reads, so the case below proves nothing"
OUT=$(cd "$repo" && mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_MC_CHECKED=alpha PLANWRIGHT_MC_PROGRAM=alpha PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
  /bin/bash "$repo_root/scripts/mc-keeper.sh" watch --now 7110 2>/dev/null)
: >"$tracked"
watch_at 7115
expect_events "and still once after a pass that could not read the program list" 1 pending-prompt "$kept"
settle gap-kept "$kept" answered 7120

# ---------------------------------------------------------------------------
# The backstop: a request still unanswered minutes later wakes mission control
# a second time, long before the operator's own overdue alarm.
# ---------------------------------------------------------------------------
slow=ffff6666-bbbb-cccc-dddd-000000000003
request gap-slow "$slow" 8000
watch_at 8100
expect_out "a request the keeper finds is raised" "announced${tab}pending-prompt${tab}gap-slow"
expect_no_out "and is not overdue yet" "announced${tab}pending-prompt-overdue"
watch_at 8200
expect_out "unanswered past three minutes it is raised as overdue" "announced${tab}pending-prompt-overdue${tab}gap-slow"
if [ -e "$fleet/streamjson/gap-slow/alarmed-$slow" ]; then
  fail "the early overdue event pushed the operator's alarm"
else
  ok "without the operator's alarm"
fi
watch_at 8300
expect_no_out "once" "announced${tab}pending-prompt-overdue"
watch_at 8950
expect_no_out "and not again when the operator's alarm is due" "announced${tab}pending-prompt-overdue"
if [ -e "$fleet/streamjson/gap-slow/alarmed-$slow" ]; then
  ok "which still fires at its own age"
else
  fail "the operator's alarm did not fire at the pending age"
fi
settle gap-slow "$slow" answered 8960

# A pass that cannot read the program list, or a journal, does not have the
# overdue event raised twice either.
held=ffff6666-bbbb-cccc-dddd-000000000005
request gap-held "$held" 9200
watch_at 9210
watch_at 9400
expect_out "a waiting request is raised as overdue" "announced${tab}pending-prompt-overdue${tab}gap-held"
printf 'mission_control_programs: [alpha\n' >"$tracked"
OUT=$(cd "$repo" && mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_MC_CHECKED=alpha PLANWRIGHT_MC_PROGRAM=alpha PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
  /bin/bash "$repo_root/scripts/mc-keeper.sh" watch --now 9410 2>/dev/null)
: >"$tracked"
watch_at 9420
expect_no_out "and not again after a pass that could not read the program list" "announced${tab}pending-prompt-overdue"
chmod 000 "$fleet/streamjson/gap-held"
if hermetic_access_denied r "$fleet/streamjson/gap-held"; then
  watch_at 9430
  chmod 755 "$fleet/streamjson/gap-held"
  watch_at 9440
  expect_no_out "nor after one that could not read the worker's journal" "announced"
  chmod 000 "$fleet/streamjson"
  hermetic_access_denied r "$fleet/streamjson" || fail "the worker directories still read, so the case below proves nothing"
  watch_at 9442
  chmod 755 "$fleet/streamjson"
  watch_at 9444
  expect_no_out "nor after one that could not read any" "announced"
  # A journal that stays unreadable keeps no other worker's settled request
  # remembered: one nothing owns, asked again, is raised again.
  request gap-nobody ffff6666-bbbb-cccc-dddd-000000000007 9440
  rm -f "$fleet/dispatch-markers/gap-nobody"
  chmod 000 "$fleet/streamjson/gap-held"
  hermetic_access_denied r "$fleet/streamjson/gap-held" || fail "the worker directory still reads, so the case below proves nothing"
  watch_at 9445
  expect_out "a request nothing owns is raised beside an unreadable journal" "announced${tab}stream-json-worker-unowned${tab}gap-nobody"
  settle gap-nobody ffff6666-bbbb-cccc-dddd-000000000007 answered 9446
  watch_at 9447
  settle gap-nobody ffff6666-bbbb-cccc-dddd-000000000007 pending 9448
  watch_at 9449
  expect_out "and raised again when it is asked again" "announced${tab}stream-json-worker-unowned${tab}gap-nobody"
  settle gap-nobody ffff6666-bbbb-cccc-dddd-000000000007 answered 9450
  # One that opens during a pass, right after either sweep's bulk read missed
  # it, is forgotten by neither.
  for nth in 1 2; do
    chmod 000 "$fleet/streamjson/gap-held"
    : >"$tmp/bulk"
    cat >"$tmp/bin/xargs" <<EOF
#!/bin/sh
"$(command -v xargs)" "\$@"
rc=\$?
case "\$*" in
  *'split(FILENAME'*)
    echo x >>"$tmp/bulk"
    [ "\$(grep -c x "$tmp/bulk")" -ne $nth ] || chmod 755 "$fleet/streamjson/gap-held"
    ;;
esac
exit \$rc
EOF
    chmod +x "$tmp/bin/xargs"
    watch_at "945$nth"
    rm -f "$tmp/bin/xargs"
    [ -r "$fleet/streamjson/gap-held" ] || fail "the directory never opened, so the case below proves nothing"
    chmod 755 "$fleet/streamjson/gap-held"
    watch_at "945$((nth + 2))"
    expect_no_out "nor after a pass whose bulk read $nth just missed the journal" "announced"
  done
  # Nor is anything forgotten when what is unreadable cannot be worked out.
  chmod 000 "$fleet/streamjson/gap-held"
  hermetic_access_denied r "$fleet/streamjson/gap-held" || fail "the worker directory still reads, so the case below proves nothing"
  # shellcheck disable=SC2016 # the shim's own expansion
  printf '#!/bin/sh\n[ -z "${U:-}" ] || exit 1\nexec "%s" "$@"\n' "$real_awk" >"$tmp/bin/awk"
  chmod +x "$tmp/bin/awk"
  watch_at 9455
  rm -f "$tmp/bin/awk"
  chmod 755 "$fleet/streamjson/gap-held"
  watch_at 9456
  expect_no_out "nor after one that could not tell whose requests to keep" "announced"
else
  chmod 755 "$fleet/streamjson/gap-held"
  echo "skip: the unreadable worker directory case (the mode does not deny reading here)"
fi

# Asked again under its own id, it is a new request to the backstop as well:
# aged from the second ask, and raised as overdue once more.
settle gap-held "$held" answered 9450
settle gap-held "$held" pending 9460
watch_at 9465
expect_out "asked again it is raised again" "announced${tab}pending-prompt${tab}gap-held"
expect_no_out "and is not overdue from its first ask" "announced${tab}pending-prompt-overdue"
watch_at 9700
expect_out "but is once the second ask has waited" "announced${tab}pending-prompt-overdue${tab}gap-held"
settle gap-held "$held" answered 9710
# So is one whose first ask is already past the operator's own age.
settle gap-held "$held" pending 10300
watch_at 10305
expect_out "asked again long after its first ask it is raised" "announced${tab}pending-prompt${tab}gap-held"
expect_no_out "and is not overdue either" "announced${tab}pending-prompt-overdue"
watch_at 10520
expect_out "until the second ask has waited" "announced${tab}pending-prompt-overdue${tab}gap-held"
settle gap-held "$held" answered 10530

# A request whose arrival was lost, first seen by a pass minutes later, is
# raised once by that pass and is overdue only for the next.
late=ffff6666-bbbb-cccc-dddd-000000000006
request gap-late "$late" 9800
watch_at 10000
expect_out "a request first seen minutes late is raised" "announced${tab}pending-prompt${tab}gap-late"
expect_no_out "as one event, not two" "announced${tab}pending-prompt-overdue"
watch_at 10010
expect_out "and as overdue at the next pass" "announced${tab}pending-prompt-overdue${tab}gap-late"
settle gap-late "$late" answered 10020

# ---------------------------------------------------------------------------
# A wake target that joins a program with a long history: what is waiting now
# leads its first wake, prompts long settled are never sent to it, and the
# work does not grow with the history.
# ---------------------------------------------------------------------------
backlog() { # backlog <from> <to>: prompt events, each naming one request of a finished worker
  bl_i=$1
  while [ "$bl_i" -le "$2" ]; do
    printf '%s\tpending-prompt\told-%s\t1 request waiting on a decision: old-%s cccc3333-bbbb-cccc-dddd-%012d; fleet-streamjson.sh answer <worker> <id> --allow or --deny settles one\n' \
      "$((1000 + bl_i))" "$bl_i" "$bl_i" "$bl_i" >"$fleet/attention/mission-control/alpha/events/e$((1000 + bl_i)).0000aa"
    bl_i=$((bl_i + 1))
  done
}
compose() { # compose <target>: the wake it would get
  OUT=$(MC_ENV_CWD=$repo mc_env env PATH="$tmp/bin:$PATH" /bin/bash "$repo_root/scripts/mc-wake.sh" compose --program alpha "$1" 2>"$tmp/compose.err")
  RC=$?
}
rm -rf "$fleet/attention/mission-control/alpha/events" "$fleet/attention/mission-control/alpha/marks"
mkdir -p "$fleet/attention/mission-control/alpha/events"
backlog 1 40
i=1
while [ "$i" -le 25 ]; do
  mc_run mc-event.sh emit --program alpha --now "$((2000 + i))" -- pr-ready "pr-$i" "ready"
  i=$((i + 1))
done
live=ffff6666-bbbb-cccc-dddd-000000000004
request gap-live "$live" 9000
arrival gap-live 9005
compose fresh-one
expect_rc "a new target's first wake" 0
expect_out "names the prompt waiting now, behind more events than one wake carries" "- pending-prompt gap-live"
expect_no_out "and no prompt already settled" "- pending-prompt old-"
expect_out "and still counts every other event" "26 event(s) pending, 20 of them here"
mc_run mc-event.sh list --program alpha --target fresh-one --pending
case $OUT in
  *"${tab}old-"*) fail "settled prompts stay pending for the new target" ;;
  *) ok "the settled ones are marked for it, so no later wake reads them again" ;;
esac

# An event naming a request that waits again is kept, and so is one whose text
# cannot be read as naming its requests.
settle old-1 cccc3333-bbbb-cccc-dddd-000000000001 pending 9100
mc_run mc-event.sh emit --program alpha --now 2100 -- pending-prompt somebody "something waits"
compose fresh-two
expect_out "a prompt waiting again still wakes" "- pending-prompt old-1"
expect_no_out "its settled neighbour does not" "- pending-prompt old-2"
expect_out "and one that names no request is kept" "- pending-prompt somebody"
settle old-1 cccc3333-bbbb-cccc-dddd-000000000001 answered 9110

# The overdue event of a prompt is judged by its request too.
mc_run fleet-state.sh register old-3 mission-control:alpha --backend stream-json
overdue_text() { printf 'stream-json worker %s has waited 200s on request x; fleet-streamjson.sh pending %s shows it, fleet-streamjson.sh answer %s %s --allow or --deny settles it' "$1" "$1" "$1" "$2"; }
mc_run mc-event.sh emit --program alpha --now 2200 -- pending-prompt-overdue old-3 "$(overdue_text old-3 cccc3333-bbbb-cccc-dddd-000000000003)"
mc_run mc-event.sh emit --program alpha --now 2201 -- pending-prompt-overdue gap-live "$(overdue_text gap-live "$live")"
compose fresh-overdue
expect_out "an overdue prompt still waiting wakes" "- pending-prompt-overdue gap-live"
expect_no_out "and one answered since does not" "- pending-prompt-overdue old-3"

# A worker directory that cannot be searched hides its journal, which is not
# the same as nothing waiting there.
chmod 000 "$fleet/streamjson/gap-live"
if hermetic_access_denied r "$fleet/streamjson/gap-live"; then
  compose fresh-hidden
  chmod 755 "$fleet/streamjson/gap-live"
  expect_out "a prompt of a worker whose directory cannot be read still wakes" "- pending-prompt gap-live"
  expect_no_out "ahead of others' settled ones, which are dropped all the same" "- pending-prompt old-"
else
  chmod 755 "$fleet/streamjson/gap-live"
  echo "skip: the unsearchable worker directory case (the mode does not deny reading here)"
fi

count_tools "$tmp/count.a"
compose fresh-three
uncount_tools
backlog 41 240
count_tools "$tmp/count.b"
compose fresh-four
uncount_tools
grew=$(($(lines "$tmp/count.b") - $(lines "$tmp/count.a")))
if [ "$grew" -lt 50 ]; then
  ok "200 more events in the history add no work to a new target's wake ($grew more tool runs)"
else
  fail "200 more events in the history cost a new target's wake $grew more tool runs"
fi

if [ "$failures" -ne 0 ]; then
  echo "test-mc-prompt-wake-gap: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-prompt-wake-gap: all passed"
