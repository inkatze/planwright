#!/bin/sh
# fleet-processor-time.sh — whether a session used processor time between two
# readings (fleet-autonomy REQ-H1.4, REQ-H1.5, D-34, D-35). `--help` prints the
# contract.
#
# It only reads: it signals nothing and writes no file. Its answer is no
# evidence of death, so no call exits 0, the code that
# scripts/fleet-death-evidence.sh gives a caller as leave to clean up.
#
# FOR THE CALLER THAT REPEATS THE CHECK. Two readings cannot show that the host
# slept, or that the caller was paused, between them: the clock used here runs
# on through a sleep, and a short part of the span awake is enough to make the
# control rise. The caller sees that by the distance between its checks. A process that
# came and went between two readings is seen only through the time it left with
# its parent, if any, so the caller compares every check with the first reading.
#
# All input is data. POSIX sh and awk on Linux and macOS.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH

me=fleet-processor-time
tab='	'

# Seconds. Longer than the longest silence docs/fleet.md records for one model
# request and for one foreground command ("Processor time of a session").
span_floor=900
# How much more than the span the clocks have to show, since the values of the
# second reading may be older than its clock: by the 8 seconds a reading may
# take, and by one for each reading, whose clock counts whole seconds.
slack=10

help_text() {
  cat <<EOF
$me.sh: whether a session used processor time between two readings

Exit codes. None is 0, on purpose:
  exit 1   compare: some      a process used processor time
  exit 2   usage, this help, or a refused argument
  exit 3   unknown            either verb; nothing can be concluded
  exit 4   compare: none      no process used any, for the whole span
  exit 5   read: the reading was printed

usage:
  $me.sh read <pid> <start> <tick-pid> <tick-start>
  $me.sh compare [--span <seconds>] <first-reading> <second-reading>

read prints the session's process, every process descended from it, and beside
them the control: the tick process the session's supervisor runs. A <start> is
the token "fleet-death-evidence.sh start <pid>" prints. Tab-separated rows:
  reading  1  <proc|ps>  <units a second>  <seconds the host is up>  <boot id>
  control  <pid>  <start>  <state>  <time>
  process  <pid>  <start>  <state>  <time>      the session's own process first
  end      <number of process rows>
<time> is user and system time in the system's finest unit: from /proc in clock
ticks, with the children a process has waited for; from ps in hundredths of a
second, the process's own only. The control's is always its own only. <state> is
the system's letter; t is a process that is stopped by, or has, a tracer. From
/proc, a thread that is stopped, traced, uninterruptible or runnable gives its
process that letter, and a frozen control group gives T.

compare prints one word, and beside "unknown" a tab and its reason:
  some     a process shows more time in the second reading than in the first
  none     the same processes show exactly the same time, the control shows
           more, and the readings are at least the span and $slack seconds apart
  unknown  anything else, and before both, even beside a rise: a changed set, a
           reused id, an unreadable value, a stopped, frozen, traced or
           uninterruptible process, a silent control
--span is at least $span_floor seconds, the default. Take the second reading $slack
seconds later than that, for the time a reading takes.
EOF
}

usage() {
  help_text >&2
  exit 2
}

# answer <word> [<reason>]
answer() {
  printf '%s\n' "$1${2:+$tab$2}" || exit 3
  case $1 in
    some) exit 1 ;;
    none) exit 4 ;;
  esac
  exit 3
}

valid_pid() {
  case $1 in
    '' | *[!0-9]* | 0*) return 1 ;;
  esac
  [ "${#1}" -le 10 ]
}

valid_start() {
  case $1 in
    '' | *[!A-Za-z0-9:_]*) return 1 ;;
    p* | l*) [ "${#1}" -le 64 ] ;;
    *) return 1 ;;
  esac
}

