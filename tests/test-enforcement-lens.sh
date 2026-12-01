#!/bin/bash
# Tests for scripts/enforcement-lens.sh and the mechanical-enforcement rule doc
# (core-rewrite REQ-A1.1, REQ-A1.5).
#
# A bundle with a requirement whose only enforcement is an instruction draws
# the lens flag; a clean bundle does not. An open-gap record acknowledges a
# prose-only rule without hiding it, and a malformed record is itself a flag.
# Every input degeneracy refuses rather than passing vacuously.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LENS="$REPO_ROOT/scripts/enforcement-lens.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() {
  echo "ok: $1"
}
assert_exit() {
  if [ "$2" -eq "$3" ]; then ok "$1"; else fail "$1 (expected exit $2, got $3)"; fi
}
assert_has_line() {
  if printf '%s\n' "$2" | grep -qE "$3"; then ok "$1"; else fail "$1 (no line matching '$3' in: $2)"; fi
}
assert_no_line() {
  if printf '%s\n' "$2" | grep -qE "$3"; then fail "$1 (unexpected line matching '$3' in: $2)"; else ok "$1"; fi
}

if [ ! -f "$LENS" ]; then
  echo "FAIL: lens script missing at $LENS" >&2
  exit 1
fi

tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT

header() {
  printf '# Fixture — %s\n\n**Status:** Draft\n**Last reviewed:** 2026-11-30\n**Format-version:** 2\n\n' "$1"
}

# --- Fixture: instruction-only requirements --------------------------------
dirty="$tmp/dirty"
mkdir -p "$dirty"
{
  header Requirements
  cat <<'EOF'
## REQ-A — Rules

- **REQ-A1.1** The worker SHALL run the full suite before opening a pull
  request.
  *(Cites: D-1.)*
- **REQ-A1.2** The kickoff SHALL sweep stale references after every lens
  pass.
  *(Cites: D-1.)*
- **REQ-A1.3** The push verb SHALL refuse a protected branch.
  *(Cites: D-2.)*
- **REQ-A1.4** The tower SHALL retire a finished worker.
  *(Cites: D-3.)*
  *(Open gap: code home the supervisor's retire verb; held today by the tower skill's prose.)*
- **REQ-A1.5** The orchestrator SHALL take the per-spec lock.
  *(Cites: D-4.)*
  *(Open gap: the skill says so.)*
- **REQ-A1.6** The old rule SHALL hold.
  **Superseded-by: REQ-A1.3** (2026-11-01)
  *(Cites: D-5.)*
- **REQ-A1.7** The step recorder SHALL refuse an agent-supplied time.
  *(Cites: D-6.)*

## Changelog

- 2026-11-30: drafted.
EOF
} >"$dirty/requirements.md"
{
  header "Test Spec"
  cat <<'EOF'
## REQ-A — Rules

### REQ-A1.1 — Full suite before the PR [manual]

The reviewer checks the worker's transcript for the suite run.

### REQ-A1.2 — Stale-reference sweep [test]

A structural guard asserts the skill prose names the sweep.

### REQ-A1.3 / REQ-A1.7 — Refusals [test]

Fixtures feed the verb a protected branch and the recorder a supplied time;
each is refused.

### REQ-A1.4 — Retire [manual]

Observed by the operator.

### REQ-A1.5 — Lock [design-level]

The skill names the lock.

### REQ-A1.6 — Old rule [manual]

Frozen.
EOF
} >"$dirty/test-spec.md"

out="$("$LENS" "$dirty" 2>"$tmp/dirty.err")"
rc=$?
assert_exit "an instruction-only bundle draws the flag (exit 1)" 1 "$rc"
assert_has_line "a requirement with only a manual check is flagged" "$out" "^flag	REQ-A1\.1	"
assert_has_line "a requirement whose automated check reads skill prose is flagged" "$out" "^flag	REQ-A1\.2	"
assert_no_line "a requirement with a refusing fixture is not flagged" "$out" "REQ-A1\.3	"
assert_no_line "a joint entry covers its second requirement" "$out" "REQ-A1\.7	"
assert_has_line "a well-formed open-gap record is reported as an open gap" "$out" "^open-gap	REQ-A1\.4	the supervisor's retire verb$"
assert_no_line "a recorded open gap is not flagged" "$out" "^flag	REQ-A1\.4	"
assert_has_line "a malformed open-gap record is flagged" "$out" "^flag	REQ-A1\.5	malformed open-gap record"
assert_no_line "a superseded requirement is skipped" "$out" "REQ-A1\.6	"
if grep -q 'mechanical-enforcement' "$tmp/dirty.err"; then
  ok "the flag names the rule doc as its remedy"
