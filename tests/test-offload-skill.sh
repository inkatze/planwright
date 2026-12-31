#!/bin/bash
# Structural guard over the /offload skill and the work-placement doctrine doc
# (execution-backends Task 6; D-1, REQ-C1.1, REQ-C1.2, REQ-C1.3, REQ-C1.4).
#
# The /offload skill is procedure the agent reads, not a script, so the [test]
# half of the REQ-C verification paths is a structural guard over
# skills/offload/SKILL.md and doctrine/work-placement.md (the same shape as
# tests/test-execute-task-status-gate.sh). The [Gherkin] half (REQ-C1.4's two
# ask scenarios) is recorded specification in the bundle's test-spec, enforced
# by the skill prose asserted here and exercised manually at convergence.
#
# Asserted properties:
#   - doctrine/work-placement.md exists and states BOTH axioms by name:
#     tower-frugality (the inline/offload boundary: pure reasoning over
#     existing context + the operational heartbeat stay inline; large or
#     unpredictable context ingestion offloads) and smallest-sufficient-rung
#     (subagent unless the work must survive the tower, be human-attachable,
#     or run beyond the session), citing D-1 (REQ-C1.2, REQ-C1.3);
#   - skills/offload/SKILL.md exists and cites work-placement — both as a
#     machine-parseable doctrine-manifest line and in body prose (the grep
#     guard the test-spec names for REQ-C1.2/REQ-C1.3);
#   - the skill declares itself the sole home of adaptive backend selection
#     (REQ-C1.1's design-level property, stated so it is auditable);
#   - the ask-never-guess rule is present for both arms: an under-determined
#     petition asks, and a determined-but-unadvertised rung asks — never a
#     silent guess, never a silent dispatch to an insufficient rung
#     (REQ-C1.4);
#   - the choice is made only among rungs the skill dispatches: every backend
#     is either dispatched by step 5 or left out by name in step 4, steps 4
#     and 5 refer no petition to /orchestrate, the rungs that start no worker
#     are the operator's pick alone, and the operator's options are named when
#     no rung fits;
#   - a signed spec's task stops at step 1 with /orchestrate named, and both
#     asks (steps 3 and 4) wait for the operator's answer;
#   - the report contract is stated: handle plus observe/attach hint, and a
#     failed dispatch is reported, never silently dropped (REQ-C1.5).
#
# Runs standalone: ./tests/test-offload-skill.sh
set -u
# Pin the C locale so grep character classes do not vary by host collation.
LC_ALL=C
export LC_ALL
unset CDPATH

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
skill="$REPO_ROOT/skills/offload/SKILL.md"
doc="$REPO_ROOT/doctrine/work-placement.md"

failures=0

fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}

ok() {
  echo "ok: $1"
}

# --- doctrine/work-placement.md ------------------------------------------------

if [ ! -f "$doc" ]; then
  fail "doctrine/work-placement.md missing at $doc"
else
  ok "doctrine/work-placement.md exists"

  if grep -qi 'tower-frugality' "$doc"; then
    ok "work-placement states the tower-frugality axiom by name"
  else
    fail "work-placement does not name the tower-frugality axiom (REQ-C1.2)"
  fi

  if grep -qi 'pure reasoning' "$doc" && grep -qi 'operational heartbeat' "$doc"; then
    ok "tower-frugality states the inline boundary (pure reasoning + operational heartbeat)"
  else
    fail "tower-frugality inline boundary incomplete: needs 'pure reasoning' and 'operational heartbeat' (REQ-C1.2)"
  fi

  if grep -qiE 'large or unpredictable context' "$doc"; then
    ok "tower-frugality states the offload boundary (large or unpredictable context ingestion)"
  else
    fail "tower-frugality offload boundary missing: 'large or unpredictable context' (REQ-C1.2)"
  fi

  if grep -qi 'smallest-sufficient-rung' "$doc"; then
    ok "work-placement states the smallest-sufficient-rung axiom by name"
  else
    fail "work-placement does not name the smallest-sufficient-rung axiom (REQ-C1.3)"
  fi

  if grep -qi 'survive the tower' "$doc" \
    && grep -qi 'human-attachable' "$doc" \
    && grep -qi 'beyond the session' "$doc"; then
    ok "smallest-sufficient-rung states all three escalation predicates"
  else
    fail "smallest-sufficient-rung predicates incomplete: needs 'survive the tower', 'human-attachable', 'beyond the session' (REQ-C1.3)"
  fi

  # Boundary-anchored so D-10..D-19 cannot satisfy a D-1 citation.
  if grep -qE 'D-1($|[^0-9])' "$doc"; then
    ok "work-placement cites its altitude decision (D-1)"
  else
    fail "work-placement does not cite D-1"
  fi
