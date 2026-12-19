#!/bin/bash
# Suite for scripts/ready-flip.sh as a caller of the core's readiness
# computation (`planwright readiness judge`), and for its --flight mode.
#
# Hermetic: the ready-flip fixture (a throwaway origin, a unit clone and a
# stub gh), with the helper run from a copy of this tree whose launcher is a
# stub: it answers the readiness verb from files and hands every other verb
# to this tree's real launcher, so the step records still go through the core.
# shellcheck disable=SC2119 # fixture takes optional arguments of its own, never the script's
unset CDPATH
REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
STEP_RECORD="$REPO_ROOT/scripts/step-record.sh"

failures=0
passes=0
pass() {
  echo "ok: $1"
  passes=$((passes + 1))
}
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
check() { # <label> <command...>
  local label=$1
  shift
  if "$@"; then pass "$label"; else fail "$label"; fi
}
not() { ! "$@"; }

TREE=$(mktemp -d "${TMPDIR:-/tmp}/ready-flip-core.XXXXXX") || exit 1
cp -R "$REPO_ROOT/scripts" "$REPO_ROOT/config" "$TREE/" || exit 1
mkdir -p "$TREE/libexec"
CORE_STUB="$TREE/stub"
mkdir -p "$CORE_STUB"
export CORE_STUB
{
  printf '#!/bin/sh\n'
  printf 'real=%s\n' "'$REPO_ROOT/libexec/planwright'"
  cat <<'STUB'
case ${1-} in
  readiness)
    printf '%s\n' "$*" >>"$CORE_STUB/log"
    printf '%s\n' "${PLANWRIGHT_CORE_NO_FETCH-unset}" >>"$CORE_STUB/nofetch"
    pwd -P >>"$CORE_STUB/cwd"
    [ ! -f "$CORE_STUB/answer" ] || sed "s/@HEAD@/$(git rev-parse HEAD)/g" "$CORE_STUB/answer"
    rc=0
    [ ! -f "$CORE_STUB/rc" ] || rc=$(cat "$CORE_STUB/rc")
    exit "$rc"
    ;;
esac
exec "$real" "$@"
STUB
} >"$TREE/libexec/planwright"
chmod +x "$TREE/libexec/planwright"
HELPER="$TREE/scripts/ready-flip.sh"

# shellcheck source=tests/lib/ready-flip-fixture.sh
. "$REPO_ROOT/tests/lib/ready-flip-fixture.sh"
trap 'rm -rf "$SANDBOX" "$TREE"' EXIT

# core <answer lines...> — the stub's next answer, @HEAD@ standing for HEAD;
# no lines answers nothing. CORE_RC sets its exit.
core() {
  rm -f "$CORE_STUB/answer" "$CORE_STUB/log" "$CORE_STUB/nofetch" "$CORE_STUB/cwd"
  [ "$#" = 0 ] || printf '%s\n' "$@" >"$CORE_STUB/answer"
  printf '%s\n' "${CORE_RC:-0}" >"$CORE_STUB/rc"
}
core_calls() { [ -f "$CORE_STUB/log" ] && wc -l <"$CORE_STUB/log" | tr -d ' ' || echo 0; }
core_args() { cat "$CORE_STUB/log" 2>/dev/null; }
mark() {
  mkdir -p "$F/wt/.git/planwright-core"
  : >"$F/wt/.git/planwright-core/readiness-live"
}
TAB=$(printf '\t')

echo "# the switch off: the flip is the shell's alone (REQ-H1.5)"
fixture
set_policy unit-owner
core "switch${TAB}off"
PLANWRIGHT_CORE_NO_FETCH=1 run_helper flip --spec specs/demo --task 1
check "a passing unit still flips (exit 0)" [ "$CODE" = 0 ]
check "the flip call ran" [ "$(calls 'pr ready')" = 1 ]
check "the core was asked once" [ "$(core_calls)" = 1 ]
check "it was asked about this PR, with the shell's two results" \
  [ "$(core_args)" = 'readiness judge --repo acme/widgets --pr 42 --field cadence=pass --field ci=pass' ]
