#!/bin/bash
# Tests for scripts/claude-frames.sh, the `claude-frames` evidence kind
# (quota-handling REQ-E1.3, REQ-E1.4, REQ-E1.5, REQ-B1.4), and the account-wide
# label it carries into scripts/fleet-stats.sh render and a claude hold's push.
#
# Covered:
#   - persist keeps a worker's newest rate-limit frame, per window, and refuses
#     a line that is not one, a window out of range, and a planted symlink;
#   - a window reading whose reset has passed is ignored (a dead worker's),
#     and each window independently takes the furthest-future reset, of the
#     frames received after --since when read is given one;
#   - clearance is granted only when every governed window has a reading
#     received after the hold began and below its lowest-rung descend
#     threshold, or is left out by the newest post-hold frame (an account
#     without it, or with no limits at all), and refused when either window is
#     above it or lacks a post-hold reading, when the newest post-hold frame
#     reads neither window, or when only a stated reset time has passed;
#   - a fleet with no frame (a subagent-only or headless fleet) and frames
#     whose readings are all stale report unmeasured, never cleared;
#   - forged frame files (a future receipt, a torn line, a link) are skipped;
#   - the usage gate's cached signal is unchanged by any frame;
#   - the read, fleet-stats.sh render, and a claude hold's push each carry the
#     account-wide label.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-claude-frames.sh
set -eu
# The usage gate reads the status-line mirror when present; a fixture never
# reads the host's real one.
export PLANWRIGHT_USAGE_MIRROR=""
LC_ALL=C
export LC_ALL
unset CDPATH
PLANWRIGHT_SECRET_SCREEN_TOOL=none
export PLANWRIGHT_SECRET_SCREEN_TOOL

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
CF="$repo_root/scripts/claude-frames.sh"
QH="$repo_root/scripts/quota-hold.sh"
FSTATS="$repo_root/scripts/fleet-stats.sh"
GATE="$repo_root/scripts/fleet-usage-gate.sh"
TAB=$(printf '\t')

fail() {
  echo "FAIL: $1" >&2
  exit 1
}
pass() {
  echo "ok: $1"
}

[ -x "$CF" ] || fail "scripts/claude-frames.sh missing or not executable"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

core_cfg="$tmp/core-defaults.yml"
repo="$tmp/repo"
adopter_root="$tmp/adopter"
mkdir -p "$repo/.claude" "$adopter_root"
GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git init -q "$repo"
cat >"$core_cfg" <<'EOF'
notification_channel: push
quota_ledger_retention_days: 90
fleet_usage_read_cadence_seconds: 300
fleet_usage_signal_ttl_seconds: 900
fleet_usage_session_downshift: 50
fleet_usage_session_reduce_concurrency: 70
fleet_usage_session_defer_heavy: 85
fleet_usage_weekly_downshift: 60
fleet_usage_weekly_reduce_concurrency: 75
fleet_usage_weekly_defer_heavy: 85
fleet_usage_weekly_defer_all: 95
EOF
local_cfg="$tmp/local.yml"
: >"$local_cfg"

home=""
new_home() {
  home="$tmp/home-$1"
  fleet_home_pin "$home" || fail "cannot pin the fleet home for $1"
}

cfenv() {
  PLANWRIGHT_CONFIG_DEFAULTS="$core_cfg" \
    PLANWRIGHT_ADOPTER_OVERLAY="$adopter_root" \
    PLANWRIGHT_REPO_ROOT="$repo" \
    PLANWRIGHT_LOCAL_CONFIG="$local_cfg" \
    "$@"
}
cf() { cfenv /bin/sh "$CF" "$@"; }

NOW=1800000000
HOUR=3600

# frame <session-util> <session-reset> <weekly-util> <weekly-reset>: one
# rate_limit_event line in the shape the CLI emits, the overage window
# included so a key-prefix match would read the wrong window. A window given
# as `- -` is left out of the frame, as the CLI leaves out a window it does not
# report.
frame() {
  f_s="" f_w=""
  { [ "$1" = - ] && [ "$2" = - ]; } || f_s=$(printf '"five_hour":{"utilization":%s,"resetsAt":%s},' "$1" "$2")
  { [ "$3" = - ] && [ "$4" = - ]; } || f_w=$(printf '"seven_day":{"utilization":%s,"resetsAt":%s},' "$3" "$4")
  printf '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":%s,"rateLimitType":"five_hour","unifiedWindows":{%s%s"seven_day_overage_included":{"utilization":0.99,"resetsAt":%s}}},"uuid":"u","session_id":"s"}\n' \
    "$((NOW + HOUR))" "$f_s" "$f_w" "$((NOW + 86400))"
}

# put <worker> <received> <frame args...>: persist a frame for a worker.
put() {
  p_w=$1
  p_t=$2
  shift 2
  mkdir -p "$home/fleet/streamjson/$p_w"
  frame "$@" | cf persist --dir "$home/fleet/streamjson/$p_w" --now "$p_t" \
    || fail "persist for $p_w exited non-zero"
}

win() { printf '%s\n' "$1" | awk -F "$TAB" -v w="$2" '$1 == "window" && $2 == w'; }
verdict() { printf '%s\n' "$1" | awk -F "$TAB" '$1 == "verdict" { print $2 }'; }

# --- 1. persist -------------------------------------------------------------
new_home persist
w="$home/fleet/streamjson/w1"
mkdir -p "$w"
frame 0.31 $((NOW + HOUR)) 0.53 $((NOW + 5 * 86400)) | cf persist --dir "$w" --now "$NOW" \
  || fail "persist: a well-formed frame was refused"
[ "$(cat "$w/ratelimit")" = "frame${TAB}${NOW}${TAB}0.31${TAB}$((NOW + HOUR))${TAB}0.53${TAB}$((NOW + 5 * 86400))${TAB}end" ] \
  || fail "persist: the stored frame is not the five-hour and seven-day readings: $(cat "$w/ratelimit")"
frame 0.4 $((NOW + HOUR)) 0.6 $((NOW + 5 * 86400)) | cf persist --dir "$w" --now $((NOW + 60)) \
  || fail "persist: a newer frame was refused"
grep -q "^frame${TAB}$((NOW + 60))${TAB}0.4${TAB}" "$w/ratelimit" || fail "persist: the newer frame did not replace the older"
[ "$(wc -l <"$w/ratelimit" | tr -d ' ')" = 1 ] || fail "persist: the store keeps more than the newest frame"
pass "persist keeps the newest frame's session and weekly readings"

before=$(cat "$w/ratelimit")
for bad in '{"type":"result","subtype":"success"}' \
  '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}' \
  "$(frame -1.5 $((NOW + HOUR)) -0.1 $((NOW + HOUR)))" \
  "$(frame 1e3 $((NOW + HOUR)) 0.2 1234567890123456)" \
  "$(frame 0.2 abc 0.2 '"x"')"; do
  rc=0
  printf '%s\n' "$bad" | cf persist --dir "$w" --now $((NOW + 120)) 2>/dev/null || rc=$?
  [ "$rc" = 1 ] || fail "persist: an unusable line exited $rc, not 1: $bad"
  [ "$(cat "$w/ratelimit")" = "$before" ] || fail "persist: an unusable line replaced the stored frame: $bad"
done
# One window in range and one out keeps the good one only.
frame 0.2 $((NOW + HOUR)) -0.5 $((NOW + HOUR)) | cf persist --dir "$w" --now $((NOW + 180)) \
  || fail "persist: a frame with one usable window was refused"
[ "$(cat "$w/ratelimit")" = "frame${TAB}$((NOW + 180))${TAB}0.2${TAB}$((NOW + HOUR))${TAB}-${TAB}-${TAB}end" ] \
  || fail "persist: the out-of-range window was not dropped: $(cat "$w/ratelimit")"
