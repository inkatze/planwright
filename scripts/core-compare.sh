#!/bin/sh
# core-compare.sh: the side-by-side comparison and hook speed harness a slice
# runs when it moves a script's or a hook's work into the core. The case form,
# the comparison file and the speed judgement are documented in
# docs/core-rewrite/comparison.md; `--help` prints the commands.
#
# POSIX sh plus awk and perl (Time::HiRes, a core module) for the timed runs.
# A slice's files are data: parsed, never sourced, and each side runs only
# through the literal argv its slice names.
set -u

LC_ALL=C
export LC_ALL
unset CDPATH

me=core-compare
# The speed check's fixed run count per side, after one discarded warm-up.
runs=21
timeout_s=60

usage() {
  cat >&2 <<'EOF'
usage: core-compare.sh record  [--root <dir>] <slice-dir>
       core-compare.sh compare [--root <dir>] <slice-dir>
       core-compare.sh speed   [--root <dir>] <slice-dir>
       core-compare.sh check   [--root <dir>]
       core-compare.sh judge   <shell-ms-file> <core-ms-file>

  record   run every case through both sides and write <slice-dir>/comparison.tsv
  compare  run every case and require the committed comparison.tsv to
           regenerate identically
  speed    time each case on both sides, interleaved, and fail when the
           core's median exceeds the shell median by more than the shell
           samples' interquartile range
  check    compare every slice under <root>/core/compare/, and speed each
           hook slice
  judge    the speed verdict over two files of millisecond samples

--root is the tree a slice's paths are relative to (default: this script's
repository). Exit: 0 pass; 1 a difference, a stale comparison file or a
slower core; 2 usage; 5 an unreadable or malformed input, or no perl.
EOF
  exit 2
}

# Messages quote slice files, so control bytes are stripped first.
say() { printf '%s\n' "$me: $*" | tr -d '\000-\010\013-\037\177' >&2; }
fail_closed() {
  say "$*"
  exit 5
}

# runner_pl <timeout> <reps> <run-dir> <stdin> <files-dir|""> <root> <path>
# <pass-names> <argv-file>...: per repetition, run each argv in turn from a
# fresh <run-dir>/cwd with a fresh home and an environment of PATH, LC_ALL=C,
# HOME, TMPDIR, PLANWRIGHT_ROOT and the named variables. Prints
# `<side><TAB><status><TAB><ms>` per run; the last run's stdout and stderr
# stay in <run-dir>/<side>.out and .err, the run's directories replaced by
# @CWD@, @HOME@ and @ROOT@ so the two sides and two machines compare equal.
# shellcheck disable=SC2016 # the $-sigils are perl variables
runner_pl='use strict; use warnings; use Time::HiRes qw(time); use File::Path qw(rmtree mkpath);
my ($timeout, $reps, $run, $stdin, $files, $root, $path, $pass, @argvf) = @ARGV;
my %keep = map { $_ => $ENV{$_} } grep { defined $ENV{$_} } split / /, $pass;
my @argv;
for my $af (@argvf) {
  open(my $f, "<", $af) or die "cannot read $af\n";
  my @w = <$f>; close $f; chomp @w; push @argv, [@w];
}
my ($cwd, $home) = ("$run/cwd", "$run/home");
my $pid = 0;
my %signum = (HUP => 1, INT => 2, TERM => 15);
for my $s (keys %signum) {
  $SIG{$s} = sub { if ($pid) { kill "KILL", -$pid; kill "KILL", $pid; waitpid($pid, 0); } POSIX::_exit(128 + $signum{$s}); };
}
for my $rep (1 .. $reps) {
  for my $i (0 .. $#argv) {
    rmtree([$cwd, $home]);
    mkpath([$cwd, $home]);
    if ($files ne "") { system("cp", "-R", "--", "$files/.", "$cwd/") == 0 or die "could not stage $files\n"; }
    my $t0 = time;
    $pid = fork;
    die "fork: $!\n" unless defined $pid;
    if ($pid == 0) {
      setpgrp(0, 0);
      %ENV = (%keep, PATH => $path, LC_ALL => "C", HOME => $home, TMPDIR => $home, PLANWRIGHT_ROOT => $root);
      chdir $cwd or POSIX::_exit(127);
      open(STDIN, "<", $stdin) or POSIX::_exit(127);
      open(STDOUT, ">", "$run/$i.out") or POSIX::_exit(127);
      open(STDERR, ">", "$run/$i.err") or POSIX::_exit(127);
      { no warnings "exec"; exec { $argv[$i][0] } @{ $argv[$i] }; }
      POSIX::_exit(127);
    }
    my $timed_out = 0;
    my $ok = eval { local $SIG{ALRM} = sub { die "alarm\n" }; alarm $timeout; waitpid($pid, 0); alarm 0; 1 };
    unless ($ok) { $timed_out = 1; kill "KILL", -$pid; kill "KILL", $pid; waitpid($pid, 0); }
    my $st = $?;
    my $ms = (time - $t0) * 1000;
    kill "KILL", -$pid;
    $pid = 0;
    my $code = $timed_out ? "timeout" : ($st & 127) ? 128 + ($st & 127) : $st >> 8;
    printf "%d\t%s\t%.3f\n", $i, $code, $ms;
  }
}
for my $i (0 .. $#argv) {
  for my $p ("$run/$i.out", "$run/$i.err") {
    open(my $f, "<", $p) or die "cannot read $p\n";
    my $s = do { local $/; <$f> };
    close $f;
    $s = "" unless defined $s;
    $s =~ s/\Q$cwd\E/\@CWD\@/g;
    $s =~ s/\Q$home\E/\@HOME\@/g;
    $s =~ s/\Q$root\E/\@ROOT\@/g;
    open(my $g, ">", $p) or die "cannot write $p\n";
    print $g $s;
    close $g;
  }
}'

