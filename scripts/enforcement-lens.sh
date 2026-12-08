#!/bin/sh
# enforcement-lens.sh — flag a spec requirement whose only enforcement is an
# instruction (doctrine/mechanical-enforcement.md, which states what the lens
# can and cannot see).
#
# Usage: enforcement-lens.sh <bundle-dir>
#        enforcement-lens.sh --doc <rule-doc> [--root <dir>]
#
# Prints one tab-separated line per finding, `flag <REQ> <reason>` or
# `open-gap <REQ> <intended code home>`, and one `superseded <REQ> <successor>`
# line per requirement it skips as superseded, printed before the findings so a
# wrong skip is visible. Exit 0 with no flag, 1 with any flag, 2 on a usage
# error or an input it cannot judge (never a vacuous pass; a bundle with no live
# requirement still prints what it skipped).
#
# --doc judges a rule doc against the rule file beside it, <doc>.md's
# <doc>.rules (scripts/rule-block.sh reads both): `flag <unit> <reason>` for a
# heading or table row the rule file does not account for (every unit, with no
# file) or an exempt record naming no unit, `flag <rule id> <reason>` for an
# entry that does not hold (mechanical-enforcement.md's Rule blocks section
# lists each case), `open-gap <rule id> <intended code home>` for each
# well-formed gap. --root is where a test arm's paths resolve (default: the
# doc's directory's parent). The same exit contract; a doc with no unit to
# judge refuses, and so does one whose rule file is a symbolic link.
# Read-only. Portable: POSIX sh + awk + tr.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

refuse() {
  printf '%s\n' "enforcement-lens: $1" >&2
  exit 2
}

if [ "${1:-}" = --doc ]; then
  # The entries are split on newlines below; a gap's `*(` must not glob.
  set -f
  shift
  [ "$#" -ge 1 ] || refuse "usage: enforcement-lens.sh --doc <rule-doc> [--root <dir>]"
  doc=$1
  shift
  root=""
  while [ "$#" -gt 0 ]; do
    case $1 in
      --root)
        { [ "$#" -ge 2 ] && [ -n "$2" ]; } || refuse "--root needs a directory"
        root=$2
        shift 2
        ;;
      *) refuse "usage: enforcement-lens.sh --doc <rule-doc> [--root <dir>]" ;;
    esac
  done
  [ -f "$doc" ] || refuse "the rule doc does not exist"
  [ -n "$root" ] || root=$(cd "$(dirname "$doc")/.." && pwd) || refuse "cannot resolve the doc's root"
  [ -d "$root" ] || refuse "the root is no directory"
  root_real=$(cd -P "$root" && pwd -P) || refuse "cannot resolve the root"
  script_dir=$(cd "$(dirname "$0")" && pwd) || refuse "cannot locate its own directory"
  [ -r "$script_dir/rule-block.sh" ] || refuse "required helper rule-block.sh missing or unreadable"
  units=$(/bin/sh "$script_dir/rule-block.sh" units "$doc") || refuse "cannot read the doc's rule units"
  [ -n "$units" ] || refuse "the doc holds no heading or table row to judge"
  # The rule file sits beside the doc; a doc with none is judged as one
  # listing nothing, so every rule flags.
  case $doc in
    *.md) rules=${doc%.md}.rules ;;
    *) refuse "a rule doc is a .md file" ;;
  esac
  # A link's target can sit outside the doctrine directory and exempt the
  # doc's rules from there.
  [ ! -L "$rules" ] || refuse "the doc's rule file is a symbolic link; a rule file is the file itself"
  if [ -e "$rules" ]; then
    entries=$(/bin/sh "$script_dir/rule-block.sh" entries "$rules") || refuse "cannot parse the doc's rule file"
  else
    entries=""
  fi
  findings=""
  nl='
