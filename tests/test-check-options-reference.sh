#!/bin/bash
# Tests for scripts/check-options-reference.sh — the canonical options
# reference coverage check (REQ-K1.8, D-43). Task 2 wires this script into CI;
# the check itself is part of the config-model skeleton.
set -u
unset CDPATH

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECKER="$REPO_ROOT/scripts/check-options-reference.sh"

failures=0
assert() {
  if [ "$2" -eq "$3" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (expected exit $2, got $3)" >&2
    failures=$((failures + 1))
  fi
}

assert_contains() {
  case "$2" in
    *"$3"*) echo "ok: $1" ;;
    *)
      echo "FAIL: $1 (output did not mention '$3'): $2" >&2
      failures=$((failures + 1))
      ;;
  esac
}

if [ ! -f "$CHECKER" ]; then
  echo "FAIL: checker script missing at $CHECKER" >&2
  exit 1
fi

tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$tmp"' EXIT

# 1. The real repo files pass (Done-when: every option in the default config
#    has an options-reference entry).
/bin/bash "$CHECKER" >/dev/null
assert "repo defaults are fully documented" 0 $?

# 1b. The `commit_on_state_move` row carries the v1-only note (invariant-tasks
#     Task 8, REQ-E1.3 — the option is vacuous under format-version 2, where no
#     execution-state edit touches the committed file, so its reference row must
#     say so). This asserts the note's content is present in that specific row,
#     not merely that the option is documented.
REFERENCE="$REPO_ROOT/docs/options-reference.md"
# shellcheck disable=SC2016 # the backtick is literal markdown, not expansion
state_move_row="$(sed -n 's/^[[:space:]]*|[[:space:]]*`commit_on_state_move`[[:space:]]*|.*/&/p' "$REFERENCE")"
case "$state_move_row" in
  *v1-only*)
    echo "ok: commit_on_state_move row carries the v1-only note (REQ-E1.3)"
    ;;
  *)
    echo "FAIL: commit_on_state_move row lacks the v1-only note (REQ-E1.3): $state_move_row" >&2
    failures=$((failures + 1))
    ;;
esac

# 2. Fixture: a documented option passes.
cat >"$tmp/config.yml" <<'EOF'
# comment line
documented_option: true
EOF
cat >"$tmp/reference.md" <<'EOF'
| Option | Default | Effect | Consumed by |
| --- | --- | --- | --- |
| `documented_option` | `true` | Does a thing. | `/example` |
EOF
/bin/bash "$CHECKER" "$tmp/config.yml" "$tmp/reference.md" >/dev/null
assert "documented option passes" 0 $?

# 2b. Fixture: cosmetic cell padding in the reference table does not break
#     recognition (the checker tests coverage, not whitespace style).
cat >"$tmp/reference-padded.md" <<'EOF'
| Option | Default | Effect | Consumed by |
| --- | --- | --- | --- |
|  `documented_option`  | `true` | Padded row. | `/example` |
EOF
/bin/bash "$CHECKER" "$tmp/config.yml" "$tmp/reference-padded.md" >/dev/null 2>&1
assert "padded reference row is recognized" 0 $?

# 2c. Fixture: a table row indented per markdown's allowance (up to three
#     leading spaces) is still recognized.
cat >"$tmp/reference-indented.md" <<'EOF'
| Option | Default | Effect | Consumed by |
| --- | --- | --- | --- |
  | `documented_option` | `true` | Indented row. | `/example` |
EOF
/bin/bash "$CHECKER" "$tmp/config.yml" "$tmp/reference-indented.md" >/dev/null 2>&1
assert "indented reference row is recognized" 0 $?

