#!/bin/bash
# Tests for scripts/mc-usage.sh's queue drain across a mission-control
# handover: the program's runner outlives the session that started it, so a
# queued launch runs as the program's live holder, never as the retired
# session whose token the runner inherited, and still refuses with no live
# holder. The fixture is tests/lib/mc-handover-fixture.sh.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-usage-handover.sh
# shellcheck disable=SC2015 # ok only prints, so a fail arm never follows a passing check
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd -P)

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }
tab=$(printf '\t')
suite=test-mc-usage-handover

# shellcheck source=tests/lib/mc-handover-fixture.sh
. "$here/lib/mc-handover-fixture.sh"
# shellcheck source=tests/lib/poll-until.sh
. "$here/lib/poll-until.sh"

# No window is read from the host's status-line mirror, and the host's load
# never refuses a fixture launch.
export PLANWRIGHT_USAGE_MIRROR="$tmp/rate-limits.json"
printf 'program_alpha_budget: {host_load: 1000000}\n' >>"$tracked"

# The usage duty's watcher, as the runner arms it: the script with no verb.
mkdir -p "$core/scripts"
printf '#!/bin/bash\nexec /bin/bash "%s/scripts/mc-usage.sh"\n' "$repo_root" >"$core/scripts/usage-watch.sh"
cat >"$core/config/duties.yaml" <<'EOF'
---
duties:
  - id: alpha-duty
    summary: "The usage-window duty's watcher"
    triggers: []
    watchers: [scripts/usage-watch.sh@1h/low]
    wake: none
    rules: []
    kinds: []
    files: alpha
    lifecycle: live
    never-propose: false
EOF

run mc-rules.sh add alpha --text "Never hand the operator a pane" --subject panes --source "operator, fixture" --date 2026-10-26
[ "$RC" = 0 ] || fail "fixture: the rule was not added: $ERR"
run mc-kb.sh init --program alpha
[ "$RC" = 0 ] || fail "fixture: the knowledge base was not initialised: $ERR"
run mc-rules.sh load alpha
digest=$(printf '%s\n' "$OUT" | sed -n 's/.*, digest \([0-9a-f]*\) -->.*/\1/p' | head -n 1)
[ "${#digest}" = 64 ] || fail "fixture: no rules digest from the load: $OUT"
printf '%s\n' "item q-1" >"$tmp/picture"
printf '%s\n' "a queued unit's brief" >"$tmp/unit.md"

row_token() { awk -F '\t' '$1 == "token" { print $2; exit }' "$(rowfile "$1")"; }
# enqueue <scope>: queue a launch; sets QID.
enqueue() {
  run mc-usage.sh enqueue --program alpha --kind tower --scope "$1" --brief "$tmp/unit.md" --backend stream-json
  QID=$(col queued 2)
  [ -n "$QID" ] || fail "fixture: the launch of $1 was not queued: $RC $ERR"
}
# drain_as <token>: a drain run by a runner whose starting session held it,
# with that session's plugin root, which a launched profile's hooks name.
drain_as() { RUN_MC_TOKEN=$1 RUN_PLUGIN_ROOT=$repo_root run mc-usage.sh drain --program alpha; }
registered() {
  run mission-control-launch.sh list
  case $OUT in *"${tab}$1${tab}"*) return 0 ;; *) return 1 ;; esac
}

# ---------------------------------------------------------------------------
# Holder A starts the runner, which carries A's token from then on.
# ---------------------------------------------------------------------------
ho launch --program alpha --brief "$tmp/brief.md"
a=$(col successor 2)
wait_done "$a"
ho verify --program alpha --session "$a" --picture "$tmp/picture" --digest "$digest" --ledger - --durable "$tmp/picture"
ho take --program alpha --session "$a" --window 1s
holder_is "fixture: the first session holds the program" "$a"
tok_a=$(row_token "$a")
[ -n "$tok_a" ] || fail "fixture: the first holder's row carries no token"

# ---------------------------------------------------------------------------
# A hands over to B, which retires A's registry row. The runner's drain
# launches as B.
# ---------------------------------------------------------------------------
ho write --program alpha --session "$a" --picture "$tmp/picture" --digest "$digest"
ledger=$(col handover 3)
ho launch --program alpha --brief "$tmp/brief.md" --handover
b=$(col successor 2)
wait_done "$b"
ho verify --program alpha --session "$b" --picture "$tmp/picture" --digest "$digest" --ledger "${ledger:--}"
ho take --program alpha --session "$b" --window 1s
holder_is "fixture: the successor holds the program" "$b"
[ ! -e "$(rowfile "$a")" ] || fail "fixture: the handover left the predecessor's registry row"

