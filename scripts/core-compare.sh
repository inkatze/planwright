#!/bin/sh
# core-compare.sh: the side-by-side comparison and hook speed harness a slice
# runs when it moves a script's or a hook's work into the core. The case form,
# the comparison file and the speed judgement are documented in
# docs/core-rewrite/comparison.md; `--help` prints the commands.
#
# POSIX sh plus awk and perl (Time::HiRes with its monotonic clock, POSIX and
# File::Path, all core modules) for the runs.
# A slice's files are data: parsed, never sourced, and each side runs only
# through the literal argv its slice names.
set -u

LC_ALL=C
export LC_ALL
unset CDPATH

me=core-compare
# The speed check's fixed run count per side, after one discarded warm-up.
runs=21
# The least excess a core median is allowed, as a percentage of the shell
# median. The core's hook path starts more processes than the shell guard, so
# CPU contention on a shared runner slows it more than the shell's
# interquartile range shows, and the range alone fails an unchanged core under
# load. Lower it only on measurements under load that leave a margin.
floor_pct=20
# How many measurements a case judged slower gets in all: a burst of load on
# a shared runner lands on one measurement, a slower core on every one.
measurements=${PLANWRIGHT_CORE_COMPARE_MEASUREMENTS-3}
# Only an unset bound defaults; a set but empty one is refused below.
timeout_s=${PLANWRIGHT_CORE_COMPARE_TIMEOUT-60}

usage_text() {
  cat <<'EOF'
usage: core-compare.sh record  [--root <dir>] <slice-dir>
       core-compare.sh compare [--root <dir>] <slice-dir>
       core-compare.sh speed   [--root <dir>] <slice-dir>
       core-compare.sh check   [--root <dir>]
       core-compare.sh judge   <shell-ms-file> <core-ms-file>

  record   run every case through both sides and write <slice-dir>/comparison.tsv,
           exiting 1 when a case differs (the file is written either way)
  compare  run every case and require the committed comparison.tsv to
           regenerate identically, with no case differing
  speed    time each case on both sides, interleaved, and fail when the
           core's median exceeds the shell median by more than the shell
           samples' interquartile range or 20% of the shell median, whichever
           is larger, on each of its measurements (a case judged slower is
           measured again, up to PLANWRIGHT_CORE_COMPARE_MEASUREMENTS in all)
  check    compare every slice under <root>/core/compare/, and speed each
           hook slice whose comparison passed
  judge    the speed verdict on one measurement, over two files of
           millisecond samples, one non-negative decimal per line

--root is the tree a slice's paths are relative to (default: this script's
repository). PLANWRIGHT_CORE_COMPARE_TIMEOUT bounds each run: a positive
whole number of seconds, at most five digits and without a leading zero
(60 when unset; a set but empty value is refused); the first run past it ends
the case. PLANWRIGHT_CORE_COMPARE_MEASUREMENTS is how many measurements a
case judged slower gets in all, a whole number from 1 to 9 (3 when unset).
A <slice-dir> is a path from the working directory, like any argument.
Exit: 0 pass; 1 a difference, a timeout, a stale or missing comparison file
or a slower core; 2 usage; 5 an unreadable or malformed input (an invalid
PLANWRIGHT_CORE_COMPARE_TIMEOUT or PLANWRIGHT_CORE_COMPARE_MEASUREMENTS
included), a side that cannot be started, any
other failure of the harness itself (writing comparison.tsv included), or no
usable perl; 128+N when signal N (HUP, INT, QUIT or TERM) stops the harness.
EOF
}

usage() {
  usage_text >&2
  exit 2
}

# Messages quote slice files, so control bytes are stripped first.
sanitize() { tr -d '\000-\010\013-\037\177'; }
say() { printf '%s\n' "$me: $*" | sanitize >&2; }
fail_closed() {
  say "$*"
  exit 5
}

