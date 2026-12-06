#!/bin/bash
# Tests for the doctrine rule files (core-rewrite REQ-A1.1, REQ-A1.7, D-33):
# scripts/rule-block.sh (the rule-file parser), the rule-doc form of
# scripts/enforcement-lens.sh, scripts/check-rule-blocks.sh (a doc that gains a
# rule its rule file does not list fails), scripts/doctrine-digest.sh (the
# installed version and a digest per doctrine doc), and the doctrine-changed
# event scripts/mc-panel.sh install raises on a planwright update.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-rule-blocks.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
PARSER="$repo_root/scripts/rule-block.sh"
LENS="$repo_root/scripts/enforcement-lens.sh"
CHECK="$repo_root/scripts/check-rule-blocks.sh"
DIGEST="$repo_root/scripts/doctrine-digest.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }
assert_exit() {
  if [ "$2" -eq "$3" ]; then ok "$1"; else fail "$1 (expected exit $2, got $3)"; fi
}
assert_has_line() {
  if printf '%s\n' "$2" | grep -qE -- "$3"; then ok "$1"; else fail "$1 (no line matching '$3' in: $2)"; fi
}
assert_no_line() {
  if printf '%s\n' "$2" | grep -qE -- "$3"; then fail "$1 (unexpected line matching '$3' in: $2)"; else ok "$1"; fi
}

for s in "$PARSER" "$LENS" "$CHECK" "$DIGEST"; do
  if [ ! -f "$s" ]; then
    echo "FAIL: missing $s" >&2
    exit 1
  fi
done

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-rule-blocks.XXXXXX") || exit 1
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
  echo "FAIL: mktemp -d produced no usable directory" >&2
  exit 1
fi
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1
tab=$(printf '\t')

# A fixture root: a code home and a fixture that names it, so a test arm can
# resolve, and a doctrine directory for the rule docs.
root="$tmp/root"
mkdir -p "$root/scripts" "$root/tests" "$root/doctrine"
printf '#!/bin/sh\nexit 1\n' >"$root/scripts/refuse-thing.sh"
printf '#!/bin/sh\n# drives scripts/refuse-thing.sh and expects it to refuse\n' >"$root/tests/test-refuse-thing.sh"
printf '#!/bin/sh\n# names nothing it drives\n' >"$root/tests/test-unrelated.sh"

fence='```'

# write_doc <path>: a rule doc from stdin, and the rule file beside it
# (<name>.rules) from the BLOCK variable; an empty BLOCK leaves no rule file.
write_doc() {
  cat >"$1"
  rm -f "${1%.md}.rules"
  if [ -n "${BLOCK:-}" ]; then
    printf '# Each rule of this doc and its code home or open gap.\n\n%s\n' "$BLOCK" >"${1%.md}.rules"
  fi
}

clean_body() {
  cat <<'EOF'
# Fixture Rules

How a fixture behaves.

## Refusing things

The fixture SHALL refuse a thing.

## Gapped rule

The fixture SHALL wave politely.

## Background

Where these rules came from.

| Act | Kind |
| --- | --- |
| Pushing a thing | Human gate |
| Merging `a\|b` | Policy |

```text
## Not a heading
| Not | a row |
```
EOF
}

# shellcheck disable=SC2016 # backticks are block text, not expansions
clean_block='rule: refuse-thing
at: Refusing things
checks: a call that does the thing is refused
test: scripts/refuse-thing.sh
fixture: tests/test-refuse-thing.sh

rule: wave
at: Gapped rule
checks: whether the fixture waved can be read from its output
gap: *(Open gap: code home `scripts/wave-check.sh`; held today by this section.)*

exempt: Background
why: history, no rule

rule: push-thing
at: Pushing a thing
checks: a push of a thing is refused
test: scripts/refuse-thing.sh
fixture: tests/test-refuse-thing.sh

rule: merge-ab
at: Merging `a\|b`
checks: a merge of a or b is refused
gap: *(Open gap: code home a merge verb; held today by this row.)*'

# --- The parser ------------------------------------------------------------

BLOCK=$clean_block write_doc "$root/doctrine/clean.md" < <(clean_body)

