#!/bin/sh
# hook-heartbeat.sh — the PreToolUse hook a supervised session's first tool
# call is checked against: it touches the file PLANWRIGHT_HOOK_HEARTBEAT names,
# so the stream-json supervisor (scripts/fleet-streamjson.sh) can tell a
# session whose planwright hooks run from one where they are off (bare mode,
# safe mode, disableAllHooks, the plugin not loaded) and stop the latter.
#
# Usage: hook-heartbeat.sh < <PreToolUse payload>   (the payload is not read)
# Output: nothing; it never decides. Exit: 0 always, so a heartbeat that
#   cannot be written is never a refused tool call: the supervisor's check
#   is what fails closed.
#
# Registered for every tool, so it runs on every call in every session the
# plugin is loaded in: without the variable it ends at its first test.
set -u

hb=${PLANWRIGHT_HOOK_HEARTBEAT:-}
[ -n "$hb" ] || exit 0
# Only the supervisor's own name, so an inherited value cannot place an empty
# file anywhere else.
case $hb in
  /*/hook-heartbeat) ;;
  *) exit 0 ;;
esac
# Written once per session; a link is never followed.
[ -e "$hb" ] || [ -L "$hb" ] && exit 0
(umask 077 && set -C && : >"$hb") 2>/dev/null
exit 0
