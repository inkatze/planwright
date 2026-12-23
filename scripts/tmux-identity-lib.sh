# shellcheck shell=sh disable=SC2034 # TH_*, TP_NOW and TP_WHY are read by the scripts sourcing it
# tmux-identity-lib.sh — a tmux window or pane id names one window only for
# the life of the server that issued it: a restarted server numbers from @0
# and %0 again, so a bare recorded id can name an unrelated window, mission
# control's own included. Every id planwright records is pinned to the server
# that issued it (TMUX_SERVER_FORMAT: its pid and start time) and to the
# window's name, and these helpers read that pin and act only through it, but
# for the tmux_launch_* pair, which serves a session with no pane recorded.
# Sourced, never executed; POSIX sh.
#
# tmux prints a tab in a format as `_` under LC_ALL=C, which every caller
# sets, so formats here separate fields with `/` and spaces, never tabs.
#
# TID_SOCK, when set, is the socket every call here goes to (tmux -S).

TMUX_SERVER_FORMAT='#{pid}.#{start_time}'

tid_tmux() {
  if [ -n "${TID_SOCK:-}" ]; then
    tmux -S "$TID_SOCK" "$@"
  else
    tmux "$@"
  fi
}

# tmux_valid_server <token>: a server identity as TMUX_SERVER_FORMAT prints it.
tmux_valid_server() {
  case ${1%%.*} in '' | *[!0-9]*) return 1 ;; esac
  case ${1#*.} in '' | *[!0-9]*) return 1 ;; esac
  [ "${1%%.*}" != "$1" ] && [ "${#1}" -le 40 ]
}

# tmux_valid_name <name>: a window name a pin can carry. The death-handle
# token charset, so it is safe inside a tmux format and a record alike.
tmux_valid_name() {
  case $1 in
    '' | -* | *[!A-Za-z0-9_@%.-]*) return 1 ;;
  esac
  [ "${#1}" -le 128 ]
}

# tmux_valid_pane <id>: a tmux pane id, % and digits only.
tmux_valid_pane() {
  case $1 in %[0-9]*) ;; *) return 1 ;; esac
  case ${1#%} in *[!0-9]*) return 1 ;; esac
  [ "${#1}" -le 12 ]
}

# tmux_server_id: print the running server's identity; 1 when none answers.
tmux_server_id() {
  tsi=$(tid_tmux display-message -p "$TMUX_SERVER_FORMAT" 2>/dev/null </dev/null) || return 1
  tmux_valid_server "$tsi" || return 1
  printf '%s\n' "$tsi"
}

# tmux_handle_parse <rest>: split what follows `tmux-window ` in a death
# handle into TH_SESSION, TH_WINDOW, TH_SERVER and TH_NAME. A handle written
# before the pin carries the first two only, and leaves the others empty;
# any other shape returns 1. The session and window tokens are the caller's
# to validate.
tmux_handle_parse() {
  TH_SESSION='' TH_WINDOW='' TH_SERVER='' TH_NAME=''
  thp=$1
  TH_SESSION=${thp%% *}
  [ "$TH_SESSION" != "$thp" ] && [ -n "$TH_SESSION" ] || return 1
  thp=${thp#* }
  TH_WINDOW=${thp%% *}
  [ -n "$TH_WINDOW" ] || return 1
  [ "$TH_WINDOW" != "$thp" ] || return 0
  thp=${thp#* }
  TH_SERVER=${thp%% *}
  [ "$TH_SERVER" != "$thp" ] || return 1
  TH_NAME=${thp#* }
  case $TH_NAME in *' '*) return 1 ;; esac
  tmux_valid_server "$TH_SERVER" && tmux_valid_name "$TH_NAME"
}

# tmux_pin_read <window|pane> <target>: set TP_NOW to
# <server>/<id>/<window name> as the server sees the target now, and
# TP_SERVER and TP_NAME to its first and last parts. 0 found; 1 gone (no
# server, or the id names nothing); 2 tmux did not answer.
tmux_pin_read() {
  case $1 in
    window) tpr_f='#{window_id}' ;;
    pane) tpr_f='#{pane_id}' ;;
    *) return 2 ;;
  esac
  TP_NOW='' TP_SERVER='' TP_NAME=''
  if ! tpr_out=$(tid_tmux display-message -p -t "$2" "$TMUX_SERVER_FORMAT/$tpr_f/#{window_name}" 2>&1 </dev/null); then
    case $tpr_out in
      *'no server running'* | *'error connecting to'*'No such file or directory'* | *"can't find"*) return 1 ;;
    esac
    return 2
  fi
  tpr_rest=${tpr_out#*/}
  # display-message answers for another target when this one is gone.
  [ "${tpr_rest%%/*}" = "$2" ] || return 1
  tmux_valid_server "${tpr_out%%/*}" || return 2
  TP_NOW=$tpr_out
  TP_SERVER=${tpr_out%%/*}
  TP_NAME=${tpr_rest#*/}
}

