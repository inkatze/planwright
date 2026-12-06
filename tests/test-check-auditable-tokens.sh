#!/bin/bash
# Tests for scripts/check-auditable-tokens.sh — security-posture's "Stay
# auditable" line, reworded as language-neutral criteria, keeps every
# normative token the shell-era line carried, each verb with its duty, and
# its docs page exists (core-rewrite REQ-I1.5).
#
# Each case copies the real doctrine file and docs page into a small tree and
# edits the line; the real tree is the passing case.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-check-auditable-tokens.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
G="$REPO_ROOT/scripts/check-auditable-tokens.sh"
DOC=doctrine/security-posture.md
PAGE=docs/core-rewrite/auditability.md

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$G" ] || fail "scripts/check-auditable-tokens.sh missing or not executable"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-check-auditable-tokens.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT

# new_tree <dir>: the doctrine file and the docs page, copied from the real tree.
new_tree() {
  mkdir -p "$1/doctrine" "$1/docs/core-rewrite"
  cp "$REPO_ROOT/$DOC" "$1/$DOC"
  cp "$REPO_ROOT/$PAGE" "$1/$PAGE"
}

# bullet <file>: the Stay auditable bullet, joined onto one line.
bullet() {
  awk '
    /^- \*\*Stay auditable\.\*\*/ { on = 1; line = $0; next }
    on && /^  [^ ]/ { sub(/^ +/, ""); line = line " " $0; next }
    on { exit }
    END { print line }
  ' "$1"
}

# replace_bullet <file> <text>: swap the Stay auditable bullet for <text>,
# one line, keeping the rest of the file.
replace_bullet() {
  awk -v text="$2" '
    /^- \*\*Stay auditable\.\*\*/ { on = 1; print text; next }
    on && /^  [^ ]/ { next }
    { on = 0; print }
  ' "$1" >"$1.new" && mv "$1.new" "$1"
}

# with_bullet <dir> <sed-script>: a fresh tree whose bullet, joined, is the
# real one edited by <sed-script>; fails the test when the edit is a no-op.
with_bullet() {
  new_tree "$1"
  orig=$(bullet "$REPO_ROOT/$DOC")
  edited=$(printf '%s\n' "$orig" | sed "$2")
  [ "$edited" != "$orig" ] || fail "$1: the edit '$2' changed nothing"
  replace_bullet "$1/$DOC" "$edited"
}

