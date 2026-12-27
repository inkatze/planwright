#!/bin/bash
# Tests for scripts/fleet-processor-time.sh, the read-only reader that says
# whether a session used processor time between two readings.
#
#   t1 (REQ-H1.4): on this host, a process blocked on a read answers none.
#   t2 (REQ-H1.4): one that wakes once a second answers some.
#   t3 (REQ-H1.4): one whose child works while it waits answers some.
#   t4 (REQ-H1.4): one that started and collected short children answers some.
#   t5 (REQ-H1.5): a changed process set, a stopped and a traced process, a
#       control that shows no time, and a start that is another process's each
#       answer unknown, on this host.
#   t6 (REQ-H1.5): every other void case, on edited readings: a reused id, a
#       value that fell, an uninterruptible or unknown state, a cut or altered
#       reading, readings of two hosts, boots or sessions.
#   t7 (REQ-H1.4): none needs the whole span, a rise does not, and a span under
#       the floor is refused. The clock is the reading's own field, moved here.
#   t8: the /proc table: system time and waited-for children count, every thread
#       is looked at, a frozen control group shows, a command name cannot forge a
#       row, a row or value that cannot be read is unknown.
#   t9: the ps table: hundredths are read, whole seconds are refused, a cut
#       table and each state ps can show are told apart.
#   t10 (REQ-A1.11, D-34): no word or exit code of any call equals the death
#       predicate's `dead`, which still reads a blocked process as alive.
#
# Runs under bash 3.2.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH PLANWRIGHT_PROCESSOR_TIME_PROC_ROOT

here=$(cd "$(dirname "$0")" && pwd)
PT="$here/../scripts/fleet-processor-time.sh"
FDE="$here/../scripts/fleet-death-evidence.sh"
# shellcheck source=tests/lib/fixture-procs.sh
. "$here/lib/fixture-procs.sh"
# shellcheck source=tests/lib/dead-owner.sh
. "$here/lib/dead-owner.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$PT" ] || fail "scripts/fleet-processor-time.sh missing or not executable"

