#!/bin/bash
# Tests for the inception gate helper's evaluation, gate records and archival
# (inception Task 11; REQ-E1.1–E1.6 · D-14). scripts/inception-gate.sh is the
# mechanical half of the gate move; the outcome itself is always the caller's
# (the named decider's), and nothing here picks one. Seeds and lineage are in
# test-inception-gate-seed.sh, the failure, containment and refusal cases in
# test-inception-gate-writes.sh.
#
# REQ-E1.6 is a Gherkin entry in test-spec.md; its scenario runs here.
#
# Plain bash 3.2, inline asserts (sibling convention).
set -u
unset CDPATH
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# shellcheck source=tests/lib/emitter-lint.sh
. "$REPO_ROOT/tests/lib/emitter-lint.sh"
# shellcheck source=tests/lib/inception-gate-harness.sh
. "$REPO_ROOT/tests/lib/inception-gate-harness.sh"
REG="$REPO_ROOT/scripts/inception-registry.sh"

# Defined here, not in the harness: check-emitter-lint finds lint_emitted calls
# only in tests/*.sh.
assert_lint_md() {
  if lint_emitted markdown inception-gate.sh "$2"; then
    echo "ok: $1: lint-clean markdown"
  else
    echo "FAIL: $1: fails the markdown lint" >&2
    failures=$((failures + 1))
  fi
}

# --- REQ-E1.1 minimum-core evaluation ---------------------------------------

mkv base
gate evaluate "$vroot/base"
assert_eq "E1.1 evaluate exits 0" 0 "$rc"
assert_contains "E1.1 an unresolved blocking assumption is a gap" "gap	blocking-unresolved	A-1	testing" "$out"
assert_contains "E1.1 an open blocking assumption is a gap" "gap	blocking-unresolved	A-2	open" "$out"
assert_contains "E1.1 the core reads unmet" "core	unmet" "$out"
assert_contains "E1.1 Graduate is not admissible" "admissible	Graduate	no" "$out"
assert_contains "E1.1 Recycle stays admissible" "admissible	Recycle	yes" "$out"
assert_contains "E1.1 an open two-way fork is listed for the decider" "fork	DEC-1	open	two-way" "$out"
assert_contains "E1.1 the decider is named" "decider	Dana Reyes" "$out"
assert_contains "E1.1 the next gate number" "next-gate	2" "$out"

mkv ready
ready "$vroot/ready"
gate evaluate "$vroot/ready"
assert_contains "E1.1 resolved blocking assumptions meet the core" "core	met" "$out"
assert_contains "E1.1 Graduate is admissible once the core is met" "admissible	Graduate	yes" "$out"
assert_not_contains "E1.1 no gap remains" "gap	" "$out"
assert_contains "E1.1 drafted evidence line" "evidence	A-1 (behavior), A-2 (costly-signal)" "$out"
assert_contains "E1.1 drafted thresholds line" "thresholds	A-1 pass, A-2 pass" "$out"

mkv waived
ready "$vroot/waived"
set_field "$vroot/waived/assumptions.md" A-2 Status "waived — the relay already writes to all three sinks"
set_field "$vroot/waived/assumptions.md" A-2 Evidence none
set_field "$vroot/waived/assumptions.md" A-2 Threshold none
gate evaluate "$vroot/waived"
assert_contains "E1.1 waived-with-reason passes" "admissible	Graduate	yes" "$out"
assert_contains "E1.1 a waived blocking assumption reads waived" "thresholds	A-1 pass, A-2 waived" "$out"

mkv nometric
ready "$vroot/nometric"
awk 'BEGIN { s = 0 } /^## Success metric/ { print; print ""; print "_Pending: not yet elicited._"; print ""; s = 1; next } /^## / { s = 0 } !s { print }' \
  "$vroot/nometric/brief.md" >"$tmp/b" && mv "$tmp/b" "$vroot/nometric/brief.md"
gate evaluate "$vroot/nometric"
assert_contains "E1.1 a missing metric is a gap" "gap	metric-missing" "$out"
assert_contains "E1.1 a missing metric blocks Graduate" "admissible	Graduate	no" "$out"

mkv nokc
ready "$vroot/nokc"
grep -v '^- \*\*KC-' "$vroot/nokc/brief.md" >"$tmp/b" && mv "$tmp/b" "$vroot/nokc/brief.md"
gate evaluate "$vroot/nokc"
assert_contains "E1.1 missing kill criteria are a gap" "gap	kill-criteria-missing" "$out"
assert_contains "E1.1 missing kill criteria block Graduate" "admissible	Graduate	no" "$out"

