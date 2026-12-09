#!/bin/bash
# Tests for scripts/mc-usage.sh — the usage-window duty: above the hold
# threshold launches are held and the next units queue; at the window's
# reset the queue drains, sessions stopped on a limit are resumed with a
# handover, and the first wake reports only landings, decisions and failures.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-usage.sh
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

for t in jq git; do
  command -v "$t" >/dev/null 2>&1 || {
    echo "FAIL: $t is required to run this suite" >&2
    exit 1
  }
done

tmp=$(mktemp -d "${TMPDIR:-/tmp}/mc-usage.XXXXXX") || exit 1
tmp=$(cd "$tmp" && pwd -P) || exit 1
fleet="$tmp/fleet"
cleanup() {
  for d in "$fleet"/streamjson/*/; do
    [ -d "$d" ] || continue
    env PLANWRIGHT_FLEET_STATE_DIR="$fleet" /bin/sh "$repo_root/scripts/fleet-streamjson.sh" \
      stop "$(basename "$d")" --grace 1 >/dev/null 2>&1 || :
  done
  [ -z "${tether_owner:-}" ] || kill "$tether_owner" 2>/dev/null || :
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"

# The status-line mirror the windows are read from, pinned to the scratch
# tree so a real one on the host never leaks in.
mirror="$tmp/rate-limits.json"
export PLANWRIGHT_USAGE_MIRROR="$mirror"

# The launcher needs the shipped defaults and profiles; the shim stands in
# for claude. A resumed session stays up reading its stdin, so a handover
# steered into it is recorded. Its supervisor holds that stdin open for as
# long as the shim runs, so the shim ends itself once SHIM_OWNER (this suite)
# is gone: a suite killed before its cleanup would otherwise leave the pair
# running for good.
reset_mc_fixture
write_mc_posture_pass
cp "$repo_root/config/defaults.yml" "$core/config/defaults.yml"
for p in worker tower mission-control; do
  cp "$repo_root/config/$p-settings.json" "$core/config/"
done
mkdir -p "$tmp/bin" "$tmp/shim" "$fleet"
cat >"$tmp/bin/claude" <<'SHIM'
#!/bin/sh
printf '%s\n' "$*" >>"$SHIM_DIR/argv"
printf '%s\n' '{"type":"system","subtype":"init","session_id":"0b6f0c1e-1111-4222-8333-444455556666"}'
case " $* " in
  *" --resume "*)
    # The tether runs under an argv of its own: a subshell would keep the
    # shim's `claude -p ... --name` argv with the shim as its parent, which a
    # live keeper's orphan sweep on this host reads as an unsupervised worker.
    /bin/sh -c 'while kill -0 "$1"; do kill -0 "$2" || exit 0; sleep 1; done; kill "$2"' \
      mc-usage-shim-tether "$SHIM_OWNER" "$$" >/dev/null 2>&1 </dev/null &
    while IFS= read -r line; do printf '%s\n' "$line" >>"$SHIM_DIR/resumed-stdin"; done
    ;;
  *)
    IFS= read -r line || line=''
    printf '%s\n' "$line" >>"$SHIM_DIR/first-stdin"
    ;;
esac
exit 0
SHIM
chmod +x "$tmp/bin/claude"
export PATH="$tmp/bin:$PATH" SHIM_DIR="$tmp/shim" SHIM_OWNER=$$
write_tracked() { # write_tracked [<extra lines>]
  cat >"$tracked" <<EOF
mission_control_programs: [alpha]
program_alpha_repositories: [$repo]
program_alpha_spec_root: $repo
program_alpha_home: $tmp/mc-home/alpha
program_alpha_duties: [alpha-duty]
program_alpha_budget: {host_load: 1000000}
EOF
  [ -z "${1:-}" ] || printf '%s\n' "$1" >>"$tracked"
}
write_tracked

now=$(date +%s)
reset_at=$((now + 3600))
week_at=$((now + 86400))
# write_mirror <session pct> <weekly pct>: the mirror, its mtime pinned to
# the fixture's clock.
write_mirror() {
  printf '{"five_hour":{"used_percentage":%s,"resets_at":%s},"seven_day":{"used_percentage":%s,"resets_at":%s}}\n' \
    "$1" "$reset_at" "$2" "$week_at" >"$mirror"
  TZ=UTC touch -t "$(date -u -d "@$now" +%Y%m%d%H%M.%S 2>/dev/null || date -u -r "$now" +%Y%m%d%H%M.%S)" "$mirror"
}
watch() { mc_run mc-usage.sh watch --program alpha --now "$1"; }
# pin_mtime <file> <epoch>: the file's mtime set to the fixture's clock.
pin_mtime() {
  TZ=UTC touch -t "$(date -u -d "@$2" +%Y%m%d%H%M.%S 2>/dev/null || date -u -r "$2" +%Y%m%d%H%M.%S)" "$1"
}

# poll_for <file> <needle>: wait up to ten seconds for a detached worker to
# write what the case checks.
poll_for() {
  pf_i=0
  while [ "$pf_i" -lt 100 ]; do
    grep -q -- "$2" "$1" 2>/dev/null && return 0
    sleep 0.1
    pf_i=$((pf_i + 1))
  done
  return 1
}

# ---------------------------------------------------------------------------
# Below the threshold nothing is held.
# ---------------------------------------------------------------------------
write_mirror 40 60
watch "$now"
expect_rc "a watch below the threshold" 0
expect_no_out "below the threshold no hold event" "usage-held"
mc_run mc-usage.sh held --program alpha
expect_rc "held reads clear below the threshold" 1
expect_eq "held prints clear" "clear"

# A hold that cannot be read is held, never clear: `held` exits 1 on a
# failure as on clear, so its callers read clear only from the word itself.
holdf="$fleet/mission-control/alpha/usage/hold"
mkdir -p "$holdf"
mc_run mc-budget.sh rung --program alpha --now "$now" --load 0
expect_eq "an unreadable usage hold is the hold-dispatch rung" "hold-dispatch"
printf '%s\n' "a fixture brief" >"$tmp/brief.md"
mc_run mission-control-launch.sh launch --program alpha --kind tower --scope unreadable-one --brief "$tmp/brief.md" --backend stream-json
expect_rc "the launcher refuses a launch when the usage hold cannot be read" 4
expect_err "the refusal says the hold cannot be read" "usage hold cannot be read"

# A launch past the hold the operator asked for is refused when its bypass
# cannot be recorded.
evdir="$fleet/attention/mission-control/alpha/events"
mkdir -p "$evdir"
chmod 555 "$evdir"
if [ -w "$evdir" ]; then
  ok "skipped: the event store stays writable to this user"
else
  mc_run mission-control-launch.sh launch --program alpha --kind tower --scope unrecorded-one --brief "$tmp/brief.md" --backend stream-json --operator-asked
  expect_rc "an operator-asked launch is refused when its bypass cannot be recorded" 4
  expect_err "the refusal says the bypass could not be recorded" "bypass could not be recorded"
  [ ! -s "$tmp/shim/argv" ] || fail "an unrecorded bypass started a session"
fi
chmod 755 "$evdir"
rmdir "$holdf"

# ---------------------------------------------------------------------------
# Above the threshold (the shipped 90): the hold, its one event, the budget
# rung and the launcher's refusal.
# ---------------------------------------------------------------------------
write_mirror 40 92
watch "$now"
expect_rc "a watch above the threshold" 0
expect_out "entering the hold emits one usage-held event" "event${tab}usage-held${tab}weekly${tab}"
mc_run mc-usage.sh held --program alpha
expect_rc "held reads held" 0
expect_out "held names the window, its reading and its reset" "held${tab}weekly${tab}92${tab}$week_at"
mc_run mc-usage.sh held --program alpha --now "$((week_at + 1))"
expect_rc "a hold whose every reset has passed reads clear, so no stopped watcher holds launches past it" 1
mc_run mc-usage.sh drain --program alpha --now "$now"
expect_rc "a drain is refused while the hold lasts" 1
mc_run mc-usage.sh drain --program alpha --now "$((week_at + 1))"
expect_rc "a drain is not refused by a hold whose every reset has passed" 0
watch "$((now + 60))"
expect_rc "a watch inside the hold" 0
expect_no_out "a hold already announced is not announced again" "usage-held"

# A frame received before the hold began is no fresh reading: with the
# mirror stale, an older, lower frame for the same window never ends it.
mkdir -p "$fleet/streamjson/mc-alpha-frames"
printf 'frame\t%s\t-\t-\t0.5\t%s\tend\n' "$((now - 3600))" "$week_at" >"$fleet/streamjson/mc-alpha-frames/ratelimit"
touch -t 202001010000 "$mirror"
watch "$((now + 120))"
expect_rc "a watch with only a pre-hold frame" 0
expect_no_out "a frame from before the hold does not end it" "usage-reset"
mc_run mc-usage.sh held --program alpha --now "$((now + 120))"
expect_rc "the hold stands on a pre-hold frame" 0
rm -rf "$fleet/streamjson/mc-alpha-frames"
write_mirror 40 92

mc_run mc-budget.sh rung --program alpha --now "$now" --load 0
expect_eq "the usage hold is the hold-dispatch rung" "hold-dispatch"
mc_run mc-budget.sh admit --program alpha session --now "$now" --load 0
expect_rc "admit refuses a session under the usage hold" 1
expect_out "admit names the usage window" "weekly usage window at 92%"

printf '%s\n' "a fixture brief" >"$tmp/brief.md"
mc_run mission-control-launch.sh launch --program alpha --kind tower --scope held-one --brief "$tmp/brief.md" --backend stream-json
expect_rc "the launcher refuses a launch under the usage hold" 4
expect_err "the refusal names the queue to use" "mc-usage.sh enqueue"
[ ! -s "$tmp/shim/argv" ] || fail "a held launch started a session"

# ---------------------------------------------------------------------------
# The queue: durable, its brief copied, its trigger the usage-reset event.
# ---------------------------------------------------------------------------
printf '%s\n' "the next unit's brief" >"$tmp/next.md"
mc_run mc-usage.sh enqueue --program alpha --kind tower --scope next-one --brief "$tmp/next.md" --backend stream-json
expect_rc "enqueue a launch" 0
expect_out "enqueue prints the entry" "queued${tab}"
qid=$(printf '%s\n' "$OUT" | awk -F '\t' '$1 == "queued" { print $2 }')
rm -f "$tmp/next.md"
mc_run mc-usage.sh list --program alpha
expect_out "the entry waits on usage-reset" "entry${tab}${qid}${tab}launch${tab}usage-reset${tab}next-one"
mc_run mc-usage.sh enqueue --program alpha --kind tower --scope bad --brief "$tmp/absent.md"
expect_rc "enqueue refuses a brief that is not there" 2
mc_run mc-usage.sh enqueue --program alpha --kind nope --scope x --brief "$tmp/brief.md"
expect_rc "enqueue refuses an unknown kind" 2
mc_run mc-usage.sh enqueue --program alpha --resume mc-alpha-nobody-1
expect_rc "enqueue refuses to resume a session the program never launched" 2

# Work the operator asked for still starts; it becomes the session that
# stops on the limit below.
mc_run mission-control-launch.sh launch --program alpha --kind tower --scope limited-one --brief "$tmp/brief.md" --backend stream-json --operator-asked
expect_rc "an operator-asked launch starts under the hold" 0
limited=$(printf '%s\n' "$OUT" | awk -F '\t' '$1 == "launch" && $2 == "name" { print $3 }')
[ -n "$limited" ] || fail "the operator-asked launch printed no name"
poll_for "$tmp/shim/first-stdin" "a fixture brief" || fail "the operator-asked session never read its brief"
mc_run mc-event.sh list --program alpha
expect_out "a launch past the hold is recorded as a usage-bypass event" "${tab}usage-bypass${tab}${limited}${tab}"
sjdir="$fleet/streamjson/$limited"
pf_i=0
while [ "$pf_i" -lt 100 ] && { [ -e "$sjdir/supervisor.pid" ] || [ -e "$sjdir/worker.pid" ]; }; do
  sleep 0.1
  pf_i=$((pf_i + 1))
done
[ -s "$sjdir/session" ] || fail "the fixture session recorded no session id"
# The run died on the limit, as the supervisor records a rate-limit death.
printf 'result\tsuccess\t%s\ttrue\tlimited=claude\n' "$now" >"$sjdir/result"
mc_run fleet-streamjson.sh status "$limited"
expect_out "the fixture session reads limited" "status $limited limited "
head -c 70000 /dev/zero | tr '\0' a >"$tmp/big.md"
mc_run mc-usage.sh enqueue --program alpha --resume "$limited" --brief "$tmp/big.md"
expect_rc "enqueue refuses a resume brief over the steer cap" 2

# A claude quota hold whose stated reset passes with the window.
mc_run quota-hold.sh hold --vendor claude --unit "alpha:$limited" --step worker --reason "fixture limit" --reset "$reset_at" --now "$now"
case $RC in 0 | 3) ok "a fixture claude quota hold" ;; *) fail "the fixture quota hold failed ($RC): $ERR" ;; esac

# Events during the hold, which the reset's report draws from.
mc_run mc-event.sh emit --program alpha --now "$((now + 10))" -- session-landed mc-alpha-worker-a "acme/app#7 MERGED, retired"
mc_run mc-event.sh emit --program alpha --now "$((now + 11))" -- alpha-item pr-9 "approve the release"
mc_run mc-event.sh emit --program alpha --now "$((now + 12))" -- stall-dead mc-alpha-worker-b "worker: pid gone"
mc_run mc-event.sh emit --program alpha --now "$((now + 12))" -- tmux-server-lost tmux-server "the tmux server was replaced; relaunch them"
mc_run mc-event.sh emit --program alpha --now "$((now + 13))" -- pending-prompt mc-alpha-worker-c "a routine prompt"

# ---------------------------------------------------------------------------
# The reset: the window's own epoch and the quota's stated reset pass with
# the mirror gone stale. A stated reset is no evidence the limit cleared, so
# the longest-held stopped session is resumed alone as the probe and the
# rest wait for the reading it brings.
# ---------------------------------------------------------------------------
after=$((week_at + 1))
touch -t 202001010000 "$mirror"
# The probe is a resume like any other: inside the gap after another
# program's resume it waits, and the next watch probes.
printf 'format\t1\nat\t%s\nprogram\tbeta\nsession\tmc-beta-x\n' "$((after - 10))" >"$fleet/mission-control/usage-resume.last"
# A staggered entry left from an earlier reset carries that reset's
# handover; the probe goes by the session itself, never that entry.
stale_q="$fleet/mission-control/alpha/usage/queue/q$((now - 100)).abcd0000"
mkdir -p "$stale_q"
printf 'format\t1\nid\t%s\ntrigger\tusage-reset\naction\tresume\nqueued\t%s\norigin\t%s\nkind\t-\nscope\t-\nbackend\t-\ncwd\t-\nrepo\t-\nrules\t-\nworker\t%s\nattempts\t0\nstaggered\t1\n' \
  "${stale_q##*/}" "$((now - 100))" "$fleet/mission-control/alpha/usage" "$limited" >"$stale_q/entry"
