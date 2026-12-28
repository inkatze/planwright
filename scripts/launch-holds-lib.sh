# shellcheck shell=sh
# shellcheck disable=SC2034,SC2154 # the sourcing script sets what this reads and reads what this sets
# launch-holds-lib.sh: what holds a launch in scripts/mission-control-launch.sh.
# The two holds that decide while the core's launch check is switched off, the
# registry reads they make, and the calls that ask the core
# (docs/core-rewrite/launch-check.md). Sourced, never executed. The caller sets
# script_dir, FORMAT (the registry row form it knows), REG (the session
# registry) and, to ask the core, FH (the fleet home), program, name and
# sanitize_printable (echo-safety.sh).

# row_get <file> <key> — print the value of <key> in a registry row.
row_get() {
  awk -F '\t' -v k="$2" '$1 == k { print substr($0, length(k) + 2); exit }' "$1"
}

# row_format_ok <file> — 0 when the row's format field is this launcher's.
row_format_ok() {
  [ "$(row_get "$1" format)" = "$FORMAT" ]
}

# usage_hold <program>: uh_rc 0 held, 1 clear, anything else unreadable, and
# uh_why what holds, empty when clear.
usage_hold() {
  uh_out=$(/bin/bash "$script_dir/mc-usage.sh" held --program "$1" </dev/null 2>/dev/null)
  uh_rc=$?
  # A failure exits 1 as clear does, so clear is only the word itself.
  [ "$uh_rc" -ne 1 ] || [ "$uh_out" = clear ] || uh_rc=2
  case $uh_rc in
    0) uh_why=$(printf '%s\n' "$uh_out" | awk -F '\t' 'NR == 1 { print ($2 == "quota") ? "a session stopped on the claude usage limit" : "the " $2 " usage window is at " $3 "%" }') ;;
    1) uh_why="" ;;
    *) uh_why="the usage hold cannot be read" ;;
  esac
}

# usage_state: what usage_hold read, by the word the core compares.
usage_state() {
  case $uh_rc in 0) echo held ;; 1) echo clear ;; *) echo unreadable ;; esac
}

# host_live_counts <own-name> <own-launched> [<own-seq>] — one
# "<program><TAB><working><TAB><waiting>" line per program holding
# registered non-mission-control sessions in the
# shared registry that reserved before the named session (its own row and
# later reservations left out): a lower reservation sequence when both rows
# carry one, else a launch time no later than <own-launched>. A remote host's sessions sit in that
# host's registry (scripts/fleet-remote.sh), so they are never counted here.
host_live_counts() {
  hl_own=$1 hl_when=$2 hl_own_seq=${3:-}
  hl_rows=''
  set +f
  set -- "$REG"/mc-*
  set -f
  for f in "$@"; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    case ${f##*/} in *.tmp.* | "$hl_own") continue ;; esac
    row_format_ok "$f" || continue
    hl_sq=$(row_get "$f" seq)
    case $hl_sq in '' | *[!0-9]*) hl_sq='' ;; esac
    if [ -n "$hl_sq" ] && [ -n "$hl_own_seq" ]; then
      [ "$hl_sq" -lt "$hl_own_seq" ] || continue
    else
      # A row or a launch with no sequence (an older row, an adopted session)
      # falls back to the launch time; a row launched in the same second counts.
      hl_at=$(row_get "$f" launched)
      case $hl_at in '' | *[!0-9]*) hl_at=0 ;; esac
      [ "$hl_at" -le "$hl_when" ] || continue
    fi
    [ "$(row_get "$f" kind)" != mission-control ] || continue
    hl_p=$(row_get "$f" program)
    [ -n "$hl_p" ] || continue
    hl_w=w
    [ -z "$(row_get "$f" waiting)" ] || hl_w=z
    hl_rows="$hl_rows$hl_p $hl_w
"
  done
  printf '%s' "$hl_rows" | awk 'NF { if ($2 == "w") w[$1]++; else z[$1]++; p[$1] = 1 }
    END { for (k in p) printf "%s\t%d\t%d\n", k, w[k] + 0, z[k] + 0 }' | sort
}

# bound_hold <own-name> <own-launched> [<own-seq>]: hc_limit the host-wide
# bound, a number or off, and hc_why what holds, empty when nothing does.
# hc_state is the word the core compares. Returns 1 when the bound cannot be
# resolved.
bound_hold() {
  hc_why='' hc_state=unreadable
  hc_limit=$(/bin/sh "$script_dir/resolve-config-knob.sh" --key fleet_host_max_live_workers --type threshold --no-degrade </dev/null 2>/dev/null) \
    || return 1
  hc_state=off
  [ "$hc_limit" != off ] || return 0
  hc_state=clear
  hc_held=$(host_live_counts "$1" "$2" "${3:-}")
  hc_total=$(printf '%s\n' "$hc_held" | awk -F '\t' '{ n += $2 } END { print n + 0 }')
  hc_idle=$(printf '%s\n' "$hc_held" | awk -F '\t' '{ n += $3 } END { print n + 0 }')
  [ "$hc_total" -ge "$hc_limit" ] || return 0
  hc_who=$(printf '%s\n' "$hc_held" | awk -F '\t' '$2 > 0 { printf "%s%s %s", (c++ ? ", " : ""), $1, $2 }')
  hc_state=held
  hc_why="this host already runs $hc_total working sessions across programs (${hc_who:-none}), at the host-wide bound of $hc_limit (fleet_host_max_live_workers); $hc_idle waiting sessions are not counted"
}