tmp=$(fixture_scratch) || fail "no scratch directory to run in"
cleanup() {
  trap '' INT TERM
  trap - EXIT
  fixture_is_owner || return 0
  fixture_reap "$tmp/"
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# What `dead` is, from the predicate itself, for an id no process can hold.
gone=$(dead_owner_pid) || fail "a process holds the id meant to be nobody's"
dead_word=$(/bin/sh "$FDE" process "$gone")
dead_rc=$?
[ "$dead_word" = dead ] || fail "the death predicate read an id nobody holds as '$dead_word'"

nl='
'
# pt <args>... — one call; its answer in $out, its exit code in $rc. Every call
# of the suite goes through here, so t10's claim covers all of them.
pt() {
  out=$(/bin/sh "$PT" "$@" 2>"$tmp/err")
  rc=$?
  [ "$rc" -ne "$dead_rc" ] || fail "t10: '$*' exits $rc, the code of $dead_word"
  # The heading of a reading holds the host's boot id, which may hold any word.
  said=$out
  [ "$rc" -ne 5 ] || said=${out#*"$nl"}
  case $said in
    *"$dead_word"*) fail "t10: '$*' prints the word $dead_word: $out" ;;
  esac
}

# answers <word> <rc> <label> — what the last call said.
answers() {
  [ "${out%%	*}" = "$1" ] && [ "$rc" -eq "$2" ] \
    || fail "$3: wanted $1 ($2), got '$out' ($rc) $(head -c 300 "$tmp/err")"
}

# unknown <reason> <label>
unknown() {
  answers unknown 3 "$2"
  [ "$out" = "unknown	$1" ] || fail "$2: wanted the reason $1, got '$out'"
}

cat >"$tmp/fixture.pl" <<'P'
use strict;
use POSIX ();
my ($mode, $dir) = @ARGV;
sub mark { open(my $f, '>', "$dir.$_[0].tmp") or die; print $f "$_[1]\n"; close $f; rename("$dir.$_[0].tmp", "$dir.$_[0]") or die }
sub own { my @t = times; $t[0] + $t[1] }
sub burn { my $t = own(); 1 while own() < $t + 0.03 }
sub block { alarm 1800; my $b; sysread(STDIN, $b, 1); $b }
if ($mode eq 'wake') {
  mark('pid', $$);
  for (1 .. 1800) { select(undef, undef, undef, 1); burn() }
} elsif ($mode eq 'parent') {
  my $c = fork();
  if (!$c) { for (1 .. 9000) { select(undef, undef, undef, 0.2); burn() } POSIX::_exit(0) }
  mark('pid', $$);
  block();
  kill 'KILL', $c;
} elsif ($mode eq 'collect') {
  mark('pid', $$);
  block();
  my $t = own();
  while (own() < $t + 0.03) { my $c = fork(); POSIX::_exit(0) if !$c; waitpid($c, 0) }
  mark('done', 1);
  block();
} elsif ($mode eq 'spawn') {
  mark('pid', $$);
  block();
  my $c = fork();
  if (!$c) { mark('done', 1); sleep 600; POSIX::_exit(0) }
  block();
} elsif ($mode eq 'traced') {
  my $nr = $^O eq 'darwin' ? 26 : (POSIX::uname())[4] eq 'x86_64' ? 101 : (POSIX::uname())[4] eq 'aarch64' ? 117 : 0;
  my $c = fork();
  if (!$c) {
    if (!$nr || syscall($nr, 0, 0, 0, 0) < 0) { mark('cannot', 1); mark('pid', $$); block(); POSIX::_exit(0) }
    mark('pid', $$);
    block();
    POSIX::_exit(0);
  }
  waitpid($c, 2);
  kill 'KILL', $c if POSIX::WIFSTOPPED($?);
} else {
  mark('pid', $$);
  block();
}
P

# spawn <name> <mode> — start a fixture whose input stays open on <name>.in, and
# leave its pid and start token in P and T.
spawn() {
  mkfifo "$tmp/$1.in"
  (exec perl "$tmp/fixture.pl" "$2" "$tmp/$1" <>"$tmp/$1.in" >/dev/null 2>"$tmp/$1.err" &)
  poll_until --what "fixture $1 to start" -- test -s "$tmp/$1.pid" || fail "fixture $1: $(cat "$tmp/$1.err")"
  P=$(cat "$tmp/$1.pid")
  T=$(/bin/sh "$FDE" start "$P") || fail "no start token for fixture $1"
}

# row <file> <kind> <pid> <field> — one field of one row of a reading.
row() {
  awk -F '\t' -v k="$2" -v p="$3" -v f="$4" '$1 == k && $2 == p { print $f; exit }' "$1"
}

# take <pid> <start> <file> — a reading beside the control.
take() {
  pt read "$1" "$2" "$ctl" "$ctl_t"
  [ "$rc" -eq 5 ] || return 1
  printf '%s\n' "$out" >"$3"
}

# in_state <pid> <start> <letters> <file> — ps shows a long sleep as I.
in_state() {
  take "$1" "$2" "$4" || return 1
  case $3 in *"$(row "$4" process "$1" 4)"*) ;; *) return 1 ;; esac
}

# later <pid> <start> <first> <second> — a second reading, once the control has
# used some time since the first.
later() {
  take "$1" "$2" "$4" && [ "$(row "$4" control "$ctl" 5)" -gt "$(row "$3" control "$ctl" 5)" ]
}

# aged <file> <seconds> — the same reading, taken that much later by its clock.
aged() {
  awk -F '\t' -v OFS='\t' -v s="$2" 'NR == 1 { $5 += s } { print }' "$1" >"$1.aged"
  printf '%s\n' "$1.aged"
}

reads_some() {
  take "$1" "$2" "$tmp/some.b" || return 1
  pt compare "$3" "$tmp/some.b"
  [ "$out" = some ] && [ "$rc" -eq 1 ]
}

spawn control wake
ctl=$P
ctl_t=$T

