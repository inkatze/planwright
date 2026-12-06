#!/bin/sh
# rule-block.sh — read a doctrine rule doc's rule units and the records of the
# rule file beside it (doctrine/mechanical-enforcement.md, *Rule blocks*,
# states the format and what each reader may rely on).
#
# Usage:
#   rule-block.sh units <doc>
#     One `unit<TAB>heading|row<TAB><text>` line per rule unit, in document
#     order: every heading below the title and every table body row's first
#     cell, outside the shared lexer's fences (column-0 backticks, no tilde).
#   rule-block.sh entries <rule-file>
#     The rule file's records, in file order:
#       rule<TAB><id><TAB><at><TAB>test<TAB><code home><TAB><fixture><TAB><checks>
#       rule<TAB><id><TAB><at><TAB>gap<TAB><intended code home><TAB><held today by><TAB><checks>
#       rule<TAB><id><TAB><at><TAB>malformed<TAB><gap text><TAB>-<TAB><checks>
#       exempt<TAB><at><TAB><why>
#     `malformed` is a gap record not in the open-gap form; a reader treats
#     it as an unenforced rule, never as a gap it can name.
#
# Exit 0 on a parse; 2 on a usage error or a file it cannot read (missing,
# unreadable, NUL-bearing) and, for `units`, a code fence left open, two
# units with the same text, or a unit holding a tab or control byte, and, for
# `entries`, a rule file holding no record or a line outside the grammar. A refusal prints nothing on stdout, and its
# stderr carries no control byte from either file.
# Read-only. POSIX sh + awk.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

refuse() {
  printf '%s\n' "rule-block: $1" >&2
  exit 2
}

[ "$#" -eq 2 ] || refuse "usage: rule-block.sh units <doc> | entries <rule-file>"
verb=$1
doc=$2
case $verb in
  units | entries) ;;
  *) refuse "unknown verb (units or entries)" ;;
esac

script_dir=$(cd "$(dirname "$0")" && pwd) || refuse "cannot locate its own directory"
[ -r "$script_dir/spec-parse.sh" ] || refuse "required helper spec-parse.sh missing or unreadable"
# shellcheck source=scripts/spec-parse.sh
. "$script_dir/spec-parse.sh" || exit 2

spec_parse__readable "$doc" || exit 2
spec_parse__nul_screen "$doc" || exit 2