check "the core may be fetched, whatever the caller inherited" [ "$(cat "$CORE_STUB/nofetch")" = unset ]
check "it ran from the unit checkout" [ "$(cat "$CORE_STUB/cwd")" = "$(cd "$F/wt" && pwd -P)" ]
check "the record carries no core row" not grep -q 'core-readiness' "$GHS/comment.1"

echo "# a core that cannot run changes nothing while it has never decided"
fixture
set_policy unit-owner
CORE_RC=1 core
run_helper flip --spec specs/demo --task 1
check "still flipped (exit 0)" [ "$CODE" = 0 ]
check "the flip call ran" [ "$(calls 'pr ready')" = 1 ]

echo "# the core's ci field follows the rollup the shell read"
fixture
set_policy unit-owner
echo failing >"$GHS/ci"
core "switch${TAB}off"
run_helper evaluate --spec specs/demo --task 1
check "a red rollup is not ready (exit 4)" [ "$CODE" = 4 ]
check "the core heard ci=fail" grep -q -- '--field ci=fail' "$CORE_STUB/log"

echo "# no check at all is ci=fail to the core"
fixture
set_policy unit-owner
echo none >"$GHS/ci"
core "switch${TAB}off"
run_helper evaluate --spec specs/demo --task 1
check "no check is not ready (exit 4)" [ "$CODE" = 4 ]
check "the core heard ci=fail" grep -q -- '--field ci=fail' "$CORE_STUB/log"

echo "# a decided checkout whose switch was turned back off is the shell's again"
fixture
set_policy unit-owner
mark
core "switch${TAB}off"
run_helper flip --spec specs/demo --task 1
check "flipped (exit 0)" [ "$CODE" = 0 ]
check "the flip call ran" [ "$(calls 'pr ready')" = 1 ]

echo "# a failed local precondition passes cadence alone"
fixture
set_policy unit-owner
printf 'more\n' >"$F/wt/more.txt"
gitf add more.txt
gitf commit -q -m 'feat: past the review'
gitf push -q origin "$BRANCH" 2>/dev/null
core "switch${TAB}off"
run_helper evaluate --spec specs/demo --task 1
check "an unreviewed commit is not ready (exit 4)" [ "$CODE" = 4 ]
check "the core heard cadence=fail" grep -q -- '--field cadence=fail' "$CORE_STUB/log"
check "and no ci result, since the rollup was not read" not grep -q -- '--field ci=' "$CORE_STUB/log"

echo "# step records that cannot be read send cadence=fail"
fixture
set_policy unit-owner
chmod 000 "$F/wt/.claude/steps"
if [ ! -r "$F/wt/.claude/steps" ]; then
  core "switch${TAB}off"
  run_helper evaluate --spec specs/demo --task 1
  chmod 700 "$F/wt/.claude/steps"
  check "unreadable step records: not ready (exit 4)" [ "$CODE" = 4 ]
  check "the core heard cadence=fail" grep -q -- '--field cadence=fail' "$CORE_STUB/log"
else
  chmod 700 "$F/wt/.claude/steps"
fi

echo "# the switch live and the core not ready: parked"
fixture
set_policy unit-owner
core "switch${TAB}live" "verdict${TAB}not-ready${TAB}spec-task${TAB}@HEAD@" \
  "cond${TAB}cadence${TAB}pass${TAB}converged" \
  "cond${TAB}operator-approval${TAB}fail${TAB}no ready-flip approval names the head"
run_helper flip --spec specs/demo --task 1
check "not flipped (exit 4)" [ "$CODE" = 4 ]
check "no flip call" [ "$(calls 'pr ready')" = 0 ]
check "the park names the core's predicate" grep -q 'core-readiness' <<<"$(bullet)"
check "the handoff names the failed condition" grep -q 'operator-approval' <<<"$OUT"

echo "# the switch live and the core ready: flipped, its row recorded, defects reported"
fixture
set_policy unit-owner
core "switch${TAB}live" "verdict${TAB}ready${TAB}spec-task${TAB}@HEAD@" \
  "cond${TAB}ci${TAB}pass${TAB}green" \
  "defect${TAB}hosted-review${TAB}PR-Agent ran more than once on abc"
