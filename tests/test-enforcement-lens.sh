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
assert_no_line "a superseded requirement is not flagged" "$out" "^(flag|open-gap)	REQ-A1\.6	"
assert_has_line "a superseded requirement is printed with its pointer's target" "$out" "^superseded	REQ-A1\.6	REQ-A1\.3$"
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

# --- Boundary fixtures: one rule each, so a mutant of any rule goes red --------
# one_req <dir> <requirement continuation lines> <test-spec entries>
one_req() {
  mkdir -p "$1"
  {
    header Requirements
    printf '## REQ-A — Rules\n\n- **REQ-A1.1** The verb SHALL refuse.\n%s\n\n## Changelog\n\n- 2026-11-30: drafted.\n' "$2"
  } >"$1/requirements.md"
  {
    header "Test Spec"
    printf '## REQ-A — Rules\n\n%s\n' "$3"
  } >"$1/test-spec.md"
}
# expect <label> <rc> <line regex, or empty for no output> <requirement lines> <entries>
n_case=0
expect() {
  n_case=$((n_case + 1))
  one_req "$tmp/case$n_case" "$4" "$5"
  e_out="$("$LENS" "$tmp/case$n_case" 2>"$tmp/case$n_case.err")"
  assert_exit "$1 (exit)" "$2" "$?"
  if [ -n "$3" ]; then
    assert_has_line "$1" "$e_out" "$3"
  elif [ -z "$e_out" ]; then
    ok "$1 (no output)"
  else
    fail "$1 (unexpected output: $e_out)"
  fi
}
cite='  *(Cites: D-1.)*'
clean_entry='### REQ-A1.1 — Refusal [test]

A fixture is refused.'
no_auto='^flag	REQ-A1\.1	no automated check'
malformed='^flag	REQ-A1\.1	malformed open-gap record'

expect "the base case is clean" 0 "" "$cite" "$clean_entry"
for t in manual design-level Gherkin "design-level + manual"; do
  expect "a [$t] entry is not an automated check" 1 "$no_auto" "$cite" "### REQ-A1.1 — Refusal [$t]

A fixture is refused."
done
expect "a word holding 'test' is not the [test] tag" 1 "$no_auto" "$cite" '### REQ-A1.1 — Refusal [contested]

A fixture is refused.'
expect "an entry with no tag is not an automated check" 1 "$no_auto" "$cite" '### REQ-A1.1 — Refusal

A fixture is refused.'
for t in '[test + manual] [Gherkin]' '[manual] [test]' '[test][manual]' '[manual] [test] (superseded by REQ-A1.9)'; do
  expect "a [test] tag in any of the entry's brackets is read ($t)" 0 "" "$cite" "### REQ-A1.1 — Refusal $t

A fixture is refused."
done
for name in 'a tab' 'three spaces' 'a space, tab and space' 'two tabs'; do
  case $name in
    'a tab') sep='\t' ;;
    'three spaces') sep='   ' ;;
    'a space, tab and space') sep=' \t ' ;;
    'two tabs') sep='\t\t' ;;
  esac
  expect "$name between tag brackets is read" 0 "" "$cite" "$(printf '### REQ-A1.1 — Refusal [test]%b[manual]\n\nA fixture is refused.' "$sep")"
  expect "a [test] tag after $name is read" 0 "" "$cite" "$(printf '### REQ-A1.1 — Refusal [manual]%b[test]\n\nA fixture is refused.' "$sep")"
done
expect "tags split by a tab are named whole, single-spaced" 1 '\(verified as \[manual\] \[Gherkin\]\)$' "$cite" "$(printf '### REQ-A1.1 — Refusal [manual]\t \t[Gherkin]\n\nRead.')"
expect "tags split by two tab runs are all named, single-spaced" 1 '\(verified as \[manual\] \[Gherkin\] \[design-level\]\)$' "$cite" "$(printf '### REQ-A1.1 — Refusal [manual]\t[Gherkin]\t[design-level]\n\nRead.')"
expect "white space after a non-[test] tag is not named" 1 '\(verified as \[manual\]\)$' "$cite" "$(printf '### REQ-A1.1 — Refusal [manual] \t\n\nRead.')"
expect "stacked brackets with no [test] are named whole" 1 '\(verified as \[manual\] \[Gherkin\]\)$' "$cite" '### REQ-A1.1 — Refusal [manual] [Gherkin]

