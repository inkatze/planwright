#!/bin/sh
# claude-frames.sh — the `claude-frames` evidence kind: Claude's own
# rate-limit readings, taken from the frames stream-json workers emit, and
# whether they show a Claude hold cleared. docs/quota.md describes the
# evidence kinds; this header pins the stored frame, the output, and the exit
# codes.
#
# The readings are account-wide: every session on the account counts toward
# them, so they are a ceiling to respect and never the fleet's own spend. Every
# rendering says so. They feed no usage-gate producer: the gate's signal is
# the status-line mirror or its own `/usage` read, neither written here.
#
# THE STORED FRAME. The stream-json supervisor (scripts/fleet-streamjson.sh)
# hands each rate_limit_event line to `persist`, which keeps the worker's
# newest readings in <worker-state-dir>/ratelimit, rewritten whole (temp +
# rename), one line:
#   frame  received  session-util  session-reset  weekly-util  weekly-reset  end
# The session window is the frame's five_hour window and the weekly its
# seven_day; a utilization is the frame's fraction (0 to 1, at most 16 bytes),
# a reset epoch seconds (at most 15 digits). A window over its limit
# reads above 1 and is stored as 1, the limit, with its reset. A window the
# frame carries otherwise outside that grammar is `-` in both fields, and one
# the frame leaves out is `absent` in both: an account with no five-hour
# limit reports no five_hour window, one with no weekly limit no seven_day,
# and one with no limits at all neither. A left-out window is absent whatever
# other windows the frame carries, unless another key may be it renamed (once
# lowercased to letters and digits, a key holding five, 5h, hour or session
# for the five-hour window; seven, 7d, week or day for the weekly, the
# overage window among them): then it is unknown. A frame that leaves a window
# out and reads neither, unless both are absent, is stored with both unknown;
# one carrying both windows unreadable, or with no unifiedWindows object, is no
# reading and stores nothing. `received` is the supervisor's clock when the
# frame arrived.
#
# Usage:
#   claude-frames.sh persist --dir <worker-state-dir> [--now <epoch>]
#     Read one frame line on stdin and store its readings. The directory and
#     an existing frame file must be a real directory and a regular file,
#     never a link.
#   claude-frames.sh read [--since <epoch>] [--now <epoch>]
#   claude-frames.sh clearance --since <epoch> [--now <epoch>]
#     Read every stored frame under <fleet-home>/streamjson/*/ratelimit and
#     print:
#       scope<TAB>account-wide<TAB><label>
#       window<TAB>session|weekly<TAB><percent|-><TAB><reset|-><TAB><received|-><TAB><threshold><TAB><state>
#       newest<TAB>unknown<TAB><received>       (clearance, see below)
#       verdict<TAB><verdict>
#     Per window, a reading whose reset has passed, or lies further out than
#     the throttle's hold ceiling (`fleet-throttle.sh ceiling`), is ignored,
#     and of the rest the one with the furthest-future reset is taken (the
#     later receipt on a tie, then the higher reading), whichever worker sent
#     it, a dead one's included. A frame line out of grammar, or received
#     after --now, is skipped; so, for read, is one received no later than
#     --since, before any reading is taken. The threshold is the window's
#     lowest-rung descend threshold: its usage-gate downshift knob
#     (`fleet_usage_session_downshift`, `fleet_usage_weekly_downshift`), the
#     next enabled rung up when that one is `off`, or 100 (the wall) when every
#     rung of the window is off. A reading is below it when its percentage is
#     strictly less. A state is
#     `unmeasured` (no reading), `above`, `pre-hold` (clearance only: received
#     no later than --since), `absent` (clearance only: the newest frame
#     received after --since leaves the window out, a frame carrying it
#     winning a tie in receipt, so the account has none and
#     an older reading of it holds nothing, unless one received after --since
#     is at or over the threshold and not yet reset; its received field is that
#     newest frame's), or `below`. The read verdict is `measured` or
#     `unmeasured`, and the read verb never reports `absent`. The clearance
#     verdict is `unmeasured` when neither window has a reading (an `absent`
#     window counts as one), and `cleared` only when each window is `below` or
#     `absent` (so an account with no limits at all clears on a post-hold frame
#     alone) and no frame received at the newest post-hold second is stored
#     with both windows unknown; otherwise it is `held`. Such a frame is also
#     flagged on the `newest` line, with its receipt, so a caller keeps what
#     a lower reading would end while it stands. A backend that emits
#     no frames leaves no file, so a fleet running only such workers reads
#     unmeasured, never as headroom.
#   claude-frames.sh label
#     Print the account-wide label, for a rendering outside this script.
#
# Exit: 0 success, or clearance granted · 1 persist found no usable reading
# (nothing written), or clearance not granted · 2 usage · 4/5 propagated from
# the knob resolver, 4 also when a window's thresholds are a set the usage
# gate refuses (outside 1-100, or not strictly ascending up its ladder, though
# rungs at 100 may repeat) · 5 also when the throttle's ceiling cannot be read
# · 6 a runtime failure (no fleet home, no clock, a link or non-regular file
# where the frame goes, a write).
#
# POSIX sh + awk on the bash 3.2 / BSD tooling floor. No eval; frame text is
# data, parsed by awk and never interpolated into a command.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH
umask 077

