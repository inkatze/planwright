#!/bin/bash
# Tests for prompt arrivals held up by the arrivals lock (scripts/mc-keeper.sh
# arrival): one arrival waits per worker whatever the number of its prompts,
# every request is announced once all the same, a killed waiter's place is
# taken over, and the wait itself starts few processes.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-arrival-queue.sh
set -u
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
# shellcheck source=tests/lib/mc-keeper-fixture.sh
. "$here/lib/mc-keeper-fixture.sh" || exit 1
# shellcheck source=tests/lib/poll-until.sh
. "$here/lib/poll-until.sh"

# An arrival reads its programs from the adopter overlay alone.
mv "$tracked" "$adopter/planwright.yml" && : >"$tracked" || exit 1

started=""
cleanup() {
  # shellcheck disable=SC2086 # one pid per word
  [ -z "$started" ] || kill $started 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

lock="$fleet/mission-control/alpha/keeper-arrivals.lock"
announced="$fleet/mission-control/alpha/keeper-arrivals"
mkdir -p "$fleet/mission-control/alpha"

# Every sleep an arrival starts is counted.
real_sleep=$(type -P sleep)
cat >"$tmp/bin/sleep" <<EOF
#!/bin/sh
echo started >>"$tmp/sleeps"
exec "$real_sleep" "\$@"
EOF
chmod +x "$tmp/bin/sleep"

hold() { ln -s "$$-$(date +%s)-1" "$lock"; } # this shell holds the arrivals lock
free() { rm -f "$lock"; }
ask() { # ask <worker> <request-suffix>: one more request of the worker's
  printf 'bbbb2222-bbbb-cccc-dddd-eeee0000000%s\tpermission\t7000\tpending\n' "$2" >>"$fleet/streamjson/$1/journal"
}
arrive() { # arrive <worker> <out>: an arrival in the background, its pid in ARRIVED
  (mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
    /bin/bash "$repo_root/scripts/mc-keeper.sh" arrival --worker "$1" --now 7005 >"$tmp/$2" 2>&1) &
  ARRIVED=$!
  started="$started $ARRIVED"
}
finish() { # finish <pid>: wait for an arrival, whose number may be another process's from then on
  wait "$1"
  fn_rc=$?
  fn_left=""
  for fn_p in $started; do [ "$fn_p" = "$1" ] || fn_left="$fn_left $fn_p"; done
  started=$fn_left
  return "$fn_rc"
}
queued() { [ -L "$fleet/streamjson/$1/arrival.lock" ]; }
running() { # running <pid>...: how many of them still run
  rn=0
  for rn_p in "$@"; do ! kill -0 "$rn_p" 2>/dev/null || rn=$((rn + 1)); done
  printf '%s\n' "$rn"
}
one_left() { [ "$(running "$@")" -eq 1 ]; }
# raised_once <label> <worker> <suffix>...: each request is recorded announced
# once and named by one of the worker's events.
raised_once() {
  ro_label=$1
  ro_w=$2
  shift 2
  mc_run mc-event.sh list --program alpha
  ro_bad=""
  for ro_s in "$@"; do
    ro_id=bbbb2222-bbbb-cccc-dddd-eeee0000000$ro_s
    ro_keys=$(grep -Fxc -- "$ro_w$tab$ro_id" "$announced")
    ro_named=$(printf '%s\n' "$OUT" | grep -c -- "$ro_w $ro_id")
    [ "$ro_keys" -eq 1 ] && [ "$ro_named" -eq 1 ] || ro_bad="$ro_bad $ro_s (recorded $ro_keys times, in $ro_named events)"
  done
  if [ -z "$ro_bad" ]; then ok "$ro_label"; else fail "$ro_label:$ro_bad"; fi
}

# ---------------------------------------------------------------------------
# Several prompts of one worker while the lock is held: one waiter, and every
# request announced once.
# ---------------------------------------------------------------------------
pp_fresh cp-q-a 1 7000
hold
arrive cp-q-a first.out
first=$ARRIVED
if poll_until --what "the first arrival's place in the queue" -- queued cp-q-a; then
  ok "an arrival held up by the lock takes its worker's place"
else
  fail "the first arrival never queued: $(cat "$tmp/first.out")"
fi
later=""
for s in 2 3 4 5; do
  ask cp-q-a "$s"
  arrive cp-q-a "later.$s"
  later="$later $ARRIVED"
done
# shellcheck disable=SC2086 # one pid per word
if poll_until --what "the later arrivals' exit" -- one_left $first $later && kill -0 "$first" 2>/dev/null; then
  ok "one arrival is left waiting for five prompts"
else
  # shellcheck disable=SC2086
  fail "$(running $first $later) arrivals wait for one worker"
fi
later_failed=""
for p in $later; do finish "$p" || later_failed=1; done
if [ -z "$later_failed" ] && ! grep -q . "$tmp"/later.*; then
  ok "the others exit 0 and say nothing"
else
  fail "a later arrival failed or spoke: $(cat "$tmp"/later.*)"
fi
free
finish "$first"
raised_once "the waiter announces every request, each once" cp-q-a 1 2 3 4 5
if queued cp-q-a || [ -L "$lock" ]; then
  fail "the waiter left a lock behind"
else
  ok "and leaves neither lock behind"
fi

# ---------------------------------------------------------------------------
# The waiter reads the journal again under the lock: with the request it
# started for announced meanwhile, one that arrived since is still raised.
# ---------------------------------------------------------------------------
pp_fresh cp-q-b 1 7000
hold
arrive cp-q-b first.out
first=$ARRIVED
poll_until --what "the waiter's place" -- queued cp-q-b || fail "the waiter never queued"
printf 'cp-q-b\tbbbb2222-bbbb-cccc-dddd-eeee00000001\n' >>"$announced"
ask cp-q-b 2
arrive cp-q-b later.out
later=$ARRIVED
finish "$later"
free
finish "$first"
mc_run mc-event.sh list --program alpha
case $OUT in
  *"cp-q-b bbbb2222-bbbb-cccc-dddd-eeee00000002"*) ok "a request left to a waiter whose own was announced meanwhile is raised" ;;
  *) fail "the request left to the waiter was lost: $(cat "$tmp/first.out")" ;;
