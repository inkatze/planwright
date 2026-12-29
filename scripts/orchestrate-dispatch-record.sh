#!/bin/sh
# orchestrate-dispatch-record.sh: the core's own record that /orchestrate
# dispatched a unit (docs/core-rewrite/launch-rules.md). A launch of a signed
# spec's task that has none is refused once the core's launch rules are switched
# on.
#
# Usage: orchestrate-dispatch-record.sh record|end <spec-dir> <id>...
#            [--repo-root <dir>]
#   record  before the unit's branch is created, under the per-spec lock. The
#           core has each task selected (orchestrate-select.sh --task) and gated
#           (orchestrate-meta-step.sh gate) first, and records no dispatch
#           otherwise.
#   end     after a launch that failed and left no worker.
#   <id>    the unit's tasks, in the order its branch names them.
#   --repo-root  the primary checkout the step runs from, passed to the gate.
#
# Output: the core's answer: `off` where no core answers and its rules never
# decided, or where they do not decide now and no dispatch was recorded, `recorded`
# and a line saying what the unit is for (`goal<TAB><goal>` or
# `reason<TAB><words>`), `ended`, or `refused<TAB><why>`.
#
# Exit codes: 0 answered; 1 a task is not ready, or the forge did not say for
# now; 2 usage; 4 a task could not be checked or the gate stopped it; 5 the
# record could not be written.
#
# Portable POSIX sh (bash 3.2 / BSD tooling); no eval.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH

me=orchestrate-dispatch-record
script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2
for lib in echo-safety.sh launch-rules-lib.sh; do
  [ -r "$script_dir/$lib" ] || {
    printf '%s\n' "$me: $lib is missing or unreadable (broken install)" >&2
    exit 2
  }
done
# shellcheck source=scripts/echo-safety.sh
. "$script_dir/echo-safety.sh"
# shellcheck source=scripts/launch-rules-lib.sh
. "$script_dir/launch-rules-lib.sh"

usage() {
  printf '%s\n' "usage: $me.sh record|end <spec-dir> <id>... [--repo-root <dir>]" >&2
  exit 2
}
[ "$#" -ge 3 ] || usage
act=$1
case $act in record | end) ;; *) usage ;; esac
shift
case $1 in '' | -*) usage ;; esac

# With no fleet home nothing says the rules were ever live here, and the core
# answers for them.
fleet=$(/bin/sh "$script_dir/fleet-state.sh" root 2>/dev/null </dev/null) || fleet=/
lr_mark="$fleet/mission-control/launch-rules-live"
launch_rules_core dispatch "$act" --fleet "$fleet" "$@"
case $lr_rc:$lr_first in
  0:off | 0:recorded | 0:ended)
    printf '%s\n' "$lr_said"
    exit 0
    ;;
  [145]:"refused	"?*)
    printf '%s\n' "$lr_first"
    printf '%s\n' "$me: $(sanitize_printable "${lr_first#"refused	"}")" >&2
    exit "$lr_rc"
    ;;
esac
if ! launch_rules_marked; then
  [ "$lr_rc" -ne 2 ] || [ -z "$lr_err" ] || printf '%s\n' "$me: $lr_err" >&2
  echo off
  exit 0
fi
printf '%s\n' "$me: the core's launch rules decide launches here and could not record this dispatch (exit $lr_rc)${lr_err:+: $lr_err}" >&2
exit 5