prog=claude-frames
script_dir=$(cd "$(dirname "$0")" && pwd) || exit 6
FS="$script_dir/fleet-state.sh"
RESOLVER="$script_dir/resolve-config-knob.sh"
TAB=$(printf '\t')
LABEL="account-wide (every session on the Claude account counts toward it)"
LINE_MAX=65536
# The stored reading's grammar, shared by persist (which writes it) and the
# readers (which skip anything outside it), so the two cannot drift apart.
GRAMMAR='
  function util_ok(s) { return s ~ /^[0-9]+(\.[0-9]+)?$/ && length(s) <= 16 && s + 0 <= 1 }
  function reset_ok(s) { return s ~ /^[1-9][0-9]*$/ && length(s) <= 15 }
'

CUR_TMP=""
trap '[ -z "$CUR_TMP" ] || rm -f "$CUR_TMP"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

usage() {
  printf '%s\n' "usage: claude-frames.sh persist --dir <dir> [--now <epoch>] | read [--since <epoch>] [--now <epoch>] | clearance --since <epoch> [--now <epoch>] | label" >&2
  exit 2
}
die() {
  printf '%s: %s\n' "$prog" "$2" >&2
  exit "$1"
}
valid_epoch() {
  case $1 in
    "" | *[!0-9]*) return 1 ;;
  esac
  [ "${#1}" -le 15 ]
}

[ $# -ge 1 ] || usage
verb=$1
shift
case $verb in
  persist) allowed="dir now" ;;
  read) allowed="since now" ;;
  clearance) allowed="since now" ;;
  label) allowed="" ;;
  *) usage ;;
esac

dir="" dir_set=0 since="" since_set=0 now="" now_set=0
while [ $# -gt 0 ]; do
  case $1 in
    --dir | --since | --now) ;;
    *) usage ;;
  esac
  flag=${1#--}
  case " $allowed " in
    *" $flag "*) ;;
    *) die 2 "$verb takes no --$flag" ;;
  esac
  [ $# -ge 2 ] || usage
  case $flag in
    dir) dir=$2 dir_set=1 ;;
    since) since=$2 since_set=1 ;;
    now) now=$2 now_set=1 ;;
  esac
  shift 2
done

if [ "$verb" = label ]; then
  printf '%s\n' "$LABEL"
  exit 0
fi
[ "$verb" != persist ] || [ "$dir_set" = 1 ] || die 2 "persist needs --dir"
[ "$verb" != clearance ] || [ "$since_set" = 1 ] || die 2 "clearance needs --since"
if [ "$since_set" = 1 ]; then
  valid_epoch "$since" || die 2 "--since is not epoch seconds"
fi
if [ "$now_set" = 1 ]; then
  valid_epoch "$now" || die 2 "--now is not epoch seconds"
else
  now=$(date +%s)
  valid_epoch "$now" || die 6 "cannot read the clock"
fi

