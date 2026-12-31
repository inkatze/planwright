#!/bin/sh
# check-entry-points.sh — hold every script entry point to the contract its
# recorded fixture froze, so a migration that swaps an implementation behind
# the path cannot change what a caller sees.
#
# ENTRY POINTS. Every script the partition passed in reports with a `git`,
# `githook`, `hook`, or `skill` caller: what a tracked git hook, a hook
# registration, or a skill body names. The caller computes the partition
# (the check:entry-points task does), so the partition script keeps no script
# caller and stays in the dev-check tier.
#
# FIXTURES. One directory per entry point under tests/fixtures/entry-points/,
# at the entry point's repository path (tests/fixtures/entry-points/scripts/
# x.sh/), holding:
#   args     the arguments, one per line (an empty file passes none)
#   stdin    optional; the bytes fed on stdin (absent: /dev/null)
#   stdout   the exact stdout bytes
#   exit     the exit code
#   stderr   the stderr class: `empty`, or `match <ERE>` that some line of
#            stderr matches
# A directory holding an `exit` file is a fixture.
#
# RUN. Each entry point runs by its path, so its execute bit is part of the
# contract, from the root of a read-only copy of the tree (every top-level
# entry but .git, .claude, and tests), with a clean environment: PATH kept,
# HOME and TMPDIR fresh and empty per run, LC_ALL=C, git confined to the copy,
# and the run bounded by scripts/bounded-run.sh. A core shim gets the tree's
# own core, staged once as a test-only fixture release, since a clean
# environment could only fetch the published one. A fixture is chosen to be
# deterministic and to change nothing: a usage-error or help path, or a hook
# fed a recorded payload. Nothing outside the copy and the sandbox is written.
#
# FINDINGS, each printed and failing the run:
#   - an entry point with no fixture;
#   - a fixture whose entry point is gone from the tree (removed), or is no
#     longer an entry point (the fixture is stale and goes with it);
#   - an entry point that is not executable, or whose run differs from its
#     fixture in exit code, stdout bytes, or stderr class;
#   - a run exiting with the reserved fetch-failure code below, recorded or
#     not: a shim that could not fetch or verify its artifact never meets its
#     stdout contract;
#   - a shim (a layer script carrying a `# planwright-shim-target: <path>`
#     line naming its delegation target by repository path) that the partition
#     flags, or whose target is a layer script the partition flags: no flagged
#     script is migrated. A marker whose target is not one path in the layer's
#     grammar (`./`, `..`, a second word) is a finding too, so a spelling the
#     lookup would miss cannot pass. A core shim (a `# planwright-core-shim:
#     <verb>` line, whose form scripts/check-core-shims.sh holds) the
#     partition flags is a finding the same way.
#
# RECORD. `--record <path> [--stdin <file>] [-- <arg>...]` captures a fixture
# for an entry point from the current implementation: it runs twice, in two
# fresh sandboxes, and refuses a run that differs between them, times out,
# ends on a signal, or exits with the reserved code. It writes the fixture
# whole, replacing any earlier one. The stderr class written is the first
# non-empty stderr line, escaped and anchored; review it before committing,
# and loosen it where the line carries text the script does not own.
#
# Usage: check-entry-points.sh [--repo-root <dir>] --partition <file>
#        check-entry-points.sh [--repo-root <dir>] --partition <file>
#          --record <path> [--stdin <file>] [-- <arg>...]
# Exit codes: 0 clean (or recorded); 1 a finding (each printed); 2 usage
# error; 5 fail-closed (the partition unreadable or malformed, a malformed
# fixture, a fixture path outside the layer's name grammar, the sandbox not
# building, or a recording refused); 128 plus the signal number on HUP, INT
# or TERM.
#
# POSIX sh on the macOS + Linux support bar. All input is data.
set -uf

LC_ALL=C
export LC_ALL
unset CDPATH

