#!/bin/bash
# Tests for scripts/tmux-identity-lib.sh and the sites that pin a recorded
# tmux id to the server that issued it and the name its window was given:
# the death predicate, the registry reconcile's sweep, the launcher's retire
# and the pane listing mission control reads. A restarted tmux server
# numbers its windows from @0 again, so a bare recorded id can name another
# window, mission control's own included.
#
# Every case runs against a real tmux server on a private socket, never the
# operator's: each call, the test's and the scripts', goes through a wrapper
# that pins the socket and unsets TMUX. The scripts run the way a detached
# caller runs them (the runner, a headless worker, a reconcile pass): an
# empty environment, LC_ALL=C and no TMUX, where tmux 3.6 prints a tab in a
# format as `_`.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
# shellcheck disable=SC2015,SC2016 # ok only prints, so a fail arm never follows a passing check; single-quoted $ text is format text the scripts spell, or a child script's own positionals
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd -P)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }
TAB=$(printf '\t')

# No tmux format in the scripts, hooks or test helpers separates fields with
# a tab. This one needs no tmux.
tab_formats=$(grep -rnE '#\{[a-z_]+\}' "$repo_root/scripts" "$repo_root/hooks" "$repo_root/tests/lib" 2>&1 \
  | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#' \
  | grep -E "#\{[a-z_]+\}(${TAB}|\\\\t|\\\$TAB|\\\$\{TAB\}|\\\$tab|\\\$\{tab\})|(${TAB}|\\\\t|\\\$TAB|\\\$\{TAB\}|\\\$tab|\\\$\{tab\})#\{")
[ -z "$tab_formats" ] && ok "no tmux format separates its fields with a tab" \
  || fail "tmux formats with a tab between fields (tmux prints it as _ under LC_ALL=C): $tab_formats"

# A mise shim reads its configuration from HOME, which the cases replace, so the
# tool behind one is named instead.
if ! host_tmux=$(mise which tmux 2>/dev/null || command -v tmux 2>/dev/null); then
  echo "skip: tmux not installed, the fixture-server cases did not run"
  [ "$failures" -eq 0 ] || exit 1
  exit 0
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/tmux-identity.XXXXXX") || exit 1
tmp=$(cd "$tmp" && pwd -P) || exit 1
# A short parent keeps the socket path under the Unix socket length limit.
iso=$(mktemp -d /tmp/pwtid.XXXXXX) || exit 1
sock="$iso/s"
host_sock=${TMUX:-}
host_sock=${host_sock%%,*}
[ "$sock" != "$host_sock" ] || {
  echo "FAIL: the fixture socket is the host's tmux socket" >&2
  exit 1
}
mkdir -p "$tmp/bin" "$tmp/home"
cat >"$tmp/bin/tmux" <<EOF
#!/bin/sh
exec env -u TMUX -u TMUX_PANE '$host_tmux' -S '$sock' "\$@"
EOF
chmod +x "$tmp/bin/tmux"
T="$tmp/bin/tmux"
trap '"$T" kill-server >/dev/null 2>&1 || :; rm -rf "$tmp" "$iso"' EXIT
unset TMUX TMUX_PANE

fleet_home_pin "$tmp/fleet" || {
  echo "FAIL: could not pin the fleet home" >&2
  exit 1
}

# E <cmd...>: run as a detached caller does: nothing in the environment but
# the fixture's PATH and fleet home, LC_ALL=C, no TMUX.
E() {
  env -i PATH="$tmp/bin:/usr/bin:/bin" HOME="$tmp/home" LC_ALL=C TMPDIR="$tmp" \
    PLANWRIGHT_FLEET_STATE_DIR="$PLANWRIGHT_FLEET_STATE_DIR" CLAUDE_PLUGIN_DATA="$CLAUDE_PLUGIN_DATA" \
    CLAUDE_DIR="$CLAUDE_DIR" PLANWRIGHT_CORE_HOME="${PLANWRIGHT_CORE_HOME:-}" \
    PLANWRIGHT_CORE_FIXTURE_RELEASE="${PLANWRIGHT_CORE_FIXTURE_RELEASE:-}" \
    PLANWRIGHT_CORE_FIXTURE_OPT_IN="${PLANWRIGHT_CORE_FIXTURE_OPT_IN:-}" "$@"
}
FDE="$repo_root/scripts/fleet-death-evidence.sh"
LIB="$repo_root/scripts/tmux-identity-lib.sh"
verdict() { E /bin/sh "$FDE" "$@" 2>/dev/null; }
alive() { "$T" list-windows -a -F '#{window_id}' | grep -qx -- "$1"; }