Read.'
expect "a bracketed word in the title is not a tag" 1 "$no_auto" "$cite" '### REQ-A1.1 — The [test] inventory [manual]

Read.'
expect "a [test] tag before a trailing note is read" 0 "" "$cite" '### REQ-A1.1 — Refusal [test] (superseded by REQ-A1.9)

A fixture is refused.'
expect "an id after the title dash lends no coverage" 1 '^flag	REQ-A1\.1	no verification entry' "$cite" '### REQ-A1.2 — Carries REQ-A1.1 [test]

A fixture is refused.'
for sides in 'before' 'after' 'on both sides of'; do
  case $sides in
    before) dash='\t— ' ;;
    after) dash=' —\t' ;;
    'on both sides of') dash='\t—\t' ;;
  esac
  expect "an id after a title dash with a tab $sides it lends no coverage" 1 '^flag	REQ-A1\.1	no verification entry' "$cite" "$(printf '### REQ-A1.2%bCarries REQ-A1.1 [test]\n\nA fixture is refused.' "$dash")"
done
expect "an id in a superseded-by note lends no coverage" 1 '^flag	REQ-A1\.1	no verification entry' "$cite" '### REQ-A1.0 (superseded by REQ-A1.1) / REQ-A1.2 — Old [test]

A fixture is refused.'
expect "an id in a second parenthetical lends no coverage" 1 '^flag	REQ-A1\.1	no verification entry' "$cite" '### REQ-A1.0 (superseded by REQ-A1.9) (see REQ-A1.1) — Old [test]

A fixture is refused.'
expect "parentheticals around a joint entry's ids cover both" 0 "" "$cite
- **REQ-A1.2** The verb SHALL hold.
$cite" '### REQ-A1.1 (a) / REQ-A1.2 (b) — Refusal [test]

A fixture is refused.'
expect "a parenthetical before the title dash is not taken with a trailing note" 0 "" "$cite" '### REQ-A1.1 (core) — Refusal [test] (see D-3)

A fixture is refused.'
expect "one clean automated entry outweighs a prose one" 0 "" "$cite" "### REQ-A1.1 — Prose [test]

A structural guard asserts the skill prose names it.

$clean_entry"
expect "a prose phrase wrapped across lines is still read" 1 '^flag	REQ-A1\.1	its automated check reads instruction prose' "$cite" '### REQ-A1.1 — Prose [test]

A check asserts the skill
  prose names it.'
expect "a phrase in the entry's heading is not body prose" 0 "" "$cite" '### REQ-A1.1 — Skill body size [test]

A fixture is refused.'
expect "a prose phrase wrapped onto a tab-indented line is still read" 1 '^flag	REQ-A1\.1	its automated check reads instruction prose' "$cite" "$(printf '### REQ-A1.1 — Prose [test]\n\nA check asserts the skill\n\tprose names it.')"
expect "a prose phrase below an H4 still belongs to its entry" 1 '^flag	REQ-A1\.1	its automated check reads instruction prose' "$cite" '### REQ-A1.1 — Prose [test]

#### Method

A check asserts the skill prose names it.'
expect "a '# ' heading closes the entry" 0 "" "$cite" "$clean_entry

# Notes

A check asserts the skill prose names it."
expect "a phrase in the next entry does not taint this one" 0 "" "$cite" "$clean_entry

### REQ-B1.1 — Other [test]

