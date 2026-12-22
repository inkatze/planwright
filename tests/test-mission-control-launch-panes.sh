#!/bin/bash
# Tests for how a tmux session's close treats panes its launch did not create
# (scripts/mission-control-launch.sh retire, scripts/mc-handover.sh take): a
# pane the operator split into a session's window outlives that session, and a
# row that cannot name its pane closes nothing at all.
#
# Every case runs the real launcher and handover against a real tmux server on
# a private socket, never the operator's: each call, the test's and the
# scripts', goes through a wrapper that pins the socket and unsets TMUX. The
# fixture is tests/lib/mc-handover-fixture.sh.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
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
suite=test-mission-control-launch-panes

if ! host_tmux=$(command -v tmux 2>/dev/null); then
  echo "skip: tmux not installed, the fixture-server cases did not run"
  exit 0
fi

# shellcheck source=tests/lib/mc-handover-fixture.sh
. "$here/lib/mc-handover-fixture.sh"

# A short parent keeps the socket path under the Unix socket length limit.
iso=$(mktemp -d /tmp/pwpane.XXXXXX) || exit 1
sock="$iso/s"
host_sock=${TMUX:-}
[ "$sock" != "${host_sock%%,*}" ] || {
  echo "FAIL: the fixture socket is the host's tmux socket" >&2
  exit 1
}
T="$tmp/bin/tmux"
# Faults, each a file in $tmp:
#   race         a window to split in front of the next conditional close, as
#                an operator splitting between the look and the close would
#   deaf         every query fails while it exists, as an unreachable server's
#   deaf-window  the next look at a window's pin fails
#   deaf-pane    the next look at a pane's pin fails
#   bad-id       the next window is created, split and reported under an
#                unusable id, its real one left in bad-window
#   bad-row      the next window is split and its launch cannot write its row
#                again: a directory stands where the row's temporary file goes,
#                until the deaf-pane look when the file says once; when it says
#                stuck the registry turns read-only instead, so the row cannot
#                be removed either
cat >"$T" <<EOF
#!/bin/sh
t() { env -u TMUX -u TMUX_PANE '$host_tmux' -S '$sock' "\$@"; }
if [ "\$1" = if-shell ] && [ -s '$tmp/race' ]; then
  t split-window -d -P -F '#{pane_pid}' -t "\$(cat '$tmp/race')" 'exec sleep 600' >'$tmp/race.pid'
  : >'$tmp/race'
fi
if [ -e '$tmp/deaf' ]; then
  case "\$1" in display-message | list-windows) echo 'lost server' >&2; exit 1 ;; esac
fi
if [ "\$1" = display-message ]; then
  case "\$*" in
    *' -t @'*'#{window_name}'*) deaf='$tmp/deaf-window' ;;
    *' -t %'*'#{window_name}'*) deaf='$tmp/deaf-pane' ;;
    *) deaf='' ;;
  esac
  if [ -n "\$deaf" ] && [ -e "\$deaf" ]; then
    rm -f "\$deaf"
    [ ! -s '$tmp/row-block' ] || [ "\$(cat '$tmp/bad-row-mode')" != once ] || rmdir "\$(cat '$tmp/row-block')"
    echo 'lost server' >&2
    exit 1
  fi
fi
if [ "\$1" = new-window ] && [ -e '$tmp/bad-row' ]; then
  mv '$tmp/bad-row' '$tmp/bad-row-mode'
  made=\$(t "\$@")
  t split-window -d -P -F '#{pane_id} #{pane_pid}' -t "\${made%% *}" 'exec sleep 600' >'$tmp/bad-row-split'
  printf '%s\n' "\$made" >'$tmp/bad-row-made'
  for r in '$fleet/mission-control/sessions'/mc-*; do
    [ "\$(awk -F '\t' '\$1 == "name" { print \$2 }' "\$r")" = "\${made##* }" ] || continue
    printf '%s\n' "\$r.tmp.\$(awk -F '\t' '\$1 == "pid" { print \$2 }' "\$r")" >'$tmp/row-block'
  done
  if [ "\$(cat '$tmp/bad-row-mode')" = stuck ]; then
    chmod 500 '$fleet/mission-control/sessions'
  else
    mkdir "\$(cat '$tmp/row-block')"
  fi
  printf '%s\n' "\$made"
  exit 0