# runner_pl <timeout> <reps> <run-dir> <stdin> <files-dir|""> <root> <path>
# <pass-names> <argv-file>...: per repetition, run each argv in turn (index 0
# the shell side, 1 the core) from a fresh <run-dir>/cwd with a fresh home and
# an environment of PATH, LC_ALL=C, HOME, TMPDIR, PLANWRIGHT_ROOT and the named
# variables. Prints `<index><TAB><status><TAB><ms>` per run and stops after a
# run that times out. The last run's output stays in <run-dir>/<index>.out and
# .err, the run's directories replaced by @CWD@, @HOME@ and @ROOT@ so the two
# sides and two machines compare equal.
# shellcheck disable=SC2016 # the $-sigils are perl variables
runner_pl='use strict; use warnings; use POSIX (); use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC); use File::Path qw(rmtree mkpath);
my ($timeout, $reps, $run, $stdin, $files, $root, $path, $pass, @argvf) = @ARGV;
# A side may leave directories without write or search permission, which
# rmtree cannot enter; they are opened up first, never through a symlink.
sub unlock {
  my ($d) = @_;
  return if -l $d || !-d _;
  chmod(0700, $d);
  opendir(my $h, $d) or return;
  my @e = grep { $_ ne "." && $_ ne ".." } readdir $h;
  closedir $h;
  unlock("$d/$_") for @e;
}
sub clear {
  unlock($_) for @_;
  rmtree([@_]);
  die "cannot clear @_\n" if grep { -e $_ || -l $_ } @_;
}
my %keep = map { $_ => $ENV{$_} } grep { defined $ENV{$_} } split " ", $pass;
my @argv;
for my $af (@argvf) {
  open(my $f, "<", $af) or die "cannot read $af\n";
  my @w = <$f>; close $f; chomp @w; push @argv, [@w];
}
my ($cwd, $home) = ("$run/cwd", "$run/home");
mkpath([$run]);
# Not redundant with the per-run truncation: a shell side that times out ends
# the repetitions before the core runs, and the core files must still exist
# below.
for my $i (0 .. $#argv) {
  for my $p ("$run/$i.out", "$run/$i.err") { open(my $t, ">", $p) or die "cannot write $p\n"; close $t; }
}
my $pid = 0;
my %signum = (HUP => 1, INT => 2, QUIT => 3, TERM => 15);
for my $s (keys %signum) {
  $SIG{$s} = sub { if ($pid) { kill "KILL", -$pid; kill "KILL", $pid; waitpid($pid, 0); } POSIX::_exit(128 + $signum{$s}); };
}
REP: for my $rep (1 .. $reps) {
  for my $i (0 .. $#argv) {
    clear($cwd, $home);
    mkpath([$cwd, $home]);
    if ($files ne "") {
      # A child of its own, held in $pid, so a signal stops the copy too.
      $pid = fork;
      die "fork: $!\n" unless defined $pid;
      if ($pid == 0) { setpgrp(0, 0); no warnings "exec"; exec { "cp" } "cp", "-R", "--", "$files/.", "$cwd/"; POSIX::_exit(127); }
      my $r;
      do { $r = waitpid($pid, 0) } while ($r == -1 && $!{EINTR});
      my $ok = $r == $pid && $? == 0;
      $pid = 0;
      $ok or die "could not stage $files\n";
    }
    for my $p ("$run/$i.out", "$run/$i.err") { open(my $t, ">", $p) or die "cannot write $p\n"; close $t; }
    # The child reports a failure to start through this pipe; a successful
    # exec closes it (close-on-exec), so a side that never ran cannot pass
    # for one that exited 127.
    pipe(my $rd, my $wr) or die "pipe: $!\n";
    my $t0 = clock_gettime(CLOCK_MONOTONIC);
    $pid = fork;
    die "fork: $!\n" unless defined $pid;
    if ($pid == 0) {
      close $rd;
      setpgrp(0, 0);
      %ENV = (%keep, PATH => $path, LC_ALL => "C", HOME => $home, TMPDIR => $home, PLANWRIGHT_ROOT => $root);
      my $why = !chdir($cwd) ? "chdir" : !open(STDIN, "<", $stdin) ? "stdin" : !open(STDOUT, ">", "$run/$i.out") ? "stdout" : !open(STDERR, ">", "$run/$i.err") ? "stderr" : "";
      if ($why eq "") { no warnings "exec"; exec { $argv[$i][0] } @{ $argv[$i] }; $why = "exec: $!"; }
      syswrite($wr, $why);
      POSIX::_exit(127);
    }
    close $wr;
    my $killed = 0;
    local $SIG{ALRM} = sub { $killed = 1; kill "KILL", -$pid; kill "KILL", $pid; };
    alarm $timeout;
    my $r;
    do { $r = waitpid($pid, 0) } while ($r == -1 && $!{EINTR});
    my $st = $?;
    my $wait_err = $r == $pid ? "" : "$!";
    alarm 0;
    my $ms = (clock_gettime(CLOCK_MONOTONIC) - $t0) * 1000;
    # Stops what the side left running in its group (and, after a failed
    # wait, the side itself).
    kill "KILL", -$pid;
    $pid = 0;
    my $why = "";
    defined(sysread($rd, $why, 512)) or die "cannot read the start report for $argv[$i][0]: $!\n";
    close $rd;
    die "cannot wait for $argv[$i][0]: $wait_err\n" if $wait_err ne "";
    die "cannot run $argv[$i][0]: $why\n" if $why ne "";
    # Only a run the alarm actually killed timed out, not one that ended as
    # it fired.
    my $timed_out = $killed && ($st & 127) == 9;
    my $code = $timed_out ? "timeout" : ($st & 127) ? 128 + ($st & 127) : $st >> 8;
    printf("%d\t%s\t%.3f\n", $i, $code, $ms) or die "cannot write the timings: $!\n";
    last REP if $timed_out;
  }
}
for my $i (0 .. $#argv) {
  for my $p ("$run/$i.out", "$run/$i.err") {
    open(my $f, "<", $p) or die "cannot read $p\n";
    my $s = do { local $/; <$f> };
    close $f;
    $s = "" unless defined $s;
    # The launcher announces a test-only fixture release on every call; the
    # line belongs to the run, never to either side.
    $s =~ s/^planwright: WARNING: using the test-only fixture release [^\n]* in place of the committed pin and the provenance attestation\n//mg if $p =~ /\.err$/;
    $s =~ s/\Q$cwd\E/\@CWD\@/g;
    $s =~ s/\Q$home\E/\@HOME\@/g;
    $s =~ s/\Q$root\E/\@ROOT\@/g;
    open(my $g, ">", $p) or die "cannot write $p\n";
    (print $g $s) && close($g) or die "cannot write $p\n";
  }
}
clear($cwd, $home);
close(STDOUT) or die "cannot write the timings: $!\n";'