printf '%s\n' "a stale staggered brief" >"$stale_q/brief"
watch "$after"
expect_rc "a watch at the reset inside another program's resume gap" 0
expect_out "the stagger holds the probe" "kept${tab}probe${tab}waiting out the resume gap"
expect_no_out "a held probe resumes nothing" "probe${tab}${limited}"
rm -f "$fleet/mission-control/usage-resume.last"
watch "$after"
expect_rc "the watch at the reset" 0
expect_out "the stated reset probes the stopped session alone" "probe${tab}${limited}"
expect_no_out "a stated reset passing does not release the claude quota hold" "released-quota"
expect_no_out "the queue waits on the probe" "launched${tab}"
expect_no_out "a probe is no reset" "usage-reset"
poll_for "$tmp/shim/resumed-stdin" "stated reset passed" || fail "the probe session got no handover"
! grep -q "a stale staggered brief" "$tmp/shim/resumed-stdin" || fail "the probe steered a staggered entry's stale handover"
grep -q -- "--resume 0b6f0c1e-1111-4222-8333-444455556666" "$tmp/shim/argv" \
  || fail "the stopped session was not resumed from its own session"
# The runner's watcher loop leads its own process group and stops with it,
# so a session the drain starts or recovers must not join that group.
# BusyBox ps takes no -p, so the check runs only where ps can name a group.
if command -v setsid >/dev/null 2>&1 && [ -n "$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')" ]; then
  sup=$(head -n 1 "$sjdir/supervisor.pid" 2>/dev/null)
  sup_pg=$(ps -o pgid= -p "${sup:-0}" 2>/dev/null | tr -d ' ')
  our_pg=$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')
  if [ -z "$sup_pg" ] || [ "$sup_pg" = "$our_pg" ]; then
    fail "the recovered session runs in the watcher's process group (supervisor ${sup:-none}, group ${sup_pg:-none})"
  else
    ok "a recovered session is detached from the watcher's process group"
  fi