"$T" -f /dev/null new-session -d -s hub -n hub-window -x 80 -y 20 'sleep 600' \
  || {
    echo "FAIL: could not start the fixture tmux server" >&2
    exit 1
  }
[ "$("$T" display-message -p '#{socket_path}')" = "$sock" ] || {
  echo "FAIL: the fixture tmux did not resolve to its own socket" >&2
  exit 1
}
hub=$("$T" display-message -p -t hub:hub-window '#{window_id}')
work=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n work-1 'sleep 600')
srv=$("$T" display-message -p '#{pid}.#{start_time}')
old_srv="${srv%%.*}.$((${srv#*.} - 1000))"
case $srv in *.*) ;; *) fail "fixture: no server identity: $srv" ;; esac

lc_tab=$(E tmux list-windows -t hub -F "#{window_id}${TAB}#{window_name}" | head -n 1)
case $lc_tab in
  *"$TAB"*) echo "note: this tmux keeps a tab in a format under LC_ALL=C" ;;
  *) echo "note: this tmux prints an id and name joined by a tab as '$lc_tab' under LC_ALL=C" ;;
esac

# --- The death predicate, unpinned: the id and name listing parses under
# LC_ALL=C, so a live window reads alive by id and by name.
[ "$(verdict tmux-window hub "$hub")" = alive ] && ok "a live window reads alive by its id" \
  || fail "the live hub window $hub did not read alive: $(verdict tmux-window hub "$hub")"
[ "$(verdict tmux-window hub work-1)" = alive ] && ok "a live window reads alive by its name" \
  || fail "work-1 did not read alive by name"
[ "$(verdict tmux-window renamed-away "$work")" = alive ] && ok "an id is still looked up across the server (a renamed session)" \
  || fail "the cross-session id lookup broke"
[ "$(verdict tmux-window --in-session gone-session "$hub")" = dead ] \
  && ok "--in-session: an unpinned id in another session reads dead" || fail "--in-session read $hub in another session as live"
[ "$(verdict tmux-window --in-session hub "$hub")" = alive ] && ok "--in-session: the id in its own session reads alive" \
  || fail "--in-session missed the id in its own session"

# --- Pinned: alive only while the server, the id and the name all hold.
[ "$(verdict tmux-window hub "$work" "$srv" work-1)" = alive ] && ok "a pinned window whose server, id and name hold reads alive" \
  || fail "the pinned live window did not read alive"
[ "$(verdict tmux-window hub "$hub" "$old_srv" work-old)" = dead ] \
  && ok "a pinned id an earlier server issued reads dead, though the id is live now" \
  || fail "a pin from an earlier server read live"
[ "$(verdict tmux-window hub "$hub" "$srv" work-1)" = dead ] && ok "a pinned id now carrying another name reads dead" \
  || fail "a renamed pinned window read live"
[ "$(verdict tmux-window hub @99 "$srv" work-1)" = dead ] && ok "a pinned id the server never issued reads dead" \
  || fail "an absent pinned id read live"
rc=0
E /bin/sh "$FDE" tmux-window hub "$work" "$srv" >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && ok "a pin missing its name is refused" || fail "a three-token tmux-window handle exited $rc"
rc=0
E /bin/sh "$FDE" tmux-window hub "$work" not-a-server work-1 >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && ok "a malformed server pin is refused" || fail "a malformed pin exited $rc"

# --- tmux_pin_close: a mismatch is never a target.
pin_close() { E /bin/sh -c '. "$1"; shift; tmux_pin_close "$@"; rc=$?; printf "%s\n" "$TP_WHY"; exit $rc' sh "$LIB" "$@"; }
pane_alive() { "$T" list-panes -a -F '#{pane_id}' | grep -qx -- "$1"; }
hub_pane=$("$T" display-message -p -t "$hub" '#{pane_id}')
rc=0
why=$(pin_close "$hub_pane" "$old_srv" hub-window) || rc=$?
[ "$rc" = 1 ] && pane_alive "$hub_pane" && ok "closing an id pinned to an earlier server kills nothing: $why" \
  || fail "the earlier-server close: rc $rc, $why"
rc=0
why=$(pin_close "$hub_pane" "$srv" work-1) || rc=$?
[ "$rc" = 1 ] && pane_alive "$hub_pane" && ok "closing an id whose window has another name kills nothing" \
  || fail "the renamed close: rc $rc"
