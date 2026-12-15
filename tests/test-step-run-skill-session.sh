#!/bin/sh
# Tests for scripts/step-run.sh's in-session skill steps: a skill step the
# unit's own session hosts (an in-session row, or an isolated one degraded
# because no fresh session can be spawned) is timed by `begin` and recorded by
# `end --outcome`, so `/polish --nested` writes its own record and no worker
# sets a record's times by hand. The record carries the outcome the step
# reported, never one its head contradicts, and a `begin` start source that
# step-record.sh checks against the pending begin.
#
# Runs standalone under /bin/sh (the bash 3.2 / dash floor).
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
for s in tidy deep; do
  mkdir -p "$tmp/claude/skills/$s"
  printf -- '---\nname: %s\ndescription: a fixture skill step\n---\n' "$s" >"$tmp/claude/skills/$s/SKILL.md"
done

# backdate <run> <point> <step>: move the pending begin's start two minutes
# and seven seconds back, so a fixture run clears the skill window floor
# without sleeping through it.
backdate() {
  _pf="$wt/.claude/steps/$1/runner-pending-$2-$3"
  _old=$(awk -F '\t' '$1 == "start" { print $2 }' "$_pf")
  _new=$(awk -v s="$_old" 'BEGIN {
    y = substr(s, 1, 4); mo = substr(s, 6, 2); d = substr(s, 9, 2)
    h = substr(s, 12, 2); mi = substr(s, 15, 2); se = substr(s, 18, 2)
    t = ((h * 60) + mi) * 60 + se - 127
    if (t < 0) { print "x"; exit }
    printf "%s-%s-%sT%02d:%02d:%02dZ\n", y, mo, d, int(t / 3600), int(t / 60) % 60, t % 60 }')
  [ "$_new" != x ] || return 1
  awk -F '\t' -v OFS='\t' -v n="$_new" '$1 == "start" { $2 = n } { print }' "$_pf" >"$_pf.new" && mv "$_pf.new" "$_pf"
}

commit_one() {
  printf '%s\n' "$1" >>"$wt/src/a.txt"
  git -C "$wt" commit -q -am "fix: $1"
}

step_recs() { # <run> <point>: the step records' paths
  recs "$1" "$2" | awk -F '\t' '$1 == "record" && $2 ~ /-step-/ { print $2 }'
}

field() { # <record path relative to wt> <key>
  awk -F '\t' -v k="$2" '$1 == k { print $2; exit }' "$wt/$1"
}

# --- an in-session skill step that changed the branch records applied ----------
fresh
catalog "tidy|kind: skill|target: tidy|hosting: in-session|args: --nested"
config 'steps_convergence: [tidy]'
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >"$tmp/rows" 2>"$tmp/err"
grep -q "^run${TAB}tidy${TAB}" "$tmp/rows"
verdict $? "the fixture skill step resolves in-session" "rows: $(cat "$tmp/rows" "$tmp/err")"
h0=$(head_of)
srun begin --run "$r" --point convergence --step tidy >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 0 ] && grep -q "^begun${TAB}[0-9T:-]*Z${TAB}in-session${TAB}-$" "$tmp/out" \
  && [ -f "$wt/.claude/steps/$r/runner-pending-convergence-tidy" ]
verdict $? "begin times an in-session skill step with no owner and keeps it pending" \
  "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