# t1. The first reading is taken once the process sleeps in its read.
spawn blocked block
blocked=$P
blocked_t=$T
poll_until --what 'the blocked process to sleep' -- in_state "$P" "$T" SI "$tmp/t1.a" || fail "t1: never asleep: $out"
poll_until --what 'the control to use time' -- later "$P" "$T" "$tmp/t1.a" "$tmp/t1.b" || fail "t1: no later reading: $out"
pt compare "$tmp/t1.a" "$(aged "$tmp/t1.b" 910)"
answers none 4 t1
[ "$out" = none ] || fail "t1: none carries a reason: $out"

# t2, t3.
spawn waker wake
take "$P" "$T" "$tmp/t2.a" || fail "t2: no reading: $out"
poll_until --what 'the waking process to use time' -- reads_some "$P" "$T" "$tmp/t2.a" || fail "t2: $out"
spawn parent parent
poll_until --what 'the parent to sleep' -- in_state "$P" "$T" SI "$tmp/t3.a" || fail "t3: never asleep: $out"
[ "$(grep -c '^process' "$tmp/t3.a")" -eq 2 ] || fail "t3: the child is not in the reading"
poll_until --what 'the child to use time' -- reads_some "$P" "$T" "$tmp/t3.a" || fail "t3: $out"
[ "$(row "$tmp/t3.a" process "$P" 5)" = "$(row "$tmp/some.b" process "$P" 5)" ] || fail "t3: the parent itself used time"
printf x >"$tmp/parent.in"

# t4.
spawn collect collect
poll_until --what 'the collector to sleep' -- in_state "$P" "$T" SI "$tmp/t4.a" || fail "t4: never asleep: $out"
printf x >"$tmp/collect.in"
poll_until --what 'the children to be collected' -- test -s "$tmp/collect.done" || fail "t4: not collected"
poll_until --what 'the collected children to show' -- reads_some "$P" "$T" "$tmp/t4.a" || fail "t4: $out"

# t5.
spawn grows spawn
poll_until --what 'the growing process to sleep' -- in_state "$P" "$T" SI "$tmp/t5.a" || fail "t5: never asleep: $out"
printf x >"$tmp/grows.in"
poll_until --what 'the new child' -- test -s "$tmp/grows.done" || fail "t5: no child"
take "$P" "$T" "$tmp/t5.b" || fail "t5: no second reading: $out"
pt compare "$tmp/t5.a" "$(aged "$tmp/t5.b" 910)"
unknown set-changed 't5 a new child'
pt compare "$tmp/t5.b" "$(aged "$tmp/t5.a" 910)"
unknown set-changed 't5 a child gone'

kill -STOP "$blocked"
poll_until --what 'the process to stop' -- in_state "$blocked" "$blocked_t" T "$tmp/t5.s" || fail "t5: never stopped: $out"
pt compare "$tmp/t1.a" "$(aged "$tmp/t5.s" 910)"
unknown stopped 't5 stopped at the second reading'
pt compare "$tmp/t5.s" "$(aged "$tmp/t5.s" 910)"
unknown stopped 't5 stopped at both'
kill -CONT "$blocked"

pt compare "$tmp/t1.a" "$(aged "$tmp/t1.a" 910)"
unknown control-silent 't5 silent control'
pt read "$blocked" "${blocked_t}0" "$ctl" "$ctl_t"
unknown not-this-process 't5 a session start that is another process'"'"'s'
pt read "$blocked" "$blocked_t" "$ctl" "${ctl_t}0"
unknown not-this-control 't5 a control start that is another process'"'"'s'
pt read "$gone" "$blocked_t" "$ctl" "$ctl_t"
unknown not-this-process 't5 a process that has ended'

spawn traced traced
if [ -e "$tmp/traced.cannot" ]; then
  echo "SKIP: t5 traced on a real process: this host refused the trace request"
else
  poll_until --what 'the traced process to show' -- in_state "$P" "$T" t "$tmp/t5.t" || fail "t5: not seen as traced: $out"
  pt compare "$tmp/t5.t" "$(aged "$tmp/t5.t" 910)"
  unknown stopped 't5 traced'
fi

