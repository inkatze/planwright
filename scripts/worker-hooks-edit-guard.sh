#!/bin/bash
# worker-hooks-edit-guard.sh — the worker tier's PreToolUse hook for the file
# tools (Edit, Write, MultiEdit, NotebookEdit): it refuses a path inside a
# directory git runs hooks from, because a hook is code git runs on the
# worker's next commit.
#
# Usage: worker-hooks-edit-guard.sh < <PreToolUse payload>
# Output: a permissionDecision "deny" with its reason, or nothing (defer); exit 0.
#
# Refused, from the payload's working directory: the hooks directory git runs
# from (core.hooksPath, relative or absolute, or the default one); the
# worktree root's `githooks/` and `.githooks/` and the primary checkout's,
# since a later config edit may wire hooks to either (a deeper `test/githooks/`
# holds fixtures); the same set for the checkout the target sits in, read from
# that checkout's own config; and, outside the worker's worktree, any
# `githooks/` or `.githooks/` component at any depth, which no checkout lookup
# finds when a nested repository, a symlink or core.worktree places it.
# A path is judged by its spelling and by where it resolves (`..`, symlinked
# directories and a symlinked leaf included); hooks directories match under any
# casing, the worker's worktree only exactly.
#
# Fail closed (REQ-B1.3): an unreadable payload, a control character, a field
# or path of PATH_MAX or longer, both path fields at once, a missing jq or git,
# a path that cannot be placed, a signal or a crash all refuse. This is the
# only cover for a `core.hooksPath` directory, which no path rule names.
set -uf
LC_ALL=C
export LC_ALL
unset CDPATH

SIGS='HUP INT QUIT TERM USR1 USR2 ALRM VTALRM PROF XCPU XFSZ'
PATH_MAX=4096

emit_deny() {
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"planwright worker-hooks-edit-guard: '"$1"'"}}'
  exit 0
}

DENY_HOOKS='this path is inside a git hooks directory (core.hooksPath, the default hooks directory, a githooks/ or .githooks/ directory at the worktree or primary checkout root or the same directories of another checkout, or any githooks/ or .githooks/ directory outside this worktree), and a hook is code git runs on the next commit. Hooks are changed by a person.'
DENY_UNREAD='the guard could not read or place this file-tool call, so it cannot tell whether it writes a hooks directory - refusing (fail closed).'

# norm, phys and enclosing set REPLY instead of printing: a command
# substitution is a fork, and forks are most of a call's cost on a loaded host.

# norm <absolute path>: the path with `.`, `..` and empty components folded.
norm() {
  local out='' c old=$IFS
  IFS=/
  # shellcheck disable=SC2086
  set -- $1
  IFS=$old
  for c in "$@"; do
    case $c in
      '' | .) ;;
      ..) out=${out%/*} ;;
      *) out="$out/$c" ;;
    esac
  done
  REPLY=${out:-/}
}

# phys <absolute path>: where the path resolves, symlinked directories and a
# symlinked leaf followed; the part that does not exist yet is appended as
# spelled. A `..` is resolved by the kernel after the symlinks before it, so
# it is never folded lexically here: the existing prefix goes through cd -P.
# Non-zero past the symlink bound, an unreadable folder, or a `..` in the part
# that does not exist. Changes the working directory.
phys() {
  local p=$1 n=0 cur rest c t d base missing old=$IFS
  local -a parts
  while :; do
    n=$((n + 1))
    [ "$n" -le 40 ] || return 1
    IFS=/
    # shellcheck disable=SC2206
    parts=($p)
    IFS=$old
    cur='' rest='' missing=0
    for c in "${parts[@]}"; do
      case $c in
        '' | .) continue ;;
      esac
      if [ "$missing" = 0 ] && { [ -e "$cur/$c" ] || [ -L "$cur/$c" ]; }; then
        cur="$cur/$c"
        continue
      fi
      case $c in
        ..) return 1 ;;
      esac
      missing=1
      rest="$rest/$c"
    done
    [ -n "$cur" ] || cur=/
    if [ -L "$cur" ]; then
      t=$(readlink -- "$cur") || return 1
      case $t in
        /*) p=$t$rest ;;
        *) p=${cur%/*}/$t$rest ;;
      esac
      continue
    fi
    if [ -d "$cur" ]; then
      cd -P -- "$cur" 2>/dev/null || return 1
      base=''
    else
      cd -P -- "${cur%/*}/" 2>/dev/null || return 1
      base="/${cur##*/}"
    fi
    d=$PWD
    [ "$d" != / ] || d=''
    norm "$d$base$rest"
    return 0
  done
}

