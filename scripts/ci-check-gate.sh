#!/bin/sh
# ci-check-gate.sh — the `check` job's gate: print each job result the job
# reads from its environment and fail unless every one is `success`, so a
# skipped or cancelled job fails the gate as a failed one does.
#
# Usage: ci-check-gate.sh (no arguments; reads LINT_RESULT, PLAN_RESULT,
#   TEST_RESULT, CORE_RESULT, CORE_RACE_RESULT, CORE_DIST_RESULT,
#   CORE_SMOKE_RESULT, ALPINE_RESULT, ALPINE_SMOKE_RESULT)
# Exit codes: 0 every job succeeded; 1 one did not, or its result is unset;
#   2 usage.
set -u
if [ "$#" -ne 0 ]; then
  echo "usage: ci-check-gate.sh" >&2
  exit 2
fi
printf 'lint: %s; plan: %s; test: %s\n' "${LINT_RESULT-}" "${PLAN_RESULT-}" "${TEST_RESULT-}"
printf 'core: %s; core-race: %s\n' "${CORE_RESULT-}" "${CORE_RACE_RESULT-}"
printf 'core-dist: %s; core-smoke: %s\n' "${CORE_DIST_RESULT-}" "${CORE_SMOKE_RESULT-}"
printf 'alpine-suite: %s; alpine-smoke: %s\n' "${ALPINE_RESULT-}" "${ALPINE_SMOKE_RESULT-}"
for r in "${LINT_RESULT-}" "${PLAN_RESULT-}" "${TEST_RESULT-}" "${CORE_RESULT-}" \
  "${CORE_RACE_RESULT-}" "${CORE_DIST_RESULT-}" "${CORE_SMOKE_RESULT-}" \
  "${ALPINE_RESULT-}" "${ALPINE_SMOKE_RESULT-}"; do
  [ "$r" = success ] || exit 1
done
exit 0