esac

# ---------------------------------------------------------------------------
# The waiter gives up its place before it reads the journal: in the other
# order, a request recorded between the two would find the place taken and be
# read by nobody but the watch.
# ---------------------------------------------------------------------------
real_awk=$(type -P awk)
mkdir "$tmp/orderbin"
cat >"$tmp/orderbin/awk" <<EOF
#!/bin/sh
for a in "\$@"; do
  [ "\$a" = "$fleet/streamjson/cp-q-h/journal" ] || continue
  if [ -L "$fleet/streamjson/cp-q-h/arrival.lock" ]; then echo taken; else echo free; fi >>"$tmp/reads"
done
exec "$real_awk" "\$@"
EOF
chmod +x "$tmp/orderbin/awk"
pp_fresh cp-q-h 1 7000
hold
PATH="$tmp/orderbin:$PATH" arrive cp-q-h first.out
first=$ARRIVED
poll_until --what "the waiter's place" -- queued cp-q-h || fail "the waiter never queued"
: >"$tmp/reads"
free
finish "$first"
if grep -q free "$tmp/reads" && ! grep -q taken "$tmp/reads"; then
  ok "the waiter reads the journal only once its place is given up"
else
  fail "the waiter's journal reads found its place: $(tr '\n' ' ' <"$tmp/reads")"
fi

# ---------------------------------------------------------------------------
# A waiter killed outright leaves its place behind; the next arrival takes it
# over and raises both requests.
# ---------------------------------------------------------------------------
pp_fresh cp-q-c 1 7000
hold
arrive cp-q-c first.out
first=$ARRIVED
poll_until --what "the waiter's place" -- queued cp-q-c || fail "the waiter never queued"
kill -KILL "$first"
finish "$first" 2>/dev/null
if queued cp-q-c; then ok "a killed waiter leaves its place behind"; else fail "the place went with its killed waiter"; fi
ask cp-q-c 2
arrive cp-q-c second.out
second=$ARRIVED
taken_over() {
  to_owner=$(readlink "$fleet/streamjson/cp-q-c/arrival.lock") && [ "${to_owner%%-*}" = "$second" ]
}
if poll_until --what "the next arrival's place" -- taken_over; then
  ok "the next arrival takes it over and waits"