# under <path> <directory>: both spelled alike (both lowercased, or both exact)
under() {
  case $1/ in
    "$2"/*) return 0 ;;
  esac
  return 1
}

# repo_dirs <folder>: for the checkout holding the folder, sets PREFIX to the
# folder's path below its top level (empty at the top), TOP to the top level,
# and appends to DIRS the directories it runs hooks from (hooks directory, root
# `githooks/` and `.githooks/`, the primary checkout's pair). Non-zero when git
# cannot place the folder or prints anything unexpected.
repo_dirs() {
  local raw line common='' hooks='' i=0
  TOP='' PREFIX=''
  raw=$(git -C "$1" rev-parse --show-prefix --show-toplevel --path-format=absolute --git-common-dir --git-path hooks 2>/dev/null) || return 1
  while IFS= read -r line; do
    case $i:$line in
      0:/*) return 1 ;;
      0:*) PREFIX=$line ;;
      *:/*) ;;
      *) return 1 ;;
    esac
    case $i in
      0) ;;
      1) TOP=$line ;;
      2) common=$line ;;
      *) hooks=$line ;;
    esac
    i=$((i + 1))
  done <<EOF
$raw
EOF
  [ "$i" = 4 ] && [ -n "$TOP" ] && [ -n "$common" ] && [ -n "$hooks" ] || return 1
  DIRS+=("$hooks" "$TOP/githooks" "$TOP/.githooks")
  case ${common##*/} in
    .git) DIRS+=("${common%/*}/githooks" "${common%/*}/.githooks") ;;
  esac
}

# enclosing <absolute path>: sets REPLY to the nearest folder above the path
# that holds a `.git` entry, or to nothing when none does.
enclosing() {
  local d=$1
  REPLY=''
  while [ -n "$d" ]; do
    d=${d%/*}
    if [ -e "${d:-/}/.git" ] || [ -L "${d:-/}/.git" ]; then
      REPLY=${d:-/}
      return 0
    fi
  done
}

main() {
  local payload fields tool path cwd abs lex real owntop wt_phys wt_norm wt_cwd p lexl reall c i n lowered line
  local SEP=$'\001' TOP='' PREFIX='' REPLY=''
  local -a DIRS=() L=() LL=()
  command -v jq >/dev/null 2>&1 || emit_deny "$DENY_UNREAD"
  command -v git >/dev/null 2>&1 || emit_deny "$DENY_UNREAD"
  payload=$(cat) || emit_deny "$DENY_UNREAD"
  # NotebookEdit writes notebook_path and the others file_path, so the field
  # is picked by tool and a call carrying both is refused. A control character
  # in a field could split the joined fields apart, so it is refused too. So is
  # a field of PATH_MAX characters or more, here, since the shell's splitting
  # below costs more than linear time and a long field would outlast the
  # hook's timeout, which lets the call through.
  fields=$(printf '%s' "$payload" | jq -r --argjson max "$PATH_MAX" '
    (.tool_name // "") as $t
    | (.tool_input // {}) as $i
    | if $t == "" then error("no tool")
      elif ($t == "Edit" or $t == "Write" or $t == "MultiEdit" or $t == "NotebookEdit") then
        (if ($i | has("file_path")) and ($i | has("notebook_path")) then error("both path fields") else . end)
        | [$t, (if $t == "NotebookEdit" then $i.notebook_path else $i.file_path end // ""), (.cwd // "")]
        | if any((type != "string") or (length >= $max) or (explode | any(. < 32 or . == 127))) then error("unplaceable field")
          else "G\u0001" + join("\u0001") end
      else "N" end' 2>/dev/null) || emit_deny "$DENY_UNREAD"
  case $fields in
    N) return 0 ;;
    G"$SEP"*) fields=${fields#G"$SEP"} ;;
    *) emit_deny "$DENY_UNREAD" ;;
  esac
  tool=${fields%%"$SEP"*}
  fields=${fields#*"$SEP"}
  path=${fields%%"$SEP"*}
  cwd=${fields#*"$SEP"}
  [ -n "$tool" ] && [ -n "$path" ] || emit_deny "$DENY_UNREAD"
  [ -n "$cwd" ] || cwd=$PWD
  case $cwd in
    /*) ;;
    *) emit_deny "$DENY_UNREAD" ;;
  esac

  # A `~user` path names a home this guard does not resolve, so it is refused.
  case $path in
    '~' | '~'/*)
      [ -n "${HOME:-}" ] || emit_deny "$DENY_UNREAD"
      path=$HOME${path#\~}
      ;;
    '~'*) emit_deny "$DENY_UNREAD" ;;
  esac
  case $path in
    /*) abs=$path ;;
    *) abs=$cwd/$path ;;
  esac
  case $abs in
    /*) ;;
    *) emit_deny "$DENY_UNREAD" ;;
  esac
  # A longer path cannot be written, and the length bounds the walk below.
  [ "${#abs}" -lt "$PATH_MAX" ] && [ "${#cwd}" -lt "$PATH_MAX" ] || emit_deny "$DENY_UNREAD"
  norm "$abs"
  lex=$REPLY
  phys "$abs" || emit_deny "$DENY_UNREAD"
  real=$REPLY
  [ -n "$real" ] || emit_deny "$DENY_UNREAD"

  [ -d "$cwd" ] || emit_deny "$DENY_UNREAD"
  repo_dirs "$cwd" || emit_deny "$DENY_UNREAD"
  owntop=$TOP
  phys "$owntop" || emit_deny "$DENY_UNREAD"
  wt_phys=$REPLY
  norm "$owntop"
  wt_norm=$REPLY
  # The worktree as the cwd spells it, for a path spelled through the same
  # symlinked parent (macOS's /var is one); kept only when it resolves to the
  # worktree itself.
  norm "$cwd"
  wt_cwd=$REPLY
  p=${PREFIX%/}
  if [ -n "$p" ]; then
    case $wt_cwd in
      */"$p") wt_cwd=${wt_cwd%/"$p"} ;;
      *) wt_cwd='' ;;
    esac
  fi
  if [ -n "$wt_cwd" ]; then
    phys "$wt_cwd" && [ "$REPLY" = "$wt_phys" ] || wt_cwd=''
  fi
  # Another checkout's hooks (a sibling worktree's, another repository's) run
  # on that checkout's next commit, so the checkout the target sits in counts
  # too, judged by its own config rather than the worker's environment.
  enclosing "$real"
  if [ -n "$REPLY" ] && [ "$REPLY" != "$wt_phys" ]; then
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_NOSYSTEM GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM
    repo_dirs "$REPLY" || emit_deny "$DENY_UNREAD"
  fi

  L=("$lex" "$real")
  for c in "${DIRS[@]}"; do
    norm "$c"
    L+=("$REPLY")
    phys "$REPLY" || emit_deny "$DENY_UNREAD"
    L+=("$REPLY")
  done
  # One tr for every spelling: bash 3.2 (macOS) has no lowercase expansion.
  lowered=$(printf '%s\n' "${L[@]}" | tr '[:upper:]' '[:lower:]') || emit_deny "$DENY_UNREAD"
  while IFS= read -r line; do
    [ -n "$line" ] || emit_deny "$DENY_UNREAD"
    LL+=("$line")
  done <<EOF
