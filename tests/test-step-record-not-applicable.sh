#!/bin/sh
# Tests for the `not-applicable` skip reason in scripts/step-record.sh and the
# cadence audit's reading of it (scripts/step-run.sh audit): a step that does
# not apply to the unit's work (spec-only work takes no code review step) is
# recorded skipped with that reason and the detail saying why; the audit counts
# it as a recorded skip, and nothing reads it as passed or as missing.
#
# Runs standalone under /bin/sh (the bash 3.2 / dash floor):
#   ./tests/test-step-record-not-applicable.sh
# shellcheck disable=SC2319 # each verdict judges the condition just before it
set -u
LC_ALL=C
export LC_ALL
unset CDPATH
umask 077

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
RUN="$repo_root/scripts/step-run.sh"
SR="$repo_root/scripts/step-record.sh"
SP="$repo_root/scripts/step-pool.sh"
TAB=$(printf '\t')

# shellcheck source=tests/lib/step-run-fixture.sh
. "$here/lib/step-run-fixture.sh"

WHY="spec-only change: no code to review"
# skip <run> <point> <step> [<write flags>...]: a skill step record skipped on
# the worktree's head, the flags naming its code.
skip() {
  _r=$1 _p=$2 _s=$3
  shift 3
  sr write --run "$_r" --point "$_p" --step "$_s" --kind skill --target "$_s" --hosting in-session \
    --backend in-session --head "$(head_of)" --end-head "$(head_of)" \
    --start 2026-12-05T10:03:17Z --end 2026-12-05T10:03:17Z --outcome skipped "$@"
}
audit() {
  srun audit "$@" >"$tmp/audit" 2>"$tmp/audit.err"
  RC=$?
}

# --- write: the code, its required detail, and what it refuses ----------------
fresh
r=$(sr new-run)
rec=$(skip "$r" convergence polish --skip-code not-applicable --skip-reason "$WHY") || rec=''
[ -n "$rec" ] && grep -Fxq "outcome${TAB}skipped" "$rec" && grep -Fxq "skip-code${TAB}not-applicable" "$rec" \
  && grep -Fxq "skip-reason${TAB}$WHY" "$rec"
verdict $? "write stores a not-applicable skip with its code and the detail saying why" \
  "not-applicable skip refused or misstored: ${rec:-no record}"
sr render --run "$r" --point convergence | grep '^| 1 |' >"$tmp/row"
grep -Fq "| skipped: not-applicable \\($WHY\\) |" "$tmp/row"
verdict $? "render shows the code and the detail" "row: $(cat "$tmp/row")"
! grep -Eq '\| (passed|applied|skipped: missing)' "$tmp/row"
verdict $? "the rendered outcome is neither passed nor a missing skip" "row: $(cat "$tmp/row")"

# refuse <label> <flag> <write flags...>: exit 2 naming the flag, nothing stored.
refuse() {
  _l=$1 _f=$2
  shift 2
  _before=$(find "$wt/.claude/steps/$r" -name '*-step-*.rec' | wc -l | tr -d ' ')
  _err=$(skip "$r" convergence other "$@" 2>&1 >/dev/null)
  _rc=$?
  _after=$(find "$wt/.claude/steps/$r" -name '*-step-*.rec' | wc -l | tr -d ' ')
  [ "$_rc" -eq 2 ] && printf '%s' "$_err" | grep -Fq -- "step-record.sh: $_f:" && [ "$_before" = "$_after" ]
  verdict $? "write refuses $_l" "write $_l: rc=$_rc err=$_err"
}
refuse "a not-applicable skip with no detail" --skip-reason --skip-code not-applicable
refuse "a not-applicable skip with an empty detail" --skip-reason --skip-code not-applicable --skip-reason ''
refuse "a not-applicable skip with a blank detail" --skip-reason --skip-code not-applicable --skip-reason '  '
refuse "a not-applicable skip standing on a record" --stands-on --skip-code not-applicable \
  --skip-reason "$WHY" --stands-on "$r:convergence:001"