fi
mc_run quota-hold.sh status --vendor claude
expect_out "the quota store stays held through the probe" "vendor${tab}claude${tab}held"
mc_run mc-usage.sh held --program alpha --now "$after"
expect_rc "launches stay held while the quota hold lasts, its stated reset passed" 0
expect_out "held names the quota" "held${tab}quota${tab}"
watch "$((after + 60))"
expect_rc "a watch during the probe" 0
expect_no_out "one stated reset is probed once" "probe${tab}"
grep -q "^session${tab}${limited}$" "$fleet/mission-control/usage-resume.last" 2>/dev/null \
  || fail "the probe was not recorded as the host's latest resume"

# The probe's reading, received after the hold began and under each window's
# lowest threshold, is the evidence: the hold is released and the queue drains.
mkdir -p "$fleet/streamjson/mc-alpha-frames"
printf 'frame\t%s\t0.1\t%s\t0.1\t%s\tend\n' "$((after + 90))" "$((after + 3600))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-frames/ratelimit"
watch "$((after + 120))"
expect_rc "the watch on the probe's reading" 0
expect_out "the reading releases the claude quota hold" "released-quota${tab}claude"
expect_out "the release emits usage-reset" "event${tab}usage-reset${tab}quota${tab}"
expect_out "the queued unit launches" "launched${tab}${qid}${tab}"
expect_no_out "the probe session, running again, is not resumed twice" "resumed${tab}${limited}"
# The probe session has served; it stops now rather than live out the suite.
mc_run fleet-streamjson.sh stop "$limited" --grace 1
rm -rf "$fleet/streamjson/mc-alpha-frames"
mc_run mc-usage.sh held --program alpha
expect_rc "held reads clear after the reset" 1
mc_run mc-usage.sh list --program alpha
expect_no_out "the drained entry has left the queue" "$qid"
mc_run mission-control-launch.sh list
expect_out "the queued unit is a registered session" "${tab}next-one${tab}"
poll_for "$tmp/shim/first-stdin" "the next unit's brief" || fail "the queued session never read the brief queued for it"
mc_run quota-hold.sh status --vendor claude
expect_out "the quota store reads clear" "vendor${tab}claude${tab}clear"
mc_run mc-budget.sh rung --program alpha --now "$((after + 120))" --load 0
expect_eq "the rung is normal again" "normal"
watch "$((after + 180))"
expect_rc "a watch after the reset" 0
expect_no_out "the reset is announced once" "usage-reset"

# ---------------------------------------------------------------------------
# The first wake after the reset reports only landings, decisions and
# failures.
# ---------------------------------------------------------------------------
mc_run mc-usage.sh report --program alpha
expect_rc "report" 0
expect_out "a landing is reported" "landed${tab}mc-alpha-worker-a${tab}acme/app#7 MERGED, retired"
expect_out "a decision is reported" "decision${tab}pr-9${tab}approve the release"
expect_out "a failure is reported" "failed${tab}mc-alpha-worker-b${tab}"
expect_out "a lost tmux server is reported as a failure" "failed${tab}tmux-server${tab}the tmux server was replaced"
expect_out "a launch past the hold is reported" "bypass${tab}${limited}${tab}"
expect_no_out "a routine event is not reported" "mc-alpha-worker-c"
expect_no_out "a routine launch is not reported" "next-one"
if printf '%s\n' "$OUT" | awk -F '\t' 'NF && $1 != "landed" && $1 != "decision" && $1 != "failed" && $1 != "kept" && $1 != "bypass" { bad = 1 } END { exit !bad }'; then
  fail "report printed a line that is not a landing, decision, failure, kept entry or bypass: $OUT"
else
  ok "report prints landings, decisions, failures, kept entries and bypasses only"
fi

mc_run mc-event.sh emit --program alpha -- usage-reset weekly "the weekly usage window reset"
mc_run mc-wake.sh compose --program alpha mc-alpha-hub
expect_out "the wake carries the reset" "usage-reset weekly"
expect_out "the wake points the hub at the report" "mc-usage.sh' report --program alpha"

# A claude quota hold whose stated reset passed before any watch saw it,
# with no stopped session to probe, is not released on the clock: the watch
# says once that it waits, and a fresh reading releases it.
mc_run quota-hold.sh hold --vendor claude --unit "alpha:late-one" --step worker --reason "fixture limit" --reset "$((after + 200))" --now "$((after + 100))"
case $RC in 0 | 3) ok "a second fixture claude quota hold" ;; *) fail "the second fixture quota hold failed ($RC): $ERR" ;; esac
watch "$((after + 300))"
expect_rc "the watch past an unseen quota reset" 0
expect_no_out "a stated reset alone releases nothing" "released-quota"
expect_out "with nothing to probe the watch says it waits" "event${tab}usage-probe${tab}quota${tab}"
expect_out "the wait names the operator's resume" "quota-hold.sh resume --vendor claude"
watch "$((after + 360))"
expect_no_out "the wait is said once per stated reset" "usage-probe"
mkdir -p "$fleet/streamjson/mc-alpha-frames"
printf 'frame\t%s\t0.1\t%s\t0.1\t%s\tend\n' "$((after + 370))" "$((after + 3600))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-frames/ratelimit"
watch "$((after + 400))"
expect_out "a reading from after the hold began releases it" "released-quota${tab}claude"
expect_out "its reset is announced" "event${tab}usage-reset${tab}quota${tab}"
rm -rf "$fleet/streamjson/mc-alpha-frames"
mc_run quota-hold.sh status --vendor claude
expect_out "the quota store reads clear again" "vendor${tab}claude${tab}clear"

# A quota hold with no stated reset ends only on readings taken after it
# began: frames from before it are no evidence, a later one is.
mc_run quota-hold.sh hold --vendor claude --unit "alpha:unstated-one" --step worker --reason "fixture limit" --now "$((after + 500))"
case $RC in 0 | 3) ok "a fixture quota hold with no stated reset" ;; *) fail "the reset-less fixture quota hold failed ($RC): $ERR" ;; esac
mkdir -p "$fleet/streamjson/mc-alpha-frames"
printf 'frame\t%s\t0.1\t%s\t0.1\t%s\tend\n' "$((after + 400))" "$((after + 3600))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-frames/ratelimit"
watch "$((after + 600))"
expect_rc "a watch with only frames from before the quota hold" 0
expect_no_out "frames from before a quota hold do not release it" "released-quota"
printf 'frame\t%s\t0.1\t%s\t0.1\t%s\tend\n' "$((after + 700))" "$((after + 3600))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-frames/ratelimit"
watch "$((after + 800))"
expect_out "a frame from after the quota hold, under the threshold, releases it" "released-quota${tab}claude"
rm -rf "$fleet/streamjson/mc-alpha-frames"