need_perl() {
  [ -n "${perl_bin:-}" ] && return 0
  perl_bin=$(command -v perl) || fail_closed "perl is not on PATH"
  "$perl_bin" -MTime::HiRes -MPOSIX -MFile::Path -e 1 2>"$work/perl.err" \
    || fail_closed "perl lacks Time::HiRes, POSIX or File::Path"
}

# resolve_side <key> <value> <argv-out>: the value's first word is a path
# relative to the root, which must stay inside it and be executable; the rest
# are literal arguments. Writes one argv word per line.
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
  [ -f "$root/$first" ] && [ -x "$root/$first" ] \
    || fail_closed "$sname/slice.conf: $key: $first is not an executable file under the root"
  {
    printf '%s\n' "$root/$first"
    for w in "$@"; do printf '%s\n' "$w"; done
  } >"$out" || fail_closed "cannot write $out"
}

# load_slice <slice-dir>: parse slice.conf into kind, shell_argv, core_argv
# and pass_names, and check the kinds file and case names.
load_slice() {
  sdir=$1
  sname=${sdir##*/}
  conf=$sdir/slice.conf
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
  set -f
  for v in $pass_names; do
    printf '%s\n' "$v" | grep -Eq '^[A-Z_][A-Z0-9_]*$' \
      || fail_closed "$sname/slice.conf: pass names environment variables: $v"
  done
  set +f
  resolve_side shell "$shell_cmd" "$work/shell.argv"
  resolve_side core "$core_cmd" "$work/core.argv"
  kinds=$sdir/kinds
  if [ -e "$kinds" ]; then
    [ -r "$kinds" ] || fail_closed "$sname/kinds: unreadable"
    while IFS= read -r line || [ -n "$line" ]; do
      case $line in *'	'?*) ;; *) fail_closed "$sname/kinds: not a <kind><TAB><ERE> line: $line" ;; esac
      k=${line%%'	'*}
      printf '%s\n' "$k" | grep -Eq '^[a-z][a-z0-9-]*$' && [ "$k" != none ] && [ "$k" != other ] \
        || fail_closed "$sname/kinds: $k is not a kind name (lowercase words; none and other are reserved)"
    done <"$kinds"
  else
    kinds=''
  fi
  [ -d "$sdir/cases" ] || fail_closed "$sname: no cases/ directory"
  ncases=0
  for c in "$sdir"/cases/*; do
    [ -d "$c" ] || continue
    printf '%s\n' "${c##*/}" | grep -Eq '^[a-z0-9][a-z0-9._-]*$' \
      || fail_closed "$sname: case name ${c##*/} is not lowercase letters, digits, ., _ or -"
    ncases=$((ncases + 1))
  done
  [ "$ncases" -gt 0 ] || fail_closed "$sname: cases/ holds no case"
}

