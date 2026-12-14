#!/bin/sh
# check-safety-hooks.sh — the safety-hook list in config/defaults.yml
# (core_safety_hooks) names every hook that declares a gate on one of the
# floor's four kinds of act, and nothing else. A hook declares one with a
# comment line in its script under scripts/:
#   # planwright-floor-gate: <hook-name> <kind> [<kind>...]
# <kind> being merge, message, force-push-or-delete or secret-or-self-edit
# (core/internal/floor/kinds.go). With no verified core on the machine, the
# launcher blocks a listed hook and lets every other hook skip, so a gate left
# off the list would open with the core missing.
#
# Usage: check-safety-hooks.sh [--root <dir>]   (default: this script's repo)
# Exit codes: 0 the list and the declarations agree; 1 findings, on stderr;
#   2 usage or an unreadable tree.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=check-safety-hooks
root=''
while [ $# -gt 0 ]; do
  case $1 in
    --root)
      [ $# -ge 2 ] || {
        printf '%s\n' "$me: --root needs a directory" >&2
        exit 2
      }
      root=$2
      shift 2
      ;;
    *)
      printf '%s\n' "usage: $me [--root <dir>]" >&2
      exit 2
      ;;
  esac
done
if [ -z "$root" ]; then
  root=$(cd "$(dirname "$0")/.." && pwd -P) || exit 2
fi
[ -d "$root/scripts" ] && [ -r "$root/config/defaults.yml" ] || {
  printf '%s\n' "$me: $root has no scripts/ directory or no readable config/defaults.yml" >&2
  exit 2
}

findings=0
finding() {
  printf '%s\n' "$me: $*" >&2
  findings=$((findings + 1))
}

if list=$(awk '
  /^core_safety_hooks:/ {
    v = $0; sub(/^core_safety_hooks:[ \t]*/, "", v); sub(/[ \t]+#.*$/, "", v); gsub(/"/, "", v)
    print v; found = 1; exit
  }
  END { exit !found }' "$root/config/defaults.yml"); then
  :
else
  finding "config/defaults.yml carries no core_safety_hooks list"
  list=''
fi

declared=' '
# Searched from inside scripts/, so a colon in the root's path cannot split a
# line's file name.
decls=$(cd "$root/scripts" && grep -H '^#[[:space:]]*planwright-floor-gate:' -- *.sh)
[ $? -le 1 ] || finding "cannot search scripts/ for floor-gate declarations"
old_ifs=$IFS
IFS='
'
set -f
for line in $decls; do
  IFS=$old_ifs
  file=scripts/${line%%:*}
  body=${line#*:}
  body=$(printf '%s\n' "$body" | sed 's/^#[[:space:]]*planwright-floor-gate:[[:space:]]*//')
  # shellcheck disable=SC2086 # the declaration's words
  set -- $body
  if [ $# -lt 2 ]; then
    finding "$file: a floor-gate declaration names its hook and at least one kind: '$body'"
    continue
  fi
  name=$1
  shift
  case $name in
    [a-z]*) case $name in *[!a-z0-9-]*) name='' ;; esac ;;
    *) name='' ;;
  esac
  if [ -z "$name" ]; then
    finding "$file: a floor-gate declaration's hook name is lowercase letters, digits and hyphens: '$body'"
    continue
  fi
  for kind in "$@"; do
    case $kind in
      merge | message | force-push-or-delete | secret-or-self-edit) ;;
      *) finding "$file: '$kind' is not one of the floor's kinds (merge, message, force-push-or-delete, secret-or-self-edit)" ;;
    esac
  done
  declared="$declared$name "
  case " $list " in
    *" $name "*) ;;
    *) finding "$file: the $name hook declares a floor-kind gate but is missing from core_safety_hooks in config/defaults.yml" ;;
  esac
done
IFS=$old_ifs
for name in $list; do
  case $declared in
    *" $name "*) ;;
    *) finding "core_safety_hooks names $name, which no hook declares (a planwright-floor-gate line)" ;;
  esac
done
set +f

if [ "$findings" -gt 0 ]; then
  printf '%s\n' "$me: $findings finding(s)" >&2
  exit 1
fi
printf '%s\n' "$me: the safety-hook list matches every floor-gate declaration"
