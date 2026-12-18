#!/bin/sh
# core-shadow-hook.sh — the hook entry the core executable runs behind while
# it shadows the shell guards: it hands the hook payload to
# `planwright hook <event>`, which decides the call and logs the decision,
# and answers the harness nothing, so no session's permission outcome changes.
#
# Usage: core-shadow-hook.sh pretooluse|permissiondenied < <hook payload>
# Output: nothing on stdout, whatever the executable prints; on stderr, why a
#   call was not logged. Exit: 0 always.
#
# The executable is reached through the launcher with fetching turned off: a
# tool call never waits on a download, so with no verified executable
# installed the call is skipped with the launcher's warning, which names the
# command that installs it. A failing executable is reported the same way and
# still exits 0: an older pinned one that does not know the hook verb exits
# 2, which the harness would read as a refusal of the call.
set -u

case "$#:${1:-}" in
  1:pretooluse | 1:permissiondenied) ;;
  *)
    echo "core-shadow-hook: usage: core-shadow-hook.sh pretooluse|permissiondenied" >&2
    exit 0
    ;;
esac

case $0 in
  */*) self_dir=${0%/*} ;;
  *) self_dir=. ;;
esac
launcher=$self_dir/../libexec/planwright
if [ ! -x "$launcher" ]; then
  printf '%s\n' "core-shadow-hook: no launcher at $launcher, so this call is not logged; the tool call is not affected" >&2
  exit 0
fi

# A fixture release stands in for the committed pin, which no tool call may do.
unset PLANWRIGHT_CORE_FIXTURE_RELEASE PLANWRIGHT_CORE_FIXTURE_OPT_IN PLANWRIGHT_CORE_FIXTURE_BOUND
PLANWRIGHT_CORE_NO_FETCH=1
export PLANWRIGHT_CORE_NO_FETCH

rc=0
err=$({ "$launcher" hook "$1" >/dev/null; } 2>&1) || rc=$?
[ -z "$err" ] || printf '%s\n' "$err" >&2
[ "$rc" = 0 ] \
  || printf '%s\n' "core-shadow-hook: the core's $1 hook did not run to its end (exit $rc), so this call is not logged; the tool call is not affected" >&2
exit 0