fi
if [ "\$1" = new-window ] && [ -e '$tmp/bad-id' ]; then
  rm -f '$tmp/bad-id'
  made=\$(t "\$@")
  t split-window -d -t "\${made%% *}" 'exec sleep 600'
  printf '%s\n' "\${made%% *}" >'$tmp/bad-window'
  echo 'not a window id'
  exit 0
fi
t "\$@"
EOF
chmod +x "$T"
trap '"$T" kill-server >/dev/null 2>&1 || :; cleanup; rm -rf "$iso"' EXIT
unset TMUX TMUX_PANE

# A session's stand-in: it holds its pane until the pane closes.
cat >"$tmp/bin/claude" <<'SHIM'
#!/bin/sh
exec sleep 600
SHIM
chmod +x "$tmp/bin/claude"

# The windows start from the server's environment, so the shim is on its PATH.
PATH="$tmp/bin:$PATH" "$T" -f /dev/null new-session -d -s hub -n hub-window -x 120 -y 40 'exec sleep 600' || {
  echo "FAIL: could not start the fixture tmux server" >&2
  exit 1
}
[ "$("$T" display-message -p '#{socket_path}')" = "$sock" ] || {
  echo "FAIL: the fixture tmux did not resolve to its own socket" >&2
  exit 1
}

