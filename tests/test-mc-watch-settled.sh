#!/bin/bash
# Tests for the runner's removal of settled prompt events (scripts/mc-watch.sh
# pass): once an hour a pass drops the pending-prompt events over an hour old
# whose requests are all settled, and keeps a waiting one, a newer one and one
# that cannot be judged, asking the forge nothing.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-watch-settled.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd)
# shellcheck source=tests/lib/poll-until.sh
. "$here/lib/poll-until.sh"

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}
ok() { echo "ok: $1"; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-mc-watch-settled.XXXXXX") || exit 1
tmp=$(cd "$tmp" && pwd -P) || exit 1
# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"
# shellcheck source=tests/lib/mc-watch-fixture.sh
. "$here/lib/mc-watch-fixture.sh"

mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$tmp/gh.log"
exit 1
EOF
chmod +x "$tmp/bin/gh"
PATH="$tmp/bin:$PATH"

setup '[]'
: >"$tmp/gh.log"
mkdir -p "$fleet/streamjson/pw-1"
printf 'dddd4444-0001\tpermission\t1000\tpending\ndddd4444-0002\tpermission\t1000\tanswered\t1001\n' \
  >"$fleet/streamjson/pw-1/journal"
prompt() { # prompt <epoch> <request>: an event naming it, its id in OUT
  mc_run mc-event.sh emit --program alpha --now "$1" -- pending-prompt pw-1 \
    "1 request waiting on a decision: pw-1 $2; fleet-streamjson.sh answer <worker> <id> --allow or --deny settles one"
}
stored() { [ -n "$1" ] && [ -f "$WATCH_EVENTS/$1" ]; }
gone() { [ -n "$1" ] && [ ! -e "$WATCH_EVENTS/$1" ]; }

T=100000
prompt $((T - 7200)) dddd4444-0001
waits=$OUT
prompt $((T - 7200)) dddd4444-0002
settled=$OUT
prompt $((T - 600)) dddd4444-0002
young=$OUT
mc_run mc-event.sh emit --program alpha --now $((T - 7200)) -- pending-prompt pw-1 "names no request"
odd=$OUT
mc_run mc-event.sh emit --program alpha --now $((T - 7200)) -- merge-ready acme:widgets:12 "a pull request"
other=$OUT

mc_run mc-watch.sh pass --program alpha --now "$T"
check "a pass drops a settled prompt event" gone "$settled"
check "it keeps one whose request still waits" stored "$waits"
check "it keeps one that cannot be judged" stored "$odd"
check "it keeps a settled one under an hour old, which a wake may still be naming" stored "$young"
check "it keeps an event of another kind" stored "$other"
expect_out "and prints what it dropped" "settled${tab}pruned${tab}1"
# The pull request is in the store, so a removal that judged every kind would
# have asked about it.
if grep -q '^pr view 12 ' "$tmp/gh.log"; then
  fail "the removal asked the forge about a pull request"
else
  ok "and asks the forge about no pull request"
fi

mc_run mc-watch.sh pass --program alpha --now $((T + 3500))
check "a pass within the hour does not look again" stored "$young"
expect_no_out "nor prints a line for it" "settled${tab}"
mc_run mc-watch.sh pass --program alpha --now $((T + 3600))
check "the first pass an hour on drops the one now over an hour old" gone "$young"
check "and still keeps the waiting one" stored "$waits"

prompt $((T - 7200)) dddd4444-0002
again=$OUT
mc_run mc-watch.sh pass --program alpha --now "$T"
check "a stamp ahead of the clock does not hold the removal back" gone "$again"

# A follow-up waiting for a prompt event is raised by the pass that drops the
# only one there is, as the event was in the store when the pass began.
setup '[]'
T=300000
mc_run mc-kb.sh init --program alpha
mc_run mc-kb.sh followup add --program alpha --owner mission-control --trigger event:pending-prompt --done operator --text "look at the prompt"
expect_rc "a follow-up on a prompt event is recorded" 0
mkdir -p "$fleet/streamjson/pw-1"
printf 'dddd4444-0002\tpermission\t1000\tanswered\t1001\n' >"$fleet/streamjson/pw-1/journal"
prompt $((T - 7200)) dddd4444-0002
settled=$OUT
mc_run mc-watch.sh pass --program alpha --now "$T"
expect_out "a follow-up is raised for a prompt event the same pass drops" "followup${tab}raised${tab}"
check "and the event is dropped" gone "$settled"

if [ "$failures" -ne 0 ]; then
  echo "test-mc-watch-settled: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-watch-settled: all passed"