# t6. Readings written by hand; <x> stands for the altered field.
reading() {
  printf 'reading\t1\t%s\t100\t%s\t%s\n' "${src:-proc}" "$1" "${boot:-b1}"
  printf 'control\t%s\t%s\tS\t%s\n' "${cp:-9}" "${cs:-p7}" "$2"
  shift 2
  n=$#
  for r in "$@"; do printf 'process\t%s\n' "$r"; done
  printf 'end\t%s\n' "$n"
}
root='20	p5	S	400'
kid='21	p6	S	30'
reading 1000 50 "$root" "$kid" >"$tmp/a"
reading 1910 60 "$root" "$kid" >"$tmp/b"
pt compare "$tmp/a" "$tmp/b"
answers none 4 't6 the unaltered pair'
second() {
  want=$1 label=$2
  shift 2
  reading 1910 60 "$@" >"$tmp/x"
  pt compare "$tmp/a" "$tmp/x"
  unknown "$want" "t6 $label"
}
second reused 'a reused id beside a rise' '20	p5	S	401' '21	p8	S	30'
second set-changed 'another child beside a rise' '20	p5	S	401' '22	p6	S	30'
second not-same-session 'another session' '20	p6	S	400' "$kid"
second fell 'a value that fell beside a rise' '20	p5	S	401' '21	p6	S	29'
second uninterruptible 'an uninterruptible wait' "$root" '21	p6	D	30'
second uninterruptible 'an uninterruptible wait beside a rise' '20	p5	S	401' '21	p6	U	30'
second state 'a state this reader does not know' "$root" '21	p6	W	30'
second running 'a runnable process that shows no rise' "$root" '21	p6	R	30'
second collected 'a session process that has ended' '20	p5	Z	400' "$kid"
second malformed 'a value that is not a number' "$root" '21	p6	S	x'
second malformed 'an empty value' "$root" '21	p6	S	'
second malformed 'a start that is no token' "$root" '21	100	S	30'
second malformed 'a process listed twice' "$root" "$root"
second malformed 'no process at all'
reading 1910 60 '20	p5	I	400' '21	p6	Z	30' >"$tmp/x"
reading 1000 50 "$root" '21	p6	Z	30' >"$tmp/y"
pt compare "$tmp/y" "$tmp/x"
answers none 4 't6 a long sleep and an uncollected child that use nothing'
reading 1000 50 "$root" '21	p6	t	30' >"$tmp/x"
pt compare "$tmp/x" "$tmp/b"
unknown stopped 't6 traced at the first reading only'
reading 1000 50 "$root" '21	p6	R	30' >"$tmp/x"
pt compare "$tmp/x" "$tmp/b"
unknown running 't6 runnable at the first reading only'
reading 1910 49 "$root" "$kid" >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown fell 't6 a control that fell'
reading 1910 60 "$root" '21	p6	R	31' >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
answers some 1 't6 a runnable child that rose'
sed '$d' "$tmp/b" >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown malformed 't6 a cut reading'
sed 3d "$tmp/b" >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown malformed 't6 a missing row'
: >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown malformed 't6 an empty second reading'
pt compare "$tmp/x" "$tmp/b"
unknown malformed 't6 an empty first reading'
printf 'unknown\tunreadable\n' >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown malformed 't6 a reading that was not one'
pt compare "$tmp/a" "$tmp/absent"
unknown unreadable 't6 no such file'
boot=b2 reading 1910 60 "$root" "$kid" >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown not-comparable 't6 another boot'
src=other reading 1910 60 "$root" "$kid" >"$tmp/x"
pt compare "$tmp/x" "$tmp/x"
unknown malformed 't6 a source this reader does not know'
src='ps' reading 1910 60 "$root" "$kid" >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown not-comparable 't6 another source'
cs=p8 reading 1910 60 "$root" "$kid" >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown control-changed 't6 another control start'
cp=8 reading 1910 60 "$root" "$kid" >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown control-changed 't6 another control'
reading 1910 50 '20	p5	S	401' "$kid" >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown control-silent 't6 a rise beside a silent control'
mkdir "$tmp/k=v"
cp "$tmp/b" "$tmp/k=v/b"
(cd "$tmp" && pt compare a k=v/b && answers none 4 't6 a path that reads as an assignment') || exit 1

