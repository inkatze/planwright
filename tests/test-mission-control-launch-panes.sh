#!/bin/bash
# Tests for how a tmux session's close treats panes its launch did not create
# (scripts/mission-control-launch.sh retire, scripts/mc-handover.sh take): a
# pane the operator split into a session's window outlives that session, and a
# row that cannot name its pane closes a window only when tmux shows that this
# session's launch started every pane in it.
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

# A mise shim reads its configuration from HOME, which the cases replace, so the
# tool behind one is named instead.
if ! host_tmux=$(mise which tmux 2>/dev/null || command -v tmux 2>/dev/null); then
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
#   moved        a pane to move to the hub's window in front of the next
#                conditional close
#   deaf         every query fails while it exists, as an unreachable server's
#   deaf-panes   the next listing of panes fails, or the next one after a
#                conditional close when the file says closed
#   deaf-server  the next query of the server's identity alone fails
#   deaf-window  the next look at a window's pin fails
#   deaf-pane    the next look at a pane's pin fails
#   bad-id       the next window is created, split (unless the file says alone)
#                and reported under an unusable id, its real one left in
#                bad-window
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
if [ "\$1" = if-shell ] && [ -s '$tmp/moved' ]; then
  t join-pane -d -s "\$(cat '$tmp/moved')" -t hub:hub-window
  rm -f '$tmp/moved'
fi
if [ "\$1" = if-shell ] && [ -s '$tmp/deaf-panes' ]; then : >'$tmp/deaf-panes'; fi
if [ -e '$tmp/deaf' ]; then
  case "\$1" in display-message | list-windows | list-panes) echo 'lost server' >&2; exit 1 ;; esac
fi
if [ "\$1" = list-panes ] && [ -e '$tmp/deaf-panes' ] && [ ! -s '$tmp/deaf-panes' ]; then
  rm -f '$tmp/deaf-panes'
  echo 'lost server' >&2
  exit 1