mkv synth
ready "$vroot/synth"
set_field "$vroot/synth/assumptions.md" A-1 Evidence "synthetic — T-1 findings"
gate evaluate "$vroot/synth"
assert_contains "E1.1 synthetic evidence on a desirability assumption is a gap" "gap	synthetic-desirability	A-1" "$out"
assert_contains "E1.1 synthetic desirability blocks Graduate" "admissible	Graduate	no" "$out"
gate record --outcome Graduate --decider "Dana Reyes" --rationale "ship it" "$vroot/synth"
assert_eq "E1.1 record refuses an inadmissible Graduate" 1 "$rc"
assert_contains "E1.1 the refusal names the gap" "synthetic-desirability" "$out"
assert_eq "E1.1 a refused record writes nothing" Exploring "$(status_of "$vroot/synth" brief.md)"

mkv oneway
ready "$vroot/oneway"
set_field "$vroot/oneway/decisions.md" DEC-1 Door one-way
gate evaluate "$vroot/oneway"
assert_contains "E1.1 an open one-way door is a gap" "gap	fork-open-one-way	DEC-1" "$out"

# --- REQ-E1.2 four outcomes -------------------------------------------------

for pair in Graduate:Graduated Hold:On-hold Recycle:Exploring Kill:Killed; do
  o=${pair%%:*}
  s=${pair#*:}
  v="out-$(printf '%s' "$o" | tr '[:upper:]' '[:lower:]')"
  mkv "$v"
  ready "$vroot/$v"
  gate record --outcome "$o" --decider "Dana Reyes" --rationale "the $o call, with its reason" "$vroot/$v"
  assert_eq "E1.2 $o records" 0 "$rc"
  assert_contains "E1.2 $o prints the record" "recorded	2	$o" "$out"
  assert_eq "E1.2 $o sets the status" "$s" "$(status_of "$vroot/$v" brief.md)"
  if [ "$s" = Exploring ]; then
    assert_not_contains "E1.2 $o reports no status change" "status	" "$out"
  else
    assert_contains "E1.2 $o reports the status change" "status	Exploring	$s" "$out"
  fi
  assert_eq "E1.2 $o mirrors the status" "$s" "$(status_of "$vroot/$v" plan.md)"
  assert_eq "E1.2 $o leaves a clean bundle" 0 "$(validates_clean "$vroot/$v")"
  assert_eq "E1.2 $o rationale is recorded" 1 "$(grep -c "^Rationale: the $o call, with its reason$" "$vroot/$v/brief.md")"
  assert_eq "E1.2 $o changelog entry" 1 "$(grep -c "^- 2026-10-18 — Gate 2 recorded ($o)\.$" "$vroot/$v/brief.md")"
done

mkv bad
gate record --outcome Pause --decider "Dana Reyes" --rationale "x" "$vroot/bad"
assert_eq "E1.2 an outcome off the four is refused" 2 "$rc"
gate record --outcome Recycle --decider "Kim Alvarez" --rationale "x" "$vroot/bad"
assert_eq "E1.2 a decider other than the gate decider is refused" 1 "$rc"
assert_contains "E1.2 the refusal names the gate decider" "Dana Reyes" "$out"
gate record --outcome Recycle --decider "Dana Reyes" "$vroot/bad"
assert_eq "E1.2 a record without a rationale is refused" 2 "$rc"
assert_eq "E1.2 refused records write nothing" 0 "$(grep -c '^### Gate 2' "$vroot/bad/brief.md")"
gate record --outcome Kill --decider "Dana Reyes" --rationale "no value story" "$vroot/out-kill"
assert_eq "E1.2 a closed venture takes no further gate record" 1 "$rc"

mkv fenced
awk '{ print } /^Rides the incident-tooling consolidation/ { print ""; print "```markdown"; print "## Gate log"; print ""; print "## Changelog"; print "```" }' \
  "$vroot/fenced/brief.md" >"$tmp/b" && mv "$tmp/b" "$vroot/fenced/brief.md"
gate record --outcome Hold --decider "Dana Reyes" --rationale "waiting on budget" "$vroot/fenced"
assert_eq "E1.2 a fenced example heading does not redirect the record" 0 "$rc"
assert_eq "E1.2 the fenced example is left untouched" 0 \
  "$(awk '/^```markdown/ { on = 1; next } /^```/ { on = 0 } on && /Gate 2|Hold/' "$vroot/fenced/brief.md" | wc -l | tr -d ' ')"
assert_eq "E1.2 the record lands in the real gate log" 0 "$(validates_clean "$vroot/fenced")"

mkv fencedpend
ready "$vroot/fencedpend"
awk '{ print } /^Rides the incident-tooling consolidation/ { print ""; print "```markdown"; print "_Pending: not yet elicited._"; print "```" }' \
  "$vroot/fencedpend/brief.md" >"$tmp/b" && mv "$tmp/b" "$vroot/fencedpend/brief.md"
gate evaluate "$vroot/fencedpend"
assert_not_contains "E1.1 a pending marker quoted in a fenced example is not pending" "elicitation-pending" "$out"

# --- REQ-E1.3 kill-criteria checking ----------------------------------------

gate evaluate "$vroot/base"
assert_contains "E1.3 a passed date reads tripped" "kill	KC-1	2026-10-01	tripped" "$out"
assert_contains "E1.3 a tripped criterion surfaces the kill-or-re-scope prompt" "prompt	kill-or-rescope	KC-1" "$out"
mkv trip
gate record --outcome Recycle --decider "Dana Reyes" --rationale "re-scoping the dates" "$vroot/trip"
assert_eq "E1.3 a tripped criterion does not force Kill" 0 "$rc"
assert_eq "E1.3 nothing auto-kills" Exploring "$(status_of "$vroot/trip" brief.md)"
assert_eq "E1.3 the record carries the tripped state" 1 "$(grep -c '^Kill-criteria: KC-1 tripped, KC-2 tripped$' "$vroot/trip/brief.md")"
# A prefix assignment on a function call outlives the call in bash's POSIX
# mode (macOS /bin/sh), so the earlier date goes on the command instead.
out=$(PLANWRIGHT_INCEPTION_TODAY=2026-09-01 "$GATE" evaluate "$vroot/base" 2>&1)
assert_contains "E1.3 a date within thirty days reads approaching" "kill	KC-2	2026-09-15	approaching" "$out"
assert_not_contains "E1.3 an approaching criterion is not a kill prompt" "prompt	kill-or-rescope	KC-2" "$out"

# --- REQ-E1.4 completeness check --------------------------------------------

gate evaluate "$vroot/base"
assert_contains "E1.4 the fixture mapping is complete" "complete	yes" "$out"

mkv unmapped
ready "$vroot/unmapped"
set_field "$vroot/unmapped/assumptions.md" A-2 Tasks none
set_field "$vroot/unmapped/plan.md" T-2 Tests A-1
gate evaluate "$vroot/unmapped"
assert_contains "E1.4 an unmapped blocking assumption fails" "unmapped	A-2" "$out"
assert_contains "E1.4 the check reads incomplete" "complete	no" "$out"
assert_contains "E1.4 incompleteness blocks Graduate" "admissible	Graduate	no" "$out"

mkv dropped
set_field "$vroot/dropped/plan.md" T-2 Status dropped
gate evaluate "$vroot/dropped"
assert_contains "E1.4 a dropped task maps nothing" "unmapped	A-2" "$out"

mkv orphan
cat >>"$vroot/orphan/plan.md" <<'EOF'

### T-4 — chat preference survey

- **Kind:** research
- **Tests:** A-3
- **Done when:** five ops leads have named a preferred capture channel
- **Cap:** one afternoon
- **Status:** planned
EOF
gate evaluate "$vroot/orphan"
assert_contains "E1.4 a task tracing only to a superseded entry is an orphan" "orphan	T-4" "$out"
assert_contains "E1.4 an orphan makes the check incomplete" "complete	no" "$out"

# --- REQ-E1.5 gate records --------------------------------------------------

rec=$(awk '/^### Gate 2/ { on = 1 } on && /^## / { exit } on { print }' "$vroot/out-graduate/brief.md")
assert_contains "E1.5 heading and date" "### Gate 2 — 2026-10-18" "$rec"
assert_contains "E1.5 outcome" "Outcome: Graduate" "$rec"
assert_contains "E1.5 date line" "Date: 2026-10-18" "$rec"
assert_contains "E1.5 decider" "Decider: Dana Reyes" "$rec"
assert_contains "E1.5 evidence cited" "Evidence: A-1 (behavior), A-2 (costly-signal)" "$rec"
assert_contains "E1.5 thresholds evaluated" "Thresholds: A-1 pass, A-2 pass" "$rec"
assert_contains "E1.5 kill-criteria states" "Kill-criteria: KC-1 tripped, KC-2 tripped" "$rec"
assert_lint_md "E1.5 the brief carrying the gate record" "$vroot/out-graduate/brief.md"
mkv broken
ready "$vroot/broken"
"$GATE" record --outcome Hold --decider "Dana Reyes" --rationale "waiting on budget" "$vroot/broken" >/dev/null 2>&1
grep -v '^Thresholds: ' "$vroot/broken/brief.md" >"$tmp/b" && mv "$tmp/b" "$vroot/broken/brief.md"
vout=$("$VALIDATE" "$vroot/broken" 2>&1)
assert_contains "E1.5 a record missing a field is flagged" "GATE-FIELD-MISSING" "$vout"

# --- REQ-E1.6 kill/abandon archival (Gherkin) --------------------------------
# Scenario: Kill outcome -> archive with post-mortem note, registry updated,
# observation recorded.

"$REG" add out-kill "$vroot/out-kill" >/dev/null 2>&1
gate archive --note "the shadow run showed no time saved" "$vroot/out-kill"
assert_eq "E1.6 archive exits 0" 0 "$rc"
assert_contains "E1.6 the archive is reported" "archived	Killed" "$out"
assert_eq "E1.6 the post-mortem lands in the changelog" 1 \
  "$(grep -c '^- 2026-10-18 — post-mortem: the shadow run showed no time saved$' "$vroot/out-kill/brief.md")"
assert_lint_md "E1.6 the archived brief" "$vroot/out-kill/brief.md"
assert_eq "E1.6 the archived bundle validates" 0 "$(validates_clean "$vroot/out-kill")"
assert_contains "E1.6 the registry is refreshed" "registry	refreshed" "$out"
row=$("$REG" get out-kill 2>&1)
assert_contains "E1.6 the registry row reads Killed" "	Killed	" "$row"
assert_contains "E1.6 the observation is recorded" "observation	dropped" "$out"
drop=$("$REG" drop-read 2>&1)
assert_contains "E1.6 the drop carries the post-mortem" "the shadow run showed no time saved" "$drop"
gate archive --note "again" "$vroot/out-kill"
assert_eq "E1.6 a second post-mortem is refused" 1 "$rc"

mkv live
gate archive --note "never mind" "$vroot/live"
assert_eq "E1.6 a live venture is not archived without a declaration" 1 "$rc"
gate archive --abandon --note "the team moved to other work" "$vroot/live"
assert_eq "E1.6 abandon exits 0" 0 "$rc"
assert_eq "E1.6 abandon sets Abandoned" Abandoned "$(status_of "$vroot/live" brief.md)"
assert_eq "E1.6 abandon mirrors the status" Abandoned "$(status_of "$vroot/live" decisions.md)"
assert_eq "E1.6 abandon is a changelog status change" 1 \
  "$(grep -c '^- 2026-10-18 — status Exploring → Abandoned (operator declaration)\.$' "$vroot/live/brief.md")"
assert_eq "E1.6 the abandoned bundle validates" 0 "$(validates_clean "$vroot/live")"
assert_contains "E1.6 the abandoned venture's registry row reads Abandoned" "	Abandoned	" "$("$REG" get live 2>&1)"
mkv nodata
out=$(
  unset PLANWRIGHT_INCEPTION_DATA_DIR
  "$GATE" archive --abandon --note "paused for good" "$vroot/nodata" 2>&1
)
rc=$?
assert_eq "E1.6 an unavailable registry does not undo the archive" 0 "$rc"
assert_contains "E1.6 the registry step degrades with a notice" "degraded	" "$out"
assert_eq "E1.6 the archive stands without the registry" Abandoned "$(status_of "$vroot/nodata" brief.md)"

mkv invalid
ready "$vroot/invalid"
set_field "$vroot/invalid/assumptions.md" A-2 Status invalidated
gate evaluate "$vroot/invalid"
assert_contains "E1.1 an invalidated blocking assumption is a gap" "gap	blocking-invalidated	A-2" "$out"
mkv synthfeas
ready "$vroot/synthfeas"
set_field "$vroot/synthfeas/assumptions.md" A-2 Evidence "synthetic — workflow audit"
gate evaluate "$vroot/synthfeas"
assert_contains "E1.1 synthetic evidence on a feasibility assumption is no desirability gap" "admissible	Graduate	yes" "$out"
mkv onedir
ready "$vroot/onedir"
set_field "$vroot/onedir/assumptions.md" A-2 Tasks none
gate evaluate "$vroot/onedir"
assert_contains "E1.4 the task's Tests line alone maps an assumption" "complete	yes" "$out"
gate evaluate "$vroot/out-recycle"
assert_contains "E1.5 a written record reads back" "next-gate	3" "$out"

if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all inception-gate evaluation tests passed"
