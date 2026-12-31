#!/bin/sh
# core-shadow-hook.sh — the hook entry the core executable runs behind while
# it shadows the shell guards: it hands the hook payload to
# `planwright hook <event>`, which decides the call and logs the decision,
# and answers the harness nothing, so no session's permission outcome changes,
# save a question the live question check returns to its session. At
# posttooluse it hands over the operator's answer to a selector instead: that
# event decides no call and logs no decision. Nor do userpromptsubmit and
# stop, which hand over each message a session receives and the end of each
# turn, for the request ledger.
#
# Usage: core-shadow-hook.sh <event> < <hook payload>, the event one of
#   pretooluse, posttooluse, permissiondenied, userpromptsubmit and stop
# Output: on stdout, only a one-line PreToolUse refusal, or at a turn's end a
#   one-line message or hold, that the executable prints on a clean exit, and
#   nothing else it prints; on stderr, what the executable says and why a call
#   was not logged. Exit: 0 always.
#
# The executable is reached through the launcher with fetching turned off: a
# tool call never waits on a download, so with no verified executable
# installed the call is skipped with the launcher's warning, which names the
# command that installs it. A failing executable is reported the same way and
# still exits 0: an older pinned one that does not know the hook verb exits
# 2, which the harness would read as a refusal of the call.
set -u

case "$#:${1:-}" in
  1:pretooluse | 1:posttooluse | 1:permissiondenied | 1:userpromptsubmit | 1:stop) ;;
  *)
    echo "core-shadow-hook: usage: core-shadow-hook.sh pretooluse|posttooluse|permissiondenied|userpromptsubmit|stop" >&2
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
out=$("$launcher" hook "$1") || rc=$?
if [ "$rc" != 0 ]; then
  printf '%s\n' "core-shadow-hook: the core's $1 hook did not run to its end (exit $rc), so this call is not logged; the tool call is not affected" >&2
  exit 0
fi
nl='
'
# At a turn's end it is a message to the operator or a hold on the turn, each
# one string, which the core writes with no quote in it, escaped or not.
if [ "$1" = stop ]; then
  prefix='{"systemMessage":"'
  suffix='"}'
  case $out in
    "$prefix"*) ;;
    *) prefix='{"decision":"block","reason":"' ;;
  esac
  case $out in
    "$prefix"*"$suffix") ;;
    *) exit 0 ;;
  esac
  text=${out#"$prefix"}
  text=${text%"$suffix"}
  case $text in
    *'"'* | *"\\" | *"$nl"*) ;;
    *) printf '%s\n' "$out" ;;
  esac
  exit 0
fi
# The one other answer passed on is a refusal of a tool call on one line, which
# the core gives only to return a question bound for the operator once its check
# is live: whatever else the core prints, an allow above all, could loosen a
# call the shell guards hold. Its reason holds no quote or backslash, so no
# key can follow the refusal's own.
[ "$1" = pretooluse ] || exit 0
prefix='{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"'
suffix='"}}'
case $out in
  "$prefix"*"$suffix") ;;
  *) exit 0 ;;
esac
reason=${out#"$prefix"}
reason=${reason%"$suffix"}
case $reason in
  *'"'* | *"\\"* | *"$nl"*) ;;
  *) printf '%s\n' "$out" ;;
esac
exit 0