if [ "$verb" = persist ]; then
  # A link would land the frame wherever it points.
  [ ! -L "$dir" ] && [ -d "$dir" ] || die 6 "--dir is not a directory"
  rf="$dir/ratelimit"
  [ ! -L "$rf" ] || die 6 "refusing a symlink where the frame goes"
  [ ! -e "$rf" ] || [ -f "$rf" ] || die 6 "the frame file is not a regular file"
  # The supervisor hands over the line unbounded.
  stored=$(head -c "$LINE_MAX" | awk -v now="$now" "$GRAMMAR"'
    # The object a key opens inside obj, without its braces; the window
    # objects are flat, so the first closing brace ends one.
    function window(obj, key,   p, body, e, u, r) {
      # Absent only when the key is missing: a window present in a shape this
      # parser does not read (null, spaced) is unknown, never "no limit".
      if (!index(obj, "\"" key "\"")) return "absent\tabsent"
      p = index(obj, "\"" key "\":{")
      if (!p) return "-\t-"
      body = substr(obj, p + length(key) + 4)
      e = index(body, "}")
      if (!e) return "-\t-"
      body = substr(body, 1, e - 1)
      u = field(body, "utilization")
      r = field(body, "resetsAt")
      # Over its limit the window is exhausted, not unreadable: stored at the
      # limit, it holds a clearance until its reset and then ages out.
      if (u ~ /^[0-9]+(\.[0-9]+)?$/ && length(u) <= 16 && u + 0 > 1 && reset_ok(r)) u = 1
      if (!util_ok(u) || !reset_ok(r)) return "-\t-"
      return u "\t" r
    }
    # The top-level keys of obj, a string skipped whole so a brace or quote
    # inside one is never structure, joined by spaces.
    function topkeys(obj,   i, n, ch, d, k, j, out) {
      n = length(obj); d = 0; out = ""
      for (i = 1; i <= n; i++) {
        ch = substr(obj, i, 1)
        if (ch == "\"") {
          k = ""
          for (j = i + 1; j <= n; j++) {
            ch = substr(obj, j, 1)
            if (ch == "\\") { k = k substr(obj, j, 2); j++; continue }
            if (ch == "\"") break
            k = k ch
          }
          i = j
          for (j = i + 1; j <= n && substr(obj, j, 1) ~ /[ \t\r]/; j++) ;
          if (d == 0 && substr(obj, j, 1) == ":") out = out " " k
        } else if (ch == "{" || ch == "[") d++
        else if (ch == "}" || ch == "]") d--
      }
      return out " "
    }
    function field(body, key,   p, v, c) {
      p = index(body, "\"" key "\":")
      if (!p) return ""
      v = substr(body, p + length(key) + 3)
      c = index(v, ",")
      if (c) v = substr(v, 1, c - 1)
      return v
    }
    NR == 1 {
      if (index($0, "{\"type\":\"rate_limit_event\",") != 1) exit 1
      p = index($0, "\"unifiedWindows\":{")
      if (!p) exit 1
      # Bound the search to the unifiedWindows object, so a window key
      # elsewhere in the line is never read as one. A string is skipped whole:
      # a brace inside one cut short would hide the keys after it, and a
      # hidden five_hour would read as absent.
      rest = substr($0, p + 18)
      depth = 1
      n = length(rest)
      for (i = 1; i <= n && depth > 0; i++) {
        ch = substr(rest, i, 1)
        if (ch == "\"") {
          for (i++; i <= n; i++) {
            ch = substr(rest, i, 1)
            if (ch == "\\") i++
            else if (ch == "\"") break
          }
        } else if (ch == "{") depth++
        else if (ch == "}") depth--
      }
      if (depth) exit 1
      obj = substr(rest, 1, i - 2)
      s = window(obj, "five_hour")
      w = window(obj, "seven_day")
      left_out = s == "absent\tabsent" || w == "absent\tabsent"
      # Left out reads as no limit for that window, whatever other windows the
      # frame carries, unless another key may be that window renamed.
      if (left_out) {
        nk = split(topkeys(obj), ka, " ")
        for (q = 1; q <= nk; q++) {
          k = tolower(ka[q])
          gsub(/[^a-z0-9]/, "", k)
          if (s == "absent\tabsent" && k ~ /five|5h|hour|session/) s = "-\t-"
          if (w == "absent\tabsent" && k ~ /seven|7d|week|day/) w = "-\t-"
        }
      }
      # A frame leaving a window out with no reading, and not both left out,
      # is stored all unknown rather than refused: refused, an older frame of
      # this worker showing no limits would stay the newest and release.
      if (s !~ /^[0-9]/ && w !~ /^[0-9]/ && !(s == "absent\tabsent" && w == "absent\tabsent")) {
        if (!left_out) exit 1
        s = w = "-\t-"
      }
      printf "frame\t%s\t%s\t%s\tend\n", now, s, w
      exit 0
    }
    END { if (NR == 0) exit 1 }') || exit 1
  [ -n "$stored" ] || exit 1
  CUR_TMP=$(mktemp "$dir/.ratelimit.XXXXXX") || die 6 "cannot create a write temp"
  printf '%s\n' "$stored" >"$CUR_TMP" || die 6 "cannot write the frame"
  mv -f "$CUR_TMP" "$rf" || die 6 "cannot commit the frame"
  CUR_TMP=""
  exit 0
fi

# read / clearance
threshold() {
  [ -x "$RESOLVER" ] || die 5 "the knob resolver is missing or not executable (broken install)"
  th_v=$("$RESOLVER" --key "$1" --type threshold --fallback "$2") || exit $?
  case $th_v in
    off) ;;
    "" | *[!0-9]*) die 5 "$1 did not resolve to a number or off" ;;
    *) { [ "${#th_v}" -le 3 ] && [ "$th_v" -ge 1 ] && [ "$th_v" -le 100 ]; } || die 4 "$1 is outside 1-100" ;;
  esac
  printf '%s' "$th_v"
}
# lowest <window> <threshold>... — the usage gate's own validation of a
# window's ladder (scripts/fleet-usage-gate.sh resolve_thresholds): a set it
# refuses as malformed must not clear a hold either. Prints the lowest enabled
# rung, the window's descend threshold, or 100 (the wall) when every rung is off.
lowest() {
  lw_w=$1
  shift
  lw_prev=0
  lw_low=""
  for lw_v in "$@"; do
    [ "$lw_v" = off ] && continue
    # As in the gate, rungs at 100, the wall, may repeat: an override parks a
    # window's top rungs there, and refusing that set would pin a hold.
    [ "$lw_v" -gt "$lw_prev" ] || [ "$lw_v" = 100 ] || die 4 "the $lw_w thresholds are not strictly ascending, only rungs at 100 may repeat ($*)"
    lw_prev=$lw_v
    [ -n "$lw_low" ] || lw_low=$lw_v
  done
  printf '%s' "${lw_low:-100}"
}
s_ds=$(threshold fleet_usage_session_downshift 50) || exit $?
s_rc=$(threshold fleet_usage_session_reduce_concurrency 70) || exit $?
s_dh=$(threshold fleet_usage_session_defer_heavy 85) || exit $?
s_thr=$(lowest session "$s_ds" "$s_rc" "$s_dh") || exit $?
w_ds=$(threshold fleet_usage_weekly_downshift 60) || exit $?
w_rc=$(threshold fleet_usage_weekly_reduce_concurrency 75) || exit $?
w_dh=$(threshold fleet_usage_weekly_defer_heavy 85) || exit $?
w_da=$(threshold fleet_usage_weekly_defer_all 95) || exit $?
w_thr=$(lowest weekly "$w_ds" "$w_rc" "$w_dh" "$w_da") || exit $?
ceiling=$(/bin/sh "$script_dir/fleet-throttle.sh" ceiling) || die 5 "cannot read the throttle's hold ceiling (broken install)"
case $ceiling in "" | *[!0-9]*) die 5 "the throttle's hold ceiling is not a number (broken install)" ;; esac

