# shellcheck shell=bash
# inception-gate-harness.sh — the shared harness for the inception-gate suites
# (sourced, never executed): the fixture environment, the helper runner, the
# venture builders, and the assertions. Every tests/test-inception-gate*.sh
# suite sources it, so they cannot drift apart on what a fixture venture is.
#
# Sourcing runs setup: it exits the sourcing suite (status 1) when the helper
# is missing, and removes the sandbox on exit. $0 is the sourcing suite.
# shellcheck disable=SC2034 # the suites read what this sets
unset CDPATH
LC_ALL=C
export LC_ALL

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GATE="$REPO_ROOT/scripts/inception-gate.sh"
VALIDATE="$REPO_ROOT/scripts/inception-validate.sh"
RESOLVE_ROOT="$REPO_ROOT/scripts/resolve-root.sh"

# shellcheck source=tests/lib/inception-fixture.sh
. "$REPO_ROOT/tests/lib/inception-fixture.sh"

failures=0
assert_eq() {
  if [ "$2" = "$3" ]; then
    printf '%s\n' "ok: $1"
  else
    printf '%s\n' "FAIL: $1 (expected '$2', got '$3')" >&2
    failures=$((failures + 1))
  fi
}
assert_contains() {
  case "$3" in
    *"$2"*) printf '%s\n' "ok: $1" ;;
    *)
      printf '%s\n' "FAIL: $1 (expected to find '$2' in: $3)" >&2
      failures=$((failures + 1))
      ;;
  esac
}
assert_not_contains() {
  case "$3" in
    *"$2"*)
      printf '%s\n' "FAIL: $1 (did not expect '$2' in: $3)" >&2
      failures=$((failures + 1))
      ;;
    *) printf '%s\n' "ok: $1" ;;
  esac
}

if [ ! -x "$GATE" ]; then
  printf '%s\n' "FAIL: $GATE is missing or not executable" >&2
  exit 1
fi

tmp="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/inception-gate.XXXXXX")" && pwd -P)" || exit 1
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
mkdir -p "$HOME"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
export PLANWRIGHT_ROOT="$REPO_ROOT"
export PLANWRIGHT_INCEPTION_TODAY=2026-10-18
core_cfg="$tmp/core-defaults.yml"
printf 'ventures_root: ~/ventures\n' >"$core_cfg"
export PLANWRIGHT_CONFIG_DEFAULTS="$core_cfg"
export PLANWRIGHT_ADOPTER_OVERLAY="$tmp/no-adopter"
export PLANWRIGHT_REPO_ROOT=none
export PLANWRIGHT_LOCAL_CONFIG=""
unset CLAUDE_PLUGIN_DATA
export PLANWRIGHT_INCEPTION_DATA_DIR="$tmp/data"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

vroot="$HOME/ventures"
mkdir -p "$vroot"

# gate <args...> — run the helper; sets out (stdout+stderr) and rc.
gate() {
  out=$("$GATE" "$@" 2>&1)
  rc=$?
}

# specroot <dir> — the spec root /spec-draft would use in <dir>, the way the
# skill resolves a seed's destination.
specroot() { (unset PLANWRIGHT_REPO_ROOT && cd -- "$1" && "$RESOLVE_ROOT" spec --primary 2>/dev/null); }

# mkv <name> [tracked] — a fresh fixture venture under the ventures root.
mkv() {
  rm -rf "${vroot:?}/$1"
  inception_fixture_write "$vroot/$1" "${2:-untracked}" || exit 1
  git -C "$vroot/$1" init -q || exit 1
}

# set_field <file> <id> <field> <value> — rewrite one register field bullet.
set_field() {
  awk -v id="$2" -v f="$3" -v v="$4" '
    /^#/ { in_e = ($0 ~ /^### / && $2 == id); skip = 0; print; next }
    in_e && index($0, "- **" f ":**") == 1 { print "- **" f ":** " v; skip = 1; next }
    in_e && skip && /^  / { next }
    { skip = 0; print }
  ' "$1" >"$1.new" && mv -- "$1.new" "$1"
}

# ready <dir> — resolve both blocking assumptions with real-world evidence.
ready() {
  set_field "$1/assumptions.md" A-1 Status validated
  set_field "$1/assumptions.md" A-1 Evidence "behavior — T-1 findings"
  set_field "$1/assumptions.md" A-2 Status validated
  set_field "$1/assumptions.md" A-2 Threshold "all three sinks accept a canned write"
  set_field "$1/assumptions.md" A-2 Evidence "costly-signal — workflow audit"
}

validates_clean() {
  "$VALIDATE" "$1" >/dev/null 2>&1
  printf '%s' "$?"
}

status_of() { awk '/^\*\*Status:\*\* / { print $2; exit }' "$1/$2"; }