rc=0
why=$(pin_close "$hub_pane" - -) || rc=$?
[ "$rc" = 1 ] && pane_alive "$hub_pane" && ok "an id recorded without its server is never closed by id" || fail "the unpinned close: rc $rc"
read -r shared first <<EOF
$("$T" new-window -d -P -F '#{window_id} #{pane_id}' -t hub: -n shared 'sleep 600')
EOF
second=$("$T" split-window -d -P -F '#{pane_id}' -t "$shared" 'sleep 600')
rc=0
why=$(pin_close "$first" "$srv" shared "$hub") || rc=$?
[ "$rc" = 1 ] && pane_alive "$first" && ok "a pane that is not in the window recorded with it is not closed" || fail "the other-window close: rc $rc, $why"
rc=0
pin_close "$first" "$srv" shared "$shared" >/dev/null || rc=$?
[ "$rc" = 0 ] && ! pane_alive "$first" && pane_alive "$second" && alive "$shared" && ok "a pane whose pin holds is closed, and the one beside it stays" \
  || fail "the matching close: rc $rc"
rc=0
pin_close "$first" "$srv" shared "$shared" >/dev/null || rc=$?
[ "$rc" = 3 ] && ok "a pane already gone is reported gone" || fail "closing a gone pane: rc $rc"
"$T" kill-window -t "$shared"
for id in %0 %12345; do
  E /bin/sh -c '. "$1"; tmux_valid_pane "$2"' sh "$LIB" "$id" && ok "$id is a pane id" || fail "$id was refused as a pane id"
done
for id in '' - % 1 @1 %1x '%1;x' '%1 2' %123456789012; do
  ! E /bin/sh -c '. "$1"; tmux_valid_pane "$2"' sh "$LIB" "$id" && ok "'$id' is no pane id" || fail "'$id' passed as a pane id"
done

# --- tmux_launch_panes and tmux_launch_close: whose launch started each pane,
# and a window closed only when every one is the session's.
printf 'petition\n' >"$tmp/prompt"
printf '#!/bin/sh\nexec sleep 600\n' >"$tmp/bin/claude"
chmod +x "$tmp/bin/claude"
sess=mc-alpha-worker-one
# started_as <window name> <session name>: a window whose pane was started as
# the tmux rung starts that session (scripts/offload-dispatch.sh). tmux takes a
# new pane's PATH from the client asking for it.
started_as() {
  PATH="$tmp/bin:$PATH" "$T" new-window -d -P -F '#{window_id} #{pane_id}' -t hub: -n "$1" \
    /bin/sh -c 'p=$(cat -- "$1") || exit 1; shift; exec "$@" -- "$p"' \
    offload-worker "$tmp/prompt" env claude --settings x --name "$2"
}
# launch_panes <name> <window ids> [<pane> [<brief>]] and
# launch_close <window> <server> <name> <n> [<brief>]: on the fixture's brief
# unless another is given.
launch_panes() { E /bin/sh -c '. "$1"; shift; tmux_launch_panes "$@"' sh "$LIB" "$1" "$2" "${3:-}" "${4-$tmp/prompt}"; }
launch_close() { E /bin/sh -c '. "$1"; shift; tmux_launch_close "$@"' sh "$LIB" "$1" "$2" "$3" "$4" "${5-$tmp/prompt}"; }
says_panes() { # <label> <expected> <args to launch_panes>
  sp_l=$1 sp_w=$2
  shift 2
  sp_got=$(launch_panes "$@")
  [ "$sp_got" = "$sp_w" ] && ok "$sp_l" || fail "$sp_l: '$sp_got', not '$sp_w'"
}
# keeps <label> <args to launch_close>: it closes nothing and says so.
keeps() {
  kp_l=$1 kp_rc=0
  shift
  launch_close "$@" || kp_rc=$?
  [ "$kp_rc" = 1 ] && alive "$win" && ok "$kp_l" || fail "$kp_l: rc $kp_rc, open: $(alive "$win" && echo yes || echo no)"
}
read -r win ours <<EOF
$(started_as "$sess" "$sess")
EOF
says_panes "a window holding only the session's pane reads as all the session's" "$win all 1" "$sess" "$win"
says_panes "and as the caller's own when the caller's pane is that one" "$win own" "$sess" "$win" "$ours"
says_panes "in a window not asked about, that pane is astray" "$win astray $ours" "$sess" ""
"$T" new-session -d -t hub -s grouped
[ "$("$T" list-panes -a -F '#{pane_id}' | grep -cx -- "$ours")" = 2 ] || fail "fixture: the grouped session does not list $ours again"
says_panes "a pane two tmux sessions show is counted once" "$win all 1" "$sess" "$win"
rc=0
launch_close "$win" "$srv" "$sess" 1 || rc=$?
[ "$rc" = 0 ] && ! alive "$win" && alive "$hub" && ok "and its window closes in both" || fail "the grouped close: rc $rc"
"$T" kill-session -t grouped
read -r win ours <<EOF
$(started_as "$sess" "$sess")
EOF
says_panes "a name this one begins with has no pane there" "" mc-alpha-worker-on ""
says_panes "nor has a name that begins with it" "" "$sess-2" ""
keeps "a server that is not the running one closes nothing" "$win" "$old_srv" "$sess" 1
keeps "nor does another count of panes" "$win" "$srv" "$sess" 2
keeps "nor a name the session's begins with" "$win" "$srv" mc-alpha-worker-on 1
for bad in '*' 'mc-*' 'x},y' '#{pane_id}' 'a b' ''; do
  keeps "nor '$bad' for a name" "$win" "$srv" "$bad" 1
  ! launch_panes "$bad" "$win" >/dev/null && ok "and '$bad' is not looked for" || fail "'$bad' was taken for a session name"