root=$("$FS" root) || die 6 "cannot resolve the fleet home"
sj="$root/streamjson"
# find never follows a link, the starting point included, so a linked store,
# worker directory, or frame file contributes nothing. Each file's first line
# only, newline-terminated, so a torn file cannot join the next.
frames=""
if [ -d "$sj" ] && [ ! -L "$sj" ]; then
  frames=$(find "$sj" -mindepth 2 -maxdepth 2 -name ratelimit -type f -size -4k \
    -exec awk 'FNR == 1' {} + 2>/dev/null) || frames=""
fi

printf '%s\n' "$frames" | awk -F "$TAB" -v now="$now" -v ceiling="$ceiling" \
  -v since="$since" -v verb="$verb" -v sthr="$s_thr" -v wthr="$w_thr" -v label="$LABEL" "$GRAMMAR"'
  # A reset still ahead and within the hold ceiling.
  function live(r) { return r + 0 > now + 0 && r + 0 <= now + ceiling }
  # Against the threshold as a fraction: util * 100 rounds 0.57 to just
  # under 57, which would clear a reading sitting exactly at it.
  function hot(u, thr) { return u + 0 >= thr / 100 }
  function take(k, u, r, t) {
    if (u == "-" || u == "absent") return
    if (!live(r)) return
    # A full tie (two workers, one second) takes the higher reading, so the
    # order find lists the files in can never grant clearance.
    if (!(k in reset) || r + 0 > reset[k] + 0 || (r + 0 == reset[k] + 0 && (t + 0 > recv[k] + 0 || (t + 0 == recv[k] + 0 && u + 0 > util[k] + 0)))) {
      reset[k] = r; util[k] = u; recv[k] = t
    }
  }
  # A stored pair: both unknown, both absent, or a reading in grammar.
  function pair_ok(u, r) { return (u == r && (u == "-" || u == "absent")) || (util_ok(u) && reset_ok(r)) }
  function state(k, thr) {
    # Workers on two accounts disagree on the window; one reading at or over
    # the threshold since the hold began keeps it from reading absent until
    # that reading resets.
    if (post_recv != "" && post_absent[k] && !post_hot[k]) return "absent"
    if (!(k in reset)) return "unmeasured"
    if (hot(util[k], thr)) return "above"
    if (verb == "clearance" && recv[k] + 0 <= since + 0) return "pre-hold"
    return "below"
  }
  function show(k, name, thr,   st) {
    st = state(k, thr)
    if (st == "unmeasured") printf "window\t%s\t-\t-\t-\t%s\tunmeasured\n", name, thr
    else if (st == "absent") printf "window\t%s\t-\t-\t%s\t%s\tabsent\n", name, post_recv, thr
    else printf "window\t%s\t%g\t%s\t%s\t%s\t%s\n", name, util[k] * 100, reset[k], recv[k], thr, st
    return st
  }
  NF == 7 && $1 == "frame" && $7 == "end" && $2 ~ /^[0-9]+$/ && length($2) <= 15 && $2 + 0 <= now + 0 {
    if (!pair_ok($3, $4) || !pair_ok($5, $6)) next
    # Dropped before take: an older frame with a later reset would otherwise
    # be the one taken and hide a newer reading behind it.
    if (verb == "read" && since != "" && $2 + 0 <= since + 0) next
    # The newest frame received after the hold began says whether the account
    # has each window; on a tie in receipt, one that carries it wins.
    if (verb == "clearance" && $2 + 0 > since + 0) {
      unknown = $3 == "-" && $5 == "-"
      if (post_recv == "" || $2 + 0 > post_recv + 0) { post_recv = $2; post_absent["s"] = ($3 == "absent"); post_absent["w"] = ($5 == "absent"); post_unknown = unknown }
      else if ($2 + 0 == post_recv + 0) {
        if ($3 != "absent") post_absent["s"] = 0
        if ($5 != "absent") post_absent["w"] = 0
        if (unknown) post_unknown = 1
      }
      if (util_ok($3) && live($4) && hot($3, sthr)) post_hot["s"] = 1
      if (util_ok($5) && live($6) && hot($5, wthr)) post_hot["w"] = 1
    }
    take("s", $3, $4, $2)
    take("w", $5, $6, $2)
  }
  END {
    printf "scope\taccount-wide\t%s\n", label
    s = show("s", "session", sthr)
    w = show("w", "weekly", wthr)
    if (s == "unmeasured" && w == "unmeasured") v = "unmeasured"
    else if (verb == "read") v = "measured"
    # A newest post-hold frame with no reading may be a malformed one that
    # replaced the reading of its worker over the threshold: it clears nothing.
    else if (!post_unknown && (s == "below" || s == "absent") && (w == "below" || w == "absent")) v = "cleared"
    else v = "held"
    if (verb == "clearance" && post_unknown) printf "newest\tunknown\t%s\n", post_recv
    printf "verdict\t%s\n", v
    if (verb == "clearance" && v != "cleared") exit 1
  }'