fi
if [ "\$*" = 'display-message -p #{pid}.#{start_time}' ] && [ -e '$tmp/deaf-server' ]; then
  rm -f '$tmp/deaf-server'
  echo 'lost server' >&2
  exit 1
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
  bad=\$(cat '$tmp/bad-id')
  rm -f '$tmp/bad-id'
  made=\$(t "\$@")
  [ "\$bad" = alone ] || t split-window -d -t "\${made%% *}" 'exec sleep 600'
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
# started_as <window name> <session name>: a window whose pane was started the
# way the tmux rung starts that session (scripts/offload-dispatch.sh); prints
# its window, pane and server. tmux takes a new pane's PATH from the client that
# asks for it, so the shim is on this one's.
started_as() {
  # shellcheck disable=SC2016 # the spawned shell expands them
  PATH="$tmp/bin:$PATH" "$T" new-window -d -P -F '#{window_id} #{pane_id} #{pid}.#{start_time}' -t hub: -n "$1" \
    /bin/sh -c 'p=$(cat -- "$1") || exit 1; shift; exec "$@" -- "$p"' \
    offload-worker "$tmp/brief.md" env claude --settings x --name "$2"
}
# seed <name> <row pane> [<session>]: a window named for the session <name> and
# the row a tmux launch leaves for it, for the cases that need no launch of
# their own; <row pane> is yes, or no for a row written by a launcher that
# recorded no pane id; the pane was started as <session>, itself by default.
# Sets NAME, WIN and PANE.
seed() {
  NAME="mc-alpha-tower-$1"
  read -r WIN PANE SRV <<EOF
$(started_as "$NAME" "${3:-$NAME}")
EOF
  mkdir -p "$fleet/mission-control/sessions"
  {
    printf 'format\t1\nname\t%s\nstate\tlaunched\ntoken\tt\npid\t1\nprogram\talpha\n' "$NAME"
    printf 'owner\tmission-control:alpha\nkind\ttower\nscope\ts\nbackend\ttmux\nhandle\t%s\nserver\t%s\n' "$WIN" "$SRV"
    [ "$2" = no ] || printf 'pane\t%s\n' "$PANE"
    printf 'profile\ttower\ntier\t-\nreserved\t-\nbrief\t%s\ncwd\t-\ntask\t-\nprimary\t-\nmarker\t-\nlaunched\t0\n' "$tmp/brief.md"
  } >"$(rowfile "$NAME")"
}
retire() { run mission-control-launch.sh retire "$1"; }
# died_early <name>: turn a real launch's row into the one it reserved, as a
# launcher that died before it recorded the window leaves it.
died_early() {
  row_set "$1" state launching
  for f in handle server pane; do row_set "$1" "$f" -; done
}
# kept_record <label> <name> <marker> <copy>: the last retire closed the session,
# left its fleet record as the copy has it, and held registry and the row for it.
kept_record() {
  [ "$RC" = 1 ] && row_there "$2" && cmp -s "$3" "$4" && [ "${OUT##*released=}" = "pane,attention	held=registry,row" ] \
    && ok "$1" || fail "$1: rc $RC, $OUT, $ERR"
}
# no_ids <name>: strip its row to one that records no window, server or pane, as
# a launch that died before it could does. The brief is recorded from the start.
no_ids() {
  printf 'format\t1\nname\t%s\nstate\tlaunching\ntoken\tx\npid\t1\nbackend\ttmux\nhandle\t-\nbrief\t%s\n' "$1" "$tmp/brief.md" >"$(rowfile "$1")"
}
# row_set <name> <field> <value>: write that field of its row again.
row_set() {
  awk -F '\t' -v OFS='\t' -v k="$2" -v v="$3" '$1 == k { $2 = v } { print }' "$(rowfile "$1")" >"$tmp/setrow" \
    && cat "$tmp/setrow" >"$(rowfile "$1")"
}
# stays <label> <window> <why>: the last command said on one line that the window
# stays open, why, and that nobody has to do anything.
stays() {
  st_line=$(printf '%s\n' "$ERR" | grep -F "left $2 open: " | head -n 1)
  case $st_line in
    *"$3"*"nothing needs doing"*) ok "$1" ;;
    *) fail "$1: $ERR" ;;
  esac
  case $ERR in *"close it"* | *"close each"* | *"close window"* | *"rename"* | *kill-window*) fail "$1: it asks somebody to act: $ERR" ;; esac
}
# gone_closed <label> <name> <window>: the last retire closed the window and
# released the row.
gone_closed() {
  [ "$RC" = 0 ] && ! window_open "$3" && ! row_there "$2" && ok "$1" || fail "$1: rc $RC, $OUT, $ERR"
}
# held <label> <name>: the last retire closed and released nothing.
held() {
  [ "$RC" = 1 ] && row_there "$2" && [ "${OUT##*released=}" = "-	held=pane,registry,attention,row" ] && ok "$1" \
    || fail "$1: rc $RC, $OUT, $ERR"
}
# released <label> <name>: the last retire released the row.
released() {
  [ "$RC" = 0 ] && ! row_there "$2" && ok "$1" || fail "$1: rc $RC, $OUT, $ERR"
}
# spared <label> <name>: a later launch of <name> died before its row recorded
# a window or server, while the operator's pane is alone in the window an earlier
# retire left open: its retire leaves that pane alone, and holds the row until
# the window is gone.
spared() {
  no_ids "$2"
  retire "$2"
  held "$1" "$2"
  split_runs && ok "and it keeps running" || fail "$1: the pane was closed: $OUT $ERR"
  stays "saying why the row is held" "$("$T" display-message -p -t "$SPLIT_PANE" '#{window_id}')" "nothing records which tmux server"
  "$T" kill-pane -t "$SPLIT_PANE"
  retire "$2"
  released "and is released once that window is gone" "$2"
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
  *": retire $bad_name later: the tmux rung did not start it, but may have created a window left open ($bad_win)"*) ok "and its last line opens with the retire and names the window" ;;
  *) fail "the failed launch did not name its window: $bad_err" ;;
esac
ERR=$bad_err
stays "and an earlier one says why it stays open" "$bad_win" "holds the session's pane"
"$T" kill-pane -t "$("$T" list-panes -t "$bad_win" -F '#{pane_id}' | head -n 1)"
retire "$bad_name"
held "the retire it asks for holds the row over the pane left alone there, the launch having recorded no server" "$bad_name"
window_open "$bad_win" && ok "and spares that pane" || fail "the retire of the failed launch closed $bad_win: $OUT $ERR"
stays "and says so" "$bad_win" "nothing records which tmux server"
"$T" kill-window -t "$bad_win"
retire "$bad_name"
released "and releases it once that window is gone" "$bad_name"