window_open() { "$T" list-windows -a -F '#{window_id}' | grep -qx -- "$1"; }
pane_open() { "$T" list-panes -a -F '#{pane_id}' | grep -qx -- "$1"; }
row_field() { awk -F '\t' -v k="$2" '$1 == k { print $2; exit }' "$(rowfile "$1")"; }
row_there() { [ -e "$(rowfile "$1")" ]; }
# split <window>: an operator's own pane in it; sets SPLIT_PANE and SPLIT_PID.
split() {
  SPLIT_PANE='' SPLIT_PID=''
  read -r SPLIT_PANE SPLIT_PID <<EOF
$("$T" split-window -P -F '#{pane_id} #{pane_pid}' -t "$1" 'exec sleep 600')
EOF
  [ -n "$SPLIT_PID" ] && kill -0 "$SPLIT_PID" 2>/dev/null || fail "fixture: no second pane in $1"
}
split_runs() { kill -0 "$SPLIT_PID" 2>/dev/null && pane_open "$SPLIT_PANE"; }
# launch_tmux <kind> <scope>: a real launch on the tmux rung; sets NAME, WIN
# and PANE (the window's one pane, before anything is split into it).
launch_tmux() {
  run mission-control-launch.sh launch --program alpha --kind "$1" --scope "$2" --brief "$tmp/brief.md" --backend tmux --cwd "$repo"
  [ "$RC" = 0 ] || fail "fixture: the $1 launch exited $RC: $OUT $ERR"
  NAME=$(printf '%s\n' "$OUT" | awk -F '\t' '$2 == "name" { print $3 }')
  WIN=$(row_field "$NAME" handle)
  PANE=$("$T" display-message -p -t "$WIN" '#{pane_id}')
  window_open "$WIN" || fail "fixture: $NAME has no window"
}
# seed <name> <row pane>: a window named <name> and the row a tmux launch
# leaves for it, for the cases that need no launch of their own; <row pane> is
# yes, or no for a row written by a launcher that recorded no pane id. Sets
# NAME, WIN and PANE.
seed() {
  NAME="mc-alpha-tower-$1"
  read -r WIN PANE SRV <<EOF
$("$T" new-window -d -P -F '#{window_id} #{pane_id} #{pid}.#{start_time}' -t hub: -n "$NAME" 'exec sleep 600')
EOF
  mkdir -p "$fleet/mission-control/sessions"
  {
    printf 'format\t1\nname\t%s\nstate\tlaunched\ntoken\tt\npid\t1\nprogram\talpha\n' "$NAME"
    printf 'owner\tmission-control:alpha\nkind\ttower\nscope\ts\nbackend\ttmux\nhandle\t%s\nserver\t%s\n' "$WIN" "$SRV"
    [ "$2" = no ] || printf 'pane\t%s\n' "$PANE"
    printf 'profile\ttower\ntier\t-\nreserved\t-\nbrief\t-\ncwd\t-\ntask\t-\nprimary\t-\nmarker\t-\nlaunched\t0\n'
  } >"$(rowfile "$NAME")"
}
retire() { run mission-control-launch.sh retire "$1"; }
# no_ids <name>: strip its row to one that records no window, server or pane, as
# a launch that died before it could does.
no_ids() {
  printf 'format\t1\nname\t%s\nstate\tlaunching\ntoken\tx\npid\t1\nbackend\ttmux\nhandle\t-\n' "$1" >"$(rowfile "$1")"
}
# act_line <window>: the launcher's line in ERR that asks for that window to be
# closed, cut where the shortest reader cuts it.
act_line() { printf '%s\n' "$ERR" | grep -F "left $1 open: close it" | cut -c1-200; }
# asks <label> <window> <name>: what to do comes whole, before any reason.
asks() {
  case $(act_line "$2") in
    *"left $2 open: close it, or rename it only if the session in it has ended, then retire $3"*) ok "$1" ;;
    *) fail "$1: $ERR" ;;
  esac
}
# asks_both <label> <window> <window> <name> <text>: one line names both.
asks_both() {
  ab_want="open: close each, or rename one only if the session is not running in it, then retire $4"
  case $5 in
    *"left $2 $3 $ab_want"* | *"left $3 $2 $ab_want"*) ok "$1" ;;
    *) fail "$1: $5" ;;
  esac
}
# held <label> <name>: the last retire closed and released nothing.
held() {
  [ "$RC" = 1 ] && row_there "$2" && [ "${OUT##*released=}" = "-	held=pane,registry,attention,row" ] && ok "$1" \
    || fail "$1: rc $RC, $OUT, $ERR"
}
# spared <label> <name>: a later launch of <name> died before its row recorded
# a window, while the operator's pane is alone in the one an earlier retire
# left open: its retire closes nothing, and releases the row once that window is
# gone.
spared() {
  no_ids "$2"
  retire "$2"
  held "$1" "$2"
  split_runs || fail "$1: the operator's pane was closed: $OUT $ERR"
  asks "and asks for the window" "$("$T" display-message -p -t "$SPLIT_PANE" '#{window_id}')" "$2"
  "$T" kill-pane -t "$SPLIT_PANE"
  retire "$2"
  [ "$RC" = 0 ] && ! row_there "$2" && ok "and a retire after the window is gone releases the row" || fail "the retire of $2 with no window: rc $RC, $OUT, $ERR"
}

# --- A window holding only the session's pane still closes.
seed plain yes
retire "$NAME"
[ "$RC" = 0 ] && ! window_open "$WIN" && ! row_there "$NAME" && ok "a window holding only the session's pane closes with it" \
  || fail "the plain retire: rc $RC, $OUT, $ERR"
case $ERR in *"left @"*) fail "the plain retire named a window left open: $ERR" ;; *) ok "and no window is said to stay open" ;; esac

# --- A server that does not answer: nothing is closed, and the row is held.
seed deaf yes
: >"$tmp/deaf"
retire "$NAME"
rm -f "$tmp/deaf"
[ "$RC" = 1 ] && pane_open "$PANE" && row_there "$NAME" && ok "a server that does not answer keeps the pane and the row" \
  || fail "the unanswered retire: rc $RC, $OUT, $ERR"
"$T" kill-pane -t "$PANE"