# With the user layer gone only the profile B's registry row records meets
# the posture floor, so a launch here ran under B's token, not under none.
mv "$fixhome/.claude/settings.json" "$tmp/user-settings.keep"
enqueue after-handover
drain_as "$tok_a"
case $OUT in
  *"launched${tab}${QID}${tab}"*) ok "a drain by the runner the retired holder started launches as the live holder" ;;
  *) fail "the drain after a handover did not launch: $OUT $ERR" ;;
esac
mv "$tmp/user-settings.keep" "$fixhome/.claude/settings.json"
registered after-handover && ok "and the queued unit is a registered session" || fail "the queued unit was never registered: $OUT"

# The same through the runner itself: a pass arms the usage watcher, whose
# first run drains the queue.
enqueue through-runner
RUN_MC_TOKEN=$tok_a run mc-watch.sh pass --program alpha
case $OUT in *"armed${tab}alpha-duty${tab}scripts/usage-watch.sh"*) ;; *) fail "fixture: the pass did not arm the usage watcher: $OUT $ERR" ;; esac
if poll_until --what "the runner's drain to launch the queued unit" -- registered through-runner; then
  ok "the runner a retired holder started launches a queued unit at its watch"
else
  fail "the runner's watch never launched the queued unit: $(cat "$fleet/mission-control/alpha/watchers/"*.log 2>&1)"
fi
# The watcher's run ends before the stop, which would otherwise cut its
# drain short with the duty's lock held.
poll_until --what "the usage watcher's run to end" -- sh -c "ls '$fleet/mission-control/alpha/watchers/'*.last >/dev/null 2>&1" \
  || fail "fixture: the usage watcher's run never ended"
run mc-watch.sh stop --program alpha

# ---------------------------------------------------------------------------
# No live holder: the launch still refuses.
# ---------------------------------------------------------------------------
run mission-control-launch.sh retire "$b" --force-parked
[ ! -e "$(rowfile "$b")" ] || fail "fixture: the holder's registry row was not retired: $RC $ERR"
ho holder --program alpha
[ "$(col holder 6)" = stale ] || fail "fixture: a holder with no registry row reads $(col holder 6)"
enqueue no-holder
kept=$QID
drain_as "$tok_a"
case $OUT in
  *"kept${tab}${kept}${tab}launch exit 4: "*"no launcher registry row carries"*) ok "with no live holder the retired session's token still refuses the launch" ;;
  *) fail "a drain with no live holder: $OUT $ERR" ;;
esac
registered no-holder && fail "a unit was launched with no live holder" || ok "and nothing is launched"

# ---------------------------------------------------------------------------
# The operator's own session holds the program: it has no registry row and
# no token, so the launch is held to the posture a session without one is.
# ---------------------------------------------------------------------------
ho resume --program alpha --session operator-term --picture "$tmp/picture" --digest "$digest" --durable "$tmp/picture" --window 1s
holder_is "fixture: the operator's session holds the program" operator-term
drain_as "$tok_a"
case $OUT in
  *"launched${tab}${kept}${tab}"*) ok "under a live attended holder the retired session's token is dropped and the kept unit launches" ;;
  *) fail "the drain under an attended holder did not launch: $OUT $ERR" ;;
esac

mkdir -p "$fleet/mission-control/alpha/leases"
printf '%s\n' "$(($(date +%s) - 600))" >"$fleet/mission-control/alpha/leases/operator-term"
ho holder --program alpha
[ "$(col holder 6)" = stale ] || fail "fixture: an attended holder with an old lease reads $(col holder 6)"
enqueue stale-attended
drain_as "$tok_a"
case $OUT in
  *"kept${tab}${QID}${tab}launch exit 4: "*"no launcher registry row carries"*) ok "a stale attended holder leaves the retired token to refuse the launch" ;;
  *) fail "a drain under a stale attended holder: $OUT $ERR" ;;
esac

echo
if [ "$failures" -gt 0 ]; then
  echo "$suite: $failures failure(s)" >&2
  exit 1
fi
echo "$suite: all passed"