me=check-entry-points
# The one code every D-10 shim exits with when its artifact cannot be fetched
# or verified (REQ-E1.2). This is its only definition: the shims, when they
# land, must take this value, and changing it changes what callers already
# distinguish.
reserved_fetch_failure=69
run_bound=60

script_dir=$(cd "$(dirname "$0")" && pwd -P) || exit 2
repo_root=$(cd "$script_dir/.." && pwd -P) || exit 2

usage() {
  printf '%s\n' "usage: check-entry-points.sh [--repo-root <dir>] --partition <file> [--record <path> [--stdin <file>] [-- <arg>...]]" >&2
  exit 2
}

partition="" record="" record_stdin=""
while [ "$#" -gt 0 ]; do
  case $1 in
    --repo-root | --partition | --record | --stdin)
      [ "$#" -ge 2 ] && [ -n "$2" ] || usage
      case $1 in
        --repo-root) repo_root=$2 ;;
        --partition) partition=$2 ;;
        --record) record=$2 ;;
        --stdin) record_stdin=$2 ;;
      esac
      shift 2
      ;;
    --)
      shift
      break
      ;;
    *) usage ;;
  esac
done
[ -n "$partition" ] || usage
[ "$#" -eq 0 ] || [ -n "$record" ] || usage
[ -z "$record_stdin" ] || [ -n "$record" ] || usage

fail_closed() {
  printf '%s\n' "$me: $1; failing closed rather than passing" >&2
  exit 5
}

case $repo_root in -*) repo_root=./$repo_root ;; esac
repo_root=$(cd "$repo_root" && pwd -P) || fail_closed "the repository root does not resolve"
fixtures=$repo_root/tests/fixtures/entry-points
bounded=$script_dir/bounded-run.sh
[ -r "$bounded" ] || fail_closed "broken install: bounded-run.sh is missing or not readable"

work=$(mktemp -d "${TMPDIR:-/tmp}/check-entry-points.XXXXXX") || fail_closed "mktemp -d failed"
[ -n "$work" ] && [ -d "$work" ] || fail_closed "mktemp -d produced no directory"
work=$(cd "$work" && pwd -P) || fail_closed "the work directory does not resolve"
# The sandbox trees are read-only, so they need write access back to go.
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

[ -f "$partition" ] && [ -r "$partition" ] || fail_closed "the partition file is unreadable"
cp "$partition" "$work/partition" || fail_closed "cannot read the partition file"
expected_header=$(printf 'path\ttier\tflag\tcallers\tmutation\tprofile\tunresolved')
IFS= read -r header <"$work/partition" || header=""
[ "$header" = "$expected_header" ] || fail_closed "the partition's header is not the one this guard reads"
# The partition writes `-` for an empty column, so a short row or an empty
# column means a partition this guard cannot read.
awk -F '\t' 'NR > 1 { if (NF != 7) exit 1; for (i = 1; i <= 7; i++) if ($i == "") exit 1 }' \
  "$work/partition" || fail_closed "a partition row is not seven non-empty columns"

