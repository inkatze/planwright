#!/bin/sh
# full-suite-command.sh — print the one full suite command this repository
# names in `full_suite_command`, or nothing when it names none.
#
# Usage: full-suite-command.sh
# The value is read at the primary checkout of the current directory's
# repository, from the repo-tracked and machine-local layers alone (the adopter
# layer spans every repository); a malformed layer is never skipped. It is one
# plain command a check command declaration can hold, or it is refused as it
# stands. Exit: 0 printed, or none named; 1 an unusable or unreadable value,
# the reason on stderr; 2 usage, or this script's own directory does not
# resolve.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH

me=full-suite-command.sh
# The guard's MAX_CHECK_WORDS (scripts/worker-command-guard.sh) less the words
# the launcher puts before the command (scripts/worker-session-record.sh).
MAX_SUITE_WORDS=25

[ "$#" -eq 0 ] || {
  printf 'usage: %s\n' "$me" >&2
  exit 2
}

refuse() {
  printf '%s: full_suite_command %s; no suite command is named\n' "$me" "$1" >&2
  exit 1
}

# may_name <checkout>: 0 unless its layer files can be read and none names the
# option.
may_name() {
  [ -d "$1/.claude" ] || return 1
  [ -x "$1/.claude" ] || return 0
  for f in "$1/.claude/planwright.yml" "$1/.claude/planwright.local.yml"; do
    [ -e "$f" ] || continue
    [ -f "$f" ] && [ -r "$f" ] || return 0
    ! grep -q '^[^#]*full_suite_command' "$f" || return 0
  done
  return 1
}

# unread <reason>: the repository's layers cannot be read. The option is
# refused only where it may be set, in the primary checkout or this one.
unread() {
  for checkout in "$primary" "$top"; do
    [ -z "$checkout" ] || ! may_name "$checkout" || refuse "cannot be read: $1"
  done
  exit 0
}

script_dir=$(cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
TAB=$(printf '\t')

# The repository's own files alone answer, never a checkout or a config file
# the environment names.
unset PLANWRIGHT_REPO_ROOT PLANWRIGHT_LOCAL_CONFIG GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
# The primary checkout as scripts/worker-session-record.sh finds it; they
# change together.
common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null </dev/null) || common=''
case $common in
  /*/.git) primary=$(cd -P -- "${common%/.git}" 2>/dev/null && pwd -P) || primary='' ;;
  *) primary='' ;;
esac
top=$(git rev-parse --show-toplevel 2>/dev/null </dev/null) || top=''
[ -n "$common" ] || refuse "cannot be read: git names no repository here"

# The config reader takes a layer directory it cannot locate or search for an
# absent one, so both are checked first.
found=''
[ -z "$primary" ] || [ ! -x "$script_dir/resolve-overlay-root.sh" ] \
  || found=$(cd -- "$primary" && PLANWRIGHT_REPO_ROOT=$primary \
    "$script_dir/resolve-overlay-root.sh" repo-tracked 2>/dev/null </dev/null) || found=''
if [ -n "$primary" ]; then
  [ "$found" = "$primary/.claude" ] || unread "the repository's layers do not resolve"
  [ ! -d "$found" ] || [ -x "$found" ] || unread "a layer directory cannot be searched"
fi

# Without a primary checkout (a worktree of a bare repository) no repository
# layer exists, and an adopter value is refused below as anywhere.
rc=0
layers=$(cd -- "${primary:-.}" && PLANWRIGHT_REPO_ROOT=${primary:-none} PLANWRIGHT_CONFIG_STRICT_OVERLAYS=1 \
  /bin/sh "$script_dir/config-get.sh" --layers full_suite_command 2>/dev/null </dev/null) || rc=$?
case $rc in
  0) ;;
  3) exit 0 ;; # no layer sets it
  *) unread "a layer is malformed, or the config reader failed" ;;
esac

# The last line is the winning layer's, whose empty value turns the option off.
line=${layers##*'
'}
layer=${line%%"$TAB"*}
value=${line#*"$TAB"}
[ -n "$value" ] || [ -n "$primary" ] || unread "no primary checkout resolves from here"
[ -n "$value" ] || exit 0
case $layer in
  repo-tracked | machine-local) ;;
  *) refuse "is set only in the $layer layer, which spans every repository" ;;
esac
case $value in
  *[[:cntrl:]]*) refuse "in the $layer layer holds a control character" ;;
esac

n=0
command=''
for w in $value; do
  case $n:$w in
    0:-* | 0:*=*) refuse "in the $layer layer starts with an option or an assignment, not a command" ;;
  esac
  # The charset of the guard's literal words (check_decl_ok; they change
  # together).
  case $w in
    *[!A-Za-z0-9._/:=@%,+-]*) refuse "in the $layer layer is not one plain command (letters, digits and ._/:=@%,+- only, so no placeholder, quote, variable or second command)" ;;
  esac
  n=$((n + 1))
  command=${command:+$command }$w
done
[ "$n" -gt 0 ] || exit 0
[ "$n" -le "$MAX_SUITE_WORDS" ] || refuse "in the $layer layer has more than $MAX_SUITE_WORDS words"
printf '%s\n' "$command"
