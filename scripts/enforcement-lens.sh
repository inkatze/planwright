#!/usr/bin/env bash
# enforcement-lens.sh — flag a spec requirement whose only enforcement is an
# instruction (doctrine/mechanical-enforcement.md).
#
# Usage: enforcement-lens.sh <bundle-dir>
#
# Prints one tab-separated line per finding: `flag <REQ> <reason>` or
# `open-gap <REQ> <intended code home>`. Exit 0 with no flag, 1 with any flag,
# 2 on a usage error or an input it cannot judge (never a vacuous pass).
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

refuse() {
  printf 'enforcement-lens: %s\n' "$1" >&2
  exit 2
}

[ "$#" -eq 1 ] || refuse "usage: enforcement-lens.sh <bundle-dir>"
bundle=$1
[ -d "$bundle" ] || refuse "the bundle directory does not exist"
req_file="$bundle/requirements.md"
spec_file="$bundle/test-spec.md"
[ -f "$req_file" ] && [ -r "$req_file" ] || refuse "the bundle has no readable requirements.md"
[ -f "$spec_file" ] && [ -r "$spec_file" ] || refuse "the bundle has no readable test-spec.md"

# The instruction-prose wording is matched against each verification entry's
# lowercased body: an automated check that only reads what a skill or doc says
# verifies the instruction, not the behaviour it asks for.
out="$(awk -v ts="$spec_file" -v rq="$req_file" '
  function flush_entry(    h, tags, auto, prose, id) {
    if (!in_entry) return
    in_entry = 0
    h = head
    tags = ""
    if (match(h, /\[[a-zA-Z +-]*\][ \t]*$/)) {
      tags = substr(h, RSTART, RLENGTH)
      sub(/[ \t]*$/, "", tags)
      h = substr(h, 1, RSTART - 1)
    }
    auto = (tolower(tags) ~ /(^|[^a-z])test([^a-z]|$)/)
    prose = (tolower(body) ~ /structural guard|skill prose|skill body|skill text|skill.s prose|instructions? alone|remembers? (an|the|its) instruction/)
    while (match(h, /REQ-[A-Z][0-9]+\.[0-9]+/)) {
      id = substr(h, RSTART, RLENGTH)
      h = substr(h, RSTART + RLENGTH)
      covered[id] = 1
      seen_tags[id] = (seen_tags[id] == "" ? tags : seen_tags[id] " " tags)
      if (auto && !prose) clean_test[id] = 1
      else if (auto) prose_test[id] = 1
    }
  }
  function close_gap(    inner) {
    if (!in_gap) return
    in_gap = 0
    inner = gap_text
    sub(/^[ \t]*\*\(Open gap:[ \t]*/, "", inner)
    if (inner !~ /\)\*[ \t]*$/) { gap_bad[cur] = 1; return }
    sub(/\)\*[ \t]*$/, "", inner)
    if (inner !~ /^code home [^;]+; held today by .+\.$/) { gap_bad[cur] = 1; return }
    inner = substr(inner, 11)
    gap_home[cur] = substr(inner, 1, index(inner, "; held today by ") - 1)
  }
  function finish_req() {
    if (cur == "") return
    close_gap()
    if (!superseded) order[++n] = cur
    cur = ""
  }
  FILENAME == ts {
    if ($0 ~ /^#/) flush_entry()
    if ($0 ~ /^### /) { in_entry = 1; head = $0; body = ""; next }
    if (in_entry) body = body " " $0
    next
  }
  FILENAME == rq {
    if ($0 ~ /^- \*\*REQ-[A-Z][0-9]+\.[0-9]+\*\*/) {
      finish_req()
      match($0, /REQ-[A-Z][0-9]+\.[0-9]+/)
      cur = substr($0, RSTART, RLENGTH)
      superseded = 0
    } else if ($0 ~ /^[^ \t]/) {
      finish_req()
      next
    }
    if (cur == "") next
    if ($0 ~ /\*\*Superseded-by:/) superseded = 1
    if (in_gap) {
      gap_text = gap_text " " $0
      if ($0 ~ /\)\*/) close_gap()
    } else if ($0 ~ /^[ \t]*\*\(Open gap:/) {
      if (cur in gap_home || cur in gap_bad) gap_bad[cur] = 1
      in_gap = 1
      gap_text = $0
      if ($0 ~ /\)\*/) close_gap()
    }
  }
  END {
    flush_entry()
    finish_req()
    if (n == 0) exit 3
    flags = 0
    for (i = 1; i <= n; i++) {
      id = order[i]
      if (id in gap_bad) {
        print "flag\t" id "\tmalformed open-gap record (the form is *(Open gap: code home <home>; held today by <surface>.)*)"
        flags++
      } else if (id in gap_home) {
        print "open-gap\t" id "\t" gap_home[id]
      } else if (!(id in covered)) {
        print "flag\t" id "\tno verification entry in test-spec.md"
        flags++
      } else if (id in clean_test) {
        continue
      } else if (id in prose_test) {
        print "flag\t" id "\tits automated check reads instruction prose, not the behaviour"
        flags++
      } else {
        print "flag\t" id "\tno automated check refuses a violation (verified as " seen_tags[id] ")"
        flags++
      }
    }
    exit (flags > 0 ? 1 : 0)
  }
' "$spec_file" "$req_file")"
rc=$?

case "$rc" in
  0 | 1) ;;
  3) refuse "requirements.md holds no live requirement to judge" ;;
  *) refuse "could not parse the bundle (awk exit $rc)" ;;
esac

[ -n "$out" ] && printf '%s\n' "$out" | tr -d '\000-\010\013-\037\177\200-\237'
if [ "$rc" -eq 1 ]; then
  printf '%s\n' "enforcement-lens: give each flagged requirement a code home (an automated [test] check that refuses its violation) or an open-gap record on its bullet, *(Open gap: code home <home>; held today by <surface>.)*; see the mechanical-enforcement rule doc" >&2
fi
exit "$rc"