# The same failure with nothing split in: the window is the launch's alone.
printf 'alone\n' >"$tmp/bad-id"
run mission-control-launch.sh launch --program alpha --kind tower --scope bad-alone --brief "$tmp/brief.md" --backend tmux --cwd "$repo"
bad_rc=$RC bad_err=$ERR bad_win=$(cat "$tmp/bad-window")
run mission-control-launch.sh name --program alpha --kind tower --scope bad-alone
bad_name=$OUT
[ "$bad_rc" = 1 ] && ! window_open "$bad_win" && ! row_there "$bad_name" && ok "a failed launch closes the window it created when nothing else is in it, and gives up its name" \
  || fail "the failed launch alone in $bad_win: rc $bad_rc, $bad_err"
case $bad_err in *"retire $bad_name"*) fail "it asks for a retire all the same: $bad_err" ;; *) ok "asking for no retire" ;; esac

# With a window of that name already open, both may be the launch's, and the
# reason says which holds the session's pane.
run mission-control-launch.sh name --program alpha --kind tower --scope bad-pair
pair_name=$OUT
pair_old=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n "$pair_name" 'exec sleep 600')
: >"$tmp/bad-id"
run mission-control-launch.sh launch --program alpha --kind tower --scope bad-pair --brief "$tmp/brief.md" --backend tmux --cwd "$repo"
pair_new=$(cat "$tmp/bad-window")
[ "$RC" = 1 ] && [ "$pair_new" != "$bad_win" ] && window_open "$pair_old" && window_open "$pair_new" && row_there "$pair_name" \
  && ok "a failed launch beside a window of its name closes neither" || fail "the failed launch beside $pair_old: rc $RC, $OUT, $ERR"
case $(printf '%s\n' "$ERR" | tail -n 1) in
  *"a window left open ($pair_old $pair_new)"*) ok "and names both" ;;
  *) fail "the failed launch's last line: $ERR" ;;
esac
case $ERR in *"$pair_new: it holds the session's pane"*"nothing needs doing"*) ok "saying which holds its session" ;; *) fail "the failed launch did not tell the two apart: $ERR" ;; esac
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
[ ! -e "$fleet/dispatch-markers/$WIN" ] && ok "and leaves no fleet record to hold a later row of that name" || fail "the launch with no row left its fleet record"
"$T" kill-pane -t "$SPLIT_PANE"

chmod 500 "$fleet/mission-control/sessions"
if hermetic_access_denied w "$fleet/mission-control/sessions"; then
  chmod 700 "$fleet/mission-control/sessions"
  bad_row row-stuck stuck
  [ "$RC" = 1 ] && split_runs && ! pane_open "$PANE" && row_there "$NAME" || fail "fixture: the stuck launch: rc $RC, $OUT, $ERR"
  # The state a spared call below starts from, so its retires stand for this one's.
  [ "$(row_field "$NAME" handle)$(row_field "$NAME" server)$(row_field "$NAME" pane)" = --- ] && [ ! -e "$fleet/dispatch-markers/$WIN" ] \
    && ok "a row that launch could not remove records no window, server or pane, and no fleet record is left" \
    || fail "the stuck launch left the row $(cat "$(rowfile "$NAME")") and $(ls "$fleet/dispatch-markers")"
  "$T" kill-pane -t "$SPLIT_PANE"
  rm -f "$(rowfile "$NAME")"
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
# does, and a later retire finds the session by what started its pane.
: >"$tmp/deaf-pane"
bad_row row-lacking always
[ "$RC" = 1 ] && row_there "$NAME" && [ "$(row_field "$NAME" handle)" = - ] && ok "a launch that cannot record its window either keeps the row" \
  || fail "the launch with a row lacking its window: rc $RC, $ERR"
case $(printf '%s\n' "$ERR" | tail -n 1 | cut -c1-200) in
  *": retire $NAME: it started in $WIN, "*) ok "and names the window" ;;
  *) fail "the launch did not name its window: $ERR" ;;
