#!/bin/sh
# enforcement-lens.sh — flag a spec requirement whose only enforcement is an
# instruction (doctrine/mechanical-enforcement.md, which states what the lens
# can and cannot see).
#
# Usage: enforcement-lens.sh <bundle-dir>
#
# Prints one tab-separated line per finding: `flag <REQ> <reason>` or
# `open-gap <REQ> <intended code home>`. Exit 0 with no flag, 1 with any flag,
# 2 on a usage error or an input it cannot judge (never a vacuous pass).
# Read-only. Portable: POSIX sh + awk + tr.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

refuse() {
  printf '%s\n' "enforcement-lens: $1" >&2
  exit 2
}

[ "$#" -eq 1 ] || refuse "usage: enforcement-lens.sh <bundle-dir>"
bundle=$1
# In a subshell: a failed redirection on a special builtin ends the shell. Not
# `>&1`, which a shell may skip as a copy onto itself.
(: 3>&1) 2>/dev/null || refuse "its output is closed"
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
    if (match(head, /\[[a-zA-Z +-]*\]$/)) tags = substr(head, RSTART, RLENGTH)
    # Only the ids before the title dash are covered; a parenthetical or the
    # title itself may name another requirement.
    lead = head
    if (match(lead, / (—|–|-) /)) lead = substr(lead, 1, RSTART - 1)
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
  function blot(s) { gsub(/[^\n]/, "x", s); return s }
  # Blots code spans as Markdown pairs them: a run of backticks closes at the
  # next run of its own length, over lines, and an unpaired run is literal.
  # The length is kept, so an offset in the result is one in the text.
  function blot_spans(s,    out, rest, at, run, pos, close_at) {
    out = ""
    while (match(s, /`+/)) {
      at = RSTART; run = RLENGTH
      if (at > 1 && substr(s, at - 1, 1) == "\\") {
        out = out substr(s, 1, at); s = substr(s, at + 1)
        continue
      }
      rest = substr(s, at + run); pos = 0; close_at = 0
      while (match(rest, /`+/)) {
        if (RLENGTH == run) { close_at = pos + RSTART; break }
        pos += RSTART + RLENGTH - 1
        rest = substr(rest, RSTART + RLENGTH)
      }
      out = out substr(s, 1, at - 1)
      pos = close_at ? run + close_at - 1 + run : run
      out = out (close_at ? blot(substr(s, at, pos)) : substr(s, at, pos))
      s = substr(s, at + pos)
    }
    return out s
  }
  function blot_comments(s,    at, len) {
    while ((at = index(s, "<!--")) > 0 && (len = index(substr(s, at), "-->")) > 0)
      s = substr(s, 1, at - 1) blot(substr(s, at, len + 2)) substr(s, at + len + 2)
    return s
  }
  # A code span never crosses a blank line.
  function end_paragraph() {
    block = block para
    prose = prose blot_spans(para)
    para = ""
  }
  function opens_gap(s) { return match(s, /\*\(Open[ \t\n]+gap:/) }
  # Records the gap in the finished bullet, and blots it out of the prose.
  function read_gap(    at, len, tail, inner) {
    if (!opens_gap(prose)) return
    at = RSTART
    len = index(substr(prose, at), ")*") + 1
    tail = substr(prose, at + len)
    sub(/\n.*/, "", tail)
    inner = substr(block, at, len)
    gsub(/[ \t\n]+/, " ", inner)
    if (len == 1 || substr(prose, 1, at - 1) !~ /\n[ \t]+$/ || tail ~ /[^ \t]/ \
      || opens_gap(substr(prose, at + 1)) || (cur in gap_home) \
      || inner !~ /^\*\(Open gap: code home [^;<][^;]*; held today by [^ .<].*\.\)\*$/) {
      gap_bad[cur] = 1
      return
    }
    prose = substr(prose, 1, at - 1) blot(substr(prose, at, len)) substr(prose, at + len)
    sub(/^\*\(Open gap: code home /, "", inner)
    gap_home[cur] = substr(inner, 1, index(inner, "; held today by ") - 1)
  }
  function finish_req() {
    if (cur == "") return
    end_paragraph()
    prose = blot_comments(prose)
    read_gap()
    # The pointer opens a line or follows a sentence, in its dated form: one
    # quoted or described inside a sentence must not hide a live requirement.
    if (prose !~ /(\n[ \t]+|[.*] +)\*\*Superseded-by: REQ-[A-Z][0-9]+\.[0-9]+([^0-9*][^*]*)?\*\*[ \t\n]+\([0-9][0-9][0-9][0-9]-/ \
      && !(cur in live)) { live[cur] = 1; order[++n] = cur }
    last = cur
    cur = block = prose = para = ""
  }
  { sub(/\r$/, "") }
  /^[^ \t]/ {
    finish_req()
    cur = spec_parse_req_bullet_id($0)
    if (/^- / || /^##? /) last = ""
  }
  # A record past the end of its bullet would otherwise be read by nobody.
  cur == "" { if (last != "" && opens_gap(blot_spans($0))) gap_bad[last] = 1; next }
  /^[ \t]*$/ { para = para "\n"; end_paragraph(); next }
  { para = para "\n" $0 }
  END {
    spec_parse__fence_eof()
    finish_req()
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
  0 | 10) ;;
  11) refuse "requirements.md holds no live requirement to judge" ;;
  *) refuse "could not parse requirements.md" ;;
esac

# The canonical echo range (scripts/echo-safety.sh), keeping the stream's own
# tab and newline framing.
if [ -n "$out" ]; then
  printf '%s\n' "$out" | tr -d '\000-\010\013-\037\177\200-\237' || refuse "could not write its output"
fi
[ "$rc" -eq 10 ] || exit 0
printf '%s\n' "enforcement-lens: give each flagged requirement a code home (an automated [test] check that refuses its violation) or an open-gap record on its bullet, *(Open gap: code home <home>; held today by <surface>.)*; see the mechanical-enforcement rule doc" >&2
exit 1