# A layer path is a relative path of plain name characters; anything else
# could escape the fixture root or the copy.
valid_path() {
  case $1 in
    '' | /* | *//* | */ | *[!A-Za-z0-9._/-]*) return 1 ;;
    . | ./* | */. | */./* | .. | ../* | */.. | */../*) return 1 ;;
  esac
  return 0
}

awk -F '\t' 'NR > 1 && $4 ~ /(^|,)(git|githook|hook|skill)(,|$)/ { print $1 }' \
  "$work/partition" | sort -u >"$work/entry-points" || fail_closed "cannot read the partition"
awk -F '\t' 'NR > 1 && $3 != "-" { print $1 }' "$work/partition" | sort -u >"$work/flagged" \
  || fail_closed "cannot read the partition"
[ -s "$work/entry-points" ] || fail_closed "the partition names no entry point"
while IFS= read -r ep; do
  valid_path "$ep" || fail_closed "the partition names an entry point outside the path grammar"
done <"$work/entry-points"

# A core shim runs the core, which a clean environment could only fetch. The
# tree's own core is staged once as a test-only fixture release (the suite's
# when it staged one) and the runs get it, so a shim is judged on the code
# it ships with.
core_release='' core_home='' core_opt_in=''
while IFS= read -r ep; do
  [ -f "$repo_root/$ep" ] || continue
  grep -q '^#[[:space:]]*planwright-core-shim:' "$repo_root/$ep" || continue
  if [ -n "${PLANWRIGHT_TEST_CORE_RELEASE:-}" ]; then
    core_release=$PLANWRIGHT_TEST_CORE_RELEASE
  elif [ -r "$repo_root/scripts/stage-core-release.sh" ]; then
    /bin/sh "$repo_root/scripts/stage-core-release.sh" "$work/core-release" >"$work/core-release.log" 2>&1 \
      || fail_closed "the core did not build for the core shims: $(tail -n 3 "$work/core-release.log")"
    core_release=$work/core-release
  fi
  if [ -n "$core_release" ]; then
    core_home=$work/core-home core_opt_in=test-only
    # The registry, lock and rule shims run their shell code while none is installed.
    PLANWRIGHT_CORE_FIXTURE_RELEASE="$core_release" PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only \
      PLANWRIGHT_CORE_HOME="$core_home" "$repo_root/libexec/planwright" --core-fetch >"$work/core-install.log" 2>&1 \
      || fail_closed "the core did not install for the core shims: $(tail -n 3 "$work/core-install.log")"
  fi
  break
done <"$work/entry-points"

# make_sandbox <dir>: a read-only copy of the tree in <dir>/tree.
make_sandbox() {
  mkdir -p -- "$1/tree" || return 1
  set +f
  for e in "$repo_root"/* "$repo_root"/.[!.]* "$repo_root"/..?*; do
    [ -e "$e" ] || [ -h "$e" ] || continue
    case ${e##*/} in .git | .claude | tests) continue ;; esac
    cp -RP -- "$e" "$1/tree/" || {
      set -f
      return 1
    }
  done
  set -f
  chmod -R -- a-w "$1/tree"
}

# run_ep <sandbox> <path> <args-file> <stdin-file> <out-prefix>: run one entry
# point; writes <out-prefix>.out, .err and .rc, and fails when the run did not
# start, so no earlier run's files are read as this one's.
runs=0
run_ep() {
  runs=$((runs + 1))
  rm -f -- "$5.out" "$5.err" "$5.rc"
  [ -r "$4" ] || return 5
  (
    sb=$1 ep=$2 argf=$3 inf=$4 o=$5
    rh=$sb/run$runs
    mkdir -p "$rh/home" "$rh/tmp" || exit 5
    set --
    while IFS= read -r a || [ -n "$a" ]; do
      set -- "$@" "$a"
    done <"$argf"
    cd "$sb/tree" || exit 5
    env -i PATH="$PATH" HOME="$rh/home" TMPDIR="$rh/tmp" LC_ALL=C \
      GIT_CEILING_DIRECTORIES="$sb" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
      PLANWRIGHT_CORE_FIXTURE_RELEASE="$core_release" PLANWRIGHT_CORE_FIXTURE_OPT_IN="$core_opt_in" \
      PLANWRIGHT_CORE_HOME="$core_home" \
      /bin/sh "$bounded" -k 5 "$run_bound" "./$ep" "$@" <"$inf" >"$o.out" 2>"$o.err"
    printf '%s\n' "$?" >"$o.rc"
  ) || return 5
  [ -s "$5.rc" ]
}

# stderr_class <err-file>: the class a recording writes.
stderr_class() {
  if [ ! -s "$1" ]; then
    printf '%s\n' empty
    return
  fi
  line=$(sed -n '/./{p;q;}' "$1" | sed 's/[][\\.^$*+?(){}|]/\\&/g')
  printf 'match ^%s$\n' "$line"
}

# class_holds <class-line> <err-file>
class_holds() {
  case $1 in
    empty) [ ! -s "$2" ] ;;
    'match '?*) grep -Eq -- "${1#match }" "$2" ;;
    *) return 2 ;;
  esac
}