# 2d. Fixture: a config that parses to zero option keys is a fail-closed
#     error, not a silent pass (a reformatted defaults.yml must not turn the
#     CI drift check into a no-op). The error must be the checker's own
#     diagnostic, not an incidental failure.
: >"$tmp/config-empty.yml"
out="$(/bin/bash "$CHECKER" "$tmp/config-empty.yml" "$tmp/reference.md" 2>&1)"
assert "zero-key config fails closed" 2 $?
case "$out" in
  *"no option keys"*) echo "ok: zero-key failure is the checker's diagnostic" ;;
  *)
    echo "FAIL: zero-key message unclear: $out" >&2
    failures=$((failures + 1))
    ;;
esac

# 3. Fixture: a seeded undocumented option fails and is named in the output
#    (the REQ-K1.8 seeded-violation fixture).
cat >"$tmp/config-bad.yml" <<'EOF'
documented_option: true
bogus_option: 42
EOF
out="$(/bin/bash "$CHECKER" "$tmp/config-bad.yml" "$tmp/reference.md" 2>&1)"
assert "undocumented option fails" 1 $?
case "$out" in
  *bogus_option*) echo "ok: failure names the undocumented option" ;;
  *)
    echo "FAIL: output does not name bogus_option: $out" >&2
    failures=$((failures + 1))
    ;;
esac

# 4. Fixture: a reference row for a key the config does not carry fails and is
#    named: either the row is stale or the key lost its default.
cat >"$tmp/reference-extra.md" <<'EOF'
| Option | Default | Effect | Consumed by |
| --- | --- | --- | --- |
| `documented_option` | `true` | Does a thing. | `/example` |
| `ghost_option` | `x` | Documented but not in config. | `/example` |
EOF
out="$(/bin/bash "$CHECKER" "$tmp/config.yml" "$tmp/reference-extra.md" 2>&1)"
assert "a row for a key the config lacks fails" 1 $?
assert_contains "the failure names the absent key" "$out" "ghost_option"

# 4a. A key that ships with no default is marked by a Default cell starting
#     with the bare word unset. Such a row passes with the key absent, and
#     nothing is reported about it.
cat >"$tmp/reference-unset.md" <<'EOF'
| Option | Default | Effect | Consumed by |
| --- | --- | --- | --- |
| `documented_option` | `true` | Does a thing. | `/example` |
| `dark_option` | unset | Ships with no default. | `/example` |
|  `derived_option`  |  unset (derived from the host)  | Ships with no default. | `/example` |
EOF
out="$(/bin/bash "$CHECKER" "$tmp/config.yml" "$tmp/reference-unset.md" 2>&1)"
assert "rows marked unset pass with their keys absent" 0 $?
case "$out" in
  *dark_option* | *derived_option*)
    echo "FAIL: a row marked unset was still reported: $out" >&2
    failures=$((failures + 1))
    ;;
  *) echo "ok: rows marked unset are not reported" ;;
esac

# 4b. The mark is checked both ways: a row marked unset whose key the config
#     carries fails, so the mark cannot outlive a default added later.
cat >"$tmp/config-dark-set.yml" <<'EOF'
documented_option: true
dark_option: 3
EOF
out="$(/bin/bash "$CHECKER" "$tmp/config-dark-set.yml" "$tmp/reference-unset.md" 2>&1)"
assert "a row marked unset for a key the config carries fails" 1 $?
assert_contains "the stale-mark failure names the key" "$out" "dark_option"
assert_contains "the stale-mark failure is the marked-unset diagnostic" "$out" "is marked unset"

# 4c. Only the bare word is the mark. A backticked `unset` is a literal value
#     the config ships (the allocation sentinels), and a longer or differently
#     cased word, or the word later in the cell, is prose.
# shellcheck disable=SC2016 # the backticks are literal markdown, not expansion
for cell in '`unset`' 'unsettled' 'unset-by-default' 'Unset' 'none (unset)' 'unset, derived'; do
  {
    printf '%s\n' '| Option | Default | Effect | Consumed by |' '| --- | --- | --- | --- |'
    printf '%s\n' '| `documented_option` | `true` | Does a thing. | `/example` |'
    printf '| `ghost_option` | %s | Not in config. | `/example` |\n' "$cell"
  } >"$tmp/reference-notmark.md"
  out="$(/bin/bash "$CHECKER" "$tmp/config.yml" "$tmp/reference-notmark.md" 2>&1)"
  assert "a Default cell of '$cell' is not the unset mark" 1 $?
