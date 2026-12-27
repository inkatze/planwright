#!/bin/sh
# full-suite-command.sh — print the one full suite command this repository
# names in `full_suite_command`, or nothing when it names none.
#
# Usage: full-suite-command.sh
#
# Read by the launcher, whose session record declares the line that starts the
# command (scripts/worker-session-record.sh), and by /execute-task, which
# starts it, so both judge a value the same way. The repository is the one
# holding the current directory, and the value is read at its primary checkout,
# so an edit in a worker's own worktree changes nothing. Only the repo-tracked
# and machine-local layers may set it: the adopter layer spans every
# repository. A malformed overlay layer is never skipped.
#
# A usable value is one plain command: words a check command declaration holds
# as literals, none a placeholder, the first no assignment and no option, and
# few enough for the whole declaration. Any other value is refused as it
# stands, never repaired.
#
# Exit: 0 the command printed on one line, or nothing printed when none is
#   named; 1 a value that cannot be read or used, the reason on stderr and
#   nothing on stdout; 2 usage, or a broken install.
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

script_dir=$(cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
TAB=$(printf '\t')

# The repository's own files alone answer, never a checkout or a config file
# the environment names.
unset PLANWRIGHT_REPO_ROOT PLANWRIGHT_LOCAL_CONFIG
primary=$(/bin/sh "$script_dir/resolve-root.sh" repo --primary 2>/dev/null </dev/null) \
  || refuse "cannot be read: no primary checkout resolves from here"

rc=0
layers=$(cd -- "$primary" && PLANWRIGHT_REPO_ROOT=$primary PLANWRIGHT_CONFIG_STRICT_OVERLAYS=1 \
  /bin/sh "$script_dir/config-get.sh" --layers full_suite_command 2>/dev/null </dev/null) || rc=$?
case $rc in
  0) ;;
  3) exit 0 ;; # no layer sets it
  *) refuse "cannot be read (a malformed overlay layer?)" ;;
esac

# The last line is the winning layer's, whose empty value turns the option off.
line=${layers##*'
'}
layer=${line%%"$TAB"*}
value=${line#*"$TAB"}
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
