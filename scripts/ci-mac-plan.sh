#!/bin/sh
# ci-mac-plan.sh — where ci.yml's macOS jobs run and in how many shards: print
# `runner=` and `shards=` for $GITHUB_OUTPUT, the reason on stderr and in the
# run summary. The offload Mac's self-hosted runner takes a push once the
# repository variable switches it on; GitHub's hosted macOS takes every other
# case. The shards are set on a pull request too, where no job reads them, so
# the skipped macOS jobs' matrix always has a value.
#
# The hosted count fills two rounds of the five hosted Macs seen running at
# once; docs/ci-self-hosted-mac.md has the numbers.
#
# Usage: ci-mac-plan.sh (no arguments; reads EVENT, SWITCH, GITHUB_REPOSITORY
#   and GITHUB_STEP_SUMMARY)
# Exit codes: 0 printed; 2 usage; non-zero too, with nothing on stdout, when
#   an input it needs is unset or the summary cannot be written.
set -eu
if [ "$#" -ne 0 ]; then
  echo "usage: ci-mac-plan.sh" >&2
  exit 2
fi
runner=hosted
shards='[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]'
if [ "${SWITCH-}" != self-hosted ]; then
  reason="the PLANWRIGHT_MAC_RUNNER variable is not set to self-hosted"
elif [ "$EVENT" = push ]; then
  runner=self-hosted
  shards='[1, 2, 3, 4]'
  reason="a push to $GITHUB_REPOSITORY"
else
  reason="a $EVENT stays on hosted macOS"
fi
if [ "$EVENT" = push ]; then
  msg="macOS jobs: $runner runner, $shards shards ($reason)"
else
  msg="macOS jobs: not run on a $EVENT; they run once per push to main"
fi
printf '%s\n' "$msg" >&2
printf '%s\n' "$msg" >>"$GITHUB_STEP_SUMMARY"
printf 'runner=%s\nshards=%s\n' "$runner" "$shards"