done
for bad in '' 0 1x; do keeps "nor '$bad' for a count" "$win" "$srv" "$sess" "$bad"; done
# The same line on another brief is a launch of that name from another home, and
# without a brief to look for no pane can be told.
for bad in "$tmp/prompt-2" "$tmp/promp" "$tmp/prom*" "$tmp/prompt * claude" prompt - ''; do
  says_panes "with '$bad' for the brief that pane cannot be told" "$win unknown $ours" "$sess" "$win" '' "$bad"
  keeps "and its window is not closed" "$win" "$srv" "$sess" 1 "$bad"
  says_panes "though it is still astray in a window not asked about" "$win astray $ours" "$sess" "" '' "$bad"
done
"$T" rename-window -t "$win" renamed
keeps "a renamed window is not closed" "$win" "$srv" "$sess" 1
"$T" rename-window -t "$win" "$sess"
# beside <command>: another pane in that window, started by it; sets extra.
beside() {
  extra=$("$T" split-window -d -P -F '#{pane_id}' -t "$win" "$@") || fail "fixture: no pane started by: $*"
}
beside 'exec sleep 600'
says_panes "another command beside it is told from it" "$win some $ours $extra" "$sess" "$win"
keeps "and closes nothing, counted" "$win" "$srv" "$sess" 2
keeps "or not" "$win" "$srv" "$sess" 1
"$T" kill-pane -t "$extra"
# Commands written to end the condition early, or to look like the launch. The
# last quotes the whole line as tmux prints it.
quoted=$("$T" display-message -p -t "$ours" '#{pane_start_command}')
case $quoted in "/bin/sh -c "*" --name $sess") ;; *) fail "fixture: the launch line reads '$quoted'" ;; esac
printf 'note: this tmux keeps a command given as one string as %s\n' "$("$T" display-message -p -t "$hub" '#{pane_start_command}')"
for hostile in "exec sleep 600 # $quoted y" "exec sleep 600 # ,y,y}},#{==:1,1}" "exec sleep 600 # #{pane_id} *}/1/y" \
  "exec sleep 600 # offload-worker p claude --name $sess y"; do
  beside "$hostile"
  keeps "a pane started by '$hostile' closes nothing" "$win" "$srv" "$sess" 2
  "$T" kill-pane -t "$extra"
done
# A shell given another script, with the line's words in it or after it.
for script in "exec sleep 600; : offload-worker $tmp/prompt env claude --settings x --name $sess --model y" 'exec sleep 600'; do
  beside /bin/sh -c "$script" offload-worker "$tmp/prompt" env claude --name "$sess"
  says_panes "a shell given '$script' is not the launch" "$win some $ours $extra" "$sess" "$win"
  keeps "and closes nothing" "$win" "$srv" "$sess" 2
  "$T" kill-pane -t "$extra"
done
beside
keeps "a plain shell closes nothing" "$win" "$srv" "$sess" 2
"$T" swap-pane -d -s "$extra" -t "$ours"
"$T" kill-pane -t "$ours"
says_panes "a plain shell alone cannot be told" "$win unknown $extra" "$sess" "$win"
"$T" respawn-pane -k -t "$extra" "exec sleep 600 # $sess"
says_panes "nor can a command that names the session" "$win unknown $extra" "$sess" "$win"
"$T" respawn-pane -k -t "$extra" "exec sleep 600 # $sess-2 my$sess"
says_panes "one that names only longer ones is something else" "$win none" "$sess" "$win"
for resumed in 'claude --resume some-id' '/opt/bin/claude' "claude-next -c" "sh -c 'x;claude'"; do
  "$T" respawn-pane -k -t "$extra" "exec sleep 600 # $resumed"
  says_panes "'$resumed' may be the session resumed by hand" "$win unknown $extra" "$sess" "$win"
