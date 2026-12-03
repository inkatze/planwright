#!/bin/sh
# check-core-shims.sh — every scripts/<name>.sh entry point whose body has
# moved into the core is a shim that execs the stable command name, and
# nothing else.
#
# A shim is a script under scripts/ carrying a `# planwright-core-shim: <verb>`
# line. Under a `#!/bin/sh` first line, its code (every line neither blank nor
# a comment) must be exactly, in order:
#   bin=$(cd "$(dirname "$0")/../bin" && pwd -P) || exit 69
#   PATH=$bin:$PATH
#   export PATH
#   exec planwright <verb> "$@"
# Its own tree's bin/ comes first, so the launcher (bin/planwright, which must
# be present and executable) checks the executable against the same install's
# manifest; nothing runs before or after the exec, so no body survives beside
# a shim. 69 is the code reserved across every shim (check-entry-points.sh).
#
# Usage: check-core-shims.sh [--root <dir>]
#   --root  the tree to check; default the repository holding this script.
# Exit codes: 0 every shim conforms (none is a pass); 1 a finding, each named
#   on stderr; 2 usage or an unreadable tree.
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

[ -f "$root/bin/planwright" ] && [ -x "$root/bin/planwright" ] \
  || finding "bin/planwright is missing or not executable: shims have no stable name to exec"

shims=0
for f in "$root"/scripts/*.sh; do
  [ -f "$f" ] || continue
  rel=scripts/${f##*/}
  marked=0
  grep -q '^#[[:space:]]*planwright-core-shim:' "$f" || marked=$?
  case $marked in
    0) ;;
    1) continue ;;
    *)
      finding "$rel: cannot be read, so whether it is a shim is unknown"
      continue
      ;;
  esac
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
    'bin=$(cd "$(dirname "$0")/../bin" && pwd -P) || exit 69' \
    'PATH=$bin:$PATH' \
    'export PATH' \
    "exec planwright $verb \"\$@\"")
  got=$(grep -v '^[[:space:]]*#' "$f" | grep -v '^[[:space:]]*$')
  [ "$got" = "$want" ] \
    || finding "$rel: a shim's code is exactly its own bin/ on PATH and \`exec planwright $verb \"\$@\"\`, nothing else"
done

if [ "$findings" -gt 0 ]; then
  printf '%s\n' "$me: $findings finding(s) over $shims shim(s)" >&2
  exit 1
fi
printf '%s\n' "$me: $shims shim(s) conform"