esac
retire "$NAME"
held "a retire of it closes nothing while the operator's pane is beside the session's" "$NAME"
split_runs && pane_open "$PANE" && ok "and both keep running" || fail "the retire over a split window closed a pane: $OUT $ERR"
"$T" kill-pane -t "$SPLIT_PANE"
retire "$NAME"
[ "$RC" = 1 ] && ! window_open "$WIN" && row_there "$NAME" && [ "${OUT##*released=}" = "pane,attention	held=registry,row" ] \
  && ok "and the next one closes the window once the session is alone in it, and holds the row over its fleet record" \
  || fail "the retire of a session alone in its unrecorded window: rc $RC, $OUT, $ERR"
run fleet-registry-reconcile.sh
retire "$NAME"
released "which goes once the registry reconcile has taken that record" "$NAME"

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
spared "a later retire of the same name spares the pane the first one spared" "$NAME"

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

# --- A row that records no pane id: its window closes only when tmux shows that
# this session's launch started every pane in it.
seed old-one no
retire "$NAME"
gone_closed "a row with no pane id closes a window holding only the session's pane" "$NAME" "$WIN"
case $ERR in *"left @"*) fail "it named a window left open: $ERR" ;; *) ok "and no window is said to stay open" ;; esac

# The command line of a real launch is the one the check looks for.
launch_tmux tower old-real
awk -F '\t' '$1 != "pane"' "$(rowfile "$NAME")" >"$tmp/oldrow" && cat "$tmp/oldrow" >"$(rowfile "$NAME")"
retire "$NAME"
gone_closed "and so does the window of a real launch whose row lost its pane id" "$NAME" "$WIN"

# --- A launch that died after its dispatch was registered and before its row
# recorded a window. Nothing says whose window id the fleet record carries, so
# the retire leaves it, and says so, until the registry reconcile takes it.
launch_tmux tower died-early
died_early "$NAME"
marker="$fleet/dispatch-markers/$WIN"
[ -f "$marker" ] || fail "fixture: the launch left no fleet record at $marker"
cat "$marker" >"$tmp/marker-kept"
retire "$NAME"
kept_record "the fleet record of a launch that died early is reported held, with the row" "$NAME" "$marker" "$tmp/marker-kept"
window_open "$WIN" && fail "the launch that died early keeps its window: $OUT $ERR" || ok "and its window closes"
case $ERR in *"$NAME stays registered over its fleet record"*) ok "and stderr says what holds the row" ;; *) fail "nothing says what holds the row: $ERR" ;; esac
# One a session of that name left on another server is no less its.
awk -F '\t' -v OFS='\t' '{ sub(/ [0-9]+\.[0-9]+ /, " 1.1 "); print }' "$tmp/marker-kept" >"$marker"
cmp -s "$marker" "$tmp/marker-kept" && fail "fixture: the fleet record names no tmux server"
cat "$marker" >"$tmp/marker-other"
retire "$NAME"
kept_record "and so is one that names another tmux server" "$NAME" "$marker" "$tmp/marker-other"
cat "$tmp/marker-kept" >"$marker"
run fleet-registry-reconcile.sh
[ "$RC" = 0 ] && [ ! -e "$marker" ] || fail "fixture: the reconcile kept $marker: rc $RC, $OUT, $ERR"
retire "$NAME"
released "and the row goes once the registry reconcile has taken it" "$NAME"

# A record under the same window id that another session's dispatch wrote is not
# this one's: it is left alone and holds nothing.
launch_tmux tower died-first
died_early "$NAME"
marker="$fleet/dispatch-markers/$WIN"
sed "s/$NAME/$NAME-b/g" "$marker" >"$tmp/marker-kept"
cat "$tmp/marker-kept" >"$marker"
retire "$NAME"
gone_closed "another session's fleet record does not hold the row" "$NAME" "$WIN"
cmp -s "$marker" "$tmp/marker-kept" && ok "and stays as it was" || fail "the retire touched another session's fleet record: $OUT"
rm -f "$marker"