# t7.
reading 1909 60 "$root" "$kid" >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown short-span 't7 one second under the span'
pt compare "$tmp/b" "$tmp/a"
unknown fell 't7 readings in the wrong order'
reading 999 60 '20	p5	S	401' "$kid" >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
unknown fell 't7 a rise by a clock that went back'
reading 1001 51 "$root" '21	p6	S	31' >"$tmp/x"
pt compare "$tmp/a" "$tmp/x"
answers some 1 't7 a rise inside the span'
pt compare --span 901 "$tmp/a" "$tmp/b"
unknown short-span 't7 a longer span'
pt compare --span 900 "$tmp/a" "$tmp/b"
answers none 4 't7 the floor itself'
for bad in 899 0 -1 '' 9e9 0900 1x 99999999999; do
  pt compare --span "$bad" "$tmp/a" "$tmp/b"
  [ "$rc" -eq 2 ] && [ -z "$out" ] || fail "t7: a span of '$bad' answers '$out' ($rc)"
done

# t8. A stand-in /proc. stat <pid> <comm> <state> <ppid> <own> <children> <start>
fake="$tmp/proc"
stat() {
  mkdir -p "$fake/$1/task/$1"
  printf '%s (%s) %s %s 1 1 0 -1 0 0 0 0 0 %s 2 %s 3 20 0 1 0 %s 0 0 0 0 0 0 0 0 0 0 0\n' \
    "$1" "$2" "$3" "$4" "$5" "$6" "$7" >"$fake/$1/stat"
  thread "$1" "$1" "$3" "${tracer:-0}"
}
# group <pid> <control group> [<thread>] — of one thread, or of all it has.
group() {
  for t in "$fake/$1/task"/${3:-*}; do
    printf '4:freezer:/other\n0::%s\n' "$2" >"$t/cgroup"
  done
}
# thread <pid> <thread> <state> <tracer>
thread() {
  mkdir -p "$fake/$1/task/$2"
  printf 'Name:\tx\nState:\t%s (x)\nTgid:\t%s\nPid:\t%s\nTracerPid:\t%s\n' "$3" "$1" "$2" "$4" >"$fake/$1/task/$2/status"
  group "$1" /user/session "$2"
}
procs() {
  rm -rf "$fake"
  mkdir -p "$fake/sys/kernel/random"
  echo '5000.12 1.00' >"$fake/uptime"
  echo boot-one >"$fake/sys/kernel/random/boot_id"
  mkdir -p "$fake/cg/user/session" "$fake/cg/user/frozen"
  printf 'cgroup /absent cgroup rw 0 0\ncgroup2 %s cgroup2 rw 0 0\n' "$fake/cg" >"$fake/mounts"
  printf 'populated 1\nfrozen 0\n' >"$fake/cg/user/session/cgroup.events"
  printf 'populated 1\nfrozen 1\n' >"$fake/cg/user/frozen/cgroup.events"
  stat 1 init S 0 5 5 1
  stat 30 sh S 1 70 900 11
  stat 40 claude S 1 100 7 12
  stat 41 node S 40 20 0 13
  stat 39 rg S 41 3 0 14
  stat 50 other S 1 9 9 15
}
# child <state> <label> — the state the last reading gives process 41.
child() {
  [ "$(printf '%s\n' "$out" | awk -F '\t' '$2 == 41 { print $4 }')" = "$1" ] || fail "t8: $2 reads: $out"
}
fread() {
  PLANWRIGHT_PROCESSOR_TIME_PROC_ROOT="$fake" pt read "${1:-40}" "${2:-p12}" 30 p11
}
procs
fread
[ "$rc" -eq 5 ] || fail "t8: no reading of the stand-in: $out ($rc)"
want=$(printf 'control\t30\tp11\tS\t72\nprocess\t40\tp12\tS\t112\nprocess\t39\tp14\tS\t8\nprocess\t41\tp13\tS\t25\nend\t3')
[ "$(printf '%s\n' "$out" | sed 1d)" = "$want" ] || fail "t8: the reading is: $out"
case $out in
  'reading	1	proc	'*'	5000	boot-one'*) ;;
  *) fail "t8: the heading is: $out" ;;