need_perl() {
  [ -n "${perl_bin:-}" ] && return 0
  perl_bin=$(command -v perl) || fail_closed "perl is not on PATH"
  "$perl_bin" -MTime::HiRes=clock_gettime,CLOCK_MONOTONIC -MPOSIX -MFile::Path -e 'clock_gettime(CLOCK_MONOTONIC)' 2>"$work/perl.err" \
    || fail_closed "perl cannot load Time::HiRes with a monotonic clock, POSIX or File::Path: $(cat "$work/perl.err")"
}

# The one child a shell waits on: the runner, or in `check` a slice's
# subshell. A signal stops it before this shell exits, so nothing outlives it.
child_pid=''
stop_child() {
  [ -n "$child_pid" ] || return 0
  kill -s TERM "$child_pid" 2>/dev/null
  wait "$child_pid"
  child_pid=''
}
set_signal_traps() {
  trap 'stop_child; exit 129' HUP
  trap 'stop_child; exit 130' INT
  trap 'stop_child; exit 131' QUIT
  trap 'stop_child; exit 143' TERM
}

name_rule='lowercase letters, digits, ., _ or -, starting with a letter or digit'
# valid_name <name>: per name_rule; a pattern over the whole string, so no
# line can hide.
valid_name() {
  case $1 in
    '' | [!a-z0-9]* | *[!a-z0-9._-]*) return 1 ;;
  esac
}
# one_line <text>: a refused name as one line, so it cannot forge a message.
one_line() { printf '%s' "$1" | tr '\n' '?'; }

# refuse_link <path> <label>: a slice input that is a symbolic link is refused
# whatever it points at, as a case or a slice is: followed, it could print a
# host file into the comparison or copy a tree from outside the root.
refuse_link() {
  [ ! -L "$1" ] || fail_closed "$2 is a symlink (a slice input is a file or directory of its own)"
}

# resolve_side <key> <value> <argv-out>: the value's first word is a path
# relative to the root that stays inside it, symlinks resolved, naming an
# executable file; the rest are literal arguments. One argv word per line.
resolve_side() {
  key=$1 out=$3
  set -f
  # shellcheck disable=SC2086 # split on blanks, globbing off (set -f)
  set -- $2
  set +f
  [ $# -ge 1 ] || fail_closed "$sname/slice.conf: $key names no command"
  first=$1
  shift
  case /$first/ in
    //* | */../* | */./*) fail_closed "$sname/slice.conf: $key: $first must be a path inside the root, without . or .. parts" ;;
  esac
  [ -f "$root/$first" ] && [ -x "$root/$first" ] && [ ! -L "$root/$first" ] \
    || fail_closed "$sname/slice.conf: $key: $first is not an executable file (and not a symlink) under the root"
  parent=$(CDPATH='' cd -- "$(dirname -- "$root/$first")" && pwd -P) \
    || fail_closed "$sname/slice.conf: $key: cannot resolve $first"
  case $parent/ in
    "$root"/*) ;;
    *) fail_closed "$sname/slice.conf: $key: $first resolves outside the root" ;;
  esac
  {
    printf '%s\n' "$parent/${first##*/}"
    for w in "$@"; do printf '%s\n' "$w"; done
  } >"$out" || fail_closed "cannot write $out"
}