# The same line on another brief is a launch of that name from another fleet
# home; a row that records no brief cannot say which it is.
for other_brief in "$tmp/other/brief.md" -; do
  seed old-brief no
  row_set "$NAME" brief "$other_brief"
  retire "$NAME"
  held "a row recording the brief '$other_brief' keeps itself" "$NAME"
  pane_open "$PANE" && ok "and closes no session started on another" || fail "the retire on the brief '$other_brief' closed $PANE: $OUT $ERR"
  stays "saying it cannot tell" "$WIN" "cannot be told"
  "$T" kill-window -t "$WIN"
done
rm -f "$(rowfile "$NAME")"

seed old-dead no
"$T" set-option -w -t "$WIN" remain-on-exit on
kill "$("$T" display-message -p -t "$PANE" '#{pane_pid}')"
n=0
while [ "$("$T" display-message -p -t "$PANE" '#{pane_dead}')" != 1 ] && [ "$n" -lt 100 ]; do
  sleep 0.1
  n=$((n + 1))
done
retire "$NAME"
gone_closed "a pane kept after its session ended is still the session's" "$NAME" "$WIN"

# The operator's pane beside the session's.
seed old-mixed no
split "$WIN"
retire "$NAME"
held "the session's pane beside another keeps the row" "$NAME"
split_runs && pane_open "$PANE" && ok "and closes neither" || fail "the mixed retire closed a pane: $OUT $ERR"
stays "saying which pane is not the session's" "$WIN" "$SPLIT_PANE"
: >"$tmp/deaf"
retire "$NAME"
rm -f "$tmp/deaf"
held "and so does a tmux that does not list its windows" "$NAME"
case $ERR in *"tmux did not"*) ok "saying so" ;; *) fail "the unlisted retire gave no reason: $ERR" ;; esac
: >"$tmp/deaf-panes"
retire "$NAME"
[ ! -e "$tmp/deaf-panes" ] || fail "fixture: the retire never listed the panes"
held "or its panes" "$NAME"
case $ERR in *"tmux did not"*) ok "saying so too" ;; *) fail "the unlisted panes gave no reason: $ERR" ;; esac
: >"$tmp/deaf-server"
retire "$NAME"
[ ! -e "$tmp/deaf-server" ] || fail "fixture: the retire never asked which server answers"
held "or which server it is" "$NAME"
case $ERR in *"tmux did not say what it is"*) ok "saying that" ;; *) fail "the unnamed server gave no reason: $ERR" ;; esac
"$T" kill-pane -t "$PANE"
retire "$NAME"
[ "$RC" = 0 ] && split_runs && ! row_there "$NAME" && ok "the operator's pane alone releases the row and keeps running" \
  || fail "the retire over the operator's pane: rc $RC, $OUT, $ERR"
stays "in a window said to stay open" "$WIN" "no pane in it"
"$T" kill-window -t "$WIN"

# A split with no command of its own: tmux keeps nothing about it.
seed old-shell no
shell_pane=$("$T" split-window -d -P -F '#{pane_id}' -t "$WIN")
[ -z "$("$T" display-message -p -t "$shell_pane" '#{pane_start_command}')" ] || fail "fixture: the plain split has a start command"
retire "$NAME"
held "a plain shell beside the session's pane keeps the row" "$NAME"
pane_open "$shell_pane" && pane_open "$PANE" && ok "and closes neither" || fail "the retire beside a shell closed a pane: $OUT $ERR"
"$T" kill-pane -t "$PANE"
retire "$NAME"
held "a plain shell alone cannot be told from the session's, so the row stays" "$NAME"
pane_open "$shell_pane" && ok "and the shell keeps running" || fail "the retire closed the shell: $OUT $ERR"
stays "saying which pane" "$WIN" "$shell_pane"
"$T" kill-window -t "$WIN"
retire "$NAME"
[ "$RC" = 0 ] && ! row_there "$NAME" && ok "and a later retire releases the row once the window is gone" || fail "the retry with no window: rc $RC, $OUT, $ERR"

# A command that names the session, or quotes parts of its launch, is no launch.
seed old-named no
"$T" split-window -d -t "$WIN" "exec sleep 600 # offload-worker x --name $NAME y"
"$T" kill-pane -t "$PANE"
retire "$NAME"
held "a pane whose command only mentions the session keeps the row" "$NAME"
window_open "$WIN" && ok "and stays open" || fail "a pane that mentions the session was closed: $OUT $ERR"
"$T" kill-window -t "$WIN"
rm -f "$(rowfile "$NAME")"