done
for typed in sh '/bin/sh -i' 'exec bash --norc'; do
  "$T" respawn-pane -k -t "$extra" "$typed"
  says_panes "'$typed' may have the session resumed in it" "$win unknown $extra" "$sess" "$win"
done
"$T" respawn-pane -k -t "$extra" "sh -c 'exec sleep 600'"
says_panes "a shell given something to run is something else" "$win none" "$sess" "$win"
typed='exec sleep 600 # "$HOME"'
"$T" set-option -t hub default-command "$typed"
"$T" respawn-pane -k -t "$extra" "$typed"
says_panes "tmux's default-command may have it too" "$win unknown $extra" "$sess" "$win"
"$T" set-option -u -t hub default-command
says_panes "that same command is something else where it is not the default" "$win none" "$sess" "$win"
for ctl in '\033' '\007' '\013' '\n'; do
  for word in claude "$sess"; do
    "$T" respawn-pane -k -t "$extra" "exec sleep 600 #$(printf "$ctl%s" "$word") y"
    says_panes "'$word' straight after a $ctl may be the session's" "$win unknown $extra" "$sess" "$win"
  done
done
"$T" respawn-pane -k -t "$extra" "exec sleep 600 # claudette myclaude"
says_panes "a word that only contains claude is something else" "$win none" "$sess" "$win"
other=$extra
beside
says_panes "a plain shell after another command still cannot be told" "$win unknown $extra" "$sess" "$win"
[ "$("$T" list-panes -t "$win" -F '#{pane_id}' | head -n 1)" = "$other" ] || fail "fixture: the shell is not listed after $other"
"$T" kill-window -t "$win"
says_panes "a window that is gone says nothing" "" "$sess" "$win"
read -r win ours <<EOF
$(started_as "$sess" "$sess")
EOF
PATH="$tmp/bin:$PATH" "$T" split-window -d -t "$win" /bin/sh -c 'p=$(cat -- "$1") || exit 1; shift; exec "$@" -- "$p"' \
  offload-worker "$tmp/prompt" env claude --settings x --name "$sess" --model opus
says_panes "two panes of the session's are both its own" "$win all 2" "$sess" "$win"
rc=0
launch_close "$win" "$srv" "$sess" 2 || rc=$?
[ "$rc" = 0 ] && ! alive "$win" && alive "$hub" && ok "and their window closes" || fail "the two-pane close: rc $rc"
rc=0
launch_close "$win" "$srv" "$sess" 2 || rc=$?
[ "$rc" = 0 ] && ok "a window already gone counts as closed" || fail "closing a gone window: rc $rc"
# A tmux that prints a command's newlines as they are: a line that reads as
# another pane hides none.
mkdir "$tmp/raw"
cat >"$tmp/raw/tmux" <<'EOF'
#!/bin/sh
[ "$1" != list-panes ] || cat "${0%/*}/panes"
EOF
chmod +x "$tmp/raw/tmux"
raw_says() { # <label> <expected>
  got=$(E env PATH="$tmp/raw:/usr/bin:/bin" /bin/sh -c '. "$1"; tmux_launch_panes "$2" "$3" "" "$4"' sh "$LIB" "$sess" '@6' "$tmp/prompt")
  [ "$got" = "$2" ] && ok "$1" || fail "$1: '$got', not '$2'"
}
launch_line="/bin/sh -c \"p=\$(cat -- \\\"\$1\\\") || exit 1; shift; exec \\\"\$@\\\" -- \\\"\\\$p\\\"\" offload-worker $tmp/prompt env claude --name $sess"
printf '%s\n' "@6 %9 $launch_line" >"$tmp/raw/panes"
raw_says "a launch listed there is the session's" "@6 all 1"
# As tmux 3.4 prints it.
printf '%s\n' "@6 %9 $launch_line" | sed 's/\\\$p/\\&/' >"$tmp/raw/panes"
grep -qF ' -- \"\\$p\"" offload-worker ' "$tmp/raw/panes" || fail "fixture: the 3.4 line reads '$(cat "$tmp/raw/panes")'"
raw_says "and so is one tmux 3.4 lists" "@6 all 1"
printf '%s\n' '@5 %8 foo' '@5 %9 bar' "@6 %9 exec sleep 600 # $sess" >"$tmp/raw/panes"
raw_says "a line of another pane's command does not hide the session's name" "@6 unknown %9"
printf '%s\n' '@5 %8 foo' '@6 %9 bar' '@6 %9' >"$tmp/raw/panes"
raw_says "nor a pane with no command" "@6 unknown %9"
printf '%s\n' '@5 %8 foo' '@5 %9 bar' "@7 %9 $launch_line" '@6 %10 foo' >"$tmp/raw/panes"
raw_says "nor a session in another window" "@7 astray %9
@6 none"
printf '%s\n' '@5 %8 foo' "@6 %9 $launch_line" '@6 %9 foo' >"$tmp/raw/panes"
raw_says "nor passes another pane off as the session's" "@6 unknown %9"
# A tmux that does not know a format prints nothing for it.
mkdir "$tmp/old"
cat >"$tmp/old/tmux" <<EOF
#!/bin/sh
n=\$#
while [ "\$n" -gt 0 ]; do
  a=\$(printf '%s\n' "\$1" | sed 's/#{pane_start_command}//g; s/#{P:/#{no_such_/g')
  shift
  set -- "\$@" "\$a"
  n=\$((n - 1))