# --- A failed launch that may have left a window it cannot name: nothing is
# closed. Its row records no pane, whatever tmux_pane the caller's environment
# holds.
: >"$tmp/bad-id"
tmux_pane=%999 run mission-control-launch.sh launch --program alpha --kind tower --scope bad-id --brief "$tmp/brief.md" --backend tmux --cwd "$repo"
bad_rc=$RC bad_err=$ERR bad_win=$(cat "$tmp/bad-window")
run mission-control-launch.sh name --program alpha --kind tower --scope bad-id
bad_name=$OUT
[ "$bad_rc" = 1 ] && [ "$("$T" display-message -p -t "$bad_win" '#{window_panes}')" = 2 ] && row_there "$bad_name" \
  && ok "a failed launch that may have left a window closes nothing and keeps the row" \
  || fail "the failed launch: rc $bad_rc, window '$bad_win', $bad_err"
[ "$(row_field "$bad_name" pane)" = - ] && ok "and its row takes no pane id from the environment" \
  || fail "the failed launch recorded pane '$(row_field "$bad_name" pane)'"
# The queue drain keeps the last line alone, cut.
case $(printf '%s\n' "$bad_err" | tail -n 1 | cut -c1-200) in
  *"close window $bad_win, or rename it only if the session in it has ended, then retire $bad_name"*) ok "and its last line opens with what to do" ;;
  *) fail "the failed launch did not say what to do first: $bad_err" ;;
esac
"$T" kill-pane -t "$("$T" list-panes -t "$bad_win" -F '#{pane_id}' | head -n 1)"
retire "$bad_name"
held "the retire it asks for holds while the window stands, the session's own pane gone" "$bad_name"
window_open "$bad_win" && ok "and spares the pane left alone in it" || fail "the retire of the failed launch closed $bad_win: $OUT $ERR"
asks "and says what to do first" "$bad_win" "$bad_name"
"$T" kill-window -t "$bad_win"
retire "$bad_name"
[ "$RC" = 0 ] && ! row_there "$bad_name" && ok "and releases the row once the window is gone" || fail "the retire after $bad_win went: rc $RC, $OUT, $ERR"

# With a window of that name already open, the same failure names both.
run mission-control-launch.sh name --program alpha --kind tower --scope bad-pair
pair_name=$OUT
pair_old=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n "$pair_name" 'exec sleep 600')
: >"$tmp/bad-id"
run mission-control-launch.sh launch --program alpha --kind tower --scope bad-pair --brief "$tmp/brief.md" --backend tmux --cwd "$repo"
pair_new=$(cat "$tmp/bad-window")
[ "$RC" = 1 ] && [ "$pair_new" != "$bad_win" ] && window_open "$pair_old" && window_open "$pair_new" && row_there "$pair_name" \
  && ok "a failed launch beside a window of its name closes neither" || fail "the failed launch beside $pair_old: rc $RC, $OUT, $ERR"
pair_last=$(printf '%s\n' "$ERR" | tail -n 1)
pair_want="or rename one only if the session is not running in it, then retire $pair_name"
case $(printf '%s\n' "$pair_last" | cut -c1-200) in
  *"close windows $pair_old $pair_new, $pair_want"* | *"close windows $pair_new $pair_old, $pair_want"*) ok "and its last line opens with both and what to do" ;;
  *) fail "the failed launch did not name both windows first: $ERR" ;;
esac
case $pair_last in
  *"may have created a window of that name") ok "and says one of that name may be its own" ;;
  *) fail "the failed launch's reason: $pair_last" ;;
esac
"$T" kill-window -t "$pair_old"
"$T" kill-window -t "$pair_new"
rm -f "$(rowfile "$pair_name")"

# --- A launch that cannot complete its row, its window split already.
# bad_row <scope> <mode>: such a launch; sets NAME, WIN, PANE, SPLIT_PANE and
# SPLIT_PID, and leaves the launch's result in RC, OUT and ERR.
bad_row() {
  rm -f "$tmp/row-block" "$tmp/bad-row-made" "$tmp/bad-row-split"
  run mission-control-launch.sh name --program alpha --kind tower --scope "$1"
  NAME=$OUT
  printf '%s\n' "$2" >"$tmp/bad-row"
  run mission-control-launch.sh launch --program alpha --kind tower --scope "$1" --brief "$tmp/brief.md" --backend tmux --cwd "$repo"
  WIN='' PANE='' SPLIT_PANE='' SPLIT_PID=''
  read -r WIN _ PANE _ <"$tmp/bad-row-made"
  read -r SPLIT_PANE SPLIT_PID <"$tmp/bad-row-split"
  [ -n "$PANE" ] && [ -s "$tmp/row-block" ] && split_runs || fail "fixture: the launch of $NAME met no failing row write: $OUT $ERR"
  chmod 700 "$fleet/mission-control/sessions"
  rmdir "$(cat "$tmp/row-block")" 2>/dev/null
  rm -f "$tmp/deaf-pane"
}
bad_row row-stopped always
[ "$RC" = 1 ] && split_runs && ! pane_open "$PANE" && ! row_there "$NAME" && ok "a launch that cannot complete its row stops its session and spares a pane split in" \
  || fail "the launch with no row: rc $RC, $OUT, $ERR"