# The session resumed by hand in its own pane: tmux keeps only the new command.
seed old-resumed no
"$T" respawn-pane -k -t "$PANE" 'exec sleep 600 # claude --resume some-id'
retire "$NAME"
held "a pane somebody resumed a session in keeps the row" "$NAME"
pane_open "$PANE" && ok "and stays open" || fail "a resumed session was closed: $OUT $ERR"
stays "saying it cannot tell" "$WIN" "cannot be told"
"$T" kill-window -t "$WIN"
rm -f "$(rowfile "$NAME")"

# A session whose name begins with this one's, and one this one's begins with.
for other_name in mc-alpha-tower-whole-2 mc-alpha-tower-who; do
  seed whole no "$other_name"
  retire "$NAME"
  held "$other_name's pane keeps $NAME's row, as any claude there does" "$NAME"
  window_open "$WIN" && pane_open "$PANE" && ok "and is not taken for $NAME's" || fail "the retire of $NAME closed $other_name's pane: $OUT $ERR"
  "$T" kill-window -t "$WIN"
  rm -f "$(rowfile "$NAME")"
done

# A pane split in between the look and the close.
seed old-race no
rm -f "$tmp/race.pid"
printf '%s\n' "$WIN" >"$tmp/race"
retire "$NAME"
race_pid=$(cat "$tmp/race.pid")
held "a pane split in between the look and the close keeps the row" "$NAME"
[ -n "$race_pid" ] && kill -0 "$race_pid" 2>/dev/null && pane_open "$PANE" && ok "and closes nothing" || fail "the racing split: pid '$race_pid', $OUT, $ERR"
stays "saying the window changed" "$WIN" "changed"
"$T" kill-window -t "$WIN"
rm -f "$(rowfile "$NAME")"

# The session's pane moved out in that same gap: its window is gone, not it.
seed old-left no
printf '%s\n' "$PANE" >"$tmp/moved"
retire "$NAME"
[ ! -e "$tmp/moved" ] && ! window_open "$WIN" || fail "fixture: the pane was not moved out of $WIN"
rm -f "$tmp/moved"
held "a session moved out of its window before the close keeps its row" "$NAME"
pane_open "$PANE" && ok "and keeps running" || fail "the retire of a session that moved closed $PANE: $OUT $ERR"
stays "saying where it is" "$("$T" display-message -p -t "$PANE" '#{window_id}')" "$PANE"
"$T" kill-pane -t "$PANE"
retire "$NAME"
[ "$RC" = 0 ] && ! row_there "$NAME" && ok "and is released once that pane is gone" || fail "the retire after the move: rc $RC, $OUT, $ERR"
seed old-left no
printf 'closed\n' >"$tmp/deaf-panes"
retire "$NAME"
[ ! -e "$tmp/deaf-panes" ] || fail "fixture: the retire never listed the panes after its close"
rm -f "$tmp/deaf-panes"
held "a tmux that does not list the panes after the close keeps the row" "$NAME"
case $ERR in *"tmux did not say"*) ok "saying so" ;; *) fail "the retire gave no reason: $ERR" ;; esac
retire "$NAME"
[ "$RC" = 0 ] && ! row_there "$NAME" && ok "until one that does" || fail "the retry after the close: rc $RC, $OUT, $ERR"
# With another window of its name left open, that one is still named.
seed old-left no
read -r other _ <<EOF
$(started_as "$NAME" "$NAME")
EOF
"$T" split-window -d -t "$other" 'exec sleep 600'
printf 'closed\n' >"$tmp/deaf-panes"
retire "$NAME"
[ ! -e "$tmp/deaf-panes" ] && ! window_open "$WIN" || fail "fixture: the retire closed no window before the listing failed"
rm -f "$tmp/deaf-panes"
held "and so it does beside a window left open" "$NAME"
stays "which it still names" "$other" "holds the session's pane"
"$T" kill-window -t "$other"
rm -f "$(rowfile "$NAME")"

