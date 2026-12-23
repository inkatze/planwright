#!/bin/bash
# Tests that a panel digest keeps a waiting question when the fleet registry
# cannot be read: no session can then be proved gone, so its row stays.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-panel-registry.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)

# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

tmp=$(mktemp -d) || exit 1
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
  echo "FAIL: mktemp -d produced no usable directory" >&2
  exit 1
fi
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"
# shellcheck source=tests/lib/mc-snapshot-fixture.sh
. "$here/lib/mc-snapshot-fixture.sh"

T=$(date +%s)
setup
mkdir -p "$fleet/attention"
printf 'w-one\tflight:x\tawaiting-input\t%s\tnormal\t\t\tq\tWhich one?\ta|b\n' "$T" >"$fleet/attention/state"
rm -f "$fleet/registry"
mkdir "$fleet/registry"
mc_run mc-panel.sh digest --program alpha --now "$T"
expect_rc "a digest with an unreadable registry" 0
expect_out "says the registry cannot be read" "unreadable${tab}fleet registry"
expect_out "counts the question" "waiting${tab}1"
expect_out "and shows it" "queued${tab}w-one${tab}"
if [ -z "$ERR" ]; then ok "and says nothing on stderr"; else fail "the digest said on stderr: $ERR"; fi

if [ "$failures" -ne 0 ]; then
  echo "test-mc-panel-registry: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-panel-registry: all passed"
