#!/bin/sh
# rule-block.sh — read a doctrine rule doc's rule block and its rule units
# (doctrine/mechanical-enforcement.md, *Rule blocks*, states the format and
# what each reader may rely on).
#
# Usage:
#   rule-block.sh units <doc>
#     One `unit<TAB>heading|row<TAB><text>` line per rule unit, in document
#     order: every heading below the title and every table body row's first
#     cell, outside code fences and outside the `Rule block` section.
#   rule-block.sh entries <doc>
#     The block's records, in block order:
#       rule<TAB><id><TAB><at><TAB>test<TAB><code home><TAB><fixture><TAB><checks>
#       rule<TAB><id><TAB><at><TAB>gap<TAB><intended code home><TAB><held today by><TAB><checks>
#       rule<TAB><id><TAB><at><TAB>malformed<TAB><gap text><TAB>-<TAB><checks>
#       exempt<TAB><at><TAB><why>
#     `malformed` is a gap record not in the open-gap form; a reader treats
#     it as an unenforced rule, never as a gap it can name.
#
# Exit 0 on a parse; 2 on a usage error or a doc it cannot read (missing,
# unreadable, NUL-bearing, a code fence left open, two units with the same
# text) and, for `entries`, a block that is absent, repeated, or not in the
# grammar. A refusal prints nothing on stdout. Read-only. POSIX sh + awk.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

refuse() {
  printf '%s\n' "rule-block: $1" >&2
  exit 2
}

[ "$#" -eq 2 ] || refuse "usage: rule-block.sh units|entries <doc>"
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
    print msg > "/dev/stderr"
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
  /^```/ {
    if (!in_fence) {
      in_fence = 1
      fence_line = NR
      info = $0
      sub(/^`+/, "", info)
      if (trim(info) == "planwright-rules") {
        blocks++
        if (blocks > 1) more_blocks = 1
        in_block = 1
      }
    } else {
      in_fence = 0
      if (in_block) { flush(); in_block = 0 }
    }
    next
  }
  in_fence && in_block {
    if ($0 ~ /^[ \t]*$/) { flush(); next }
    if ($0 ~ /[\001-\010\011\013-\037\177]/) fail("line " NR " of the rule block holds a tab or control byte")
    if (match($0, /^[a-z]+: /) == 0) fail("line " NR " of the rule block is not a key: value line")
    key = substr($0, 1, RLENGTH - 2)
    value = trim(substr($0, RLENGTH + 1))
    if (key !~ /^(rule|at|checks|test|fixture|gap|exempt|why)$/) fail("unknown key '\''" key "'\'' at line " NR " of the rule block")
    if (rec_type == "") {
      if (key != "rule" && key != "exempt") fail("line " NR " of the rule block starts a record with " key ", not rule or exempt")
      rec_type = key
    }
    if (key in val) fail("key '\''" key "'\'' given twice in one record (line " NR ")")
    val[key] = value
    next
  }
  in_fence { next }
  /^#+[ \t]/ {
    in_table = 0
    level = match($0, /[^#]/) - 1
    text = $0
    sub(/^#+[ \t]+/, "", text)
    sub(/[ \t]+#+[ \t]*$/, "", text)
    text = trim(text)
    in_block_section = (text == "Rule block")
    if (level > 1 && !in_block_section) add_unit("heading", text)
    next
  }
  /^[ \t]*\|/ {
    row++
    if (!in_table) { in_table = 1; row = 1; header_ok = 1 }
    if (row == 2 && $0 !~ /^[ \t]*\|[ \t:|-]+$/) header_ok = 0
    if (row >= 3 && header_ok && !in_block_section) {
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
    if (in_fence) fail("a code fence left open at line " fence_line)
    if (ENVIRON["VERB"] == "units") {
      for (i = 1; i <= nu; i++) print units[i]
      exit 0
    }
    if (blocks == 0) fail("no planwright-rules block (a fenced block under ## Rule block)")
    if (more_blocks) fail("more than one planwright-rules block")
    for (i = 1; i <= nr; i++) print recs[i]
  }
' <"$doc")
rc=$?
if [ "$rc" -ne 0 ]; then
  printf '%s\n' "rule-block: $(spec_parse_printable "$doc") cannot be read as a rule doc" >&2
  exit 2
fi
[ -z "$out" ] || printf '%s\n' "$out"