fi

# --- skills/offload/SKILL.md ---------------------------------------------------

if [ ! -f "$skill" ]; then
  fail "offload SKILL.md missing at $skill"
else
  ok "skills/offload/SKILL.md exists"

  # The grep guard the test-spec names (REQ-C1.2/REQ-C1.3): the skill cites the
  # work-placement doctrine doc, as a manifest line and in body prose.
  if grep -qE '^Doctrine: run-start work-placement$' "$skill"; then
    ok "skill carries the machine-parseable manifest line for work-placement"
  else
    fail "skill missing 'Doctrine: run-start work-placement' manifest line"
  fi

  # The contract read is load-bearing for the REQ-C1.4 unadvertised-rung arm:
  # selection reads advertised sets, so the manifest must load the contract.
  if grep -qE '^Doctrine: point-of-use backend-capability-contract' "$skill"; then
    ok "skill manifests the backend-capability-contract point-of-use read"
  else
    fail "skill missing the backend-capability-contract manifest line"
  fi

  if [ "$(grep -c 'work-placement' "$skill")" -ge 2 ]; then
    ok "skill cites work-placement in body prose beyond the manifest line"
  else
    fail "skill does not cite work-placement outside the manifest line"
  fi

  if grep -qi 'sole home of adaptive' "$skill"; then
    ok "skill declares itself the sole home of adaptive backend selection (REQ-C1.1)"
  else
    fail "skill does not declare the sole-home-of-adaptive-selection property (REQ-C1.1)"
  fi

  # REQ-C1.4 arm 1: an under-determined petition asks, never a silent guess.
  if grep -qi 'under-determin' "$skill" && grep -qiE 'never (silently )?guess' "$skill"; then
    ok "skill states the under-determined-petition ask (never guess)"
  else
    fail "skill missing the under-determined-petition ask-never-guess rule (REQ-C1.4)"
  fi

  # REQ-C1.4 arm 2: a determined-but-unadvertised rung asks; dispatch to an
  # insufficient rung is never silent.
  if grep -qi 'not advertised' "$skill" && grep -qi 'insufficient rung' "$skill"; then
    ok "skill states the unadvertised-rung ask (no silent insufficient dispatch)"
  else
    fail "skill missing the unadvertised-rung ask arm (REQ-C1.4)"
  fi

  # REQ-C1.5: report handle + observe/attach hint; a rung with no observe
  # surface reports that fact. Distinctive single-line phrases, not the
  # near-vacuous bare word 'handle'.
  if grep -qiF "worker's **handle**" "$skill" && grep -qi 'no observe surface' "$skill"; then
    ok "skill states the handle + observe/attach report contract (REQ-C1.5)"
  else
    fail "skill missing the handle + observe/attach report contract (REQ-C1.5)"
  fi

  if grep -qiE 'never silently (dropped|drops)|never a silent drop' "$skill"; then
    ok "skill states the failed-dispatch never-silently-dropped rule (REQ-C1.5)"
  else
    fail "skill missing the failed-dispatch reporting rule (REQ-C1.5)"
  fi

  if grep -q 'offload-dispatch.sh' "$skill"; then
    ok "skill references the offload dispatch primitive"
  else
    fail "skill does not reference scripts/offload-dispatch.sh"
  fi

  # Selection only among dispatchable rungs: every backend is either dispatched
  # by a step 5 bullet or left out by name in step 4, and never both, so
  # capability-based selection cannot land on a dead end.
  select_step=$(sed -n '/^### 4\. /,/^### 5\. /p' "$skill")
  dispatch_step=$(sed -n '/^### 5\. /,/^### 6\. /p' "$skill")
  # Phrases are matched on the unwrapped text, so a rewrap cannot fail them.
  select_text=$(printf '%s\n' "$select_step" | tr '\n' ' ')
  dispatch_bullets=$(printf '%s\n' "$dispatch_step" | grep -E '^- \*\*')
  excluded=$(printf '%s\n' "$select_text" \
    | sed -n 's/.*only the rungs step 5 dispatches: \(.*\) take no petition here, so never pick or offer them.*/\1/p')
  if [ -n "$excluded" ]; then
    ok "skill narrows the choice to the rungs it dispatches"
  else
    fail "step 4 does not narrow the choice to the rungs step 5 dispatches and rule the others out by name"
  fi

  # The contract's table, not detect alone: detect omits a backend whose probe
  # finds nothing on this host.
  # shellcheck disable=SC2016 # literal backticks of a markdown table cell
  rungs=$(sed -n '/^## The backends, by advertised set/,/^## The pinned/s/^| `\([a-z-]*\)` |.*/\1/p' \
    "$REPO_ROOT/doctrine/backend-capability-contract.md")
  detected=$(/bin/sh "$REPO_ROOT/scripts/orchestrate-backends.sh" detect | cut -f1)
  [ -n "$rungs" ] || fail "the capability contract's table lists no backend"
  [ -n "$detected" ] || fail "orchestrate-backends.sh detect listed no rung"
  for rung in $(printf '%s\n' "$rungs" "$detected" | sort -u); do
    dispatched=no
    left_out=no
    case $dispatch_bullets in *"**$rung**"*) dispatched=yes ;; esac
    case $excluded in *"\`$rung\`"*) left_out=yes ;; esac
    if [ "$dispatched" = "$left_out" ]; then
      fail "rung $rung: dispatched=$dispatched left_out=$left_out; step 4 must leave out exactly the rungs step 5 does not dispatch"
    elif [ "$left_out" = yes ] && printf '%s\n' "$dispatch_step" | grep -qF -- "$rung"; then
      fail "rung $rung is left out of the choice in step 4 but still named in step 5"
    else
      ok "rung $rung is either dispatched (step 5) or left out of the choice (step 4)"
    fi
  done

  if printf '%s\n%s\n' "$select_step" "$dispatch_step" | grep -qE '(^|[^a-z])/orchestrate'; then
    fail "steps 4 and 5 must not refer a petition to /orchestrate, which takes only a signed spec's tasks"
  else
    ok "steps 4 and 5 refer no petition to /orchestrate"
  fi

  petition_text=$(sed -n '/^### 1\. /,/^### 2\. /p' "$skill" | tr '\n' ' ')
  # shellcheck disable=SC2016 # literal markdown backticks
  if printf '%s\n' "$petition_text" \
    | grep -qF 'A task of a signed spec belongs to `/orchestrate`: say so and stop (a petition to run'; then
    ok "a signed spec's task is sent to /orchestrate, not offloaded"
  else
    fail "step 1 does not name /orchestrate for a signed spec's task and stop"
  fi

  # Both advertise the lowest overhead, so the overhead rule would pick them.
  # shellcheck disable=SC2016 # literal markdown backticks
  if printf '%s\n' "$select_text" \
    | grep -qF '`print` and `in-session` start no worker, so they meet no predicate and are taken only when the operator picks them.'; then
    ok "print and in-session are taken only when the operator picks them"
  else
    fail "step 4 does not reserve print and in-session for the operator's own pick"
  fi

  sufficient_text=$(sed -n '/^### 3\. /,/^### 4\. /p' "$skill" | tr '\n' ' ')
  if printf '%s\n' "$sufficient_text" | grep -qF 'narrows to tmux, or print when the operator picks it (one who names another'; then
    ok "a flight petition takes print only when the operator picks it"
  else
    fail "step 3 does not reserve print for the operator's own pick on a flight petition"
  fi

  if printf '%s\n' "$sufficient_text" \
    | grep -qF 'offer the operator the rungs step 5 dispatches, with the predicate each buys, and do not dispatch until answered.'; then
    ok "an under-determined petition is offered only the rungs step 5 dispatches"
  else
    fail "step 3 does not limit its offer to the rungs step 5 dispatches and wait for the answer"
  fi

  if printf '%s\n' "$select_text" | grep -qF 'or tmux failed because no session runs, say so:' \
    && printf '%s\n' "$select_text" | grep -qF 'Do not dispatch until answered'; then
    ok "skill asks when tmux is present but has no session running"
  else
    fail "step 4 does not say so and wait for an answer when tmux failed for want of a session"
  fi

  none_fits=
  case $select_text in *'When none fits'*) none_fits=${select_text#*When none fits} ;; esac
  for option in 'get a tmux session running (its detached window meets all three' "print rung's launch command" 'degrade knowingly' 'abort'; do
    if printf '%s\n' "$none_fits" | grep -qF -- "$option"; then
      ok "skill offers '$option' when no dispatchable rung fits"
    else
      fail "step 4 does not offer '$option' when no dispatchable rung fits"
    fi
  done
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all offload-skill structural tests passed"