if [ -n "$record" ]; then
  valid_path "$record" || fail_closed "the recorded path is outside the path grammar"
  grep -Fqx -- "$record" "$work/entry-points" || {
    printf '%s\n' "$me: $record is not an entry point; only entry points are recorded" >&2
    exit 1
  }
  : >"$work/args"
  for a in "$@"; do
    case $a in *'
'*) fail_closed "an argument holds a newline, which the args file cannot carry" ;; esac
    printf '%s\n' "$a" >>"$work/args"
  done
  if [ -n "$record_stdin" ]; then
    [ -f "$record_stdin" ] && [ -r "$record_stdin" ] || fail_closed "the --stdin file is unreadable"
    cp "$record_stdin" "$work/stdin" || fail_closed "cannot read the --stdin file"
    inf=$work/stdin
  else
    inf=/dev/null
  fi
  for i in 1 2; do
    make_sandbox "$work/sb$i" || fail_closed "the sandbox copy did not build"
    run_ep "$work/sb$i" "$record" "$work/args" "$inf" "$work/r$i" \
      || fail_closed "the run did not start"
    rc=$(cat "$work/r$i.rc")
    case $rc in
      124 | 125) fail_closed "the run timed out or its bound failed (exit $rc)" ;;
      "$reserved_fetch_failure") fail_closed "the run exited with the reserved fetch-failure code" ;;
    esac
    [ "$rc" -gt 128 ] && fail_closed "the run ended on a signal (exit $rc)"
    stderr_class "$work/r$i.err" >"$work/r$i.class"
  done
  for x in rc out class; do
    cmp -s "$work/r1.$x" "$work/r2.$x" \
      || fail_closed "two runs differ; the fixture would not be deterministic"
  done
  # Built beside its destination and moved in whole, so an interrupted
  # recording never leaves a fixture mixing two contracts.
  dest=$fixtures/$record
  mkdir -p "${dest%/*}" || fail_closed "cannot create the fixture's directory"
  new=$(mktemp -d "${dest%/*}/.record.XXXXXX") || fail_closed "cannot stage the fixture"
  trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work" "$new"' EXIT
  for x in args:args r1.out:stdout r1.rc:exit r1.class:stderr; do
    cp "$work/${x%%:*}" "$new/${x#*:}" || fail_closed "cannot write the fixture"
  done
  if [ -n "$record_stdin" ]; then
    cp "$work/stdin" "$new/stdin" || fail_closed "cannot write the fixture"
  fi
  chmod 755 "$new" || fail_closed "cannot write the fixture"
  if [ -e "$dest" ]; then
    mv "$dest" "$work/old-fixture" || fail_closed "cannot replace the fixture"
  fi
  mv "$new" "$dest" || fail_closed "cannot write the fixture"
  printf '%s\n' "$me: recorded $record (exit $(cat "$work/r1.rc"), stderr $(cat "$work/r1.class"))"
  exit 0
fi

findings=0
finding() {
  printf '%s\n' "$me: $1"
  findings=$((findings + 1))
}