# proc_table <root> — every process as <pid> <parent> <start> <state> <own>
# <children>. A command name may hold spaces, `) ` and newlines but has too few
# bytes to hold the fields after it, so a row ends only where the last `) ` is
# followed by all of them. A process that is still there and gave no row makes
# the table unusable: whose child it is cannot be told.
proc_table() {
  set +f
  set -- "$1" "$1"/[0-9]*/stat
  set -f
  pt_root=$1
  shift
  pt_out=$({
    printf '%s\n' "$@" .
    cat "$@" 2>/dev/null
  } | awk '
    !rows { if ($0 == ".") rows = 1; else { n = split($0, part, "/"); want[part[n - 1]] = 1 } ; next }
    {
      row = (row == "") ? $0 : row "\n" $0
      rest = row
      if (!sub(/^.*\) /, "", rest)) next
      if (split(rest, f, " ") < 20) next
      pid = row
      sub(/ .*/, "", pid)
      row = ""
      delete want[pid]
      print pid, f[2], "p" f[20], f[1], (f[12] f[13] ~ /^[0-9]+$/ ? f[12] + f[13] : "-"), (f[14] f[15] ~ /^[0-9]+$/ ? f[14] + f[15] : "-")
    }
    END { for (pid in want) print "missing", pid }
  ') || return 1
  pt_missing=$(printf '%s\n' "$pt_out" | awk '$1 == "missing" { print $2 }') || return 1
  for pt_pid in $pt_missing; do
    [ ! -e "$pt_root/$pt_pid/stat" ] || return 1
  done
  printf '%s\n' "$pt_out" | awk '$1 != "missing"'
}

# ps_table — the same from ps. A table without the reader's own row is refused
# as cut, and only a ps that shows hundredths will do.
ps_table() {
  ps_out=$(ps -A -o pid= -o ppid= -o state= -o time= -o lstart= 2>/dev/null) || return 1
  printf '%s\n' "$ps_out" | SELF=$$ awk '
    NF == 0 { next }
    $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ { exit bad = 1 }
    {
      if ($1 == ENVIRON["SELF"]) self = 1
      time = "-"
      if ($4 ~ /^[0-9]+:[0-9][0-9]\.[0-9][0-9]$/) {
        split($4, t, /[:.]/)
        time = t[1] * 6000 + t[2] * 100 + t[3]
      }
      start = "l" $5
      for (i = 6; i <= NF; i++) start = start "_" $i
      print $1, $2, start, ($3 ~ /X/ ? "t" : substr($3, 1, 1)), time, 0
    }
    END { exit (bad || !self) }
  '
}

# clock <root> — the seconds the host is up, in `up`.
clock() {
  if [ "$source" = proc ]; then
    IFS=' .' read -r up _ 2>/dev/null <"$1/uptime" || return 1
  else
    up=$(sysctl -n kern.boottime 2>/dev/null | sed -n 's/^{ sec = \([0-9][0-9]*\),.*/\1/p')
    [ -n "$up" ] || return 1
    up=$(($(date +%s) - up))
  fi
  case $up in
    '' | *[!0-9]*) return 1 ;;
  esac
}

cmd_read() {
  [ $# -eq 4 ] || usage
  if ! valid_pid "$1" || ! valid_pid "$3" || ! valid_start "$2" || ! valid_start "$4"; then
    printf '%s\n' "$me: read takes a process id and a start token, twice" >&2
    exit 2
  fi
  # PLANWRIGHT_PROCESSOR_TIME_PROC_ROOT moves procfs, so a test can stand in a
  # process table, or a host with none.
  root=${PLANWRIGHT_PROCESSOR_TIME_PROC_ROOT:-/proc}
  if [ -r "$root/uptime" ]; then
    source='proc'
    unit=$(getconf CLK_TCK) || answer unknown unreadable
    case $unit in '' | *[!0-9]*) answer unknown unreadable ;; esac
    IFS= read -r boot 2>/dev/null <"$root/sys/kernel/random/boot_id" || answer unknown unreadable
    clock "$root" || answer unknown unreadable
    began=$up
    table=$(proc_table "$root") || answer unknown unreadable
  else
    source='ps'
    unit=100
    boot=-
    clock "$root" || answer unknown unreadable
    began=$up
    table=$(ps_table) || answer unknown unreadable
  fi
  rows=$(printf '%s\n' "$table" | S=$1 SS=$2 C=$3 CS=$4 awk -v OFS='\t' '
    function no(reason) { print "unknown", reason; exit }
    function show(kind, p, time) { return kind OFS p OFS start[p] OFS state[p] OFS time }
    { order[++n] = $1; parent[$1] = $2; start[$1] = $3; state[$1] = $4; own[$1] = $5; waited[$1] = $6 }
    END {
      s = ENVIRON["S"]; c = ENVIRON["C"]
      if (!(1 in start)) no("unreadable")
      if (start[s] != ENVIRON["SS"]) no("not-this-process")
      if (start[c] != ENVIRON["CS"]) no("not-this-control")
      mine[s] = 1
      do {
        more = 0
        for (i = 1; i <= n; i++)
          if (!(order[i] in mine) && (parent[order[i]] in mine)) { mine[order[i]] = 1; more = 1 }
      } while (more)
      if (c in mine) no("control-inside")
      if (own[c] !~ /^[0-9]+$/) no("unreadable")
      out = show("control", c, own[c])
      for (i = 0; i <= n; i++) {
        p = i ? order[i] : s
        if (!(p in mine) || (i && p == s)) continue
        if (own[p] !~ /^[0-9]+$/ || waited[p] !~ /^[0-9]+$/ || state[p] !~ /^[A-Za-z]$/) no("unreadable")
        out = out "\n" show("process", p, own[p] + waited[p])
        count++
      }
      print out
      print "end", count
    }
  ') || answer unknown unreadable
  case $rows in
    control*) ;;
    unknown*) answer unknown "${rows#*"$tab"}" ;;
    *) answer unknown unreadable ;;
  esac
  if [ "$source" = proc ]; then
    rows=$(mark_threads "$root" "$rows") || answer unknown unreadable
  fi
  # A reading held up between its clock and its values, or a clock that went
  # back between them, would make a span look longer than it was.
  clock "$root" || answer unknown unreadable
  [ "$up" -ge "$began" ] && [ $((up - began)) -le $((slack - 2)) ] || answer unknown held-up
  printf '%s\n' "reading${tab}1$tab$source$tab$unit$tab$up$tab$boot" "$rows" || exit 3
  exit 5
}

