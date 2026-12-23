# shellcheck shell=bash
# worker-command-guard-mutation.sh — the shared helper for the worker guard's
# mutation suites (sourced, never executed). A mutant is a deliberately broken
# copy of the guard that approves an unsafe case; the suite it names, run
# against it, must fail. The mutants run side by side.
#
# The sourcing suite sets ROOT and ROUTINE (and SHAPES where it uses it),
# calls mutant once per mutant, then ends with mutant_verdicts, which counts
# every name mutant was called with. Sourcing makes the mutants' scratch and
# removes it on exit.
# shellcheck disable=SC2034 # the suite reads what this sets
LC_ALL=C
export LC_ALL

# shellcheck source=tests/lib/guard-analysis-copy.sh
. "$(dirname "${BASH_SOURCE[0]}")/guard-analysis-copy.sh"

M=$(mktemp -d "${TMPDIR:-/tmp}/guard-mutants.XXXXXX") || exit 1
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$M"' EXIT
names=()

# mutant <name> <sed expression> [<suite>]: a copy of the guard with the
# expression applied and its shape check off, as the suites run the guard, the
# rest of the tree linked in so the copy finds its sibling scripts, run under <suite> (the routine suite by default), its
# verdict left in <dir>/verdict. A mutant that does not change the guard, or
# no longer parses, is a failure of this proof, not a pass of the suite.
mutant() {
  local name=$1 expr=$2 suite=${3:-$ROUTINE} d="$M/$1" f
  names+=("$name")
  mkdir -p "$d/scripts"
  for f in "$ROOT"/scripts/*; do
    [ "${f##*/}" = worker-command-guard.sh ] || ln -s "$f" "$d/scripts/${f##*/}"
  done
  ln -s "$ROOT/config" "$d/config"
  sed "$expr" "$ROOT/scripts/worker-command-guard.sh" >"$d/scripts/worker-command-guard.sh" || {
    printf '%s\n' "FAIL: mutant $name: its sed expression is invalid" >"$d/verdict"
    return
  }
  if cmp -s "$ROOT/scripts/worker-command-guard.sh" "$d/scripts/worker-command-guard.sh"; then
    printf '%s\n' "FAIL: mutant $name did not change the guard" >"$d/verdict"
    return
  fi
  if ! guard_without_plain "$d/scripts/worker-command-guard.sh" "$d/guard" \
    || ! mv "$d/guard" "$d/scripts/worker-command-guard.sh"; then
    printf '%s\n' "FAIL: mutant $name: its shape check could not be turned off" >"$d/verdict"
    return
  fi
  if ! bash -n "$d/scripts/worker-command-guard.sh"; then
    printf '%s\n' "FAIL: mutant $name does not parse" >"$d/verdict"
    return
  fi
  (
    if WCG_HOOK="$d/scripts/worker-command-guard.sh" bash "$suite" >"$d/out" 2>&1; then
      printf '%s\n' "FAIL: ${suite##*/} passes against mutant $name, so it does not guard that case" >"$d/verdict"
    else
      printf '%s\n' "ok: ${suite##*/} fails against mutant $name ($(grep -c '^FAIL' "$d/out") failing rows)" >"$d/verdict"
    fi
  ) &
}

# mutant_verdicts — wait for every mutant, print its verdict, fail unless all
# of them made their suite fail.
mutant_verdicts() {
  wait
  failures=0
  passes=0
  for n in "${names[@]}"; do
    v=$(cat "$M/$n/verdict" 2>/dev/null) || v="FAIL: mutant $n left no verdict"
    case $v in
      ok:*) passes=$((passes + 1)) ;;
      *) failures=$((failures + 1)) ;;
    esac
    printf '%s\n' "$v"
  done
  printf '\nroutine mutation suite: %s passed, %s failed\n' "$passes" "$failures"
  [ "$failures" -eq 0 ]
}