: >"$work/recorded"
if [ -d "$fixtures" ]; then
  find "$fixtures" -type f -name exit >"$work/exit-files" || fail_closed "cannot list the fixtures"
  while IFS= read -r f; do
    p=${f#"$fixtures"/}
    p=${p%/exit}
    valid_path "$p" || fail_closed "a fixture directory is outside the path grammar"
    printf '%s\n' "$p" >>"$work/recorded"
  done <"$work/exit-files"
fi
sort -u "$work/recorded" -o "$work/recorded" || fail_closed "cannot sort the fixtures"

while IFS= read -r ep; do
  grep -Fqx -- "$ep" "$work/recorded" \
    || finding "$ep: an entry point with no recorded fixture (record one with --record $ep)"
done <"$work/entry-points"

make_sandbox "$work/sb" || fail_closed "the sandbox copy did not build"
while IFS= read -r p; do
  d=$fixtures/$p
  if [ ! -e "$repo_root/$p" ] && [ ! -h "$repo_root/$p" ]; then
    finding "$p: a recorded entry point is gone from the tree"
    continue
  fi
  if ! grep -Fqx -- "$p" "$work/entry-points"; then
    finding "$p: no longer an entry point, so its fixture is stale; remove tests/fixtures/entry-points/$p"
    continue
  fi
  for x in args stdout stderr exit; do
    [ -f "$d/$x" ] && [ -r "$d/$x" ] || fail_closed "$p: the fixture's $x is missing or unreadable"
  done
  [ ! -e "$d/stdin" ] || [ -r "$d/stdin" ] || fail_closed "$p: the fixture's stdin is unreadable"
  want_rc=$(cat "$d/exit") || fail_closed "$p: the fixture's exit is unreadable"
  case $want_rc in '' | *[!0-9]*) fail_closed "$p: the fixture's exit is not a number" ;; esac
  [ "$want_rc" -le 255 ] || fail_closed "$p: the fixture's exit is out of range"
  want_class=""
  IFS= read -r want_class <"$d/stderr" || :
  case $want_class in empty | 'match '?*) ;; *) fail_closed "$p: the fixture's stderr class is malformed" ;; esac
  awk 'END { exit NR > 1 }' "$d/stderr" || fail_closed "$p: the fixture's stderr class is malformed (more than one line)"
  if [ ! -x "$repo_root/$p" ]; then
    finding "$p: not executable"
    continue
  fi
  inf=/dev/null
  [ -f "$d/stdin" ] && inf=$d/stdin
  run_ep "$work/sb" "$p" "$d/args" "$inf" "$work/run" || fail_closed "$p: the run did not start"
  rc=$(cat "$work/run.rc")
  if [ "$rc" = "$reserved_fetch_failure" ]; then
    finding "$p: exited $rc, the reserved fetch-failure code: its artifact was not fetched or verified, so the stdout contract was not met"
    continue
  fi
  [ "$rc" = "$want_rc" ] || finding "$p: exit $rc, recorded $want_rc"
  cmp -s "$work/run.out" "$d/stdout" || finding "$p: stdout differs from the recorded bytes"
  class_holds "$want_class" "$work/run.err"
  case $? in
    0) ;;
    1) finding "$p: stderr is not in the recorded class ($want_class)" ;;
    *) fail_closed "$p: the stderr class does not evaluate" ;;
  esac
done <"$work/recorded"

awk -F '\t' 'NR > 1 { print $1 }' "$work/partition" >"$work/layer"
while IFS= read -r s; do
  valid_path "$s" || fail_closed "the partition names a script outside the path grammar"
  [ -f "$repo_root/$s" ] || continue
  # Read loosely (any spacing, a CR), then held to the path grammar, so a
  # spelling the flagged-list lookup would miss is a finding, never a skip.
  if grep -q '^#[[:space:]]*planwright-core-shim:' "$repo_root/$s"; then
    grep -Fqx -- "$s" "$work/flagged" \
      && finding "$s: a core shim the partition flags; a flagged script is removed or given a caller, never migrated"
    continue
  fi
  grep -q '^#[[:space:]]*planwright-shim-target:' "$repo_root/$s" || continue
  target=$(sed -n 's/^#[[:space:]]*planwright-shim-target:[[:space:]]*//p' "$repo_root/$s" \
    | sed -n '1{s/[[:space:]]*$//;p;}')
  if ! valid_path "$target"; then
    finding "$s: its planwright-shim-target is not one repository path in plain form"
    continue
  fi
  grep -Fqx -- "$s" "$work/flagged" \
    && finding "$s: a shim the partition flags; a flagged script is removed or given a caller, never migrated"
  grep -Fqx -- "$target" "$work/flagged" \
    && finding "$s: delegates to $target, which the partition flags; a flagged script is never migrated"
done <"$work/layer"

[ "$findings" -eq 0 ] || exit 1
exit 0