done
exec '$tmp/bin/tmux' "\$@"
EOF
chmod +x "$tmp/old/tmux"
read -r win ours <<EOF
$(started_as "$sess" "$sess")
EOF
got=$(E env PATH="$tmp/old:$tmp/bin:/usr/bin:/bin" /bin/sh -c '. "$1"; tmux_launch_panes "$2" "$3" "" "$4"' sh "$LIB" "$sess" "$win" "$tmp/prompt")
[ "$got" = "$win unknown $ours" ] && ok "a tmux without the start command cannot tell any pane" || fail "the older tmux's panes: '$got'"
rc=0
E env PATH="$tmp/old:$tmp/bin:/usr/bin:/bin" /bin/sh -c '. "$1"; tmux_launch_close "$2" "$3" "$4" 1 "$5"' sh "$LIB" "$win" "$srv" "$sess" "$tmp/prompt" || rc=$?
[ "$rc" = 1 ] && alive "$win" && ok "and closes nothing" || fail "the older tmux's close: rc $rc"
"$T" kill-window -t "$win"

# --- The pane listing mission control reads parses under LC_ALL=C.
pane_pid=$("$T" display-message -p -t "$work" '#{pane_pid}')
work_pane=$("$T" display-message -p -t "$work" '#{pane_id}')
got=$(E /bin/bash -c '
  prog=t script_dir=$1
  . "$1/echo-safety.sh"; . "$1/mc-lib.sh"; . "$1/fleet-pane-vocabulary.sh"; . "$1/mc-session-pane.sh"
  panes=$(tmux list-panes -a -F "#{pane_id} #{pane_pid}")
  msp_pane_of "$2" "$2 1" "$panes"' sh "$repo_root/scripts" "$pane_pid" 2>&1)
[ "$got" = "$work_pane" ] && ok "the pane listing finds a session's pane by its pid" \
  || fail "msp_pane_of read '$got', not $work_pane"

# --- Every fixed format, as its script spells it, read from the fixture
# server under LC_ALL=C: the id, the server and the name come back whole,
# a window name with a space included.
fidelity() { # <label> <script> <format as the script spells it> <output> <expected>
  if ! grep -qF -- "$3" "$repo_root/scripts/$2"; then
    fail "$1: scripts/$2 no longer uses the format this case checks: $3"
  elif [ "$4" = "$5" ]; then
    ok "$1 reads under LC_ALL=C as '$5'"
  else
    fail "$1: '$4', not '$5'"
  fi
}
spaced=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n 'my work' 'sleep 600')
spaced_pid=$("$T" display-message -p -t "$spaced" '#{pane_pid}')
fidelity "the panel's window listing" mc-panel.sh "'#{window_id} #{pid}.#{start_time} #{session_name}:#{window_name}'" \
  "$(E tmux list-windows -a -F '#{window_id} #{pid}.#{start_time} #{session_name}:#{window_name}' | grep "^$spaced ")" \
  "$spaced $srv hub:my work"
fidelity "the stall probe" mc-stall.sh '"#{pane_pid} $TMUX_SERVER_FORMAT/#{window_id}/#{window_name}"' \
  "$(E tmux display-message -p -t "$spaced" '#{pane_pid} #{pid}.#{start_time}/#{window_id}/#{window_name}')" \
  "$spaced_pid $srv/$spaced/my work"
