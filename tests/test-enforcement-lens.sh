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
expect "a [test] tag before a trailing note is read" 0 "" "$cite" '### REQ-A1.1 — Refusal [test] (superseded by REQ-A1.9)

A fixture is refused.'
expect "an id after the title dash lends no coverage" 1 '^flag	REQ-A1\.1	no verification entry' "$cite" '### REQ-A1.2 — Carries REQ-A1.1 [test]

A fixture is refused.'
expect "an id in a superseded-by note lends no coverage" 1 '^flag	REQ-A1\.1	no verification entry' "$cite" '### REQ-A1.0 (superseded by REQ-A1.1) / REQ-A1.2 — Old [test]

A fixture is refused.'
expect "one clean automated entry outweighs a prose one" 0 "" "$cite" "### REQ-A1.1 — Prose [test]

A structural guard asserts the skill prose names it.

$clean_entry"
expect "a prose phrase wrapped across lines is still read" 1 '^flag	REQ-A1\.1	its automated check reads instruction prose' "$cite" '### REQ-A1.1 — Prose [test]

A check asserts the skill
  prose names it.'
expect "a prose phrase below an H4 still belongs to its entry" 1 '^flag	REQ-A1\.1	its automated check reads instruction prose' "$cite" '### REQ-A1.1 — Prose [test]

#### Method

A check asserts the skill prose names it.'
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
expect "a gap with no surface is malformed" 1 "$malformed" "$cite
  *(Open gap: code home the verb; held today by .)*" "$clean_entry"
expect "a gap holding the form's placeholders is malformed" 1 "$malformed" "$cite
  *(Open gap: code home <intended code home>; held today by <instruction surface>.)*" "$clean_entry"