case $ERR in *"left $WIN open"*) ok "and names the window" ;; *) fail "the launch with no row said nothing of the window: $ERR" ;; esac
spared "and a later retire of that name holds rather than close the spared pane" "$NAME"

chmod 500 "$fleet/mission-control/sessions"
if hermetic_access_denied w "$fleet/mission-control/sessions"; then
  chmod 700 "$fleet/mission-control/sessions"
  bad_row row-stuck stuck
  [ "$RC" = 1 ] && split_runs && ! pane_open "$PANE" && row_there "$NAME" || fail "fixture: the stuck launch: rc $RC, $OUT, $ERR"
  spared "as does the retire of a row that launch could not remove" "$NAME"
else
  chmod 700 "$fleet/mission-control/sessions"
  ok "skip: mode 500 does not stop this user removing a row, so no launch met one it could not remove"
fi

# With tmux silent on the pane too, nothing is closed and the launch asks for a
# retire, which has to know the window and pane.
: >"$tmp/deaf-pane"
bad_row row-unsaid once
[ "$RC" = 1 ] && split_runs && pane_open "$PANE" && [ "$(row_field "$NAME" handle)/$(row_field "$NAME" pane)" = "$WIN/$PANE" ] && tmux_srv=$(row_field "$NAME" server) \
  && [ "$tmux_srv" = "$("$T" display-message -p '#{pid}.#{start_time}')" ] && ok "a launch that asks for a retire records its window, server and pane first" \
  || fail "the unproven launch: rc $RC, row $(cat "$(rowfile "$NAME")" 2>/dev/null), $ERR"
case $(printf '%s\n' "$ERR" | tail -n 1) in *": retire $NAME: "*) ok "and asks for that retire" ;; *) fail "the unproven launch asked for no retire: $ERR" ;; esac
retire "$NAME"
[ "$RC" = 0 ] && split_runs && ! pane_open "$PANE" && ! row_there "$NAME" && ok "and that retire closes the session's pane and spares the operator's" \
  || fail "the retire an unproven launch asks for: rc $RC, $OUT, $ERR"
"$T" kill-pane -t "$SPLIT_PANE"

# The second write failing too: the row cannot name the window, so the message
# does.
: >"$tmp/deaf-pane"
bad_row row-lacking always
[ "$RC" = 1 ] && row_there "$NAME" && [ "$(row_field "$NAME" handle)" = - ] && ok "a launch that cannot record its window either keeps the row" \
  || fail "the launch with a row lacking its window: rc $RC, $ERR"
case $(printf '%s\n' "$ERR" | tail -n 1 | cut -c1-200) in
  *"close window $WIN, or rename it only if the session in it has ended, then retire $NAME"*) ok "and names the window and what to do first" ;;
  *) fail "the launch did not say what to do about its window: $ERR" ;;
esac
retire "$NAME"
held "and a retire of it closes nothing" "$NAME"
"$T" kill-window -t "$WIN"
rm -f "$(rowfile "$NAME")"

# --- A pane the operator split in survives a retire; the session's closes.
launch_tmux tower split
[ "$(row_field "$NAME" pane)" = "$PANE" ] && ok "a tmux launch records the pane it created" \
  || fail "the row records pane '$(row_field "$NAME" pane)', not $PANE"