A check asserts the skill prose names it."
expect "a fenced entry heading lends no coverage" 1 '^flag	REQ-A1\.1	no verification entry' "$cite" '```markdown
### REQ-A1.1 — Refusal [test]
```'

gap='  *(Open gap: code home the verb; held today by the skill.)*'
expect "a one-line open gap is reported" 0 '^open-gap	REQ-A1\.1	the verb$' "$cite
$gap" "$clean_entry"
expect "an open gap wrapped across lines is reported" 0 '^open-gap	REQ-A1\.1	the new verb$' "$cite
  *(Open gap: code home the
  new verb; held today by the skill.)*" "$clean_entry"
expect "a gap with no code home is malformed" 1 "$malformed" "$cite
  *(Open gap: code home  ; held today by the skill.)*" "$clean_entry"
expect "a ';' in the code home is malformed" 1 "$malformed" "$cite
  *(Open gap: code home a; b; held today by the skill.)*" "$clean_entry"
expect "a gap with no closing period is malformed" 1 "$malformed" "$cite
  *(Open gap: code home the verb; held today by the skill)*" "$clean_entry"
expect "white space after a tag is not part of it" 0 "" "$cite" "$(printf '### REQ-A1.1 — Refusal [test] \t\n\nA fixture is refused.')"
expect "a gap with no surface is malformed" 1 "$malformed" "$cite
  *(Open gap: code home the verb; held today by .)*" "$clean_entry"
expect "a surface naming a dot-directory is well formed" 0 '^open-gap	REQ-A1\.1	the verb$' "$cite
  *(Open gap: code home the verb; held today by .claude/skills/x/SKILL.md.)*" "$clean_entry"
expect "a gap holding the form's placeholders is malformed" 1 "$malformed" "$cite
  *(Open gap: code home <intended code home>; held today by <instruction surface>.)*" "$clean_entry"
expect "an unterminated gap is malformed" 1 "$malformed" "$cite
  *(Open gap: code home the verb; held today by the skill." "$clean_entry"
expect "an unterminated gap closed by a later annotation is malformed" 1 "$malformed" "  *(Open gap: code home the verb; held today by the skill.
  *(Amended at kickoff: reworded.)*" "$clean_entry"
expect "an unterminated gap closed on its own line is malformed" 1 "$malformed" "  *(Open gap: code home the verb; held today by the skill. *(Cites: D-1.)*" "$clean_entry"
expect "a lone backtick hides no later annotation" 1 "$malformed" "  *(Open gap: code home the verb; held today by \`the skill.
  *(Cites: \`D-1\`.)*" "$clean_entry"
for surface in 'f*(x) prose' '2*(3+4) rule' '**(the skill)' "\`g *(x)\` prose"; do
  expect "a '*(' that opens no annotation is text ($surface)" 0 '^open-gap	REQ-A1\.1	the verb$' "$cite
  *(Open gap: code home the verb; held today by the surface $surface.)*" "$clean_entry"
done
# Reading this one as malformed is a separate decision.
expect "a second gap opener inside a wrapped record keeps its verdict" 0 '^open-gap	REQ-A1\.1	x [*][(]Open gap: code home y$' "$cite
  *(Open gap: code home x
  *(Open gap: code home y; held today by z.)*" "$clean_entry"
expect "two further openers on one line keep their verdict" 0 '^open-gap	REQ-A1\.1	x [*][(]Open gap: y [*][(]Open gap: code home z$' "$cite
  *(Open gap: code home x
  *(Open gap: y *(Open gap: code home z; held today by w.)*" "$clean_entry"
expect "a mid-line gap opener inside a wrapped record keeps its verdict" 0 '^open-gap	REQ-A1\.1	x text [*][(]Open gap: code home y$' "$cite
  *(Open gap: code home x
  text *(Open gap: code home y; held today by z.)*" "$clean_entry"
expect "a tab-indented open gap is reported" 0 '^open-gap	REQ-A1\.1	the verb$' "$cite
$(printf '\t')*(Open gap: code home the verb; held today by the skill.)*" "$clean_entry"
expect "an unterminated gap closed by a tab-indented annotation is malformed" 1 "$malformed" "  *(Open gap: code home the verb; held today by the skill.
$(printf '\t')*(Cites: D-1.)*" "$clean_entry"
expect "a stray record outside any requirement does not reach the next one" 0 "" "$cite

## Notes

  *(Open gap: code home x; held today by y.
- **REQ-A1.2** The verb SHALL hold.
$cite" '### REQ-A1.1 / REQ-A1.2 — Refusal [test]

A fixture is refused.'
expect "a second gap on one requirement is malformed" 1 "$malformed" "$cite
$gap
$gap" "$clean_entry"
expect "text after the gap's closer is malformed" 1 "$malformed" "$cite
$gap trailing" "$clean_entry"
expect "white space after the gap's closer is not text" 0 '^open-gap	REQ-A1\.1	the verb$' "$cite
$gap $(printf '\t') " "$clean_entry"
expect "a fenced gap is illustration" 1 "$no_auto" "$cite
"'```
'"$gap"'
```' '### REQ-A1.1 — Refusal [manual]

Read.'

expect "a Superseded-by pointer naming no REQ leaves the requirement live" 1 "$no_auto" '  **Superseded-by:** later.' '### REQ-A1.1 — Refusal [manual]

Read.'
expect "a bundle of superseded requirements only refuses, and prints what it skipped" 2 '^superseded	REQ-A1\.1	REQ-A1\.9$' '  **Superseded-by: REQ-A1.9** (2026-11-01)' "$clean_entry"
expect "a fenced requirement bullet is illustration" 0 "" "$cite
"'```
- **REQ-A1.2** The fence SHALL hold.
```' "$clean_entry"
expect "an open fence in test-spec.md refuses" 2 "" "$cite" "$clean_entry

"'```
open'
expect "an open fence in requirements.md refuses" 2 "" "$cite
"'```' "$clean_entry"