out=$(/bin/sh "$PARSER" units "$root/doctrine/clean.md")
rc=$?
assert_exit "units: a well-formed doc lists its units" 0 "$rc"
want="unit${tab}heading${tab}Refusing things
unit${tab}heading${tab}Gapped rule
unit${tab}heading${tab}Background
unit${tab}row${tab}Pushing a thing
unit${tab}row${tab}Merging \`a\\|b\`"
if [ "$out" = "$want" ]; then
  ok "units: every heading and table body row, in order, outside fences"
else
  fail "units: got '$out', want '$want'"
fi

out=$(/bin/sh "$PARSER" entries "$root/doctrine/clean.rules")
rc=$?
assert_exit "entries: a well-formed rule file parses" 0 "$rc"
assert_has_line "entries: a test arm carries its code home and fixture" "$out" \
  "^rule${tab}refuse-thing${tab}Refusing things${tab}test${tab}scripts/refuse-thing.sh${tab}tests/test-refuse-thing.sh${tab}a call that does the thing is refused\$"
assert_has_line "entries: a gap arm carries its intended code home and holder" "$out" \
  "^rule${tab}wave${tab}Gapped rule${tab}gap${tab}\`scripts/wave-check.sh\`${tab}this section${tab}whether"
assert_has_line "entries: an exempt record carries its reason" "$out" \
  "^exempt${tab}Background${tab}history, no rule\$"
if [ "$(printf '%s\n' "$out" | grep -c .)" = 5 ]; then
  ok "entries: a comment line is no record"
else
  fail "entries: got '$out'"
fi

# A comment line inside a record neither ends it nor joins it.
printf 'rule: c\nat: Refusing things\n# a note on the rule\nchecks: x\ngap: *(Open gap: code home x; held today by y.)*\n' \
  >"$root/doctrine/commented.rules"
out=$(/bin/sh "$PARSER" entries "$root/doctrine/commented.rules")
assert_exit "entries: a comment inside a record parses" 0 $?
assert_has_line "entries: the record around a comment stays whole" "$out" "^rule${tab}c${tab}Refusing things${tab}gap${tab}x${tab}y${tab}x\$"

refuses() { # refuses <verb> <file> <label> <stderr-ERE>: the parser refuses the file
  rf_err=$(/bin/sh "$PARSER" "$1" "$2" 2>&1 >/dev/null)
  rf_rc=$?
  assert_exit "$1 refuses: $3" 2 "$rf_rc"
  assert_has_line "$1 refuses: $3, naming why" "$rf_err" "$4"
}
bad_rules() { # bad_rules <label> <stderr-ERE>: the rule file from stdin is refused
  cat >"$root/doctrine/bad.rules"
  refuses entries "$root/doctrine/bad.rules" "$1" "$2"
}

printf '# only a comment\n\n' | bad_rules "a rule file with no record" "holds no record"

printf '%s\ncolour: blue\n' "$clean_block" | bad_rules "an unknown key" "unknown key 'colour'"

printf '%splanwright-rules\n%s\n%s\n' "$fence" "$clean_block" "$fence" \
  | bad_rules "a markdown fence (the file is records, not a doc)" "not a key: value line"

printf 'rule: no-at\nchecks: x\ntest: scripts/refuse-thing.sh\nfixture: tests/test-refuse-thing.sh\n' \
  | bad_rules "a rule with no at" "rule no-at has no at"

printf 'rule: both\nat: Refusing things\nchecks: x\ntest: scripts/refuse-thing.sh\nfixture: tests/test-refuse-thing.sh\ngap: *(Open gap: code home x; held today by y.)*\n' \
  | bad_rules "a rule with both a test and a gap" "rule both has both a test and a gap"

printf 'rule: neither\nat: Refusing things\nchecks: x\n' \
  | bad_rules "a rule with neither a test nor a gap" "rule neither has neither a test nor a gap"

printf 'rule: half\nat: Refusing things\nchecks: x\ntest: scripts/refuse-thing.sh\n' \
  | bad_rules "a test arm with no fixture" "rule half's test has no fixture"

printf 'rule: dup\nat: Refusing things\nchecks: x\ntest: scripts/refuse-thing.sh\nfixture: tests/test-refuse-thing.sh\n\nrule: dup\nat: Gapped rule\nchecks: y\ngap: *(Open gap: code home x; held today by y.)*\n' \
  | bad_rules "a duplicate rule id" "rule id dup appears twice"

printf 'rule: Not_An_Id\nat: Refusing things\nchecks: x\ngap: *(Open gap: code home x; held today by y.)*\n' \
  | bad_rules "a rule id outside the grammar" "rule id .* is outside"

printf 'rule: repeat\nat: Refusing things\nat: Gapped rule\nchecks: x\ngap: *(Open gap: code home x; held today by y.)*\n' \
  | bad_rules "a key given twice in one record" "key 'at' given twice"

printf 'rule: x\0y\n' | bad_rules "a NUL byte" "NUL"

{
  clean_body
  printf '\n## Refusing things\n\nAgain.\n'
} >"$root/doctrine/bad.md"
refuses units "$root/doctrine/bad.md" "two units with the same text" "two units read 'Refusing things'"

{
  clean_body
  printf '\n%stext\nnever closed\n' "$fence"
} >"$root/doctrine/bad.md"
refuses units "$root/doctrine/bad.md" "a code fence left open" "code fence left open at line [0-9]+"

printf '# T\n\n## A\x00B\n' >"$root/doctrine/bad.md"
refuses units "$root/doctrine/bad.md" "a NUL byte in the doc" "NUL"

# Doc and rule-file text in a refusal reaches the terminal with no control byte.
csi=$(printf '\233')
printf '# T\n\n## A\233[31mB\n\n## A\233[31mB\n' >"$root/doctrine/bad.md"
rf_err=$(/bin/sh "$PARSER" units "$root/doctrine/bad.md" 2>&1 >/dev/null)
assert_exit "units refuses two units whose text holds a C1 control byte" 2 $?
case $rf_err in
  *"$csi"*) fail "units: the refusal carries the doc's C1 byte raw" ;;
  *"two units read 'A[31mB'"*) ok "units: the refusal names the unit with its control bytes stripped" ;;
  *) fail "units: the refusal reads '$rf_err'" ;;
esac
printf 'rule: x\233[31m\nat: A\nchecks: x\ngap: *(Open gap: code home x; held today by y.)*\n' >"$root/doctrine/bad.rules"
rf_err=$(/bin/sh "$PARSER" entries "$root/doctrine/bad.rules" 2>&1 >/dev/null)
assert_exit "entries refuses a rule id holding a C1 control byte" 2 $?
case $rf_err in
  *"$csi"*) fail "entries: the refusal carries the rule file's C1 byte raw" ;;
  *"rule id 'x[31m' is outside"*) ok "entries: the refusal names the id with its control bytes stripped" ;;
  *) fail "entries: the refusal reads '$rf_err'" ;;
esac

# A code fence ends a table: a pipe line after it starts a new one, so it is
# no body row.
printf '# T\n\n## H\n\n| A | B |\n| --- | --- |\n| r1 | x |\n%stext\nx\n%s\n| b | c |\n' "$fence" "$fence" >"$root/doctrine/fenced.md"
out=$(/bin/sh "$PARSER" units "$root/doctrine/fenced.md")
if [ "$out" = "unit${tab}heading${tab}H
unit${tab}row${tab}r1" ]; then
  ok "units: a fence ends the table before it"
else
  fail "units: a pipe line after a fence read as a body row: '$out'"
fi

# A key with an empty value reaches the record's own checks, never refusing
# the file as a line outside the grammar.
printf 'rule: e\nat: A\nchecks: x\ngap:\n' >"$root/doctrine/empty-gap.rules"
out=$(/bin/sh "$PARSER" entries "$root/doctrine/empty-gap.rules" 2>"$tmp/err")
assert_exit "entries: an empty gap parses" 0 $?
assert_has_line "entries: an empty gap reads as malformed" "$out" "^rule${tab}e${tab}A${tab}malformed${tab}"
printf 'rule: e\nat:\nchecks: x\ngap: *(Open gap: code home x; held today by y.)*\n' >"$root/doctrine/empty-gap.rules"
refuses entries "$root/doctrine/empty-gap.rules" "an empty at" "rule e has no at"

# A unit's text is a field of a tab-separated line, so a tab in it is refused
# rather than splitting the unit.
printf '# T\n\n## A\tB\n' >"$root/doctrine/bad.md"
refuses units "$root/doctrine/bad.md" "a unit holding a tab" "unit .* holds a tab or control byte"

/bin/sh "$PARSER" entries "$root/doctrine/absent.rules" >"$tmp/out" 2>"$tmp/err"
assert_exit "entries refuses a missing rule file" 2 $?
/bin/sh "$PARSER" >"$tmp/out" 2>"$tmp/err"
assert_exit "the parser refuses no verb" 2 $?
/bin/sh "$PARSER" frobnicate "$root/doctrine/clean.md" >"$tmp/out" 2>"$tmp/err"
assert_exit "the parser refuses an unknown verb" 2 $?

# --- The lens's rule-doc form ----------------------------------------------

out=$(/bin/sh "$LENS" --doc "$root/doctrine/clean.md" 2>"$tmp/err")
rc=$?
assert_exit "lens --doc: a doc whose every rule has its test or gap passes" 0 "$rc"
assert_has_line "lens --doc: an open gap is listed, not flagged" "$out" "^open-gap${tab}wave${tab}\`scripts/wave-check.sh\`\$"
assert_no_line "lens --doc: nothing is flagged" "$out" "^flag"

# An instruction-only rule with no block entry draws the flag.
{
  clean_body
  printf '\n## Remembered rule\n\nThe agent SHALL remember to tidy up.\n'
} | BLOCK=$clean_block write_doc "$root/doctrine/dirty.md"
out=$(/bin/sh "$LENS" --doc "$root/doctrine/dirty.md" 2>"$tmp/err")
rc=$?
assert_exit "lens --doc: a rule with no block entry exits 1" 1 "$rc"
assert_has_line "lens --doc: the instruction-only rule is flagged by its heading" "$out" \
  "^flag${tab}Remembered rule${tab}no rule-block entry"
assert_no_line "lens --doc: the listed rules stay unflagged" "$out" "^flag${tab}(refuse-thing|Refusing things)"

# A doc with no rule file beside it flags every unit.
BLOCK='' write_doc "$root/doctrine/noblock.md" < <(clean_body)
out=$(/bin/sh "$LENS" --doc "$root/doctrine/noblock.md" 2>"$tmp/err")
rc=$?
assert_exit "lens --doc: a doc with no rule file exits 1" 1 "$rc"
assert_has_line "lens --doc: with no rule file every rule is flagged" "$out" "^flag${tab}Pushing a thing${tab}no rule-block entry"

lens_flags() { # lens_flags <label> <block> <flag-ERE>
  BLOCK=$2 write_doc "$root/doctrine/case.md" < <(clean_body)
  lf_out=$(/bin/sh "$LENS" --doc "$root/doctrine/case.md" 2>"$tmp/err")
  lf_rc=$?
  assert_exit "lens --doc flags: $1" 1 "$lf_rc"
  assert_has_line "lens --doc flags: $1, with its reason" "$lf_out" "$3"
}

# shellcheck disable=SC2016 # backticks are block text, not expansions
rest='exempt: Gapped rule
why: x

exempt: Background
why: x

exempt: Pushing a thing
why: x

exempt: Merging `a\|b`
why: x'

lens_flags "a malformed open gap" "rule: r
at: Refusing things
checks: x
gap: *(Open gap: the skill says so.)*

$rest" "^flag${tab}r${tab}malformed open-gap record"

lens_flags "a code home that does not exist" "rule: r
at: Refusing things
checks: x
test: scripts/missing.sh
fixture: tests/test-refuse-thing.sh

$rest" "^flag${tab}r${tab}its code home scripts/missing.sh does not exist"

lens_flags "a fixture that does not exist" "rule: r
at: Refusing things
checks: x
test: scripts/refuse-thing.sh
fixture: tests/test-missing.sh

$rest" "^flag${tab}r${tab}its fixture tests/test-missing.sh does not exist"

lens_flags "a fixture that never names its code home" "rule: r
at: Refusing things
checks: x
test: scripts/refuse-thing.sh
fixture: tests/test-unrelated.sh

$rest" "^flag${tab}r${tab}its fixture tests/test-unrelated.sh never names refuse-thing.sh"

lens_flags "an instruction named as the code home" "rule: r
at: Refusing things
checks: x
test: doctrine/clean.md
fixture: tests/test-refuse-thing.sh

$rest" "^flag${tab}r${tab}an instruction is not a code home"

lens_flags "a path that climbs out of the root" "rule: r
at: Refusing things
checks: x
test: ../outside.sh
fixture: tests/test-refuse-thing.sh

$rest" "^flag${tab}r${tab}its code home \\.\\./outside\\.sh is not a relative path inside the root"

lens_flags "an entry naming no unit of the doc" "rule: r
at: Refusing things
checks: x
test: scripts/refuse-thing.sh
fixture: tests/test-refuse-thing.sh

rule: stale
at: A section that was removed
checks: x
gap: *(Open gap: code home x; held today by y.)*

$rest" "^flag${tab}stale${tab}its at names no heading or table row"

lens_flags "a unit both exempt and listed" "rule: r
at: Refusing things
checks: x
test: scripts/refuse-thing.sh
fixture: tests/test-refuse-thing.sh

exempt: Refusing things
why: x

$rest" "^flag${tab}Refusing things${tab}both exempt and listed"

# A test arm stays inside the root once links resolve: a linked file, or a
# path through a linked directory, can point anywhere.
printf '#!/bin/sh\nexit 1\n' >"$tmp/outside.sh"
ln -s "$tmp/outside.sh" "$root/scripts/escape.sh"
printf '#!/bin/sh\n# drives scripts/escape.sh\n' >"$root/tests/test-escape.sh"
lens_flags "a code home that is a symbolic link" "rule: r
at: Refusing things
checks: x
test: scripts/escape.sh
fixture: tests/test-escape.sh

$rest" "^flag${tab}r${tab}its code home scripts/escape\\.sh is a symbolic link"
mkdir -p "$tmp/elsewhere"
printf '#!/bin/sh\nexit 1\n' >"$tmp/elsewhere/thing.sh"
ln -s "$tmp/elsewhere" "$root/linked"
printf '#!/bin/sh\n# drives linked/thing.sh\n' >"$root/tests/test-linked.sh"
lens_flags "a code home through a linked directory outside the root" "rule: r
at: Refusing things
checks: x
test: linked/thing.sh
fixture: tests/test-linked.sh

$rest" "^flag${tab}r${tab}its code home linked/thing\\.sh resolves outside the root"
rm "$root/scripts/escape.sh" "$root/linked" "$root/tests/test-escape.sh" "$root/tests/test-linked.sh"

# An at is matched as written: a backslash in it is no escape sequence.
printf '# Escapes\n\n## Split a\\nb\n\nx\n\n## Kept c\\\\d\n\ny\n' >"$root/doctrine/escapes.md"
printf '%s\n' 'rule: split' 'at: Split a\nb' 'checks: x' 'test: scripts/refuse-thing.sh' \
  'fixture: tests/test-refuse-thing.sh' '' 'exempt: Kept c\\d' 'why: x' >"$root/doctrine/escapes.rules"
out=$(/bin/sh "$LENS" --doc "$root/doctrine/escapes.md" 2>"$tmp/err")
assert_exit "lens --doc: an at holding a backslash matches its unit" 0 $?
assert_no_line "lens --doc: no at with a backslash is flagged" "$out" "^flag"

lens_flags "a fixture that is its own code home" "rule: r
at: Refusing things
checks: x
test: scripts/refuse-thing.sh
fixture: scripts/refuse-thing.sh

$rest" "^flag${tab}r${tab}its fixture is its code home"
assert_no_line "lens --doc: the code home is not labelled a fixture" "$lf_out" "its fixture scripts/refuse-thing\\.sh"

# The join that finds unlisted units fails closed: an awk failure there
# refuses rather than dropping its flags.
mkdir -p "$tmp/shim"
real_awk=$(command -v awk)
printf '#!/bin/sh\ncase "$*" in *ENTRIES_UNITS*) exit 2 ;; esac\nexec %s "$@"\n' "$real_awk" >"$tmp/shim/awk"
chmod +x "$tmp/shim/awk"
out=$(PATH="$tmp/shim:$PATH" /bin/sh "$LENS" --doc "$root/doctrine/dirty.md" 2>"$tmp/err")
assert_exit "lens --doc refuses when its join fails" 2 $?
rm -r "$tmp/shim"

BLOCK="$clean_block
bogus: 1" write_doc "$root/doctrine/case.md" < <(clean_body)
out=$(/bin/sh "$LENS" --doc "$root/doctrine/case.md" 2>"$tmp/err")
assert_exit "lens --doc refuses a rule file it cannot parse (never a vacuous pass)" 2 $?

printf '# Title only\n\nNo rules here.\n' >"$root/doctrine/empty.md"
out=$(/bin/sh "$LENS" --doc "$root/doctrine/empty.md" 2>"$tmp/err")
assert_exit "lens --doc refuses a doc with no rule to judge" 2 $?

out=$(/bin/sh "$LENS" --doc 2>"$tmp/err")
assert_exit "lens --doc with no doc is a usage error" 2 $?

clean_body >"$root/doctrine/plain.txt"
out=$(/bin/sh "$LENS" --doc "$root/doctrine/plain.txt" 2>"$tmp/err")
assert_exit "lens --doc refuses a doc that is no .md file" 2 $?
assert_has_line "the refusal names the .md form" "$(cat "$tmp/err")" "a rule doc is a \\.md file"

# A rule file the parser cannot read refuses, never reading as one that lists
# nothing.
BLOCK='' write_doc "$root/doctrine/odd.md" < <(clean_body)
mkdir "$root/doctrine/odd.rules"
out=$(/bin/sh "$LENS" --doc "$root/doctrine/odd.md" 2>"$tmp/err")
assert_exit "lens --doc refuses a rule file that is a directory" 2 $?
rmdir "$root/doctrine/odd.rules"
ln -s "$tmp/no-such.rules" "$root/doctrine/odd.rules"
out=$(/bin/sh "$LENS" --doc "$root/doctrine/odd.md" 2>"$tmp/err")
assert_exit "lens --doc refuses a rule file that is a dangling link" 2 $?
assert_has_line "the dangling link is refused as a link" "$(cat "$tmp/err")" "^enforcement-lens: the doc's rule file is a symbolic link"
rm "$root/doctrine/odd.rules"
# A link to a whole rule file is refused too: its target can sit outside the
# doctrine directory and supply the doc's exemptions from there.
printf '# Each rule of this doc and its code home or open gap.\n\n%s\n' "$clean_block" >"$tmp/outside.rules"
ln -s "$tmp/outside.rules" "$root/doctrine/odd.rules"
out=$(/bin/sh "$LENS" --doc "$root/doctrine/odd.md" 2>"$tmp/err")
assert_exit "lens --doc refuses a rule file that is a link to a whole one" 2 $?
assert_has_line "the refusal names the link" "$(cat "$tmp/err")" "^enforcement-lens: the doc's rule file is a symbolic link"
if [ -z "$out" ]; then ok "and judges nothing from the link's target"; else fail "a linked rule file printed '$out'"; fi
rm "$root/doctrine/odd.rules" "$tmp/outside.rules"

# An empty --root is a mistake in the caller, never a request for the default.
out=$(/bin/sh "$LENS" --doc "$root/doctrine/clean.md" --root "" 2>"$tmp/err")
assert_exit "lens --doc refuses an empty --root" 2 $?
assert_has_line "the refusal names --root" "$(cat "$tmp/err")" "^enforcement-lens: --root needs a directory\$"

out=$(/bin/sh "$LENS" "$tmp/no-such-bundle" 2>"$tmp/err")
assert_exit "the bundle form is unchanged: a missing bundle refuses" 2 $?
assert_has_line "the bundle form's refusal text is unchanged" "$(cat "$tmp/err")" "^enforcement-lens: the bundle directory does not exist\$"

# --- The check over the operator-facing docs --------------------------------

out=$(/bin/sh "$CHECK" 2>&1)
rc=$?
assert_exit "check-rule-blocks passes on this checkout" 0 "$rc"
for d in interaction-style tower-comms human-gates; do
  assert_has_line "check-rule-blocks judges $d" "$out" "^ok $d\$"
  if [ -f "$repo_root/doctrine/$d.rules" ]; then
    ok "$d's rules live in the rule file beside it"
  else
    fail "no doctrine/$d.rules"
  fi
  if grep -q '^```[[:space:]]*planwright-rules' "$repo_root/doctrine/$d.md"; then
    fail "$d.md still carries a rule block a session reads at start"
  else
    ok "$d.md carries no rule block of its own"
  fi