done

# 4c-ok. The documented forms of the mark: unset followed by nothing, a space,
#     a tab, or an opening parenthesis.
# shellcheck disable=SC2016 # the backticks are literal markdown, not expansion
for cell in 'unset' 'unset (derived)' 'unset(derived)' "$(printf 'unset\tderived')"; do
  {
    printf '%s\n' '| Option | Default | Effect | Consumed by |' '| --- | --- | --- | --- |'
    printf '%s\n' '| `documented_option` | `true` | Does a thing. | `/example` |'
    printf '| `dark_option` | %s | Ships with no default. | `/example` |\n' "$cell"
  } >"$tmp/reference-mark.md"
  /bin/bash "$CHECKER" "$tmp/config.yml" "$tmp/reference-mark.md" >/dev/null 2>&1
  assert "a Default cell of '$cell' is the unset mark" 0 $?
done

# 4c-cr. A carriage return is cell padding, as it was for the sed reader this
#     parser replaced: a CRLF row ending in its Default cell keeps the mark,
#     and a CR before a cell's closing pipe keeps the row.
# shellcheck disable=SC2016 # the backticks are literal markdown, not expansion
printf '%s\r\n' '| Option | Default |' '| --- | --- |' '| `documented_option` | `true` |' '| `dark_option` | unset' >"$tmp/reference-crlf.md"
/bin/bash "$CHECKER" "$tmp/config.yml" "$tmp/reference-crlf.md" >/dev/null 2>&1
assert "a CRLF row ending in its unset Default cell keeps the mark" 0 $?
# shellcheck disable=SC2016 # the backticks are literal markdown, not expansion
printf '| `documented_option`\r| `true` | Does a thing. |\n' >"$tmp/reference-crname.md"
/bin/bash "$CHECKER" "$tmp/config.yml" "$tmp/reference-crname.md" >/dev/null 2>&1
assert "a CR before the name cell's closing pipe keeps the row" 0 $?

# 4d. The shipped tree is clean in both directions: the CI form prints nothing
#     on stderr, so a new diagnostic cannot hide among standing ones.
err="$(/bin/bash "$CHECKER" 2>&1 >/dev/null)"
if [ -z "$err" ]; then
  echo "ok: the CI form is silent on stderr for the shipped tree"
else
  echo "FAIL: the CI form reported on the shipped tree: $err" >&2
  failures=$((failures + 1))
fi

# 4e. A hostile CDPATH must not corrupt the script's repo-root derivation
#     (cd resolving through CDPATH echoes the path into the substitution).
mkdir -p "$tmp/decoy/scripts" "$tmp/work/docs"
cp -R "$REPO_ROOT/scripts" "$tmp/work/"
cp -R "$REPO_ROOT/config" "$tmp/work/"
cp "$REPO_ROOT/docs/options-reference.md" "$REPO_ROOT/docs/fleet.md" "$tmp/work/docs/"
(cd "$tmp/work" && CDPATH="$tmp/decoy" /bin/bash scripts/check-options-reference.sh >/dev/null 2>&1)
assert "CDPATH does not corrupt root derivation" 0 $?

# 5. Missing files are a clear error, not a silent pass.
/bin/bash "$CHECKER" "$tmp/no-such-config.yml" "$tmp/reference.md" >/dev/null 2>&1
assert "missing config file is an error" 2 $?
/bin/bash "$CHECKER" "$tmp/config.yml" "$tmp/no-such-reference.md" >/dev/null 2>&1
assert "missing reference file is an error" 2 $?