one_req "$tmp/crlf" "$cite" "$clean_entry"
for f in requirements test-spec; do
  awk '{ printf "%s\r\n", $0 }' "$tmp/crlf/$f.md" >"$tmp/crlf/$f.new"
  mv "$tmp/crlf/$f.new" "$tmp/crlf/$f.md"
done
"$LENS" "$tmp/crlf" >"$tmp/crlf.out" 2>&1
assert_exit "a CRLF bundle parses the same" 0 "$?"

# --- Hostile paths and bytes ---------------------------------------------------
# A relative path holding `=` is an awk assignment when it reaches awk as an
# operand, and a backslash is unescaped when it reaches awk through -v.
for odd in 'a=b' 'FS=x' '-dash' 'sp ace' 'back\tslash'; do
  one_req "$tmp/odd/$odd" "$cite" '### REQ-A1.1 — Refusal [manual]

Read.'
  o_out="$(cd "$tmp/odd" && "$LENS" "$odd" 2>"$tmp/odd.err")"
  assert_exit "a relative bundle path '$odd' is read, not interpreted (exit)" 1 "$?"
  assert_has_line "a relative bundle path '$odd' is read, not interpreted" "$o_out" "$no_auto"
done

one_req "$tmp/nul" "$cite" "$clean_entry"
printf '\000\n' >>"$tmp/nul/test-spec.md"
"$LENS" "$tmp/nul" >"$tmp/nul.out" 2>&1
assert_exit "a NUL byte refuses" 2 "$?"