# The session's pane moved out, the operator's left behind under its name.
seed old-moved no
split "$WIN"
"$T" break-pane -d -s "$PANE" -n elsewhere
moved_win=$("$T" display-message -p -t "$PANE" '#{window_id}')
retire "$NAME"
held "a session whose pane was moved to another window keeps its row" "$NAME"
split_runs && pane_open "$PANE" && ok "and nothing is closed" || fail "the retire of a moved session closed a pane: $OUT $ERR"
stays "saying where the session is" "$moved_win" "$PANE"
"$T" kill-window -t "$moved_win"
"$T" kill-window -t "$WIN"
rm -f "$(rowfile "$NAME")"

# No window left under the session's name, the session still running.
seed old-retitled no
"$T" rename-window -t "$WIN" elsewhere
retire "$NAME"
held "a session whose window was renamed keeps its row" "$NAME"
pane_open "$PANE" && ok "and keeps running" || fail "the retire of a renamed window closed $PANE: $OUT $ERR"
stays "saying where that session is" "$WIN" "$PANE"
"$T" kill-window -t "$WIN"
rm -f "$(rowfile "$NAME")"

# tmux silent once asked to close: the session may still run.
seed old-unsaid no
: >"$tmp/deaf-window"
retire "$NAME"
[ ! -e "$tmp/deaf-window" ] || fail "fixture: the retire never asked whether the window closed"
[ "$RC" = 1 ] && row_there "$NAME" && ok "a close tmux does not confirm keeps the row" || fail "the unconfirmed close: rc $RC, $OUT, $ERR"
stays "saying it is not known" "$WIN" "did not say"
"$T" kill-window -t "$WIN" 2>/dev/null
rm -f "$tmp/deaf-window" "$(rowfile "$NAME")"

# A retire run from inside the window it would close.
seed old-inside no
no_ids "$NAME"
RUN_TMUX_PANE=$PANE retire "$NAME"
held "a retire run inside the window it would close keeps the row" "$NAME"
window_open "$WIN" && ok "and the window" || fail "a retire closed the window it ran in: $OUT $ERR"
stays "saying so" "$WIN" "inside it"

# --- Several windows of one name: each is judged on its own.
"$T" kill-window -t "$WIN"
seed old-two no
other=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n "$NAME" 'exec sleep 600')
retire "$NAME"
[ "$RC" = 0 ] && ! window_open "$WIN" && window_open "$other" && ! row_there "$NAME" && ok "of two windows of one name the session's closes and the other stays" \
  || fail "the two-window retire: rc $RC, $OUT, $ERR"
stays "and is said to" "$other" "no pane in it"
"$T" kill-window -t "$other"
seed by-name-two no
no_ids "$NAME"
split "$WIN"
read -r other _ <<EOF
$(started_as "$NAME" "$NAME")
EOF
"$T" split-window -d -t "$other" 'exec sleep 600'
retire "$NAME"
held "two windows each holding another pane keep the row" "$NAME"
window_open "$WIN" && window_open "$other" && ok "and neither closes" || fail "the retire over two split windows closed one: $OUT $ERR"
case $ERR in
  *"left $WIN $other open: "* | *"left $other $WIN open: "*) ok "and one line names both" ;;
  *) fail "the two split windows are not named in one line: $ERR" ;;
esac
"$T" kill-window -t "$WIN"
"$T" kill-window -t "$other"
rm -f "$(rowfile "$NAME")"

# --- A server that is not the one the row records says nothing of a session on
# that one, whatever windows of its name it has.
for recorded in 1.1 -; do
  seed old-server no
  row_set "$NAME" server "$recorded"
  split "$WIN"
  "$T" kill-pane -t "$PANE"
  retire "$NAME"
  held "with '$recorded' for the server, a window that is not the session's keeps the row" "$NAME"
  split_runs && ok "and its pane" || fail "the retire on the server '$recorded' closed $SPLIT_PANE: $OUT $ERR"
  stays "saying it is about the server" "$WIN" "tmux server"
  "$T" kill-window -t "$WIN"
  retire "$NAME"
  released "and no such window releases it" "$NAME"