# tmux_pane_in <pane> <window>: 0 while the pane is in that window, 1 while it
# is in another, 2 when tmux did not say.
tmux_pane_in() {
  tpi_now=$(tid_tmux display-message -p -t "$1" '#{pane_id} #{window_id}' 2>/dev/null </dev/null) || return 2
  case $tpi_now in
    "$1 $2") return 0 ;;
    "$1 @"*) return 1 ;;
  esac
  return 2
}

# tmux_pin_close <pane> <server> <name> [<window>]: close the pane only while
# the running server, the id and its window's name all match the pin, the
# match checked by tmux itself in the command that closes, so a server
# restarted in between is never acted on. A pane given with the window it was
# recorded in goes only while it is in that window, checked in the same
# command: two windows can share a name. It never takes a whole window, which
# may hold a pane nobody recorded (tmux_launch_close does). TP_WHY says why
# nothing was done. 0 closed; 1 not a target (a mismatch, or no pin recorded),
# and nothing was done to tmux; 2 unknown, left as it is; 3 already gone.
tmux_pin_close() {
  TP_WHY=''
  if ! tmux_valid_server "$2"; then
    TP_WHY="not closing $1: it was recorded without its tmux server, so its id may name another pane now"
    return 1
  fi
  if ! tmux_valid_name "$3"; then
    TP_WHY="not closing $1: it was recorded without a window name its pin can check"
    return 1
  fi
  tpc_in=1
  [ -z "${4:-}" ] || tpc_in="#{==:#{window_id},$4}"
  tpc_rc=0
  tmux_pin_read pane "$1" || tpc_rc=$?
  case $tpc_rc in
    1) return 3 ;;
    2)
      TP_WHY="not closing $1: tmux did not answer for it"
      return 2
      ;;
  esac
  if [ "$TP_SERVER" != "$2" ]; then
    TP_WHY="not closing $1: that id now belongs to a tmux server started after it was recorded"
    return 1
  fi
  if [ "$TP_NAME" != "$3" ]; then
    TP_WHY="not closing $1: its window is no longer named $3"
    return 1
  fi
  tid_tmux if-shell -F -t "$1" "#{&&:$tpc_in,#{==:$TMUX_SERVER_FORMAT/#{pane_id}/#{window_name},$2/$1/$3}}" "kill-pane -t $1" >/dev/null 2>&1 </dev/null || :
  tpc_rc=0
  tmux_pin_read pane "$1" || tpc_rc=$?
  case $tpc_rc in
    1) return 0 ;;
    0)
      if [ "$TP_NOW" = "$2/$1/$3" ]; then
        if [ -n "${4:-}" ]; then
          tpc_rc=0
          tmux_pane_in "$1" "$4" || tpc_rc=$?
          if [ "$tpc_rc" = 1 ]; then
            TP_WHY="not closing $1: it is not in $4, the window recorded with it"
            return 1
          fi
        fi
        TP_WHY="$1 did not close"
        return 2
      fi
      TP_WHY="not closing $1: it changed while it was being closed"
      return 1
      ;;
  esac
  TP_WHY="tmux did not answer for $1 after closing it"
  return 2
}

# tmux keeps the command each pane was started with, through a renamed window, a
# move to another window and the death of its process, so it says which session's
# launch started a pane where no pane id was recorded. The two helpers below
# look for the tmux rung's launch line (scripts/offload-dispatch.sh) by its
# words, in order: one as tmux's own pattern, so tmux can check it in the command
# that closes, one in awk, which also says of a pane that does not match whether
# that proves anything. Change them together with that line. Its own script has to
# come first, so a command that only quotes the line, or a shell given another
# script, is not taken for it. The brief has to be the row's, since a launch from
# another fleet home can have the same name. The environment and the window's name prove nothing: a pane split
# in inherits the one, and anybody can use the other.

