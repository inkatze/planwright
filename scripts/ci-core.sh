#!/bin/sh
# ci-core.sh — the core CI jobs' gate step: run one of the core executable's
# Go gates, as `mise run check` does, so the workflow step holds no logic of
# its own.
#
# Usage: ci-core.sh check:go | check:go-race
# Exit codes: the task's own; 2 usage.
set -u
if [ "$#" -eq 1 ]; then
  case "$1" in
    check:go | check:go-race) exec mise run "$1" ;;
  esac
fi
echo "usage: ci-core.sh check:go | check:go-race" >&2
exit 2
