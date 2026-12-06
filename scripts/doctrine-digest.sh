#!/bin/sh
# doctrine-digest.sh — the installed planwright version and a digest per
# doctrine doc, the signal a program compares to know which docs changed with
# an update (core-rewrite D-33). scripts/mc-panel.sh install records these
# digests and raises a doctrine-changed event naming the docs that differ.
#
# Usage: doctrine-digest.sh [--root <dir>]
#   <dir> is a planwright copy (default: the copy this script belongs to).
#
# Prints:
#   version<TAB><version>
#   doc<TAB><name><TAB><sha-256 of the doc>
# one doc line per doctrine/<name>.md, the index (README.md) excluded, sorted
# by name. A doc with a rule file beside it (<name>.rules) digests both: the
# sha-256 of the line `<doc sha-256> <rule-file sha-256>`. Exit 0; 2 on a
# usage error, a relative or missing root, a version it cannot read, no
# sha-256 tool, a doc name outside [a-z0-9-], or a file it cannot digest. A
# copy with no doctrine doc prints the version alone. Read-only. POSIX sh.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

# A refusal can name a file or a path, whose bytes are whatever the directory
# holds; the range is scripts/echo-safety.sh's.
refuse() {
  printf 'doctrine-digest: %s\n' "$(printf '%s' "$1" | tr -d '\000-\037\177\200-\237')" >&2
  exit 2
}

script_dir=$(cd "$(dirname "$0")" && pwd) || refuse "cannot locate its own directory"
root=$script_dir/..
if [ "$#" -eq 2 ] && [ "$1" = --root ]; then
  case $2 in /*) root=$2 ;; *) refuse "--root must be an absolute path" ;; esac
elif [ "$#" -ne 0 ]; then
  refuse "usage: doctrine-digest.sh [--root <dir>]"
fi
root=$(cd -P -- "$root" && pwd -P) || refuse "the planwright root is no directory"

manifest=$root/.claude-plugin/plugin.json
version=$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$manifest" | head -n 1)
printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?$' \
  || refuse "no version can be read at $manifest"

if command -v sha256sum >/dev/null 2>&1; then
  sha() { sha256sum "$@"; }
elif command -v shasum >/dev/null 2>&1; then
  sha() { shasum -a 256 "$@"; }
else
  refuse "no sha-256 tool (sha256sum or shasum)"
fi

# One sha-256 run over every doc and rule file, since a run per file made the
# install check slow. Names are checked first, so each operand is a plain
# name inside the doctrine directory.
# A doc's rule file follows it directly in the operand list; the pairing
# below relies on that order.
set --
for f in "$root"/doctrine/*.md; do
  [ -f "$f" ] || continue
  name=${f##*/}
  name=${name%.md}
  [ "$name" != README ] || continue
  case $name in *[!a-z0-9-]*) refuse "a doctrine doc name outside [a-z0-9-]: $name" ;; esac
  set -- "$@" "$name.md"
  # A rule file that is a link or no regular file is refused: left out, its
  # doc would digest as one with no rule file, and a link's target can sit
  # outside the doctrine directory.
  if [ -L "${f%.md}.rules" ]; then
    refuse "cannot digest $name.rules (a symbolic link)"
  elif [ -e "${f%.md}.rules" ]; then
    [ -f "${f%.md}.rules" ] || refuse "cannot digest $name.rules (not a regular file)"
    set -- "$@" "$name.rules"
  fi
done
sums=""
if [ "$#" -gt 0 ]; then
  sums=$(cd "$root/doctrine" && sha -- "$@") || refuse "cannot digest the doctrine"
fi
printf 'version\t%s\n' "$version"
# One line per doc, in operand order: `doc <name> <digest>`, or for a doc with
# a rule file `pair <name> <doc digest> <rule-file digest>`, digested below.
# The doc's checks are part of it: digesting the two digests keeps a byte
# moved between the doc and its rule file from going unseen. A file with no
# digest line prints `missing <file>`.
lines=$(printf '%s\n' "$sums" | awk -v ops="$*" '
  NF == 2 && length($1) == 64 && $1 ~ /^[0-9a-f]+$/ { f = $2; sub(/^\*/, "", f); d[f] = $1 }
  END {
    n = split(ops, op, " ")
    for (i = 1; i <= n; i++) {
      if (op[i] ~ /\.rules$/) continue
      name = op[i]; sub(/\.md$/, "", name)
      if (!(op[i] in d)) { print "missing\t" op[i]; continue }
      r = name ".rules"
      if (i < n && op[i + 1] == r) {
        if (!(r in d)) { print "missing\t" r; continue }
        print "pair\t" name "\t" d[op[i]] "\t" d[r]
      } else print "doc\t" name "\t" d[op[i]]
    }
  }') || refuse "cannot digest the doctrine"
old_ifs=$IFS
IFS='
'
for line in $lines; do
  IFS=$old_ifs
  case $line in
    missing*) refuse "cannot digest ${line#*	}" ;;
    pair*)
      rest=${line#*	}
      name=${rest%%	*}
      rest=${rest#*	}
      d=$(printf '%s %s\n' "${rest%%	*}" "${rest#*	}" | sha | awk '{ print $1 }') || refuse "cannot digest $name"
      printf '%s\n' "$d" | grep -Eq '^[0-9a-f]{64}$' || refuse "cannot digest $name"
      printf 'doc\t%s\t%s\n' "$name" "$d"
      ;;
    *) printf '%s\n' "$line" ;;
  esac
done
IFS=$old_ifs