# With every weekly rung parked at 100, the watch still releases a quota hold
# once both windows have room.
write_tracked "$(printf '%s\n' 'fleet_usage_weekly_downshift: 100' 'fleet_usage_weekly_reduce_concurrency: 100' \
  'fleet_usage_weekly_defer_heavy: 100' 'fleet_usage_weekly_defer_all: 100')"
mc_run quota-hold.sh hold --vendor claude --unit "alpha:wall-one" --step worker --reason "fixture limit" --now "$((after + 820))"
case $RC in 0 | 3) ok "a fixture quota hold under weekly rungs at 100" ;; *) fail "the wall fixture quota hold failed ($RC): $ERR" ;; esac
mkdir -p "$fleet/streamjson/mc-alpha-frames"
printf 'frame\t%s\t0.02\t%s\t0.4\t%s\tend\n' "$((after + 830))" "$((after + 3600))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-frames/ratelimit"
watch "$((after + 840))"
expect_rc "a watch under weekly rungs at 100" 0
expect_out "weekly rungs at 100 do not keep a quota hold whose windows have room" "released-quota${tab}claude"
rm -rf "$fleet/streamjson/mc-alpha-frames"
write_tracked

# An account with no five-hour window (only the weekly limit), switched to
# while a claude quota hold from the earlier account's five-hour limit lasts:
# neither the mirror nor the frames carry the window again, and the hold is
# released on the weekly window alone once a frame from after it began shows
# the five-hour window absent.
printf '{"seven_day":{"used_percentage":10,"resets_at":%s}}\n' "$((after + 86400))" >"$mirror"
pin_mtime "$mirror" "$((after + 950))"
mkdir -p "$fleet/streamjson/mc-alpha-old-account" "$fleet/streamjson/mc-alpha-new-account"
printf 'frame\t%s\t-\t-\t0.1\t%s\tend\n' "$((after + 850))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-old-account/ratelimit"
mc_run quota-hold.sh hold --vendor claude --unit "alpha:switched-one" --step worker --reason "fixture limit" --now "$((after + 900))"
case $RC in 0 | 3) ok "a fixture quota hold from the earlier account" ;; *) fail "the switched-account fixture quota hold failed ($RC): $ERR" ;; esac
watch "$((after + 950))"
expect_rc "a watch on the earlier account's hold" 0
expect_no_out "a frame from before the hold does not release it" "released-quota"
mc_run mc-usage.sh held --program alpha --now "$((after + 950))"
expect_out "the hold reads as a quota with no stated reset" "held${tab}quota${tab}-${tab}-"
printf 'frame\t%s\tabsent\tabsent\t0.1\t%s\tend\n' "$((after + 960))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-new-account/ratelimit"
watch "$((after + 1000))"
expect_rc "a watch once the account reports no five-hour window" 0
expect_out "no five-hour window releases the earlier account's five-hour hold" "released-quota${tab}claude"
mc_run mc-usage.sh held --program alpha --now "$((after + 1000))"
expect_rc "launches are clear again with no five-hour window" 1
rm -rf "$fleet/streamjson/mc-alpha-old-account" "$fleet/streamjson/mc-alpha-new-account"

# The same switch ends a five-hour usage hold the earlier account left: once
# the newest frame since the hold began leaves the window out, the earlier
# reading holds nothing until its own reset.
printf '{"five_hour":{"used_percentage":95,"resets_at":%s},"seven_day":{"used_percentage":10,"resets_at":%s}}\n' "$((after + 4700))" "$((after + 86400))" >"$mirror"
pin_mtime "$mirror" "$((after + 1100))"
watch "$((after + 1100))"
expect_out "the earlier account's five-hour window enters the hold" "event${tab}usage-held${tab}session${tab}"
printf '{"seven_day":{"used_percentage":10,"resets_at":%s}}\n' "$((after + 86400))" >"$mirror"
pin_mtime "$mirror" "$((after + 1200))"
mkdir -p "$fleet/streamjson/mc-alpha-old-account" "$fleet/streamjson/mc-alpha-new-account"
printf 'frame\t%s\tabsent\tabsent\t0.1\t%s\tend\n' "$((after + 1050))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-new-account/ratelimit"
watch "$((after + 1200))"
expect_no_out "a frame from before the hold that leaves the window out ends nothing" "usage-reset"
mc_run mc-usage.sh held --program alpha --now "$((after + 1200))"
expect_rc "the earlier account's five-hour hold lasts past a pre-hold frame" 0
# A pre-hold frame with a later reset is no reading once the hold began, so
# the over-threshold frame since the hold is the session reading and keeps it.
mkdir -p "$fleet/streamjson/mc-alpha-pre-hold"
printf 'frame\t%s\t0.2\t%s\t-\t-\tend\n' "$((after + 1090))" "$((after + 9000))" >"$fleet/streamjson/mc-alpha-pre-hold/ratelimit"
printf 'frame\t%s\t0.95\t%s\t0.1\t%s\tend\n' "$((after + 1120))" "$((after + 4700))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-old-account/ratelimit"
printf 'frame\t%s\tabsent\tabsent\t0.1\t%s\tend\n' "$((after + 1150))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-new-account/ratelimit"
pin_mtime "$mirror" "$((after + 1250))"
watch "$((after + 1250))"
expect_no_out "a five-hour frame over the threshold since the hold keeps it" "usage-reset"
rm -rf "$fleet/streamjson/mc-alpha-old-account"
pin_mtime "$mirror" "$((after + 1300))"
watch "$((after + 1300))"
expect_out "no five-hour window releases the earlier account's five-hour usage hold" "event${tab}usage-reset${tab}session${tab}"
mc_run mc-usage.sh held --program alpha --now "$((after + 1300))"
expect_rc "launches are clear once the account reports no five-hour window" 1
rm -rf "$fleet/streamjson/mc-alpha-new-account" "$fleet/streamjson/mc-alpha-pre-hold"

# With the weekly window held too and no reading of it since, the switch ends
# only the five-hour row, though clearance is not granted; and a clearance
# that cannot run ends nothing.
printf '{"five_hour":{"used_percentage":95,"resets_at":%s},"seven_day":{"used_percentage":95,"resets_at":%s}}\n' "$((after + 4700))" "$((after + 86400))" >"$mirror"
pin_mtime "$mirror" "$((after + 1400))"
watch "$((after + 1400))"
expect_out "both windows enter the hold" "event${tab}usage-held${tab}session${tab}"
printf '{}\n' >"$mirror"
pin_mtime "$mirror" "$((after + 1480))"
mkdir -p "$fleet/streamjson/mc-alpha-new-account"
printf 'frame\t%s\tabsent\tabsent\t0.1\t%s\tend\n' "$((after + 1450))" "$((after + 1000))" >"$fleet/streamjson/mc-alpha-new-account/ratelimit"
write_tracked "$(printf '%s\n' 'fleet_usage_session_downshift: 80' 'fleet_usage_session_reduce_concurrency: 70')"
watch "$((after + 1480))"
expect_rc "a watch whose clearance cannot run" 0
mc_run mc-usage.sh held --program alpha --now "$((after + 1480))"
expect_out "a clearance that cannot run keeps the five-hour row" "held${tab}session${tab}"
write_tracked
pin_mtime "$mirror" "$((after + 1500))"
watch "$((after + 1500))"
expect_no_out "the weekly row outlasts the five-hour one" "usage-reset"
mc_run mc-usage.sh held --program alpha --now "$((after + 1500))"
expect_out "the weekly row stays held" "held${tab}weekly${tab}95${tab}"
expect_no_out "no five-hour window ends the five-hour row beside a held weekly one" "held${tab}session${tab}"
printf '{"seven_day":{"used_percentage":10,"resets_at":%s}}\n' "$((after + 86400))" >"$mirror"
pin_mtime "$mirror" "$((after + 1600))"
watch "$((after + 1600))"
expect_out "a weekly reading under the threshold ends the rest of the hold" "event${tab}usage-reset${tab}weekly${tab}"
rm -rf "$fleet/streamjson/mc-alpha-new-account"

