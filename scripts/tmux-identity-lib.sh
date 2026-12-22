# shellcheck shell=sh disable=SC2034 # TH_*, TP_NOW and TP_WHY are read by the scripts sourcing it
# tmux-identity-lib.sh — a tmux window or pane id names one window only for
# the life of the server that issued it: a restarted server numbers from @0
# and %0 again, so a bare recorded id can name an unrelated window, mission
# control's own included. Every id planwright records is pinned to the server
# that issued it (TMUX_SERVER_FORMAT: its pid and start time) and to the
# window's name, and these helpers read that pin and act only through it.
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

# tmux_mark_left <window> <server> <name>: mark a window its session's retire
# or failed launch left open, while the pin holds. It keeps the session's
# name, so without the mark a later lookup by that name would take what is
# left in it for its own.
# The mark is the window's own id: a format also reads the option from the
# pane, session and server scopes, where any other value would mark them all.
# 0 once the mark reads back.
tmux_mark_left() {
  tid_tmux if-shell -F -t "$1" "#{==:$TMUX_SERVER_FORMAT/#{window_id}/#{window_name},$2/$1/$3}" \
    "set-option -w -t $1 @planwright_left_open $1" >/dev/null 2>&1 </dev/null || :
  [ "$(tid_tmux display-message -p -t "$1" '#{@planwright_left_open}' 2>/dev/null </dev/null)" = "$1" ]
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

# tmux_pin_close <window|pane> <target> <server> <name> [<window>]: close the target
# only while the running server, the id and its window name all match the
# pin, the match checked by tmux itself in the command that closes, so a
# server restarted in between is never acted on. A window goes only while it
# holds one pane, checked in that same command: a second one is work nobody
# recorded, so a caller that knows its pane closes the pane instead. A pane
# given with the window it was recorded in goes only while it is in that
# window, checked in the same command too: two windows can share a name. TP_WHY
# says why nothing was done. 0 closed; 1 not a target (a mismatch, or no pin
# recorded), and nothing was done to tmux; 2 unknown, left as it is; 3 already
# gone; 4 a window left open over more than one pane.
tmux_pin_close() {
  TP_WHY=''
  if ! tmux_valid_server "$3"; then
    TP_WHY="not closing $2: it was recorded without its tmux server, so its id may name another window now"
    return 1
  fi
  if ! tmux_valid_name "$4"; then
    TP_WHY="not closing $2: it was recorded without a window name its pin can check"
    return 1
  fi
  case $1 in
    window) tpc_c=kill-window tpc_f='#{window_id}' tpc_one='#{==:#{window_panes},1}' ;;
    pane)
      tpc_c=kill-pane tpc_f='#{pane_id}' tpc_one=1
      [ -z "${5:-}" ] || tpc_one="#{==:#{window_id},$5}"
      ;;
    *) return 2 ;;
  esac
  tpc_rc=0
  tmux_pin_read "$1" "$2" || tpc_rc=$?
  case $tpc_rc in
    1) return 3 ;;
    2)
      TP_WHY="not closing $2: tmux did not answer for it"
      return 2
      ;;
  esac
  if [ "$TP_SERVER" != "$3" ]; then
    TP_WHY="not closing $2: that id now belongs to a tmux server started after it was recorded"
    return 1
  fi
  if [ "$TP_NAME" != "$4" ]; then
    TP_WHY="not closing $2: its window is no longer named $4"
    return 1
  fi
  tid_tmux if-shell -F -t "$2" "#{&&:$tpc_one,#{==:$TMUX_SERVER_FORMAT/$tpc_f/#{window_name},$3/$2/$4}}" "$tpc_c -t $2" >/dev/null 2>&1 </dev/null || :
  tpc_rc=0
  tmux_pin_read "$1" "$2" || tpc_rc=$?
  case $tpc_rc in
    1) return 0 ;;
    0)
      if [ "$TP_NOW" = "$3/$2/$4" ]; then
        if [ "$1" = window ]; then
          tpc_n=$(tid_tmux display-message -p -t "$2" '#{window_panes}' 2>/dev/null </dev/null) || tpc_n=''
          case $tpc_n in
            '' | *[!0-9]* | 0 | 1) ;;
            *)
              TP_WHY="$2 holds $tpc_n panes"
              return 4
              ;;
          esac
        fi
        if [ "$1" = pane ] && [ -n "${5:-}" ]; then
          tpc_rc=0
          tmux_pane_in "$2" "$5" || tpc_rc=$?
          if [ "$tpc_rc" = 1 ]; then
            TP_WHY="not closing $2: it is not in $5, the window recorded with it"
            return 1
          fi
        fi
        TP_WHY="$2 did not close"
        return 2
      fi
      TP_WHY="not closing $2: it changed while it was being closed"
      return 1
      ;;
  esac
  TP_WHY="tmux did not answer for $2 after closing it"
  return 2
}
