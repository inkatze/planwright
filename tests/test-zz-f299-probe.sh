#!/bin/bash
set -u
LC_ALL=C
export LC_ALL
here=$(cd "$(dirname "$0")" && pwd)
R=$(cd "$here/.." && pwd -P)
t=$(mktemp -d "${TMPDIR:-/tmp}/probe.XXXXXX")
cp "$R/core/compare/step-record/cases/excerpt/files/log.txt" "$t/log.txt"
w=$(mktemp -d "$t/step-record.XXXXXX")
echo "w=$w"
tr '\t' ' ' <"$t/log.txt" >"$w/excerpt.full.0"
tr -d '\000-\010\013-\037\177' <"$w/excerpt.full.0" >"$w/excerpt.full.t"
iconv -c -f UTF-8 -t UTF-8 <"$w/excerpt.full.t" >"$w/excerpt.full.1" 2>/dev/null
cp "$w/excerpt.full.1" "$w/excerpt.full"
od -c "$w/excerpt.full"
for tool in auto none gitleaks; do
  echo "--- screen $tool on excerpt.full"
  PLANWRIGHT_SECRET_SCREEN_TOOL=$tool /bin/sh "$R/scripts/inception-secret-screen.sh" -- "$w/excerpt.full"; echo "rc=$?"
done
cp "$w/excerpt.full" "$t/plain.txt"
echo "--- screen auto on plain.txt"
/bin/sh "$R/scripts/inception-secret-screen.sh" -- "$t/plain.txt"; echo "rc=$?"
echo "--- screen auto on log.txt under w"
cp "$t/log.txt" "$w/log.txt"
/bin/sh "$R/scripts/inception-secret-screen.sh" -- "$w/log.txt"; echo "rc=$?"
echo "--- screen auto on excerpt.full under t"
cp "$t/log.txt" "$t/excerpt.full"
/bin/sh "$R/scripts/inception-secret-screen.sh" -- "$t/excerpt.full"; echo "rc=$?"
echo "--- sh -x screen auto on w/excerpt.full (grep gitleaks, rc)"
/bin/sh -x "$R/scripts/inception-secret-screen.sh" -- "$w/excerpt.full" 2>&1 | grep -n "gitleaks \|rc=\|prc=\|found=\|unreadable=\|exit\|screen_file\|copy_read" | head -60
rm -rf "$t"
exit 1
