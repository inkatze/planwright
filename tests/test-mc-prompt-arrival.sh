#!/bin/bash
# Tests for the prompt arrival path: a stream-json worker's supervisor
# (scripts/fleet-streamjson.sh) tells the worker's mission-control program of a
# request the moment it records one (scripts/mc-keeper.sh arrival), which
# raises the pending-prompt event and relays the wake, with the keeper's sweep
# as the backstop and no second event for a request already announced.
#
# The end-to-end case runs two real supervised sessions over shim CLIs (a
# worker asking for a permission, a mission control recording its stdin) with
# no keeper pass and no runner, and prints the prompt-to-event time.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-prompt-arrival.sh
set -u
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
# shellcheck source=tests/lib/mc-keeper-fixture.sh
. "$here/lib/mc-keeper-fixture.sh" || exit 1
# shellcheck source=tests/lib/poll-until.sh
. "$here/lib/poll-until.sh"

# The programs live in the adopter overlay, the layer every checkout shares
# and the one an arrival reads. A worker's checkout is seldom its program's:
# $other configures a different program list in its own layer, and $otherp
# pauses the gate in its own.
shared="$adopter/planwright.yml"
mv "$tracked" "$shared" && : >"$tracked" || exit 1
other="$tmp/other"
otherp="$tmp/other-paused"
for oc_d in "$other" "$otherp"; do
  mkdir -p "$oc_d/.claude"
  git -C "$oc_d" init -q || exit 1
done
printf 'mission_control_programs: [gamma]\n' >"$other/.claude/planwright.yml"
printf 'fleet_daemon_pause: true\n' >"$otherp/.claude/planwright.yml"