# 5b. A reference that exists but cannot be read fails closed with its own
#     diagnostic, never as "every option is undocumented".
cp "$tmp/reference.md" "$tmp/reference-unreadable.md"
chmod 000 "$tmp/reference-unreadable.md"
if [ -r "$tmp/reference-unreadable.md" ]; then
  echo "skip: unreadable-reference case (running as root)"
else
  out="$(/bin/bash "$CHECKER" "$tmp/config.yml" "$tmp/reference-unreadable.md" 2>&1)"
  assert "an unreadable reference fails closed" 2 $?
  assert_contains "the unreadable-reference failure is the checker's diagnostic" "$out" "cannot read the reference"
  case "$out" in
    *"has no entry"*)
      echo "FAIL: an unreadable reference still reported options as undocumented: $out" >&2
      failures=$((failures + 1))
      ;;
    *) echo "ok: an unreadable reference reports no option as undocumented" ;;
  esac
fi
chmod 600 "$tmp/reference-unreadable.md"

# ===========================================================================
# The fleet-knobs tether (guard-coverage Task 9; REQ-F1.3, REQ-H1.3, D-10).
#
# docs/fleet.md's knobs table restates each fleet knob's default value in
# prose. The checker is widened to compare those restated defaults against
# config/defaults.yml, so a default changed in the config without the doc edit
# fails. The zero-argument (CI) form always engages the arm; a fixture
# invocation engages it by passing the fleet doc as a third argument.
# ===========================================================================

FLEET_DOC="$REPO_ROOT/docs/fleet.md"
CONFIG="$REPO_ROOT/config/defaults.yml"
REFERENCE_DOC="$REPO_ROOT/docs/options-reference.md"

# 6. The zero-argument form — the one `mise run check` runs — engages the
#    fleet arm and passes on the current tree. Asserting the count is reported
#    keeps the arm from silently disappearing into a no-op.
out="$(/bin/bash "$CHECKER" 2>&1)"
assert "the CI form passes on the current tree" 0 $?
assert_contains "the CI form reports the fleet knobs it tethered" "$out" "fleet knob"

# 6b. Independently of the checker's own parse, the shipped fleet knobs table
#     must yield knobs at all — otherwise every per-knob case below would
#     vacuously pass.
fleet_knobs="$(awk '
  {
    line = $0; sub(/^[ \t]+/, "", line)
    # First matching table only, the same contract the checker follows (and
    # that case 8d asserts). These two have to agree about which knobs are in
    # scope: if this harvested a later Knob-headed table the checker ignores,
    # the per-knob loop below would drift a knob the checker never tethers and
    # fail waiting for a name it will not print.
    if (line !~ /^\|/) { if (intbl) exit; next }
    n = split(line, c, "|")
    if (!intbl) { if (c[2] ~ /^[ \t]*Knob[ \t]*$/) intbl = 1; next }
    if (line ~ /^\|[ \t]*:?-+:?[ \t]*\|/) next
    cell = c[2]
    while (match(cell, /`[a-z0-9_]+`/)) {
      print substr(cell, RSTART + 1, RLENGTH - 2)
      cell = substr(cell, RSTART + RLENGTH)
    }
  }
' "$FLEET_DOC")"
knob_count="$(printf '%s\n' "$fleet_knobs" | grep -c .)"
if [ "$knob_count" -gt 0 ]; then
  echo "ok: the shipped fleet knobs table names $knob_count knobs"
else
  echo "FAIL: no knobs parsed from the shipped fleet knobs table" >&2
  failures=$((failures + 1))
fi

# 6c. The harvest above and the checker must agree on how many knobs are in
#     scope. They are separate parsers over the same table, so nothing but this
#     stops them drifting apart — and a silent drift makes the per-knob loop
#     below either miss knobs or chase ones the checker never tethers.
checker_count="$(printf '%s\n' "$out" | sed -n 's/.*documented; \([0-9][0-9]*\) fleet knob default.*/\1/p')"
if [ -z "$checker_count" ]; then
  echo "FAIL: could not read the tethered-knob count out of the checker's summary: $out" >&2
  failures=$((failures + 1))