else
  fail "the flag does not name the mechanical-enforcement rule doc"
fi

# --- Fixture: clean bundle ---------------------------------------------------
clean="$tmp/clean"
mkdir -p "$clean"
{
  header Requirements
  cat <<'EOF'
## REQ-A — Rules

- **REQ-A1.1** The push verb SHALL refuse a protected branch.
  *(Cites: D-1.)*
- **REQ-A1.2** The engine SHALL refuse an unreadable input.
  *(Cites: D-2.)*

## Changelog

- 2026-11-30: drafted.
EOF
} >"$clean/requirements.md"
{
  header "Test Spec"
  cat <<'EOF'
## REQ-A — Rules

### REQ-A1.1 — Protected push refused [test]

A fixture pushes to a protected branch through the verb; it is refused.

### REQ-A1.2 — Unreadable input refused [test + manual]

A fixture feeds the engine an unreadable envelope; it refuses.
EOF
} >"$clean/test-spec.md"

out="$("$LENS" "$clean" 2>"$tmp/clean.err")"
rc=$?
assert_exit "a clean bundle draws no flag (exit 0)" 0 "$rc"
assert_no_line "a clean bundle prints no flag line" "$out" "^flag	"

# --- Fail-closed inputs --------------------------------------------------------
"$LENS" >/dev/null 2>&1
assert_exit "no bundle argument is a usage error" 2 "$?"

"$LENS" "$tmp/absent" >/dev/null 2>&1
assert_exit "a missing bundle directory refuses" 2 "$?"

nots="$tmp/no-test-spec"
mkdir -p "$nots"
cp "$clean/requirements.md" "$nots/"
"$LENS" "$nots" >/dev/null 2>&1
assert_exit "a bundle without test-spec.md refuses" 2 "$?"

noreq="$tmp/no-reqs"
mkdir -p "$noreq"
header Requirements >"$noreq/requirements.md"
cp "$clean/test-spec.md" "$noreq/"
"$LENS" "$noreq" >/dev/null 2>&1
assert_exit "a requirements file with no requirement refuses" 2 "$?"

uncovered="$tmp/uncovered"
mkdir -p "$uncovered"
cp "$clean/requirements.md" "$uncovered/"
{
  header "Test Spec"
  printf '## REQ-A — Rules\n\n### REQ-A1.1 — Protected push refused [test]\n\nA fixture is refused.\n'
} >"$uncovered/test-spec.md"
out="$("$LENS" "$uncovered" 2>/dev/null)"
rc=$?
assert_exit "a requirement with no verification entry draws the flag" 1 "$rc"
assert_has_line "the uncovered requirement is named" "$out" "^flag	REQ-A1\.2	no verification entry"

# --- The rule doc and its registration ---------------------------------------
resolved="$(PLANWRIGHT_ROOT="$REPO_ROOT" "$REPO_ROOT/scripts/resolve-rule-doc.sh" mechanical-enforcement 2>/dev/null)"
if [ "$resolved" = "$REPO_ROOT/doctrine/mechanical-enforcement.md" ]; then
  ok "the rule doc resolves through the rule-doc resolver"
else
  fail "the rule doc does not resolve (got '$resolved')"
fi

if "$REPO_ROOT/scripts/check-doctrine-index.sh" >/dev/null 2>&1; then
  ok "the doctrine index check passes"
else
  fail "the doctrine index check fails"
fi

# --- The lens wiring -----------------------------------------------------------
for wired in skills/spec-draft/SKILL.md doctrine/kickoff-verification.md; do
  if grep -q 'scripts/enforcement-lens\.sh' "$REPO_ROOT/$wired"; then
    ok "$wired runs the enforcement lens"
  else
    fail "$wired does not run the enforcement lens"
  fi
done

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all enforcement-lens tests passed"