run_helper flip --spec specs/demo --task 1
check "flipped (exit 0)" [ "$CODE" = 0 ]
check "the record carries a passing core row" grep -Eq '^\| core-readiness \| pass \| [^ |]' "$GHS/comment.1"
check "the defect is reported in the handoff" grep -q 'readiness defect: hosted-review' <<<"$OUT"

echo "# the switch live with a verdict on another head: not ready"
fixture
set_policy unit-owner
core "switch${TAB}live" "verdict${TAB}ready${TAB}spec-task${TAB}0123456789012345678901234567890123456789"
run_helper flip --spec specs/demo --task 1
check "a verdict on another head is not a pass (exit 4)" [ "$CODE" = 4 ]
check "no flip call" [ "$(calls 'pr ready')" = 0 ]

echo "# the switch live and the core unable to judge: its reason is named"
fixture
set_policy unit-owner
core "switch${TAB}live" "verdict${TAB}not-ready${TAB}other${TAB}" \
  "cond${TAB}core${TAB}fail${TAB}the readiness computation could not run: no session row"
run_helper flip --spec specs/demo --task 1
check "not flipped (exit 4)" [ "$CODE" = 4 ]
check "the handoff names the core's reason" grep -q 'could not run: no session row' <<<"$OUT"
check "and claims no head mismatch" not grep -q 'another head' <<<"$OUT"

echo "# once the core has decided in a checkout, its failure fails closed"
fixture
set_policy unit-owner
mark
CORE_RC=1 core
run_helper flip --spec specs/demo --task 1
check "not flipped (exit 4)" [ "$CODE" = 4 ]
check "no flip call" [ "$(calls 'pr ready')" = 0 ]
check "the park names the core's predicate" grep -q 'core-readiness' <<<"$(bullet)"
check "a decided checkout may fetch the core" [ "$(cat "$CORE_STUB/nofetch")" = unset ]

echo "# any entry at the mark is the mark, a dangling link included, as the core reads it"
fixture
set_policy unit-owner
mkdir -p "$F/wt/.git/planwright-core"
ln -s "$F/nowhere" "$F/wt/.git/planwright-core/readiness-live"
CORE_RC=1 core
run_helper flip --spec specs/demo --task 1
check "a dangling link: not flipped (exit 4)" [ "$CODE" = 4 ]
check "a dangling link: no flip call" [ "$(calls 'pr ready')" = 0 ]

echo "# a mark directory that cannot be searched is read as holding the mark"
fixture
set_policy unit-owner
mark
chmod 000 "$F/wt/.git/planwright-core"
if [ ! -r "$F/wt/.git/planwright-core" ]; then
  CORE_RC=1 core
  run_helper flip --spec specs/demo --task 1
  chmod 700 "$F/wt/.git/planwright-core"
  check "unsearchable: not flipped (exit 4)" [ "$CODE" = 4 ]
  check "unsearchable: no flip call" [ "$(calls 'pr ready')" = 0 ]
else
  chmod 700 "$F/wt/.git/planwright-core"
fi

echo "# a decided checkout never flips when the core cannot even be asked"
fixture
set_policy unit-owner
mark
core "switch${TAB}live" "verdict${TAB}ready${TAB}spec-task${TAB}@HEAD@"
chmod -x "$TREE/libexec/planwright"
run_helper flip --spec specs/demo --task 1
chmod +x "$TREE/libexec/planwright"
check "no launcher: not flipped (exit 4)" [ "$CODE" = 4 ]
check "no launcher: no flip call" [ "$(calls 'pr ready')" = 0 ]
check "no launcher: the park names the core's predicate" grep -q 'core-readiness' <<<"$(bullet)"

echo "# a flight is served (REQ-C1.6)"
BRANCH=planwright/flight/demo-fix
build_fixture
set_policy unit-owner
core "switch${TAB}off"
before=$(origin_head)
run_helper flip --flight
check "a passing flight flips (exit 0)" [ "$CODE" = 0 ]
check "the flip call ran" [ "$(calls 'pr ready')" = 1 ]
check "the record skips the ledger" grep -Eq '^\| awaiting-input \| skip \| a flight keeps no ledger \|$' "$GHS/comment.1"
for p in ready-guard ci-rollup review-converged; do
  check "the record carries a passing row for $p" grep -Eq "^\| $p \| pass \| [^ |][^|]* \|$" "$GHS/comment.1"