elif [ "$checker_count" = "$knob_count" ]; then
  echo "ok: the test's knob harvest and the checker agree on $knob_count knobs"
else
  echo "FAIL: knob-scope drift — the test harvests $knob_count knobs, the checker tethers $checker_count" >&2
  failures=$((failures + 1))
fi

# 7. Per-knob divergence: EVERY knob the fleet table documents is individually
#    tethered. Each iteration drifts exactly one config default and asserts the
#    check goes red naming that knob, so a tether covering only some of the
#    table's knobs cannot pass this loop.
for knob in $fleet_knobs; do
  sed "s/^$knob: .*/$knob: pw-drifted-fixture-value/" "$CONFIG" >"$tmp/config-$knob.yml"
  if cmp -s "$tmp/config-$knob.yml" "$CONFIG"; then
    echo "FAIL: fleet knob '$knob' has no flat entry in $CONFIG to drift" >&2
    failures=$((failures + 1))
    continue
  fi
  out="$(/bin/bash "$CHECKER" "$tmp/config-$knob.yml" "$REFERENCE_DOC" "$FLEET_DOC" 2>&1)"
  st=$?
  if [ "$st" -eq 1 ]; then
    case "$out" in
      *"$knob"*) echo "ok: fleet knob '$knob' is individually tethered" ;;
      *)
        echo "FAIL: drifting '$knob' failed without naming it: $out" >&2
        failures=$((failures + 1))
        ;;
    esac
  else
    echo "FAIL: drifting fleet knob '$knob' did not fail the check (exit $st)" >&2
    failures=$((failures + 1))
  fi
done

# 8. Fixture: an agreeing knobs table passes, and the row shape the real doc
#    uses (a multi-knob row paired with a multi-value default cell, trailing
#    prose after an em dash) is understood.
cat >"$tmp/fleet-config.yml" <<'EOF'
simple_knob: per-step
first_knob: opus
second_knob: sonnet
EOF
cat >"$tmp/fleet-reference.md" <<'EOF'
| Option | Default | Effect | Consumed by |
| --- | --- | --- | --- |
| `simple_knob` | `per-step` | Does a thing. | `/example` |
| `first_knob` | `opus` | Does a thing. | `/example` |
| `second_knob` | `sonnet` | Does a thing. | `/example` |
EOF
cat >"$tmp/fleet-ok.md" <<'EOF'
# Fixture fleet doc

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |
| `simple_knob` | A capability | A value | `per-step` — because it is the safe direction |
| `first_knob` / `second_knob` | A capability | A value | `opus` / `sonnet` — judgment-heavy work on the strong tier |
EOF
/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-ok.md" >/dev/null 2>&1
assert "an agreeing fleet knobs table passes" 0 $?

# 8b. A drifted value in the second half of a multi-knob row is caught, so the
#     positional pairing is not just checking the first column.
cat >"$tmp/fleet-multi-drift.md" <<'EOF'
# Fixture fleet doc

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |
| `simple_knob` | A capability | A value | `per-step` — because it is the safe direction |
| `first_knob` / `second_knob` | A capability | A value | `opus` / `haiku` — judgment-heavy work on the strong tier |
EOF
out="$(/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-multi-drift.md" 2>&1)"
assert "a drifted value inside a multi-knob row fails" 1 $?
assert_contains "the multi-knob failure names the knob" "$out" "second_knob"

# 8c. A knob documented in the fleet table but absent from the config is a
#     failure, not a warning: the fleet table restates config defaults, so a
#     name it carries that the config does not have is a broken restatement.
cat >"$tmp/fleet-ghost.md" <<'EOF'
# Fixture fleet doc

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |
| `simple_knob` | A capability | A value | `per-step` — because it is the safe direction |
| `ghost_knob` | A capability | A value | `on` — because it is the safe direction |
EOF
out="$(/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-ghost.md" 2>&1)"
assert "a fleet knob absent from the config fails" 1 $?
assert_contains "the absent-knob failure names the knob" "$out" "ghost_knob"

