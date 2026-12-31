#!/bin/sh
# ci-runner-speed.sh — log how fast a CI shard's runner is: its processor model
# and the time 500 process starts take. Logged, not judged: the fixed work is
# the same on every commit, unlike the suite, so it may later tell a slow runner
# from slow code. It must never fail a shard, so it exits 0 whatever is missing.
#
# Usage: ci-runner-speed.sh [<cpuinfo file>]   (default /proc/cpuinfo)
# Exit codes: 0 always.
set -u
cpuinfo=${1:-/proc/cpuinfo}

model=
if [ -r "$cpuinfo" ]; then
  model=$(grep -m1 'model name' "$cpuinfo")
fi
printf '%s\n' "${model:-model name unknown}"

# nanoseconds <stamp>: whether it is one. A date without %N prints less.
nanoseconds() {
  case "$1" in
    *[!0-9]*) return 1 ;;
  esac
  [ "${#1}" -ge 19 ]
}

start=$(date +%s%N)
if [ -x /bin/true ] && nanoseconds "$start"; then
  i=0
  while [ "$i" -lt 500 ]; do
    /bin/true
    i=$((i + 1))
  done
  end=$(date +%s%N)
  if nanoseconds "$end" && [ "$end" -ge "$start" ]; then
    printf 'fixed work: 500 process starts in %s ms\n' "$(((end - start) / 1000000))"
    exit 0
  fi
fi
echo "fixed work: not timed"
exit 0