split "$WIN"
retire "$NAME"
split_runs && ok "a retire leaves the operator's pane and its command running" || fail "the retire killed the operator's pane: $OUT $ERR"
[ "$RC" = 0 ] && ! pane_open "$PANE" && ! row_there "$NAME" && ok "and closes the session's own pane and its row" \
  || fail "the split retire: rc $RC, pane open: $(pane_open "$PANE" && echo yes || echo no), $OUT, $ERR"
case $ERR in *"left $WIN open"*) ok "and says the window stays open" ;; *) fail "the split retire said nothing of the window: $ERR" ;; esac
spared "a later retire of the same name holds rather than close the pane the first one spared" "$NAME"

# --- tmux silent on the window once the session's pane has closed: only the
# word on the window is lost, since the pane is known to be gone.
seed unsaid yes
split "$WIN"
: >"$tmp/deaf-window"
retire "$NAME"
[ ! -e "$tmp/deaf-window" ] || fail "fixture: the retire never asked about the window"
[ "$RC" = 0 ] && split_runs && ! pane_open "$PANE" && ! row_there "$NAME" && ok "a retire tmux does not answer about the window still releases the row of a closed pane" \
  || fail "the unsaid retire: rc $RC, $OUT, $ERR"
rm -f "$tmp/deaf-window"
"$T" kill-pane -t "$SPLIT_PANE"

# --- The session's pane already gone: what is left is the operator's.
seed exited yes
split "$WIN"
"$T" kill-pane -t "$PANE"
retire "$NAME"
[ "$RC" = 0 ] && split_runs && ! row_there "$NAME" && ok "a window whose session already exited keeps the operator's pane, even alone in it" \
  || fail "the exited retire: rc $RC, $OUT, $ERR"

# --- A pane split in between the check and the close.
seed race yes
rm -f "$tmp/race.pid"
printf '%s\n' "$WIN" >"$tmp/race"
retire "$NAME"
race_pid=$(cat "$tmp/race.pid")
[ "$RC" = 0 ] && [ -n "$race_pid" ] && kill -0 "$race_pid" 2>/dev/null && ! pane_open "$PANE" \
  && ok "a pane split in between the check and the close survives it" || fail "the racing split: rc $RC, pid '$race_pid', $OUT, $ERR"

# --- A row naming a pane that is not in its own window.
seed astray yes
twin=$("$T" new-window -d -P -F '#{window_id} #{pane_id}' -t hub: -n "$NAME" 'exec sleep 600')
twin_pane=${twin#* }
astray_row() {
  awk -F '\t' -v OFS='\t' -v p="$twin_pane" '$1 == "pane" { $2 = p } { print }' "$(rowfile "$NAME")" >"$tmp/oldrow" \
    && cat "$tmp/oldrow" >"$(rowfile "$NAME")"
}
astray_row
RUN_TMUX_PANE=$twin_pane retire "$NAME"
[ "$RC" = 3 ] && pane_open "$twin_pane" && row_there "$NAME" && ok "a retire run from the recorded pane is refused, whatever window it is in" \
  || fail "the retire from its own pane: rc $RC, $OUT, $ERR"
[ -e "$(rowfile "$NAME")" ] || {
  seed astray yes
  astray_row
}
retire "$NAME"
pane_open "$twin_pane" && ok "a recorded pane found in another window of the same name is not closed" || fail "the astray retire closed $twin_pane: $OUT $ERR"
case $ERR in *"not closing $twin_pane"*) ok "and the retire says so" ;; *) fail "the astray retire gave no reason: $ERR" ;; esac
case $ERR in *"left $WIN open"*) ok "and that the recorded window stays open" ;; *) fail "the astray retire said nothing of $WIN: $ERR" ;; esac
"$T" kill-window -t "${twin%% *}" 2>/dev/null
"$T" kill-window -t "$WIN" 2>/dev/null

# --- The caller's own pane id, recorded by a server that is gone: the id was
# issued again, so the retire is not one of the caller's own session.
seed reissued yes
own_pane=$("$T" display-message -p -t hub:hub-window '#{pane_id}')
awk -F '\t' -v OFS='\t' -v p="$own_pane" '$1 == "pane" { $2 = p } $1 == "server" { sub(/[.].*/, ".1", $2) } { print }' "$(rowfile "$NAME")" >"$tmp/oldrow" \
  && cat "$tmp/oldrow" >"$(rowfile "$NAME")"
