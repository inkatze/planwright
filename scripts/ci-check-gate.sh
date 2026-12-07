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
echo "lint: ${LINT_RESULT-}; plan: ${PLAN_RESULT-}; test: ${TEST_RESULT-}"
echo "core: ${CORE_RESULT-}; core-race: ${CORE_RACE_RESULT-}"
echo "core-dist: ${CORE_DIST_RESULT-}; core-smoke: ${CORE_SMOKE_RESULT-}"
echo "alpine-suite: ${ALPINE_RESULT-}; alpine-smoke: ${ALPINE_SMOKE_RESULT-}"
for r in "${LINT_RESULT-}" "${PLAN_RESULT-}" "${TEST_RESULT-}" "${CORE_RESULT-}" \
  "${CORE_RACE_RESULT-}" "${CORE_DIST_RESULT-}" "${CORE_SMOKE_RESULT-}" \
  "${ALPINE_RESULT-}" "${ALPINE_SMOKE_RESULT-}"; do
  [ "$r" = success ] || exit 1
done
exit 0
