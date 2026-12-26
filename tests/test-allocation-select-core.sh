#!/bin/bash
# Tests for scripts/allocation-select.sh as a caller of the core's tier
# resolver (`planwright tiers judge`): switched off, or where the core cannot
# answer, the script's own answer stands; live, the core's does (core-rewrite
# REQ-G1.6, REQ-H1.5).
#
# The scripts run from a copy of this tree whose launcher is a stub answering
# from files.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/.." && pwd -P)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"

failures=0
tmp=$(mktemp -d "${TMPDIR:-/tmp}/allocation-select-core.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/tree/libexec" "$tmp/home" || exit 1
cp -R "$repo_root/scripts" "$repo_root/config" "$tmp/tree/" || exit 1
CORE_STUB="$tmp"
export CORE_STUB
cat >"$tmp/tree/libexec/planwright" <<'STUB'
#!/bin/sh
{
  printf '%s' "${PLANWRIGHT_CORE_NO_FETCH-unset}"
  for a in "$@"; do printf '|%s' "$a"; done
  printf '\n'
} >>"$CORE_STUB/log"
cat "$CORE_STUB/answer"
exit "$(cat "$CORE_STUB/rc")"
STUB
chmod +x "$tmp/tree/libexec/planwright"

# expect <label> <exit> <stdout> <stderr text, or -> <args>...
expect() {
  e_label=$1 e_rc=$2 e_out=$3 e_err=$4
  shift 4
  : >"$tmp/log"
  rc=0
  out=$(cd "$tmp" && HOME="$tmp/home" PLANWRIGHT_REPO_ROOT=none /bin/sh "$tmp/tree/scripts/allocation-select.sh" "$@" 2>"$tmp/err") || rc=$?
  case $e_err in
    -) [ ! -s "$tmp/err" ] || rc="$rc with stderr" ;;
    *) grep -qF -- "$e_err" "$tmp/err" || rc="$rc without '$e_err'" ;;
  esac
  if [ "$rc" = "$e_rc" ] && [ "$out" = "$e_out" ]; then
    echo "ok: $e_label"
  else
    echo "FAIL: $e_label: exit $rc, '$out', $(cat "$tmp/err")" >&2
    failures=$((failures + 1))
  fi
}
core() {
  printf '%b' "$1" >"$tmp/answer"
  echo "${2:-0}" >"$tmp/rc"
}
logged() { # <label> <log line, empty for none>
  if [ "$(cat "$tmp/log")" = "$2" ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1: the core was asked '$(cat "$tmp/log")'" >&2
    failures=$((failures + 1))
  fi
}

core 'switch\toff\n'
expect "switched off, the script's answer stands" 0 opus - resolve execution model
logged "and is handed to the core, which downloads nothing" "1|tiers|judge|--shell-exit|0|--shell-out|opus|--|resolve|execution|model"

core 'switch\tlive\nout\tsonnet\nexit\t0\n'
expect "live, the core's answer is the answer" 0 sonnet - resolve execution model
core 'switch\tlive\nout\ta\tb\nout\tc\td\nexit\t0\n'
expect "live, every line of it" 0 "$(printf 'a\tb\nc\td')" - resolve execution model
core 'switch\tlive\nerr\tthe setting is torn\nexit\t4\n'
expect "live, the core's refusal refuses and says why" 4 '' 'the setting is torn' resolve execution model

core 'switch\tlive\nout\tsonnet\n'
expect "an answer cut short is none" 0 opus - resolve execution model
core 'switch\tlive\nexit\t0\n'
expect "a success with no value is none" 0 opus - resolve execution model
core 'switch\tlive\nout\tsonnet\nexit\t0\nmore\n'
expect "an answer with more after its exit is none" 0 opus - resolve execution model
core 'switch\tlive\nerr\tkilled\nexit\t1\n'
expect "an exit this script never gives is none" 0 opus - resolve execution model
core 'switch\tlive\nout\tsonnet\nexit\t0\n' 1
expect "an answer beside a failure is none" 0 opus - resolve execution model
core '' 69
expect "with no core the script's answer stands" 0 opus - resolve execution model

core 'switch\tlive\nout\tsonnet\nexit\t0\n'
expect "a malformed call is refused by the script" 2 '' 'unknown selection key' select nothing
logged "and is not compared" ""
expect "--own answers alone" 0 opus - --own resolve execution model
logged "without asking the core" ""

if [ "$failures" -gt 0 ]; then
  echo "FAIL: $failures check(s) failed" >&2
  exit 1
fi
echo "PASS: test-allocation-select-core"