refuse "a near spelling of the code" --skip-code --skip-code not_applicable --skip-reason "$WHY"
refuse "the code in another case" --skip-code --skip-code Not-Applicable --skip-reason "$WHY"
_err=$(sr write --run "$r" --point convergence --step other --kind command --target x --hosting isolated \
  --backend runner --start 2026-12-05T10:03:17Z --end 2026-12-05T10:04:17Z --outcome passed \
  --skip-code not-applicable --skip-reason "$WHY" 2>&1 >/dev/null)
[ $? -eq 2 ] && printf '%s' "$_err" | grep -Fq -- "step-record.sh: --skip-code:"
verdict $? "write refuses the code on a step that ran" "a passed step took the code: $_err"

# --- lookup and status: a skip, never a pass ----------------------------------
sr lookup resume --run "$r" --point convergence >"$tmp/lookup.raw" 2>&1
_rc=$?
# The launcher names the test-only core it runs; that line is not lookup's.
grep -v '^planwright: WARNING: using the test-only fixture release ' "$tmp/lookup.raw" >"$tmp/lookup"
[ "$_rc" -eq 3 ] && [ ! -s "$tmp/lookup" ]
verdict $? "a resume lookup stands on no not-applicable skip (it is no passed or applied record)" \
  "lookup printed: $(cat "$tmp/lookup")"

# --- the audit: a recorded skip, covered, never missing -----------------------
POLISH="polish|kind: skill|target: polish"
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
audit --through convergence
[ "$RC" -eq 1 ] && grep -qx "gap${TAB}convergence${TAB}missing${TAB}polish" "$tmp/audit"
verdict $? "with no record the step is a missing gap" "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
r=$(sr new-run)
skip "$r" convergence polish --skip-code not-applicable --skip-reason "$WHY" >/dev/null \
  || fail "fixture: the not-applicable skip"
sr write --completion --run "$r" --point convergence >/dev/null || fail "fixture: the convergence completion"
audit --through convergence
[ "$RC" -eq 0 ] && grep -qx "covered${TAB}convergence" "$tmp/audit" \
  && grep -qx "audit${TAB}complete${TAB}$(head_of)" "$tmp/audit"
verdict $? "a not-applicable skip covers its step: the audit is complete" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"
! grep -q "^gap${TAB}" "$tmp/audit"
verdict $? "and the audit names no gap for it (not missing, not unrun, not a mismatch)" "$(cat "$tmp/audit")"

# A skip that moved the head contradicts itself, whatever its code.
fresh
catalog "$POLISH"
config 'steps_convergence: [polish]'
base=$(head_of)
printf 'more\n' >>"$wt/src/a.txt"
git -C "$wt" add -A && git -C "$wt" commit -q -m "fix: more"
r=$(sr new-run)
sr write --run "$r" --point convergence --step polish --kind skill --target polish --hosting in-session \
  --backend in-session --head "$base" --end-head "$(head_of)" --start 2026-12-05T10:03:17Z \
  --end 2026-12-05T10:03:17Z --outcome skipped --skip-code not-applicable --skip-reason "$WHY" >/dev/null \
  || fail "fixture: the not-applicable skip over a moved head"
sr write --completion --run "$r" --point convergence >/dev/null || fail "fixture: the convergence completion"
audit --through convergence
[ "$RC" -eq 1 ] && grep -qx "gap${TAB}convergence${TAB}mismatch${TAB}outcome:polish" "$tmp/audit"
verdict $? "a not-applicable skip whose head moved is refused as an outcome mismatch" \
  "rc $RC: $(cat "$tmp/audit" "$tmp/audit.err")"

if [ "$failures" -gt 0 ]; then
  printf '%s failure(s)\n' "$failures" >&2
  exit 1
fi
echo "All not-applicable skip tests passed."
