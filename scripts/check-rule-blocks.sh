#!/bin/sh
# check-rule-blocks.sh — every rule of the operator-facing doctrine is listed
# in the rule file beside its doc with its test or an open gap (core-rewrite
# REQ-A1.7), so a doc that gains a rule its rule file does not list fails here.
#
# Usage: check-rule-blocks.sh [--doctrine-dir <dir>]
#
# Judges, with `enforcement-lens.sh --doc`, the docs REQ-A1.7 names (each must
# exist with a <name>.rules beside it) and every other doc in the doctrine
# directory that has one. A rule file with no doc, or that is no regular file,
# fails, and so does any doc holding a planwright-rules block of its own: the
# rule file exists so no session start-loads its words. Test arms resolve
# against this checkout.
# Prints `ok <doc>` per clean doc and `<doc>: <finding>` per finding; exit 0
# clean, 1 on any finding, 2 on a usage error.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

script_dir=$(cd "$(dirname "$0")" && pwd) || exit 2
root=$(cd "$script_dir/.." && pwd) || exit 2
dir=$root/doctrine
if [ "$#" -eq 2 ] && [ "$1" = --doctrine-dir ]; then
  dir=$2
elif [ "$#" -ne 0 ]; then
  printf '%s\n' "check-rule-blocks: usage: check-rule-blocks.sh [--doctrine-dir <dir>]" >&2
  exit 2
fi
[ -d "$dir" ] || {
  printf '%s\n' "check-rule-blocks: no doctrine directory at $dir" >&2
  exit 2
}

# Doc and rule-file text reaches this output through the lens's refusals; tab
# and newline stay, as the line structure.
printable() { tr -d '\000-\010\013-\037\177\200-\237'; }

[ -r "$script_dir/spec-parse.sh" ] || {
  printf '%s\n' "check-rule-blocks: required helper spec-parse.sh missing or unreadable" >&2
  exit 2
}
# shellcheck source=scripts/spec-parse.sh
. "$script_dir/spec-parse.sh" || exit 2

# has_block <doc>: exit 0 when the doc opens a fence whose info string starts
# planwright-rules, 1 when it opens none. The shared lexer decides what a
# fence is: a line that turns its state on is an opener, and the rules ahead
# of the lexer read that line before the lexer skips it.
has_block() {
  # shellcheck disable=SC2016 # awk source, not a shell expansion
  awk '
    { if (cand && spec_parse__fence) found = 1; cand = 0 }
    !spec_parse__fence {
      s = $0
      gsub(/`/, "", s)
      sub(/^[ \t]+/, "", s)
      if (s ~ /^planwright-rules/) cand = 1
    }
  '"$spec_parse_awk_fence"'
    END {
      if (cand && spec_parse__fence) found = 1
      exit !found
    }
  ' <"$1"
}

findings=0
required="interaction-style tower-comms human-gates"
docs=$required
irregular=""
for f in "$dir"/*.rules; do
  # An unmatched glob stays as written and names nothing.
  [ -e "$f" ] || [ -L "$f" ] || continue
  name=${f##*/}
  name=${name%.rules}
  # Names are split on spaces below and printed as line prefixes, so only the
  # rule-id grammar's names are judged.
  case $name in
    "" | *[!a-z0-9-]* | -*)
      printf '%s.rules: the rule-file name is outside the grammar ^[a-z0-9][a-z0-9-]*$\n' "$name" | printable
      findings=1
      continue
      ;;
  esac
  # A directory or a dangling link would leave its doc unjudged if skipped.
  if [ ! -f "$f" ]; then
    printf '%s\n' "$name: $name.rules is not a regular file"
    findings=1
    irregular="$irregular $name"
    continue
  fi
  case " $docs " in *" $name "*) continue ;; esac
  docs="$docs $name"
done

# A doc outside the list below is judged for nothing else, yet a block in it
# is still words its readers load.
for f in "$dir"/*.md; do
  [ -f "$f" ] || continue
  name=${f##*/}
  name=${name%.md}
  case " $docs " in *" $name "*) continue ;; esac
  has_block "$f"
  case $? in
    0)
      printf '%s\n' "$name: the doc carries a planwright-rules block; its rules belong in $name.rules beside it, which no skill loads" | printable
      findings=1
      ;;
    1) ;;
    *)
      printf '%s\n' "$name: the doc cannot be read for a planwright-rules block" | printable
      findings=1
      ;;
  esac
done

for name in $docs; do
  doc_findings=0
  f=$dir/$name.md
  if [ ! -f "$f" ]; then
    if [ -f "$dir/$name.rules" ]; then
      printf '%s\n' "$name: $name.rules has no doc beside it ($name.md)"
    else
      printf '%s\n' "$name: the doc is missing"
    fi
    findings=1
    continue
  fi
  # A block inside the doc is words every session that loads the doc reads.
  has_block "$f"
  case $? in
    0)
      printf '%s\n' "$name: the doc carries a planwright-rules block; its rules belong in $name.rules beside it, which no skill loads"
      doc_findings=1
      findings=1
      ;;
    1) ;;
    *)
      printf '%s\n' "$name: the doc cannot be read for a planwright-rules block"
      doc_findings=1
      findings=1
      ;;
  esac
  case " $irregular " in *" $name "*) continue ;; esac
  if [ ! -f "$dir/$name.rules" ]; then
    printf '%s\n' "$name: no rule file $name.rules (every rule of this doc must be listed there with its test or an open gap)"
    findings=1
    continue
  fi
  out=$(/bin/sh "$script_dir/enforcement-lens.sh" --doc "$f" --root "$root" 2>&1)
  rc=$?
  case $rc in
    0) [ "$doc_findings" -eq 1 ] || printf '%s\n' "ok $name" ;;
    *)
      printf '%s\n' "$out" | grep -v '^open-gap	' | while IFS= read -r line; do
        printf '%s: %s\n' "$name" "$line"
      done | printable
      findings=1
      ;;
  esac
done
exit "$findings"