# 8d. The knobs table is the FIRST `Knob`-headed table only. A later table in
#     the same doc carrying that header is a different table, and merging its
#     rows would tether names the knobs table never claimed to restate.
cat >"$tmp/fleet-second-table.md" <<'EOF'
# Fixture fleet doc

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |
| `simple_knob` | A capability | A value | `per-step` — because it is the safe direction |

## An illustrative table, not the knobs table

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |
| `ghost_knob` | A capability | A value | `on` — because it is the safe direction |
EOF
/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-second-table.md" >/dev/null 2>&1
assert "a later Knob-headed table is not merged into the knobs tether" 0 $?

# 8e. Knob FAMILIES. A row may name an open family (`allocation_model_*`)
#     rather than literal keys. A family is an open set of config keys with no
#     single default to restate, so it is exempt by shape and contributes no
#     tether, while the literal rows around it still tether normally.
cat >"$tmp/fleet-family.md" <<'EOF'
# Fixture fleet doc

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |
| `simple_knob` | A capability | A value | `per-step` — because it is the safe direction |
| `allocation_model_*` / `allocation_effort_*` | The general selection resolver | Which model each key resolves to | `unset` at the fleet task types, `inherit` elsewhere |
EOF
out="$(/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-family.md" 2>&1)"
assert "a family-only knobs row is exempt rather than malformed" 0 $?
assert_contains "the literal rows around a family row still tether" "$out" "1 fleet knob default"

# 8f. The exemption is narrow. A row mixing a literal knob with a family
#     cannot be paired positionally against the default cell, so it fails
#     closed rather than tethering the literal half against the wrong value.
cat >"$tmp/fleet-mixed.md" <<'EOF'
# Fixture fleet doc

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |
| `simple_knob` / `allocation_model_*` | A capability | A value | `per-step` — because it is the safe direction |
EOF
out="$(/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-mixed.md" 2>&1)"
assert "a row mixing a literal knob and a family fails closed" 2 $?
assert_contains "the mixed-row diagnostic names the knob" "$out" "simple_knob"

# 8g. A trailing `*` alone does not buy the exemption: the family shape is
#     `_*`, so a stray star is still a row that names no option.
cat >"$tmp/fleet-stray-star.md" <<'EOF'
# Fixture fleet doc

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |
| `simpleknob*` | A capability | A value | `per-step` — because it is the safe direction |
EOF
out="$(/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-stray-star.md" 2>&1)"
assert "a stray trailing star is still a malformed row" 2 $?
assert_contains "the stray-star diagnostic says the row names no option" "$out" "names no option"

# 9. Fail-closed, symmetric with the config side: a knobs table that parses to
#    zero rows is an error, not a vacuous pass (REQ-H1.3).
cat >"$tmp/fleet-zero.md" <<'EOF'
# Fixture fleet doc

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |

Prose after an empty table.
EOF
out="$(/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-zero.md" 2>&1)"
assert "a zero-row knobs table fails closed" 2 $?
assert_contains "the zero-row knobs diagnostic names the surface" "$out" "knobs table"

cat >"$tmp/fleet-noheader.md" <<'EOF'
# Fixture fleet doc

No knobs table at all.
EOF
out="$(/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-noheader.md" 2>&1)"
assert "an unparseable knobs table fails closed" 2 $?

# 9b. A row whose knob-name count and default-value count disagree cannot be
#     paired, so it fails closed rather than pairing the first N silently.
cat >"$tmp/fleet-unpaired.md" <<'EOF'
# Fixture fleet doc

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |
| `first_knob` / `second_knob` | A capability | A value | `opus` — one value for two knobs |
EOF
out="$(/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-unpaired.md" 2>&1)"
assert "an unpairable knobs row fails closed" 2 $?
assert_contains "the unpairable-row diagnostic names the knob" "$out" "first_knob"