pass "persist refuses lines that carry no usable reading and drops a window out of range"

# Whole-number utilizations are what the CLI sends at the extremes, 1 being
# the limited case.
frame 0 $((NOW + HOUR)) 1 $((NOW + 86400)) | cf persist --dir "$w" --now $((NOW + 240)) \
  || fail "persist: whole-number utilizations were refused"
[ "$(cat "$w/ratelimit")" = "frame${TAB}$((NOW + 240))${TAB}0${TAB}$((NOW + HOUR))${TAB}1${TAB}$((NOW + 86400))${TAB}end" ] \
  || fail "persist: whole-number utilizations were not stored: $(cat "$w/ratelimit")"
# The window keys are read inside unifiedWindows only, and by their exact
# name: a decoy before the object and the overage window ahead of seven_day.
printf '%s\n' "{\"type\":\"rate_limit_event\",\"decoy\":{\"five_hour\":{\"utilization\":0.99,\"resetsAt\":$((NOW + HOUR))}},\"rate_limit_info\":{\"unifiedWindows\":{\"seven_day_overage_included\":{\"utilization\":0.98,\"resetsAt\":$((NOW + 86400))},\"five_hour\":{\"utilization\":0.11,\"resetsAt\":$((NOW + HOUR))},\"seven_day\":{\"utilization\":0.22,\"resetsAt\":$((NOW + 86400))}}}}" \
  | cf persist --dir "$w" --now $((NOW + 300)) || fail "persist: the reordered frame was refused"
[ "$(cat "$w/ratelimit")" = "frame${TAB}$((NOW + 300))${TAB}0.11${TAB}$((NOW + HOUR))${TAB}0.22${TAB}$((NOW + 86400))${TAB}end" ] \
  || fail "persist: a decoy or the overage window was read as a window: $(cat "$w/ratelimit")"
frame - - 0.3 $((NOW + 86400)) | cf persist --dir "$w" --now $((NOW + 360)) \
  || fail "persist: a frame without a five-hour window was refused"
[ "$(cat "$w/ratelimit")" = "frame${TAB}$((NOW + 360))${TAB}absent${TAB}absent${TAB}0.3${TAB}$((NOW + 86400))${TAB}end" ] \
  || fail "persist: a window the frame left out was not stored as absent: $(cat "$w/ratelimit")"
pass "persist stores whole-number readings and reads windows by exact name inside unifiedWindows"

# A window over its limit, five-hour or weekly, reads above 1: it is stored at
# the limit, 1 with its reset, so it reads as the exhausted window it is and
# ages out with its reset, never as no reading.
frame 1.17 $((NOW + HOUR)) 0.3 $((NOW + 86400)) | cf persist --dir "$w" --now $((NOW + 420)) \
  || fail "persist: a frame with a five-hour window over its limit was refused"
[ "$(cat "$w/ratelimit")" = "frame${TAB}$((NOW + 420))${TAB}1${TAB}$((NOW + HOUR))${TAB}0.3${TAB}$((NOW + 86400))${TAB}end" ] \
  || fail "persist: a five-hour window over its limit was not stored at the limit: $(cat "$w/ratelimit")"
frame 0.3 $((NOW + HOUR)) 1.05 $((NOW + 86400)) | cf persist --dir "$w" --now $((NOW + 425)) \
  || fail "persist: a frame with a weekly window over its limit was refused"
[ "$(cut -f5,6 "$w/ratelimit")" = "1${TAB}$((NOW + 86400))" ] \
  || fail "persist: a weekly window over its limit was not stored at the limit: $(cat "$w/ratelimit")"
# A window the frame carries out of grammar otherwise is unknown (`-`).
frame 1e3 $((NOW + HOUR)) 0.3 $((NOW + 86400)) | cf persist --dir "$w" --now $((NOW + 430)) \
  || fail "persist: a frame with an unreadable five-hour utilization was refused"
[ "$(cat "$w/ratelimit")" = "frame${TAB}$((NOW + 430))${TAB}-${TAB}-${TAB}0.3${TAB}$((NOW + 86400))${TAB}end" ] \
  || fail "persist: an unreadable five-hour utilization was stored as other than unknown: $(cat "$w/ratelimit")"
# A five-hour key present in a shape the parser does not read is unknown too:
# reading it as absent would clear a hold on a window that may be exhausted.
for odd in '"five_hour":null,' "\"five_hour\": {\"utilization\":0.99,\"resetsAt\":$((NOW + HOUR))},"; do
  printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{%s"seven_day":{"utilization":0.3,"resetsAt":%s}}}}\n' "$odd" "$((NOW + 86400))" \
    | cf persist --dir "$w" --now $((NOW + 450)) || fail "persist: a frame with an unreadable five-hour window was refused: $odd"
  [ "$(cat "$w/ratelimit")" = "frame${TAB}$((NOW + 450))${TAB}-${TAB}-${TAB}0.3${TAB}$((NOW + 86400))${TAB}end" ] \
    || fail "persist: an unreadable five-hour window was stored as other than unknown ($odd): $(cat "$w/ratelimit")"
done
# A key that may be five_hour renamed makes a left-out five-hour window
# unknown, never absent.
for odd in "\"five_hour_v2\":{\"utilization\":0.99,\"resetsAt\":$((NOW + HOUR))}," '"session_window":null,'; do
  printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{%s"seven_day":{"utilization":0.3,"resetsAt":%s}}}}\n' "$odd" "$((NOW + 86400))" \
    | cf persist --dir "$w" --now $((NOW + 460)) || fail "persist: a frame with an unknown window key was refused: $odd"
  [ "$(cat "$w/ratelimit")" = "frame${TAB}$((NOW + 460))${TAB}-${TAB}-${TAB}0.3${TAB}$((NOW + 86400))${TAB}end" ] \
    || fail "persist: a frame with an unknown window key stored the five-hour window as other than unknown ($odd): $(cat "$w/ratelimit")"
done
# A key inside a window's object, or a brace inside a string, is not a window.
printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":0.3,"resetsAt":%s,"status":"a}b","extra":{"x":1}}}}}\n' "$((NOW + 86400))" \
  | cf persist --dir "$w" --now $((NOW + 470)) || fail "persist: a seven-day-only frame with nested keys was refused"
[ "$(cut -f3,4 "$w/ratelimit")" = "absent${TAB}absent" ] \
  || fail "persist: a nested key or a brace in a string made the five-hour window other than absent: $(cat "$w/ratelimit")"
# A brace or an escaped quote inside a string never hides a window after it,
# and a key spaced from its colon is still a key: each would otherwise read a
# carried window as left out.
for odd in '"status":"}}"' '"note":"x\"y}"'; do
  printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":0.3,"resetsAt":%s,%s},"five_hour_v2":{"utilization":0.99,"resetsAt":%s}}}}\n' "$((NOW + 86400))" "$odd" "$((NOW + HOUR))" \
    | cf persist --dir "$w" --now $((NOW + 472)) || fail "persist: a frame with a string holding a brace was refused: $odd"
  [ "$(cut -f3,4 "$w/ratelimit")" = "-${TAB}-" ] \
    || fail "persist: a string holding a brace hid a renamed five-hour window ($odd): $(cat "$w/ratelimit")"
done
printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":0.3,"resetsAt":%s,"note":"}"},"five_hour":{"utilization":0.99,"resetsAt":%s}}}}\n' "$((NOW + 86400))" "$((NOW + HOUR))" \
  | cf persist --dir "$w" --now $((NOW + 474)) || fail "persist: a frame with a brace in a string before five_hour was refused"
