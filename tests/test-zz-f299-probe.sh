#!/bin/bash
set -u
LC_ALL=C
export LC_ALL
here=$(cd "$(dirname "$0")" && pwd)
R=$(cd "$here/.." && pwd -P)
t=$(mktemp -d "${TMPDIR:-/tmp}/probe.XXXXXX")
cp "$R/core/compare/step-record/cases/excerpt/files/log.txt" "$t/log.txt"
echo "uname: $(uname -a)"
echo "PATH=$PATH"
echo "gitleaks: $(command -v gitleaks || echo none)"
command -v gitleaks >/dev/null && gitleaks version 2>&1
echo "iconv: $(command -v iconv)"; iconv --version 2>&1 | head -1
echo "--- screen auto"
/bin/sh "$R/scripts/inception-secret-screen.sh" -- "$t/log.txt"; echo "rc=$?"
echo "--- screen none"
PLANWRIGHT_SECRET_SCREEN_TOOL=none /bin/sh "$R/scripts/inception-secret-screen.sh" -- "$t/log.txt"; echo "rc=$?"
echo "--- screen gitleaks"
PLANWRIGHT_SECRET_SCREEN_TOOL=gitleaks /bin/sh "$R/scripts/inception-secret-screen.sh" -- "$t/log.txt"; echo "rc=$?"
echo "--- excerpt shell"
(cd "$t" && HOME=$t TMPDIR=$t /bin/bash "$R/scripts/step-record-shell.sh" excerpt log.txt | od -c | head)
echo "--- sh -x screen auto (tail)"
/bin/sh -x "$R/scripts/inception-secret-screen.sh" -- "$t/log.txt" 2>&1 | tail -80
rm -rf "$t"
exit 1
