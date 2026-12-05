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
# usage error, a relative or missing root, a version it cannot read, or no
# sha-256 tool. Read-only. POSIX sh.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

refuse() {
  printf '%s\n' "doctrine-digest: $1" >&2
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
  sha() { sha256sum | awk '{ print $1 }'; }
elif command -v shasum >/dev/null 2>&1; then
  sha() { shasum -a 256 | awk '{ print $1 }'; }
else
  refuse "no sha-256 tool (sha256sum or shasum)"
fi

printf 'version\t%s\n' "$version"
for f in "$root"/doctrine/*.md; do
  [ -f "$f" ] || continue
  name=${f##*/}
  name=${name%.md}
  [ "$name" != README ] || continue
  case $name in *[!a-z0-9-]*) refuse "a doctrine doc name outside [a-z0-9-]: $name" ;; esac
  d=$(sha <"$f") || refuse "cannot digest $name"
  printf '%s\n' "$d" | grep -Eq '^[0-9a-f]{64}$' || refuse "cannot digest $name"
  # The doc's checks are part of it: digesting the two digests keeps a byte
  # moved between the doc and its rule file from going unseen.
  if [ -f "${f%.md}.rules" ]; then
    r=$(sha <"${f%.md}.rules") || refuse "cannot digest $name.rules"
    d=$(printf '%s %s\n' "$d" "$r" | sha) || refuse "cannot digest $name"
    printf '%s\n' "$d" | grep -Eq '^[0-9a-f]{64}$' || refuse "cannot digest $name"
  fi
  printf 'doc\t%s\t%s\n' "$name" "$d"
done