expect "an unterminated gap is malformed" 1 "$malformed" "$cite
  *(Open gap: code home the verb; held today by the skill." "$clean_entry"
expect "a second gap on one requirement is malformed" 1 "$malformed" "$cite
$gap
$gap" "$clean_entry"
expect "text after the gap's closer is malformed" 1 "$malformed" "$cite
$gap trailing" "$clean_entry"
expect "a fenced gap is illustration" 1 "$no_auto" "$cite
"'```
'"$gap"'
```' '### REQ-A1.1 — Refusal [manual]

Read.'

expect "a Superseded-by pointer naming no REQ leaves the requirement live" 1 "$no_auto" '  **Superseded-by:** later.' '### REQ-A1.1 — Refusal [manual]

Read.'
expect "a bundle of superseded requirements only refuses" 2 "" '  **Superseded-by: REQ-A1.9** (2026-11-01)' "$clean_entry"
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
expect "a supersede pointer naming no whole REQ leaves the requirement live" 1 "$no_auto" '  **Superseded-by: REQ-A1** (2026-11-01)' '### REQ-A1.1 — Refusal [manual]

Read.'
expect "two gap records on one line are malformed" 1 "$malformed" "$cite
$gap *(Open gap: code home c; held today by d.)*" "$clean_entry"
expect "a record at column 0 is malformed" 1 "$malformed" "$cite
*(Open gap: code home the verb; held today by the skill.)*" "$clean_entry"
expect "a closer inside the code home is malformed" 1 "$malformed" "$cite
  *(Open gap: code home f(x)* y; held today by the skill.)*" "$clean_entry"
expect "a code span quoting the gap form is not a record" 0 "" "$cite ${bt}*(Open gap: code home)*${bt} quoted." "$clean_entry"
manual_entry='### REQ-A1.1 — Refusal [manual]

Read.'
m='**Superseded-by: REQ-A1.9** (2026-11-01)'
# Every place a marker is quoted, described or otherwise not the record.
expect "a supersede pointer in a code span wrapped over lines is quoted" 1 "$no_auto" "  carries ${bt}the form
  $m${bt} on it.
$cite" "$manual_entry"
expect "a supersede pointer on the middle line of a code span is quoted" 1 "$no_auto" "  carries ${bt}the form
  $m
  here${bt} on it.
$cite" "$manual_entry"
expect "a supersede pointer in a two-backtick code span is quoted" 1 "$no_auto" "  carries ${bt}${bt}a ${bt} b. $m ${bt} c${bt}${bt}.
$cite" "$manual_entry"
expect "an escaped backtick opens no code span" 1 "$no_auto" "  an escaped \\${bt} then ${bt}x. $m${bt} on it.
$cite" "$manual_entry"
expect "a supersede pointer in an indented fence is quoted" 1 "$no_auto" "  ${bt}${bt}${bt}
  $m
  ${bt}${bt}${bt}
$cite" "$manual_entry"
expect "a supersede pointer in a comment is not one" 1 "$no_auto" "  <!--
  $m
  -->
$cite" "$manual_entry"
expect "a supersede pointer in a block quote is not one" 1 "$no_auto" "  > $m
$cite" "$manual_entry"
expect "an escaped supersede pointer is not one" 1 "$no_auto" "  \\$m
$cite" "$manual_entry"
expect "a supersede pointer inside a sentence is prose" 1 "$no_auto" "  The ritual writes $m on the old record.
$cite" "$manual_entry"
expect "an undated supersede pointer is not the form" 1 "$no_auto" "  **Superseded-by: REQ-A1.9** on the old record.
$cite" "$manual_entry"
expect "an unbolded supersede pointer is not the form" 1 "$no_auto" "  Superseded-by: REQ-A1.9 (2026-11-01)
$cite" "$manual_entry"
expect "a supersede pointer with no bold closer is not the form" 1 "$no_auto" "  **Superseded-by: REQ-A1.9 (2026-11-01)
$cite" "$manual_entry"
expect "a supersede pointer inside a gap record leaves it a gap" 0 '^open-gap	REQ-A1\.1	the verb$' "$cite
  *(Open gap: code home the verb; held today by the skill. $m.)*" "$manual_entry"
expect "an unpaired backtick elsewhere on the line hides no pointer" 2 "" "  a lone ${bt} tick. $m" "$manual_entry"
expect "a code span ends at a blank line" 2 "" "  a lone ${bt} tick.

  $m ${bt}" "$manual_entry"
expect "a pointer ending a sentence's line is read" 2 "" "  It SHALL NOT push. **Superseded-by: REQ-A1.9**
  (2026-11-01, resumed) and more." "$manual_entry"
expect "a pointer naming several ids and a spec is read" 2 "" "  **Superseded-by: REQ-A1.9, REQ-B1.1 (human-gates)** (2026-11-01)" "$manual_entry"

expect "a gap record in a code span wrapped over lines is quoted" 1 "$no_auto" "$cite ${bt}as in
$gap
  ${bt}" "$manual_entry"
expect "a gap record in a comment is not one" 1 "$no_auto" "$cite
  <!--
$gap
  -->" "$manual_entry"
expect "a second opener inside a wrapped record is malformed" 1 "$malformed" "$cite
  *(Open gap: code home x
  *(Open gap: code home y; held today by z.)*" "$clean_entry"
expect "an opener wrapped over two lines is malformed or read, never ignored" 0 '^open-gap	REQ-A1\.1	the verb$' "$cite
  *(Open
  gap: code home the verb; held today by the skill.)*" "$manual_entry"
expect "a closer inside the surface is malformed" 1 "$malformed" "$cite
  *(Open gap: code home the verb; held today by f(x)* thing.)*" "$clean_entry"
expect "a code span in a record may hold the closer" 0 "^open-gap	REQ-A1\\.1	${bt}f[(]x[)][*]${bt}$" "$cite
  *(Open gap: code home ${bt}f(x)*${bt}; held today by the skill.)*" "$clean_entry"
expect "a record after column-0 text is malformed" 1 "$malformed" "$cite
text *(Open gap: code home the verb; held today by the skill.)*" "$clean_entry"
expect "a record in a paragraph after the bullet is malformed" 1 "$malformed" "$cite

A paragraph.

$gap" "$clean_entry"
expect "white space after a record's closer is no text" 0 '^open-gap	REQ-A1\.1	the verb$' "$cite
$gap  	" "$clean_entry"
expect "a requirement written twice is flagged once" 1 '^flag	REQ-A1\.1	' "$cite
- **REQ-A1.1** The verb SHALL refuse.
$cite" "$manual_entry"
if [ "$(printf '%s\n' "$e_out" | grep -c .)" = 1 ]; then ok "a repeated id prints one line"; else fail "a repeated id prints one line (got: $e_out)"; fi

for dash in - –; do
  expect "an id after a '$dash' title dash lends no coverage" 1 '^flag	REQ-A1\.1	no verification entry' "$cite" "### REQ-A1.2 $dash Carries REQ-A1.1 [test]

A fixture is refused."
done

one_req "$tmp/closed" "$cite
$gap" "$clean_entry"
"$LENS" "$tmp/closed" >&- 2>/dev/null
assert_exit "a closed output refuses" 2 "$?"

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
assert_no_line "the superseded requirement is not judged" "$e_out" 'REQ-A1\.1	'

one_req "$tmp/twice" "$cite" '### REQ-A1.1 — One [manual]

Read.

### REQ-A1.1 — Two [manual]

Read.'
"$LENS" "$tmp/twice" >"$tmp/twice.out" 2>/dev/null
assert_has_line "repeated tags are named once" "$(cat "$tmp/twice.out")" 'verified as \[manual\]\)$'

"$LENS" "$noreq" >"$tmp/cause.out" 2>&1
assert_has_line "an empty requirements file names its cause" "$(cat "$tmp/cause.out")" 'no live requirement to judge'

for byte in '\0001' '\0037' '\0177' '\0200'; do
  one_req "$tmp/bytes" "$cite
  *(Open gap: code home the$(printf '%b' "$byte")verb; held today by the skill.)*" "$clean_entry"
  "$LENS" "$tmp/bytes" >"$tmp/bytes.out" 2>/dev/null
  if [ "$(cat "$tmp/bytes.out")" = "open-gap	REQ-A1.1	theverb" ]; then
    ok "control byte $byte never reaches the output"
  else
    fail "control byte $byte reached the output, or the record was lost"
  fi
done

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
  "the agent remembers the instruction"; do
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