sj() { # the supervisor's verbs against the fixture; SJ_REPO runs them in another checkout
  (MC_ENV_CWD=${SJ_REPO:-$repo} mc_env env PLANWRIGHT_REPO_ROOT="${SJ_REPO:-$repo}" \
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
  # A run stopped inside the unreadable launcher list case leaves a mode-000
  # directory rm cannot empty.
  chmod -R u+rwx "$tmp" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

mc_name=mc-alpha-mission-control-00000000aa
w_name=mc-alpha-worker-00000000bb
req=aaaa1111-bbbb-cccc-dddd-eeee00000001

# row <name> <program> <kind>: the launcher's registry row for a session.
row() {
  mkdir -p "$fleet/mission-control/sessions"
  printf 'format\t1\nname\t%s\nstate\tlaunched\nprogram\t%s\nkind\t%s\nscope\tx\nbackend\tstream-json\nhandle\t%s\nlaunched\t1\n' \
    "$1" "$2" "$3" "$1" >"$fleet/mission-control/sessions/$1"
}
# prompt_events <program> <worker>: that program's pending-prompt events whose
# subject is the worker, one `mc-event.sh list` line each.
prompt_events() {
  mc_run mc-event.sh list --program "$1"
  printf '%s\n' "$OUT" | awk -F '\t' -v w="$2" '$3 == "pending-prompt" && $4 == w'
}
prompt_count() { prompt_events "$1" "$2" | awk 'NF { n++ } END { print n + 0 }'; }
expect_prompts() { # expect_prompts <label> <want> <program> <worker>
  ep_n=$(prompt_count "$3" "$4")
  if [ "$ep_n" -eq "$2" ]; then
    ok "$1"
  else
    fail "$1: $4 has $ep_n pending-prompt event(s) under $3, expected $2"
  fi
}
has_prompt_event() { [ "$(prompt_count "$1" "$2")" -ge 1 ]; }
arrival() { # arrival <worker> [<now>]: the verb, as a supervisor runs it
  arrival_in "$repo" "$@"
}
arrival_in() { # arrival_in <checkout> <worker> [<now>]: the verb, run in that checkout as its own
  OUT=$(MC_ENV_CWD=$1 mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_REPO_ROOT="$1" PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
    /bin/bash "$repo_root/scripts/mc-keeper.sh" arrival --worker "$2" ${3:+--now "$3"} 2>"$tmp/arrival.err")
  RC=$?
  ERR=$(cat "$tmp/arrival.err")
}
watch_as() { # watch_as <program> <now>: one keeper pass, the backstop
  OUT=$(cd "$repo" && mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_MC_PROGRAM="$1" PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
    /bin/bash "$repo_root/scripts/mc-keeper.sh" watch --now "$2" 2>/dev/null)
}

# ---------------------------------------------------------------------------
# End to end: a real worker's permission prompt reaches its program's event
# store, and its mission control as a turn, with no keeper pass and no runner.
# ---------------------------------------------------------------------------
mkdir -p "$tmp/rec-mc" "$tmp/rec-worker"
# A launch reads its settings profile from the root the programs resolve under.
cp "$repo_root"/config/*-settings.json "$core/config/"
cat >"$tmp/bin/claude-mc" <<'SHIM'
#!/bin/sh
while IFS= read -r line; do
  printf '%s\n' "$line" >>"$SHIM_RECORD_DIR/stdin"
done
SHIM
cat >"$tmp/bin/claude-worker" <<'SHIM'
#!/bin/sh
IFS= read -r line
[ -z "${PLANWRIGHT_HOOK_HEARTBEAT:-}" ] || : >"$PLANWRIGHT_HOOK_HEARTBEAT"
cat "$SHIM_EVENTS"
exec cat >"$SHIM_RECORD_DIR/hold.out"
SHIM
chmod +x "$tmp/bin/claude-mc" "$tmp/bin/claude-worker"
printf '%s\n%s\n' \
  '{"type":"system","subtype":"init","cwd":"/x","session_id":"11111111-2222-3333-4444-555555555555","tools":[]}' \
  '{"type":"control_request","request_id":"'"$req"'","request":{"subtype":"can_use_tool","tool_name":"Write","input":{"file_path":"/x/y.txt","content":"hello"},"tool_use_id":"t1"}}' \
  >"$tmp/worker-events"
printf 'begin\n' >"$tmp/prompt"

row "$mc_name" alpha mission-control
row "$w_name" alpha worker
(SJ_SHIM=mc sj launch "$mc_name" mission-control:alpha --prompt-file "$tmp/prompt" --foreground >"$tmp/mc.out" 2>&1) &
sj_pids="$sj_pids $!"
if poll_until --what "mission control's first turn" -- grep -q '"type":"user"' "$tmp/rec-mc/stdin"; then
  ok "a fixture mission-control session is live"
else
  fail "the fixture mission-control session never started: $(cat "$tmp/mc.out")"
fi
mc_run mc-wake.sh target add --program alpha "$mc_name"
expect_rc "it is the program's wake target" 0

# The worker runs in another checkout, whose own layer names another program
# list: its supervisor's arrival still finds the worker's program.
(SJ_SHIM=worker SJ_REPO="$other" SHIM_EVENTS="$tmp/worker-events" sj launch "$w_name" demo:task-9 --prompt-file "$tmp/prompt" --foreground >"$tmp/w.out" 2>&1) &
sj_pids="$sj_pids $!"
w_dir="$fleet/streamjson/$w_name"
if poll_until --what "the worker's request on record" -- test -f "$w_dir/req-$req.json"; then
  ok "the supervisor records the worker's permission request"
else
  fail "the worker's request was never recorded: $(cat "$tmp/w.out")"
fi
# Nothing here runs a keeper pass or a runner: only the supervisor can have
# raised the event.
if poll_until --what "the pending-prompt event" -- has_prompt_event alpha "$w_name"; then
  ok "the request is raised as a pending-prompt event with no keeper pass"
  received=$(awk -F '\t' -v id="$req" '$1 == id { print $3; exit }' "$w_dir/journal")
  raised=$(prompt_events alpha "$w_name" | awk -F '\t' 'NR == 1 { print $2 }')
  took=$((raised - received))
  printf 'measured: prompt-to-event %ss (the keeper sweep alone: up to its 2m cadence)\n' "$took"
  # Far inside the sweep's cadence, on a loaded host too.
  if [ "$took" -ge 0 ] && [ "$took" -lt 60 ]; then
    ok "the event follows the request by well under the sweep's cadence"
  else
    fail "the event was raised ${took}s after the request"
  fi
  case $(prompt_events alpha "$w_name") in
    *"$w_name $req"*) ok "the event names the worker and the request" ;;
    *) fail "the event does not name the request: $(prompt_events alpha "$w_name")" ;;
  esac
else
  fail "no pending-prompt event without a keeper pass: the request waits for the next sweep"
fi
if poll_until --what "the wake turn" -- grep -q "pending-prompt $w_name" "$tmp/rec-mc/stdin"; then
  ok "the wake reaches mission control as a turn with no runner pass"
else
  fail "the wake never reached mission control"
fi
watch_as alpha "$(date +%s)"
expect_no_out "the keeper's sweep does not raise the request again" "announced${tab}pending-prompt${tab}"
expect_prompts "one event for the request, the sweep's pass included" 1 alpha "$w_name"
for st_w in "$w_name" "$mc_name"; do
  SJ_SHIM=worker sj stop "$st_w" --grace 2 >/dev/null 2>&1
done
# shellcheck disable=SC2086 # one pid per word
poll_until --what "the supervisors' exit" -- pid_gone $sj_pids || fail "a fixture supervisor outlived its stop"
rm -rf "$fleet/streamjson/$w_name" "$fleet/mission-control/sessions/$w_name"
mc_row alpha live
mc_row beta live

# ---------------------------------------------------------------------------
# The verb: one event per request whoever raises it first, the owner's
# program only, and nothing for a worker no program owns.
# ---------------------------------------------------------------------------
pp_fresh cp-arr-a 1 7000
arrival cp-arr-a 7005
expect_rc "an owned worker's arrival" 0
expect_out "is announced at once" "announced${tab}pending-prompt${tab}cp-arr-a"
expect_out "and the program's wake is relayed" "wake${tab}"
arrival cp-arr-a 7006
expect_no_out "a second arrival of the same request raises nothing" "announced"
watch_as alpha 7010
expect_no_out "nor does the sweep after it" "announced${tab}pending-prompt${tab}"
expect_prompts "the request has one event" 1 alpha cp-arr-a

pp_fresh cp-arr-b 2 7100
watch_as alpha 7105
expect_out "a request the sweep sees first is the sweep's to raise" "announced${tab}pending-prompt${tab}cp-arr-b"
arrival cp-arr-b 7106
expect_no_out "and its arrival raises nothing more" "announced"
expect_prompts "that request has one event too" 1 alpha cp-arr-b

# Arrivals that race for one request raise it once.
pp_fresh cp-arr-c 3 7200
race_pids=""
for race_n in 1 2 3 4 5 6; do
  (cd "$repo" && mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
    /bin/bash "$repo_root/scripts/mc-keeper.sh" arrival --worker cp-arr-c --now 7205 >"$tmp/race.$race_n" 2>&1) &
  race_pids="$race_pids $!"
done
race_failed=""
for race_pid in $race_pids; do
  wait "$race_pid" || race_failed=1
done
expect_prompts "racing arrivals raise one event" 1 alpha cp-arr-c
if [ -z "$race_failed" ]; then
  ok "and every racing arrival exits 0"
else
  fail "a racing arrival failed: $(cat "$tmp"/race.*)"
fi

# The sweep waits for an arrival in flight, by the program's arrivals lock,
# so the two never both find one request unannounced. The lock here is a link
# naming this shell's pid: shorter than a token scripts/lock-lib.sh mints, and
# read as held while that pid lives.
pp_fresh cp-arr-d 6 7250
ln -s "$$-$(date +%s)-1" "$fleet/mission-control/alpha/keeper-arrivals.lock"
(cd "$repo" && mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_MC_PROGRAM=alpha PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
  /bin/bash "$repo_root/scripts/mc-keeper.sh" watch --now 7255 >"$tmp/held.out" 2>&1) &
held_pid=$!
# Not a wait for an event: the window a sweep that ignored the lock raises in.
sleep 3
expect_prompts "the sweep raises nothing while an arrival holds the lock" 0 alpha cp-arr-d
if kill -0 "$held_pid" 2>/dev/null; then
  ok "and is still waiting for it"
else
  fail "the sweep ended while the arrivals lock was held: $(cat "$tmp/held.out")"
fi
rm -f "$fleet/mission-control/alpha/keeper-arrivals.lock"
wait "$held_pid"
expect_prompts "and raises it once the lock is free" 1 alpha cp-arr-d

# An arrival queued behind a pass that announced its request stops once the
# lock is free, raising nothing and running no pass of its own.
pp_fresh cp-arr-e 7 7260
ln -s "$$-$(date +%s)-1" "$fleet/mission-control/alpha/keeper-arrivals.lock"
(cd "$repo" && mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
  /bin/bash "$repo_root/scripts/mc-keeper.sh" arrival --worker cp-arr-e --now 7265 >"$tmp/queued.out" 2>&1) &
queued_pid=$!
sleep 1
awk -F '\t' '$4 == "pending" { print "cp-arr-e\t" $1 }' "$fleet/streamjson/cp-arr-e/journal" \
  >>"$fleet/mission-control/alpha/keeper-arrivals"
rm -f "$fleet/mission-control/alpha/keeper-arrivals.lock"
wait "$queued_pid"
queued_rc=$?
if [ "$queued_rc" -eq 0 ] && ! grep -q announced "$tmp/queued.out"; then
  ok "a queued arrival whose request was announced meanwhile raises nothing"
else
  fail "the queued arrival (exit $queued_rc) raised: $(cat "$tmp/queued.out")"
fi
expect_prompts "and stores no event" 0 alpha cp-arr-e
if [ -e "$fleet/mission-control/alpha/keeper-arrivals.lock" ]; then
  fail "the queued arrival left the arrivals lock behind"
else
  ok "and leaves the lock free"
fi

# A pending age the supervisor's environment carries but cannot be read
# still lets the arrival raise the request, on the shipped default.
pp_fresh cp-arr-f 8 7270
OUT=$(cd "$repo" && mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_STREAMJSON_PENDING_AGE=15m \
  /bin/bash "$repo_root/scripts/mc-keeper.sh" arrival --worker cp-arr-f --now 7275 2>/dev/null)
expect_out "an unreadable pending age falls back to the default" "announced${tab}pending-prompt${tab}cp-arr-f"

# Another program's worker is raised under its own program.
mkdir -p "$fleet/streamjson/cp-arr-beta"
printf 'bbbb2222-bbbb-cccc-dddd-eeee00000004\tpermission\t7300\tpending\n' >"$fleet/streamjson/cp-arr-beta/journal"
printf '%s\n' "$$" >"$fleet/streamjson/cp-arr-beta/supervisor.pid"
printf '%s\n' "$$" >"$fleet/streamjson/cp-arr-beta/worker.pid"
printf 'demo:task-9\n' >"$fleet/streamjson/cp-arr-beta/scope"
own_worker cp-arr-beta mission-control:beta
arrival cp-arr-beta 7305
expect_out "another program's worker is announced" "announced${tab}pending-prompt${tab}cp-arr-beta"
expect_prompts "under its own program" 1 beta cp-arr-beta
expect_prompts "and not under another" 0 alpha cp-arr-beta

# A worker no program owns keeps the sweep's behaviour: nothing at arrival,
# one unowned event at the next pass.
pp_fresh cp-arr-nobody 5 7400 none
arrival cp-arr-nobody 7405
expect_rc "an unowned worker's arrival" 0
expect_no_out "raises nothing" "announced"
if [ -e "$fleet/streamjson/cp-arr-nobody/unowned-announced.bbbb2222-bbbb-cccc-dddd-eeee00000005" ]; then
  fail "the arrival took the unowned claim the sweep raises under"
else
  ok "and leaves the unowned claim to the sweep"
fi
watch_as alpha 7410
expect_out "the sweep raises it as unowned, as before" "announced${tab}stream-json-worker-unowned${tab}cp-arr-nobody"

# An arrival announces its own worker's requests and no other's: a request
# waiting on another worker, a dead one's included (only the sweep settles
# those), is neither raised nor named by it, and what an earlier arrival
# recorded as announced stays recorded.
pp_fresh cp-nb-dead 1 7600
printf '999999999\n' >"$fleet/streamjson/cp-nb-dead/supervisor.pid"
printf '999999999\n' >"$fleet/streamjson/cp-nb-dead/worker.pid"
pp_fresh cp-nb-live 2 7600
pp_fresh cp-nb-me 3 7600
arrival cp-nb-me 7605
expect_out "an arrival beside other workers' waiting requests announces its own" "announced${tab}pending-prompt${tab}cp-nb-me"
# The worker has a dispatch record and no launcher row, the shape the sweep
# raises as unregistered: that event stays the sweep's.
expect_no_out "and raises no worker event of the sweep's" "announced${tab}stream-json-worker-"
nb_event=$(prompt_events alpha cp-nb-me)
case $nb_event in
  *"${tab}1 request waiting on a decision: cp-nb-me bbbb2222-bbbb-cccc-dddd-eeee00000003; "*) ok "its event names its own request alone" ;;
  *) fail "the arrival's event does not name its own request alone: $nb_event" ;;
esac
expect_prompts "a dead worker's request is not raised by it" 0 alpha cp-nb-dead
expect_prompts "nor another live worker's" 0 alpha cp-nb-live
arrival cp-nb-live 7606
expect_out "which that worker's own arrival raises" "announced${tab}pending-prompt${tab}cp-nb-live"
watch_as alpha 7610
expect_out "the sweep settles the dead worker" "announced${tab}stream-json-worker-dead${tab}cp-nb-dead"
expect_no_out "and raises no request an arrival already raised" "announced${tab}pending-prompt${tab}"
expect_prompts "the first arrival's request keeps its one event" 1 alpha cp-nb-me
expect_prompts "and the second's" 1 alpha cp-nb-live
expect_prompts "and the dead worker's request is never announced as waiting" 0 alpha cp-nb-dead

arrival 'bad name'
expect_rc "a worker name outside the grammar is refused" 2
arrival cp-arr-gone 7500
expect_rc "a worker with no record is nothing to announce" 0
expect_no_out "and raises nothing" "announced"

# A worker whose launcher row names a program not in the program list raises
# nothing at arrival.
gamma_w=mc-gamma-worker-00000000cc
pp_fresh "$gamma_w" 4 7700 none
row "$gamma_w" gamma worker
arrival "$gamma_w" 7705
rm -f "$fleet/mission-control/sessions/$gamma_w"
expect_rc "a worker of an unlisted program" 0
expect_no_out "raises nothing at arrival" "announced"
if [ -e "$fleet/mission-control/gamma" ]; then
  fail "the arrival wrote under the unlisted program"
else
  ok "and writes nothing under that program"
fi

# A journal that is a link is not read.
pp_fresh cp-arr-link 5 7800
mv "$fleet/streamjson/cp-arr-link/journal" "$fleet/streamjson/cp-arr-link/journal.real"
ln -s journal.real "$fleet/streamjson/cp-arr-link/journal" || fail "the linked journal could not be made"
arrival cp-arr-link 7805
expect_rc "a worker whose journal is a link" 0
expect_no_out "raises nothing at arrival" "announced"
expect_prompts "and stores no event" 0 alpha cp-arr-link

# A fleet daemon gate paused in the shared layers: the arrival says so and
# raises nothing.
pp_fresh cp-arr-gate 6 7900
printf '%s\n' "fleet_daemon_pause: true" >>"$shared"
arrival cp-arr-gate 7905
expect_rc "an arrival under a paused gate" 0
expect_eq "says the gate is paused, and nothing more" "paused"
if sed -i.bak '/^fleet_daemon_pause: true$/d' "$shared"; then
  rm -f "$shared.bak"
else
  fail "the paused gate could not be restored"
fi
expect_prompts "and stores no event" 0 alpha cp-arr-gate

# An arrival reads the gate and the program list from the layers every
# checkout shares, never from the checkout it runs in: a worker in a checkout
# whose own layer names another program list, or pauses the gate, is
# announced all the same.
pp_fresh cp-arr-far 1 8100
arrival_in "$other" cp-arr-far 8105
expect_rc "an arrival run in a checkout naming another program list" 0
expect_out "finds the worker's program in the shared layers" "announced${tab}pending-prompt${tab}cp-arr-far"
expect_prompts "and stores its one event" 1 alpha cp-arr-far
pp_fresh cp-arr-farp 2 8110
arrival_in "$otherp" cp-arr-farp 8115
expect_rc "an arrival run in a checkout that pauses the gate in its own layer" 0
expect_out "is not paused by it" "announced${tab}pending-prompt${tab}cp-arr-farp"
expect_out "and relays its wake" "wake${tab}"
expect_no_out "through a relay the checkout's pause does not hold back" "wake${tab}paused"
expect_prompts "and stores its one event" 1 alpha cp-arr-farp
# The machine-local file a session's environment can name is a checkout's own
# layer too.
pp_fresh cp-arr-farl 4 8120
printf 'fleet_daemon_pause: true\n' >"$tmp/local-paused.yml"
OUT=$(mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_LOCAL_CONFIG="$tmp/local-paused.yml" PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
  /bin/bash "$repo_root/scripts/mc-keeper.sh" arrival --worker cp-arr-farl --now 8125 2>"$tmp/arrival.err")
RC=$?
ERR=$(cat "$tmp/arrival.err")
expect_rc "an arrival whose environment names a machine-local file that pauses the gate" 0
expect_out "is not paused by it either" "announced${tab}pending-prompt${tab}cp-arr-farl"
expect_out "and relays its wake" "wake${tab}"
expect_no_out "through a relay that file does not hold back" "wake${tab}paused"
expect_prompts "and stores its one event" 1 alpha cp-arr-farl

# A program configured only in a repository's own layer is not one an arrival
# finds, from that repository either: its worker's request is left to the
# sweep, which runs in the program's checkout and reads that layer.
delta_w=mc-delta-worker-00000000dd
cat >"$tracked" <<EOF
mission_control_programs: [alpha, beta, delta]
program_delta_repositories: [$repo]
program_delta_spec_root: $repo/specs
program_delta_home: $tmp/mchome-delta
program_delta_budget: {host_load: 1000000}
EOF
pp_fresh "$delta_w" 3 8200 none
row "$delta_w" delta worker
arrival "$delta_w" 8205
expect_rc "a worker of a program only its repository's layer configures" 0
expect_no_out "raises nothing at arrival" "announced"
expect_prompts "and stores no event" 0 delta "$delta_w"
watch_as delta 8210
expect_out "the sweep, reading that layer, raises it" "announced${tab}pending-prompt${tab}$delta_w"
rm -f "$fleet/mission-control/sessions/$delta_w"
# Nor does a dispatch record naming that program fall through to a parent a
# shared program owns: the request is the record's program's, not the parent's.
dpar_w=cp-arr-dpar
dpar_p=mc-alpha-worker-00000000ee
pp_fresh "$dpar_w" 5 8300 none
own_worker "$dpar_w" mission-control:delta
row "$dpar_p" alpha worker
printf '%s\n' "$dpar_p" >"$fleet/streamjson/$dpar_w/parent"
arrival "$dpar_w" 8305
expect_rc "a worker whose record names a program only its repository's layer configures" 0
expect_no_out "is not raised under its parent's program" "announced"
expect_prompts "which stores no event" 0 alpha "$dpar_w"
watch_as delta 8310
expect_out "the record's program's sweep raises it" "announced${tab}pending-prompt${tab}$dpar_w"
rm -rf "$fleet/mission-control/sessions/$dpar_p" "$fleet/streamjson/$dpar_w" "$fleet/dispatch-markers/$dpar_w" \
  "$fleet/streamjson/$delta_w"
: >"$tracked"

# A record naming a program removed everywhere stops an arrival too; the sweep
# of the program the parent gives raises the request, the arrival's setting
# never reaching it through the environment.
gone_w=cp-arr-gonep
gone_p=mc-alpha-worker-00000000ab
pp_fresh "$gone_w" 9 8400 none
own_worker "$gone_w" mission-control:zeta
row "$gone_p" alpha worker
printf '%s\n' "$gone_p" >"$fleet/streamjson/$gone_w/parent"
arrival "$gone_w" 8405
expect_rc "a worker whose record names a removed program" 0
expect_no_out "is not raised at arrival" "announced"
OUT=$(cd "$repo" && mc_env env PATH="$tmp/bin:$PATH" wp_keep_unlisted=1 PLANWRIGHT_MC_PROGRAM=alpha PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
  /bin/bash "$repo_root/scripts/mc-keeper.sh" watch --now 8410 2>/dev/null)
if grep -q "^$gone_w${tab}" "$fleet/mission-control/alpha/keeper-arrivals"; then
  ok "the parent's program's sweep raises it"
else
  fail "the parent's program's sweep did not record $gone_w as announced"
fi
rm -rf "$fleet/mission-control/sessions/$gone_p" "$fleet/streamjson/$gone_w" "$fleet/dispatch-markers/$gone_w"

# A launcher list that cannot be read raises nothing at arrival.
pp_fresh cp-arr-nolist 7 8000
chmod 000 "$fleet/mission-control/sessions"
if hermetic_access_denied r "$fleet/mission-control/sessions"; then
  arrival cp-arr-nolist 8005
  chmod 755 "$fleet/mission-control/sessions"
  expect_rc "an arrival with an unreadable launcher list" 0
  expect_eq "prints nothing, so a gate left paused cannot pass it" ""
  expect_prompts "and stores no event" 0 alpha cp-arr-nolist
else
  chmod 755 "$fleet/mission-control/sessions"
  echo "skip: the unreadable launcher list case (the mode does not deny reading here)"
fi

if [ "$failures" -ne 0 ]; then
  echo "test-mc-prompt-arrival: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-prompt-arrival: all passed"
