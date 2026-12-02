#!/bin/bash
# Tests for the doctrine rule blocks (core-rewrite REQ-A1.1, REQ-A1.7, D-33):
# scripts/rule-block.sh (the block parser), the rule-doc form of
# scripts/enforcement-lens.sh, scripts/check-rule-blocks.sh (a doc that gains a
# rule its block does not list fails), scripts/doctrine-digest.sh (the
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

tmp=$(mktemp -d) || exit 1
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

# write_doc <path>: a rule doc from stdin, its rule block appended from the
# BLOCK variable (empty: no block section at all).
write_doc() {
  {
    cat
    if [ -n "${BLOCK:-}" ]; then
      printf '\n## Rule block\n\nEach rule of this doc and its code home or open gap.\n\n'
      printf '%splanwright-rules\n%s\n%s\n' "$fence" "$BLOCK" "$fence"
    fi
  } >"$1"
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
  ok "units: every heading and table body row, in order, outside fences and the block section"
else
  fail "units: got '$out', want '$want'"
fi

out=$(/bin/sh "$PARSER" entries "$root/doctrine/clean.md")
rc=$?
assert_exit "entries: a well-formed block parses" 0 "$rc"
assert_has_line "entries: a test arm carries its code home and fixture" "$out" \
  "^rule${tab}refuse-thing${tab}Refusing things${tab}test${tab}scripts/refuse-thing.sh${tab}tests/test-refuse-thing.sh${tab}a call that does the thing is refused\$"
assert_has_line "entries: a gap arm carries its intended code home and holder" "$out" \
  "^rule${tab}wave${tab}Gapped rule${tab}gap${tab}\`scripts/wave-check.sh\`${tab}this section${tab}whether"
assert_has_line "entries: an exempt record carries its reason" "$out" \
  "^exempt${tab}Background${tab}history, no rule\$"

refuses() { # refuses <label> <stderr-ERE>: the parser refuses the doc in $root/doctrine/bad.md
  rf_err=$(/bin/sh "$PARSER" entries "$root/doctrine/bad.md" 2>&1 >/dev/null)
  rf_rc=$?
  assert_exit "entries refuses: $1" 2 "$rf_rc"
  assert_has_line "entries refuses: $1, naming why" "$rf_err" "$2"
}

BLOCK='' write_doc "$root/doctrine/bad.md" < <(clean_body)
refuses "a doc with no rule block" "no planwright-rules block"

{
  clean_body
  printf '\n%splanwright-rules\nexempt: Background\nwhy: x\n%s\n' "$fence" "$fence"
} | BLOCK=$clean_block write_doc "$root/doctrine/bad.md"
refuses "a doc with two rule blocks" "more than one planwright-rules block"

BLOCK="$clean_block
colour: blue" write_doc "$root/doctrine/bad.md" < <(clean_body)
refuses "an unknown key" "unknown key 'colour'"

BLOCK='rule: no-at
checks: x
test: scripts/refuse-thing.sh
fixture: tests/test-refuse-thing.sh' write_doc "$root/doctrine/bad.md" < <(clean_body)
refuses "a rule with no at" "rule no-at has no at"

BLOCK='rule: both
at: Refusing things
checks: x
test: scripts/refuse-thing.sh
fixture: tests/test-refuse-thing.sh
gap: *(Open gap: code home x; held today by y.)*' write_doc "$root/doctrine/bad.md" < <(clean_body)
refuses "a rule with both a test and a gap" "rule both has both a test and a gap"

BLOCK='rule: neither
at: Refusing things
checks: x' write_doc "$root/doctrine/bad.md" < <(clean_body)
refuses "a rule with neither a test nor a gap" "rule neither has neither a test nor a gap"

BLOCK='rule: half
at: Refusing things
checks: x
test: scripts/refuse-thing.sh' write_doc "$root/doctrine/bad.md" < <(clean_body)
refuses "a test arm with no fixture" "rule half's test has no fixture"

BLOCK='rule: dup
at: Refusing things
checks: x
test: scripts/refuse-thing.sh
fixture: tests/test-refuse-thing.sh

rule: dup
at: Gapped rule
checks: y
gap: *(Open gap: code home x; held today by y.)*' write_doc "$root/doctrine/bad.md" < <(clean_body)
refuses "a duplicate rule id" "rule id dup appears twice"

BLOCK='rule: Not_An_Id
at: Refusing things
checks: x
gap: *(Open gap: code home x; held today by y.)*' write_doc "$root/doctrine/bad.md" < <(clean_body)
refuses "a rule id outside the grammar" "rule id .* is outside"

BLOCK='rule: repeat
at: Refusing things
at: Gapped rule
checks: x
gap: *(Open gap: code home x; held today by y.)*' write_doc "$root/doctrine/bad.md" < <(clean_body)
refuses "a key given twice in one record" "key 'at' given twice"

{
  clean_body
  printf '\n## Refusing things\n\nAgain.\n'
} | BLOCK=$clean_block write_doc "$root/doctrine/bad.md"
refuses "two units with the same text" "two units read 'Refusing things'"

{
  clean_body
  printf '\n%stext\nnever closed\n' "$fence"
} >"$root/doctrine/bad.md"
refuses "a code fence left open" "code fence left open"

printf 'rule: x\0y\n' >"$root/doctrine/bad.md"
refuses "a NUL byte" "NUL"

/bin/sh "$PARSER" entries "$root/doctrine/absent.md" >"$tmp/out" 2>"$tmp/err"
assert_exit "entries refuses a missing doc" 2 $?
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

# A doc with no block at all flags every unit.
BLOCK='' write_doc "$root/doctrine/noblock.md" < <(clean_body)
out=$(/bin/sh "$LENS" --doc "$root/doctrine/noblock.md" 2>"$tmp/err")
rc=$?
assert_exit "lens --doc: a doc with no block exits 1" 1 "$rc"
assert_has_line "lens --doc: with no block every rule is flagged" "$out" "^flag${tab}Pushing a thing${tab}no rule-block entry"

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

BLOCK="$clean_block
bogus: 1" write_doc "$root/doctrine/case.md" < <(clean_body)
out=$(/bin/sh "$LENS" --doc "$root/doctrine/case.md" 2>"$tmp/err")
assert_exit "lens --doc refuses a block it cannot parse (never a vacuous pass)" 2 $?

printf '# Title only\n\nNo rules here.\n' >"$root/doctrine/empty.md"
out=$(/bin/sh "$LENS" --doc "$root/doctrine/empty.md" 2>"$tmp/err")
assert_exit "lens --doc refuses a doc with no rule to judge" 2 $?

out=$(/bin/sh "$LENS" --doc 2>"$tmp/err")
assert_exit "lens --doc with no doc is a usage error" 2 $?

out=$(/bin/sh "$LENS" "$tmp/no-such-bundle" 2>"$tmp/err")
assert_exit "the bundle form is unchanged: a missing bundle refuses" 2 $?
assert_has_line "the bundle form's refusal text is unchanged" "$(cat "$tmp/err")" "^enforcement-lens: the bundle directory does not exist\$"

# --- The check over the operator-facing docs --------------------------------

out=$(/bin/sh "$CHECK" 2>&1)
rc=$?
assert_exit "check-rule-blocks passes on this checkout" 0 "$rc"
for d in interaction-style tower-comms human-gates; do
  assert_has_line "check-rule-blocks judges $d" "$out" "$d"
done

# A copy of the doctrine where one doc gains a rule its block does not list;
# code homes still resolve against this checkout.
copy="$tmp/copy"
mkdir -p "$copy"
cp "$repo_root"/doctrine/*.md "$copy/"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "check-rule-blocks passes on an unchanged copy" 0 $?

printf '\n## Brand new rule\n\nThe tower SHALL hum.\n' >>"$copy/tower-comms.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
rc=$?
assert_exit "check-rule-blocks fails when a doc gains a rule its block does not list" 1 "$rc"
assert_has_line "the failure names the doc and the new rule" "$out" "tower-comms.*Brand new rule"
cp "$repo_root/doctrine/tower-comms.md" "$copy/tower-comms.md"

awk '/^\| Flipping under `unit-owner`/ { print; print "| Deleting a tag | Human gate | Irreversible arm |"; next } { print }' \
  "$repo_root/doctrine/human-gates.md" >"$copy/human-gates.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
rc=$?
assert_exit "check-rule-blocks fails when the gate list gains a row its block does not list" 1 "$rc"
assert_has_line "the failure names the new row" "$out" "human-gates.*Deleting a tag"

awk '/^## Rule block$/ { exit } { print }' "$repo_root/doctrine/human-gates.md" >"$copy/human-gates.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
rc=$?
assert_exit "check-rule-blocks fails when a required doc loses its block" 1 "$rc"
assert_has_line "the failure names the doc with no block" "$out" "human-gates"
cp "$repo_root/doctrine/human-gates.md" "$copy/human-gates.md"

rm "$copy/interaction-style.md"
out=$(/bin/sh "$CHECK" --doctrine-dir "$copy" 2>&1)
assert_exit "check-rule-blocks fails when a required doc is gone" 1 $?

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

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all rule-block tests passed"