# launch_core <verb> [<arg>...]: one call of the core's launch check. What it
# writes on stderr goes to the file lc_errf names, if one is open.
launch_core() {
  lc_verb=$1
  shift
  "$script_dir/../libexec/planwright" launch-check "$lc_verb" --program "$program" --fleet "$FH" "$@" 2>"${lc_errf:-/dev/null}" </dev/null
}

# launch_core_listen: keep what the next calls write on stderr, until
# launch_core_tell <0|1> drops it, on 0 after showing its last line.
launch_core_listen() {
  lc_errf=$(mktemp "${TMPDIR:-/tmp}/launch-core.XXXXXX") || lc_errf=''
}
launch_core_tell() {
  [ -n "$lc_errf" ] || return 0
  if [ "$1" = 0 ] && [ -s "$lc_errf" ]; then
    printf '%s\n' "$(sanitize_printable "$(tail -n 1 "$lc_errf" | cut -c1-300)")" >&2
  fi
  rm -f "$lc_errf"
  lc_errf=''
}

# launch_core_decides: 0 when the core's launch check decides this launch,
# else 1 and the caller's own holds do. lc_off is 1 when the core itself said
# so, and can then be handed their readings. Once the core has decided in this
# fleet home (its mark is there, or cannot be looked for), one that cannot
# answer still decides, so launch_core_admits refuses. Only then may the call
# fetch a core: a launch never waits on a download to be told the switch is
# off.
launch_core_decides() {
  lc_off=0
  lc_mark=1
  if [ ! -e "$FH/mission-control/launch-check-live" ] && [ ! -L "$FH/mission-control/launch-check-live" ] \
    && { [ ! -d "$FH/mission-control" ] || [ -x "$FH/mission-control" ]; }; then
    lc_mark=0
  fi
  launch_core_listen
  if [ "$lc_mark" = 1 ]; then
    lc_said=$(unset PLANWRIGHT_CORE_NO_FETCH && launch_core deciding) || lc_said=''
  else
    lc_said=$(PLANWRIGHT_CORE_NO_FETCH=1 && export PLANWRIGHT_CORE_NO_FETCH && launch_core deciding) || lc_said=''
  fi
  lc_rc=1
  case $lc_said in
    "switch$(printf '\t')live") lc_rc=0 ;;
    "switch$(printf '\t')off") lc_off=1 ;;
    *) [ "$lc_mark" = 0 ] || lc_rc=0 ;;
  esac
  launch_core_tell "$lc_rc"
  return "$lc_rc"
}

# launch_core_admits <arg>...: 0 when the core admits the launch the
# arguments describe, else 1 with lc_why its refusal. lc_said is its answer,
# whose later lines say what the launch is recorded for. A core older than the
# launch rules takes none of their arguments (launch-rules-lib.sh, sourced by a
# caller that passes --scope): it is asked once more without them, and must
# still be that core afterwards.
launch_core_admits() {
  lc_rc=0
  launch_core_listen
  lc_said=$(unset PLANWRIGHT_CORE_NO_FETCH && launch_core admit "$@") || lc_rc=$?
  case $lc_rc:" $* " in 2:*" --scope "*) lc_older=1 ;; *) lc_older=0 ;; esac
  if [ "$lc_older" = 1 ] && launch_rules_unknown "$FH"; then
    lc_left=$#
    while [ "$lc_left" -gt 0 ]; do
      case $1 in
        --scope | --placed | --brief | --goal | --reason | --reason-held | --queued | --dispatched) ;;
        --operator-asked | --carried)
          [ "$1" = --carried ] || set -- "$@" "$1"
          shift
          lc_left=$((lc_left - 1))
          continue
          ;;
        *) set -- "$@" "$1" "$2" ;;
      esac
      shift 2
      lc_left=$((lc_left - 2))
    done
    launch_core_tell 1
    launch_core_listen
    lc_rc=0
    lc_said=$(unset PLANWRIGHT_CORE_NO_FETCH && launch_core admit "$@") || lc_rc=$?
    launch_rules_unknown "$FH" || lc_rc=1 lc_said=''
  fi
  launch_core_tell 0
  lc_why=''
  case $lc_rc:$lc_said in
    0:admitted | "0:admitted
"*) return 0 ;;
    4:"refused$(printf '\t')"?*) lc_why=${lc_said#"refused$(printf '\t')"} ;;
    *) lc_why="refusing to launch $name: the core's launch check decides launches here and could not judge this one (exit $lc_rc)" ;;
  esac
  return 1
}

# launch_core_observe <usage state> <bound state> <arg>...: hand the core what
# the caller's own holds said, for comparison; an empty state was not read.
# Whatever comes of it, the launch goes on.
launch_core_observe() {
  [ "$lc_off" = 1 ] || return 0
  lo_usage=$1 lo_bound=$2
  shift 2
  [ -z "$lo_usage" ] || set -- "$@" --reading "usage=$lo_usage"
  [ -z "$lo_bound" ] || set -- "$@" --reading "bound=$lo_bound"
  (PLANWRIGHT_CORE_NO_FETCH=1 && export PLANWRIGHT_CORE_NO_FETCH && launch_core observe "$@") >/dev/null || :
}
