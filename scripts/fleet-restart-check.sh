#!/bin/sh
# fleet-restart-check.sh — what a restart must leave as it was: recorded
# before the session is stopped, compared after it was resumed. Nothing is
# repaired. The verbs are in usage() below.
#
# Exit: 0 recorded, or no difference; 1 differences; 2 usage; 3 it could not
# be recorded or compared, the time limit included.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH
umask 077

me=fleet-restart-check.sh
script_dir=$(cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
self=$script_dir/fleet-restart-check.sh

die() {
  printf '%s: %s\n' "$me" "$1" >&2
  exit "${2:-2}"
}
usage() {
  cat >&2 <<'USAGE'
usage:
  fleet-restart-check.sh take <out-dir> <worktree> <conversation> [<pid>...]
      record into <out-dir>, which must not be there yet: the start of each process named, the
      length and digest of the conversation file, the worktree's head and
      branch, the entries of its index, and a digest of every changed or
      untracked file git does not ignore. Done within
      PLANWRIGHT_RESTART_RECORD_SECONDS (default 60) or not done. A directory
      that is no git worktree has no head, index or files, and is recorded as
      that
  fleet-restart-check.sh compare <out-dir> <worktree> <conversation>
      print the name of each difference, one per line: `the head`, `the
      branch`, `the index`, `the start of the conversation file`, `the
      worktree, which cannot be read`, or `the file <path>`. A conversation that only grew, and an index git refreshed
      without changing an entry, are no difference
USAGE
  exit 2
}

if command -v sha256sum >/dev/null 2>&1; then
  sha() { sha256sum; }
  # shellcheck disable=SC2016 # expanded by the shell xargs starts
  sha_all='exec sha256sum -- "$@"'
elif command -v shasum >/dev/null 2>&1; then
  sha() { shasum -a 256; }
  # shellcheck disable=SC2016 # expanded by the shell xargs starts
  sha_all='exec shasum -a 256 -- "$@"'
else
  die 'no sha256sum or shasum on this host' 3
fi

# The session may have written its worktree's git configuration, so no program
# that names is run (untrusted-git-lib.sh). A file under a filter then reads as
# changed and is recorded like any other. No read may refresh the index either:
# a restart writes nothing there.
# shellcheck source=scripts/untrusted-git-lib.sh
. "$script_dir/untrusted-git-lib.sh"
gitw() { GIT_OPTIONAL_LOCKS=0 git -C "$wt" "$@"; }

# work_files <out>: `<kind> <digest> <name>` per changed or untracked file,
# sorted by name. A name's control bytes are shown as `?`. A folder git lists
# whole (a repository inside this one, a submodule) counts by every file in it.
work_files() {
  gitw ls-files -z -m -o -d --exclude-standard >"$1.z" || return 1
  : >"$1.regular" && : >"$1.rows" || return 1
  [ -s "$1.z" ] || {
    : >"$1"
    return 0
  }
  (
    cd -- "$wt" || exit 1
    # shellcheck disable=SC2016 # expanded by the shell xargs starts
    xargs -0 sh -c '
      out=$1; shift
      for p; do
        n=$(printf "%s" "$p" | tr "\000-\037\177" "?") || exit 1
        # A name that starts with a dash is no option.
        p=./$p
        if [ -L "$p" ]; then
          l=$(readlink "$p") && d=$(printf "%s" "$l" | cksum) && [ -n "$d" ] || exit 1
          printf "link %s %s\n" "${d%% *}-${d#* }" "$n" >>"$out.rows" || exit 1
        elif [ -f "$p" ]; then
          [ -r "$p" ] || exit 1
          x=file; [ ! -x "$p" ] || x=program
          printf "%s\n" "$x $n" >>"$out.names" && printf "%s\0" "$p" >>"$out.regular" || exit 1
        elif [ -d "$p" ]; then
          find "$p" -name .git -prune -o -type f -print0 >"$out.sub" || exit 1
          xargs -0 cksum <"$out.sub" >"$out.sums" 2>"$out.err" && [ ! -s "$out.err" ] \
            && sort "$out.sums" >"$out.sorted" && d=$(cksum <"$out.sorted") || exit 1
          printf "folder %s %s\n" "${d%% *}-${d#* }" "$n" >>"$out.rows" || exit 1
        elif [ ! -e "$p" ]; then
          printf "gone - %s\n" "$n" >>"$out.rows" || exit 1
        else
          printf "special - %s\n" "$n" >>"$out.rows" || exit 1
        fi
      done' sh "$1" <"$1.z" || exit 1
  ) || return 1
  if [ -s "$1.regular" ]; then
    (cd -- "$wt" && xargs -0 sh -c "$sha_all" sh <"$1.regular") >"$1.digests" || return 1
    awk '
      FILENAME == ARGV[1] { d[FNR] = $1; sub(/^\\/, "", d[FNR]); n = FNR; next }
      { k = $1; sub(/^[^ ]* /, ""); print k " " d[FNR] " " $0; m = FNR }
      END { exit n != m }' "$1.digests" "$1.names" >>"$1.rows" || return 1
  fi
  sort -u "$1.rows" >"$1"
}

# tree_state <dir>: head, branch, index and files of the worktree into <dir>.
tree_state() {
  if ! pw_untrusted_git_env "$wt" || ! gitw rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    # A plain folder only where nothing above it is a repository either.
    ts_d=$(cd -P -- "$wt" && pwd -P) || return 1
    while :; do
      [ ! -e "${ts_d%/}/.git" ] && [ ! -L "${ts_d%/}/.git" ] || return 1
      case $ts_d in / | '') break ;; esac
      ts_d=${ts_d%/*}
    done
    printf 'no git worktree\n' >"$1/head"
    : >"$1/branch" && : >"$1/index" && : >"$1/files"
    return
  fi
  # An unborn branch has no head, which is a state like any other. Git says so
  # with 1, and with anything else that it could not look.
  gitw rev-parse --verify --quiet HEAD >"$1/head" || { [ $? = 1 ] && printf 'none\n' >"$1/head"; } || return 1
  gitw symbolic-ref --quiet HEAD >"$1/branch" || { [ $? = 1 ] && printf 'detached\n' >"$1/branch"; } || return 1
  { gitw ls-files -z --stage && gitw ls-files -z -v; } >"$1/index.z" || return 1
  sha <"$1/index.z" >"$1/index" || return 1
  work_files "$1/files"
}

wc_c() {
  wc_n=$(wc -c <"$1") && [ -n "$wc_n" ] && printf '%s\n' "$((wc_n))"
}

# start_digest <file> <bytes> <dir>: the digest of the file's first bytes. The
# mark in <dir> says that they were read to their end.
start_digest() {
  rm -f -- "$3/start-read"
  sd_d=$({ head -c "$2" "$1" && : >"$3/start-read"; } | sha) && [ -e "$3/start-read" ] && [ -n "${sd_d%% *}" ] \
    && printf '%s\n' "${sd_d%% *}"
}

# differs <name>: one line of what compare prints. A difference that cannot be
# written down must not read as none.
differs() {
  printf '%s\n' "$1" >>"$now/differences" || die 'the comparison cannot be written' 3
}

case ${1:-} in
  take)
    [ $# -ge 4 ] || usage
    limit=${PLANWRIGHT_RESTART_RECORD_SECONDS:-60}
    case $limit in '' | 0* | *[!0-9]* | ???????*) die 'PLANWRIGHT_RESTART_RECORD_SECONDS must be a whole number of seconds, of six digits at most' ;; esac
    rc=0
    /bin/sh "$script_dir/bounded-run.sh" -k 2 "$limit" /bin/sh "$self" _take "$@" </dev/null || rc=$?
    [ "$rc" != 124 ] || die "the record was not complete within ${limit}s" 3
    exit "$rc"
    ;;
  _take)
    shift 2
    [ $# -ge 3 ] || usage
    out=$1 wt=$2 conversation=$3
    shift 3
    mkdir -- "$out" || die 'the record cannot be written' 3 # not-a-lock: private to one restart
    : >"$out/processes" || die 'the record cannot be written' 3
    for p in "$@"; do
      case $p in '' | 0* | *[!0-9]*) usage ;; esac
      start=$(/bin/sh "$script_dir/fleet-death-evidence.sh" start "$p" 2>/dev/null) || start=''
      [ -n "$start" ] || die "the start of process $p cannot be read" 3
      printf '%s\t%s\n' "$p" "$start" >>"$out/processes" || die 'the record cannot be written' 3
    done
    [ -f "$conversation" ] && [ ! -L "$conversation" ] && [ -r "$conversation" ] || die 'the conversation file cannot be read' 3
    size=$(wc_c "$conversation") || die 'the conversation file cannot be read' 3
    # Read to that length, so a line written meanwhile changes neither.
    digest=$(start_digest "$conversation" "$size" "$out") || die 'the conversation file cannot be read' 3
    printf '%s\t%s\n' "$size" "$digest" >"$out/conversation" || die 'the record cannot be written' 3
    tree_state "$out" || die 'the worktree cannot be recorded' 3
    printf 'complete\n' >"$out/complete" || die 'the record cannot be written' 3
    ;;
  compare)
    [ $# -eq 4 ] || usage
    was=$2 wt=$3 conversation=$4
    [ "$(cat "$was/complete" 2>/dev/null)" = complete ] || die 'there is no complete record to compare with' 3
    now=$(mktemp -d "${TMPDIR:-/tmp}/fleet-restart-check.XXXXXX") || die 'no scratch directory' 3
    trap 'rm -rf -- "$now"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    : >"$now/differences" || die 'the comparison cannot be written' 3
    IFS='	' read -r size digest <"$was/conversation" || die 'the record cannot be read' 3
    case $size:$digest in *[!0-9]*:* | :* | *:) die 'the record cannot be read' 3 ;; esac
    if [ ! -f "$conversation" ] || [ ! -r "$conversation" ]; then
      differs 'the start of the conversation file'
    else
      got=$(wc_c "$conversation") || die 'the conversation file cannot be read' 3
      if [ "$got" -ge "$size" ]; then
        got=$(start_digest "$conversation" "$size" "$now") || die 'the conversation file cannot be read' 3
      fi
      [ "$got" = "$digest" ] || differs 'the start of the conversation file'
    fi
    if tree_state "$now"; then
      for f in head branch index; do
        cmp -s "$was/$f" "$now/$f" || differs "the $f"
      done
      # A line in one list alone: the file changed, came or went.
      { sort "$was/files" "$now/files" >"$now/both" && uniq -u "$now/both" >"$now/single" \
        && awk '{ sub(/^[^ ]* [^ ]* /, ""); print "the file " $0 }' "$now/single" >"$now/named" \
        && sort -u "$now/named" >>"$now/differences"; } || die 'the comparison cannot be written' 3
    else
      differs 'the worktree, which cannot be read'
    fi
    cat "$now/differences" || die 'the comparison cannot be read' 3
    [ ! -s "$now/differences" ] || exit 1
    ;;
  *) usage ;;
esac