$lowered
EOF
  [ "${#LL[@]}" = "${#L[@]}" ] || emit_deny "$DENY_UNREAD"

  lexl=${LL[0]}
  reall=${LL[1]}
  n=${#LL[@]}
  i=2
  while [ "$i" -lt "$n" ]; do
    if under "$lexl" "${LL[$i]}" || under "$reall" "${LL[$i]}"; then
      emit_deny "$DENY_HOOKS"
    fi
    i=$((i + 1))
  done
  hooks_outside "$lex" "$lexl" "$wt_phys" "$wt_norm" "$wt_cwd"
  hooks_outside "$real" "$reall" "$wt_phys" "$wt_norm" "$wt_cwd"
  return 0
}

# hooks_outside <spelling> <lowercased spelling> <worktree spelling>...:
# refuses a `githooks/` or `.githooks/` component when the spelling lies
# outside every given spelling of the worker's worktree (an empty one is
# skipped). The worktree test is exact: a recased spelling is another folder on
# a case-sensitive filesystem, and only over-refuses on a case-insensitive one.
hooks_outside() {
  local s=$1 l=$2 w
  shift 2
  for w in "$@"; do
    [ -n "$w" ] && under "$s" "$w" && return 0
  done
  case $l/ in
    */githooks/* | */.githooks/*) emit_deny "$DENY_HOOKS" ;;
  esac
}

emit_deny_internal() {
  emit_deny 'the guard stopped before it reached a decision (an internal error or a signal), so this call could not be checked - refusing (fail closed).'
}
# Every catchable signal whose default action ends the process, so none leaves
# the call undecided (a hook that dies without output lets the call through).
# shellcheck disable=SC2086
trap 'emit_deny_internal' $SIGS
trap 'exit 0' PIPE

OUT=$(main "$@")
RC=$?
# The decision is made: a signal now would only print a second document.
# shellcheck disable=SC2086
trap '' $SIGS
if [ -n "$OUT" ]; then
  printf '%s\n' "$OUT"
elif [ "$RC" != 0 ]; then
  emit_deny_internal
fi
exit 0
