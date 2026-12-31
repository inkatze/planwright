#!/bin/sh
# launch-holds.sh: what the launch script's own two holds say of a launch, in
# the words the core's launch check compares (docs/core-rewrite/launch-check.md).
# It admits and refuses nothing.
#
# Usage: launch-holds.sh --program <p> --fleet <dir> --name <session>
#          --kind <kind> [--launched <epoch>] [--seq <n>]
#
# Prints `usage<TAB><state><TAB><why>` and, for a kind that does local work,
# `bound<TAB><state><TAB><why>`, the state off, clear, held or unreadable and
# the why empty unless it is held. Exit: 0 nothing holds; 4 something does, or
# could not be read; 2 usage.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH

me=launch-holds
usage() {
  printf '%s\n' "usage: $me.sh --program <p> --fleet <dir> --name <session> --kind <kind> [--launched <epoch>] [--seq <n>]" >&2
  exit 2
}
script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2
[ -r "$script_dir/launch-holds-lib.sh" ] || {
  printf '%s\n' "$me: launch-holds-lib.sh is missing or unreadable (broken install)" >&2
  exit 2
}
# shellcheck disable=SC2034 # read by the library
FORMAT=1
# shellcheck source=scripts/launch-holds-lib.sh
. "$script_dir/launch-holds-lib.sh"

program='' fleet='' name='' kind='' launched=0 seq=''
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case $1 in
    --program) program=$2 ;;
    --fleet) fleet=$2 ;;
    --name) name=$2 ;;
    --kind) kind=$2 ;;
    --launched) launched=$2 ;;
    --seq) seq=$2 ;;
    *) usage ;;
  esac
  shift 2
done
case $program$name in *[!a-z0-9-]*) usage ;; esac
[ -n "$program" ] && [ -n "$fleet" ] && [ -n "$name" ] || usage
case $launched in '' | *[!0-9]*) usage ;; esac
case $seq in *[!0-9]*) usage ;; 0) seq='' ;; esac
# The kinds as the launch script holds them: a mission control never, and by
# the bound only those that do local work.
case $kind in
  mission-control) exit 0 ;;
  worker | reviewer | ad-hoc) bounded=1 ;;
  tower | orchestrator) bounded=0 ;;
  *) usage ;;
esac

rc=0
# say <input> <state> <why>
say() {
  case $2 in
    held) rc=4 ;;
    unreadable)
      rc=4
      printf '%s\n' "$me: $1 could not be read" >&2
      set -- "$1" "$2" ''
      ;;
  esac
  printf '%s\t%s\t%s\n' "$1" "$2" "$3"
}
usage_hold "$program"
say usage "$(usage_state)" "$uh_why"
if [ "$bounded" = 1 ]; then
  # shellcheck disable=SC2034 # read by the library
  REG="$fleet/mission-control/sessions"
  bound_hold "$name" "$launched" "$seq" || :
  say bound "$hc_state" "$hc_why"
fi
exit "$rc"