esc="$(printf '\033')"
one_req "$tmp/esc" "$cite
  *(Open gap: code home ${esc}[31mthe	verb; held today by the skill.)*" "$clean_entry"
e_out="$("$LENS" "$tmp/esc")"
assert_no_line "a control byte in a record never reaches the output" "$e_out" "$esc"
if [ "$(printf '%s\n' "$e_out" | awk -F'\t' '{ print NF }')" = 3 ]; then
  ok "a tab in a record cannot add an output field"
else
  fail "a tab in a record cannot add an output field (got: $e_out)"
fi

# The canary is created only if a record's text were ever run by a shell.
one_req "$tmp/exec" "$cite
  *(Open gap: code home \$(touch $tmp/canary); held today by \`touch $tmp/canary\`.)*" "$clean_entry"
"$LENS" "$tmp/exec" >"$tmp/exec.out" 2>&1
assert_exit "a record holding shell syntax is data (exit)" 0 "$?"
if [ -e "$tmp/canary" ]; then fail "a record's shell syntax was executed"; else ok "a record's shell syntax is never executed"; fi

one_req "$tmp/unreadable" "$cite" "$clean_entry"
chmod 000 "$tmp/unreadable/test-spec.md"
if [ ! -r "$tmp/unreadable/test-spec.md" ]; then
  "$LENS" "$tmp/unreadable" >"$tmp/unreadable.out" 2>&1
  assert_exit "an unreadable test-spec.md refuses" 2 "$?"
fi
chmod 644 "$tmp/unreadable/test-spec.md"

# A quoted marker must not hide a live requirement, nor a misplaced gap record
# pass unread.
bt='`'
expect "a quoted supersede template leaves the requirement live" 1 "$no_auto" "  carries ${bt}**Superseded-by: REQ-<id> (other)** (<date>)${bt} on it.
$cite" '### REQ-A1.1 — Refusal [manual]

Read.'
expect "a gap sharing its line with the citation is malformed" 1 "$malformed" "$cite $gap" "$clean_entry"
expect "a gap following text on its line is malformed" 1 "$malformed" "  text *(Open gap: code home the verb; held today by the skill.)*" "$clean_entry"
expect "a quoted supersede pointer naming a real REQ leaves the requirement live" 1 "$no_auto" "  carries ${bt}**Superseded-by: REQ-A1.9**${bt}.
$cite" '### REQ-A1.1 — Refusal [manual]

Read.'
expect "a pointer in a line's second code span leaves the requirement live" 1 "$no_auto" "  carries ${bt}a${bt} and ${bt}**Superseded-by: REQ-A1.9**${bt}.
$cite" '### REQ-A1.1 — Refusal [manual]

Read.'
expect "a pointer between two code spans is read" 2 '^superseded	REQ-A1\.1	REQ-A1\.9$' "  The ${bt}push${bt} verb. **Superseded-by: REQ-A1.9** (moved to ${bt}pull${bt})" "$clean_entry"
expect "a supersede pointer naming no whole REQ leaves the requirement live" 1 "$no_auto" '  **Superseded-by: REQ-A1** (2026-11-01)' '### REQ-A1.1 — Refusal [manual]

Read.'
expect "two gap records on one line are malformed" 1 "$malformed" "$cite
$gap *(Open gap: code home c; held today by d.)*" "$clean_entry"
expect "a record at column 0 is malformed" 1 "$malformed" "$cite
*(Open gap: code home the verb; held today by the skill.)*" "$clean_entry"
expect "a closer inside the code home is malformed" 1 "$malformed" "$cite
  *(Open gap: code home f(x)* y; held today by the skill.)*" "$clean_entry"
expect "a code span quoting the gap form is not a record" 0 "" "$cite ${bt}*(Open gap: code home)*${bt} quoted." "$clean_entry"
# A skip is always printed, so a pointer the lens misreads as real (quoted over
# lines, commented) cannot hide a live requirement silently.
one_req "$tmp/skips" "$cite
- **REQ-A1.2** The old rule SHALL hold.
  **Superseded-by: REQ-A1.1, REQ-B1.1 (other)** (2026-11-01)
- **REQ-A1.3** The verb SHALL refuse too.
  carries ${bt}the form
  **Superseded-by: REQ-A1.9** (2026-11-01)${bt}.
- **REQ-A1.4** The verb SHALL refuse again.
  <!-- **Superseded-by: REQ-A1.9** (2026-11-01) -->" "$clean_entry"
s_out="$("$LENS" "$tmp/skips" 2>"$tmp/skips.err")"
assert_exit "skipped requirements alone draw no flag (exit 0)" 0 "$?"
if [ "$s_out" = "superseded	REQ-A1.2	REQ-A1.1
superseded	REQ-A1.3	REQ-A1.9
superseded	REQ-A1.4	REQ-A1.9" ]; then
  ok "every skipped requirement is printed once, in document order"
else
  fail "every skipped requirement is printed once, in document order (got: $s_out)"
fi
expect "a skip is printed beside a flag" 1 '^superseded	REQ-A1\.2	REQ-A1\.9$' "$cite
- **REQ-A1.2** The old rule SHALL hold.
  **Superseded-by: REQ-A1.9** (2026-11-01)" '### REQ-A1.1 — Refusal [manual]

Read.'
expect "a requirement written twice, once without a pointer, is live and not skipped" 1 '^flag	REQ-A1\.1	' "$cite
- **REQ-A1.1** The verb SHALL refuse.
  **Superseded-by: REQ-A1.9** (2026-11-01)" '### REQ-A1.1 — Refusal [manual]

Read.'
assert_no_line "a live duplicate prints no skip" "$e_out" '^superseded	'
expect "a skipped requirement written twice is printed once" 0 '^superseded	REQ-A1\.2	REQ-A1\.9$' "$cite
- **REQ-A1.2** The old rule SHALL hold.
  **Superseded-by: REQ-A1.9** (2026-11-01)
- **REQ-A1.2** The old rule SHALL hold.
  **Superseded-by: REQ-A1.8** (2026-11-02)" "$clean_entry"
if [ "$(printf '%s\n' "$e_out" | grep -c .)" = 1 ]; then ok "a repeated skip prints one line"; else fail "a repeated skip prints one line (got: $e_out)"; fi
# Each bullet pins one property of a skip: the first pointer wins, ids may have
# several digits, a pointer on the bullet's own line or in an indented fence
# counts, and a skipped bullet's gap record is neither listed nor flagged.
one_req "$tmp/skip-forms" "$cite
- **REQ-B12.3** Old.
  **Superseded-by: REQ-C12.34** (2026-11-01)
- **REQ-A1.2** Old.
  **Superseded-by: REQ-A1.9** (2026-11-01)
  **Superseded-by: REQ-A1.8** (2026-11-02)
- **REQ-A1.3** Old. **Superseded-by: REQ-A1.9** (2026-11-01)
- **REQ-A1.4** Old.
  ${bt}${bt}${bt}text
  **Superseded-by: REQ-A1.9** (2026-11-01)
  ${bt}${bt}${bt}
- **REQ-A1.5** Old.
  **Superseded-by: REQ-A1.9** (2026-11-01)
$gap
- **REQ-A1.6** Old.
  **Superseded-by: REQ-A1.9** (2026-11-01)
  *(Open gap: the skill says so.)*" "$clean_entry"
e_out="$("$LENS" "$tmp/skip-forms" 2>"$tmp/skip-forms.err")"
assert_exit "skips in every accepted form draw no flag (exit 0)" 0 "$?"
if [ "$e_out" = "superseded	REQ-B12.3	REQ-C12.34
superseded	REQ-A1.2	REQ-A1.9
superseded	REQ-A1.3	REQ-A1.9
superseded	REQ-A1.4	REQ-A1.9
superseded	REQ-A1.5	REQ-A1.9
superseded	REQ-A1.6	REQ-A1.9" ]; then
  ok "each skipped bullet prints one line, and nothing else, in document order"
else
  fail "each skipped bullet prints one line, and nothing else, in document order (got: $e_out)"
fi
expect "a pointer whose target has no letter leaves the requirement live" 1 "$no_auto" '  **Superseded-by: REQ-1.2** (2026-11-01)' '### REQ-A1.1 — Refusal [manual]

Read.'
expect "a pointer with nothing after its id leaves the requirement live" 1 "$no_auto" '  **Superseded-by: REQ-A1.9' '### REQ-A1.1 — Refusal [manual]

Read.'
expect "a skip is printed before the findings" 1 '^flag	REQ-A1\.1	' "$cite
- **REQ-A1.2** Old.
  **Superseded-by: REQ-A1.9** (2026-11-01)" '### REQ-A1.1 — Refusal [manual]

Read.'
if [ "${e_out%%
*}" = "superseded	REQ-A1.2	REQ-A1.9" ]; then ok "the skip line comes first"; else fail "the skip line comes first (got: $e_out)"; fi
one_req "$tmp/dup-order" "$cite" '### REQ-A1.1 — Refusal [manual]

Read.'
{
  header Requirements
  printf '## REQ-A — Rules\n\n- **REQ-A1.1** Old.\n  **Superseded-by: REQ-A1.9** (2026-11-01)\n- **REQ-A1.1** New.\n- **REQ-A1.1** New again.\n'
} >"$tmp/dup-order/requirements.md"
e_out="$("$LENS" "$tmp/dup-order" 2>"$tmp/dup-order.err")"
if [ "$e_out" = "flag	REQ-A1.1	no automated check refuses a violation (verified as [manual])" ]; then
  ok "an id superseded first and then live twice is judged once and prints no skip"
else
  fail "an id superseded first and then live twice is judged once and prints no skip (got: $e_out)"
fi
# A skipped copy's gap record, whole or malformed, is never the live copy's.
bare_manual='### REQ-A1.1 — Refusal [manual]

Read.'
gone='**Superseded-by: REQ-A1.9** (2026-11-01)'
bad_gap='  *(Open gap: the skill says so.)*'
for rec in "$gap" "$bad_gap" '  *(Open gap: code home the verb; held today by the skill.' '*(Open gap: code home the verb; held today by the skill.)*' "  text ${gap#  }"; do
  expect "a later skipped copy's record is not the live copy's ($rec)" 1 "$no_auto" "$cite
- **REQ-A1.1** Old. $gone
$rec" "$bare_manual"
  expect "a skipped copy's record never taints a clean live copy ($rec)" 0 '^' "$cite
- **REQ-A1.2** Old. $gone
$rec
- **REQ-A1.2** New." "$clean_entry

### REQ-A1.2 — New [test]

A fixture is refused."
  assert_no_line "a skipped copy's record draws no finding on a clean live copy ($rec)" "$e_out" '^(flag|open-gap)	'
  expect "an earlier skipped copy's record is not the live copy's ($rec)" 1 '^flag	REQ-A1\.2	no verification entry' "$cite
- **REQ-A1.2** Old. $gone
$rec
- **REQ-A1.2** New." "$clean_entry"
  expect "a live copy keeps its own record beside a skipped copy's ($rec)" 0 '^open-gap	REQ-A1\.1	the verb$' "$cite
$gap
- **REQ-A1.1** Old. $gone
$rec" "$bare_manual"
done
expect "a malformed record on an earlier live copy stays malformed" 1 "$malformed" "$cite
$bad_gap
- **REQ-A1.1** New.
$gap" "$clean_entry"
expect "a record on each of two live copies is malformed" 1 "$malformed" "$cite
$gap
- **REQ-A1.1** New.
$gap" "$clean_entry"
one_req "$tmp/esc-skip" "$cite
- **REQ-A1.2** The old rule SHALL hold.
  **Superseded-by: REQ-A1.9** ${esc}[31m	extra (2026-11-01)" "$clean_entry"
e_out="$("$LENS" "$tmp/esc-skip")"
if [ "$e_out" = "superseded	REQ-A1.2	REQ-A1.9" ]; then ok "a skip line carries only the two ids"; else fail "a skip line carries only the two ids (got: $e_out)"; fi
for t in testing tests retest non-test "manual test"; do
  expect "a [$t] tag is not the [test] tag" 1 "$no_auto" "$cite" "### REQ-A1.1 — Refusal [$t]

A fixture is refused."
done
expect "an upper-case [Test] tag is the [test] tag" 0 "" "$cite" '### REQ-A1.1 — Refusal [Test]

A fixture is refused.'
expect "two stacked trailing notes are read past" 0 "" "$cite" '### REQ-A1.1 — Refusal [test] (a) (b)

A fixture is refused.'

mkdir -p "$tmp/supleak"
{
  header Requirements
  printf '## REQ-A — Rules\n\n- **REQ-A1.1** Old.\n  **Superseded-by: REQ-A1.2** (2026-11-01)\n- **REQ-A1.2** New.\n%s\n' "$cite"
} >"$tmp/supleak/requirements.md"
{
  header "Test Spec"
  printf '## REQ-A — Rules\n\n### REQ-A1.2 — New [manual]\n\nRead.\n'
} >"$tmp/supleak/test-spec.md"
e_out="$("$LENS" "$tmp/supleak" 2>/dev/null)"
assert_has_line "a supersede pointer does not reach the next requirement" "$e_out" '^flag	REQ-A1\.2	'
assert_no_line "the superseded requirement is not judged" "$e_out" '^(flag|open-gap)	REQ-A1\.1	'

one_req "$tmp/twice" "$cite" '### REQ-A1.1 — One [manual]

Read.

### REQ-A1.1 — Two [manual]

Read.'
"$LENS" "$tmp/twice" >"$tmp/twice.out" 2>/dev/null
assert_has_line "repeated tags are named once" "$(cat "$tmp/twice.out")" 'verified as \[manual\]\)$'

"$LENS" "$noreq" >"$tmp/cause.out" 2>&1
assert_has_line "an empty requirements file names its cause" "$(cat "$tmp/cause.out")" 'no live requirement to judge'

for byte in '\0001' '\0010' '\0013' '\0037' '\0177' '\0200' '\0237'; do
  one_req "$tmp/bytes" "$cite
  *(Open gap: code home the$(printf '%b' "$byte")verb; held today by the skill.)*" "$clean_entry"
  "$LENS" "$tmp/bytes" >"$tmp/bytes.out" 2>/dev/null
  if [ "$(cat "$tmp/bytes.out")" = "open-gap	REQ-A1.1	theverb" ]; then
    ok "control byte $byte never reaches the output"
  else
    fail "control byte $byte reached the output, or the record was lost"
  fi
done

expect "a printable high byte passes through" 0 '^open-gap	REQ-A1\.1	the café verb$' "$cite
  *(Open gap: code home the café verb; held today by the skill.)*" "$clean_entry"
expect "an untagged entry is named as untagged" 1 '\(verified as \[untagged\]\)$' "$cite" '### REQ-A1.1 — Refusal

Read.'
expect "different tags are named apart" 1 '\(verified as \[manual\] \[design-level\]\)$' "$cite" '### REQ-A1.1 — One [manual]

Read.

### REQ-A1.1 — Two [design-level]

Read.'
expect "an unspaced [manual+test] entry is an automated check" 0 "" "$cite" '### REQ-A1.1 — Refusal [manual+test]

A fixture is refused.'
for byte in '\0176' '\0240'; do
  one_req "$tmp/bytes" "$cite
  *(Open gap: code home the$(printf '%b' "$byte")verb; held today by the skill.)*" "$clean_entry"
  "$LENS" "$tmp/bytes" >"$tmp/bytes.out" 2>/dev/null
  if [ "$(cat "$tmp/bytes.out")" = "open-gap	REQ-A1.1	the$(printf '%b' "$byte")verb" ]; then
    ok "byte $byte beside the stripped range passes through"
  else
    fail "byte $byte beside the stripped range was lost"
  fi
done
expect "a [manual + test] entry is an automated check" 0 "" "$cite" '### REQ-A1.1 — Refusal [manual + test]

A fixture is refused.'
expect "an open gap with no verification entry is reported" 0 '^open-gap	REQ-A1\.1	the verb$' "$cite
$gap" '### REQ-B1.1 — Other [test]

A fixture is refused.'

one_req "$tmp/full" "$cite
$gap" "$clean_entry"
if [ -w /dev/full ]; then
  "$LENS" "$tmp/full" >/dev/full 2>/dev/null
  assert_exit "an unwritable output refuses" 2 "$?"
fi

# A broken install refuses rather than parsing with a private grammar.
mkdir -p "$tmp/nolib"
cp "$LENS" "$tmp/nolib/"
"$tmp/nolib/enforcement-lens.sh" "$clean" >"$tmp/nolib.out" 2>&1
assert_exit "a missing spec-parse library refuses" 2 "$?"

# Each phrase of the instruction-prose list, alone.
for phrase in "a structural guard covers it" "the skill prose says so" "the skill body says so" \
  "the skill text says so" "the skill's prose says so" "an instruction alone holds it" \
  "the agent remembers the instruction" "agents remember its instruction" \
  "agents remember an instruction" "Instructions alone hold it" "A Structural Guard covers it"; do
  expect "the phrase '$phrase' marks an entry as prose" 1 '^flag	REQ-A1\.1	its automated check reads instruction prose' "$cite" "### REQ-A1.1 — Prose [test]

In this check $phrase."
done
expect "prose under the next group heading does not taint the entry above" 0 "" "$cite" "$clean_entry

## REQ-B — Next group

Every entry here reads skill prose."
expect "a gap with only its code home left as a placeholder is malformed" 1 "$malformed" "$cite
  *(Open gap: code home <intended code home>; held today by the skill.)*" "$clean_entry"
expect "a gap with only its surface left as a placeholder is malformed" 1 "$malformed" "$cite
  *(Open gap: code home the verb; held today by <instruction surface>.)*" "$clean_entry"

one_req "$tmp/crlf-gap" "$cite
$gap" "$clean_entry"
awk '{ printf "%s\r\n", $0 }' "$tmp/crlf-gap/requirements.md" >"$tmp/crlf-gap/new"
mv "$tmp/crlf-gap/new" "$tmp/crlf-gap/requirements.md"
c_out="$("$LENS" "$tmp/crlf-gap")"
assert_has_line "a CRLF open-gap record is well formed" "$c_out" '^open-gap	REQ-A1\.1	the verb$'

one_req "$tmp/nul-req" "$cite" "$clean_entry"
printf '\000\n' >>"$tmp/nul-req/requirements.md"
"$LENS" "$tmp/nul-req" >"$tmp/nul-req.out" 2>&1
assert_exit "a NUL byte in requirements.md refuses" 2 "$?"

"$LENS" "$clean" "$clean" >"$tmp/two.out" 2>&1
assert_exit "two arguments refuse" 2 "$?"
assert_has_line "two arguments print the usage" "$(cat "$tmp/two.out")" 'usage: enforcement-lens\.sh'
"$LENS" "$tmp/absent" >"$tmp/absent.out" 2>&1
assert_has_line "a missing directory is named as the cause" "$(cat "$tmp/absent.out")" 'bundle directory does not exist'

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