fidelity "the cleanup's self lookup" fleet-cleanup.sh '"#{window_id} #{window_index} #{session_name}:#{window_name}"' \
  "$(E tmux display-message -p -t "$spaced" '#{window_id} #{window_index} #{session_name}:#{window_name}')" \
  "$spaced $("$T" display-message -p -t "$spaced" '#{window_index}') hub:my work"
fidelity "the launcher's by-name listing" mission-control-launch.sh "'#{window_id} #{window_name}'" \
  "$(E tmux list-windows -a -F '#{window_id} #{window_name}' | grep "^$spaced ")" "$spaced my work"
fidelity "the death predicate's listing" fleet-death-evidence.sh "'#{window_id} #{window_name}'" \
  "$(E tmux list-windows -a -F '#{window_id} #{window_name}' | grep "^$spaced ")" "$spaced my work"
fidelity "the pane listing (mc-pane-answer)" mc-pane-answer.sh "'#{pane_id} #{pane_pid}'" \
  "$(E tmux list-panes -a -F '#{pane_id} #{pane_pid}' | grep " $spaced_pid\$")" \
  "$("$T" display-message -p -t "$spaced" '#{pane_id}') $spaced_pid"
fidelity "the pane listing (mc-escalate)" mc-escalate.sh "'#{pane_id} #{pane_pid}'" \
  "$(E tmux list-panes -a -F '#{pane_id} #{pane_pid}' | grep " $spaced_pid\$")" \
  "$("$T" display-message -p -t "$spaced" '#{pane_id}') $spaced_pid"
od_out=$(E tmux new-window -d -P -F '#{window_id} #{pid}.#{start_time} #{pane_id} #{window_name}' -t hub: -n od-win 'sleep 600')
fidelity "the offload rung's creation line" offload-dispatch.sh '"#{window_id} $TMUX_SERVER_FORMAT #{pane_id} #{window_name}"' \
  "${od_out#@* }" "$srv $("$T" display-message -p -t "${od_out%% *}" '#{pane_id}') od-win"
fdw_out=$(E tmux new-session -d -s fdw-sess -P -F '#{window_id} #{pid}.#{start_time} #{session_name}:#{window_name}' -n fdw-sess 'sleep 600')
fidelity "the worktree seam's creation line" fleet-dispatch-worktree.sh '"#{window_id} $TMUX_SERVER_FORMAT #{session_name}:#{window_name}"' \
  "${fdw_out#@* }" "$srv fdw-sess:fdw-sess"
[ "$(E tmux show-window-options -t fdw-sess: automatic-rename)" = "automatic-rename off" ] \
  && ok "a window named at creation keeps its name: automatic-rename is off" || fail "automatic-rename stays on for a named window"

# --- The launcher's retire, against registry rows written as a launch
# writes them.
FH=$(E /bin/sh "$repo_root/scripts/fleet-state.sh" root) || fail "fixture: no fleet home"
reg="$FH/mission-control/sessions"
mkdir -p "$reg"
launch_row() { # <name> <handle> <server or -> <pane> (omitted: a row written before each was recorded)
  {
    printf 'format\t1\nname\t%s\nstate\tlaunched\ntoken\tt-%s\npid\t1\nprogram\talpha\n' "$1" "$1"
    printf 'owner\tmission-control:alpha\nkind\tworker\nscope\ts\nbackend\ttmux\nhandle\t%s\n' "$2"
    [ "$#" -lt 3 ] || printf 'server\t%s\n' "$3"
    [ "$#" -lt 4 ] || printf 'pane\t%s\n' "$4"
    printf 'profile\tworker\ntier\t-\nreserved\t-\nbrief\t-\ncwd\t-\ntask\t-\nprimary\t-\nmarker\t-\nlaunched\t0\n'
  } >"$reg/$1"
}
ml() {
  RC=0
  OUT=$(E /bin/sh "$repo_root/scripts/mission-control-launch.sh" "$@" 2>"$tmp/ml.err") || RC=$?
  ERR=$(cat "$tmp/ml.err")
}
launch_row mc-alpha-worker-stale "$hub" "$old_srv" "$hub_pane"
ml retire mc-alpha-worker-stale
[ "$RC" = 0 ] && alive "$hub" && [ ! -e "$reg/mc-alpha-worker-stale" ] \
  && ok "retiring a row whose id an earlier server issued kills nothing (the reused id survives) and releases the row" \
  || fail "the stale retire: rc $RC, $OUT, $ERR"