# TMUX_LAUNCH_START: how that line begins, up to the brief, a `?` for each
# character tmux may quote with. TMUX_LAUNCH_START_34 is the same line from tmux
# 3.4, which puts one backslash more before the `$` of a name.
TMUX_LAUNCH_START='/bin/sh -c ?p=?(cat -- ???1??) || exit 1; shift; exec ???@?? -- ????p??? offload-worker '
TMUX_LAUNCH_START_34='/bin/sh -c ?p=?(cat -- ???1??) || exit 1; shift; exec ???@?? -- ?????p??? offload-worker '

# tmux_launch_name <name>: a session name that is safe inside a tmux pattern.
tmux_launch_name() {
  case $1 in '' | -* | *[!A-Za-z0-9-]*) return 1 ;; esac
  [ "${#1}" -le 128 ]
}

# tmux_launch_brief <path>: a brief path as the launch line carries it, safe
# inside a tmux pattern and printed by tmux as it was given.
tmux_launch_brief() {
  case $1 in /*) ;; *) return 1 ;; esac
  case $1 in *[!A-Za-z0-9_./@+-]*) return 1 ;; esac
}

# tmux_launch_panes <name> <window ids> <pane or empty> <brief>: say what each of
# those windows (one id per line) holds, one line each:
#   <window> all <n>            every one of its <n> panes was started by the
#                               launch of <name> on <brief>
#   <window> own                the same, <pane> among them
#   <window> some <pane> <other>  <pane> was, <other> was not or cannot be told
#   <window> unknown <pane>     none is known to be, and <pane> cannot be told
#   <window> none               every pane was started by something else
# and `<window> astray <pane>` for a pane in any other window that a launch of
# <name> started, whatever its brief. A pane cannot be told when tmux gives no
# start command for it (a plain split, or a tmux that does not know the format),
# or when that command is only a shell, which may have the session resumed in it,
# names the session without being its launch, or has the word claude in it. No
# pane can without a usable <brief>. 1 when tmux does not list its panes.
tmux_launch_panes() {
  tmux_launch_name "$1" || return 1
  tlp_brief=${4:-}
  tmux_launch_brief "$tlp_brief" || tlp_brief=''
  if ! tlp_out=$(tid_tmux list-panes -a -F '#{window_id} #{pane_id} #{pane_start_command}' 2>&1 </dev/null); then
    case $tlp_out in
      *'no server running'* | *'error connecting to'*'No such file or directory'*) return 0 ;;
    esac
    return 1
  fi
  tlp_shells=$(tid_tmux list-sessions -F '#{default-command}' 2>&1 </dev/null) || return 1
  printf '%s\n' "$tlp_out" | N=$1 W=$2 OWN=${3:-} B=$tlp_brief L=$TMUX_LAUNCH_START L34=$TMUX_LAUNCH_START_34 S=$tlp_shells awk '
    function after(s, word,   i) {
      i = index(s, word)
      return i ? substr(s, i + length(word)) : ""
    }
    function starts(s, line,   i, l) {
      for (i = 1; i <= length(line); i++) {
        l = substr(line, i, 1)
        if (l != "?" && l != substr(s, i, 1)) return 0
      }
      return 1
    }
    function named(c) {
      return index(after(c, " claude "), "--name " ENVIRON["N"] " ") > 0
    }
    function launched(c,   line) {
      line = starts(c, ENVIRON["L"]) ? ENVIRON["L"] : ENVIRON["L34"]
      if (brief == "" || !starts(c, line)) return 0
      c = substr(c " ", length(line) + 1)
      return index(c, brief " ") == 1 && named(substr(c, length(brief " ") + 1))
    }
    # Looser on purpose: a pane elsewhere only ever holds the row.
    function maybe_astray(c) {
      return index(c, "/bin/sh -c ") == 1 && named(after(c " ", "offload-worker "))
    }
    function maybe(c) {
      # tmux escapes a control character, whose letter is no part of a word.
      gsub(/\\[abfnrtv]/, " ", c)
      gsub(/\\[0-7][0-7][0-7]/, " ", c)
      gsub(/[^A-Za-z0-9-]/, " ", c)
      if (index(" " c " ", " " ENVIRON["N"] " ")) return 1
      gsub(/-/, " ", c)
      return index(" " c " ", " claude ") > 0
    }
    function plain(c) {
      gsub(/["\\]/, "", c)
      gsub(/^ +| +$/, "", c)
      return c
    }
    # A split somebody types in: tmux gives default-command as its command, and a
    # shell by itself says as little.
    function typed_in(c) {
      c = plain(c)
      if (c in shells) return 1
      sub(/^exec +/, "", c)
      return c ~ /^([^ ]*\/)?[a-z]*sh( +-[^ ]*)*$/
    }
    BEGIN {
      brief = ENVIRON["B"]
      nw = split(ENVIRON["W"], w, "\n")
      for (i = 1; i <= nw; i++) listed[w[i]] = 1
      ns = split(ENVIRON["S"], s, "\n")
      for (i = 1; i <= ns; i++) if (plain(s[i]) != "") shells[plain(s[i])] = 1
    }
    # A pane is listed once per tmux session that shows its window, each time
    # alike. A command that spans lines, where tmux prints it raw, stays one pane,
    # and a line of it that reads as another pane makes that one untold.
    /^@[0-9]+ %[0-9]+ / || /^@[0-9]+ %[0-9]+$/ {
      again = ($0 in seen)
      seen[$0] = 1
      if (!again && ($2 in first_seen)) untold[$2] = 1
      first_seen[$2] = 1
      if (!again) { np++; win[np] = $1; pane[np] = $2; cmd[np] = substr($0, length($1 " " $2 " ") + 1) }
      next
    }
    np && !again { cmd[np] = cmd[np] " " $0 }
    END {
      for (i = 1; i <= np; i++) {
        id = win[i]
        if (!(id in listed)) {
          if (maybe_astray(cmd[i])) print id " astray " pane[i]
          continue
        }
        if (!(pane[i] in untold) && launched(cmd[i])) {
          ours[id]++
          if (!(id in first)) first[id] = pane[i]
          if (pane[i] == ENVIRON["OWN"]) own[id] = 1
        } else {
          if (!(id in other)) other[id] = pane[i]
          if (!(id in unclear) && (brief == "" || (pane[i] in untold) || cmd[i] ~ /^ *$/ || typed_in(cmd[i]) || maybe(cmd[i]))) unclear[id] = pane[i]
        }
      }
      for (i = 1; i <= nw; i++) {
        id = w[i]
        if (id in done) continue
        done[id] = 1
        if ((id in ours) && (id in other)) print id " some " first[id] " " other[id]
        else if (id in own) print id " own"
        else if (id in ours) print id " all " ours[id]
        else if (id in unclear) print id " unknown " unclear[id]
        else if (id in other) print id " none"
      }
    }'
}

# tmux_launch_close <window> <server> <name> <n> <brief>: close the window only
# while the running server, the id and its name match and it holds exactly <n>
# panes, every one started by the launch of <name> on <brief>, all of it checked
# by tmux itself in the command that closes. The panes have to spell the answer out: a tmux that
# does not know part of the condition gives something else, and closes nothing.
# 0 closed or already gone; 1 left as it is; 2 tmux did not answer.
tmux_launch_close() {
  tmux_valid_server "$2" && tmux_launch_name "$3" && tmux_launch_brief "${5:-}" || return 1
  case $4 in '' | 0* | *[!0-9]*) return 1 ;; esac
  tlc_want='' tlc_n=0
  while [ "$tlc_n" -lt "$4" ]; do
    tlc_want="${tlc_want}y" tlc_n=$((tlc_n + 1))
  done
  tlc_rest="$5 * claude *--name $3 *,#{pane_start_command} }"
  tlc_pane="#{||:#{m:$TMUX_LAUNCH_START$tlc_rest,#{m:$TMUX_LAUNCH_START_34$tlc_rest}"
  tid_tmux if-shell -F -t "$1" \
    "#{==:$TMUX_SERVER_FORMAT/#{window_id}/#{window_name}/#{window_panes}/#{P:#{?$tlc_pane,y,n}},$2/$1/$3/$4/$tlc_want}" \
    "kill-window -t $1" >/dev/null 2>&1 </dev/null || :
  tlc_rc=0
  tmux_pin_read window "$1" || tlc_rc=$?
  case $tlc_rc in
    0) return 1 ;;
    1) return 0 ;;
  esac
  return 2
}