# load_slice <slice-dir>: parse slice.conf into kind, the two argv files and
# pass_names, and check the kinds file and case names.
load_slice() {
  sdir=$1
  sname=${sdir##*/}
  valid_name "$sname" || fail_closed "slice directory name $(one_line "$sname") is not $name_rule"
  conf=$sdir/slice.conf
  refuse_link "$conf" "$sname: slice.conf"
  [ -f "$conf" ] && [ -r "$conf" ] || fail_closed "$sname: no readable slice.conf"
  kind='' shell_cmd='' core_cmd='' pass_names='' seen=' '
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in '' | '#'*) continue ;; esac
    case $line in *=*) ;; *) fail_closed "$sname/slice.conf: not a key=value line: $line" ;; esac
    key=${line%%=*}
    val=${line#*=}
    case $seen in *" $key "*) fail_closed "$sname/slice.conf: $key is repeated" ;; esac
    seen="$seen$key "
    case $key in
      kind) kind=$val ;;
      shell) shell_cmd=$val ;;
      core) core_cmd=$val ;;
      pass) pass_names=$val ;;
      *) fail_closed "$sname/slice.conf: unknown key $key" ;;
    esac
  done <"$conf"
  case $kind in script | hook) ;; *) fail_closed "$sname/slice.conf: kind must be script or hook" ;; esac
  case $pass_names in *[!A-Za-z0-9_\ ]*) fail_closed "$sname/slice.conf: pass is variable names separated by spaces" ;; esac
  set -f
  for v in $pass_names; do
    # An allow list: anything else (loader, shell or interpreter settings)
    # could change what runs, and PLANWRIGHT_ROOT is the harness's own.
    case $v in
      PLANWRIGHT_ROOT | *[!A-Z0-9_]*) v_ok=no ;;
      PLANWRIGHT_?* | CLAUDE_?*) v_ok=yes ;;
      *) v_ok=no ;;
    esac
    [ "$v_ok" = yes ] \
      || fail_closed "$sname/slice.conf: pass names only PLANWRIGHT_ or CLAUDE_ variables, other than PLANWRIGHT_ROOT: $v"
  done
  set +f
  resolve_side shell "$shell_cmd" "$work/shell.argv"
  resolve_side core "$core_cmd" "$work/core.argv"
  if cmp -s "$work/shell.argv" "$work/core.argv"; then
    fail_closed "$sname/slice.conf: shell and core name the same command, so the comparison would measure nothing"
  fi
  kinds_file=$sdir/kinds
  if [ -e "$kinds_file" ] || [ -L "$kinds_file" ]; then
    refuse_link "$kinds_file" "$sname: kinds"
    [ -f "$kinds_file" ] && [ -r "$kinds_file" ] || fail_closed "$sname/kinds: unreadable"
    # One empty line to match against: busybox grep compiles a pattern only
    # once it reads a line, so on no input it would accept a malformed one.
    printf '\n' >"$work/one-line" || fail_closed "cannot write $work/one-line"
    while IFS= read -r line || [ -n "$line" ]; do
      case $line in *'	'?*) ;; *) fail_closed "$sname/kinds: not a <kind><TAB><ERE> line: $line" ;; esac
      k=${line%%'	'*}
      case $k in '' | [!a-z]* | *[!a-z0-9-]*) k_ok=no ;; *) k_ok=yes ;; esac
      [ "$k_ok" = yes ] && [ "$k" != none ] && [ "$k" != other ] \
        || fail_closed "$sname/kinds: $k is not a kind name (lowercase words; none and other are reserved)"
      # Silenced: busybox grep repeats the raw pattern in its error, which
      # would reach the terminal unsanitized.
      grep -Eq -e "${line#*'	'}" "$work/one-line" 2>/dev/null
      [ $? -le 1 ] || fail_closed "$sname/kinds: $k's pattern is not a valid ERE"
    done <"$kinds_file"
  else
    kinds_file=''
  fi
  refuse_link "$sdir/cases" "$sname: cases"
  [ -d "$sdir/cases" ] || fail_closed "$sname: no cases/ directory"
  ncases=0
  # The dot patterns catch names the plain glob skips, which would otherwise
  # go unchecked rather than be refused.
  for c in "$sdir"/cases/* "$sdir"/cases/.[!.]* "$sdir"/cases/..?*; do
    # A pattern that matched nothing stays as itself and names nothing.
    [ -e "$c" ] || [ -L "$c" ] || continue
    valid_name "${c##*/}" || fail_closed "$sname: case name $(one_line "${c##*/}") is not $name_rule"
    # Skipped, a case committed as a file or a dangling link would go unrun;
    # a link to a directory is refused with them, as check refuses a slice's.
    [ ! -L "$c" ] || fail_closed "$sname: case ${c##*/} is a symlink (a case is a directory of its own)"
    [ -d "$c" ] || fail_closed "$sname: case ${c##*/} is not a directory"
    [ -r "$c" ] && [ -x "$c" ] || fail_closed "$sname: cannot enter case ${c##*/}"
    ncases=$((ncases + 1))
  done
  [ "$ncases" -gt 0 ] || fail_closed "$sname: cases/ holds no case"
}