done

# A copy of the doctrine where one doc gains a rule its rule file does not
# list; code homes still resolve against this checkout.
copy="$tmp/copy"
mkdir -p "$copy"
cp "$repo_root"/doctrine/*.md "$repo_root"/doctrine/*.rules "$copy/"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "check-rule-blocks passes on an unchanged copy" 0 $?

printf '\n## Brand new rule\n\nThe tower SHALL hum.\n' >>"$copy/tower-comms.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
rc=$?
assert_exit "check-rule-blocks fails when a doc gains a rule its rule file does not list" 1 "$rc"
assert_has_line "the failure names the doc and the new rule" "$out" "tower-comms.*Brand new rule"
cp "$repo_root/doctrine/tower-comms.md" "$copy/tower-comms.md"

awk '/^\| Flipping under `unit-owner`/ { print; print "| Deleting a tag | Human gate | Irreversible arm |"; next } { print }' \
  "$repo_root/doctrine/human-gates.md" >"$copy/human-gates.md"
grep -q 'Deleting a tag' "$copy/human-gates.md" \
  || fail "the fixture row was not inserted: the human-gates row it follows was renamed; key the awk on a row that exists"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
rc=$?
assert_exit "check-rule-blocks fails when the gate list gains a row its rule file does not list" 1 "$rc"
assert_has_line "the failure names the new row" "$out" "human-gates.*Deleting a tag"
cp "$repo_root/doctrine/human-gates.md" "$copy/human-gates.md"

rm "$copy/human-gates.rules"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
rc=$?
assert_exit "check-rule-blocks fails when a required doc loses its rule file" 1 "$rc"
assert_has_line "the failure names the doc with no rule file" "$out" "^human-gates: no rule file"
assert_no_line "a doc with no rule file is not also flagged unit by unit" "$out" "^human-gates: flag"
cp "$repo_root/doctrine/human-gates.rules" "$copy/human-gates.rules"

# A block written back into a doc is the start-load the rule file exists to
# keep out, so it fails even when the rule file is whole.
{
  cat "$repo_root/doctrine/tower-comms.md"
  printf '\n%splanwright-rules\n' "$fence"
  grep -v '^#' "$repo_root/doctrine/tower-comms.rules"
  printf '%s\n' "$fence"
} >"$copy/tower-comms.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
rc=$?
assert_exit "check-rule-blocks fails when a doc carries its rules inside it" 1 "$rc"
assert_has_line "the failure points at the rule file" "$out" "^tower-comms: .*tower-comms\\.rules"
assert_no_line "a doc with a finding is not also reported ok" "$out" "^ok tower-comms\$"
cp "$repo_root/doctrine/tower-comms.md" "$copy/tower-comms.md"

# Any other doc may carry a rule file, and is judged when it does.
printf '# Extra\n\n## Hum quietly\n\nThe tower SHALL hum quietly.\n' >"$copy/extra.md"
printf 'exempt: Hum quietly\nwhy: x\n' >"$copy/extra.rules"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "an optional doc with a whole rule file passes" 0 $?
assert_has_line "an optional doc with a rule file is judged" "$out" "^ok extra\$"
printf '\n## Hum loudly\n\nNever.\n' >>"$copy/extra.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "an optional doc that gains an unlisted rule fails" 1 $?
assert_has_line "the optional doc's failure names the rule" "$out" "^extra: .*Hum loudly"
rm "$copy/extra.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "a rule file whose doc is gone fails" 1 $?
assert_has_line "the orphan rule file is named" "$out" "^extra: .*no doc"
rm "$copy/extra.rules"

# A block is start-loaded words in any doc, one with no rule file included.
printf '# Bare\n\n## Hum barely\n\nx\n\n%splanwright-rules\nexempt: Hum barely\nwhy: x\n%s\n' "$fence" "$fence" >"$copy/bare.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "a doc with no rule file that carries a rule block fails" 1 $?
assert_has_line "the doc carrying the block is named" "$out" "^bare: the doc carries a planwright-rules block"
# Only an opened fence is a block: a line that names it, or an indented
# example the shared lexer reads as content, is not.
printf '# Bare\n\n## Hum barely\n\nplanwright-rules blocks once lived in the doc:\n\n    %splanwright-rules\n    exempt: Hum barely\n    %s\n' "$fence" "$fence" >"$copy/bare.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "a doc that names the block or indents an example of one passes" 0 $?
# The lexer's state decides: the name inside another fence is that fence's
# text, and a block opened after a closed fence counts, on the last line too.
printf '# Bare\n\n## Hum barely\n\n%stext\nplanwright-rules\nexempt: Hum barely\n%s\n' "$fence" "$fence" >"$copy/bare.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "a doc that names the block inside another fence passes" 0 $?
printf '# Bare\n\n## Hum barely\n\n%stext\nx\n%s\n\n%splanwright-rules\n' "$fence" "$fence" "$fence" >"$copy/bare.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "a doc whose last line opens a rule block after a closed fence fails" 1 $?
assert_has_line "the doc opening the block on its last line is named" "$out" "^bare: the doc carries a planwright-rules block"
chmod 000 "$copy/bare.md"
if [ -r "$copy/bare.md" ]; then
  echo "skip: a doc that cannot be read (the mode does not deny access here)"
else
  out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
  assert_exit "a doc that cannot be read for a block fails" 1 $?
  assert_has_line "the unreadable doc is named" "$out" "^bare: the doc cannot be read for a planwright-rules block\$"
fi
chmod 600 "$copy/bare.md"
rm "$copy/bare.md"

# A rule file that is no regular file is a finding, never skipped: skipping it
# would leave its doc unjudged.
printf '# Extra\n\n## Hum quietly\n\nx\n' >"$copy/extra.md"
mkdir "$copy/extra.rules"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "an optional doc whose rule file is a directory fails" 1 $?
assert_has_line "the directory is named as no regular file" "$out" "^extra: extra\\.rules is not a regular file\$"
rmdir "$copy/extra.rules"
rm "$copy/extra.md"
ln -s "$tmp/no-such.rules" "$copy/orphan.rules"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "a rule file that is a dangling link fails" 1 $?
assert_has_line "the dangling link is named as no regular file" "$out" "^orphan: orphan\\.rules is not a regular file\$"
rm "$copy/orphan.rules"
printf '# Extra\n\n## Hum quietly\n\nx\n' >"$copy/extra.md"
printf 'exempt: Hum quietly\nwhy: x\n' >"$tmp/outside-extra.rules"
ln -s "$tmp/outside-extra.rules" "$copy/extra.rules"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "an optional doc whose rule file is a link to a whole one fails" 1 $?
assert_has_line "the linked rule file is named" "$out" "^extra: .*rule file is a symbolic link"
assert_no_line "a doc with a linked rule file is not reported ok" "$out" "^ok extra\$"
rm "$copy/extra.rules" "$copy/extra.md" "$tmp/outside-extra.rules"
mv "$copy/human-gates.rules" "$copy/human-gates.rules.kept"
mkdir "$copy/human-gates.rules"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "a required doc whose rule file is a directory fails" 1 $?
assert_has_line "the required doc's directory is named as no regular file" "$out" "^human-gates: human-gates\\.rules is not a regular file\$"
assert_no_line "and is not also reported as having no rule file" "$out" "^human-gates: no rule file"
rmdir "$copy/human-gates.rules"
mv "$copy/human-gates.rules.kept" "$copy/human-gates.rules"

# A rule-file name outside the id grammar is named and judged no further: it
# never reaches a command line or a sed program, and is never split in two.
printf '# Odd\n\n## Hum oddly\n\nx\n' >"$copy/odd|e.md"
printf 'exempt: Hum elsewhere\nwhy: x\n' >"$copy/odd|e.rules"
printf 'exempt: x\nwhy: x\n' >"$copy/two words.rules"
printf 'exempt: x\nwhy: x\n' >"$copy/bell$(printf '\007').rules"
# A newline in a printed name would open a line of its own, an ok line too.
split_rules="$copy/yy
ok human-gates.rules"
split_doc="$copy/zz
ok tower-comms
x.md"
printf 'exempt: x\nwhy: x\n' >"$split_rules"
printf '# B\n\n## H\n\n%splanwright-rules\nexempt: H\nwhy: x\n%s\n' "$fence" "$fence" >"$split_doc"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "a rule file named outside the grammar fails" 1 $?
assert_has_line "a rule-file name holding a newline is named on one line" "$out" "^yyok human-gates\\.rules: .*outside the grammar"
assert_has_line "a doc name holding a newline is named on one line" "$out" "^zzok tower-commsx: the doc carries a planwright-rules block"
if [ "$(printf '%s\n' "$out" | grep -c '^ok tower-comms$')" = 1 ]; then
  ok "a file name forges no ok line"
else
  fail "a file name forged an ok line in: $out"
fi
rm "$split_rules" "$split_doc"
assert_has_line "the odd name is named as outside the grammar" "$out" "^odd\\|e\\.rules: .*outside the grammar"
assert_has_line "a name with a space is named whole" "$out" "^two words\\.rules: .*outside the grammar"
assert_no_line "a name with a space is never split" "$out" "^(two|words): "
assert_no_line "the odd name reaches no sed program" "$out" "sed|unknown option"
case $out in
  *"$(printf '\007')"*) fail "a control byte in a rule-file name reaches the output" ;;
  *) ok "a rule-file name is printed with its control bytes stripped" ;;
esac
rm "$copy/odd|e.md" "$copy/odd|e.rules" "$copy/two words.rules" "$copy/bell$(printf '\007').rules"

# Doc text in a refusal the check passes on reaches its output stripped.
printf '# Loud\n\n## A\233[31mB\n\n## A\233[31mB\n' >"$copy/loud.md"
printf 'exempt: x\nwhy: x\n' >"$copy/loud.rules"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "a doc the lens cannot read fails the check" 1 $?
case $out in
  *"$csi"*) fail "the check passes a doc's C1 byte through raw" ;;
  *"two units read 'A[31mB'"*) ok "the check's output carries the refusal with its control bytes stripped" ;;
  *) fail "the check's output reads '$out'" ;;
esac
rm "$copy/loud.md" "$copy/loud.rules"

# The directory is the caller's value, so a missing one is named stripped.
out=$(/bin/sh "$CHECK" --doctrine-dir "$tmp/no$(printf '\033')[31m${csi}
dir" 2>&1)
assert_exit "check-rule-blocks refuses a doctrine directory that is missing" 2 $?
case $out in
  *"$(printf '\033')"* | *"$csi"*) fail "the missing directory's control bytes reach the output" ;;
  "check-rule-blocks: no doctrine directory at $tmp/no[31mdir") ok "the missing directory is named on one line, its control bytes stripped" ;;
  *) fail "the missing-directory refusal reads '$out'" ;;
esac

rm "$copy/interaction-style.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "check-rule-blocks fails when a required doc is gone" 1 $?
assert_has_line "the gone doc is named beside its rule file" "$out" "^interaction-style: interaction-style\\.rules has no doc beside it"
rm "$copy/interaction-style.rules"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "check-rule-blocks fails when a required doc and its rule file are gone" 1 $?
assert_has_line "the missing doc is named" "$out" "^interaction-style: the doc is missing\$"

# --- The version and digest command ----------------------------------------

droot="$tmp/droot"
mkdir -p "$droot/.claude-plugin" "$droot/doctrine" "$droot/scripts"
printf '{\n  "name": "planwright",\n  "version": "1.2.3"\n}\n' >"$droot/.claude-plugin/plugin.json"
printf 'alpha\n' >"$droot/doctrine/alpha.md"
printf 'beta\n' >"$droot/doctrine/beta.md"
printf 'index\n' >"$droot/doctrine/README.md"
out=$(/bin/sh "$DIGEST" --root "$droot")
rc=$?
assert_exit "doctrine-digest prints for a readable copy" 0 "$rc"
assert_has_line "doctrine-digest leads with the installed version" "$(printf '%s\n' "$out" | head -n 1)" "^version${tab}1\\.2\\.3\$"
if [ "$(printf '%s\n' "$out" | grep -c "^doc${tab}")" = 2 ]; then
  ok "doctrine-digest prints one digest per doctrine doc, the index excluded"
else
  fail "doctrine-digest doc lines: $out"
fi
assert_has_line "a digest is a sha-256 of the doc" "$out" "^doc${tab}alpha${tab}[0-9a-f]{64}\$"
before=$out
printf 'alpha changed\n' >"$droot/doctrine/alpha.md"
after=$(/bin/sh "$DIGEST" --root "$droot")
changed=$(printf '%s\n%s\n' "$before" "$after" | sort | uniq -u | awk -F '\t' '{ print $2 }' | sort -u)
if [ "$changed" = alpha ]; then
  ok "changing one doc changes only that doc's digest"
else
  fail "changing alpha changed: '$changed'"
fi
printf 'exempt: x\nwhy: y\n' >"$droot/doctrine/beta.rules"
before=$after
after=$(/bin/sh "$DIGEST" --root "$droot")
changed=$(printf '%s\n%s\n' "$before" "$after" | sort | uniq -u | awk -F '\t' '{ print $2 }' | sort -u)
if [ "$changed" = beta ]; then
  ok "a doc gaining a rule file moves only that doc's digest"
else
  fail "adding beta.rules changed: '$changed'"
fi
if [ "$(printf '%s\n' "$after" | grep -c "^doc${tab}")" = 2 ]; then
  ok "a rule file is part of its doc's digest, not a doc of its own"
else
  fail "doctrine-digest doc lines with a rule file: $after"
fi
before=$after
printf 'exempt: x\nwhy: changed\n' >"$droot/doctrine/beta.rules"
after=$(/bin/sh "$DIGEST" --root "$droot")
changed=$(printf '%s\n%s\n' "$before" "$after" | sort | uniq -u | awk -F '\t' '{ print $2 }' | sort -u)
if [ "$changed" = beta ]; then
  ok "changing a rule file moves only its doc's digest"
else
  fail "changing beta.rules changed: '$changed'"
fi
out=$(/bin/sh "$DIGEST" 2>"$tmp/err")
assert_exit "doctrine-digest with no root reads its own copy" 0 $?
assert_has_line "its own copy's version is the manifest's" "$out" \
  "^version${tab}$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$repo_root/.claude-plugin/plugin.json" | head -n 1)\$"
assert_has_line "its own copy digests human-gates" "$out" "^doc${tab}human-gates${tab}"
printf '{ "name": "planwright" }\n' >"$droot/.claude-plugin/plugin.json"
out=$(/bin/sh "$DIGEST" --root "$droot" 2>"$tmp/err")
assert_exit "doctrine-digest refuses a copy with no readable version" 2 $?
out=$(/bin/sh "$DIGEST" --root relative 2>"$tmp/err")
assert_exit "doctrine-digest refuses a relative root" 2 $?
printf '{\n  "name": "planwright",\n  "version": "1.2.3"\n}\n' >"$droot/.claude-plugin/plugin.json"
printf 'x\n' >"$droot/doctrine/Bad_Name.md"
out=$(/bin/sh "$DIGEST" --root "$droot" 2>"$tmp/err")
assert_exit "doctrine-digest refuses a doc name outside the grammar" 2 $?
rm "$droot/doctrine/Bad_Name.md"
# The refused name is a file name, so it reaches the terminal stripped.
esc=$(printf '\033')
del=$(printf '\177')
odd_doc="$droot/doctrine/bad${esc}[31m${del}
name.md"
printf 'x\n' >"$odd_doc"
out=$(/bin/sh "$DIGEST" --root "$droot" 2>"$tmp/err")
assert_exit "doctrine-digest refuses a doc name holding control bytes" 2 $?
case $(cat "$tmp/err") in
  *"$esc"* | *"$del"*) fail "doctrine-digest prints a doc name's control bytes raw" ;;
  "doctrine-digest: a doctrine doc name outside [a-z0-9-]: bad[31mname") ok "the refusal names the doc on one line, its control bytes stripped" ;;
  *) fail "the refusal reads '$(cat "$tmp/err")'" ;;
esac
rm "$odd_doc"
# A rule file that is no regular file is refused, never left out of its doc's
# digest.
mkdir "$droot/doctrine/alpha.rules"
out=$(/bin/sh "$DIGEST" --root "$droot" 2>"$tmp/err")
assert_exit "doctrine-digest refuses a rule file that is a directory" 2 $?
assert_has_line "the refusal names the rule file" "$(cat "$tmp/err")" "^doctrine-digest: cannot digest alpha\\.rules \\(not a regular file\\)\$"
if [ -z "$out" ]; then ok "and prints no digest"; else fail "a refused copy printed '$out'"; fi
rmdir "$droot/doctrine/alpha.rules"
ln -s "$tmp/no-such.rules" "$droot/doctrine/alpha.rules"
out=$(/bin/sh "$DIGEST" --root "$droot" 2>"$tmp/err")
assert_exit "doctrine-digest refuses a rule file that is a dangling link" 2 $?
rm "$droot/doctrine/alpha.rules"
# A link to a regular file is refused too, as the lens and the rule check
# refuse it: its target can sit outside the doctrine directory.
printf 'exempt: x\nwhy: y\n' >"$tmp/linked.rules"
ln -s "$tmp/linked.rules" "$droot/doctrine/alpha.rules"
out=$(/bin/sh "$DIGEST" --root "$droot" 2>"$tmp/err")
assert_exit "doctrine-digest refuses a rule file that is a link to a regular file" 2 $?
assert_has_line "the refusal names the linked rule file" "$(cat "$tmp/err")" "^doctrine-digest: cannot digest alpha\\.rules \\(a symbolic link\\)\$"
if [ -z "$out" ]; then ok "and prints no digest through the link"; else fail "a linked rule file printed '$out'"; fi
rm "$droot/doctrine/alpha.rules"
mkdir -p "$tmp/nodocs/.claude-plugin"
cp "$droot/.claude-plugin/plugin.json" "$tmp/nodocs/.claude-plugin/"
out=$(/bin/sh "$DIGEST" --root "$tmp/nodocs" 2>"$tmp/err")
assert_exit "doctrine-digest reads a copy with no doctrine" 0 $?
if [ "$out" = "version${tab}1.2.3" ]; then
  ok "a copy with no doctrine prints its version alone"
else
  fail "a copy with no doctrine printed '$out'"
fi

# --- The update event naming the docs that changed -------------------------

# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"
reset_mc_fixture
printf 'mission_control_programs: [alpha]\nprogram_alpha_repositories: [%s]\n' "$repo" >"$tracked"

fake_root() { # fake_root <dir> <version>: a planwright copy with two doctrine docs
  mkdir -p "$1/.claude-plugin" "$1/doctrine"
  printf '{\n  "name": "planwright",\n  "version": "%s"\n}\n' "$2" >"$1/.claude-plugin/plugin.json"
  printf '# Changelog\n' >"$1/CHANGELOG.md"
  printf 'gates\n' >"$1/doctrine/human-gates.md"
  printf 'style\n' >"$1/doctrine/interaction-style.md"
}
events_of() { # events_of <kind>
  mc_run mc-event.sh list --program alpha
  printf '%s\n' "$OUT" | awk -F '\t' -v k="$1" '$3 == k'
}
old_root=$tmp/cache/planwright/0.65.0
new_root=$tmp/cache/planwright/0.66.0
fake_root "$old_root" 0.65.0
fake_root "$new_root" 0.66.0
printf 'style, revised\n' >"$new_root/doctrine/interaction-style.md"

mc_run mc-panel.sh install --program alpha --root "$old_root" --now 5000
expect_rc "the first install check" 0
if [ -z "$(events_of doctrine-changed)" ]; then
  ok "a first record names no changed doc (nothing to compare)"
else
  fail "a first record raised a doctrine-changed event"
fi
mc_run mc-panel.sh install --program alpha --root "$new_root" --now 5010
expect_rc "an update check" 0
got=$(events_of doctrine-changed)
case $got in
  *interaction-style*) ok "the update raises a doctrine-changed event naming the doc that changed" ;;
  *) fail "the doctrine-changed event reads '$got'" ;;
esac
case $got in
  *human-gates*) fail "the event names a doc that did not change: '$got'" ;;
  *) ok "the event names only the doc that changed" ;;
esac
if [ "$(printf '%s\n' "$got" | grep -c .)" = 1 ]; then
  ok "one doctrine-changed event per update"
else
  fail "doctrine-changed events: '$got'"
fi
mc_run mc-panel.sh install --program alpha --root "$new_root" --now 5020
if [ "$(events_of doctrine-changed | grep -c .)" = 1 ]; then
  ok "the same copy again raises no further doctrine event"
else
  fail "the same copy raised another doctrine event"
fi

# An update that changes no doc raises the update event alone.
third_root=$tmp/cache/planwright/0.67.0
fake_root "$third_root" 0.67.0
printf 'style, revised\n' >"$third_root/doctrine/interaction-style.md"
mc_run mc-panel.sh install --program alpha --root "$third_root" --now 5030
expect_rc "an update with no doctrine change" 0
if [ "$(events_of doctrine-changed | grep -c .)" = 1 ]; then
  ok "an update that changes no doc raises no doctrine event"
else
  fail "an unchanged doctrine raised an event"
fi

# A record written before digests were kept takes them silently, so the next
# update can name what changed.
rm -f "$fleet/mission-control/alpha/install"
printf 'format\t1\nroot\t%s\nversion\t0.67.0\nrecorded\t5040\n' "$third_root" >"$fleet/mission-control/alpha/install"
mc_run mc-panel.sh install --program alpha --root "$third_root" --now 5050
expect_eq "a pre-digest record of the same copy stays the same" "install${tab}same${tab}0.67.0${tab}$third_root"
if grep -q "^doc${tab}human-gates${tab}" "$fleet/mission-control/alpha/install"; then
  ok "the pre-digest record takes the digests"
else
  fail "the record did not take the digests: $(cat "$fleet/mission-control/alpha/install")"
fi
printf 'gates, revised\n' >"$new_root/doctrine/human-gates.md"
mc_run mc-panel.sh install --program alpha --root "$new_root" --now 5060
got=$(events_of doctrine-changed | tail -n 1)
case $got in
  *interaction-style*) fail "the later event names a doc the record already held: '$got'" ;;
  *human-gates*) ok "a later update names the doc that differs from the digests the record took" ;;
  *) fail "the later doctrine-changed event reads '$got'" ;;
esac

# A change to a rule file alone moves its doc's digest, raising the event for
# that doc and no other.
fourth_root=$tmp/cache/planwright/0.68.0
fake_root "$fourth_root" 0.68.0
printf 'style, revised\n' >"$fourth_root/doctrine/interaction-style.md"
printf 'gates, revised\n' >"$fourth_root/doctrine/human-gates.md"
printf 'exempt: x\nwhy: y\n' >"$fourth_root/doctrine/human-gates.rules"
before=$(events_of doctrine-changed | grep -c .)
mc_run mc-panel.sh install --program alpha --root "$fourth_root" --now 5070
expect_rc "an update whose only doctrine change is a rule file" 0
evs=$(events_of doctrine-changed)
got=$(printf '%s\n' "$evs" | tail -n 1)
if [ "$(printf '%s\n' "$evs" | grep -c .)" -eq $((before + 1)) ] && [ "${got##*: }" = human-gates ]; then
  ok "a new rule file raises one event naming only its doc"
else
  fail "after adding human-gates.rules the doctrine-changed event reads '$got'"
fi
printf 'exempt: x\nwhy: changed\n' >"$fourth_root/doctrine/human-gates.rules"
mc_run mc-panel.sh install --program alpha --root "$fourth_root" --now 5080
evs=$(events_of doctrine-changed)
got=$(printf '%s\n' "$evs" | tail -n 1)
if [ "$(printf '%s\n' "$evs" | grep -c .)" -eq $((before + 2)) ] && [ "${got##*: }" = human-gates ]; then
  ok "a rule-file edit under the same version raises an event naming its doc"
else
  fail "after editing human-gates.rules the doctrine-changed event reads '$got'"
fi

# Every doc whose digest moved is named in one event: changed, added and
# removed alike, in name order.
fifth_root=$tmp/cache/planwright/0.69.0
fake_root "$fifth_root" 0.69.0
rm "$fifth_root/doctrine/interaction-style.md"
printf 'gates, again\n' >"$fifth_root/doctrine/human-gates.md"
printf 'new\n' >"$fifth_root/doctrine/added-doc.md"
mc_run mc-panel.sh install --program alpha --root "$fifth_root" --now 5090
got=$(events_of doctrine-changed | tail -n 1)
if [ "${got##*: }" = "added-doc, human-gates, interaction-style" ]; then
  ok "one event names every changed, added and removed doc"
else
  fail "the multi-doc doctrine-changed event reads '$got'"
fi

# A record that cannot be written after its events are stored names each
# stored event, so the reader knows the next check raises them again.
real_mv=$(command -v mv)
stub="$tmp/stub"
mkdir -p "$stub"
# shellcheck disable=SC2016 # the stub expands these, not this shell
printf '#!/bin/sh\nfor a; do last=$a; done\ncase $last in */install) exit 1 ;; esac\nexec %s "$@"\n' "$real_mv" >"$stub/mv"
chmod 755 "$stub/mv"
printf 'gates, once more\n' >"$fifth_root/doctrine/human-gates.md"
PATH="$stub:$PATH" mc_run mc-panel.sh install --program alpha --root "$fifth_root" --now 5100
expect_rc "a record that cannot be written after a doctrine event fails the check" 1
expect_err "naming the doctrine-changed event as stored" "the doctrine-changed event is stored but the install record could not be written"
sixth_root=$tmp/cache/planwright/0.70.0
fake_root "$sixth_root" 0.70.0
PATH="$stub:$PATH" mc_run mc-panel.sh install --program alpha --root "$sixth_root" --now 5110
expect_rc "a record that cannot be written after both events fails the check" 1
expect_err "naming both events as stored" "the planwright-updated and doctrine-changed events are stored but the install record could not be written"
# A doctrine event that cannot be stored after the update event was names the
# stored one too.
stub2="$tmp/stub2"
mkdir -p "$stub2"
# shellcheck disable=SC2016 # the stub expands these, not this shell
printf '#!/bin/sh\nfor a; do prev=${last:-}; last=$a; done\ncase $last in */events/e*) ! grep -q "	doctrine-changed	" "$prev" || exit 1 ;; esac\nexec %s "$@"\n' "$real_mv" >"$stub2/mv"
chmod 755 "$stub2/mv"
PATH="$stub2:$PATH" mc_run mc-panel.sh install --program alpha --root "$sixth_root" --now 5115
expect_rc "a doctrine event that cannot be stored after the update event fails the check" 1
expect_err "naming the update event as stored" "the planwright-updated event is stored but the doctrine-changed event could not be stored"

# A copy whose doctrine cannot be digested fails the check with nothing stored.
events_before=$(events_of planwright-updated)
record_before=$(cat "$fleet/mission-control/alpha/install")
seventh_root=$tmp/cache/planwright/0.71.0
fake_root "$seventh_root" 0.71.0
printf 'x\n' >"$seventh_root/doctrine/Bad_Name.md"
mc_run mc-panel.sh install --program alpha --root "$seventh_root" --now 5120
expect_rc "a copy whose doctrine cannot be digested fails the check" 1
expect_err "naming the copy it could not digest" "cannot digest the doctrine at $seventh_root"
if [ "$(events_of planwright-updated)" = "$events_before" ] && [ "$(cat "$fleet/mission-control/alpha/install")" = "$record_before" ]; then
  ok "and stores no event and no record"
else
  fail "a copy that could not be digested stored an event or a record"
fi

# The event wakes mission control to act, like the update it rides beside.
if awk -F '\t' '$1 == "doctrine-changed" && $2 == "act" { f = 1 } END { exit !f }' "$repo_root/config/mc-event-classes.tsv"; then
  ok "doctrine-changed is an act event"
else
  fail "config/mc-event-classes.tsv has no act row for doctrine-changed"
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all rule-block tests passed"