'
  add() { findings="$findings$1$nl"; }
  # Each test arm's paths: inside the root and present, the code home no
  # instruction, and the fixture naming its code home's file.
  old_ifs=$IFS
  IFS=$nl
  for line in $entries; do
    IFS=$old_ifs
    kind=${line%%"	"*}
    if [ "$kind" = rule ]; then
      rest=${line#*"	"}
      id=${rest%%"	"*}
      rest=${rest#*"	"}
      rest=${rest#*"	"}
      arm=${rest%%"	"*}
      rest=${rest#*"	"}
      f1=${rest%%"	"*}
      rest=${rest#*"	"}
      f2=${rest%%"	"*}
      case $arm in
        gap) add "open-gap	$id	$f1" ;;
        malformed) add "flag	$id	malformed open-gap record (the form is *(Open gap: code home <home>; held today by <surface>.)*)" ;;
        test)
          bad=""
          if [ "$f1" = "$f2" ]; then
            add "flag	$id	its fixture is its code home ($f1); the fixture is the test that drives it"
            bad=1
          fi
          for what in "code home" fixture; do
            p=$f1
            [ "$what" = fixture ] && p=$f2
            # Each segment opens with a letter, digit or underscore, so no
            # segment climbs (..) or is empty.
            case $p in
              "" | [!A-Za-z0-9_]* | */[!A-Za-z0-9_]* | */ | *[!A-Za-z0-9._/-]*) p_ok="" ;;
              *) p_ok=1 ;;
            esac
            if [ -z "$p_ok" ]; then
              add "flag	$id	its $what $p is not a relative path inside the root"
              bad=1
            elif [ -L "$root/$p" ]; then
              add "flag	$id	its $what $p is a symbolic link; a test arm names the file itself"
              bad=1
            elif [ ! -f "$root/$p" ]; then
              add "flag	$id	its $what $p does not exist"
              bad=1
            else
              # The text stays inside the root; a linked directory on the way
              # can still lead out of it.
              case $p in */*) p_dir=$root/${p%/*} ;; *) p_dir=$root ;; esac
              real=$(cd -P "$p_dir" && pwd -P) || real=""
              case $real/ in
                "$root_real"/*) ;;
                *)
                  add "flag	$id	its $what $p resolves outside the root"
                  bad=1
                  ;;
              esac
            fi
          done
          case $f1 in
            *.md) add "flag	$id	an instruction is not a code home: $f1 is a .md file" ;;
            *) if [ -z "$bad" ] && ! grep -qF -- "${f1##*/}" "$root/$f2"; then
              add "flag	$id	its fixture $f2 never names ${f1##*/}"
            fi ;;
          esac
          ;;
      esac
    fi
    IFS=$nl
  done
  IFS=$old_ifs
  # Every entry names a unit, every unit needs an entry, and an exempt unit
  # carries no rule. The units come through the environment and the entries
  # on stdin, so no text passes awk -v, which would rewrite its backslashes.
  more=$(printf '%s\n' "$entries" | ENTRIES_UNITS="$units" awk -F '\t' '
    BEGIN {
      n = split(ENVIRON["ENTRIES_UNITS"], u, "\n")
      for (i = 1; i <= n; i++) {
        split(u[i], f, "\t")
        if (f[3] != "") { unit[f[3]] = 1; order[++nu] = f[3] }
      }
    }
    $1 == "rule" {
      listed[$3] = 1
      if (!($3 in unit)) print "flag\t" $2 "\tits at names no heading or table row of the doc: " $3
    }
    $1 == "exempt" {
      exempt[$2] = 1
      if (!($2 in unit)) print "flag\t" $2 "\tits exempt record names no heading or table row of the doc"
    }
    END {
      for (i = 1; i <= nu; i++) {
        t = order[i]
        if ((t in listed) && (t in exempt)) print "flag\t" t "\tboth exempt and listed"
        else if (!(t in listed) && !(t in exempt)) print "flag\t" t "\tno rule-block entry: the rule is held only by its prose"
      }
    }
  ') || refuse "cannot match the rule file's entries to the doc's units"
  [ -z "$more" ] || findings="$findings$more$nl"
  if [ -n "$findings" ]; then
    printf '%s' "$findings" | tr -d '\000-\010\013-\037\177\200-\237' || refuse "could not write its output"
  fi
  case $findings in
    flag* | *"${nl}flag"*)
      printf '%s\n' "enforcement-lens: give each flagged rule a rule-block entry (its test, or an open gap naming its intended code home), or fix the entry; see the mechanical-enforcement rule doc" >&2
      exit 1
      ;;
  esac
  exit 0