# error_kind <stderr-file>: none when empty, else the first kinds line whose
# ERE matches a line, else other; returns 2 when grep itself fails.
error_kind() {
  [ -s "$1" ] || {
    printf '%s\n' none
    return 0
  }
  if [ -n "$kinds_file" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      grep -Eq -e "${line#*'	'}" "$1" 2>/dev/null
      case $? in
        0)
          printf '%s\n' "${line%%'	'*}"
          return 0
          ;;
        1) ;;
        *) return 2 ;;
      esac
    done <"$kinds_file"
  fi
  printf '%s\n' other
}

digest() {
  d=$(cksum <"$1") || fail_closed "cksum failed on $1"
  set -f
  # shellcheck disable=SC2086 # cksum's two fields, split on blanks
  set -- $d
  set +f
  printf 'cksum:%s:%s\n' "$1" "$2"
}

# side_status <timings> <index>: the status of that side's first run.
side_status() {
  awk -F '\t' -v i="$2" '$1 == i { print $2; exit }' "$1"
}

# run_case <case-dir> <reps>: both sides, interleaved, into $work/timings.
run_case() {
  # args is required; stdin and files/ are optional, but one present in any
  # unusable form (a symlink, the wrong type) is refused rather than
  # read as absent, which would quietly test a different call.
  refuse_link "$1/args" "$sname/${1##*/}: args"
  [ -f "$1/args" ] && [ -r "$1/args" ] || fail_closed "$sname/${1##*/}: no readable args file"
  for f in shell core; do
    cat "$work/$f.argv" "$1/args" >"$work/$f.case.argv" || fail_closed "cannot write $work/$f.case.argv"
  done
  stdin=/dev/null
  if [ -e "$1/stdin" ] || [ -L "$1/stdin" ]; then
    refuse_link "$1/stdin" "$sname/${1##*/}: stdin"
    [ -f "$1/stdin" ] && [ -r "$1/stdin" ] || fail_closed "$sname/${1##*/}: stdin is not a readable file"
    stdin=$1/stdin
  fi
  files=''
  if [ -e "$1/files" ] || [ -L "$1/files" ]; then
    refuse_link "$1/files" "$sname/${1##*/}: files"
    [ -d "$1/files" ] || fail_closed "$sname/${1##*/}: files is not a directory"
    files=$1/files
  fi
  need_perl
  "$perl_bin" -e "$runner_pl" "$timeout_s" "$2" "$work/run" "$stdin" "$files" "$root" "$PATH" \
    "$pass_names" "$work/shell.case.argv" "$work/core.case.argv" >"$work/timings" 2>"$work/runner.err" &
  # Waited on rather than run in the foreground, so a signal reaches this
  # shell's trap at once and the trap can stop the runner.
  child_pid=$!
  wait "$child_pid"
  runner_rc=$?
  child_pid=''
  [ "$runner_rc" = 0 ] || fail_closed "the runner failed on $sname/${1##*/} (exit $runner_rc): $(cat "$work/runner.err")"
}

# build <out-file>: the loaded slice's comparison file; returns 1 on a
# difference.
build() {
  differs=0
  printf 'case\tshell-exit\tshell-error-kind\tshell-stdout\tcore-exit\tcore-error-kind\tcore-stdout\tverdict\n' >"$1" \
    || fail_closed "cannot write $1"
  for c in "$sdir"/cases/*; do
    [ -d "$c" ] || continue
    cname=${c##*/}
    run_case "$c" 1
    se=$(side_status "$work/timings" 0)
    ce=$(side_status "$work/timings" 1)
    if [ -z "$ce" ] && [ "$se" = timeout ]; then
      ce=not-run
    fi
    [ -n "$se" ] && [ -n "$ce" ] || fail_closed "$sname/$cname: the runner reported no status"
    sk=$(error_kind "$work/run/0.err") || fail_closed "$sname/$cname: grep failed matching the shell's stderr against kinds"
    ck=$(error_kind "$work/run/1.err") || fail_closed "$sname/$cname: grep failed matching the core's stderr against kinds"
    so=$(digest "$work/run/0.out") || exit 5
    co=$(digest "$work/run/1.out") || exit 5
    fields=''
    [ "$se" = "$ce" ] || {
      fields="$fields,exit"
      say "$sname/$cname: differs in exit (shell $se, core $ce)"
    }
    [ "$sk" = "$ck" ] || {
      fields="$fields,error-kind"
      say "$sname/$cname: differs in error-kind (shell $sk, core $ck)"
    }
    cmp -s "$work/run/0.out" "$work/run/1.out" || {
      fields="$fields,stdout"
      say "$sname/$cname: differs in stdout (shell $so, core $co)"
    }
    if [ "$se" = timeout ] || [ "$ce" = timeout ]; then
      fields="$fields,timeout"
      say "$sname/$cname: a side ran past ${timeout_s}s"
    fi
    verdict=same
    [ -z "$fields" ] || {
      verdict=differs:${fields#,}
      differs=1
    }
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$cname" "$se" "$sk" "$so" "$ce" "$ck" "$co" "$verdict" >>"$1" \
      || fail_closed "cannot write $1"
  done
  return "$differs"
}