RUN_TMUX_PANE=$own_pane retire "$NAME"
[ "$RC" = 0 ] && pane_open "$own_pane" && window_open "$WIN" && ! row_there "$NAME" && ok "a row whose pane id an earlier server issued is retired from the pane that has it now, closing nothing" \
  || fail "the reissued retire: rc $RC, $OUT, $ERR"
"$T" kill-window -t "$WIN" 2>/dev/null

# --- A row that records no pane id closes nothing, whatever the window holds.
seed old-one no
retire "$NAME"
held "a row with no pane id holds while a window has the session's name" "$NAME"
pane_open "$PANE" && ok "and does not close it, even over one pane" || fail "the old one-pane retire closed $PANE: $OUT $ERR"
asks "and says what to do first" "$WIN" "$NAME"
case $ERR in *"left $WIN open: "*"records no tmux pane id"*) ok "and then why" ;; *) fail "the old retire gave no reason: $ERR" ;; esac
"$T" kill-window -t "$WIN"
retire "$NAME"
[ "$RC" = 0 ] && ! row_there "$NAME" && ok "and a later retire releases the row once the window is gone" || fail "the old retry: rc $RC, $OUT, $ERR"

seed old-two no
split "$WIN"
"$T" kill-pane -t "$PANE"
retire "$NAME"
held "it holds as well over the operator's pane alone" "$NAME"
split_runs && ok "which keeps running" || fail "the old two-pane retire killed the operator's pane: $OUT $ERR"
: >"$tmp/deaf"
retire "$NAME"
rm -f "$tmp/deaf"
held "and when tmux does not list its windows" "$NAME"
case $ERR in *"tmux did not list"*) ok "saying so" ;; *) fail "the unlisted retire gave no reason: $ERR" ;; esac
"$T" rename-window -t "$WIN" operator-s-own
retire "$NAME"
[ "$RC" = 0 ] && split_runs && ! row_there "$NAME" && ok "and a rename releases the row, the operator's pane still running" || fail "the renamed retire: rc $RC, $OUT, $ERR"
"$T" kill-window -t "$WIN"

# --- Two windows of one name: each is named.
seed by-name-two no
no_ids "$NAME"
other=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n "$NAME" 'exec sleep 600')
retire "$NAME"
held "a row with no window id holds over two windows of its name" "$NAME"
window_open "$WIN" && window_open "$other" && ok "and closes neither" || fail "the two-window retire closed one: $OUT $ERR"
asks_both "and asks for both in one line" "$WIN" "$other" "$NAME" "$ERR"
"$T" kill-window -t "$WIN"
"$T" kill-window -t "$other"
rm -f "$(rowfile "$NAME")"

# --- The handover: a predecessor on tmux whose window the operator split.
run mc-rules.sh add alpha --text "Never hand the operator a pane" --subject panes --source "operator, fixture" --date 2026-10-26
[ "$RC" = 0 ] || fail "fixture: the rule was not added: $ERR"
run mc-kb.sh init --program alpha
[ "$RC" = 0 ] || fail "fixture: the knowledge base was not initialised: $ERR"
run mc-rules.sh load alpha
digest=$(printf '%s\n' "$OUT" | sed -n 's/.*, digest \([0-9a-f]*\) -->.*/\1/p' | head -n 1)
printf '%s\n' "item q-1" >"$tmp/picture"
launch_tmux mission-control gen-split
pred=$NAME pred_win=$WIN pred_pane=$PANE
ho resume --program alpha --kind registry --session "$pred" --pid "$("$T" display-message -p -t "$PANE" '#{pane_pid}')" \
  --picture "$tmp/picture" --digest "$digest" --durable "$tmp/picture" --window 1s --exit-wait 2s
