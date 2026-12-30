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

# named <file>: whether a line of the file that is not wholly a comment holds
# the option's name, or the file cannot be read. Nothing else of the line is
# read, so a comment behind a value counts.
bom=$(printf '\357\273\277')
named() {
  [ -e "$1" ] || return 1
  [ -f "$1" ] && [ -r "$1" ] || return 0
  awk -v bom="$bom" '
    index($0, bom) == 1 { $0 = substr($0, length(bom) + 1) }
    !/^[ \t]*#/ && /(^|[^A-Za-z0-9_.-])full_suite_command([^A-Za-z0-9_.-]|$)/ { found = 1; exit }
    END { exit !found }
  ' "$1"
}

# flowed <file>: whether a line of the file opens with a flow mapping or list.
# The config reader takes each of its lines alone, so a value in it may be cut.
# It calls a layer malformed for an indented line that is neither blank nor a
# comment, but keeps a byte order mark, so blanks behind one are taken off here.
flowed() {
  awk -v bom="$bom" '
    index($0, bom) == 1 { $0 = substr($0, length(bom) + 1); sub(/^[ \t]+/, "") }
    /^(---[ \t]+)?[[{]/ { found = 1; exit }
    END { exit !found }
  ' "$1"
}

# unread <reason>: the layers cannot be read. The option is refused only where
# a layer file of the primary checkout, this one or the adopter names it, or
# cannot be read itself.
unread() {
  for dir in "${primary:+$primary/.claude}" "${top:+$top/.claude}" "$adopter"; do
    [ -n "$dir" ] && [ -d "$dir" ] || continue
    if [ ! -x "$dir" ] || named "$dir/planwright.yml" || named "$dir/planwright.local.yml"; then
      refuse "cannot be read: $1"
    fi
  done
  exit 0
}

# valued <layer> <file>: refuse where the file names the option and holds a
# flow mapping or list, or the config reader found no value for the option in
# that layer, not even an empty one.
valued() {
  named "$2" || return 0
  ! flowed "$2" || refuse "is named in the $1 layer beside a flow mapping or list, which is not read"
  case $NL$layers in
    *"$NL$1$TAB"*) return 0 ;;
  esac
  refuse "is not set by a plain \`full_suite_command:\` line in the $1 layer, which names it (a comment may, on a line of its own)"
}

script_dir=$(cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
TAB=$(printf '\t')
NL='
'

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
top=$(git rev-parse --show-toplevel 2>/dev/null </dev/null) && top=$(cd -P -- "$top" 2>/dev/null && pwd -P) || top=''
[ -n "$common" ] || refuse "cannot be read: git names no repository here"
adopter=''
[ ! -f "$script_dir/resolve-overlay-root.sh" ] \
  || adopter=$(bash "$script_dir/resolve-overlay-root.sh" adopter 2>/dev/null </dev/null) || adopter=''

# A git directory kept outside its checkout does not say which checkout is the
# primary one, except by core.worktree (a submodule) or from inside it.
git_dir=$(git rev-parse --path-format=absolute --git-dir 2>/dev/null </dev/null) || git_dir=''
if [ -z "$primary" ] && [ "$(git --git-dir="$common" rev-parse --is-bare-repository 2>/dev/null </dev/null)" != true ]; then
  tree=$(git --git-dir="$common" config core.worktree 2>/dev/null </dev/null) || tree=''
  if [ -n "$tree" ]; then
    primary=$(cd -P -- "$common" 2>/dev/null && cd -P -- "$tree" 2>/dev/null && pwd -P) || primary=''
  elif [ "$git_dir" = "$common" ]; then
    primary=$top
  fi
  [ -n "$primary" ] || refuse "cannot be read: the repository's git directory does not name its primary checkout"
  unread "the session recorder finds no primary checkout for this repository's git directory"
fi
if [ -n "$primary" ] && [ -n "$top" ] && [ "$git_dir" = "$common" ] && [ "$top" != "$primary" ]; then
  primary=''
  unread "the repository's git directory lies in another folder than its checkout"
fi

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
# A folder below one that cannot be searched looks absent, so the nearest one
# that is there answers. That holds for a folder given by its own path: one
# reached through a link into such a folder, or derived from the installed
# plugin, still looks absent, as does any where unread answered above.
dir=$adopter
while [ -n "$dir" ] && [ ! -d "$dir" ]; do
  case $dir in
    */*) dir=${dir%/*} ;;
    *) dir='' ;;
  esac
done
[ -z "$dir" ] || [ -x "$dir" ] || refuse "cannot be read: the adopter layer's directory cannot be searched"

# Without a primary checkout (a worktree of a bare repository) no repository
# layer exists, and an adopter value is refused below as anywhere.
rc=0
layers=$(cd -- "${primary:-.}" && PLANWRIGHT_REPO_ROOT=${primary:-none} PLANWRIGHT_CONFIG_STRICT_OVERLAYS=1 \
  /bin/sh "$script_dir/config-get.sh" --layers full_suite_command 2>/dev/null </dev/null) || rc=$?
case $rc in
  0 | 3) ;; # 3: no layer sets it
  *) unread "a layer is malformed, or the config reader failed" ;;
esac
if [ -n "$primary" ]; then
  valued repo-tracked "$found/planwright.yml"
  valued machine-local "$found/planwright.local.yml"
fi
case $layers in
  *repo-tracked"$TAB"* | *machine-local"$TAB"*) ;;
  *) [ -z "$adopter" ] || valued adopter "$adopter/planwright.yml" ;;
esac
[ "$rc" = 0 ] || exit 0

# The last line is the winning layer's, whose empty value turns the option off.
line=${layers##*"$NL"}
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