# compare_slice: compare the loaded slice with its committed file.
compare_slice() {
  crc=0
  build "$work/comparison.tsv" || crc=1
  refuse_link "$sdir/comparison.tsv" "$sname: comparison.tsv"
  # Refused here rather than reported missing: that report says to run
  # record, which refuses a directory there too.
  [ ! -d "$sdir/comparison.tsv" ] || fail_closed "$sdir/comparison.tsv is a directory"
  if [ ! -f "$sdir/comparison.tsv" ]; then
    say "$sname: no committed comparison.tsv (run: core-compare.sh record $sdir)"
    return 1
  fi
  cmp -s "$sdir/comparison.tsv" "$work/comparison.tsv"
  case $? in
    0) ;;
    1)
      say "$sname: the committed comparison.tsv does not regenerate identically:"
      diff "$sdir/comparison.tsv" "$work/comparison.tsv" | sanitize >&2
      crc=1
      ;;
    *) fail_closed "$sname: cannot read comparison.tsv" ;;
  esac
  return "$crc"
}

# check_samples <file>: one non-negative decimal per line, at least one.
check_samples() {
  [ -s "$1" ] || fail_closed "$1: no samples"
  grep -Evq '^[0-9]+(\.[0-9]+)?$' "$1"
  case $? in
    0) fail_closed "$1: a sample is not a non-negative decimal number" ;;
    1) ;;
    *) fail_closed "cannot read $1" ;;
  esac
}

# stats <file>: the median and the nearest-rank interquartile range.
stats() {
  sort -n "$1" >"$work/sorted" || fail_closed "cannot sort $1"
  awk 'function rank(p, n,  r) { r = p * n; return (r == int(r)) ? r : int(r) + 1 }
    { v[NR] = $1 }
    END {
      n = NR
      m = (n % 2) ? v[(n + 1) / 2] : (v[n / 2] + v[n / 2 + 1]) / 2
      printf "%.3f %.3f\n", m, v[rank(0.75, n)] - v[rank(0.25, n)]
    }' "$work/sorted"
}

# judge <shell-ms> <core-ms> [<label>]: prints the verdict row; returns 1
# when the core is slower beyond what is allowed: the shell's spread, or the
# floor when that is larger.
judge() {
  check_samples "$1"
  check_samples "$2"
  ss=$(stats "$1") || fail_closed "the statistics could not be computed for $1"
  cs=$(stats "$2") || fail_closed "the statistics could not be computed for $2"
  for stat_line in "$ss" "$cs"; do
    printf '%s\n' "$stat_line" | grep -Eq '^[0-9]+\.[0-9]{3} -?[0-9]+\.[0-9]{3}$' \
      || fail_closed "the statistics could not be computed"
  done
  # Compared in whole thousandths, so a core exactly at the limit is within
  # it rather than lost to floating-point rounding.
  printf '%s %s\n' "$ss" "$cs" | awk -v label="${3:-}" -v pct="$floor_pct" '{
    sm = int($1 * 1000 + 0.5); sp = int($2 * 1000 + 0.5); cm = int($3 * 1000 + 0.5)
    fl = int(sm * pct / 100 + 0.5); al = (sp > fl) ? sp : fl
    v = (cm < sm) ? "faster" : (cm <= sm + al) ? "within" : "slower"
    printf "%sshell-median\t%s\tshell-spread\t%s\tcore-median\t%s\tallowed\t%.3f\t%s\n", (label == "" ? "" : label "\t"), $1, $2, $3, al / 1000, v
    exit (v == "slower")
  }'
  verdict_rc=$?
  [ "$verdict_rc" -le 1 ] || fail_closed "the verdict could not be computed"
  return "$verdict_rc"
}