backdate "$r" convergence tidy || fail "the fixture could not backdate the begin"
commit_one applied-change
printf 'converged after one iteration\n' >"$tmp/handoff"
srun end --run "$r" --point convergence --step tidy --outcome applied --output "$tmp/handoff" >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 0 ] && grep -q "^applied${TAB}" "$tmp/out"
verdict $? "end --outcome applied records the step and exits 0" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
step_recs "$r" convergence >"$tmp/l"
[ "$(wc -l <"$tmp/l" | tr -d ' ')" -eq 1 ]
verdict $? "exactly one step record lands for the convergence point" "records: $(cat "$tmp/l")"
rp=$(sed -n 1p "$tmp/l")
[ "$(field "$rp" run)" = "$r" ] && [ "$(field "$rp" kind)" = skill ] && [ "$(field "$rp" outcome)" = applied ] \
  && [ "$(field "$rp" hosting)" = in-session ] && [ "$(field "$rp" backend)" = in-session ] \
  && [ "$(field "$rp" start-source)" = begin ] && [ "$(field "$rp" head)" = "$h0" ] \
  && [ "$(field "$rp" end-head)" = "$(head_of)" ] && [ "$(field "$rp" target)" = tidy ]
verdict $? "the record is the run's applied in-session skill record, timed by begin" "record: $(cat "$wt/$rp")"
[ ! -e "$wt/.claude/steps/$r/runner-pending-convergence-tidy" ]
verdict $? "end clears the pending begin" "pending left"
[ -z "$(sr untrue)" ]
verdict $? "the stored record passes the step-record truth check" "untrue: $(sr untrue)"
grep -q 'converged after one iteration' "$wt/$rp"
verdict $? "the record's excerpt carries the step's handoff" "record: $(cat "$wt/$rp")"
point_done "$r" convergence
[ "$(recs "$r" convergence | awk -F '\t' '$1 == "record" && $2 ~ /-done-/' | wc -l | tr -d ' ')" -eq 1 ]
verdict $? "the point's completion follows its one step record" "records: $(recs "$r" convergence)"

# --- a halted run records halted, whatever moved, and exits 1 ------------------
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
commit_one capped-change
srun end --run "$r" --point convergence --step tidy --outcome halted >"$tmp/out" 2>"$tmp/err"
rc=$?
rp=$(step_recs "$r" convergence)
[ "$rc" -eq 1 ] && grep -q "^halted${TAB}" "$tmp/out" && [ "$(field "$rp" outcome)" = halted ]
verdict $? "a capped run records halted and exits 1, never converged" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"

# --- a failed run records failed ----------------------------------------------
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
srun end --run "$r" --point convergence --step tidy --outcome failed >"$tmp/out" 2>"$tmp/err"
rc=$?
rp=$(step_recs "$r" convergence)
[ "$rc" -eq 1 ] && [ "$(field "$rp" outcome)" = failed ]
verdict $? "a safety stop records failed and exits 1" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"

# --- an outcome the head contradicts is refused, the begin kept ----------------
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
backdate "$r" convergence tidy || fail "the fixture could not backdate the begin"
commit_one moved
srun end --run "$r" --point convergence --step tidy --outcome passed >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -ne 0 ] && [ -z "$(step_recs "$r" convergence)" ] \
  && [ -f "$wt/.claude/steps/$r/runner-pending-convergence-tidy" ]
verdict $? "passed over a moved head is refused and the begin stays pending" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
srun end --run "$r" --point convergence --step tidy --outcome applied >"$tmp/out" 2>"$tmp/err"
verdict $? "the same begin then ends applied" "out=$(cat "$tmp/out" "$tmp/err")"

# --- a run that never reached the floor cannot pass -----------------------------
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step tidy >/dev/null 2>"$tmp/err"
srun end --run "$r" --point convergence --step tidy --outcome passed >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -ne 0 ] && [ -z "$(step_recs "$r" convergence)" ]
verdict $? "a skill step ended at once is refused by the window floor" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"