# 9c. A row with no backticked default at all is unparseable, not a free pass.
cat >"$tmp/fleet-novalue.md" <<'EOF'
# Fixture fleet doc

| Knob | The capability (core) | The value (yours) | Default, and why it is the safe one |
| --- | --- | --- | --- |
| `simple_knob` | A capability | A value | it depends on the host |
EOF
/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-novalue.md" >/dev/null 2>&1
assert "a knobs row with no backticked default fails closed" 2 $?

# 9d. A quoted config value compares on the value, not on its YAML spelling —
#     both quote styles, as the parser's own comment claims.
cat >"$tmp/fleet-config-quoted.yml" <<'EOF'
simple_knob: "per-step"
first_knob: 'opus'
second_knob: sonnet
EOF
/bin/bash "$CHECKER" "$tmp/fleet-config-quoted.yml" "$tmp/fleet-reference.md" "$tmp/fleet-ok.md" >/dev/null 2>&1
assert "quoted config values compare on the value" 0 $?

# 9e. Skipping the fleet arm is never silent: a two-argument invocation says
#     so on stderr, so a caller cannot believe a tether ran that did not.
err="$(/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" 2>&1 >/dev/null)"
assert "a two-argument invocation still succeeds" 0 $?
assert_contains "the skipped fleet arm is announced" "$err" "fleet-knob tether skipped"

# 9f. The checker must not depend on writing a scratch file into TMPDIR (a
#     predictable name in a world-writable directory is a symlink-following
#     write; the repo's convention is mktemp templates). Proven by behaviour:
#     with TMPDIR unwritable, the malformed-table diagnostic still comes
#     through intact.
mkdir -p "$tmp/readonly-tmp"
chmod 500 "$tmp/readonly-tmp"
if [ -w "$tmp/readonly-tmp" ]; then
  # Root writes through mode 500, so the fixture cannot be built and the
  # failure mode is unobservable. Skip rather than fail, matching the
  # convention the sibling suites already use for permission fixtures
  # (test-config-get.sh, test-install-writer.sh, test-check-workflow-posture.sh).
  echo "skip: unwritable-TMPDIR case (running as root)"
else
  out="$(TMPDIR="$tmp/readonly-tmp" /bin/bash "$CHECKER" \
    "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/fleet-unpaired.md" 2>&1)"
  assert "an unwritable TMPDIR does not degrade the diagnostic" 2 $?
  assert_contains "the diagnostic survives an unwritable TMPDIR" "$out" "first_knob"
fi
chmod 700 "$tmp/readonly-tmp"

# 10. A missing fleet doc is an error, matching the other two inputs.
/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/no-such-fleet.md" >/dev/null 2>&1
assert "missing fleet doc is an error" 2 $?

# 11. Echo discipline on the paths this check takes from argv
#     (doctrine/security-posture.md). The fleet arm already sanitizes every
#     value it lifts out of the table; the diagnostics below that name a
#     path must not be the hole in that, or a path carrying an escape sequence
#     drives the terminal of whoever runs the gate.
esc=$(printf 'x\033]0;INJECT\007y') # ESC + OSC + BEL embedded

# 11a. The fleet-doc-not-found diagnostic.
err="$(/bin/bash "$CHECKER" "$tmp/fleet-config.yml" "$tmp/fleet-reference.md" "$tmp/no-such-$esc.md" 2>&1)"
if [ -z "$err" ]; then
  echo "FAIL: missing-fleet-doc case emitted no diagnostic at all" >&2
  failures=$((failures + 1))
elif [ "$(printf '%s' "$err" | tr -d '\000-\037\177')" = "$err" ]; then
  echo "ok: the fleet-doc-not-found diagnostic is stripped of control/escape bytes"
