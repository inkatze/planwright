# shellcheck shell=sh
# shellcheck disable=SC2034,SC2154 # the sourcing script reads what this sets and sets script_dir
# launch-rules-lib.sh: what a launch says it is for, and the call that asks the
# core whether its rules let the launch start (docs/core-rewrite/launch-rules.md).
# Sourced, never executed. The caller sets script_dir and has sourced
# echo-safety.sh.

LP_GOAL='' LP_REASON='' LP_HELD='' LP_CARRIED='' LP_QUEUED='' LP_WORD=''
lr_goal='' lr_reason='' lr_held='' lr_why='' lr_off='' lr_taken=''

# launch_purpose_arg <flag> <value>: take --goal, --reason, --reason-held,
# --queued or --dispatched; 1 with lr_why when the value has no form a record can hold or the
# flag was given before. Repeats no value, which may be the operator's words.
launch_purpose_arg() {
  lr_why=''
  case $2 in
    *[[:cntrl:]]*) lr_why="$1 takes one line without control characters" ;;
    '') lr_why="$1 takes a value" ;;
  esac
  [ -z "$lr_why" ] || return 1
  case $1 in
    --goal)
      case $2 in [!a-z0-9]* | *[!a-z0-9-]*) lr_why="--goal takes a goal's name: lowercase letters, digits and hyphens, at most 64" ;; esac
      [ "${#2}" -le 64 ] || lr_why="--goal takes a goal's name of at most 64 characters"
      [ -z "$LP_GOAL" ] || lr_why="--goal is given twice"
      LP_GOAL=$2
      ;;
    --reason)
      [ "${#2}" -le 1000 ] || lr_why="--reason takes at most 1000 bytes"
      [ "$2" != - ] || lr_why="--reason takes words"
      [ -z "$LP_REASON" ] || lr_why="--reason is given twice"
      LP_REASON=$2
      ;;
    --reason-held)
      case $2 in [!A-Za-z0-9]* | *[!A-Za-z0-9._=@:-]*) lr_why="--reason-held takes the name of a launch" ;; esac
      [ "${#2}" -le 128 ] || lr_why="--reason-held takes the name of a launch, at most 128 characters"
      [ -z "$LP_HELD" ] || lr_why="--reason-held is given twice"
      LP_HELD=$2
      ;;
    --queued)
      case $2 in q[0-9]*.[0-9a-f]*) ;; *) lr_why="--queued takes the id of a queue entry" ;; esac
      case ${2#q} in *[!0-9a-f.]*) lr_why="--queued takes the id of a queue entry" ;; esac
      [ -z "$LP_QUEUED" ] || lr_why="--queued is given twice"
      LP_QUEUED=$2
      ;;
    --dispatched)
      case $2 in [!A-Za-z0-9]* | *[!A-Za-z0-9._:/-]*) lr_why="--dispatched takes <host>:<owner>/<repository>" ;; esac
      case $2 in *:*/*) ;; *) lr_why="--dispatched takes <host>:<owner>/<repository>" ;; esac
      [ "${#2}" -le 256 ] || lr_why="--dispatched takes <host>:<owner>/<repository>, at most 256 characters"
      [ -z "$LP_WORD" ] || lr_why="--dispatched is given twice"
      LP_WORD=$2
      ;;
  esac
  [ -z "$lr_why" ]
}

# launch_purpose_given: 0 when the caller gave --goal, --reason, --reason-held
# or --queued.
launch_purpose_given() { [ -n "$LP_GOAL$LP_REASON$LP_HELD$LP_QUEUED" ]; }

# launch_rules_told <answer>: lr_goal, lr_reason and lr_held, what the core
# recorded the launch for or, its rules being off, was given, from the lines
# after its answer's first; lr_off, 1 when the launch is to be watched; and
# lr_taken, 1 when a dispatch was recorded for it on another host's word.
launch_rules_told() {
  lr_off='' lr_taken=''
  case $1 in *"
dispatch	taken"*) lr_taken=1 ;; esac
  case $1 in
    *"
watched	"*) ;;
    off | "off
"* | *"
rules	off"*) lr_off=1 ;;
  esac
  lr_goal=$(printf '%s\n' "$1" | sed -n '2,$s/^goal	//p' | head -n 1)
  lr_reason=$(printf '%s\n' "$1" | sed -n '2,$s/^reason	//p' | head -n 1)
  lr_held=$(printf '%s\n' "$1" | sed -n '2,$s/^reason-held	//p' | head -n 1)
}

# launch_rules_judge <launcher|flight|offload|queue> <fleet home> <name>
# [<arg>...]: 0 when the launch may start, else 1 with lr_why the refusal. While
# the rules are switched off, or no core answers and they never decided in this
# fleet home, every launch may start and nothing more is said. Only once they
# have decided here may the call fetch a core.
launch_rules_judge() {
  lr_goal='' lr_reason='' lr_held='' lr_why='' lr_off='' lr_taken=''
  launch_rules_ask judge "$@"
  case $lr_rc:$lr_first in
    0:off | 0:admitted)
      launch_rules_told "$lr_said"
      [ "$lr_first" = off ] || [ -z "$lr_err" ] || printf '%s\n' "$lr_err" >&2
      return 0
      ;;
    4:"refused	"?*)
      lr_why=$(sanitize_printable "${lr_first#"refused	"}")
      [ -z "$lr_err" ] || printf '%s\n' "$lr_err" >&2
      return 1
      ;;
  esac
  # The core leaves its mark before it judges, so one that failed while it
  # decided is seen here.
  launch_rules_marked || return 0
  [ -z "$lr_err" ] || printf '%s\n' "$lr_err" >&2
  lr_why="refusing to launch $lr_name: the core's launch rules decide launches here and could not judge this one (exit $lr_rc)"
  return 1
}

# launch_rules_release <fleet home> <scope> <dir>: take back the dispatch that
# was recorded for a launch on another host's word, the launch not having
# started; 1 when it could not be.
launch_rules_release() {
  [ "$lr_taken" = 1 ] || return 0
  lr_taken=''
  lr_mark="$1/mission-control/launch-rules-live"
  launch_rules_core release --scope "$2" --dir "$3"
  [ "$lr_rc" = 0 ]
}

# launch_rules_watch <brief or empty> <launch_rules_judge's arguments>: once a
# launch the rules were off for is made, have the core's trial see it and record
# what it is for. Nothing waits on it: it runs on its own, over a copy of the
# opening of the brief, which its caller may remove.
launch_rules_watch() {
  [ "$lr_off" = 1 ] || return 0
  lr_off=''
  lr_brief=$1
  shift
  if [ -n "$lr_brief" ] && lr_copy=$(mktemp "${TMPDIR:-/tmp}/launch-brief.XXXXXX"); then
    head -c 65537 <"$lr_brief" >"$lr_copy" 2>/dev/null || :
    set -- "$@" --brief "$lr_copy"
  else
    lr_copy=''
  fi
  (
    trap '' HUP
    launch_rules_ask watch "$@"
    [ -z "$lr_copy" ] || rm -f "$lr_copy"
  ) >/dev/null 2>&1 </dev/null &
}

# launch_rules_ask judge|watch <by> <fleet home> <name> [<arg>...]: one call
# about one launch, with what it was given for its purpose.
launch_rules_ask() {
  lr_verb=$1 lr_by=$2 lr_fleet=$3 lr_name=$4
  shift 4
  lr_mark="$lr_fleet/mission-control/launch-rules-live"
  set -- --by "$lr_by" --fleet "$lr_fleet" --name "$lr_name" "$@"
  [ -z "$LP_GOAL" ] || set -- "$@" --goal "$LP_GOAL"
  [ -z "$LP_REASON" ] || set -- "$@" --reason "$LP_REASON"
  [ -z "$LP_HELD" ] || set -- "$@" --reason-held "$LP_HELD"
  [ -z "$LP_CARRIED" ] || set -- "$@" --carried
  [ -z "$LP_QUEUED" ] || set -- "$@" --queued "$LP_QUEUED"
  [ -z "$LP_WORD" ] || set -- "$@" --dispatched "$LP_WORD"
  launch_rules_core "$lr_verb" "$@"
}

# launch_rules_unknown <fleet home>: 0 when the core that answers is older than
# the launch rules, which never decided in this fleet home.
launch_rules_unknown() {
  lr_mark="$1/mission-control/launch-rules-live"
  ! launch_rules_marked || return 1
  lr_rc=0
  (unset PLANWRIGHT_CORE_NO_FETCH && exec "$script_dir/../libexec/planwright" launch-rules goals) >/dev/null 2>&1 </dev/null || lr_rc=$?
  [ "$lr_rc" = 2 ]
}

# launch_rules_core <arg>...: one call of the core's launch rules, lr_mark being
# set: lr_rc its exit, lr_said its answer, lr_first that answer's first line and
# lr_err the last line it wrote on stderr.
launch_rules_core() {
  lr_rc=0
  lr_errf=$(mktemp "${TMPDIR:-/tmp}/launch-rules.XXXXXX") || lr_errf=''
  if launch_rules_marked; then
    lr_said=$(unset PLANWRIGHT_CORE_NO_FETCH && "$script_dir/../libexec/planwright" launch-rules "$@" 2>"${lr_errf:-/dev/null}" </dev/null) || lr_rc=$?
  else
    lr_said=$(PLANWRIGHT_CORE_NO_FETCH=1 && export PLANWRIGHT_CORE_NO_FETCH && "$script_dir/../libexec/planwright" launch-rules "$@" 2>"${lr_errf:-/dev/null}" </dev/null) || lr_rc=$?
  fi
  lr_err=''
  if [ -n "$lr_errf" ]; then
    lr_err=$(sanitize_printable "$(tail -n 1 "$lr_errf" | cut -c1-300)")
    rm -f "$lr_errf"
  fi
  lr_first=$(printf '%s\n' "$lr_said" | head -n 1)
}

# launch_rules_marked: 0 when the rules have decided in this fleet home, or it
# cannot be looked at.
launch_rules_marked() {
  [ -e "$lr_mark" ] || [ -L "$lr_mark" ] || { [ -d "${lr_mark%/*}" ] && [ ! -x "${lr_mark%/*}" ]; }
}
