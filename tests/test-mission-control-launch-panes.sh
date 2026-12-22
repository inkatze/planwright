#!/bin/bash
# Tests for how a tmux session's close treats panes its launch did not create
# (scripts/mission-control-launch.sh retire, scripts/mc-handover.sh take): a
# pane the operator split into a session's window outlives that session.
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
# PANE_RACE names a window split in front of the next conditional close, as an
# operator splitting between the close's look and its act would. While
# $tmp/deaf exists every query fails, as an unreachable server's do; with
# $tmp/deaf-window only the next look at a window's pin does. With
# $tmp/bad-id the next window is created, split and reported under an
# unusable id, its real one left in $tmp/bad-window. With $tmp/bad-row the next
# window is split and its launch cannot write its row again: a directory
# stands where the row's temporary file goes, until a deaf-window look when
# $tmp/bad-row says once; when it says stuck the registry turns read-only
# instead, so the row cannot be removed either.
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
if [ "\$1" = display-message ] && [ -e '$tmp/deaf-window' ]; then
  case "\$*" in
    *' -t @'*'#{window_name}'*)
      rm -f '$tmp/deaf-window'
      [ ! -s '$tmp/row-block' ] || [ "\$(cat '$tmp/bad-row-mode')" != once ] || rmdir "\$(cat '$tmp/row-block')"
      echo 'lost server' >&2
      exit 1
      ;;
  esac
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
# spared <label> <name>: a later launch of <name> died before its row recorded
# a window, so its retire looks for windows by name; the operator's pane, alone
# by now in the window an earlier retire left open, is not that launch's.
spared() {
  printf 'format\t1\nname\t%s\nstate\tlaunching\ntoken\tx\npid\t1\nbackend\ttmux\nhandle\t-\n' "$2" >"$(rowfile "$2")"
  retire "$2"
  [ "$RC" = 0 ] && split_runs && ! row_there "$2" && ok "$1" || fail "$1: rc $RC, $OUT, $ERR"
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

# --- A failed launch whose window was split already: not proven stopped. Its
# row records no pane, whatever tmux_pane the caller's environment holds.
: >"$tmp/bad-id"
tmux_pane=%999 run mission-control-launch.sh launch --program alpha --kind tower --scope bad-id --brief "$tmp/brief.md" --backend tmux --cwd "$repo"
bad_rc=$RC bad_err=$ERR bad_win=$(cat "$tmp/bad-window")
run mission-control-launch.sh name --program alpha --kind tower --scope bad-id
[ "$bad_rc" = 1 ] && window_open "$bad_win" && row_there "$OUT" && ok "a failed launch that leaves its split window open keeps the row" \
  || fail "the failed launch: rc $bad_rc, window '$bad_win', $bad_err"
[ "$(row_field "$OUT" pane)" = - ] && ok "and its row takes no pane id from the environment" \
  || fail "the failed launch recorded pane '$(row_field "$OUT" pane)'"
case $bad_err in *"could not be closed"*) ok "and says it could not be closed" ;; *) fail "the failed launch gave no reason: $bad_err" ;; esac

# The retire that message asks for: partial at first, a directory standing
# where the fleet marker would, then with the session alone in its window and
# the option set for every window.
bad_name=$OUT
mkdir -p "$fleet/dispatch-markers/$bad_win/held"
retire "$bad_name"
[ "$RC" = 1 ] && window_open "$bad_win" && row_there "$bad_name" && ok "a partial retire of it keeps the row" \
  || fail "the partial retire of the failed launch: rc $RC, $OUT, $ERR"
case $ERR in *"left $bad_win open"*) ok "and names the window" ;; *) fail "the partial retire said nothing of the window: $ERR" ;; esac
"$T" kill-pane -t "$("$T" list-panes -t "$bad_win" -F '#{pane_id}' | tail -n 1)"
rm -rf "$fleet/dispatch-markers/$bad_win"
"$T" set-option -gw @planwright_left_open 1
retire "$bad_name"
"$T" set-option -gwu @planwright_left_open
[ "$RC" = 0 ] && ! window_open "$bad_win" && ! row_there "$bad_name" && ok "and the next one closes the session's window, whatever the option's global value" \
  || fail "the retire a failed launch asks for: rc $RC, $OUT, $ERR"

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
  rm -f "$tmp/deaf-window"
}
bad_row row-stopped always
[ "$RC" = 1 ] && split_runs && ! pane_open "$PANE" && ! row_there "$NAME" && ok "a launch that cannot complete its row stops its session and spares a pane split in" \
  || fail "the launch with no row: rc $RC, $OUT, $ERR"
case $ERR in *"left $WIN open"*) ok "and names the window" ;; *) fail "the launch with no row said nothing of the window: $ERR" ;; esac
spared "and a later retire of that name does not close the spared pane" "$NAME"