[ "$(cut -f3,4 "$w/ratelimit")" = "0.99${TAB}$((NOW + HOUR))" ] \
  || fail "persist: a brace in a string hid the five-hour window: $(cat "$w/ratelimit")"
printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour_v2" :{"utilization":0.99,"resetsAt":%s},"seven_day":{"utilization":0.3,"resetsAt":%s}}}}\n' "$((NOW + HOUR))" "$((NOW + 86400))" \
  | cf persist --dir "$w" --now $((NOW + 476)) || fail "persist: a frame with a spaced window key was refused"
[ "$(cut -f3,4 "$w/ratelimit")" = "-${TAB}-" ] \
  || fail "persist: a window key spaced from its colon read the five-hour window as other than unknown: $(cat "$w/ratelimit")"
printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":0.3,"resetsAt":%s},"five_hour_v2"\r:{"utilization":0.99,"resetsAt":%s}}}}\n' "$((NOW + 86400))" "$((NOW + HOUR))" \
  | cf persist --dir "$w" --now $((NOW + 477)) || fail "persist: a frame with a window key before a carriage return was refused"
[ "$(cut -f3,4 "$w/ratelimit")" = "-${TAB}-" ] \
  || fail "persist: a carriage return before a window key's colon read the five-hour window as other than unknown: $(cat "$w/ratelimit")"
# An over-limit reading longer than the stored grammar is unknown, not the limit.
frame 1.500000000000000001 $((NOW + HOUR)) 0.3 $((NOW + 86400)) | cf persist --dir "$w" --now $((NOW + 478)) \
  || fail "persist: a frame with an overlong over-limit reading was refused"
[ "$(cut -f3,4 "$w/ratelimit")" = "-${TAB}-" ] \
  || fail "persist: an overlong over-limit reading was stored as other than unknown: $(cat "$w/ratelimit")"
# A window left out is absent whatever other windows the frame carries, unless
# another key may be it renamed (for the weekly, the overage one included),
# and a frame with no limits at all is stored, both windows absent. A frame
# leaving a window out with no reading (beside an unreadable or renamed one)
# is stored all unknown: it is the worker's newest frame, and an older one
# showing no limits must not stand in for it.
for half in "$(frame - - - -)" "$(frame - - 1e3 $((NOW + 86400)))" \
  '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":null}}}' \
  '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"session_window":null,"weekly":null}}}' \
  '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"weekly":{"utilization":0.97,"resetsAt":1}}}}' \
  "$(printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":"x","resetsAt":%s}}}}' "$((NOW + 86400))")"; do
  printf '%s\n' "$half" | cf persist --dir "$w" --now $((NOW + 480)) \
    || fail "persist: a frame with no reading but its windows object was refused: $half"
  [ "$(cat "$w/ratelimit")" = "frame${TAB}$((NOW + 480))${TAB}-${TAB}-${TAB}-${TAB}-${TAB}end" ] \
    || fail "persist: a frame with no reading was not stored all unknown ($half): $(cat "$w/ratelimit")"
done
printf '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{}}}\n' \
  | cf persist --dir "$w" --now $((NOW + 560)) || fail "persist: a frame with no limits at all was refused"
[ "$(cat "$w/ratelimit")" = "frame${TAB}$((NOW + 560))${TAB}absent${TAB}absent${TAB}absent${TAB}absent${TAB}end" ] \
  || fail "persist: a frame with no limits at all was not stored with both windows absent: $(cat "$w/ratelimit")"
printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day_opus":{"utilization":0.2,"resetsAt":%s},"seven_day":{"utilization":0.3,"resetsAt":%s}}}}\n' "$((NOW + 86400))" "$((NOW + 86400))" \
  | cf persist --dir "$w" --now $((NOW + 570)) || fail "persist: a frame with another weekly window was refused"
[ "$(cut -f3-6 "$w/ratelimit")" = "absent${TAB}absent${TAB}0.3${TAB}$((NOW + 86400))" ] \
  || fail "persist: another weekly window kept the five-hour window from reading absent: $(cat "$w/ratelimit")"
printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.2,"resetsAt":%s}}}}\n' "$((NOW + HOUR))" \
  | cf persist --dir "$w" --now $((NOW + 580)) || fail "persist: a frame with only the five-hour window was refused"
[ "$(cut -f3-6 "$w/ratelimit")" = "0.2${TAB}$((NOW + HOUR))${TAB}absent${TAB}absent" ] \
  || fail "persist: a frame with only the five-hour window did not store the weekly absent: $(cat "$w/ratelimit")"
for odd in '"seven_day_v2":{"utilization":0.9,"resetsAt":1}' '"weekly":null' '"Seven-Day":null' '"7d":null' '"day":null'; do
  printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.2,"resetsAt":%s},%s}}}\n' "$((NOW + HOUR))" "$odd" \
    | cf persist --dir "$w" --now $((NOW + 590)) || fail "persist: a frame with a renamed weekly key was refused: $odd"
  [ "$(cut -f5,6 "$w/ratelimit")" = "-${TAB}-" ] \
    || fail "persist: a renamed weekly key read the weekly window as other than unknown ($odd): $(cat "$w/ratelimit")"
done
for odd in '"FiveHour":null' '"5h":null' '"hourly":null' '"five_h":null'; do
  printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":0.3,"resetsAt":%s},%s}}}\n' "$((NOW + 86400))" "$odd" \
    | cf persist --dir "$w" --now $((NOW + 595)) || fail "persist: a frame with a renamed five-hour key was refused: $odd"
  [ "$(cut -f3,4 "$w/ratelimit")" = "-${TAB}-" ] \
    || fail "persist: a renamed five-hour key read the five-hour window as other than unknown ($odd): $(cat "$w/ratelimit")"
done
# No unifiedWindows object at all is no reading: a renamed object must never
# read as an account with no limits.
before=$(cat "$w/ratelimit")
for bad in '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}' \
  '{"type":"rate_limit_event","rate_limit_info":{"unified_windows":{}}}'; do
  rc=0
  printf '%s\n' "$bad" | cf persist --dir "$w" --now $((NOW + 600)) || rc=$?
  [ "$rc" = 1 ] || fail "persist: a frame with no unifiedWindows object exited $rc, not 1: $bad"
  [ "$(cat "$w/ratelimit")" = "$before" ] || fail "persist: a frame with no unifiedWindows object replaced the stored frame: $bad"
done
rc=0
frame 1e3 $((NOW + HOUR)) 1e3 $((NOW + 86400)) | cf persist --dir "$w" --now $((NOW + 610)) || rc=$?
[ "$rc" = 1 ] || fail "persist: a frame carrying both windows unreadable exited $rc, not 1"
[ "$(cat "$w/ratelimit")" = "$before" ] || fail "persist: a frame carrying both windows unreadable replaced the stored frame"
pass "a window the frame leaves out is absent unless a key may be it renamed, one out of grammar unknown, and a frame leaving one out with no reading is stored all unknown"

