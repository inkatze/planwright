#!/bin/bash
# Tests for scripts/bounded-run.sh, timeout(1)'s contract for hosts that ship
# neither timeout nor gtimeout (stock macOS), which the guards fall back to.
#
# What is covered:
#   - a command inside its bound returns its own status and output;
#   - a command that ends at once ends the call at once, and no sleep of the
#     bound outlives its runner, with several calls side by side too;
#   - the runner stops no process, so a process group it runs in that becomes
#     orphaned is never hung up;
#   - the bound is the full number of seconds, never cut short nor a second
#     over, slow forks included, and the caller's stdin reaches the command;
#   - an overrun is ended within the bound and reads 124, and the bound takes
#     the command's whole process tree, so a grandchild holding the output
#     pipe cannot keep a command substitution waiting;
#   - -k: a command and its children that ignore TERM are killed after the
#     grace;
#   - a malformed bound (leading zeros included) or a missing command is a
#     usage error (125), and 0 runs the command unbounded;
#   - a terminated runner takes its command's tree with it, leaving nothing
#     running; a KILLed runner's watcher ends it.
#
# Runs standalone under /bin/bash (the bash 3.2 floor), and drives the runner
# under /bin/sh, as the guards do:
#   ./tests/test-bounded-run.sh
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
BR="$here/../scripts/bounded-run.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -r "$BR" ] || fail "scripts/bounded-run.sh is missing"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-bounded-run.XXXXXX") || fail "mktemp -d failed"
trap 'rm -rf "$tmp"' EXIT

br() {
  /bin/sh "$BR" "$@"
}

# alive <pid> — true while the pid names a live, non-zombie process.
alive() {
  kill -0 "$1" 2>/dev/null || return 1
  case $(ps -o stat= -p "$1" 2>/dev/null || awk '{ sub(/.*\) /, ""); print $1 }' "/proc/$1/stat" 2>/dev/null) in
    Z*) return 1 ;;
  esac
  return 0
}

# --- inside the bound: the command's own answer ------------------------------

out=$(br 5 /bin/sh -c 'printf "%s\n" hello; exit 3') && rc=0 || rc=$?
[ "$rc" = 3 ] || fail "in bound: exit $rc, expected the command's own 3"
[ "$out" = hello ] || fail "in bound: output '$out', expected 'hello'"
rc=0
br -k 1 5 true || rc=$?
[ "$rc" = 0 ] || fail "in bound with -k: exit $rc, expected 0"
echo "ok: a command inside its bound returns its own status and output"

# The bound is not cut short by where in a second the run started.
for _ in 1 2 3 4 5; do
  rc=0
  br 2 sleep 1.3 || rc=$?
  [ "$rc" = 0 ] || fail "full bound: a 1.3s command under a 2s bound exited $rc"
done
# Nor does it run a second over.
rc=0
br 2 sleep 2.7 || rc=$?
[ "$rc" = 124 ] || fail "full bound: a 2.7s command under a 2s bound exited $rc, expected 124"
# Nor late when every fork is slow, as on a loaded host: the watcher forks
# one sleep for the whole bound, where a sleep per second would pay each fork.
# Counted, not timed: load would blur any timing margin.
real_sleep=$(command -v sleep) || fail "no sleep on PATH"
mkdir "$tmp/countsleep"
cat >"$tmp/countsleep/sleep" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$tmp/sleeps"
exec "$real_sleep" "\$@"
EOF
chmod +x "$tmp/countsleep/sleep"
rc=0
PATH="$tmp/countsleep:$PATH" /bin/sh "$BR" 2 sleep 30 || rc=$?
[ "$rc" = 124 ] || fail "slow forks: exit $rc, expected 124"
n=$(grep -cx 2 "$tmp/sleeps" || :)
other=$(grep -vx -e 2 -e 30 "$tmp/sleeps" || :)
[ "$n" = 1 ] && [ -z "$other" ] || fail "slow forks: a 2s bound forked these sleeps: $(tr '\n' ' ' <"$tmp/sleeps")"
out=$(printf 'from stdin\n' | br 5 cat)
[ "$out" = 'from stdin' ] || fail "stdin: the command read '$out', not the caller's stdin"
rm -f "$tmp/ran"
# shellcheck disable=SC2016 # expanded by the inner shell
br 5 /bin/sh -c ': >"$1/ran"' _ "$tmp" <&- || :
[ -e "$tmp/ran" ] || fail "closed stdin: the runner failed rather than running the command"
echo "ok: the bound is the full number of seconds and the caller's stdin reaches the command"