# error_kind <stderr-file>: none when empty, else the first kinds line whose
# ERE matches a line, else other.
error_kind() {
  [ -s "$1" ] || {
    printf '%s\n' none
    return 0
  }
  if [ -n "$kinds" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      grep -Eq -e "${line#*'	'}" "$1"
      case $? in
        0)
          printf '%s\n' "${line%%'	'*}"
          return 0
          ;;
        1) ;;
        *) fail_closed "$sname/kinds: ${line%%'	'*}'s pattern is not a valid ERE" ;;
      esac
    done <"$kinds"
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

# run_case <case-dir> <reps> <timings-out>: both sides, interleaved.
run_case() {
  for f in shell core; do
    cat "$work/$f.argv" >"$work/$f.case.argv"
    if [ -f "$1/args" ]; then
      cat "$1/args" >>"$work/$f.case.argv" || fail_closed "${1##*/}: unreadable args"
    fi
  done
  stdin=/dev/null
  [ -f "$1/stdin" ] && stdin=$1/stdin
  files=''
  [ -d "$1/files" ] && files=$1/files
  need_perl
  "$perl_bin" -MPOSIX -e "$runner_pl" "$timeout_s" "$2" "$work/run" "$stdin" "$files" "$root" "$PATH" \
    "$pass_names" "$work/shell.case.argv" "$work/core.case.argv" >"$3" 2>"$work/runner.err" \
    || fail_closed "the runner failed on $sname/${1##*/}: $(cat "$work/runner.err")"
}

# build <slice-dir> <out-file>: the comparison file; returns 1 on a difference.
build() {
  load_slice "$1"
  differs=0
  printf 'case\tshell-exit\tshell-error-kind\tshell-stdout\tcore-exit\tcore-error-kind\tcore-stdout\tverdict\n' >"$2"
  for c in "$sdir"/cases/*; do
    [ -d "$c" ] || continue
    cname=${c##*/}
    run_case "$c" 1 "$work/timings"
    se=$(sed -n '1s/^0	\([^	]*\)	.*/\1/p' "$work/timings")
    ce=$(sed -n '2s/^1	\([^	]*\)	.*/\1/p' "$work/timings")
    [ -n "$se" ] && [ -n "$ce" ] || fail_closed "$sname/$cname: the runner reported no status"
    sk=$(error_kind "$work/run/0.err") || exit 5
    ck=$(error_kind "$work/run/1.err") || exit 5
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
    verdict=same
    [ -z "$fields" ] || {
      verdict=differs:${fields#,}
      differs=1
    }
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$cname" "$se" "$sk" "$so" "$ce" "$ck" "$co" "$verdict" >>"$2"
  done
  return "$differs"
}

compare_slice() {
  rc=0
  build "$1" "$work/comparison.tsv" || rc=1
  if [ ! -f "$1/comparison.tsv" ]; then
    say "${1##*/}: no committed comparison.tsv (run: core-compare.sh record $1)"
    rc=1
  elif ! cmp -s "$1/comparison.tsv" "$work/comparison.tsv"; then
    say "${1##*/}: the committed comparison.tsv does not regenerate identically:"
    diff "$1/comparison.tsv" "$work/comparison.tsv" >&2
    rc=1
  fi
  return "$rc"
}

# check_samples <file>: one non-negative decimal per line, at least one.
check_samples() {
  [ -s "$1" ] || fail_closed "$1: no samples"
  if grep -Evq '^[0-9]+(\.[0-9]+)?$' "$1"; then
    fail_closed "$1: a sample is not a non-negative decimal number"
  fi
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
# when the core is slower beyond the shell's spread.
judge() {
  check_samples "$1"
  check_samples "$2"
  set -- "$(stats "$1")" "$(stats "$2")" "${3:-}"
  printf '%s %s\n' "$1" "$2" | awk -v label="$3" '{
    sm = $1; sp = $2; cm = $3
    v = (cm < sm) ? "faster" : (cm <= sm + sp) ? "within" : "slower"
    printf "%sshell-median\t%s\tshell-spread\t%s\tcore-median\t%s\t%s\n", (label == "" ? "" : label "\t"), $1, $2, $3, v
    exit (v == "slower")
  }'
}