# The link's target is a real directory, so only the link check can refuse it.
mkdir -p "$tmp/elsewhere"
ln -s "$tmp/elsewhere" "$home/fleet/streamjson/w2"
mkdir -p "$home/fleet/streamjson/w3"
ln -s "$tmp/planted" "$home/fleet/streamjson/w3/ratelimit"
rc=0
frame 0.1 $((NOW + HOUR)) 0.1 $((NOW + HOUR)) | cf persist --dir "$home/fleet/streamjson/w3" --now "$NOW" 2>/dev/null || rc=$?
[ "$rc" = 6 ] || fail "persist: a symlinked frame file was not refused (exit $rc)"
[ ! -e "$tmp/planted" ] || fail "persist: wrote through a planted symlink"
rc=0
frame 0.1 $((NOW + HOUR)) 0.1 $((NOW + HOUR)) | cf persist --dir "$home/fleet/streamjson/w2" --now "$NOW" 2>/dev/null || rc=$?
[ "$rc" = 6 ] || fail "persist: a symlinked worker directory was not refused (exit $rc)"
[ -z "$(ls -A "$tmp/elsewhere")" ] || fail "persist: wrote through a symlinked worker directory"
rc=0
cf persist --dir "$home/fleet/streamjson/w1" --now nope </dev/null 2>/dev/null || rc=$?
[ "$rc" = 2 ] || fail "persist: a malformed --now exited $rc, not 2"
pass "persist refuses a planted symlink and a malformed argument"

# --- 2. Staleness and the furthest-future reading ---------------------------
new_home stale
# A dead worker's reading from the previous session window: its session reset
# has passed, so it is ignored even though it is the only low one.
put dead $((NOW - 7200)) 0.05 $((NOW - 60)) 0.10 $((NOW + 3 * 86400))
put live $((NOW - 600)) 0.70 $((NOW + HOUR)) 0.20 $((NOW + 2 * 86400))
out=$(cf read --now "$NOW") || fail "read exited non-zero"
win "$out" session | grep -q "^window${TAB}session${TAB}70${TAB}$((NOW + HOUR))${TAB}$((NOW - 600))${TAB}50${TAB}above$" \
  || fail "staleness: the past-reset session reading was not ignored: $out"
# The weekly window takes the dead worker's reading: its reset is further out.
win "$out" weekly | grep -q "^window${TAB}weekly${TAB}10${TAB}$((NOW + 3 * 86400))${TAB}$((NOW - 7200))${TAB}60${TAB}below$" \
  || fail "furthest-future: the weekly window did not take the furthest reset: $out"
pass "a past-reset reading is ignored, and each window takes its furthest-future reset"

# With no live reading to outrank it, a dead worker's past-reset reading
# leaves its window unmeasured rather than standing in for one.
new_home stale-alone
put dead $((NOW - 7200)) 0.05 $((NOW - 60)) 0.10 $((NOW + 3 * 86400))
out=$(cf read --now "$NOW") || fail "read (stale alone) exited non-zero"
win "$out" session | grep -q "^window${TAB}session${TAB}-${TAB}-${TAB}-${TAB}50${TAB}unmeasured$" \
  || fail "staleness: a lone past-reset session reading was used: $out"
# A window whose reset is this second has reset: its reading is spent.
new_home stale-now
put edge $((NOW - 60)) 0.05 "$NOW" 0.10 $((NOW + 86400))
out=$(cf read --now "$NOW") || fail "read (reset now) exited non-zero"
win "$out" session | grep -q "^window${TAB}session${TAB}-${TAB}-${TAB}-${TAB}50${TAB}unmeasured$" \
  || fail "staleness: a reading whose reset is now was used: $out"
pass "a lone past-reset reading, or one resetting this second, leaves its window unmeasured"

# A reset further out than the throttle's ceiling is not a reading.
new_home ceiling
put far $((NOW - 60)) 0.10 $((NOW + 30 * 86400)) 0.10 $((NOW + 30 * 86400))
out=$(cf read --now "$NOW") || fail "read (ceiling) exited non-zero"
[ "$(verdict "$out")" = unmeasured ] || fail "ceiling: a beyond-ceiling reading was used: $out"
pass "a reset beyond the throttle's ceiling is no reading"