# mark_threads <root> <rows> — the rows, each with the state of a thread that is
# runnable, uninterruptible, stopped or traced, where the process has one: stat
# shows the first thread alone, and a tracer only while it holds that thread. A
# process with a thread in a frozen control group is marked as stopped: version 1
# shows it as uninterruptible, version 2 as asleep, and says so only in
# cgroup.events. Each thread is asked, since a first thread that has ended still
# names the group it had when the others were moved. The root group has no such
# file and cannot be frozen, nor can a removed group, which only ended threads
# still name.
mark_threads() {
  mt_root=$1
  mt_rows=$2
  mt_pids=$(printf '%s\n' "$2" | awk '$1 == "process" { print $2 }') || return 1
  mt_groups=$(awk '$3 == "cgroup2" { print $2; exit }' "$1/mounts" 2>/dev/null) || return 1
  set --
  set +f
  for mt_pid in $mt_pids; do
    set -- "$@" "$mt_root/$mt_pid"/task/*/status
  done
  set -f
  {
    cat "$@" 2>/dev/null
    printf '%s\n' "$mt_rows"
  } | ROOT=$mt_root GROUPS_AT=$mt_groups awk -F '\t' -v OFS='\t' '
    function frozen(pid, thread, state,   file, line, got, group, ice) {
      file = ENVIRON["ROOT"] "/" pid "/task/" thread "/cgroup"
      while ((got = (getline line < file)) > 0) if (sub(/^0::/, "", line)) group = line
      close(file)
      if (got < 0 || (group == "" && ENVIRON["GROUPS_AT"] != "")) bad = 1
      if (bad || group == "" || group == "/") return 0
      file = ENVIRON["GROUPS_AT"] group "/cgroup.events"
      while ((got = (getline line < file)) > 0) if (line ~ /^frozen [01]$/) ice = line
      close(file)
      if (ice == "" && (state != "Z" || group !~ / \(deleted\)$/)) bad = 1
      return ice == "frozen 1"
    }
    $1 == "State:" { state = substr($2, 1, 1); rank = index("RDTt", state); threads++ }
    $1 == "Tgid:" { pid = $2 }
    $1 == "Pid:" { thread = $2 }
    $1 == "TracerPid:" {
      if ($2 != 0) rank = 4
      if (rank < 3 && frozen(pid, thread, state)) rank = 3
      if (rank > worst[pid] + 0) worst[pid] = rank
      seen[pid] = 1
      threads--
    }
    $1 ~ /:$/ { next }
    $1 == "process" {
      if (!seen[$2]) exit bad = 1
      rank = index("RDTt", $4)
      if (rank > worst[$2] + 0) worst[$2] = rank
      if (worst[$2]) $4 = substr("RDTt", worst[$2], 1)
    }
    { print }
    END { exit (bad || threads) }
  '
}

cmd_compare() {
  span=$span_floor
  if [ "${1:-}" = --span ]; then
    span=${2:-}
    case $span in
      '' | *[!0-9]* | 0*) span=0 ;;
    esac
    if [ "${#span}" -gt 9 ] || [ "$span" -lt "$span_floor" ]; then
      printf '%s\n' "$me: a span is a whole number of seconds, at least $span_floor" >&2
      exit 2
    fi
    shift 2
  fi
  [ $# -eq 2 ] || usage
  # awk takes an operand with a `=` in it for an assignment unless a `/` leads.
  first=$1
  second=$2
  case $first in /*) ;; *) first=./$first ;; esac
  case $second in /*) ;; *) second=./$second ;; esac
  for file in "$first" "$second"; do
    if [ ! -f "$file" ] || [ ! -r "$file" ]; then
      answer unknown unreadable
    fi
  done
  said=$(awk -F '\t' -v span="$((span + slack))" '
    function no(reason) { if (why == "") why = reason }
    function number(x) { return x ~ /^[0-9]+$/ && length(x) <= 15 }
    FNR == 1 {
      if (f && !ended[f]) no("malformed")
      f++
      if (NF != 6 || $1 != "reading" || $2 != 1 || $3 !~ /^(proc|ps)$/ || !number($4) || !number($5) || $6 == "") no("malformed")
      kind[f] = $3 FS $4 FS $6
      at[f] = $5
      next
    }
    ended[f] { no("malformed"); next }
    $1 == "end" {
      if (NF != 2 || !count[f] || $2 != count[f]) no("malformed")
      ended[f] = 1
      next
    }
    {
      if (NF != 5 || $1 != (FNR == 2 ? "control" : "process") || !number($2) || $3 !~ /^[pl][A-Za-z0-9:_]+$/ || $4 !~ /^[A-Za-z]$/ || !number($5)) no("malformed")
      if (FNR == 2) { control[f] = $2 FS $3; beat[f] = $5; next }
      if ((f, $2) in start) no("malformed")
      if (!count[f]++) session[f] = $2 FS $3
      pid[f, count[f]] = $2
      start[f, $2] = $3
      time[f, $2] = $5
      if ($4 == "Z" && count[f] == 1) odd("collected")
      else if ($4 == "R") runnable = 1
      else if ($4 ~ /^[TtX]$/) odd("stopped")
      else if ($4 ~ /^[DU]$/) odd("uninterruptible")
      else if ($4 !~ /^[SIZ]$/) odd("state")
    }
    function odd(reason) { if (oddity == "") oddity = reason }
    END {
      if (f != 2 || !ended[2]) no("malformed")
      if (why == "" && kind[1] != kind[2]) no("not-comparable")
      if (why == "" && session[1] != session[2]) no("not-same-session")
      if (why == "" && control[1] != control[2]) no("control-changed")
      if (why == "") {
        for (i = 1; i <= count[1]; i++) {
          p = pid[1, i]
          if (!((2, p) in start)) gone = 1
          else if (start[1, p] != start[2, p]) reused = 1
          else if (time[2, p] + 0 < time[1, p] + 0) fell = 1
          else if (time[2, p] + 0 > time[1, p] + 0) rose = 1
        }
        if (reused) no("reused")
        if (gone || count[1] != count[2]) no("set-changed")
        if (fell || beat[2] + 0 < beat[1] + 0 || at[2] + 0 < at[1] + 0) no("fell")
        if (oddity != "") no(oddity)
        if (!rose && at[2] - at[1] < span + 0) no("short-span")
        if (beat[2] + 0 == beat[1] + 0) no("control-silent")
        if (!rose && runnable) no("running")
      }
      print (why != "" ? "unknown\t" why : rose ? "some" : "none")
    }
  ' "$first" "$second") || answer unknown unreadable
  case $said in
    some | none) answer "$said" ;;
    "unknown$tab"*) answer unknown "${said#*"$tab"}" ;;
  esac
  answer unknown unreadable
}

case ${1:-} in
  read)
    shift
    cmd_read "$@"
    ;;
  compare)
    shift
    cmd_compare "$@"
    ;;
  --help | -h | help)
    help_text
    exit 2
    ;;
esac
usage