# A switch to an account with no limits at all ends both windows' rows and a
# claude quota hold, once the newest frame since shows neither window.
printf '{"five_hour":{"used_percentage":95,"resets_at":%s},"seven_day":{"used_percentage":95,"resets_at":%s}}\n' "$((after + 6000))" "$((after + 86400))" >"$mirror"
pin_mtime "$mirror" "$((after + 1700))"
watch "$((after + 1700))"
expect_out "both windows enter the hold before the switch" "event${tab}usage-held${tab}session${tab}"
mc_run quota-hold.sh hold --vendor claude --unit "alpha:no-limits-one" --step worker --reason "fixture limit" --now "$((after + 1710))"
case $RC in 0 | 3) ok "a fixture quota hold before the switch to no limits" ;; *) fail "the no-limits fixture quota hold failed ($RC): $ERR" ;; esac
printf '{}\n' >"$mirror"
pin_mtime "$mirror" "$((after + 1800))"
mkdir -p "$fleet/streamjson/mc-alpha-new-account" "$fleet/streamjson/mc-alpha-old-account"
printf 'frame\t%s\t0.95\t%s\t0.95\t%s\tend\n' "$((after + 1690))" "$((after + 6000))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-old-account/ratelimit"
printf 'frame\t%s\tabsent\tabsent\tabsent\tabsent\tend\n' "$((after + 1750))" >"$fleet/streamjson/mc-alpha-new-account/ratelimit"
watch "$((after + 1800))"
expect_rc "a watch once the account reports no limits at all" 0
expect_out "no limits at all releases the quota hold" "released-quota${tab}claude"
expect_out "no limits at all ends both windows' rows" "event${tab}usage-reset${tab}session.weekly${tab}"
mc_run mc-usage.sh held --program alpha --now "$((after + 1800))"
expect_rc "launches are clear once the account reports no limits at all" 1
# The next watch has no hold to date its readings from: one received before
# the release (the earlier account's, its reset days out) starts no new hold.
pin_mtime "$mirror" "$((after + 1850))"
watch "$((after + 1850))"
expect_no_out "a reading from before the release does not hold again" "usage-held"
mc_run mc-usage.sh held --program alpha --now "$((after + 1850))"
expect_rc "launches stay clear on the watch after the release" 1
# The earlier account's reading, its reset later, never hides one received
# after the release.
printf 'frame\t%s\t0.97\t%s\tabsent\tabsent\tend\n' "$((after + 1860))" "$((after + 1880))" >"$fleet/streamjson/mc-alpha-new-account/ratelimit"
pin_mtime "$mirror" "$((after + 1870))"
watch "$((after + 1870))"
expect_out "a reading after the release holds beside an older one resetting later" "event${tab}usage-held${tab}session${tab}"
rm -rf "$fleet/streamjson/mc-alpha-new-account" "$fleet/streamjson/mc-alpha-old-account"
pin_mtime "$mirror" "$((after + 1890))"
watch "$((after + 1890))"
expect_out "the session row ends at its reset" "event${tab}usage-reset${tab}session${tab}"
# A release recorded ahead of the clock floors out nothing.
[ "$(awk -F '\t' '$1 == "reset" { print $2 }' "$fleet/mission-control/alpha/usage/last-reset")" = "$((after + 1890))" ] \
  || fail "the reset record is not dated ahead of the next watch"
mkdir -p "$fleet/streamjson/mc-alpha-new-account"
printf 'frame\t%s\t0.97\t%s\tabsent\tabsent\tend\n' "$((after + 1884))" "$((after + 1895))" >"$fleet/streamjson/mc-alpha-new-account/ratelimit"
pin_mtime "$mirror" "$((after + 1885))"
watch "$((after + 1885))"
expect_out "a reading holds though the last release is dated ahead of the clock" "event${tab}usage-held${tab}session${tab}"
rm -rf "$fleet/streamjson/mc-alpha-new-account"
pin_mtime "$mirror" "$((after + 1897))"
watch "$((after + 1897))"
expect_out "the clock-step session row ends at its reset" "event${tab}usage-reset${tab}session${tab}"

# A weekly row held alone ends the same way once the newest frame since leaves
# the weekly window out, unless a frame since reads it over the threshold.
printf '{"seven_day":{"used_percentage":95,"resets_at":%s}}\n' "$((after + 86400))" >"$mirror"
pin_mtime "$mirror" "$((after + 1900))"
watch "$((after + 1900))"
expect_out "the weekly window alone enters the hold" "event${tab}usage-held${tab}weekly${tab}"
printf '{}\n' >"$mirror"
mkdir -p "$fleet/streamjson/mc-alpha-new-account" "$fleet/streamjson/mc-alpha-old-account" "$fleet/streamjson/mc-alpha-pre-hold"
# The pre-hold frame, its reset later, is no reading once the hold began, so
# the frame since over the threshold keeps the row.
printf 'frame\t%s\t-\t-\t0.2\t%s\tend\n' "$((after + 1890))" "$((after + 90000))" >"$fleet/streamjson/mc-alpha-pre-hold/ratelimit"
printf 'frame\t%s\t-\t-\t0.95\t%s\tend\n' "$((after + 1920))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-old-account/ratelimit"
printf 'frame\t%s\t0.1\t%s\tabsent\tabsent\tend\n' "$((after + 1950))" "$((after + 5000))" >"$fleet/streamjson/mc-alpha-new-account/ratelimit"
pin_mtime "$mirror" "$((after + 2000))"
watch "$((after + 2000))"
expect_no_out "a weekly frame over the threshold since the hold keeps the weekly row" "usage-reset"
rm -rf "$fleet/streamjson/mc-alpha-old-account" "$fleet/streamjson/mc-alpha-pre-hold"
pin_mtime "$mirror" "$((after + 2050))"
watch "$((after + 2050))"
expect_out "no weekly window ends a weekly row held alone" "event${tab}usage-reset${tab}weekly${tab}"
mc_run mc-usage.sh held --program alpha --now "$((after + 2050))"
expect_rc "launches are clear once the account reports no weekly window" 1
rm -rf "$fleet/streamjson/mc-alpha-new-account"