case $ERR in *"not closing $hub_pane"*) ok "and says so in one plain line" ;; *) fail "the stale retire said nothing: $ERR" ;; esac
launch_row mc-alpha-worker-legacy "$hub"
ml retire mc-alpha-worker-legacy
[ "$RC" = 0 ] && alive "$hub" && [ ! -e "$reg/mc-alpha-worker-legacy" ] && ok "a row recorded without its server is never killed by its id, and its row is released" \
  || fail "the legacy retire: rc $RC, $OUT, $ERR"
mine=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n mc-alpha-worker-live 'sleep 600')
launch_row mc-alpha-worker-live "$mine" "$srv" "$("$T" display-message -p -t "$mine" '#{pane_id}')"
ml retire mc-alpha-worker-live
[ "$RC" = 0 ] && ! alive "$mine" && alive "$hub" && ok "a row whose server, id and name hold is still closed by retire" \
  || fail "the live retire: rc $RC, $OUT, $ERR"
byname=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n mc-alpha-worker-byname 'sleep 600 # mc-alpha-worker-byname')
launch_row mc-alpha-worker-byname "$hub"
ml retire mc-alpha-worker-byname
[ "$RC" = 1 ] && alive "$byname" && alive "$hub" && [ -e "$reg/mc-alpha-worker-byname" ] \
  && ok "a row recorded without its server closes neither the recorded id nor a window carrying its name that names it in its command, and stays" \
  || fail "the by-name retire: rc $RC, $OUT, $ERR"

# --- The sweep: the registry reconcile drops markers whose pin names an
# earlier server, or whose unpinned id is not in its recorded session, and
# keeps a marker whose pin holds. It kills nothing.
register() { E /bin/sh "$repo_root/scripts/fleet-register.sh" --handle "$1" --backend tmux --death-handle "$2" >/dev/null 2>&1; }
keep=$("$T" new-window -d -P -F '#{window_id}' -t hub: -n keep-me 'sleep 600')
register stale-pinned "tmux-window hub $hub $old_srv hub-window" || fail "fixture: stale-pinned not registered"
register live-pinned "tmux-window hub $keep $srv keep-me" || fail "fixture: live-pinned not registered"
register legacy-reused "tmux-window gone-session $hub" || fail "fixture: legacy-reused not registered"
register legacy-old "tmux-window hub $hub" || fail "fixture: legacy-old not registered"
register legacy-live "tmux-window hub $keep" || fail "fixture: legacy-live not registered"
# legacy-old was registered before the server started: its registry row
# carries an epoch from then.
awk -F '\t' -v OFS='\t' '$2 == "legacy-old" { $1 = 1000 } { print }' "$FH/registry" >"$tmp/registry" \
  && cat "$tmp/registry" >"$FH/registry"
sweep=$(E /bin/sh "$repo_root/scripts/fleet-registry-reconcile.sh" 2>&1)
md="$FH/dispatch-markers"
printf '%s\n' "$sweep" | grep -qx "retire${TAB}stale-pinned${TAB}tmux-server-changed" && [ ! -e "$md/stale-pinned" ] \
  && ok "the sweep drops a marker pinned to an earlier server, and logs it" || fail "stale-pinned: $sweep"
printf '%s\n' "$sweep" | grep -qx "retire${TAB}legacy-reused${TAB}tmux-window-dead" && [ ! -e "$md/legacy-reused" ] \
  && ok "the sweep drops an unpinned marker whose id is live only in another session" || fail "legacy-reused: $sweep"
printf '%s\n' "$sweep" | grep -qx "retire${TAB}legacy-old${TAB}tmux-server-changed" && [ ! -e "$md/legacy-old" ] \
  && ok "the sweep drops an unpinned marker registered before the server started" || fail "legacy-old: $sweep"
[ -e "$md/live-pinned" ] && ! printf '%s\n' "$sweep" | grep -q "live-pinned" \
  && ok "the sweep keeps a marker whose pin holds" || fail "live-pinned: $sweep"
[ -e "$md/legacy-live" ] && ! printf '%s\n' "$sweep" | grep -q "legacy-live" \
  && ok "the sweep keeps an unpinned marker live in its own session, registered since the server started" \
  || fail "legacy-live: $sweep"
alive "$hub" && alive "$keep" && ok "the sweep killed no window" || fail "a window died in the sweep"
grep -q 'tmux-server-changed' "$FH/audit/"* 2>/dev/null && ok "each drop is in the audit trail" \
  || fail "no audit record of the drops under $FH/audit"

[ "$failures" -eq 0 ] || exit 1
echo "all tmux identity checks passed"