run_g() {
  rc=0
  "$G" --root "$1" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

# want_fail <case> <stderr-fragment>
want_fail() {
  [ "$rc" = 1 ] || fail "$1: want exit 1, got $rc: $(cat "$tmp/err")"
  grep -qF -- "$2" "$tmp/err" || fail "$1: stderr should carry '$2': $(cat "$tmp/err")"
}

# --- REQ-I1.5: the real tree passes, and the pass shows each verb with its duty.
run_g "$REPO_ROOT"
[ "$rc" = 0 ] || fail "real tree: exit $rc: $(cat "$tmp/err")"
for t in 'Stay -> auditable' 'are -> small enough to read before trusting' \
  "gated by -> planwright's self-hosting quality guards" \
  'shell lint and secret scan -> lint and secret scan' 'per -> the dogfooding decision D-32'; do
  grep -qF -- "$t" "$tmp/out" || fail "real tree: the pass should show '$t': $(cat "$tmp/out")"
done

# --- a copied tree passes (the fixture builder itself is sound).
new_tree "$tmp/ok"
run_g "$tmp/ok"
[ "$rc" = 0 ] || fail "copied tree: exit $rc: $(cat "$tmp/err")"

# --- the shell-era line itself fails: it names a language and lacks the criteria.
new_tree "$tmp/original"
replace_bullet "$tmp/original/$DOC" "- **Stay auditable.** Scripts are plain portable shell, small enough to read before trusting, and gated by planwright's self-hosting quality guards (shell lint and secret scan, per the dogfooding decision D-32)."
run_g "$tmp/original"
want_fail "shell-era line" "portable shell"
grep -qF 'reproducible build' "$tmp/err" || fail "shell-era line: the missing criteria should be named: $(cat "$tmp/err")"

# --- each verb losing its duty fails, naming the token.
with_bullet "$tmp/no-read" 's/small enough to read before trusting/small/'
run_g "$tmp/no-read"
want_fail "duty dropped" "small enough to read before trusting"

with_bullet "$tmp/no-gate" "s/gated by planwright's self-hosting quality guards/checked/"
run_g "$tmp/no-gate"
want_fail "gate dropped" "gated by"

with_bullet "$tmp/no-d32" 's/D-32/D-31/'
run_g "$tmp/no-d32"
want_fail "decision dropped" "token lost: per -> the dogfooding decision D-32"

with_bullet "$tmp/no-scan" 's/lint and secret scan/lint/'
run_g "$tmp/no-scan"
want_fail "secret scan dropped" "secret scan"

# --- the verb kept but its duty moved off it is a lost token.
with_bullet "$tmp/detached" 's/ are small enough to read before trusting/ are reviewed, and code stays small enough to read before trusting/'
run_g "$tmp/detached"
want_fail "duty detached from its verb" "are -> small enough to read before trusting"

# --- a softened duty fails.
with_bullet "$tmp/soft" 's/ are small enough/ should be small enough/'
run_g "$tmp/soft"
want_fail "softened duty" "should"

with_bullet "$tmp/feasible" 's/ are small enough/ are, where feasible, small enough/'
run_g "$tmp/feasible"
want_fail "hedged duty" "where feasible"

n=0
for w in may might could can ideally preferably optionally generally usually typically \
  'where possible' 'if possible' 'when possible' 'where appropriate' 'try to' 'aim to' \
  'when practical' 'where practical' 'if practical' 'when feasible' 'if feasible' \
  'best effort'; do
  n=$((n + 1))
  with_bullet "$tmp/soft-$n" "s/ are small enough/ are, $w, small enough/"
  run_g "$tmp/soft-$n"
  want_fail "softened by '$w'" "the line says '$w'"
done

# --- each language-neutral criterion is required.
with_bullet "$tmp/no-repo" 's/source in this repository/source published/'
run_g "$tmp/no-repo"
want_fail "source criterion dropped" "source in the repository"

with_bullet "$tmp/no-build" 's/reproducible build/build/'
run_g "$tmp/no-build"
want_fail "build criterion dropped" "reproducible build"

with_bullet "$tmp/no-pin" 's/pinned checksum/checksum/'
run_g "$tmp/no-pin"
want_fail "checksum criterion dropped" "pinned checksum"

with_bullet "$tmp/no-path" 's/resolved literal absolute path/path/'
run_g "$tmp/no-path"
want_fail "path criterion dropped" "resolved literal absolute path"

# shellcheck disable=SC2016 # the backticks are the line's literal text
with_bullet "$tmp/no-agg" 's/under the `check` aggregate/in CI/'
run_g "$tmp/no-agg"
want_fail "aggregate criterion dropped" "check aggregate"

# --- a duty or criterion counts only whole and unnegated.
with_bullet "$tmp/unpinned" 's/pinned checksum/unpinned checksum/'
run_g "$tmp/unpinned"
want_fail "prefixed criterion" "criterion missing: pinned checksum"

with_bullet "$tmp/unresolved" 's/resolved literal/unresolved literal/'
run_g "$tmp/unresolved"
want_fail "prefixed criterion" "criterion missing: resolved literal absolute path"

with_bullet "$tmp/non-repro" 's/a reproducible build/a non-reproducible build/'
run_g "$tmp/non-repro"
want_fail "hyphen-prefixed criterion" "criterion missing: reproducible build"

with_bullet "$tmp/no-build-neg" 's/a reproducible build/no reproducible build/'
run_g "$tmp/no-build-neg"
want_fail "negated criterion" "criterion missing: reproducible build"

with_bullet "$tmp/neg-gap" 's/a reproducible build/does not have a reproducible build/'
run_g "$tmp/neg-gap"
want_fail "criterion negated across words" "criterion missing: reproducible build"

with_bullet "$tmp/lacks" 's/and pinned checksum/and lacks a pinned checksum/'
run_g "$tmp/lacks"
want_fail "criterion denied by 'lacks'" "criterion missing: pinned checksum"

with_bullet "$tmp/isnt" "s/a reproducible build/a build that isn't a reproducible build/"
run_g "$tmp/isnt"
want_fail "criterion denied by a contraction" "criterion missing: reproducible build"

n=0
for neg in lacking neither nor cannot nothing; do
  n=$((n + 1))
  with_bullet "$tmp/neg-$n" "s/a reproducible build/a build, $neg a reproducible build/"
  run_g "$tmp/neg-$n"
  want_fail "criterion denied by '$neg'" "criterion missing: reproducible build"
done

# The window ends three words after the negator: a fourth word frees the phrase.
with_bullet "$tmp/neg-far" 's/a reproducible build/a build not built from one a reproducible build/'
run_g "$tmp/neg-far"
[ "$rc" = 0 ] || fail "negator four words away: want exit 0, got $rc: $(cat "$tmp/err")"

with_bullet "$tmp/neg-hyphen" 's/and pinned checksum/and not a SHA-256 pinned checksum/'
run_g "$tmp/neg-hyphen"
want_fail "criterion denied across a hyphenated word" "criterion missing: pinned checksum"

with_bullet "$tmp/neg-scan" 's/and lint and secret scan/and no lint and secret scan/'
run_g "$tmp/neg-scan"
want_fail "negated duty" "token lost: shell lint and secret scan"

with_bullet "$tmp/d320" 's/D-32/D-320/'
run_g "$tmp/d320"
want_fail "longer decision id" "token lost: per -> the dogfooding decision D-32"

# --- naming a language again fails.
with_bullet "$tmp/shell" 's/in any language/in portable shell/'
run_g "$tmp/shell"
want_fail "language named" "portable shell"

with_bullet "$tmp/go" 's/in any language,/in shell and Go,/'
run_g "$tmp/go"
want_fail "shell and Go named" "names a language ('shell')"

with_bullet "$tmp/python" 's/in any language,/in Python,/'
run_g "$tmp/python"
want_fail "Python named" "names a language ('Python')"

# --- the docs page is required, and the line names it by its resolution path:
# doctrine may not relative-link docs/ (check-doc-links), so a backticked path.
new_tree "$tmp/no-page"
rm "$tmp/no-page/$PAGE"
run_g "$tmp/no-page"
want_fail "docs page missing" "$PAGE"

new_tree "$tmp/empty-page"
: >"$tmp/empty-page/$PAGE"
run_g "$tmp/empty-page"
want_fail "docs page empty" "$PAGE"

# shellcheck disable=SC2016 # the backticks are the line's literal text
with_bullet "$tmp/no-ref" 's|(`docs/core-rewrite/auditability.md`)||'
run_g "$tmp/no-ref"
want_fail "docs reference dropped" "the line does not name its docs page"

# shellcheck disable=SC2016 # the backticks are the line's literal text
with_bullet "$tmp/rel-link" 's|(`docs/core-rewrite/auditability.md`)|([criteria](../docs/core-rewrite/auditability.md))|'
run_g "$tmp/rel-link"
want_fail "relative docs link" "the line relative-links its docs page"

# --- the bullet gone fails, naming the head token.
new_tree "$tmp/no-bullet"
replace_bullet "$tmp/no-bullet/$DOC" "- **Be auditable.** Code is readable."
run_g "$tmp/no-bullet"
want_fail "bullet gone" "Stay -> auditable"

# --- a tree without the doctrine file is a usage-class refusal.
mkdir -p "$tmp/empty"
run_g "$tmp/empty"
[ "$rc" = 2 ] || fail "missing doctrine file: want exit 2, got $rc"
grep -qF "cannot read $DOC" "$tmp/err" || fail "missing doctrine file: stderr should name it: $(cat "$tmp/err")"

rc=0
"$G" --bogus >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "unknown argument: want exit 2, got $rc"

# --- an empty or missing --root is refused, never the default root.
rc=0
"$G" --root "" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "empty --root: want exit 2, got $rc"
rc=0
"$G" --root >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "--root without a value: want exit 2, got $rc"

echo "PASS: test-check-auditable-tokens.sh"