# A held row stays while the newest frame since the hold reads neither window:
# it may be a malformed frame that replaced its worker's reading over the
# threshold, and another worker's lower reading must not end the row early.
printf '{"seven_day":{"used_percentage":95,"resets_at":%s}}\n' "$((after + 86400))" >"$mirror"
pin_mtime "$mirror" "$((after + 2100))"
watch "$((after + 2100))"
expect_out "the weekly window enters the hold again" "event${tab}usage-held${tab}weekly${tab}"
printf '{}\n' >"$mirror"
mkdir -p "$fleet/streamjson/mc-alpha-hot" "$fleet/streamjson/mc-alpha-low"
printf 'frame\t%s\t-\t-\t0.1\t%s\tend\n' "$((after + 2120))" "$((after + 80000))" >"$fleet/streamjson/mc-alpha-low/ratelimit"
printf 'frame\t%s\t-\t-\t0.95\t%s\tend\n' "$((after + 2150))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-hot/ratelimit"
pin_mtime "$mirror" "$((after + 2200))"
watch "$((after + 2200))"
expect_no_out "a reading over the threshold since the hold keeps the row" "usage-reset"
printf 'frame\t%s\t-\t-\t-\t-\tend\n' "$((after + 2250))" >"$fleet/streamjson/mc-alpha-hot/ratelimit"
pin_mtime "$mirror" "$((after + 2300))"
watch "$((after + 2300))"
expect_no_out "a newest frame reading neither window does not let a lower reading end the row" "usage-reset"
mc_run mc-usage.sh held --program alpha --now "$((after + 2300))"
expect_out "the weekly row stays held beside a newest frame reading neither window" "held${tab}weekly${tab}95${tab}"
printf 'frame\t%s\t-\t-\t0.1\t%s\tend\n' "$((after + 2350))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-hot/ratelimit"
pin_mtime "$mirror" "$((after + 2400))"
watch "$((after + 2400))"
expect_out "the worker's next readable frame under the threshold ends the row" "event${tab}usage-reset${tab}weekly${tab}"
# A newest frame reading neither window keeps a row only to its stated reset,
# beside another worker's lower reading that would otherwise end it.
printf '{"seven_day":{"used_percentage":95,"resets_at":%s}}\n' "$((after + 2600))" >"$mirror"
pin_mtime "$mirror" "$((after + 2450))"
watch "$((after + 2450))"
expect_out "the weekly window enters the hold to a near reset" "event${tab}usage-held${tab}weekly${tab}"
printf '{}\n' >"$mirror"
printf 'frame\t%s\t-\t-\t0.1\t%s\tend\n' "$((after + 2460))" "$((after + 86400))" >"$fleet/streamjson/mc-alpha-low/ratelimit"
printf 'frame\t%s\t-\t-\t-\t-\tend\n' "$((after + 2480))" >"$fleet/streamjson/mc-alpha-hot/ratelimit"
pin_mtime "$mirror" "$((after + 2500))"
watch "$((after + 2500))"
expect_no_out "a newest frame reading neither window keeps the row before its reset" "usage-reset"
expect_out "the weekly row stays held to its near reset" "held${tab}weekly${tab}95${tab}$((after + 2600))"
pin_mtime "$mirror" "$((after + 2600))"
watch "$((after + 2600))"
expect_out "the row ends at its stated reset beside a newest frame reading neither window" "event${tab}usage-reset${tab}weekly${tab}"
# The hold turned off ends a row with a reading, even one at the limit,
# newest frame or not.
printf '{"seven_day":{"used_percentage":100,"resets_at":%s}}\n' "$((after + 86400))" >"$mirror"
pin_mtime "$mirror" "$((after + 2700))"
watch "$((after + 2700))"
expect_out "the weekly window enters the hold before it is turned off" "event${tab}usage-held${tab}weekly${tab}"
printf 'frame\t%s\t-\t-\t-\t-\tend\n' "$((after + 2750))" >"$fleet/streamjson/mc-alpha-hot/ratelimit"
write_tracked "mission_control_usage_hold: off"
pin_mtime "$mirror" "$((after + 2800))"
watch "$((after + 2800))"
expect_out "a hold turned off ends a row beside a newest frame reading neither window" "event${tab}usage-reset${tab}weekly${tab}"
write_tracked
rm -rf "$fleet/streamjson/mc-alpha-hot" "$fleet/streamjson/mc-alpha-low"
touch -t 202001010000 "$mirror"

# A drain outside a reset keeps a resume it could not make, uncounted.
mc_run mc-usage.sh enqueue --program alpha --resume "$limited"
expect_rc "enqueue a resume" 0
rid=$(printf '%s\n' "$OUT" | awk -F '\t' '$1 == "queued" { print $2 }')
mkdir -p "$fleet/mission-control/alpha/usage/queue/$rid/handover"
mc_run mc-usage.sh drain --program alpha --now "$((after + 900))"
expect_rc "a drain with no hold" 0
expect_out "a resume whose handover cannot be written is kept" "kept${tab}${rid}${tab}"
expect_no_out "a drain outside a reset fails nothing it keeps" "failed${tab}${rid}"
mc_run mc-usage.sh list --program alpha
expect_out "the kept resume stays queued" "entry${tab}${rid}${tab}"

# Only reset drains count an attempt: a launch the budget does not admit is
# kept uncounted and named in the reset's report, and a resume refused at
# three reset drains is reported failed and dropped.
mc_run mc-budget.sh record --program alpha sessions 99
mc_run mc-usage.sh enqueue --program alpha --kind tower --scope budget-one --brief "$tmp/brief.md" --backend stream-json
bid=$(printf '%s\n' "$OUT" | awk -F '\t' '$1 == "queued" { print $2 }')
reset_cycle() { # hold on the weekly window, then pass its reset
  write_mirror 40 92
  watch "$now"
  touch -t 202001010000 "$mirror"
  watch "$((week_at + 1))"
}
reset_cycle
expect_out "the reset drain runs" "event${tab}usage-reset${tab}weekly${tab}"
expect_out "a launch the budget refuses is kept" "kept${tab}${bid}${tab}"
expect_out "a failed resume is kept at its first reset" "kept${tab}${rid}${tab}"
mc_run mc-usage.sh report --program alpha
expect_out "the reset's report names the launch the budget kept" "kept${tab}${bid}${tab}"
reset_cycle
reset_cycle
expect_out "a resume refused at three reset drains is reported failed" "failed${tab}${rid}${tab}"
expect_out "a budget refusal is never counted" "kept${tab}${bid}${tab}"
mc_run mc-usage.sh list --program alpha
expect_no_out "the failed resume has left the queue" "$rid"
expect_out "the launch the budget kept stays queued" "entry${tab}${bid}${tab}"
mc_run mc-usage.sh report --program alpha
expect_out "the reset's report names the failed resume" "failed${tab}${rid}${tab}"
mc_run mc-budget.sh record --program alpha sessions 0
mc_run mc-usage.sh drop --program alpha "$bid"

# ---------------------------------------------------------------------------
# After a hold, sessions a limit stopped are resumed one at a time: each
# re-reads its whole context uncached, so resuming them all at once spends the
# fresh window in a minute. The first goes at the reset; each next one waits
# the resume gap and, where a reading taken after the previous resume shows
# the session window, for it to be under the resume ceiling. The rest wait in
# the queue, uncounted.
# ---------------------------------------------------------------------------
t0=$((after + 100000))
stagger=""
for n in 1 2 3; do
  mc_run mission-control-launch.sh launch --program alpha --kind tower --scope stagger-$n --brief "$tmp/brief.md" --backend stream-json
  expect_rc "a session to stop on the limit ($n)" 0
  sname=$(printf '%s\n' "$OUT" | awk -F '\t' '$1 == "launch" && $2 == "name" { print $3 }')
  stagger="$stagger $sname"
  sdir="$fleet/streamjson/$sname"
  pf_i=0
  while [ "$pf_i" -lt 100 ] && { [ ! -s "$sdir/session" ] || [ -e "$sdir/supervisor.pid" ] || [ -e "$sdir/worker.pid" ]; }; do
    sleep 0.1
    pf_i=$((pf_i + 1))
  done
  [ "$pf_i" -lt 100 ] || fail "stopped session $sname did not settle before its result was written"
  printf 'result\tsuccess\t%s\ttrue\tlimited=claude\n' "$t0" >"$sdir/result"
done
printf '{"five_hour":{"used_percentage":40,"resets_at":%s},"seven_day":{"used_percentage":92,"resets_at":%s}}\n' "$((t0 + 3600))" "$((t0 + 3600))" >"$mirror"
pin_mtime "$mirror" "$t0"
watch "$t0"
expect_out "a hold before the staggered resumes" "event${tab}usage-held${tab}weekly${tab}"
touch -t 202001010000 "$mirror"
r0=$((t0 + 3601))
# A staggered resume left from an earlier reset takes this reset's handover.
# shellcheck disable=SC2086 # the staggered session names
set -- $stagger
qs="$fleet/mission-control/alpha/usage/queue/q$((t0 + 10)).abcd0009"
mkdir -p "$qs"
printf 'format\t1\nid\t%s\ntrigger\tusage-reset\naction\tresume\nqueued\t%s\norigin\t%s\nkind\t-\nscope\t-\nbackend\t-\ncwd\t-\nrepo\t-\nrules\t-\nworker\t%s\nattempts\t0\nstaggered\t1\n' \
  "${qs##*/}" "$((t0 + 10))" "$fleet/mission-control/alpha/usage" "$1" >"$qs/entry"
