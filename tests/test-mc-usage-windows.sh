#!/bin/bash
# Tests for scripts/mc-usage.sh — a window the account does not have: a hold
# the earlier account left ends once the newest frame since it began leaves
# the window out, a reading from before a release holds nothing again, and a
# newest frame reading neither window keeps a row to its stated reset.
#
# The fixture is tests/lib/mc-usage-fixture.sh, over
# tests/lib/mission-control-fixture.sh, on the hold thresholds
# config/defaults.yml ships.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-usage-windows.sh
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

# shellcheck source=tests/lib/mc-usage-fixture.sh
. "$here/lib/mc-usage-fixture.sh"

# Every case runs after the fixture's weekly reset, on a clock of its own.
after=$((week_at + 1))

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

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "ALL mc-usage-windows tests passed"