chmod 500 "$fleet/mission-control/sessions"
if hermetic_access_denied w "$fleet/mission-control/sessions"; then
  chmod 700 "$fleet/mission-control/sessions"
  bad_row row-stuck stuck
  [ "$RC" = 1 ] && split_runs && ! pane_open "$PANE" && row_there "$NAME" || fail "fixture: the stuck launch: rc $RC, $OUT, $ERR"
  spared "nor does the retire of a row that launch could not remove" "$NAME"
else
  chmod 700 "$fleet/mission-control/sessions"
  ok "skip: mode 500 does not stop this user removing a row, so no launch met one it could not remove"
fi

# With tmux silent on the window too, the stop is not proven and the launch asks
# for a retire by name, which has to know the window and pane.
: >"$tmp/deaf-window"
bad_row row-unsaid once
[ "$RC" = 1 ] && split_runs && [ "$(row_field "$NAME" handle)/$(row_field "$NAME" pane)" = "$WIN/$PANE" ] && tmux_srv=$(row_field "$NAME" server) \
  && [ "$tmux_srv" = "$("$T" display-message -p '#{pid}.#{start_time}')" ] && ok "a launch that asks for a retire by name records its window, server and pane first" \
  || fail "the unproven launch: rc $RC, row $(cat "$(rowfile "$NAME")" 2>/dev/null), $ERR"
case $ERR in *"retire it by name"*) ok "and asks for that retire" ;; *) fail "the unproven launch asked for no retire: $ERR" ;; esac
retire "$NAME"
[ "$RC" = 0 ] && split_runs && ! row_there "$NAME" && ok "and that retire spares the operator's pane, alone in the window" \
  || fail "the retire an unproven launch asks for: rc $RC, $OUT, $ERR"

# The second write failing too: the row cannot help, so the message says so.
: >"$tmp/deaf-window"
bad_row row-lacking always
[ "$RC" = 1 ] && row_there "$NAME" && [ "$(row_field "$NAME" handle)" = - ] && ok "a launch that cannot record its window either keeps the row" \
  || fail "the launch with a row lacking its window: rc $RC, $ERR"
case $ERR in *"does not record its window $WIN or pane $PANE"*) ok "and says the row lacks the window and pane" ;; *) fail "the launch did not say what its row lacks: $ERR" ;; esac
rm -f "$(rowfile "$NAME")"
"$T" kill-window -t "$WIN" 2>/dev/null

# --- A row that cannot be removed: its windows stay findable by name, since
# the session may still run in one.
seed stuck no
awk -F '\t' -v OFS='\t' '$1 == "handle" || $1 == "server" { $2 = "-" } { print }' "$(rowfile "$NAME")" >"$tmp/oldrow" \
  && cat "$tmp/oldrow" >"$(rowfile "$NAME")"
split "$WIN"
chmod 500 "$fleet/mission-control/sessions"
if hermetic_access_denied w "$fleet/mission-control/sessions"; then
  retire "$NAME"
  [ "$RC" = 1 ] && row_there "$NAME" && [ "${OUT##*held=}" = row ] && [ -z "$("$T" show-options -wqv -t "$WIN" @planwright_left_open)" ] && ok "a retire that cannot remove the row leaves its window unmarked" \
    || fail "the stuck retire: rc $RC, mark '$("$T" show-options -wqv -t "$WIN" @planwright_left_open)', $OUT, $ERR"
else
  ok "skip: mode 500 does not stop this user removing a row, so no retire met one it could not remove"
fi
chmod 700 "$fleet/mission-control/sessions"
retire "$NAME"
[ "$RC" = 0 ] && split_runs && ! row_there "$NAME" && ok "and the retry releases it" || fail "the stuck retry: rc $RC, $OUT, $ERR"
case $ERR in *"left $WIN open"*) ok "and names the window again" ;; *) fail "the stuck retry said nothing of the window: $ERR" ;; esac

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
spared "a later retire of the same name does not close the pane the first one spared" "$NAME"

# --- tmux silent on the window once the session's pane has closed: whether it
# stays open is unknown, so the row is held until a retry can say.
seed unsaid yes
split "$WIN"
: >"$tmp/deaf-window"
retire "$NAME"
[ ! -e "$tmp/deaf-window" ] || fail "fixture: the retire never asked about the window"
[ "$RC" = 1 ] && split_runs && ! pane_open "$PANE" && row_there "$NAME" && ok "a retire that cannot tell whether the window stays open keeps the row" \
  || fail "the unsaid retire: rc $RC, $OUT, $ERR"
case $ERR in *"did not say whether $WIN stays open"*) ok "and says why" ;; *) fail "the unsaid retire gave no reason: $ERR" ;; esac
rm -f "$tmp/deaf-window"
if row_there "$NAME"; then retire "$NAME"; fi
[ "$RC" = 0 ] && split_runs && ! row_there "$NAME" && ok "and a retry releases it, the operator's pane still running" \
  || fail "the unsaid retry: rc $RC, $OUT, $ERR"