printf '%s\n' "an earlier reset's staggered handover" >"$qs/brief"
# One the gate then keeps takes it too.
qk="$fleet/mission-control/alpha/usage/queue/q$((t0 + 11)).abcd0008"
mkdir -p "$qk"
sed -e "s/abcd0009/abcd0008/" -e "s/^worker${tab}.*/worker${tab}$2/" -e "s/^queued${tab}.*/queued${tab}$((t0 + 11))/" "$qs/entry" >"$qk/entry"
cp "$qs/brief" "$qk/brief"
rm -f "$tmp/shim/resumed-stdin"
watch "$r0"
expect_rc "the reset drain over three stopped sessions" 0
poll_for "$tmp/shim/resumed-stdin" "usage window reset at" \
  || fail "a staggered resume met at a later reset did not steer this reset's handover"
! grep -q "an earlier reset's staggered handover" "$tmp/shim/resumed-stdin" \
  || fail "a staggered resume met at a later reset steered the earlier reset's handover"
grep -q "usage window reset at" "$qk/brief" \
  || fail "a staggered resume kept behind the gate at a later reset kept the earlier reset's handover"
resumed_n=$(printf '%s\n' "$OUT" | grep -c "^resumed${tab}")
[ "$resumed_n" = 1 ] || fail "the reset drain resumed $resumed_n sessions at once, not 1: $OUT"
kept_n=$(printf '%s\n' "$OUT" | grep -c "^kept${tab}q[0-9]*\.[0-9a-f]*${tab}.*resume gap")
[ "$kept_n" = 2 ] || fail "the reset drain did not keep the other two for the resume gap: $OUT"
mc_run mc-usage.sh list --program alpha
waiting_n=$(printf '%s\n' "$OUT" | grep -c "${tab}resume${tab}usage-reset${tab}")
[ "$waiting_n" = 2 ] || fail "the two waiting sessions are not queued as resumes: $OUT"
mc_run mc-usage.sh report --program alpha
expect_out "the reset's report names a session waiting its turn" "kept${tab}q"
watch "$((r0 + 60))"
expect_no_out "inside the resume gap no session resumes" "resumed${tab}"
expect_out "inside the resume gap the queue waits" "resume gap"
mc_run mc-usage.sh list --program alpha
waiting_n=$(printf '%s\n' "$OUT" | grep -c "${tab}resume${tab}usage-reset${tab}")
[ "$waiting_n" = 2 ] || fail "a drain inside the gap queued a waiting session again: $OUT"
grep -h "^attempts${tab}" "$fleet"/mission-control/alpha/usage/queue/q*/entry | grep -qv "^attempts${tab}0$" \
  && fail "waiting out the gap counted an attempt"
mkdir -p "$fleet/streamjson/mc-alpha-reading" "$fleet/streamjson/mc-alpha-before-resume"
printf 'frame\t%s\t0.7\t%s\t0.2\t%s\tend\n' "$((r0 + 100))" "$((r0 + 18000))" "$((r0 + 86400))" >"$fleet/streamjson/mc-alpha-reading/ratelimit"
# A reading from before the last resume, its reset later, never hides it.
printf 'frame\t%s\t0.1\t%s\t-\t-\tend\n' "$((r0 - 50))" "$((r0 + 20000))" >"$fleet/streamjson/mc-alpha-before-resume/ratelimit"
watch "$((r0 + 400))"
expect_no_out "a reading at the resume ceiling holds the next resume" "resumed${tab}"
expect_out "the wait names the ceiling" "resume ceiling"
rm -rf "$fleet/streamjson/mc-alpha-before-resume"
printf 'frame\t%s\t0.3\t%s\t0.2\t%s\tend\n' "$((r0 + 410))" "$((r0 + 18000))" "$((r0 + 86400))" >"$fleet/streamjson/mc-alpha-reading/ratelimit"
watch "$((r0 + 420))"
resumed_n=$(printf '%s\n' "$OUT" | grep -c "^resumed${tab}")
[ "$resumed_n" = 1 ] || fail "past the gap with a reading under the ceiling, $resumed_n sessions resumed, not 1: $OUT"
watch "$((r0 + 500))"
expect_no_out "the gap runs again from the latest resume" "resumed${tab}"
# Another program's resume, recorded by a watch that read the clock a few
# seconds later, still holds the gap; one a day ahead is a clock stepped back.
resume_rec="$fleet/mission-control/usage-resume.last"
printf 'format\t1\nat\t%s\nprogram\tbeta\nsession\tmc-beta-x\n' "$((r0 + 805))" >"$resume_rec"
watch "$((r0 + 800))"
expect_no_out "another program's resume just ahead of the clock holds the gap" "resumed${tab}"
expect_out "its wait names the gap" "resume gap"
printf 'format\t1\nat\t%s\nprogram\tbeta\nsession\tmc-beta-x\n' "$((r0 + 800 + 86400))" >"$resume_rec"
watch "$((r0 + 800))"
resumed_n=$(printf '%s\n' "$OUT" | grep -c "^resumed${tab}")
[ "$resumed_n" = 1 ] || fail "past the gap, a resume recorded a day ahead held the next ($resumed_n resumed, not 1): $OUT"
mc_run mc-usage.sh list --program alpha
expect_no_out "every staggered session has left the queue" "${tab}resume${tab}"
# A staggered resume whose session has run again since is dropped unresumed.
# shellcheck disable=SC2086 # the staggered session names
set -- $stagger
qd="$fleet/mission-control/alpha/usage/queue/q$((r0 + 900)).abcd0001"
mkdir -p "$qd"
printf 'format\t1\nid\t%s\ntrigger\tusage-reset\naction\tresume\nqueued\t%s\norigin\t%s\nkind\t-\nscope\t-\nbackend\t-\ncwd\t-\nrepo\t-\nrules\t-\nworker\t%s\nattempts\t0\nstaggered\t1\n' \
  "${qd##*/}" "$((r0 + 900))" "$fleet/mission-control/alpha/usage" "$1" >"$qd/entry"
printf '%s\n' "an earlier reset's handover" >"$qd/brief"
# One whose session's status cannot be read is kept and tried, and a failed
# try counts an attempt at any drain.
qu="$fleet/mission-control/alpha/usage/queue/q$((r0 + 900)).abcd0002"
mkdir -p "$qu"
sed -e "s/abcd0001/abcd0002/" -e "s/^worker${tab}.*/worker${tab}mc-alpha-gone-1/" "$qd/entry" >"$qu/entry"
cp "$qd/brief" "$qu/brief"
cp "$fleet/mission-control/sessions/$1" "$fleet/mission-control/sessions/mc-alpha-gone-1"
# One whose session was retired while it waited, or moved to another
# program, is dropped, never brought back, even behind a shut gate (both sort
# after the kept one, which shuts it).
qr="$fleet/mission-control/alpha/usage/queue/q$((r0 + 900)).abcd0003"
mkdir -p "$qr"
sed -e "s/abcd0001/abcd0003/" -e "s/^worker${tab}.*/worker${tab}mc-alpha-retired-1/" "$qd/entry" >"$qr/entry"
cp "$qd/brief" "$qr/brief"
qm="$fleet/mission-control/alpha/usage/queue/q$((r0 + 900)).abcd0004"
mkdir -p "$qm"
sed -e "s/abcd0001/abcd0004/" -e "s/^worker${tab}.*/worker${tab}mc-alpha-moved-1/" "$qd/entry" >"$qm/entry"
cp "$qd/brief" "$qm/brief"
sed "s/^program${tab}.*/program${tab}beta/" "$fleet/mission-control/sessions/$1" >"$fleet/mission-control/sessions/mc-alpha-moved-1"
# One whose registry row the launcher cannot read (and so leaves out of its
# list) is kept, not taken for retired.
qf="$fleet/mission-control/alpha/usage/queue/q$((r0 + 900)).abcd0005"
mkdir -p "$qf"
sed -e "s/abcd0001/abcd0005/" -e "s/^worker${tab}.*/worker${tab}mc-alpha-oddrow-1/" "$qd/entry" >"$qf/entry"
cp "$qd/brief" "$qf/brief"
sed "s/^format${tab}.*/format${tab}99/" "$fleet/mission-control/sessions/$1" >"$fleet/mission-control/sessions/mc-alpha-oddrow-1"
# Another program holding the host's resume gate keeps the rest, counting
# nothing.
rlock="$fleet/mission-control/usage-resume.lock"
/bin/sh -c '. "$1" && pw_lock_try_detached "$2"' sh "$here/../scripts/lock-lib.sh" "$rlock" \
  || fail "the fixture could not hold the host's resume lock"
