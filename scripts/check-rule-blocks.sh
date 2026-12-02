#!/bin/sh
# check-rule-blocks.sh — every rule of the operator-facing doctrine is listed
# in its doc's rule block with its test or an open gap (core-rewrite
# REQ-A1.7), so a doc that gains a rule its block does not list fails here.
#
# Usage: check-rule-blocks.sh [--doctrine-dir <dir>]
#
# Judges, with `enforcement-lens.sh --doc`, the docs REQ-A1.7 names (each must
# exist and carry a block) and every other doc in the doctrine directory that
# carries one. Test arms resolve against this checkout. Prints `ok <doc>` per
# clean doc and `<doc>: <finding>` per finding; exit 0 clean, 1 on any
# finding, 2 on a usage error.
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

required="interaction-style tower-comms human-gates"
docs=$required
for f in "$dir"/*.md; do
  [ -f "$f" ] || continue
  name=${f##*/}
  name=${name%.md}
  case " $docs " in *" $name "*) continue ;; esac
  grep -q '^```[[:space:]]*planwright-rules[[:space:]]*$' "$f" && docs="$docs $name"
done

findings=0
for name in $docs; do
  f=$dir/$name.md
  if [ ! -f "$f" ]; then
    printf '%s\n' "$name: the doc is missing"
    findings=1
    continue
  fi
  if ! grep -q '^```[[:space:]]*planwright-rules[[:space:]]*$' "$f"; then
    printf '%s\n' "$name: no planwright-rules block (every rule of this doc must be listed with its test or an open gap)"
    findings=1
  fi
  out=$(/bin/sh "$script_dir/enforcement-lens.sh" --doc "$f" --root "$root" 2>&1)
  rc=$?
  case $rc in
    0) printf '%s\n' "ok $name" ;;
    *)
      printf '%s\n' "$out" | grep -v '^open-gap	' | sed "s|^|$name: |"
      findings=1
      ;;
  esac
done
exit "$findings"
