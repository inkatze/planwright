#!/bin/sh
# check-core-shims.sh — every scripts/*.sh carrying a
# `# planwright-core-shim: <verb>` line is, under a `#!/bin/sh` first line,
# exactly these two code lines and nothing else:
#   libexec=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../libexec" && pwd -P) || exit 69
#   exec "$libexec/planwright" <verb> "$@"
# so it runs its own tree's launcher by path whatever PATH or CDPATH say, and
# no body survives beside it. 69 is every shim's code (check-entry-points.sh).
#
# Usage: check-core-shims.sh [--root <dir>]   (default: this script's repo)
# Exit codes: 0 every shim conforms (none is a pass); 1 findings, on stderr;
#   2 usage or an unreadable tree.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=check-core-shims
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
[ -d "$root/scripts" ] || {
  printf '%s\n' "$me: $root has no scripts/ directory" >&2
  exit 2
}

findings=0
finding() {
  printf '%s\n' "$me: $*" >&2
  findings=$((findings + 1))
}

[ -f "$root/libexec/planwright" ] && [ -x "$root/libexec/planwright" ] \
  || finding "libexec/planwright is missing or not executable: shims have no stable name to exec"

# Unreadable scripts are findings: whether one is a shim is unknown.
unread=0
for f in "$root"/scripts/*.sh; do
  [ -f "$f" ] || continue
  [ -r "$f" ] && continue
  finding "scripts/${f##*/}: cannot be read, so whether it is a shim is unknown"
  unread=1
done
# One search over every script for the marker, not a process per script.
marked=''
set -- "$root"/scripts/*.sh
# An unmatched glob stays literal; a dangling symlink still matched.
if [ -e "$1" ] || [ -L "$1" ]; then
  marked=$(grep -l '^#[[:space:]]*planwright-core-shim:' "$@" 2>/dev/null)
  case $? in
    0 | 1) ;;
    *) [ "$unread" = 1 ] || finding "cannot search scripts/ for shim markers" ;;
  esac
fi

shims=0
set -f
old_ifs=$IFS
IFS='
'
for f in $marked; do
  IFS=$old_ifs
  rel=scripts/${f##*/}
  shims=$((shims + 1))
  verb=$(sed -n 's/^#[[:space:]]*planwright-core-shim:[[:space:]]*//p' "$f")
  if [ "$(printf '%s\n' "$verb" | wc -l | tr -d ' ')" != 1 ] \
    || ! printf '%s\n' "$verb" | grep -Eq '^[a-z][a-z0-9-]*( [a-z][a-z0-9-]*)*$'; then
    finding "$rel: its planwright-core-shim line must name one verb of lowercase words"
    continue
  fi
  [ "$(sed -n 1p "$f")" = '#!/bin/sh' ] || finding "$rel: a shim's first line is #!/bin/sh"
  # shellcheck disable=SC2016 # the shim's own text, compared literally
  want=$(printf '%s\n' \
    'libexec=$(CDPATH='"''"' cd -P -- "$(dirname -- "$0")/../libexec" && pwd -P) || exit 69' \
    "exec \"\$libexec/planwright\" $verb \"\$@\"")
  got=$(grep -v '^[[:space:]]*#' "$f" | grep -v '^[[:space:]]*$')
  [ "$got" = "$want" ] \
    || finding "$rel: a shim's code is exactly its own libexec/ resolved and \`exec \"\$libexec/planwright\" $verb \"\$@\"\`, nothing else"
done
IFS=$old_ifs
set +f

if [ "$findings" -gt 0 ]; then
  printf '%s\n' "$me: $findings finding(s) over $shims shim(s)" >&2
  exit 1
fi
printf '%s\n' "$me: $shims shim(s) conform"