esac
stat 60 'a
41 (node' S 1 0 0 99
stat 61 'x) S 40' S 1 0 0 98
stat 62 'a) x
41 (b' S 1 0 0 97
fread
[ "$(printf '%s\n' "$out" | sed 1d)" = "$want" ] || fail "t8: a command name changed the reading: $out"
procs
tracer=77 stat 41 node S 40 20 0 13
fread
child t 'a process with a tracer'
for state in D T R t S; do
  procs
  thread 41 43 "$state" 0
  fread
  child "$state" "a process with a thread in $state"
done
procs
stat 41 node R 40 20 0 13
thread 41 43 S 77
thread 41 44 R 0
fread
child t 'a runnable process with a traced thread'
procs
stat 41 node D 40 20 0 13
thread 41 41 R 0
fread
child D 'a wait that ended while it was read'
# A process in a frozen control group (version 2) sleeps by its state letter.
procs
fread
printf '%s\n' "$out" >"$tmp/t8.a"
stat 30 sh S 1 80 900 11
for frozen in '40 39 41' 41; do
  for p in $frozen; do group "$p" /user/frozen; done
  fread
  printf '%s\n' "$out" >"$tmp/t8.b"
  pt compare "$tmp/t8.a" "$(aged "$tmp/t8.b" 910)"
  unknown stopped "t8 frozen: $frozen"
  for p in $frozen; do group "$p" /user/session; done
done
fread
printf '%s\n' "$out" >"$tmp/t8.b"
pt compare "$tmp/t8.a" "$(aged "$tmp/t8.b" 910)"
answers none 4 't8 thawed again'
group 41 /user/gone
fread
unknown unreadable 't8 a control group that cannot be read'
group 41 '/user/gone (deleted)'
fread
unknown unreadable 't8 a living process whose control group is named like a removed one'
stat 41 node Z 40 20 0 13
group 41 '/user/gone (deleted)'
fread
child Z 'an uncollected child whose group was removed'
stat 41 node S 40 20 0 13
group 41 /
fread
child S 'a process in the root group, which cannot be frozen'
stat 41 node R 40 20 0 13
group 41 /user/frozen
fread
child T 'a process that was runnable and then frozen'
rm "$fake/41/task/41/cgroup"
fread
unknown unreadable 't8 no control group'
procs
: >"$fake/mounts"
printf '4:freezer:/other\n' >"$fake/41/task/41/cgroup"
printf '4:freezer:/other\n' >"$fake/40/task/40/cgroup"
printf '4:freezer:/other\n' >"$fake/39/task/39/cgroup"
fread
child S 'a process on a host without control groups of version 2'
for p in 39 40 41; do : >"$fake/$p/task/$p/cgroup"; done
fread
child S 'a process on a host without any control groups'
# The first thread has ended and names the group it had; another one lives on.
for named in '/user/gone (deleted)' /user/session; do
  for lives in frozen session; do
    procs
    stat 41 node Z 40 20 0 13
    thread 41 43 S 0
    group 41 "$named" 41
    group 41 "/user/$lives" 43
    fread
    printf '%s\n' "$out" >"$tmp/t8.a"
    stat 30 sh S 1 80 900 11
    fread
    printf '%s\n' "$out" >"$tmp/t8.b"
    pt compare "$tmp/t8.a" "$(aged "$tmp/t8.b" 910)"
    if [ "$lives" = frozen ]; then
      unknown stopped "t8 a living thread in a frozen group, the ended one in $named"
    else
      answers none 4 "t8 a living thread in a group that is not frozen, the ended one in $named"
    fi
  done
done
# A thread that ends while it is read: its status is gone, then its group, then
# the name of its group.
procs
thread 41 43 S 0
rm "$fake/41/task/43/status"
fread
child S 'a thread that ended before it was read'
thread 41 43 S 0
rm "$fake/41/task/43/cgroup"
fread
unknown unreadable 't8 a thread that ended before its group was read'
thread 41 43 S 0
: >"$fake/41/task/43/cgroup"
fread
unknown unreadable 't8 a thread whose group reads as empty'
procs
fread 1 p1
unknown control-inside 't8 a control inside the session'
mkdir "$fake/51"
ln -s absent "$fake/51/stat"
fread
[ "$rc" -eq 5 ] || fail "t8: a process that ended meanwhile: $out ($rc)"
procs
printf '41 (node) S 40 1\n' >"$fake/41/stat"
fread
unknown unreadable 't8 a short row'
procs
thread 41 43 T 0
printf 'State:\tT (x)\nTgid:\t41\n' >"$fake/41/task/43/status"
fread
unknown unreadable 't8 no tracer line'
rm -r "$fake/41/task"
fread
unknown unreadable 't8 no thread'
procs
stat 39 rg S 41 x 0 14
fread
unknown unreadable 't8 a value that is not a number'
stat 39 rg S 41 3 x 14
fread
unknown unreadable 't8 a time of children that is not a number'
procs
rm -r "$fake/1"
fread
unknown unreadable 't8 a table without the first process'
procs
rm "$fake/sys/kernel/random/boot_id"
fread
unknown unreadable 't8 no boot id'
# The clock moves while the threads are read.
mkdir "$tmp/held"
cat >"$tmp/held/cat" <<'S'
#!/bin/sh
case $* in */task/*) echo "$FAKE_UP" >"$PLANWRIGHT_PROCESSOR_TIME_PROC_ROOT/uptime" ;; esac
exec /bin/cat "$@"
S
cat >"$tmp/held/getconf" <<'S'
#!/bin/sh
echo "${FAKE_UNIT:-100}"
S
chmod +x "$tmp/held/cat" "$tmp/held/getconf"
procs
PATH="$tmp/held:$PATH" FAKE_UP=5008.99 fread
[ "$rc" -eq 5 ] || fail "t8: a reading of 8 seconds: $out ($rc)"
procs
PATH="$tmp/held:$PATH" FAKE_UP=5009.00 fread
unknown held-up 't8 a reading of 9 seconds'
procs
PATH="$tmp/held:$PATH" FAKE_UP=5000.12 FAKE_UNIT=undefined fread
unknown unreadable 't8 a clock unit that is not a number'
procs
chmod 000 "$fake/50/stat"
if [ -r "$fake/50/stat" ]; then
  echo "SKIP: t8 a process that cannot be read: this user reads a file of mode 000"
else
  fread
  unknown unreadable 't8 a process that is there and cannot be read'
fi

# t9. A stand-in ps and sysctl. The reader looks for its own row, and ps cannot
# tell which of its parents the reader is, so @SELF@ gives a row to each.
mkdir "$tmp/bin"
cat >"$tmp/bin/ps" <<'S'
#!/bin/sh
up=$PPID
while IFS= read -r line; do
  case $line in
    @SELF@*)
      for _ in 1 2 3; do
        printf '%s%s\n' "$up" "${line#@SELF@}"
        up=$({ sed -n 's/^PPid:[^0-9]*//p' "/proc/$up/status" || /bin/ps -o ppid= -p "$up"; } 2>/dev/null | tr -d ' ')
      done
      ;;
    *) printf '%s\n' "$line" ;;
  esac
done <"$FAKE_PS"
[ -z "${FAKE_LATE_BOOT-}" ] || echo "$FAKE_LATE_BOOT" >"$FAKE_PS.boot"
exit "${FAKE_PS_RC:-0}"
S
cat >"$tmp/bin/sysctl" <<'S'
#!/bin/sh
[ ! -s "$FAKE_PS.boot" ] || exec cat "$FAKE_PS.boot"
echo "${FAKE_BOOT-{ sec = 1700000000, usec = 5 } Tue Nov 14 22:13:20 2023}"
S
chmod +x "$tmp/bin/ps" "$tmp/bin/sysctl"
day='Tue Nov 14 22:20:0'
table() {
  cat <<S
    1     0 Ss    12:00.10 ${day}0 2023
@SELF@    1 S      0:00.00 ${day}9 2023
   30     1 S      0:01.07 ${day}1 2023
   40     1 SN    61:02.03 ${day}2 2023
   41    40 ${1:-I}      ${2:-0:00.09} ${day}3 2023
   50     1 R+     0:44.00 ${day}4 2023
S
}
mread() {
  PATH="$tmp/bin:$PATH" FAKE_PS="$tmp/table" PLANWRIGHT_PROCESSOR_TIME_PROC_ROOT="$tmp/none" \
    pt read 40 lTue_Nov_14_22:20:02_2023 30 lTue_Nov_14_22:20:01_2023
}
table >"$tmp/table"
mread
[ "$rc" -eq 5 ] || fail "t9: no reading of the stand-in: $out ($rc)"
want=$(printf 'control\t30\tlTue_Nov_14_22:20:01_2023\tS\t107\nprocess\t40\tlTue_Nov_14_22:20:02_2023\tS\t366203\nprocess\t41\tlTue_Nov_14_22:20:03_2023\tI\t9\nend\t2')
[ "$(printf '%s\n' "$out" | sed 1d)" = "$want" ] || fail "t9: the reading is: $out"
case $out in
  'reading	1	ps	100	'*'	-'*) ;;
  *) fail "t9: the heading is: $out" ;;
