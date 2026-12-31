#!/bin/bash
# Every JSON file the plugin ships under config/ is one lint:json parses, so
# a malformed edit fails the lint rather than the first session that reads it.
set -u
unset CDPATH

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TASK="$(awk '/^\[tasks\."lint:json"\]/{f=1; next} f && /^\[/{exit} f' "$REPO_ROOT/mise.toml")"

failures=0
if [ -z "$TASK" ]; then
  echo "FAIL: mise.toml has no lint:json task" >&2
  failures=1
fi
found=0
for f in "$REPO_ROOT"/config/*.json; do
  [ -e "$f" ] || continue
  found=1
  rel="config/${f##*/}"
  if printf '%s\n' "$TASK" | grep -qF "jq . $rel "; then
    echo "ok: lint:json parses $rel"
  else
    echo "FAIL: lint:json does not parse $rel" >&2
    failures=$((failures + 1))
  fi
done
if [ "$found" -eq 0 ]; then
  echo "FAIL: no JSON file under config/ to check" >&2
  failures=$((failures + 1))
fi

[ "$failures" -eq 0 ] || exit 1
echo "all lint:json coverage tests passed"