# --- the verbs keep to their kinds -------------------------------------------
srun end --run "$r" --point convergence --step tidy --exit 0 >"$tmp/out" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 2 ] && [ -z "$(step_recs "$r" convergence)" ]
verdict $? "end --exit is refused for a skill step" "rc=$rc out=$(cat "$tmp/out" "$tmp/err")"
srun end --run "$r" --point convergence --step tidy --outcome skipped >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ]
verdict $? "end --outcome takes only passed, applied, halted or failed" "out=$(cat "$tmp/out" "$tmp/err")"
srun command --run "$r" --point convergence --step tidy >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ]
verdict $? "command still refuses a skill step" "out=$(cat "$tmp/out" "$tmp/err")"
catalog "tidy|kind: skill|target: tidy|hosting: in-session|args: --nested" \
  "lint|kind: command|target: $bin/check.sh|hosting: in-session"
config 'steps_convergence: [tidy, lint]'
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step lint --owner "$(owner)" >/dev/null 2>"$tmp/err"
srun end --run "$r" --point convergence --step lint --outcome passed >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ]
verdict $? "end --outcome is refused for a command step" "out=$(cat "$tmp/out" "$tmp/err")"
srun begin --run "$r" --point convergence --step tidy --owner "$(owner)" --backend runner >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ]
verdict $? "a skill begin refuses a backend: an in-session step runs none" "out=$(cat "$tmp/out" "$tmp/err")"

# --- an isolated skill row runs in-session only as a recorded degradation ------
fresh
catalog "deep|kind: skill|target: deep|hosting: isolated|args: --nested"
config 'steps_convergence: [deep]'
r=$(sr new-run)
srun resolve --run "$r" convergence --unattended >/dev/null 2>"$tmp/err"
srun begin --run "$r" --point convergence --step deep >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ] && [ ! -e "$wt/.claude/steps/$r/runner-pending-convergence-deep" ]
verdict $? "begin refuses an isolated skill step without --degraded" "out=$(cat "$tmp/out" "$tmp/err")"
srun begin --run "$r" --point convergence --step deep --degraded stream-json-persistent >"$tmp/out" 2>"$tmp/err"
verdict $? "begin takes an isolated skill step degraded in-session" "out=$(cat "$tmp/out" "$tmp/err")"
backdate "$r" convergence deep || fail "the fixture could not backdate the begin"
srun end --run "$r" --point convergence --step deep --outcome passed >"$tmp/out" 2>"$tmp/err"
rp=$(step_recs "$r" convergence)
[ "$(field "$rp" outcome)" = passed ] && [ "$(field "$rp" hosting)" = in-session ] \
  && [ "$(field "$rp" backend)" = in-session ] && [ "$(field "$rp" degraded)" = stream-json-persistent ]
verdict $? "the degraded run records in-session, naming the backend that could not spawn" \
  "out=$(cat "$tmp/out" "$tmp/err") record: $(cat "$wt/$rp" 2>/dev/null)"

# --- a hand write cannot claim a begin it never had ---------------------------
r=$(sr new-run)
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
sr write --run "$r" --point convergence --step deep --kind skill --target deep --hosting in-session \
  --backend in-session --start "$now" --start-source begin --outcome failed >"$tmp/out" 2>"$tmp/err"
[ "$?" -eq 2 ] && grep -q -- '--start-source' "$tmp/err"
verdict $? "step-record refuses a begin start source with no pending begin" "out=$(cat "$tmp/out" "$tmp/err")"

# --- the skills say who records the in-session run ------------------------------
polish="$repo_root/skills/polish/SKILL.md"
grep -q 'scripts/step-run.sh begin --run <run>' "$polish" \
  && grep -q -- '--outcome <outcome>' "$polish" \
  && grep -q 'every safety stop, the iteration cap or one the parent' "$polish" \
  && grep -q "completion record stays the" "$polish"
verdict $? "/polish --step-run records itself through begin and end, a capped run failed" "polish text"
grep -q '/polish --step-run <run>` itself' "$repo_root/skills/execute-task/SKILL.md"
verdict $? "/execute-task hands /polish the run instead of writing its record by hand" "execute-task text"

[ "$failures" -eq 0 ] || {
  printf '%s failure(s)\n' "$failures" >&2
  exit 1
}
echo "all step-run skill-session tests passed"
