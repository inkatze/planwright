#!/bin/bash
# /polish's self-regression stop: a run whose own fixes keep breaking things
# ends at the round that shows it, not at the round cap. A PROSE TETHER, in
# the shape tests/test-handoff-projection.sh uses: the rule lives in
# instructions an agent reads, and the behavioural lane (tests/prompt-evals)
# runs on demand, never in CI. What CI can hold is that every clause of the
# rule stays stated where the loop reads it (one assertion each, labelled
# below) and that /execute-task classifies the stop from polish's table rather
# than a copied list, so a new row needs no second edit.
#
# `set -u` without `-e`: this suite accumulates failures and reports them all.
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd) || {
  echo "FAIL: cannot resolve the script directory" >&2
  exit 1
}
root="$here/.."

fails=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1" >&2
  fails=$((fails + 1))
}

# A section of a markdown file, unwrapped to one line: the source wraps at
# column 79, so a phrase the rule mandates can straddle a line break.
# $1 path, $2 the section's H2 title
section_of() {
  awk -v h="## $2" '$0 == h {f=1; next} /^## /{f=0} f' "$1" | tr '\n' ' ' | tr -s ' '
}

# $1 label, $2 text, $3 ERE
text_matches() {
  if printf '%s' "$2" | grep -Eqi "$3"; then
    pass "$1"
  else
    fail "$1: text does not match /$3/"
  fi
}

safety=$(section_of "$root/skills/polish/SKILL.md" "Safety conditions (mandatory handoff)")
if [ -z "$safety" ]; then
  fail "polish: the Safety conditions section is absent or empty"
else
  row=$(printf '%s' "$safety" | grep -Eo '\| Self-regression \|[^|]*\|' || true)
  if [ -z "$row" ]; then
    fail "polish: the Safety conditions table has no Self-regression row"
  else
    pass "polish: the Safety conditions table has a Self-regression row"
    text_matches "polish: self-regression is the run's own previous fix commit, from the ledger" \
      "$row" "previous iteration.*fix commit.*ledger|ledger.*previous iteration.*fix commit"
    text_matches "polish: attribution comes from the finding naming the commit" \
      "$row" "names (that|the) commit"
    text_matches "polish: or from the defect's absence at the commit's parent" \
      "$row" "absent at that commit's parent"
    text_matches "polish: and its presence at the commit itself" \
      "$row" "present at the commit itself"
    text_matches "polish: a regression the run caused is the round's top finding" \
      "$row" "ranks above every other finding"
    text_matches "polish: the stop ends the run after that round" \
      "$row" "after (that|this) (round|iteration)"
    text_matches "polish: the handoff names the regressing commit" \
      "$row" "handoff naming the commit"
  fi
fi

et=$(tr '\n' ' ' <"$root/skills/execute-task/SKILL.md" | tr -s ' ')
text_matches "execute-task: a polish safety stop is classified from polish's own table" \
  "$et" "\*\*Safety stop\*\* \([^)]*/polish[^)]*Safety conditions[^)]*\): \`failed\`"

if [ "$fails" -eq 0 ]; then
  printf '\nPASS: polish self-regression tethers hold\n'
  exit 0
fi
printf '\nFAIL: %d polish self-regression tether(s) failed\n' "$fails" >&2
exit 1