# measure_case <case-dir>: one measurement of the case, judged. Returns 0
# when the core is within or faster, 1 when slower, 2 when a run timed out or
# its status differs, which no new measurement changes.
measure_case() {
  run_case "$1" $((runs + 1))
  # The first repetition of each side is the discarded warm-up.
  sed 1,2d "$work/timings" >"$work/timed" || fail_closed "cannot write $work/timed"
  want=$(side_status "$work/timings" 0)
  # Every status is held to the shell's first, the warm-ups' included.
  status_rc=1
  if [ -n "$want" ] && [ "$want" != timeout ] && [ -s "$work/timed" ]; then
    awk -F '\t' -v w="$want" '$2 != w { bad = 1 } END { exit bad ? 1 : 0 }' "$work/timings"
    status_rc=$?
    [ "$status_rc" -le 1 ] || fail_closed "cannot read $work/timings"
  fi
  if [ "$status_rc" != 0 ]; then
    say "$sname/$cname: a run timed out or its status differs from the shell's first ($want), so its time measures something else"
    return 2
  fi
  awk -F '\t' '$1 == 0 { print $3 }' "$work/timed" >"$work/shell.ms" || fail_closed "cannot write $work/shell.ms"
  awk -F '\t' '$1 == 1 { print $3 }' "$work/timed" >"$work/core.ms" || fail_closed "cannot write $work/core.ms"
  for f in shell core; do
    n=$(awk 'END { print NR }' "$work/$f.ms")
    [ "$n" = "$runs" ] || fail_closed "$sname/$cname: $n timed $f runs, not $runs"
  done
  judge "$work/shell.ms" "$work/core.ms" "$sname/$cname"
}

# speed_slice: time the loaded slice.
speed_slice() {
  slower=0
  for c in "$sdir"/cases/*; do
    [ -d "$c" ] || continue
    cname=${c##*/}
    m=1
    while :; do
      m_rc=0
      measure_case "$c" || m_rc=$?
      [ "$m_rc" = 1 ] && [ "$m" -lt "$measurements" ] || break
      say "$sname/$cname: slower on measurement $m of $measurements, measuring again"
      m=$((m + 1))
    done
    [ "$m_rc" = 0 ] || slower=1
  done
  return "$slower"
}

# check_slice <slice-dir>: run in a subshell of its own by `check`.
check_slice() {
  set_signal_traps
  load_slice "$1"
  compare_slice || {
    [ "$kind" != hook ] || say "$sname: speed not checked, the comparison failed"
    return 1
  }
  [ "$kind" != hook ] || speed_slice
}

# parse_root <args>: parses `--root <dir>` and at most one slice argument
# (refusing anything else as usage), setting root (physical, never /) and
# slice_arg ('' when none).
parse_root() {
  root=''
  slice_arg=''
  while [ $# -gt 0 ]; do
    case $1 in
      --root)
        [ $# -ge 2 ] && [ -n "$2" ] || usage
        root=$2
        shift 2
        ;;
      -*) usage ;;
      *)
        [ -z "$slice_arg" ] || usage
        slice_arg=$1
        shift
        ;;
    esac
  done
  if [ -z "$root" ]; then
    root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P) || fail_closed "cannot find this script's repository"
  else
    # cd reads a bare - as the previous directory, even after --.
    root_path=$root
    [ "$root_path" != - ] || root_path=./-
    resolved_root=$(CDPATH='' cd -- "$root_path" && pwd -P) || fail_closed "--root $root is not a directory"
    root=$resolved_root
  fi
  # Output naming the root is rewritten to @ROOT@, which for / would be every slash.
  [ "$root" != / ] || fail_closed "the root may not be /"
}

# physical <dir>: the slice directory's physical path, so its name is its own.
physical() {
  [ -d "$1" ] || fail_closed "$1 is not a slice directory"
  CDPATH='' cd -- "$1" || fail_closed "cannot enter $1"
  pwd -P
}

# open_slice <args>: the root and one slice directory, loaded (sdir and the
# rest load_slice sets).
open_slice() {
  parse_root "$@"
  [ -n "$slice_arg" ] || usage
  # Followed, a link would run a tree from anywhere as the slice and take its
  # comparison.tsv write, as check refuses. A trailing / or /. is dropped
  # first, since a link named with one tests as its target.
  link=$slice_arg
  while :; do
    case $link in
      / | /.) break ;;
      */) link=${link%/} ;;
      */.) link=${link%/.} ;;
      *) break ;;
    esac
  done
  [ ! -L "$link" ] || fail_closed "$(one_line "$link") is a symlink (a slice is a directory of its own)"
  slice_dir=$(physical "$slice_arg") || exit 5
  load_slice "$slice_dir"
}

[ $# -gt 0 ] || usage
cmd=$1
shift
case $cmd in
  --help | -h)
    usage_text
    exit 0
    ;;
  record | compare | speed | check | judge) ;;
  *) usage ;;
esac
# Five digits at most: perl's alarm silently disarms on values past 32 bits.
case $timeout_s in
  '' | 0* | *[!0-9]* | ??????*)
    fail_closed "PLANWRIGHT_CORE_COMPARE_TIMEOUT must be a positive whole number of seconds, at most five digits"
    ;;
esac
case $measurements in
  [1-9]) ;;
  *) fail_closed "PLANWRIGHT_CORE_COMPARE_MEASUREMENTS must be a whole number from 1 to 9" ;;