else
  echo "FAIL: fleet-doc-not-found diagnostic leaked control/escape bytes (terminal injection)" >&2
  failures=$((failures + 1))
fi

# 11b. The success summary, which names the config path. Reached only when the
#      tether engaged, which is exactly when that path came from argv.
cp "$tmp/fleet-config.yml" "$tmp/cfg$esc.yml"
out="$(/bin/bash "$CHECKER" "$tmp/cfg$esc.yml" "$tmp/fleet-reference.md" "$tmp/fleet-ok.md" 2>&1)"
if [ "$(printf '%s' "$out" | tr -d '\000-\037\177')" = "$out" ]; then
  echo "ok: the tethered-success summary is stripped of control/escape bytes"
else
  echo "FAIL: tethered-success summary leaked control/escape bytes (terminal injection)" >&2
  failures=$((failures + 1))
fi

# paths_stripped <output> <file name>...: the output holds no C0 control byte
# other than newline, nor DEL, and still names each file, so a diagnostic that
# stopped printing its paths cannot pass as a sanitized one. Pass one
# diagnostic's line when the output holds several that name the same files.
paths_stripped() {
  ps_out=$1
  shift
  [ "$(printf '%s' "$ps_out" | tr -d '\000-\011\013-\037\177')" = "$ps_out" ] || return 1
  for ps_name in "$@"; do
    case "$ps_out" in
      *"$(printf '%s' "$ps_name" | tr -d '\000-\037\177')"*) ;;
      *) return 1 ;;
    esac
  done
}

# 11c. The coverage diagnostics, which name both paths, on an undocumented
#      option and on a stale row.
cp "$tmp/config-bad.yml" "$tmp/bad$esc.yml"
cp "$tmp/reference-extra.md" "$tmp/ref$esc.md"
out="$(/bin/bash "$CHECKER" "$tmp/bad$esc.yml" "$tmp/ref$esc.md" 2>&1)"
case "$out" in
  *bogus_option*ghost_option* | *ghost_option*bogus_option*)
    if paths_stripped "$out" \
      && paths_stripped "$(printf '%s\n' "$out" | grep bogus_option)" "bad$esc.yml" "ref$esc.md" \
      && paths_stripped "$(printf '%s\n' "$out" | grep ghost_option)" "bad$esc.yml" "ref$esc.md"; then
      echo "ok: the coverage diagnostics name both paths stripped of control/escape bytes"
    else
      echo "FAIL: a coverage diagnostic leaked control/escape bytes (terminal injection) or dropped a path: $(printf '%s' "$out" | tr -d '\000-\011\013-\037\177')" >&2
      failures=$((failures + 1))
    fi
    ;;
  *)
    echo "FAIL: the coverage diagnostics did not both fire: $out" >&2
    failures=$((failures + 1))
    ;;
esac

# 11d. The marked-unset diagnostic, which names both paths too.
cp "$tmp/config-dark-set.yml" "$tmp/dark$esc.yml"
cp "$tmp/reference-unset.md" "$tmp/unset$esc.md"
out="$(/bin/bash "$CHECKER" "$tmp/dark$esc.yml" "$tmp/unset$esc.md" 2>&1)"
case "$out" in
  *"is marked unset"*)
    if paths_stripped "$out" "dark$esc.yml" "unset$esc.md"; then
      echo "ok: the marked-unset diagnostic names both paths stripped of control/escape bytes"
    else
      echo "FAIL: the marked-unset diagnostic leaked control/escape bytes (terminal injection) or dropped a path: $(printf '%s' "$out" | tr -d '\000-\011\013-\037\177')" >&2
      failures=$((failures + 1))
    fi
    ;;
  *)
    echo "FAIL: the marked-unset diagnostic did not fire: $out" >&2
    failures=$((failures + 1))
    ;;
esac

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)" >&2
  exit 1
fi
echo "all check-options-reference tests passed"