esac
up=$(printf '%s\n' "$out" | awk -F '\t' '{ print $5; exit }')
[ $(($(date +%s) - 1700000000 - up)) -le 60 ] || fail "t9: the host is up for $up"
for pair in T:T Us:U SX:t Z:Z R:R; do
  table "${pair%:*}" >"$tmp/table"
  mread
  [ "$(printf '%s\n' "$out" | awk -F '\t' '$2 == 41 { print $4 }')" = "${pair#*:}" ] || fail "t9: ps state ${pair%:*} reads: $out"
done
for bad in 0:09 00:00:09 - 1-0:00.09; do
  table S "$bad" >"$tmp/table"
  mread
  unknown unreadable "t9 a time of $bad"
done
table | sed '/@SELF@/d' >"$tmp/table"
mread
unknown unreadable 't9 a table without the reader itself'
table | sed '/^    1 /d' >"$tmp/table"
mread
unknown unreadable 't9 a table without the first process'
{ table && echo 'x 40 S 0:00.09 x'; } >"$tmp/table"
mread
unknown unreadable 't9 a row that is not one'
table >"$tmp/table"
FAKE_PS_RC=1 mread
unknown unreadable 't9 a ps that failed'
FAKE_BOOT='' mread
unknown unreadable 't9 no boot time'
FAKE_LATE_BOOT='{ sec = 1699999991, usec = 5 }' mread
unknown held-up 't9 a reading held up between its clock and its values'
FAKE_LATE_BOOT='{ sec = 1700000100, usec = 5 }' mread
unknown held-up 't9 a clock that went back during the reading'

# t10. The shapes the death predicate is called in, and every other way in.
for args in '' help --help -h nonsense "process $blocked" "process $gone" "process $blocked $blocked_t" \
  "start $blocked" 'tmux-window s w' read "read $blocked" compare "compare $tmp/a" "read 0 p1 1 p1" \
  "read -1 p1 1 p1" "read 01 p1 1 p1" "read 12345678901 p1 1 p1" 'read 1 p1;x 1 p1' 'read 1 p1 1 -'; do
  # shellcheck disable=SC2086 # the words of one call
  pt $args
  [ "$rc" -eq 2 ] || fail "t10: '$args' exits $rc"
done
pt --help
case $out in
  *'exit 1'*'exit 2'*'exit 3'*'exit 4'*'exit 5'*'usage:'*) ;;
  *) fail "t10: the exit codes do not lead the help" ;;
esac
(/bin/sh "$PT" compare "$tmp/a" "$tmp/b" >&-) 2>"$tmp/err"
[ $? -ne "$dead_rc" ] || fail "t10: a closed output exits $dead_rc"
[ "$(/bin/sh "$FDE" process "$blocked" "$blocked_t")" = alive ] || fail "t10: the death predicate does not read a blocked process as alive"

echo "ok: fleet-processor-time"
