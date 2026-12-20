#!/bin/bash
set -u
LC_ALL=C
export LC_ALL
here=$(cd "$(dirname "$0")" && pwd)
R=$(cd "$here/.." && pwd -P)
t=$(mktemp -d "${TMPDIR:-/tmp}/probe.XXXXXX")
mkdir "$t/home" "$t/cwd"
cp "$R/core/compare/step-record/cases/excerpt/files/log.txt" "$t/cwd/log.txt"
run() { (cd "$t/cwd" && env -i PATH="$PATH" LC_ALL=C HOME="$t/home" TMPDIR="$t/home" "$@"); }
echo "--- gitleaks version, fresh HOME"
run gitleaks version; echo "rc=$?"
echo "--- mise which gitleaks, fresh HOME"
run mise which gitleaks; echo "rc=$?"
for tool in auto none gitleaks; do
  echo "--- screen $tool, fresh HOME"
  run env PLANWRIGHT_SECRET_SCREEN_TOOL=$tool /bin/sh "$R/scripts/inception-secret-screen.sh" -- log.txt; echo "rc=$?"
done
echo "--- excerpt, fresh HOME"
run /bin/bash "$R/scripts/step-record-shell.sh" excerpt log.txt; echo "rc=$?"
echo "--- sh -x screen auto, fresh HOME"
run /bin/sh -x "$R/scripts/inception-secret-screen.sh" -- log.txt 2>&1 | grep -v "^++* \[ \|^+ [a-z_]*=[0-9]*$" | head -120
rm -rf "$t"
exit 1