esac

partial=''
work=''
# chmod first: a run stopped by a signal can leave a side's locked directories.
trap '[ -z "$work" ] || { chmod -R u+rwx "$work" 2>/dev/null; rm -rf "$work"; }; [ -z "$partial" ] || rm -f "$partial"' EXIT
set_signal_traps
work=$(mktemp -d "${TMPDIR:-/tmp}/core-compare.XXXXXX") || fail_closed "mktemp -d failed"
[ -n "$work" ] && [ -d "$work" ] || fail_closed "mktemp -d produced no directory"
# Resolved into its own name, so a failure leaves work set for the EXIT trap.
resolved=$(CDPATH='' cd -- "$work" && pwd -P) || fail_closed "cannot resolve $work"
work=$resolved

case $cmd in
  judge)
    [ $# -eq 2 ] || usage
    judge "$1" "$2"
    ;;
  record)
    open_slice "$@"
    build_rc=0
    build "$work/comparison.tsv" || build_rc=1
    refuse_link "$sdir/comparison.tsv" "$sname: comparison.tsv"
    # mv would move the file into a directory there rather than replace it.
    [ ! -d "$sdir/comparison.tsv" ] || fail_closed "$sdir/comparison.tsv is a directory"
    partial=$(mktemp "$sdir/.comparison.XXXXXX") || fail_closed "cannot write in $sdir"
    # mktemp creates the file 0600 and cp keeps that, so it is set to 0644,
    # the mode git records for a tracked file, before it replaces one.
    if ! chmod 644 "$partial" || ! cp "$work/comparison.tsv" "$partial" || ! mv "$partial" "$sdir/comparison.tsv"; then
      fail_closed "cannot write $sdir/comparison.tsv"
    fi
    partial=''
    exit "$build_rc"
    ;;
  compare)
    open_slice "$@"
    compare_slice
    ;;
  speed)
    open_slice "$@"
    speed_slice
    ;;
  check)
    parse_root "$@"
    [ -z "$slice_arg" ] || usage
    # The highest code wins: a slice that could not be read (5) outranks one
    # that differs (1), so a malformed slice is never reported as a mere diff.
    worst=0 count=0
    # Followed, a link here would check a tree outside the root as its slices.
    for p in core core/compare; do
      [ ! -L "$root/$p" ] || fail_closed "$root/$p is a symlink, which check refuses ($p is a directory of its own)"
    done
    # Anything there that cannot be listed (not a directory, a dangling
    # symlink, no permission) would glob to nothing and pass with zero slices.
    if [ -d "$root/core/compare" ]; then
      [ -r "$root/core/compare" ] && [ -x "$root/core/compare" ] || fail_closed "cannot list $root/core/compare"
    elif [ -e "$root/core/compare" ] || [ -L "$root/core/compare" ]; then
      fail_closed "cannot list $root/core/compare: not a directory"
    else
      say "no core/compare/ directory under $root, so there is no slice to check"
    fi
    for s in "$root"/core/compare/* "$root"/core/compare/.[!.]* "$root"/core/compare/..?*; do
      # A pattern that matched nothing stays as itself and names nothing.
      [ -e "$s" ] || [ -L "$s" ] || continue
      count=$((count + 1))
      # Probed in this shell (the first call; later ones return at once), so
      # the slice subshells inherit the result instead of probing again.
      need_perl
      # Skipped, a slice committed as a file or a dangling link would pass
      # unchecked; followed, a link would be checked under a name that is not
      # the slice's own.
      if [ -L "$s" ]; then
        say "core/compare/$(one_line "${s##*/}"): a symlink, which check refuses (a slice is a directory of its own)"
        slice_rc=5
      elif [ ! -d "$s" ]; then
        say "core/compare/$(one_line "${s##*/}"): not a directory, which check refuses"
        slice_rc=5
      elif [ -f "$s/slice.conf" ] || [ -L "$s/slice.conf" ]; then
        (check_slice "$s") &
        child_pid=$!
        wait "$child_pid"
        slice_rc=$?
        child_pid=''
        # A signal to this shell exits through its trap before reaching here,
        # so 128+N means only the slice's subshell was stopped: a harness
        # failure, not the harness stopped.
        if [ "$slice_rc" -gt 5 ]; then
          say "core/compare/$(one_line "${s##*/}"): its check was stopped (exit $slice_rc)"
          slice_rc=5
        fi
      else
        say "core/compare/$(one_line "${s##*/}"): a directory with no slice.conf, which check refuses"
        slice_rc=5
      fi
      [ "$slice_rc" -le "$worst" ] || worst=$slice_rc
    done
    [ "$worst" = 0 ] || exit "$worst"
    printf '%s\n' "$me: $count slice(s) pass"
    ;;
esac