done
check "nothing was committed" [ "$(origin_head)" = "$before" ]
check "the core was asked about the flight too" [ "$(core_calls)" = 1 ]

echo "# a flight that fails a precondition is not flipped, and nothing is parked"
fixture_flight_red() {
  build_fixture
  set_policy unit-owner
  echo failing >"$GHS/ci"
  core "switch${TAB}off"
}
fixture_flight_red
before=$(origin_head)
run_helper flip --flight
check "not flipped (exit 4)" [ "$CODE" = 4 ]
check "no flip call" [ "$(calls 'pr ready')" = 0 ]
check "nothing was committed" [ "$(origin_head)" = "$before" ]
check "the handoff says nothing was parked" grep -q 'a flight keeps no ledger, so nothing was parked' <<<"$OUT"

echo "# a flight's hand-in record is honoured with the ledger skipped"
build_fixture
set_policy unit-owner
core "switch${TAB}off"
run_helper evaluate --flight --out "$SANDBOX/flight.hand"
check "evaluate passes (exit 0)" [ "$CODE" = 0 ]
run_helper flip --flight --preconditions "$SANDBOX/flight.hand"
check "the hand-in flips (exit 0)" [ "$CODE" = 0 ]
check "the hand-in was taken" not grep -q 'evaluating afresh' <<<"$OUT"

echo "# a flight with a commit past its reviewed head is not flipped"
build_fixture
set_policy unit-owner
printf 'more\n' >"$F/wt/more.txt"
gitf add more.txt
gitf commit -q -m 'feat: past the review'
gitf push -q origin "$BRANCH" 2>/dev/null
core "switch${TAB}off"
run_helper flip --flight
check "not flipped (exit 4)" [ "$CODE" = 4 ]
check "no flip call" [ "$(calls 'pr ready')" = 0 ]
check "the core heard cadence=fail" grep -q -- '--field cadence=fail' "$CORE_STUB/log"

echo "# a skipped ledger in a hand-in serves a flight only"
build_fixture
set_policy unit-owner
core "switch${TAB}off"
run_helper evaluate --flight --out "$SANDBOX/flight.hand"
sed "s/^pred${TAB}ci-rollup${TAB}pass/pred${TAB}ci-rollup${TAB}skip/" "$SANDBOX/flight.hand" >"$SANDBOX/flight-ci-skip.hand"
run_helper flip --flight --preconditions "$SANDBOX/flight-ci-skip.hand"
check "a flight hand-in skipping ci-rollup is evaluated afresh" grep -q 'evaluating afresh' <<<"$OUT"
BRANCH=planwright/demo/task-1
fixture
set_policy unit-owner
core "switch${TAB}off"
run_helper evaluate --spec specs/demo --task 1 --out "$SANDBOX/task.hand"
sed "s/^pred${TAB}awaiting-input${TAB}pass/pred${TAB}awaiting-input${TAB}skip/" "$SANDBOX/task.hand" >"$SANDBOX/task-skip.hand"
run_helper flip --spec specs/demo --task 1 --preconditions "$SANDBOX/task-skip.hand"
check "a task hand-in skipping its ledger is evaluated afresh" grep -q 'evaluating afresh' <<<"$OUT"
BRANCH=planwright/flight/demo-fix

echo "# --flight is refused where a ledger is needed, or off a flight branch"
build_fixture
run_helper reconcile --flight
check "reconcile --flight is a usage error" [ "$CODE" = 2 ]
run_helper flip --flight --spec specs/demo --task 1
check "--flight with --spec is a usage error" [ "$CODE" = 2 ]
run_helper flip --flight --for-merge
check "--flight with --for-merge is a usage error" [ "$CODE" = 2 ]
BRANCH=planwright/demo/task-1
fixture
set_policy unit-owner
run_helper flip --flight
check "--flight on a task branch is refused (exit 5)" [ "$CODE" = 5 ]
check "no host call" [ "$(calls 'pr')" = 0 ]

printf '%s: %s passed, %s failed\n' "${0##*/}" "$passes" "$failures"
[ "$failures" = 0 ]