speed_slice() {
  load_slice "$1"
  slower=0
  for c in "$sdir"/cases/*; do
    [ -d "$c" ] || continue
    cname=${c##*/}
    run_case "$c" $((runs + 1)) "$work/timings"
    # The first repetition of each side is the discarded warm-up.
    sed 1,2d "$work/timings" >"$work/timed"
    want=$(sed -n '1s/^0	\([^	]*\)	.*/\1/p' "$work/timings")
    if [ -z "$want" ] || [ "$want" = timeout ] \
      || awk -F '\t' -v w="$want" '$2 != w { bad = 1 } END { exit !bad }' "$work/timed"; then
      say "$sname/$cname: a run timed out or its status differs from the shell's first ($want), so its time measures something else"
      slower=1
      continue
    fi
    awk -F '\t' '$1 == 0 { print $3 }' "$work/timed" >"$work/shell.ms"
    awk -F '\t' '$1 == 1 { print $3 }' "$work/timed" >"$work/core.ms"
    judge "$work/shell.ms" "$work/core.ms" "$sname/$cname" || slower=1
  done
  return "$slower"
}

# parse_root <args>: sets root and the remaining slice argument, if any.
parse_root() {
  root=''
  slice_arg=''
  while [ $# -gt 0 ]; do
    case $1 in
      --root)
        [ $# -ge 2 ] || usage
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
    root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 5
  else
    root=$(CDPATH='' cd -- "$root" && pwd -P) || fail_closed "--root $root is not a directory"
  fi
}

# physical <dir>: the slice directory's physical path, so its name is its own.
physical() {
  [ -d "$1" ] || fail_closed "$1 is not a slice directory"
  CDPATH='' cd -- "$1" && pwd -P
}

[ $# -gt 0 ] || usage
cmd=$1
shift
case $cmd in
  --help | -h) usage ;;
  record | compare | speed | check | judge) ;;
  *) usage ;;
esac

work=$(mktemp -d "${TMPDIR:-/tmp}/core-compare.XXXXXX") || exit 5
work=$(CDPATH='' cd -- "$work" && pwd -P) || exit 5
trap 'rm -rf "$work"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

case $cmd in
  judge)
    [ $# -eq 2 ] || usage
    judge "$1" "$2"
    ;;
  record)
    parse_root "$@"
    [ -n "$slice_arg" ] || usage
    s=$(physical "$slice_arg") || exit 5
    rc=0
    build "$s" "$work/comparison.tsv" || rc=1
    if ! cp "$work/comparison.tsv" "$s/comparison.tsv.new" || ! mv "$s/comparison.tsv.new" "$s/comparison.tsv"; then
      fail_closed "cannot write $s/comparison.tsv"
    fi
    exit "$rc"
    ;;
  compare)
    parse_root "$@"
    [ -n "$slice_arg" ] || usage
    s=$(physical "$slice_arg") || exit 5
    compare_slice "$s"
    ;;
  speed)
    parse_root "$@"
    [ -n "$slice_arg" ] || usage
    s=$(physical "$slice_arg") || exit 5
    speed_slice "$s"
    ;;
  check)
    parse_root "$@"
    [ -z "$slice_arg" ] || usage
    worst=0 count=0
    for s in "$root"/core/compare/*; do
      [ -f "$s/slice.conf" ] || continue
      count=$((count + 1))
      (compare_slice "$s")
      rc=$?
      if [ "$rc" = 0 ] && grep -qx 'kind=hook' "$s/slice.conf"; then
        (speed_slice "$s")
        rc=$?
      fi
      [ "$rc" -le "$worst" ] || worst=$rc
    done
    [ "$worst" = 0 ] || exit "$worst"
    printf '%s\n' "$me: $count slice(s) pass"
    ;;
esac
