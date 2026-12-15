#!/bin/sh
# check-core-placement.sh — the placement guard for the core executable
# (docs/core-rewrite/delivery.md). It fails when:
#   - the plugin carries a top-level bin/ (claude.ai organization plugins and
#     `claude plugin validate --strict` reject one);
#   - a shim does not run its own tree's launcher by a resolved absolute path
#     and the stable command name, so it runs something outside the data
#     folder (check-core-shims.sh, run over the same tree);
#   - hooks/hooks.json calls a script or the launcher by a relative path
#     rather than through the resolved plugin root;
#   - an executable under libexec/ or scripts/ is a binary rather than a
#     script: the executable lives only in the data folder;
#   - the release workflow lacks its signing step (the provenance attestation)
#     or its notice step (the licence NOTICE it uploads).
#
# Usage: check-core-placement.sh [--root <dir>]   (default: this script's repo)
# Exit codes: 0 every placement holds; 1 findings, on stderr; 2 usage or an
#   unreadable tree.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

me=check-core-placement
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
here=$(cd "$(dirname "$0")" && pwd -P) || exit 2
if [ -z "$root" ]; then
  root=$(cd "$here/.." && pwd -P) || exit 2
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

if [ -e "$root/bin" ] || [ -L "$root/bin" ]; then
  finding "the plugin carries a top-level bin/; the launcher is libexec/planwright"
fi

# Its stdout is only its pass line.
shims_err=$(/bin/sh "$here/check-core-shims.sh" --root "$root" 2>&1 >/dev/null)
case $? in
  0) ;;
  1)
    printf '%s\n' "$shims_err" | grep -v ' finding(s) over ' | sed "s/^check-core-shims: /$me: /" >&2
    findings=$((findings + 1))
    ;;
  *) finding "check-core-shims.sh could not read the tree: $shims_err" ;;
esac

if [ -r "$root/hooks/hooks.json" ]; then
  # Each "command" string, its JSON escapes as written.
  # shellcheck disable=SC2016 # ${CLAUDE_PLUGIN_ROOT} is matched as written
  # Every rooted path is masked first, so a relative one later in the same
  # command still counts.
  rel=$(grep -Eo '"command"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"' "$root/hooks/hooks.json" \
    | sed 's/^"command"[[:space:]]*:[[:space:]]*"//; s/"$//' \
    | awk '
      function mask(s, p, i) {
        while ((i = index(s, p)) > 0) s = substr(s, 1, i - 1) "ROOTED" substr(s, i + length(p))
        return s
      }
      {
        c = $0
        c = mask(c, "\\\"${CLAUDE_PLUGIN_ROOT}\\\"/scripts/")
        c = mask(c, "\\\"${CLAUDE_PLUGIN_ROOT}\\\"/libexec/")
        c = mask(c, "${CLAUDE_PLUGIN_ROOT}/scripts/")
        c = mask(c, "${CLAUDE_PLUGIN_ROOT}/libexec/")
        if (c ~ /(^|[^A-Za-z0-9_.-])(scripts|libexec)\//) print
      }')
  if [ -n "$rel" ]; then
    printf '%s\n' "$rel" | while IFS= read -r cmd; do
      printf '%s\n' "$me: hooks/hooks.json: '$cmd' calls a script by a relative path; start it with \"\${CLAUDE_PLUGIN_ROOT}\"/" >&2
    done
    findings=$((findings + 1))
  fi
fi

# Bash 3.2 misparses a case inside $( ), so the walk is a function.
non_scripts() {
  for d in "$root/libexec" "$root/scripts"; do
    [ -d "$d" ] && find "$d" -type f
  done | while IFS= read -r f; do
    [ -x "$f" ] || continue
    first=''
    IFS= read -r first <"$f" 2>/dev/null || :
    case $first in
      '#!'*) ;;
      *) printf '%s\n' "${f#"$root"/}" ;;
    esac
  done
}
binaries=$(non_scripts)
if [ -n "$binaries" ]; then
  printf '%s\n' "$binaries" | while IFS= read -r f; do
    printf '%s\n' "$me: $f: an executable that is no script sits in the plugin tree; the core executable lives only in the data folder" >&2
  done
  findings=$((findings + 1))
fi

wf=$root/.github/workflows/release-assets.yml
if [ ! -r "$wf" ]; then
  finding ".github/workflows/release-assets.yml is missing, so the release has no signing or notice step"
else
  code=$(grep -v '^[[:space:]]*#' "$wf")
  printf '%s\n' "$code" | grep -Eq '^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*actions/attest-build-provenance@' \
    || finding ".github/workflows/release-assets.yml has no signing step (actions/attest-build-provenance)"
  printf '%s\n' "$code" | grep -q 'NOTICE' \
    || finding ".github/workflows/release-assets.yml has no notice step (the NOTICE of the bundled licences)"
fi

if [ "$findings" -gt 0 ]; then
  printf '%s\n' "$me: $findings finding(s)" >&2
  exit 1
fi
printf '%s\n' "$me: the core's placement holds"
