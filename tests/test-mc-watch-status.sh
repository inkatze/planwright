#!/bin/bash
# Tests for which processes `mc-watch.sh status` takes for a watcher's running
# loop: only one whose argument list is the loop's, however its path is
# spelled, and the same with procfs as through ps.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-mc-watch-status.sh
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
loops=""
cleanup() {
  # shellcheck disable=SC2086 # one pid per word
  [ -z "$loops" ] || kill $loops 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1

# shellcheck source=tests/lib/mission-control-fixture.sh
. "$here/lib/mission-control-fixture.sh"

T=1700000000
tab=$'\t'
wdir=$fleet/mission-control/alpha/watchers
mkdir -p "$wdir"
write_core_defaults </dev/null
printf 'mission_control_programs: [alpha]\n' >"$tracked"

# A stand-in for the loop: it only waits, with no process of its own.
mkdir -p "$tmp/fake" "$tmp/with space" "$tmp/gone"
mkfifo "$tmp/fake/never"
printf '#!/bin/bash\nexec 3<>"%s"\nread -r _ <&3\n' "$tmp/fake/never" >"$tmp/fake/mc-watch.sh"
cp "$tmp/fake/mc-watch.sh" "$tmp/fake/other.sh"
cp "$tmp/fake/mc-watch.sh" "$tmp/with space/mc-watch.sh"
cp "$tmp/fake/mc-watch.sh" "$tmp/gone/mc-watch.sh"

record() { printf '%s\t%s\t%s\tscripts/x.sh\t5m\tlow\n' "$2" "$T" "$1" >"$wdir/$1.1.rec"; }
start() { # start <duty> <command>...: a process recorded as that duty's
  st_duty=$1
  shift
  "$@" >"$tmp/fake/log" 2>&1 &
  loops="$loops $!"
  record "$st_duty" "$!"
}
cd "$tmp/fake" || exit 1
start plain /bin/bash "$tmp/fake/mc-watch.sh" loop --program alpha --slot plain.1
start space /bin/bash "$tmp/with space/mc-watch.sh" loop --program alpha --slot space.1
start joined /bin/bash "$tmp/fake/mc-watch.sh" "loop --program" alpha --slot joined.1
start slot /bin/bash "$tmp/fake/mc-watch.sh" loop --program alpha --slot other.1
start program /bin/bash "$tmp/fake/mc-watch.sh" loop --program beta --slot program.1
start more /bin/bash "$tmp/fake/mc-watch.sh" loop --program alpha --slot more.1 more
start more-empty /bin/bash "$tmp/fake/mc-watch.sh" loop --program alpha --slot more-empty.1 ""
start fewer /bin/bash "$tmp/fake/mc-watch.sh" loop --program alpha --slot
start script /bin/bash "$tmp/fake/other.sh" loop --program alpha --slot script.1
start relative /bin/bash ./mc-watch.sh loop --program alpha --slot relative.1
start removed /bin/bash "$tmp/gone/mc-watch.sh" loop --program alpha --slot removed.1
record dead 2147483646
record notpid soon

# A loop counts once bash runs it: before that its argument list is this
# shell's own.
waited=0
while :; do
  mc_run mc-watch.sh status --program alpha --now "$T"
  running=$(printf '%s\n' "$OUT" | grep -c "${tab}running${tab}")
  [ "$running" -lt 3 ] && [ "$waited" -lt 50 ] || break
  waited=$((waited + 1))
  sleep 0.1
done
rm -r "$tmp/gone"
mc_run mc-watch.sh status --program alpha --now "$T"
expect_rc "status" 0
if [ -z "$ERR" ]; then ok "status says nothing on stderr"; else fail "status said on stderr: $ERR"; fi

state() { # state <duty> <want> <why>
  sa_got=$(printf '%s\n' "$OUT" | awk -F '\t' -v d="$1" '$2 == d { print $6 }')
  if [ "$sa_got" = "$2" ]; then ok "$3 reads $2"; else fail "$3 reads '$sa_got', not $2"; fi
}
state plain running "the slot's own loop"
state space running "a loop whose path holds a space"
state joined running "one whose arguments only join to the loop's"
state slot stopped "another slot's loop"
state program stopped "another program's loop"
state more stopped "a loop with one more argument"
state more-empty stopped "one with an empty argument more"
state fewer stopped "one with an argument missing"
state script stopped "another script with the loop's arguments"
state relative stopped "a loop named by a relative path"
state removed stopped "a loop whose script is gone"
state dead stopped "a process that is gone"
state notpid stopped "a record with no process"

# ---------------------------------------------------------------------------
# A list no process can be made to show on cue, given to the shell's own read
# in place of procfs: it accepts the loop's exact list alone, and says nothing
# when the process is gone before the read.
# ---------------------------------------------------------------------------
fn=$(awk '/^runs_loop\(\)/ { p = 1 } p { print } p && /^}/ { exit }' "$repo_root/scripts/mc-watch.sh")
[ -n "$fn" ] || fail "runs_loop is not found in mc-watch.sh"
list=$tmp/list
reads() { # reads <want> <why> <function>
  # shellcheck disable=SC2016 # expanded by the shell it is given to
  re_out=$(/bin/bash -c 'set -u; program=alpha; mc_valid_uint() { :; }; '"$3"'; runs_loop "$1" plain.1' sh "$$" 2>&1)
  re_rc=$?
  if [ "$re_rc" -eq "$1" ] && [ -z "$re_out" ]; then ok "$2"; else fail "$2: exit $re_rc, not $1, saying '$re_out'"; fi
}
from_list=$(printf '%s\n' "$fn" | sed "s|/proc/\$1/cmdline|$list|g")
from_gone=$(printf '%s\n' "$fn" | sed "s|<\"/proc/\$1/cmdline\"|<\"$tmp/none/cmdline\"|")
args() { printf '%s\0' /bin/bash "$tmp/fake/mc-watch.sh" loop --program alpha --slot "$1"; }
args plain.1 >"$list"
reads 0 "the loop's list is accepted" "$from_list"
: >"$list"
reads 1 "an empty list is left to the other check" "$from_list"
args plain.1 | head -c 40 >"$list"
reads 1 "and so is one cut short" "$from_list"
printf '%s' "$(args plain.1 | tr '\0' ' ')" >"$list"
reads 1 "and one with no separators" "$from_list"
args plain.10 >"$list"
reads 1 "and another slot's" "$from_list"
reads 1 "a process gone before the read is left to it silently" "$from_gone"

if [ "$failures" -ne 0 ]; then
  echo "test-mc-watch-status: $failures failure(s)" >&2
  exit 1
fi
echo "test-mc-watch-status: all passed"