fi

[ "$#" -eq 1 ] || refuse "usage: enforcement-lens.sh <bundle-dir> | --doc <rule-doc> [--root <dir>]"
bundle=$1
[ -d "$bundle" ] || refuse "the bundle directory does not exist"
req_file="$bundle/requirements.md"
spec_file="$bundle/test-spec.md"

script_dir=$(cd "$(dirname "$0")" && pwd) || refuse "cannot locate its own directory"
spec_parse_sh="$script_dir/spec-parse.sh"
if [ ! -f "$spec_parse_sh" ] || [ ! -r "$spec_parse_sh" ]; then
  refuse "required helper spec-parse.sh missing or unreadable"
fi
# shellcheck source=scripts/spec-parse.sh
. "$spec_parse_sh" || exit 2

# The balance probe is also the library's readability and NUL screen.
for part in requirements test-spec; do
  open_at=$(spec_parse_fence_balance "$bundle/$part.md") \
    || refuse "the bundle has no $part.md it can parse (missing, unreadable, NUL-bearing, or a code fence left open${open_at:+ at line $open_at})"
done

# One `<REQ> <clean|prose|none> <tags>` record per verification entry and id.
# The files reach awk on stdin, never as operands or -v values: awk reads an
# operand holding `=` as an assignment and unescapes a -v value.
coverage=$(awk "$spec_parse_awk_fence$spec_parse_awk_grammar"'
  function flush_entry(    lead, tags, kind, n, ids, i) {
    if (!in_entry) return
    in_entry = 0
    sub(/[ \t]+$/, "", head)
    while (sub(/[ \t]*\([^()]*\)$/, "", head)) sub(/[ \t]+$/, "", head)
    tags = ""
    if (match(head, /(\[[a-zA-Z +-]*\][ \t]*)+$/)) tags = substr(head, RSTART, RLENGTH)
    # The record is tab-separated, so a tab left in the tags would cut them.
    gsub(/[ \t]+/, " ", tags)
    # Only the ids before the title dash are covered; a parenthetical or the
    # title itself may name another requirement.
    lead = head
    if (match(lead, /[ \t]—[ \t]/)) lead = substr(lead, 1, RSTART - 1)
    gsub(/\([^()]*\)/, "", lead)
    gsub(/[ \t]+/, " ", body)
    kind = "none"
    if (tolower(tags) ~ /[[+] *test *[]+]/) {
      kind = "clean"
      if (tolower(body) ~ /structural guard|skill prose|skill body|skill text|skill.s prose|instructions? alone|remembers? (an|the|its) instruction/) kind = "prose"
    }
    n = split(spec_parse_req_tokens(lead), ids, " ")
    for (i = 1; i <= n; i++) print ids[i] "\t" kind "\t" tags
  }
  { sub(/\r$/, "") }
  /^##?#? / { flush_entry() }
  /^### / { in_entry = 1; head = $0; body = ""; next }
  in_entry { body = body " " $0 }
  END { spec_parse__fence_eof(); flush_entry() }
' <"$spec_file") || refuse "could not parse test-spec.md"

# Status 10 is "flagged" and 11 "nothing to judge", clear of every awk
# implementation's own failure codes.
out=$(ENFORCEMENT_LENS_COVERAGE="$coverage" awk "$spec_parse_awk_fence$spec_parse_awk_grammar"'
  BEGIN {
    n = split(ENVIRON["ENFORCEMENT_LENS_COVERAGE"], line, "\n")
    for (i = 1; i <= n; i++) {
      split(line[i], f, "\t")
      if (f[1] == "") continue
      covered[f[1]] = 1
      has[f[1], f[2]] = 1
      tag = f[3] == "" ? "[untagged]" : f[3]
      if (index(tags_of[f[1]], tag) == 0) tags_of[f[1]] = tags_of[f[1]] (tags_of[f[1]] == "" ? "" : " ") tag
    }
    n = 0
  }
  function close_gap(    inner, at) {
    in_gap = 0
    inner = gap_text
    gsub(/[ \t]+/, " ", inner)
    sub(/ $/, "", inner)
    if (inner !~ /^ ?\*\(Open gap: code home [^;<][^;]*; held today by [^ <].*\.\)\*$/ || index(inner, ")*") != length(inner) - 1) { bad = 1; return }
    sub(/^ ?\*\(Open gap: code home /, "", inner)
    at = index(inner, "; held today by ")
    home = substr(inner, 1, at - 1)
  }
  function finish_req() {
    if (cur == "") return
    if (in_gap) { in_gap = 0; bad = 1 }
    if (superseded != "") { if (!(cur in skipped)) { skipped[cur] = superseded; skip_order[++m] = cur } }
    else {
      if (!(cur in live)) { live[cur] = 1; order[++n] = cur }
      if (bad || (home != "" && cur in gap_home)) gap_bad[cur] = 1
      if (home != "") gap_home[cur] = home
    }
    cur = ""
  }
  { sub(/\r$/, "") }
  /^[^ \t]/ {
    if (cur != "" && $0 ~ /^\*\(Open gap:/) bad = 1
    finish_req()
    cur = spec_parse_req_bullet_id($0)
    superseded = home = ""
    bad = 0
  }
  cur == "" { next }
  # A record elsewhere than at its line start would be read by nobody: the
  # code spans are dropped first, so a quoted marker or form is not one.
  {
    prose = $0
    gsub(/`[^`]*`/, "", prose)
    if (superseded == "" && match(prose, /\*\*Superseded-by: REQ-[A-Z][0-9]+\.[0-9]+[^0-9]/))
      superseded = substr(prose, RSTART + 17, RLENGTH - 18)
    if (!in_gap && prose ~ /\*\(Open gap:/ && $0 !~ /^[ \t]*\*\(Open gap:/) bad = 1
  }
  in_gap { gap_text = gap_text " " $0 }
  !in_gap && /^[ \t]*\*\(Open gap:/ {
    if (home != "") bad = 1
    in_gap = 1
    gap_text = $0
  }
  # An annotation opening inside the record means the record was never closed.
  in_gap {
    gsub(/\*\(Open gap:/, "", prose)
    if (prose ~ /(^|[ \t])\*\(/) bad = 1
  }
  in_gap && /\)\*/ { close_gap() }
  END {
    spec_parse__fence_eof()
    finish_req()
    for (i = 1; i <= m; i++)
      if (!(skip_order[i] in live)) print "superseded\t" skip_order[i] "\t" skipped[skip_order[i]]
    if (n == 0) exit 11
    for (i = 1; i <= n; i++) {
      id = order[i]
      why = ""
      if (id in gap_bad)
        why = "malformed open-gap record (the form is *(Open gap: code home <home>; held today by <surface>.)*)"
      else if (id in gap_home)
        print "open-gap\t" id "\t" gap_home[id]
      else if (!(id in covered))
        why = "no verification entry in test-spec.md"
      else if ((id, "clean") in has)
        continue
      else if ((id, "prose") in has)
        why = "its automated check reads instruction prose, not the behaviour"
      else
        why = "no automated check refuses a violation (verified as " tags_of[id] ")"
      if (why != "") { print "flag\t" id "\t" why; flags = 1 }
    }
    if (flags) exit 10
  }
' <"$req_file")
rc=$?

case $rc in
  0 | 10 | 11) ;;
  *) refuse "could not parse requirements.md" ;;
esac

# The canonical echo range (scripts/echo-safety.sh), keeping the stream's own
# tab and newline framing.
if [ -n "$out" ]; then
  printf '%s\n' "$out" | tr -d '\000-\010\013-\037\177\200-\237' || refuse "could not write its output"
fi
[ "$rc" -ne 11 ] || refuse "requirements.md holds no live requirement to judge"
[ "$rc" -eq 10 ] || exit 0
printf '%s\n' "enforcement-lens: give each flagged requirement a code home (an automated [test] check that refuses its violation) or an open-gap record on its bullet, *(Open gap: code home <home>; held today by <surface>.)*; see the mechanical-enforcement rule doc" >&2
exit 1