# own_group <command> [<arg>...] & — run the command as the leader of a
# process group of its own, whose id is the job's $!, so what it leaves
# running can be counted by group. Background only: it replaces the shell it
# runs in.
own_group() {
  exec perl -e 'setpgrp(0, 0) or die "setpgrp: $!"; exec @ARGV or die "exec: $!"' "$@"
}
# group_left <pgid> — how many processes of that group are running.
group_left() {
  ps -A -o pgid= 2>/dev/null | awk -v g="$1" '$1 == g { n++ } END { print n + 0 }'
}
# group_drained <pgid> <tenths> — wait up to that long for the group to empty.
group_drained() {
  _gd_i=0
  while [ "$(group_left "$1")" != 0 ]; do
    [ "$_gd_i" -lt "$2" ] || return 1
    sleep 0.1
    _gd_i=$((_gd_i + 1))
  done
}
# A long bound, taken from this run's pid and within the runner's six digits:
# anything a call leaves running for the bound outlives every wait below.
bound=$((100000 + $$ % 800000))
# A ps that fails or cannot show groups would count nothing left at all.
own_group sleep 5 &
probe=$!
i=0
while [ "$(group_left "$probe")" != 1 ] && [ "$i" -lt 20 ]; do
  sleep 0.1
  i=$((i + 1))
done
seen=$(group_left "$probe")
kill "$probe"
wait "$probe" 2>/dev/null || :
[ "$seen" = 1 ] || fail "prompt return: ps does not show a running process's group, so a leftover would go uncounted"

# A command that ends at once ends the call at once, and the call leaves
# nothing running: the watcher takes its sleep with it. Each instant command
# is followed by one lasting a moment, by which time the watcher is surely
# asleep. The watcher can be still forking its sleep when an instant command
# ends, a window load widens, so a few lanes of calls run side by side too.
start=$(date +%s)
# shellcheck disable=SC2016 # expanded by the inner shell
own_group /bin/sh -c 'for _ in 1 2 3 4 5 6 7 8; do /bin/sh "$1" "$2" true && /bin/sh "$1" "$2" sleep 0.2 || exit 1; done' _ "$BR" "$bound" &
lead=$!
wait "$lead" || fail "prompt return: a ${bound}s-bounded call failed"
took=$(($(date +%s) - start))
[ "$took" -le 6 ] || fail "prompt return: eight instant and eight brief commands took ${took}s"
# hermetic-exempt: a group id, not a live pid; none is reissued while it has members
group_drained "$lead" 25 || fail "prompt return: $(group_left "$lead") process(es) outlived their runner"
lanes=''
for _ in 1 2 3 4; do
  # shellcheck disable=SC2016 # expanded by the inner shell
  own_group /bin/sh -c 'for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do /bin/sh "$1" "$2" true || exit 1; done' _ "$BR" "$bound" &
  lanes="$lanes $!"
done
for lane in $lanes; do
  wait "$lane" || fail "prompt return: a ${bound}s-bounded true failed in a lane"
done
for lane in $lanes; do
  group_drained "$lane" 25 || fail "prompt return: $(group_left "$lane") process(es) of a lane outlived their runner"
done
echo "ok: a command that ends at once ends the call, and nothing outlives the runner"

# --- nothing of the runner's is ever left stopped --------------------------------

# When a process group becomes orphaned while one of its members is stopped,
# the kernel sends every member SIGHUP, then SIGCONT. The runner shares its
# caller's group (as it does for each test file on macOS CI, under
# scripts/run-tests.sh), so anything it stops takes the caller with it. A
# runner that stops its watcher and reads the process table for the stop, as
# this one once did, is caught inside that read: a ps slowed down for a
# stopped-state read holds the moment open, and its marker orphans the group
# there. A stop made without that read slips past this case. A runner that
# stops nothing finishes first, and the group is orphaned once it has.
real_ps=$(command -v ps) || fail "no ps on PATH"
mkdir "$tmp/slowps" "$tmp/hupgroup"
cat >"$tmp/slowps/ps" <<EOF
#!/bin/sh
case " \$* " in
  *" stat= "*) : >"$tmp/hupgroup/window"; sleep 2 ;;
esac
exec "$real_ps" "\$@"
EOF
chmod +x "$tmp/slowps/ps"
# shellcheck disable=SC2016 # perl and inner-shell source
PATH="$tmp/slowps:$PATH" perl -e '
  my ($dir, $br, $bound) = @ARGV;
  setpgrp(0, 0) or die "setpgrp: $!";
  defined(my $kid = fork) or die "fork: $!";
  if (!$kid) {
    exec "/bin/sh", "-c", q{trap ": >\"$1/hup\"" HUP; /bin/sh "$2" "$3" true; echo "$?" >"$1/rc"}, "_", $dir, $br, $bound;
    die "exec: $!";
  }
  for (1 .. 30) { last if -e "$dir/window" || -s "$dir/rc"; select(undef, undef, undef, 0.1); }
  exit 0;
