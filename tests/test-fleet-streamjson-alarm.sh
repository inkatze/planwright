#!/bin/bash
# Tests for scripts/fleet-streamjson.sh: the pending-age alarm (REQ-E1.1).
# Advancing past the pending threshold escalates the request without answering
# it, and a scan publishes nothing while another writer holds the journal.
#
# Companions: tests/test-fleet-streamjson.sh and
# tests/test-fleet-streamjson-answer.sh.
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/fleet-streamjson-fixture.sh
. "$here/lib/fleet-streamjson-fixture.sh" || exit 1

# ---------------------------------------------------------------------------
# c2 (REQ-E1.1): the pending-age alarm fires past the threshold (escalation
#    only), and stays quiet below it.
# ---------------------------------------------------------------------------
home="$tmp/h1"
rec="$tmp/r1"
wdir="$home/streamjson/sjw1"
run_ended_pending "$home" "$rec" sjw1 || fail "c2: foreground launch exited non-zero"
received=$(awk -F'\t' -v id="$req_perm" '$1 == id { print $3 }' "$wdir/journal")
[ -n "$received" ] || fail "c2: cannot read the received epoch"
live_pids "$wdir"
out=$(senv "$home" "$rec" -- alarm-scan --now $((received + 100)) --threshold 900) \
  || fail "c2: below-threshold alarm-scan exited non-zero"
[ -z "$out" ] || fail "c2: alarm fired below the threshold: $out"
out=$(senv "$home" "$rec" -- alarm-scan --now $((received + 1000)) --threshold 900) \
  || fail "c2: past-threshold alarm-scan exited non-zero"
printf '%s\n' "$out" | grep -q "^alarm sjw1 $req_perm " \
  || fail "c2: expected an alarm line for the pending request, got: $out"
q=$(aenv "$home" queue)
printf '%s\n' "$q" | grep -q "OVERDUE" \
  || fail "c2: the escalated queue item should be marked OVERDUE"
# Escalation never auto-answers: the row is still pending.
grep -q "^$req_perm$tab.*${tab}pending" "$wdir/journal" \
  || fail "c2: alarm escalation must not settle the request"
# An alarm scan must not publish the projection while another writer holds the
# journal. The sweep reads to find aged requests and then publishes; without
# serialising those two steps an answer landing between them is undone by the
# publish, re-posting a decision the operator just made. The race window itself
# is not stageable deterministically, but the property that closes it is: with
# the journal held by a live holder, the scan must decline to publish and leave
# the request for the next pass rather than writing a row it cannot vouch for.
cp "$wdir/journal" "$tmp/j2.orig" || fail "c2: cannot snapshot the journal"
aenv "$home" clear sjw1 >/dev/null 2>&1 || :
plant_lock "$wdir/journal.lock" $$
out=$(senv "$home" "$rec" -- alarm-scan --now $((received + 1000)) --threshold 900) \
  || fail "c2: alarm-scan over a held journal exited non-zero"
[ -z "$out" ] || fail "c2: a held journal must yield no alarm line, got: $out"
[ "$(aenv "$home" queue --count)" = 0 ] \
  || fail "c2: an alarm scan must not publish a queue row while the journal is held"
rm -f "$wdir/journal.lock"
# Put the fixture back, so a case added below finds the worker as c2 did.
cp "$tmp/j2.orig" "$wdir/journal" || fail "c2: cannot restore the journal"
senv "$home" "$rec" -- alarm-scan --now $((received + 1000)) --threshold 900 >/dev/null \
  || fail "c2: cannot restore the escalated queue row"
unlive_pids "$wdir"
echo "ok: c2 an alarm scan declines to publish while the journal is held (REQ-E1.1)"
echo "ok: c2 pending-age alarm fires past threshold, escalation only (REQ-E1.1)"

assert_nothing_left_running

echo "all fleet-streamjson alarm tests passed"