done
seed old-server no
row_set "$NAME" server 1.1
retire "$NAME"
held "a window that is all the session's, on a server the row does not record, keeps the row" "$NAME"
pane_open "$PANE" && ok "and is not closed" || fail "the retire on another server closed $PANE: $OUT $ERR"
stays "saying why" "$WIN" "is not the one $NAME was started on"
row_set "$NAME" server -
retire "$NAME"
gone_closed "a row recording no server closes it, which shows the session was there" "$NAME" "$WIN"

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
# hand_over [alone]: split the window of $pred, unless alone, then hand over to
# a new successor; sets succ, and leaves the take's result in RC, OUT and ERR.
hand_over() {
  [ "${1:-}" = alone ] || split "$pred_win"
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
[ "$(events_of handover-retire-failed | grep -c "$pred")" = 1 ] && [ -z "$(events_of worker-retire-held)" ] \
  && ok "and raises the failed retire, not the window, which held nothing" \
  || fail "the partial take raised: $(events_of handover-retire-failed) $(events_of worker-retire-held)"
# A predecessor whose row, from an older launcher, records no pane id.
pred=$succ pred_win=$(row_field "$succ" handle) pred_pane=$(row_field "$succ" pane)
grep -v '^pane	' "$(rowfile "$pred")" >"$tmp/oldrow" && cat "$tmp/oldrow" >"$(rowfile "$pred")"
twin=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n "$pred" 'exec sleep 600')
hand_over
[ "$RC" = 1 ] && split_runs && pane_open "$pred_pane" && row_there "$pred" && ok "a take over a predecessor with no pane id closes nothing and holds its row" \
  || fail "the held take: rc $RC, $OUT, $ERR"
case $(printf '%s\n' "$ERR" | grep -F "left $pred_win open: ") in
  *"nothing needs doing"*) fail "the take says nothing needs doing: $ERR" ;;
  *"retire $pred again by name"*) ok "and says on stderr that it may still run, and what to do" ;;
  *) fail "the held take's word on the window: $ERR" ;;
esac
[ "$(col took 2)" = "$succ" ] && ok "and the successor took the name all the same" || fail "the held take did not move the name: $OUT $ERR"
[ "$(col retire 3)" = partial ] && ok "the retire reported as partial" || fail "the held take's retire: $OUT"
holder_is "and holds it" "$succ"
held_event=$(events_of handover-retire-failed | grep "$pred")
case $held_event in
  *"$twin"*) fail "the event names a window that is not the predecessor's: $held_event" ;;
  *"nothing needs doing"*) fail "the event says nothing needs doing: $held_event" ;;
  *"retire $pred again by name"*"left $pred_win open: "*) ok "and an event says the predecessor may still run, in which window, and what to do" ;;
  *) fail "the held take's event: $held_event" ;;
esac
awk -F '\t' '$1 == "handover-retire-failed" && $2 == "failure" { f = 1 } END { exit !f }' "$repo_root/config/mc-event-classes.tsv" \
  && ok "which wakes mission control" || fail "handover-retire-failed is not a failure event"
[ "$(events_of handover-retire-failed | grep -c "$pred")" = 1 ] && [ -z "$(events_of handover-predecessor-alive)$(events_of worker-retire-held)" ] && ok "and is the only one" \
  || fail "the held take raised: $(events_of handover-retire-failed) $(events_of handover-predecessor-alive) $(events_of worker-retire-held)"
"$T" kill-window -t "$twin"
"$T" kill-pane -t "$SPLIT_PANE"
retire "$pred"
gone_closed "and a retire once the predecessor is alone in its window closes it" "$pred" "$pred_win"
# The same predecessor with nothing split in.
pred=$succ pred_win=$(row_field "$succ" handle)
grep -v '^pane	' "$(rowfile "$pred")" >"$tmp/oldrow" && cat "$tmp/oldrow" >"$(rowfile "$pred")"
hand_over alone
gone_closed "a take over a predecessor with no pane id closes a window holding only it" "$pred" "$pred_win"
window_open "$("$T" display-message -p -t hub:hub-window '#{window_id}')" && ok "no other window was touched" || fail "the hub window died"

[ "$failures" -eq 0 ] || {
  echo "$suite: $failures failure(s)" >&2
  exit 1
}
echo "$suite: all passed"