# --- 3. Clearance -----------------------------------------------------------
SINCE=$((NOW - 1800))
new_home clear
put a $((NOW - 3600)) 0.90 $((NOW + HOUR)) 0.90 $((NOW + 2 * 86400))
put b $((NOW - 60)) 0.10 $((NOW + HOUR)) 0.20 $((NOW + 2 * 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 0 ] || fail "clearance: two post-hold readings below threshold exited $rc: $out"
[ "$(verdict "$out")" = cleared ] || fail "clearance: verdict is not cleared: $out"
pass "clearance granted when both windows have post-hold readings below threshold"

new_home weekly-high
put a $((NOW - 60)) 0.10 $((NOW + HOUR)) 0.65 $((NOW + 2 * 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a weekly window above threshold exited $rc, not 1"
[ "$(verdict "$out")" = held ] || fail "clearance: verdict with the weekly window high is not held: $out"
win "$out" weekly | grep -q "${TAB}above$" || fail "clearance: the weekly window is not reported above: $out"
pass "clearance refused when the session is low but the weekly is not"

new_home session-prehold
# The session reading with the furthest reset arrived before the hold; the
# post-hold frame carries a five-hour utilization the parser cannot read, so
# only the weekly window has a post-hold reading.
put early $((NOW - 3600)) 0.10 $((NOW + 2 * HOUR)) 0.10 $((NOW + 86400))
put late $((NOW - 60)) 1e3 $((NOW + 2 * HOUR)) 0.10 $((NOW + 2 * 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a session window without a post-hold reading exited $rc, not 1: $out"
win "$out" session | grep -q "${TAB}pre-hold$" || fail "clearance: the session window is not reported pre-hold: $out"
win "$out" weekly | grep -q "${TAB}below$" || fail "clearance: the weekly window is not reported below: $out"
pass "clearance refused when only the weekly window has a post-hold reading"

new_home reset-only
# The hold's stated reset has passed and every reading predates the hold.
put old $((NOW - 7200)) 0.01 $((NOW + HOUR)) 0.01 $((NOW + 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: readings from before the hold cleared it (exit $rc): $out"
pass "clearance refused on pre-hold readings alone, however low"

new_home same-second
# A reading received in the second the hold began does not postdate it.
put a "$SINCE" 0.01 $((NOW + HOUR)) 0.01 $((NOW + 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a reading received at the hold's start cleared it: $out"
win "$out" session | grep -q "${TAB}pre-hold$" || fail "clearance: a reading at the hold's start is not pre-hold: $out"
pass "clearance refused on a reading received in the hold's first second"

# An account with no five-hour window (only the weekly limit): its frames
# leave the window out, so a five-hour reading from before the hold, an
# earlier account's over its limit, holds nothing once a frame received after
# the hold shows the window absent. The weekly window still governs.
new_home no-five-hour
put old $((NOW - 3600)) 0.95 $((NOW + 2 * HOUR)) 0.10 $((NOW + 86400))
put new $((NOW - 60)) - - 0.10 $((NOW + 2 * 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 0 ] || fail "clearance: a stale five-hour reading held an account with no five-hour window (exit $rc): $out"
win "$out" session | grep -q "${TAB}absent$" || fail "clearance: the session window is not reported absent: $out"
[ "$(verdict "$out")" = cleared ] || fail "clearance: the verdict with no five-hour window is not cleared: $out"
put new $((NOW - 60)) - - 0.65 $((NOW + 2 * 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a weekly window above threshold cleared with no five-hour window: $out"
win "$out" weekly | grep -q "${TAB}above$" || fail "clearance: the weekly window is not reported above: $out"
# Only the newest post-hold frame says whether the account has the window: a
# later one carrying it governs again.
put new $((NOW - 120)) - - 0.10 $((NOW + 2 * 86400))
put newer $((NOW - 60)) 0.95 $((NOW + 2 * HOUR)) 0.10 $((NOW + 2 * 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a later frame carrying the five-hour window over threshold cleared: $out"
win "$out" session | grep -q "${TAB}above$" || fail "clearance: the later five-hour reading is not reported above: $out"
# A post-hold five-hour reading over its limit holds the window exhausted
# until its reset, whatever a newer frame without the window says.
new_home no-five-hour-over-limit
put old $((NOW - 120)) 1.17 $((NOW + 2 * HOUR)) 0.10 $((NOW + 86400))
put new $((NOW - 60)) - - 0.10 $((NOW + 2 * 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a newer frame without the window overrode a post-hold reading over the limit: $out"
win "$out" session | grep -q "${TAB}100${TAB}.*${TAB}above$" || fail "clearance: the over-limit reading is not reported above at 100: $out"
rc=0
out=$(cf clearance --since "$SINCE" --now $((NOW + 2 * HOUR))) || rc=$?
[ "$rc" = 0 ] || fail "clearance: a post-hold reading over the limit held past its reset: $out"
# A renamed five-hour key keeps the hold: the window reads unknown, not absent.
new_home renamed-five-hour
put old $((NOW - 3600)) 0.95 $((NOW + 2 * HOUR)) 0.10 $((NOW + 86400))
mkdir -p "$home/fleet/streamjson/renamed"
printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour_v2":{"utilization":0.1,"resetsAt":%s},"seven_day":{"utilization":0.1,"resetsAt":%s}}}}\n' "$((NOW + 2 * HOUR))" "$((NOW + 2 * 86400))" \
  | cf persist --dir "$home/fleet/streamjson/renamed" --now $((NOW - 60)) || fail "persist: the renamed-key frame was refused"
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a frame with a renamed five-hour key cleared the hold: $out"
win "$out" session | grep -q "${TAB}absent$" && fail "clearance: a renamed five-hour key read as absent: $out"
# A frame from before the hold leaving the window out is no evidence.
new_home no-five-hour-prehold
put old $((NOW - 3600)) - - 0.10 $((NOW + 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a pre-hold frame without the five-hour window cleared: $out"
# A post-hold reading at or over the threshold, from a worker still on an
# account with the window, holds until it resets, whatever a newer frame says.
new_home no-five-hour-hot
put old $((NOW - 120)) 0.95 $((NOW + 2 * HOUR)) 0.10 $((NOW + 86400))
put new $((NOW - 60)) - - 0.10 $((NOW + 2 * 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a newer frame without the window overrode a post-hold reading over threshold: $out"
rc=0
out=$(cf clearance --since "$SINCE" --now $((NOW + 2 * HOUR))) || rc=$?
[ "$rc" = 0 ] || fail "clearance: a post-hold reading over threshold held past its reset: $out"
# A same-second tie in receipt goes to the frame carrying the window, in
# either listing order: the worker directories are made in both orders, as a
# directory may list its entries in creation order.
for first in absent carrying; do
  new_home "no-five-hour-tie-$first"
  for w in "$first" absent carrying; do
    [ -d "$home/fleet/streamjson/$w" ] && continue
    if [ "$w" = absent ]; then
      put absent $((NOW - 60)) - - 0.10 $((NOW + 86400))
    else
      put carrying $((NOW - 60)) 0.10 $((NOW + 2 * HOUR)) 0.10 $((NOW + 86400))
    fi
  done
  out=$(cf clearance --since "$SINCE" --now "$NOW") || :
  win "$out" session | grep -q "${TAB}below$" || fail "clearance: a same-second frame without the window won the tie ($first made first): $out"
done
# The read verb never reports absent: it shows the last reading it has.
new_home no-five-hour-read
put x $((NOW - 120)) 0.70 $((NOW + HOUR)) 0.20 $((NOW + 86400))
put y $((NOW - 60)) - - 0.20 $((NOW + 86400))
out=$(cf read --now "$NOW") || fail "read with a frame without the window exited non-zero"
win "$out" session | grep -q "^window${TAB}session${TAB}70${TAB}.*${TAB}above$" || fail "read: the session reading was hidden by a frame without the window: $out"
[ "$(verdict "$out")" = measured ] || fail "read: the verdict is not measured: $out"
# An absent session window with no weekly reading is held, not unmeasured.
new_home no-five-hour-no-weekly
put n $((NOW - 60)) - - 0.10 $((NOW - 60))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: an absent session window cleared with no weekly reading: $out"
[ "$(verdict "$out")" = held ] || fail "clearance: an absent session window with no weekly reading is not held: $out"
# A stored pair half absent is out of grammar, and its frame is skipped.
new_home half-absent
mkdir -p "$home/fleet/streamjson/h"
printf 'frame\t%s\tabsent\t%s\t0.1\t%s\tend\n' $((NOW - 60)) $((NOW + HOUR)) $((NOW + 86400)) >"$home/fleet/streamjson/h/ratelimit"
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$(verdict "$out")" = unmeasured ] || fail "clearance: a half-absent stored pair was read: $out"
pass "an account with no five-hour window clears on its weekly window alone, shown by the newest post-hold frame"

# stored <worker> <received> <s-util> <s-reset> <w-util> <w-reset>: a stored
# frame written as persist leaves it, for a window shape the frame helper
# cannot give (the overage window it always carries keeps a left-out weekly
# window unknown).
stored() {
  mkdir -p "$home/fleet/streamjson/$1"
  printf 'frame\t%s\t%s\t%s\t%s\t%s\tend\n' "$2" "$3" "$4" "$5" "$6" >"$home/fleet/streamjson/$1/ratelimit"
}
# An account with no limits at all leaves both windows out: once the newest
# post-hold frame shows that, earlier readings of either hold nothing, unless
# a post-hold reading of that window is at or over its threshold and not yet
# reset.
new_home no-limits
put old $((NOW - 3600)) 0.95 $((NOW + 2 * HOUR)) 0.95 $((NOW + 86400))
stored new $((NOW - 60)) absent absent absent absent
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 0 ] || fail "clearance: an account with no limits at all stayed held (exit $rc): $out"
win "$out" session | grep -q "${TAB}absent$" || fail "clearance: the session window with no limits is not reported absent: $out"
win "$out" weekly | grep -q "${TAB}absent$" || fail "clearance: the weekly window with no limits is not reported absent: $out"
[ "$(verdict "$out")" = cleared ] || fail "clearance: the verdict with no limits at all is not cleared: $out"
put hot $((NOW - 120)) 0.10 $((NOW + HOUR)) 0.95 $((NOW + 2 * HOUR))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a post-hold weekly reading over threshold did not keep the hold beside no limits: $out"
win "$out" weekly | grep -q "${TAB}above$" || fail "clearance: the hot weekly reading is not reported above: $out"
rc=0
out=$(cf clearance --since "$SINCE" --now $((NOW + 2 * HOUR))) || rc=$?
[ "$rc" = 0 ] || fail "clearance: a post-hold weekly reading over threshold held past its reset: $out"
# A post-hold weekly reading over its limit is the exhausted window, held
# until its reset beside a newer frame with no limits.
put hot $((NOW - 120)) 0.10 $((NOW + HOUR)) 1.05 $((NOW + 2 * HOUR))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a post-hold weekly reading over its limit did not keep the hold beside no limits: $out"
win "$out" weekly | grep -q "${TAB}absent$" && fail "clearance: a post-hold weekly reading over its limit let the window read absent: $out"
[ "$(cut -f5,6 "$home/fleet/streamjson/hot/ratelimit")" = "1${TAB}$((NOW + 2 * HOUR))" ] \
  || fail "persist: the over-limit weekly reading was not stored at the limit: $(cat "$home/fleet/streamjson/hot/ratelimit")"
# A pre-hold frame with no limits is no evidence.
new_home no-limits-prehold
put old $((NOW - 3600)) 0.95 $((NOW + 2 * HOUR)) 0.95 $((NOW + 86400))
stored new $((NOW - 1800)) absent absent absent absent
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a pre-hold frame with no limits cleared: $out"
# An account with no weekly window clears on its five-hour window alone.
new_home no-weekly
put old $((NOW - 3600)) 0.95 $((NOW + 2 * HOUR)) 0.95 $((NOW + 86400))
stored new $((NOW - 60)) 0.10 $((NOW + 3 * HOUR)) absent absent
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 0 ] || fail "clearance: an account with no weekly window stayed held (exit $rc): $out"
win "$out" weekly | grep -q "${TAB}absent$" || fail "clearance: the weekly window is not reported absent: $out"
# A same-second tie in receipt goes to the frame carrying the weekly window,
# whichever of two fixed names holds the one without it, so either listing
# order is met.
for absent_at in t1 t2; do
  new_home "no-weekly-tie-$absent_at"
  for nm in t1 t2; do
    if [ "$nm" = "$absent_at" ]; then
      stored "$nm" $((NOW - 60)) 0.10 $((NOW + HOUR)) absent absent
    else
      stored "$nm" $((NOW - 60)) 0.10 $((NOW + HOUR)) 0.10 $((NOW + 86400))
    fi
  done
  out=$(cf clearance --since "$SINCE" --now "$NOW") || :
  win "$out" weekly | grep -q "${TAB}below$" || fail "clearance: a same-second frame without the weekly window won the tie (held by $absent_at): $out"
done
# A frame with a renamed key, newer than one showing no limits, holds: it is
# stored all unknown, so neither window reads absent.
new_home renamed-after-no-limits
put old $((NOW - 3600)) 0.95 $((NOW + 2 * HOUR)) 0.95 $((NOW + 86400))
mkdir -p "$home/fleet/streamjson/a"
printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{}}}\n' \
  | cf persist --dir "$home/fleet/streamjson/a" --now $((NOW - 300)) || fail "persist: the no-limits frame was refused"
printf '{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"weekly":{"utilization":0.97,"resetsAt":%s}}}}\n' "$((NOW + HOUR))" \
  | cf persist --dir "$home/fleet/streamjson/a" --now $((NOW - 60)) || fail "persist: the renamed-key frame was refused"
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a renamed-key frame after one with no limits cleared: $out"
printf '%s\n' "$out" | grep -q "${TAB}absent$" && fail "clearance: a window read absent beside a newer renamed-key frame: $out"
# The newest post-hold frame stored all unknown holds whatever older readings
# show, so a malformed frame never releases by erasing its worker's reading;
# a newer readable frame from any worker governs again.
new_home unknown-newest
put b $((NOW - 300)) 0.10 $((NOW + HOUR)) 0.10 $((NOW + 86400))
stored a $((NOW - 60)) - - - -
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a newest post-hold frame with no reading cleared: $out"
[ "$(verdict "$out")" = held ] || fail "clearance: a newest post-hold frame with no reading is not held: $out"
printf '%s\n' "$out" | grep -q "^newest${TAB}unknown${TAB}$((NOW - 60))$" \
  || fail "clearance: a newest post-hold frame with no reading is not flagged: $out"
# A same-second tie in receipt goes to the frame with no reading, whichever of
# two fixed names holds it, so either listing order is met.
for unknown_at in t1 t2; do
  new_home "unknown-tie-$unknown_at"
  put b $((NOW - 300)) 0.10 $((NOW + HOUR)) 0.10 $((NOW + 86400))
  for nm in t1 t2; do
    if [ "$nm" = "$unknown_at" ]; then
      stored "$nm" $((NOW - 60)) - - - -
    else
      put "$nm" $((NOW - 60)) 0.10 $((NOW + HOUR)) 0.10 $((NOW + 86400))
    fi
  done
  rc=0
  out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
  [ "$rc" = 1 ] || fail "clearance: a same-second readable frame outweighed one with no reading (held by $unknown_at): $out"
  printf '%s\n' "$out" | grep -q "^newest${TAB}unknown${TAB}$((NOW - 60))$" \
    || fail "clearance: a same-second tie with a frame reading neither window is not flagged (held by $unknown_at): $out"
done
put t1 $((NOW - 30)) 0.10 $((NOW + HOUR)) 0.10 $((NOW + 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 0 ] || fail "clearance: a newer readable frame did not govern over an older one with no reading: $out"
# Only a frame reading neither window holds so: one with a window unknown and
# the other readable leaves that window to the other readings.
new_home half-unknown-newest
put b $((NOW - 300)) 0.10 $((NOW + HOUR)) 0.10 $((NOW + 86400))
stored a $((NOW - 60)) 0.10 $((NOW + HOUR)) - -
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 0 ] || fail "clearance: a newest frame with one window readable and one unknown held: $out"
printf '%s\n' "$out" | grep -q "^newest${TAB}" && fail "clearance: a newest frame with a reading was flagged unknown: $out"
# The read verb shows the last reading it has and never reports absent, even
# when the newest frame leaves both windows out.
new_home read-no-limits
put old $((NOW - 3600)) 0.10 $((NOW + 2 * HOUR)) 0.10 $((NOW + 86400))
stored new $((NOW - 60)) absent absent absent absent
out=$(cf read --now "$NOW") || fail "read beside a frame with no limits exited non-zero"
win "$out" session | grep -q "${TAB}absent$" && fail "read: reported the session window absent: $out"
win "$out" weekly | grep -q "${TAB}absent$" && fail "read: reported the weekly window absent: $out"
win "$out" weekly | grep -q "^window${TAB}weekly${TAB}10${TAB}" || fail "read: the older weekly reading was not shown: $out"
pass "an account with no limits at all, or no weekly window, clears once the newest post-hold frame shows it"

# read --since drops a frame received no later before taking a reading, so an
# older frame resetting later never hides a newer one.
new_home read-since
put old $((NOW - 300)) 0.20 $((NOW + 2 * HOUR)) 0.20 $((NOW + 2 * 86400))
put new $((NOW - 30)) 0.90 $((NOW + HOUR)) 0.90 $((NOW + 86400))
out=$(cf read --now "$NOW") || fail "read without --since exited non-zero"
win "$out" session | grep -q "^window${TAB}session${TAB}20${TAB}" || fail "read: without --since the later reset was not taken: $out"
out=$(cf read --since $((NOW - 100)) --now "$NOW") || fail "read --since exited non-zero"
win "$out" session | grep -q "^window${TAB}session${TAB}90${TAB}" || fail "read --since: an older frame resetting later hid the newer one: $out"
win "$out" weekly | grep -q "^window${TAB}weekly${TAB}90${TAB}" || fail "read --since: the weekly window took a frame before --since: $out"
out=$(cf read --since $((NOW - 30)) --now "$NOW") || fail "read --since at the newest receipt exited non-zero"
[ "$(verdict "$out")" = unmeasured ] || fail "read --since: a frame received at --since was taken: $out"
out=$(cf read --since $((NOW - 31)) --now "$NOW") || fail "read --since a second before the newest receipt exited non-zero"
win "$out" session | grep -q "^window${TAB}session${TAB}90${TAB}" || fail "read --since: a frame received after --since was dropped: $out"
for bad in x 1234567890123456; do
  rc=0
  cf read --since "$bad" --now "$NOW" >/dev/null 2>&1 || rc=$?
  [ "$rc" = 2 ] || fail "read --since $bad exited $rc, not 2"
done
rc=0
printf '%s\n' "$(frame 0.1 $((NOW + HOUR)) 0.1 $((NOW + 86400)))" | cf persist --dir "$home/fleet/streamjson/new" --since "$NOW" >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "persist accepted --since (exit $rc)"
pass "read --since takes a reading only from frames received after it"

new_home one-window
# Frames carrying only the session window leave the weekly with no reading.
put a $((NOW - 60)) 0.10 $((NOW + HOUR)) - -
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "clearance: a weekly window with no reading cleared: $out"
[ "$(verdict "$out")" = held ] || fail "clearance: one unmeasured window is not held: $out"
win "$out" weekly | grep -q "${TAB}unmeasured$" || fail "clearance: the weekly window is not reported unmeasured: $out"
pass "clearance refused when a window has no reading at all"

# A threshold the operator set: the session window's descend threshold is its
# downshift rung.
new_home knob
put a $((NOW - 60)) 0.35 $((NOW + HOUR)) 0.10 $((NOW + 86400))
printf 'fleet_usage_session_downshift: 30\n' >"$local_cfg"
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
: >"$local_cfg"
[ "$rc" = 1 ] || fail "knob: a session reading above the configured downshift threshold cleared"
win "$out" session | grep -q "${TAB}35${TAB}.*${TAB}30${TAB}above$" || fail "knob: the configured threshold was not used: $out"
pass "each window's threshold is its configured downshift rung"

# A rung switched `off` passes the threshold to the window's lowest enabled
# rung; a window with every rung off has only the wall, so it clears below 100.
new_home off-rungs
put a $((NOW - 60)) 0.95 $((NOW + HOUR)) 0.85 $((NOW + 86400))
printf '%s\n' 'fleet_usage_session_downshift: off' 'fleet_usage_session_reduce_concurrency: off' \
  'fleet_usage_session_defer_heavy: off' 'fleet_usage_weekly_downshift: off' \
  'fleet_usage_weekly_reduce_concurrency: off' 'fleet_usage_weekly_defer_heavy: off' \
  'fleet_usage_weekly_defer_all: 90' >"$local_cfg"
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 0 ] || fail "off: readings below the only enabled rungs did not clear (exit $rc): $out"
win "$out" session | grep -q "${TAB}100${TAB}below$" || fail "off: a window with every rung off is not judged against 100: $out"
win "$out" weekly | grep -q "${TAB}90${TAB}below$" || fail "off: the weekly window is not judged against its lowest enabled rung: $out"
new_home off-rungs-high
put a $((NOW - 60)) 1.00 $((NOW + HOUR)) 0.90 $((NOW + 86400))
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
: >"$local_cfg"
[ "$rc" = 1 ] || fail "off: readings at the wall and at the hard stop cleared: $out"
win "$out" session | grep -q "${TAB}above$" || fail "off: a session reading at 100 is not above: $out"
win "$out" weekly | grep -q "${TAB}above$" || fail "off: a weekly reading at the 90 hard stop is not above: $out"
pass "an off rung passes the threshold to the lowest enabled rung, else the wall"

# A reading exactly at its threshold is not below it, including the two-decimal
# fractions whose product with 100 rounds just under the integer.
new_home boundary
put a $((NOW - 60)) 0.57 $((NOW + HOUR)) 0.29 $((NOW + 86400))
printf 'fleet_usage_session_downshift: 57\nfleet_usage_weekly_downshift: 29\n' >"$local_cfg"
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
: >"$local_cfg"
[ "$rc" = 1 ] || fail "boundary: readings exactly at their thresholds cleared: $out"
win "$out" session | grep -q "${TAB}57${TAB}above$" || fail "boundary: the session reading at 57 is not above 57: $out"
win "$out" weekly | grep -q "${TAB}29${TAB}above$" || fail "boundary: the weekly reading at 29 is not above 29: $out"
pass "a reading exactly at its threshold is above it"

# A threshold set the usage gate refuses as malformed (out of range, or not
# strictly ascending up its ladder, where only rungs at 100 may repeat) never
# clears a hold either.
new_home malformed
put a $((NOW - 60)) 0.80 $((NOW + HOUR)) 0.10 $((NOW + 86400))
for bad in 'fleet_usage_session_downshift: 90' 'fleet_usage_weekly_downshift: 150' \
  'fleet_usage_weekly_defer_all: 80' 'fleet_usage_weekly_reduce_concurrency: 60' \
  "$(printf 'fleet_usage_weekly_reduce_concurrency: 100\nfleet_usage_weekly_defer_heavy: 90')"; do
  printf '%s\n' "$bad" >"$local_cfg"
  rc=0
  out=$(cf clearance --since "$SINCE" --now "$NOW" 2>/dev/null) || rc=$?
  : >"$local_cfg"
  [ "$rc" = 4 ] || fail "malformed: '$bad' exited $rc, not 4: $out"
done
pass "a threshold set the usage gate refuses is refused"

# Rungs at 100, the wall, may repeat in either window: with every weekly rung
# parked there, clearance judges the window against 100 instead of refusing,
# and a window whose top rungs alone are parked keeps its lowest rung.
all_wall='fleet_usage_weekly_downshift: 100
fleet_usage_weekly_reduce_concurrency: 100
fleet_usage_weekly_defer_heavy: 100
fleet_usage_weekly_defer_all: 100'
new_home wall-rungs
put a $((NOW - 60)) 0.02 $((NOW + HOUR)) 0.40 $((NOW + 86400))
printf '%s\n' "$all_wall" >"$local_cfg"
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW" 2>&1) || rc=$?
: >"$local_cfg"
[ "$rc" = 0 ] || fail "wall: weekly rungs all at 100 did not clear readings under them (exit $rc): $out"
win "$out" weekly | grep -q "${TAB}100${TAB}below$" || fail "wall: the weekly window is not judged against 100: $out"
new_home wall-reading
put a $((NOW - 60)) 0.02 $((NOW + HOUR)) 1.00 $((NOW + 86400))
printf '%s\n' "$all_wall" >"$local_cfg"
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW" 2>&1) || rc=$?
: >"$local_cfg"
[ "$rc" = 1 ] || fail "wall: a weekly reading at the wall cleared under rungs all at 100 (exit $rc): $out"
win "$out" weekly | grep -q "${TAB}100${TAB}above$" || fail "wall: a weekly reading at 100 is not above 100: $out"
new_home wall-top
put a $((NOW - 60)) 0.40 $((NOW + HOUR)) 0.70 $((NOW + 86400))
printf '%s\n' 'fleet_usage_weekly_reduce_concurrency: 100' 'fleet_usage_weekly_defer_heavy: 100' \
  'fleet_usage_weekly_defer_all: 100' 'fleet_usage_session_reduce_concurrency: 100' \
  'fleet_usage_session_defer_heavy: 100' >"$local_cfg"
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW" 2>&1) || rc=$?
: >"$local_cfg"
[ "$rc" = 1 ] || fail "wall: a weekly reading over its lowest rung cleared with the top rungs at 100 (exit $rc): $out"
win "$out" weekly | grep -q "${TAB}60${TAB}above$" || fail "wall: parked top rungs moved the weekly threshold off its lowest rung: $out"
win "$out" session | grep -q "${TAB}50${TAB}below$" || fail "wall: parked session top rungs moved the session threshold off its lowest rung: $out"
pass "rungs at 100 may repeat, still trip at the wall, and leave the lowest rung in place"

# Two workers storing a frame in the same second see the same reset; the
# higher reading wins whichever directory find lists first, so the tie can
# never grant clearance. The readings swap between the same two names, so
# whatever order the filesystem lists them in, one pass meets the lower first.
for pair in "0.51 0.49" "0.49 0.51"; do
  new_home "tie-${pair% *}"
  put a $((NOW - 60)) "${pair% *}" $((NOW + HOUR)) 0.10 $((NOW + 86400))
  put b $((NOW - 60)) "${pair#* }" $((NOW + HOUR)) 0.10 $((NOW + 86400))
  rc=0
  out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
  [ "$rc" = 1 ] || fail "tie (a b = $pair): the lower of two same-second readings cleared: $out"
  win "$out" session | grep -q "^window${TAB}session${TAB}51${TAB}" || fail "tie (a b = $pair): the higher reading did not win: $out"
done
pass "a same-second, same-reset tie takes the higher reading"

# --- 4. Unmeasured ----------------------------------------------------------
new_home subagent-only
# A fleet whose workers run on frameless backends leaves no frame file.
mkdir -p "$home/fleet/streamjson" "$home/fleet/headless/h1"
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "unmeasured: a frameless fleet cleared (exit $rc)"
[ "$(verdict "$out")" = unmeasured ] || fail "unmeasured: a frameless fleet is not reported unmeasured: $out"
win "$out" session | grep -q "${TAB}unmeasured$" || fail "unmeasured: the session window is not unmeasured: $out"
out=$(cf read --now "$NOW") || fail "read over a frameless fleet exited non-zero"
[ "$(verdict "$out")" = unmeasured ] || fail "unmeasured: read over a frameless fleet is not unmeasured: $out"
pass "a fleet with no frame reports unmeasured, never headroom"

new_home all-stale
put a $((NOW - 9000)) 0.01 $((NOW - 10)) 0.01 $((NOW - 10))
out=$(cf read --now "$NOW") || fail "read (all stale) exited non-zero"
[ "$(verdict "$out")" = unmeasured ] || fail "unmeasured: a fleet whose readings are all past reset is not unmeasured: $out"
pass "a fleet with no live frame reports unmeasured"

# --- 5. Forged frame files --------------------------------------------------
new_home forged
mkdir -p "$home/fleet/streamjson/f1" "$home/fleet/streamjson/f2" "$home/fleet/streamjson/f3" "$home/fleet/streamjson/f4"
# A receipt in the future would read as post-hold whatever the hold.
printf 'frame\t%s\t0.01\t%s\t0.01\t%s\tend\n' $((NOW + 600)) $((NOW + HOUR)) $((NOW + 86400)) >"$home/fleet/streamjson/f1/ratelimit"
# A torn line, and one with an embedded field out of grammar.
printf 'frame\t%s\t0.01\t%s\n' $((NOW - 60)) $((NOW + HOUR)) >"$home/fleet/streamjson/f2/ratelimit"
printf 'frame\t%s\t0.01x\t%s\t0.01\t%s\tend\n' $((NOW - 60)) $((NOW + HOUR)) $((NOW + 86400)) >"$home/fleet/streamjson/f3/ratelimit"
printf 'frame\t%s\t0.01\t%s\t0.01\t%s\tend\n' $((NOW - 60)) $((NOW + HOUR)) $((NOW + 86400)) >"$tmp/linked"
ln -s "$tmp/linked" "$home/fleet/streamjson/f4/ratelimit"
rc=0
out=$(cf clearance --since "$SINCE" --now "$NOW") || rc=$?
[ "$rc" = 1 ] || fail "forged: a forged frame file cleared the hold: $out"
[ "$(verdict "$out")" = unmeasured ] || fail "forged: forged frame files were read as readings: $out"
pass "forged, torn, and linked frame files are skipped"

# --- 6. The usage gate is untouched -----------------------------------------
new_home gate
put a $((NOW - 60)) 0.10 $((NOW + HOUR)) 0.10 $((NOW + 86400))
cf read --now "$NOW" >/dev/null || fail "read (gate) exited non-zero"
cf clearance --since "$SINCE" --now "$NOW" >/dev/null || :
[ ! -e "$home/fleet/usage" ] || fail "gate: a frame read wrote the usage gate's signal cache"
sig=$(cfenv /bin/sh "$GATE" signal) || fail "gate: the usage gate's signal read failed"
[ "$sig" = "session${TAB}unavailable
weekly${TAB}unavailable" ] || fail "gate: the usage gate's signal changed after a frame: $sig"
pass "frames leave the usage gate's signal unchanged"

# --- 7. The account-wide label ----------------------------------------------
new_home label
put a $((NOW - 60)) 0.10 $((NOW + HOUR)) 0.10 $((NOW + 86400))
out=$(cf read --now "$NOW") || fail "read (label) exited non-zero"
printf '%s\n' "$out" | grep -q "^scope${TAB}account-wide${TAB}" || fail "label: the read carries no account-wide scope: $out"
label=$(cf label) || fail "label verb exited non-zero"
case $label in
  *account-wide*) ;;
  *) fail "label: the label does not say account-wide: $label" ;;
esac

# The render reads the real clock, so this fixture is stamped relative to it.
new_home render
real=$(date +%s)
put a $((real - 60)) 0.31 $((real + HOUR)) 0.53 $((real + 86400))
render=$(cfenv /bin/sh "$FSTATS" render 2>/dev/null) || fail "fleet-stats render exited non-zero"
line=$(printf '%s\n' "$render" | grep '^  Claude usage:') || fail "render: no Claude usage line: $render"
case $line in
  *account-wide*"session 31%"*"weekly 53%"*) ;;
  *) fail "render: the Claude usage line lacks its label or readings: $line" ;;
esac
case $line in
  *"fleet's"* | *"fleet used"* | *"workers used"*) fail "render: the reading is attributed to the fleet: $line" ;;
esac
new_home render-empty
render=$(cfenv /bin/sh "$FSTATS" render 2>/dev/null) || fail "fleet-stats render (empty) exited non-zero"
printf '%s\n' "$render" | grep -q '^  Claude usage:   account-wide; unmeasured (no live rate-limit reading)' \
  || fail "render: a frameless fleet does not render unmeasured with its label: $render"
# A frame showing no limits is no live reading either.
new_home render-no-limits
stored a $((real - 60)) absent absent absent absent
render=$(cfenv /bin/sh "$FSTATS" render 2>/dev/null) || fail "fleet-stats render (no limits) exited non-zero"
printf '%s\n' "$render" | grep -q '^  Claude usage:   account-wide; unmeasured (no live rate-limit reading)' \
  || fail "render: a fleet whose frames show no limits does not render unmeasured: $render"
# A read that fails still renders the label, never a bare value that could
# read as no usage.
printf 'fleet_usage_session_downshift: 90\n' >"$local_cfg"
render=$(cfenv /bin/sh "$FSTATS" render 2>/dev/null) || fail "fleet-stats render (failed read) exited non-zero"
: >"$local_cfg"
printf '%s\n' "$render" | grep -q '^  Claude usage:   account-wide; unknown (the frame reader failed, exit 4)' \
  || fail "render: a failed read does not render unknown with its label: $render"
pass "the read and fleet-stats.sh render carry the account-wide label"

new_home push
cfenv /bin/sh "$QH" hold --vendor claude --unit spec-a:task-1 --step worker \
  --reason "rate limited" --now "$NOW" >/dev/null 2>&1 || fail "push: the claude hold failed"
marker=$(cat "$home/fleet/attention/push"/* 2>/dev/null) || fail "push: no attention event was pushed"
case $marker in
  *account-wide*) ;;
  *) fail "push: the claude hold's push carries no account-wide label: $marker" ;;
esac
cfenv /bin/sh "$QH" hold --vendor sample-cli --unit spec-a:task-1 --step panel \
  --reason "quota" --now "$NOW" >/dev/null 2>&1 || fail "push: the sample-cli hold failed"
for m in "$home/fleet/attention/push"/*; do
  case $(cat "$m") in
    *sample-cli*account-wide*) fail "push: a non-claude hold carries the claude label" ;;
  esac
done
pass "a claude hold's push carries the account-wide label"