case $ERR in *"left $WIN open"*) ok "and names the window" ;; *) fail "the unsaid retry said nothing of the window: $ERR" ;; esac
spared "and a later retire of that name still spares it" "$NAME"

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

# --- The option set for every window marks none of them: a session's lone
# window found by name still closes.
seed global no
printf 'format\t1\nname\t%s\nstate\tlaunching\ntoken\tx\npid\t1\nbackend\ttmux\nhandle\t-\n' "$NAME" >"$(rowfile "$NAME")"
"$T" set-option -gw @planwright_left_open 1
retire "$NAME"
"$T" set-option -gwu @planwright_left_open
[ "$RC" = 0 ] && ! window_open "$WIN" && ! row_there "$NAME" && ok "a global value of the left-open option hides no window from a retire by name" \
  || fail "the retire under a global option: rc $RC, $OUT, $ERR"

# --- A row that records no pane id: one pane closes, more than one never.
seed old-one no
retire "$NAME"
[ "$RC" = 0 ] && ! window_open "$WIN" && ok "a row with no pane id still closes a window of one pane" \
  || fail "the old one-pane retire: rc $RC, $OUT, $ERR"
seed old-two no
split "$WIN"
retire "$NAME"
split_runs && pane_open "$PANE" && ok "a row with no pane id never closes a window of two panes" \
  || fail "the old two-pane retire closed a pane: $OUT, $ERR"
[ "$RC" = 0 ] && ! row_there "$NAME" && ok "and its row is released" || fail "the old two-pane row stayed: rc $RC, $OUT"
case $ERR in *"left $WIN open"*"no pane id"*) ok "and the retire says it was left open, and why" ;; *) fail "the old two-pane retire gave no reason: $ERR" ;; esac
"$T" kill-pane -t "$PANE"
spared "nor one left open for want of a pane id, once the session is gone from it" "$NAME"
seed old-race no
rm -f "$tmp/race.pid"
printf '%s\n' "$WIN" >"$tmp/race"
retire "$NAME"
race_pid=$(cat "$tmp/race.pid")
[ "$RC" = 0 ] && [ -n "$race_pid" ] && kill -0 "$race_pid" 2>/dev/null && ! row_there "$NAME" \
  && ok "nor one split in between the check and the close" || fail "the old racing split: rc $RC, pid '$race_pid', $OUT, $ERR"

# --- The windows found by name (a row with no window id, or no server).
seed by-name no
awk -F '\t' -v OFS='\t' '$1 == "handle" || $1 == "server" { $2 = "-" } { print }' "$(rowfile "$NAME")" >"$tmp/oldrow" \
  && cat "$tmp/oldrow" >"$(rowfile "$NAME")"
split "$WIN"
alone=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n "$NAME" 'exec sleep 600')
retire "$NAME"
split_runs && ok "a window found by name is not closed over a second pane" || fail "the by-name retire killed the operator's pane: $OUT $ERR"
! window_open "$alone" && ok "while one of a single pane found with it is" || fail "the by-name retire left $alone open"
[ "$RC" = 0 ] && ! row_there "$NAME" && ok "and the row is released" || fail "the by-name row stayed: rc $RC, $OUT"
case $ERR in *"left $WIN open"*) ok "and it is reported left open" ;; *) fail "the by-name retire gave no reason: $ERR" ;; esac

# --- Two windows of one name, both left open by the same retire.
seed by-name-two no
awk -F '\t' -v OFS='\t' '$1 == "handle" || $1 == "server" { $2 = "-" } { print }' "$(rowfile "$NAME")" >"$tmp/oldrow" \
  && cat "$tmp/oldrow" >"$(rowfile "$NAME")"
split "$WIN"
other=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n "$NAME" 'exec sleep 600')
split "$other"
retire "$NAME"
mark_of() { "$T" show-options -wqv -t "$1" @planwright_left_open; }
[ "$RC" = 0 ] && [ "$(mark_of "$WIN")" = "$WIN" ] && [ "$(mark_of "$other")" = "$other" ] && ok "each of two windows a retire leaves open is marked" \
  || fail "the two-window retire: rc $RC, marks '$(mark_of "$WIN")' and '$(mark_of "$other")', $OUT, $ERR"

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
  ho take --program alpha --session "$succ" --window 1s --exit-wait 2s
}
# A server-scope value of the option keeps the mark from reading back.
"$T" set-option -s @planwright_left_open x
hand_over
"$T" set-option -su @planwright_left_open
case $ERR in *"left $pred_win open, but it could not be marked: rename it"*) ok "a take passes on that the window could not be marked" ;; *) fail "the take said nothing of the failed mark: $ERR" ;; esac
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
window_open "$("$T" display-message -p -t hub:hub-window '#{window_id}')" && ok "no other window was touched" || fail "the hub window died"

[ "$failures" -eq 0 ] || {
  echo "$suite: $failures failure(s)" >&2
  exit 1
}
echo "$suite: all passed"