' "$tmp/hupgroup" "$BR" "$bound" || fail "orphaned group: could not start the group's leader"
i=0
while [ ! -s "$tmp/hupgroup/rc" ] && [ "$i" -lt 100 ]; do
  sleep 0.1
  i=$((i + 1))
done
[ ! -e "$tmp/hupgroup/hup" ] || fail "orphaned group: the runner left a process stopped, and the orphaned group was hung up"
rc=$(cat "$tmp/hupgroup/rc" 2>/dev/null) || rc=none
[ "$rc" = 0 ] || fail "orphaned group: the runner exited $rc, expected the command's own 0"
echo "ok: the runner does not stop its watcher, so an orphaned group it runs in is not hung up"

# --- an overrun: 124, promptly, the whole group ---------------------------------

start=$(date +%s)
rc=0
# shellcheck disable=SC2016 # expanded by the inner shell
out=$(br 1 /bin/sh -c 'sleep 30 & echo "$!" >"$1/grandchild"; wait' _ "$tmp") || rc=$?
took=$(($(date +%s) - start))
[ "$rc" = 124 ] || fail "overrun: exit $rc, expected 124"
[ "$took" -le 6 ] || fail "overrun: took ${took}s past a 1s bound (a grandchild held the output?)"
gc=$(cat "$tmp/grandchild")
i=0
while alive "$gc" && [ "$i" -lt 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
! alive "$gc" || fail "overrun: the grandchild $gc outlived the bound"
echo "ok: an overrun reads 124 within the bound and the bound takes the command's tree"

# --- -k: a command that ignores TERM ----------------------------------------------

start=$(date +%s)
rc=0
# shellcheck disable=SC2016 # expanded by the inner shell
br -k 1 1 /bin/sh -c 'trap "" TERM; sleep 30 & echo "$!" >"$1/stubborn"; wait; sleep 30' _ "$tmp" || rc=$?
took=$(($(date +%s) - start))
[ "$rc" = 124 ] || fail "TERM-ignoring overrun: exit $rc, expected 124"
[ "$took" -le 8 ] || fail "TERM-ignoring overrun: took ${took}s with a 1s grace"
st=$(cat "$tmp/stubborn")
i=0
while alive "$st" && [ "$i" -lt 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
! alive "$st" || fail "TERM-ignoring overrun: its TERM-ignoring child $st outlived the grace"
# A command that dies on TERM inside the grace still has its TERM-ignoring
# child killed once the grace is spent, and the call does not wait on it.
start=$(date +%s)
rc=0
# shellcheck disable=SC2016 # expanded by the inner shell
out=$(br -k 1 1 /bin/sh -c '/bin/sh -c "trap \"\" TERM; exec sleep 30" & echo "$!" >"$1/orphan"; sleep 30' _ "$tmp") || rc=$?
took=$(($(date +%s) - start))
[ "$rc" = 124 ] || fail "TERM-dying overrun: exit $rc, expected 124"
[ "$took" -le 8 ] || fail "TERM-dying overrun: took ${took}s, its TERM-ignoring child held the call"
orph=$(cat "$tmp/orphan")
i=0
while alive "$orph" && [ "$i" -lt 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
! alive "$orph" || fail "TERM-dying overrun: its TERM-ignoring child $orph outlived the grace"
# On a loaded host every ps read is slow. The grace is still about a second:
# one that counted its polls would stretch by the ps time of every poll.
mkdir "$tmp/laggyps"
cat >"$tmp/laggyps/ps" <<EOF
#!/bin/sh
sleep 0.8
exec "$real_ps" "\$@"
EOF
chmod +x "$tmp/laggyps/ps"
start=$(date +%s)
rc=0
# shellcheck disable=SC2016 # expanded by the inner shell
PATH="$tmp/laggyps:$PATH" /bin/sh "$BR" -k 1 1 /bin/sh -c 'trap "" TERM; sleep 30 & echo "$!" >"$1/laggy"; wait; sleep 30' _ "$tmp" || rc=$?
took=$(($(date +%s) - start))
[ "$rc" = 124 ] || fail "slow ps: exit $rc, expected 124"
[ "$took" -le 8 ] || fail "slow ps: took ${took}s with a 1s grace (the grace counted its ps polls)"
lag=$(cat "$tmp/laggy")
i=0
while alive "$lag" && [ "$i" -lt 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
! alive "$lag" || fail "slow ps: the TERM-ignoring child $lag outlived the grace"
echo "ok: -k kills a command that ignores TERM once the grace is spent, however slow ps is"

# --- usage ----------------------------------------------------------------------

for args in '' 'x true' '-1 true' '1.5 true' '08 true' '010 true' '5' '-k x 5 true' '-k 01 5 true' '-k' '-k 1 5'; do
  rc=0
  # shellcheck disable=SC2086 # each case is meant to word-split
  br $args >/dev/null 2>&1 || rc=$?
  [ "$rc" = 125 ] || fail "usage '$args': exit $rc, expected 125"
done
rc=0
br 0 /bin/sh -c 'exit 7' || rc=$?
[ "$rc" = 7 ] || fail "a 0 bound: exit $rc, expected the command's own 7 (0 means unbounded)"
start=$(date +%s)
rc=0
br -k 0 1 /bin/sh -c 'trap "" TERM; sleep 3' || rc=$?
took=$(($(date +%s) - start))
[ "$rc" = 124 ] && [ "$took" -ge 2 ] || fail "a 0 grace: exit $rc after ${took}s, expected 124 with no KILL"
echo "ok: a malformed bound or a missing command is a usage error (125), a 0 bound is unbounded and a 0 grace sends no KILL"

# --- a terminated runner takes its command with it ------------------------------

# shellcheck disable=SC2016 # expanded by the inner shell
own_group /bin/sh "$BR" -k 1 "$bound" /bin/sh -c 'echo "$$" >"$1/cmd"; trap "" TERM; sleep 30 & echo "$!" >"$1/cmdchild"; wait' _ "$tmp" &
runner=$!
i=0
while [ ! -s "$tmp/cmdchild" ] && [ "$i" -lt 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
[ -s "$tmp/cmdchild" ] || fail "terminated runner: the command never started"
cmd=$(cat "$tmp/cmd")
kill -TERM "$runner"
wait "$runner" 2>/dev/null || :
i=0
while alive "$cmd" && [ "$i" -lt 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
! alive "$cmd" || fail "terminated runner: its command $cmd outlived it"
cc=$(cat "$tmp/cmdchild")
i=0
while alive "$cc" && [ "$i" -lt 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
! alive "$cc" || fail "terminated runner: its command's child $cc outlived it"
# hermetic-exempt: a group id, not a live pid; none is reissued while it has members
group_drained "$runner" 25 || fail "terminated runner: $(group_left "$runner") process(es) outlived it"
echo "ok: a runner that is terminated ends its command's tree, TERM-ignoring included, and leaves nothing running"

# A command that honours TERM ends the grace early. The runner ignores TERM
# while it tears down, and its children inherit that, so whatever times the
# grace must still be ended with something TERM cannot be ignored for.
# shellcheck disable=SC2016 # expanded by the inner shell
own_group /bin/sh "$BR" -k "$bound" "$bound" /bin/sh -c 'echo "$$" >"$1/meek"; exec sleep 30' _ "$tmp" &
runner=$!
i=0
while [ ! -s "$tmp/meek" ] && [ "$i" -lt 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
[ -s "$tmp/meek" ] || fail "terminated runner, early grace: the command never started"
kill -TERM "$runner"
wait "$runner" 2>/dev/null || :
# hermetic-exempt: a group id, not a live pid; none is reissued while it has members
group_drained "$runner" 25 || fail "terminated runner, early grace: $(group_left "$runner") process(es) outlived it, the grace's timer among them"
echo "ok: a terminated runner whose command honours TERM leaves nothing timing the grace"

# A runner KILLed outright runs no trap, so its watcher alone ends the command.
# shellcheck disable=SC2016 # expanded by the inner shell
/bin/sh "$BR" 1 /bin/sh -c 'echo "$$" >"$1/killedcmd"; exec sleep 30' _ "$tmp" &
killed=$!
i=0
while [ ! -s "$tmp/killedcmd" ] && [ "$i" -lt 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
[ -s "$tmp/killedcmd" ] || fail "killed runner: the command never started"
kcmd=$(cat "$tmp/killedcmd")
kill -KILL "$killed"
wait "$killed" 2>/dev/null || :
i=0
while alive "$kcmd" && [ "$i" -lt 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
! alive "$kcmd" || fail "killed runner: its command $kcmd outlived the bound"
echo "ok: a runner killed outright leaves its watcher to end the command at the bound"

echo "all bounded-run tests passed"
