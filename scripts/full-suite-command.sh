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

# NAMED matches a line whose key is the option in any spelling YAML reads so
# (quoted, indented, in a flow mapping, behind a byte order mark); a comment
# or another key holding the name is no match.
bom=$(printf '\357\273\277')
NAMED="^($bom)?[[:space:]{,?\"'-]*full_suite_command([]}[:space:]\"':,]|\$)|^($bom)?(---[[:space:]]+)?[[:space:]]*[{].*full_suite_command"
# UNCLEAR matches a line that may name any key: one led by a tag, an anchor, an
# alias, a `?` or a merge, or a quoted key or flow mapping holding an escape.
UNCLEAR="^($bom)?(---[[:space:]]+)?[[:space:]]*([!&*?<]|[\"{].*\\\\)"

# may_name <layer directory>: 0 unless its layer files can be read and none
# names the option.
may_name() {
  [ -d "$1" ] || return 1
  [ -x "$1" ] || return 0
  for f in "$1/planwright.yml" "$1/planwright.local.yml"; do
    [ -e "$f" ] || continue
    [ -f "$f" ] && [ -r "$f" ] || return 0
    ! grep -Eq "$NAMED|$UNCLEAR" "$f" || return 0
  done
  return 1
}

# unread <reason>: the layers cannot be read. The option is refused only where
# it may be set: the primary checkout, this one, or the adopter layer.
unread() {
  for dir in "${primary:+$primary/.claude}" "${top:+$top/.claude}" "$adopter"; do
    [ -z "$dir" ] || ! may_name "$dir" || refuse "cannot be read: $1"
  done
  exit 0
}

# misspelled <layer> <file>: refuse where the file names the option in a
# spelling the config reader takes for no option at all.
misspelled() {
  [ -f "$2" ] && [ -r "$2" ] || return 0
  ! grep -v '^full_suite_command:' "$2" | grep -Eq "$NAMED" \
    || refuse "in the $1 layer is not written as a plain \`full_suite_command:\` line"
  ! grep -Eq "$UNCLEAR" "$2" \
    || refuse "may be set in the $1 layer by a line that is not a plain \`key: value\`"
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
  misspelled repo-tracked "$found/planwright.yml"
  misspelled machine-local "$found/planwright.local.yml"
fi

# Without a primary checkout (a worktree of a bare repository) no repository
# layer exists, and an adopter value is refused below as anywhere.
rc=0
layers=$(cd -- "${primary:-.}" && PLANWRIGHT_REPO_ROOT=${primary:-none} PLANWRIGHT_CONFIG_STRICT_OVERLAYS=1 \
  /bin/sh "$script_dir/config-get.sh" --layers full_suite_command 2>/dev/null </dev/null) || rc=$?
case $rc in
  0 | 3) ;; # 3: no layer sets it
  *) unread "a layer is malformed, or the config reader failed" ;;
esac
case $layers in
  *repo-tracked"$TAB"* | *machine-local"$TAB"*) ;;
  *) [ -z "$adopter" ] || misspelled adopter "$adopter/planwright.yml" ;;
esac
[ "$rc" = 0 ] || exit 0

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