else
  fail "the next arrival did not queue: $(cat "$tmp/second.out")"
fi
free
finish "$second"
raised_once "and raises both requests, each once" cp-q-c 1 2

# ---------------------------------------------------------------------------
# A waiter that gives up fails, and the watch's next pass raises its request
# and the ones left to it. The scripts are a copy whose wait is two seconds.
# ---------------------------------------------------------------------------
# shellcheck source=tests/lib/core-shims.sh
. "$here/lib/core-shims.sh"
mkdir "$tmp/hasty"
cp -R "$repo_root/scripts" "$repo_root/config" "$tmp/hasty/"
stage_shell_bodies "$tmp/hasty"
sed 's/^ARRIVALS_WAIT_SECONDS=.*/ARRIVALS_WAIT_SECONDS=2/' "$repo_root/scripts/mc-keeper.sh" >"$tmp/hasty/scripts/mc-keeper.sh"
if ! grep -q '^ARRIVALS_WAIT_SECONDS=2$' "$tmp/hasty/scripts/mc-keeper.sh"; then
  fail "the copy's wait was not shortened"
fi
pp_fresh cp-q-g 1 7000
hold
(mc_env env PATH="$tmp/bin:$PATH" PLANWRIGHT_STREAMJSON_PENDING_AGE=900 \
  /bin/bash "$tmp/hasty/scripts/mc-keeper.sh" arrival --worker cp-q-g --now 7005 >"$tmp/hasty.out" 2>&1) &
hasty=$!
started="$started $hasty"
poll_until --what "the waiter's place" -- queued cp-q-g || fail "the waiter never queued: $(cat "$tmp/hasty.out")"
# Asked while the place is taken: its arrival would only end, so none is run.
ask cp-q-g 2
finish "$hasty"
hasty_rc=$?
if [ "$hasty_rc" -eq 1 ] && grep -q "cannot take the arrivals lock" "$tmp/hasty.out"; then
  ok "a waiter that never gets the lock says so and fails"
else
  fail "the waiter that gave up exited $hasty_rc: $(cat "$tmp/hasty.out")"
fi
if queued cp-q-g || grep -q '^cp-q-g' "$announced"; then
  fail "it left its place, or a request recorded as announced"
else
  ok "it leaves no place behind and records nothing as announced"
fi
free
keeper_as alpha 7010
raised_once "the watch's next pass raises its request and the one left to it" cp-q-g 1 2

# ---------------------------------------------------------------------------
# One worker's waiter holds up no other worker's arrival.
# ---------------------------------------------------------------------------
pp_fresh cp-q-d 1 7000
pp_fresh cp-q-e 1 7000
hold
arrive cp-q-d d.out
d=$ARRIVED
arrive cp-q-e e.out
e=$ARRIVED
both() { queued cp-q-d && queued cp-q-e; }
if poll_until --what "both workers' places" -- both; then ok "two workers' arrivals queue side by side"; else fail "one worker's arrival did not queue"; fi
free
finish "$d"
finish "$e"
raised_once "one worker's request is raised" cp-q-d 1
raised_once "and the other's" cp-q-e 1

# ---------------------------------------------------------------------------
# The wait: a few processes, not fifty a second.
# ---------------------------------------------------------------------------
pp_fresh cp-q-f 1 7000
hold
arrive cp-q-f f.out
f=$ARRIVED
poll_until --what "the waiter's place" -- queued cp-q-f || fail "the waiter never queued"
: >"$tmp/sleeps"
"$real_sleep" 4
naps=$(grep -c . "$tmp/sleeps")
free
finish "$f"
if [ "$naps" -ge 1 ] && [ "$naps" -le 10 ]; then
  ok "four seconds of waiting start no more than ten sleeps"
else
  fail "four seconds of waiting started $naps sleeps"
fi
raised_once "and the request is raised once the lock is free" cp-q-f 1

if [ "$failures" -ne 0 ]; then
  echo "test-mc-arrival-queue: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-arrival-queue: all passed"