[ "$RC" = 0 ] || fail "fixture: the predecessor's resume exited $RC: $OUT $ERR"
# hand_over: split the window of $pred, then hand over to a new successor;
# sets succ, and leaves the take's result in RC, OUT and ERR.
hand_over() {
  split "$pred_win"
  ho write --program alpha --session "$pred" --picture "$tmp/picture" --digest "$digest"
  [ "$RC" = 0 ] || fail "fixture: the handover file was not written: $OUT $ERR"
  led=$(col handover 3)
  ho launch --program alpha --brief "$tmp/brief.md" --handover --backend tmux
  [ "$RC" = 0 ] || fail "fixture: the handover launch exited $RC: $OUT $ERR"
  succ=$(col successor 2)
  ho verify --program alpha --session "$succ" --picture "$tmp/picture" --digest "$digest" --ledger "$led"
  [ "$RC" = 0 ] || fail "fixture: the successor's verify exited $RC: $OUT $ERR"
  ho take --program alpha --session "$succ" --window 1s --exit-wait 2s \
    --pid "$("$T" display-message -p -t "$(row_field "$succ" pane)" '#{pane_pid}')"
}
hand_over
split_runs && ok "a handover take leaves the operator's pane and its command running" || fail "the take killed the operator's pane: $OUT $ERR"
[ "$RC" = 0 ] && ! pane_open "$pred_pane" && ! row_there "$pred" && ok "and closes the predecessor's own pane and row" \
  || fail "the take: rc $RC, $OUT, $ERR"
case $ERR in *"left $pred_win open: "*) ok "and says the window stays open" ;; *) fail "the take said nothing of the window: $ERR" ;; esac
# The next handover's retire is only partial: a directory stands where the
# fleet marker was, so that record cannot be released.
pred=$succ pred_win=$(row_field "$succ" handle) pred_pane=$(row_field "$succ" pane)
rm -f "$fleet/dispatch-markers/$pred_win"
mkdir -p "$fleet/dispatch-markers/$pred_win/held"
hand_over
[ "$RC" = 1 ] && split_runs && ! pane_open "$pred_pane" && row_there "$pred" && ok "a take whose retire is partial still closes only the predecessor's pane" \
  || fail "the partial take: rc $RC, $OUT, $ERR"
case $ERR in *"left $pred_win open"*) ok "and still says the window stays open" ;; *) fail "the partial take said nothing of the window: $ERR" ;; esac
# A predecessor whose row, from an older launcher, records no pane id.
pred=$succ pred_win=$(row_field "$succ" handle) pred_pane=$(row_field "$succ" pane)
grep -v '^pane	' "$(rowfile "$pred")" >"$tmp/oldrow" && cat "$tmp/oldrow" >"$(rowfile "$pred")"
twin=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n "$pred" 'exec sleep 600')
hand_over
[ "$RC" = 1 ] && split_runs && pane_open "$pred_pane" && row_there "$pred" && ok "a take over a predecessor with no pane id closes nothing and holds its row" \
  || fail "the held take: rc $RC, $OUT, $ERR"
[ "$(col took 2)" = "$succ" ] && ok "and the successor took the name all the same" || fail "the held take did not move the name: $OUT $ERR"
[ "$(col retire 3)" = partial ] && ok "the retire reported as partial" || fail "the held take's retire: $OUT"
holder_is "and holds it" "$succ"
asks_both "and the item raised names every window to close" "$pred_win" "$twin" "$pred" "$(events_of handover-retire-failed | tail -n 1)"
[ -z "$(events_of handover-predecessor-alive)" ] && ok "and is the only item" \
  || fail "the held take also said a retired session still runs: $(events_of handover-predecessor-alive)"
"$T" kill-window -t "$pred_win"
"$T" kill-window -t "$twin"
retire "$pred"
[ "$RC" = 0 ] && ! row_there "$pred" && ok "and a retire once the window is closed releases the row" || fail "the retire after the held take: rc $RC, $OUT, $ERR"
window_open "$("$T" display-message -p -t hub:hub-window '#{window_id}')" && ok "no other window was touched" || fail "the hub window died"

[ "$failures" -eq 0 ] || {
  echo "$suite: $failures failure(s)" >&2
  exit 1
}
echo "$suite: all passed"