mc_run mc-usage.sh drain --program alpha --now "$((r0 + 2000))"
expect_no_out "a held resume gate resumes nothing" "resumed${tab}"
expect_out "a held resume gate keeps the waiting resume" "kept${tab}${qu##*/}${tab}another program holds the host's resume gate"
grep -q "^attempts${tab}0$" "$qu/entry" || fail "a resume kept by a held resume gate counted an attempt"
[ ! -d "$qr" ] || fail "a staggered resume whose session was retired stayed queued"
printf '%s\n' "$OUT" | grep -q -e mc-alpha-retired-1 -e "${qr##*/}" && fail "a retired session's staggered resume was tried: $OUT"
[ ! -d "$qm" ] || fail "a staggered resume whose session moved to another program stayed queued"
[ -d "$qf" ] || fail "a staggered resume whose registry row the launcher cannot read was dropped"
expect_out "a staggered resume whose registry row cannot be read is kept" "kept${tab}${qf##*/}${tab}"
mc_run mc-usage.sh drop --program alpha "${qf##*/}"
rm -f "$fleet/mission-control/sessions/mc-alpha-moved-1" "$fleet/mission-control/sessions/mc-alpha-oddrow-1"
/bin/sh -c '. "$1" && pw_lock_break_force "$2"' sh "$here/../scripts/lock-lib.sh" "$rlock" \
  || fail "the fixture could not clear the host's resume lock"
mc_run mc-usage.sh drain --program alpha --now "$((r0 + 2000))"
expect_no_out "a staggered resume whose session runs again is not resumed" "resumed${tab}"
[ ! -d "$qd" ] || fail "a staggered resume whose session runs again stayed queued"
expect_out "a staggered resume whose status cannot be read is kept" "kept${tab}${qu##*/}${tab}"
grep -q "^attempts${tab}1$" "$qu/entry" || fail "a failed staggered resume outside a reset counted no attempt"
mc_run mc-usage.sh drop --program alpha "${qu##*/}"
rm -f "$fleet/mission-control/sessions/mc-alpha-gone-1"
for sname in $stagger; do
  mc_run fleet-streamjson.sh status "$sname"
  expect_no_out "staggered session $sname is no longer stopped" " limited "
  mc_run fleet-streamjson.sh stop "$sname" --grace 1
done
rm -rf "$fleet/streamjson/mc-alpha-reading"

# The stagger's knobs: an invalid one fails the drain before it acts.
write_tracked "mission_control_usage_resume_gap: soon"
mc_run mc-usage.sh drain --program alpha --now "$((r0 + 900))"
expect_rc "an invalid resume gap fails the drain" 1
expect_err "the failure names the gap knob" "mission_control_usage_resume_gap"
write_tracked "mission_control_usage_resume_ceiling: 150"
mc_run mc-usage.sh drain --program alpha --now "$((r0 + 900))"
expect_rc "an invalid resume ceiling fails the drain" 1
expect_err "the failure names the ceiling knob" "mission_control_usage_resume_ceiling"
write_tracked

# ---------------------------------------------------------------------------
# A hold that exists but does not parse keeps launches held.
# ---------------------------------------------------------------------------
printf 'window\tweekly\n' >"$fleet/mission-control/alpha/usage/hold"
mc_run mc-usage.sh held --program alpha
if [ "$RC" -ne 0 ] && [ "$OUT" != clear ]; then
  ok "a malformed hold never reads clear"
else
  fail "a malformed hold read as '$OUT' (exit $RC)"
fi
mc_run mc-budget.sh rung --program alpha --now "$after" --load 0
expect_eq "a malformed hold is the hold-dispatch rung" "hold-dispatch"
rm -f "$fleet/mission-control/alpha/usage/hold"

# ---------------------------------------------------------------------------
# The threshold knob.
# ---------------------------------------------------------------------------
write_tracked "mission_control_usage_hold: 95"
write_mirror 40 92
watch "$now"
expect_rc "a watch under a 95 threshold" 0
expect_no_out "92% is under a 95 threshold" "usage-held"
write_tracked "mission_control_usage_hold: nope"
watch "$now"
expect_rc "an invalid repo-tracked threshold fails the watch" 1
expect_err "the failure names the threshold knob" "mission_control_usage_hold"
# An invalid stagger knob fails every watch, but only after the hold is set.
write_tracked "mission_control_usage_resume_gap: soon"
write_mirror 40 96
watch "$now"
expect_rc "an invalid resume gap fails the watch" 1
expect_err "the watch's failure names the gap knob" "mission_control_usage_resume_gap"
mc_run mc-usage.sh held --program alpha --now "$now"
expect_rc "the hold is set before an invalid resume gap fails the watch" 0
rm -f "$fleet/mission-control/alpha/usage/hold"
write_tracked

# ---------------------------------------------------------------------------
# The duty ships live in the default set.
# ---------------------------------------------------------------------------
grep -q '^  - id: usage-window$' "$repo_root/config/duties.yaml" || fail "config/duties.yaml has no usage-window duty"
grep -q '^mission_control_default_duties:.*usage-window' "$repo_root/config/defaults.yml" \
  || fail "usage-window is not in the default duties"
grep -q '^mission_control_usage_hold: 90$' "$repo_root/config/defaults.yml" \
  || fail "the shipped hold threshold is not 90"
grep -q '^mission_control_usage_resume_gap: 300$' "$repo_root/config/defaults.yml" \
  || fail "the shipped resume gap is not 300 seconds"
grep -q '^mission_control_usage_resume_ceiling: 60$' "$repo_root/config/defaults.yml" \
  || fail "the shipped resume ceiling is not 60"

# ---------------------------------------------------------------------------
# A resumed shim ends with the process that owns it, so a suite killed before
# its cleanup runs leaves no supervisor behind.
# ---------------------------------------------------------------------------
sleep 600 &
tether_owner=$!
SHIM_OWNER=$tether_owner mc_run fleet-streamjson.sh launch mc-alpha-tether-one tether \
  --prompt-file "$tmp/brief.md" --profile tower -- --resume 0b6f0c1e-1111-4222-8333-444455556666
expect_rc "a resumed shim launches" 0
tdir="$fleet/streamjson/mc-alpha-tether-one"
tsup=$(head -n 1 "$tdir/supervisor.pid" 2>/dev/null)
kill "$tether_owner" 2>/dev/null || :
wait "$tether_owner" 2>/dev/null
tether_owner=''
pf_i=0
while [ "$pf_i" -lt 100 ] && [ -n "$tsup" ] && kill -0 "$tsup" 2>/dev/null; do
  sleep 0.1
  pf_i=$((pf_i + 1))
done
if [ -z "$tsup" ]; then
  fail "the tethered launch recorded no supervisor"
elif kill -0 "$tsup" 2>/dev/null; then
  fail "the supervisor of a resumed shim outlived the process that owns the shim"
else
  ok "a resumed shim and its supervisor end with the shim's owner"
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "ALL mc-usage tests passed"