# The doc reaches awk on stdin, never as an operand: awk reads an operand
# holding `=` as an assignment.
out=$(VERB=$verb awk '
  function fail(msg) {
    # The message holds doc or rule-file text; the shell sanitizes it.
    printf "%s", msg
    failed = 1
    exit 2
  }
  function trim(s) {
    sub(/^[ \t]+/, "", s)
    sub(/[ \t]+$/, "", s)
    return s
  }
  function add_unit(kind, text) {
    if (text == "") return
    # A unit is the last field of a tab-separated line, and an at, whose line
    # holds no control byte, could never name one that held either.
    if (text ~ /[\001-\037\177]/) fail("unit '\''" text "'\'' holds a tab or control byte; an at could not name it")
    if (text in unit_seen) fail("two units read '\''" text "'\''; an at could not tell them apart")
    unit_seen[text] = 1
    units[++nu] = "unit\t" kind "\t" text
  }
  function flush(    id, home, held, inner, at_pos, arm, f1, f2) {
    if (rec_type == "") return
    if (rec_type == "rule") {
      id = val["rule"]
      if (id !~ /^[a-z0-9][a-z0-9-]*$/ || length(id) > 64)
        fail("rule id '\''" id "'\'' is outside the grammar ^[a-z0-9][a-z0-9-]*$ (at most 64)")
      if (id in ids) fail("rule id " id " appears twice")
      ids[id] = 1
      if (!("at" in val) || val["at"] == "") fail("rule " id " has no at")
      if (!("checks" in val) || val["checks"] == "") fail("rule " id " has no checks")
      if ("exempt" in val || "why" in val) fail("rule " id " carries an exempt record'\''s key")
      if (("test" in val) && ("gap" in val)) fail("rule " id " has both a test and a gap")
      if (!("test" in val) && !("gap" in val)) fail("rule " id " has neither a test nor a gap")
      if (("fixture" in val) && !("test" in val)) fail("rule " id " has a fixture but no test")
      if ("test" in val) {
        if (!("fixture" in val) || val["fixture"] == "") fail("rule " id "'\''s test has no fixture")
        arm = "test"; f1 = val["test"]; f2 = val["fixture"]
      } else {
        inner = val["gap"]
        if (inner ~ /^\*\(Open gap: code home [^;<][^;]*; held today by [^ <].*\.\)\*$/ \
            && index(inner, ")*") == length(inner) - 1 && index(substr(inner, 3), "*(") == 0) {
          sub(/^\*\(Open gap: code home /, "", inner)
          at_pos = index(inner, "; held today by ")
          home = substr(inner, 1, at_pos - 1)
          held = substr(inner, at_pos + 16)
          sub(/\.\)\*$/, "", held)
          arm = "gap"; f1 = home; f2 = held
        } else {
          arm = "malformed"; f1 = val["gap"]; f2 = "-"
        }
      }
      recs[++nr] = "rule\t" id "\t" val["at"] "\t" arm "\t" f1 "\t" f2 "\t" val["checks"]
    } else {
      for (k in val) if (k != "exempt" && k != "why") fail("exempt " val["exempt"] " carries the key '\''" k "'\''")
      if (val["exempt"] == "") fail("an exempt record names no unit")
      if (!("why" in val) || val["why"] == "") fail("exempt " val["exempt"] " has no why")
      recs[++nr] = "exempt\t" val["exempt"] "\t" val["why"]
    }
    rec_type = ""
    split("", val)
  }
  { sub(/\r$/, "") }
  ENVIRON["VERB"] == "entries" {
    if ($0 ~ /^[ \t]*$/) { flush(); next }
    if ($0 ~ /^#/) next
    if ($0 ~ /[\001-\010\011\013-\037\177]/) fail("line " NR " of the rule file holds a tab or control byte")
    # An empty value reaches its record'\''s own checks below.
    if ($0 !~ /^[a-z]+:( |$)/) fail("line " NR " of the rule file is not a key: value line")
    key = substr($0, 1, index($0, ":") - 1)
    value = trim(substr($0, length(key) + 2))
    if (key !~ /^(rule|at|checks|test|fixture|gap|exempt|why)$/) fail("unknown key '\''" key "'\'' at line " NR " of the rule file")
    if (rec_type == "") {
      if (key != "rule" && key != "exempt") fail("line " NR " of the rule file starts a record with " key ", not rule or exempt")
      rec_type = key
    }
    if (key in val) fail("key '\''" key "'\'' given twice in one record (line " NR ")")
    val[key] = value
    next
  }
  # A rule file has no fences: its lines never reach the lexer below.
'"$spec_parse_awk_fence"'
  /^#+[ \t]/ {
    in_table = 0
    level = match($0, /[^#]/) - 1
    text = $0
    sub(/^#+[ \t]+/, "", text)
    sub(/[ \t]+#+[ \t]*$/, "", text)
    text = trim(text)
    if (level > 1) add_unit("heading", text)
    next
  }
  /^[ \t]*\|/ {
    # A fence between two pipe lines ends the table: the lexer skips the
    # fence, so the two are no longer on adjacent lines.
    if (in_table && NR != table_nr + 1) in_table = 0
    table_nr = NR
    row++
    if (!in_table) { in_table = 1; row = 1; header_ok = 1 }
    if (row == 2 && $0 !~ /^[ \t]*\|[ \t:|-]+$/) header_ok = 0
    if (row >= 3 && header_ok) {
      cell = $0
      gsub(/\\\|/, "\001", cell)
      sub(/^[ \t]*\|/, "", cell)
      sub(/\|.*$/, "", cell)
      gsub(/\001/, "\\|", cell)
      add_unit("row", trim(cell))
    }
    next
  }
  { in_table = 0 }
  END {
    if (failed) exit 2
    if (ENVIRON["VERB"] == "units") {
      if (spec_parse__fence) fail("a code fence left open at line " spec_parse__fence_line)
      for (i = 1; i <= nu; i++) print units[i]
      exit 0
    }
    flush()
    if (failed) exit 2
    if (nr == 0) fail("the rule file holds no record")
    for (i = 1; i <= nr; i++) print recs[i]
  }
' <"$doc")
rc=$?
if [ "$rc" -ne 0 ]; then
  [ -z "$out" ] || printf '%s\n' "rule-block: $(spec_parse_printable "$out")" >&2
  what="a rule doc"
  [ "$verb" = units ] || what="a rule file"
  printf '%s\n' "rule-block: $(spec_parse_printable "$doc") cannot be read as $what" >&2
  exit 2
fi
[ -z "$out" ] || printf '%s\n' "$out"
