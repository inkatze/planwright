#!/bin/bash
# Tests for scripts/check-bootstrap-supersession.sh — the bootstrap bundle's
# portable-shell decision keeps its superseded-by note naming core-rewrite's
# Go decision, and its own wording stays as signed (core-rewrite REQ-I1.4).
#
# The fixture bundles are copies of the real design files, edited per case,
# so they track the real text; the real tree is the passing case.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-check-bootstrap-supersession.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
G="$REPO_ROOT/scripts/check-bootstrap-supersession.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$G" ] || fail "scripts/check-bootstrap-supersession.sh missing or not executable"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-check-bootstrap-supersession.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'rm -rf "$tmp"' EXIT

# new_tree <dir>: both design files, copied from the real tree.
new_tree() {
  mkdir -p "$1/specs/bootstrap" "$1/specs/core-rewrite"
  cp "$REPO_ROOT/specs/bootstrap/design.md" "$1/specs/bootstrap/design.md"
  cp "$REPO_ROOT/specs/core-rewrite/design.md" "$1/specs/core-rewrite/design.md"
}

# edit <file> <sed-script>: rewrite <file> in place portably.
edit() {
  sed "$2" "$1" >"$1.new" && mv "$1.new" "$1"
}

# run_g <tree>: the check over <tree>'s spec root.
run_g() {
  rc=0
  "$G" --spec-root "$1/specs" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

# want_err <case> <stderr-fragment>: the last run's stderr carries the fragment.
want_err() {
  grep -qF -- "$2" "$tmp/err" || fail "$1: stderr should carry '$2': $(cat "$tmp/err")"
}

# --- REQ-I1.4: the real bundle passes, its spec root resolved by default.
rc=0
"$G" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "real tree, resolved root: exit $rc: $(cat "$tmp/err")"
grep -q 'D-34' "$tmp/out" || fail "real tree: the pass line should name D-34: $(cat "$tmp/out")"

run_g "$REPO_ROOT"
[ "$rc" = 0 ] || fail "real tree, given root: exit $rc: $(cat "$tmp/err")"

# --- an unedited copy passes (the fixture builder itself is sound).
new_tree "$tmp/ok"
run_g "$tmp/ok"
[ "$rc" = 0 ] || fail "copied tree: exit $rc: $(cat "$tmp/err")"

# --- REQ-I1.4: the fixture bundle with the note removed fails.
new_tree "$tmp/no-note"
edit "$tmp/no-note/specs/bootstrap/design.md" '/^\*\*Superseded-by: core-rewrite D-2\*\*/,/^$/d'
grep -q 'Superseded-by: core-rewrite D-2' "$tmp/no-note/specs/bootstrap/design.md" \
  && fail "no-note fixture still carries the note"
run_g "$tmp/no-note"
[ "$rc" = 1 ] || fail "note removed: want exit 1, got $rc"
grep -q 'superseded-by note' "$tmp/err" || fail "note removed: stderr should name the missing note: $(cat "$tmp/err")"

# --- REQ-I1.4: the fixture bundle whose old wording changed fails.
new_tree "$tmp/reworded"
edit "$tmp/reworded/specs/bootstrap/design.md" 's/^\*\*Decision:\*\* The validator, hooks, and writer scripts are portable shell (bash, POSIX$/**Decision:** The validator, hooks, and writer scripts are portable shell (zsh, POSIX/'
grep -q 'portable shell (zsh, POSIX' "$tmp/reworded/specs/bootstrap/design.md" \
  || fail "reworded fixture: the edit did not apply"
run_g "$tmp/reworded"
[ "$rc" = 1 ] || fail "wording changed: want exit 1, got $rc"
want_err "wording changed" "signed wording changed (first difference at line 3 "

# --- a changed heading is a changed wording too.
new_tree "$tmp/heading"
edit "$tmp/heading/specs/bootstrap/design.md" 's/^### D-34: Implementation runtime is portable POSIX\/bash  (N)$/### D-34: Implementation runtime is portable shell  (N)/'
grep -q '^### D-34: Implementation runtime is portable shell  (N)$' "$tmp/heading/specs/bootstrap/design.md" \
  || fail "heading fixture: the edit did not apply"
run_g "$tmp/heading"
[ "$rc" = 1 ] || fail "heading changed: want exit 1, got $rc"
want_err "heading changed" "signed wording changed (first difference at line 1 "

# --- text appended after the note is a changed wording.
new_tree "$tmp/appended"
edit "$tmp/appended/specs/bootstrap/design.md" '/^executable replaces the shell implementation, and shell stays only as thin shims that exec it\.$/a\
\
A later afterthought.'
grep -q '^A later afterthought\.$' "$tmp/appended/specs/bootstrap/design.md" \
  || fail "appended fixture: the edit did not apply"
run_g "$tmp/appended"
[ "$rc" = 1 ] || fail "text appended after the note: want exit 1, got $rc"
want_err "text appended after the note" "text follows its superseded-by note"

# --- a blank line added before the note is a changed body: trailing blank
# lines count, byte for byte.
new_tree "$tmp/blank"
edit "$tmp/blank/specs/bootstrap/design.md" '/^\*\*Superseded-by: core-rewrite D-2\*\*/i\

'
grep -B2 '^\*\*Superseded-by: core-rewrite D-2\*\*' "$tmp/blank/specs/bootstrap/design.md" | head -n 1 | grep -q '^$' \
  || fail "blank fixture: the edit did not apply"
run_g "$tmp/blank"
[ "$rc" = 1 ] || fail "blank line before the note: want exit 1, got $rc"
want_err "blank line before the note" "signed wording changed (first difference at line 15 "

# --- a relative spec root whose first component holds '=' is still a path:
# awk would read such an operand as an assignment.
new_tree "$tmp/rel=root"
rc=0
(cd "$tmp" && "$G" --spec-root rel=root/specs) >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] || fail "relative root holding '=': exit $rc: $(cat "$tmp/err")"

# --- a copy missing its sourced parser refuses as a broken install.
mkdir -p "$tmp/broken"
cp "$G" "$tmp/broken/"
new_tree "$tmp/broken-tree"
rc=0
"$tmp/broken/check-bootstrap-supersession.sh" --spec-root "$tmp/broken-tree/specs" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "spec-parse.sh missing: want exit 2, got $rc"
want_err "spec-parse.sh missing" "broken install: spec-parse.sh is missing"

# --- a note naming another decision is not the note.
new_tree "$tmp/wrong-target"
edit "$tmp/wrong-target/specs/bootstrap/design.md" 's/^\*\*Superseded-by: core-rewrite D-2\*\*/**Superseded-by: core-rewrite D-3**/'
run_g "$tmp/wrong-target"
[ "$rc" = 1 ] || fail "note naming D-3: want exit 1, got $rc"
grep -q 'superseded-by note' "$tmp/err" || fail "note naming D-3: stderr should name the note: $(cat "$tmp/err")"

# --- the note moved into the next decision is missing from D-34.
new_tree "$tmp/moved"
awk '
  /^\*\*Superseded-by: core-rewrite D-2\*\*/ { held = $0; skip = 1; next }
  skip && /^$/ { skip = 0; next }
  skip { held = held "\n" $0; next }
  { print }
  /^### D-35:/ { print ""; print held }
' "$REPO_ROOT/specs/bootstrap/design.md" >"$tmp/moved/specs/bootstrap/design.md"
run_g "$tmp/moved"
[ "$rc" = 1 ] || fail "note moved under D-35: want exit 1, got $rc"
want_err "note moved under D-35" "D-34 has no superseded-by note"

# --- the named decision must exist in core-rewrite.
new_tree "$tmp/no-target"
edit "$tmp/no-target/specs/core-rewrite/design.md" 's/^### D-2: /### D-2x: /'
run_g "$tmp/no-target"
[ "$rc" = 1 ] || fail "core-rewrite without D-2: want exit 1, got $rc"
want_err "core-rewrite without D-2" "core-rewrite/design.md has no D-2 decision"

# --- a D-2 heading inside a code fence is an illustration, not the decision.
new_tree "$tmp/fenced-d2"
edit "$tmp/fenced-d2/specs/core-rewrite/design.md" 's/^### D-2: /### D-2x: /'
# shellcheck disable=SC2016 # the backticks are the file's literal fence
printf '\n```\n### D-2: A fenced example\n```\n' >>"$tmp/fenced-d2/specs/core-rewrite/design.md"
run_g "$tmp/fenced-d2"
[ "$rc" = 1 ] || fail "fenced D-2 only: want exit 1, got $rc"
want_err "fenced D-2 only" "core-rewrite/design.md has no D-2 decision"

new_tree "$tmp/open-fence"
printf '\n```\nan unclosed fence\n' >>"$tmp/open-fence/specs/core-rewrite/design.md"
run_g "$tmp/open-fence"
[ "$rc" = 2 ] || fail "unclosed fence: want exit 2, got $rc"
want_err "unclosed fence" "open column-0 code fence"

# --- a NUL-bearing design file is malformed input, refused before parsing.
new_tree "$tmp/nul"
printf 'x\000y\n' >>"$tmp/nul/specs/bootstrap/design.md"
run_g "$tmp/nul"
[ "$rc" = 2 ] || fail "NUL byte: want exit 2, got $rc"
want_err "NUL byte" "NUL byte"

# --- D-34 gone entirely fails.
new_tree "$tmp/no-d34"
edit "$tmp/no-d34/specs/bootstrap/design.md" 's/^### D-34: /### D-340: /'
run_g "$tmp/no-d34"
[ "$rc" = 1 ] || fail "no D-34 heading: want exit 1, got $rc"
want_err "no D-34 heading" "has no D-34 decision heading"

# --- a second D-34 heading fails, naming the count.
new_tree "$tmp/two-d34"
printf '\n### D-34: A second decision under the same id\n' >>"$tmp/two-d34/specs/bootstrap/design.md"
run_g "$tmp/two-d34"
[ "$rc" = 1 ] || fail "two D-34 headings: want exit 1, got $rc"
want_err "two D-34 headings" "has 2 D-34 decision headings"

# --- an edit outside D-34 passes: the check pins D-34 alone.
new_tree "$tmp/elsewhere"
# shellcheck disable=SC2016 # the backticks are the file's literal text
edit "$tmp/elsewhere/specs/bootstrap/design.md" 's/^\*\*Decision:\*\* v1 targets GitHub through the `gh` CLI/**Decision:** v1 targets GitHub only through the `gh` CLI/'
grep -q 'v1 targets GitHub only through' "$tmp/elsewhere/specs/bootstrap/design.md" \
  || fail "elsewhere fixture: the edit did not apply"
run_g "$tmp/elsewhere"
[ "$rc" = 0 ] || fail "edit outside D-34: want exit 0, got $rc: $(cat "$tmp/err")"

# --- a tree without the bootstrap design file is a usage-class refusal.
mkdir -p "$tmp/empty"
run_g "$tmp/empty"
[ "$rc" = 2 ] || fail "missing design file: want exit 2, got $rc"
want_err "missing design file" "cannot read bootstrap/design.md"

mkdir -p "$tmp/half/specs/bootstrap"
cp "$REPO_ROOT/specs/bootstrap/design.md" "$tmp/half/specs/bootstrap/design.md"
run_g "$tmp/half"
[ "$rc" = 2 ] || fail "missing core-rewrite design file: want exit 2, got $rc"
want_err "missing core-rewrite design file" "cannot read core-rewrite/design.md"

# --- an unknown argument is a usage error.
rc=0
"$G" --bogus >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "unknown argument: want exit 2, got $rc"

# --- an empty or missing --spec-root is refused, never the resolved root.
rc=0
"$G" --spec-root "" >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "empty --spec-root: want exit 2, got $rc"
rc=0
"$G" --spec-root >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 2 ] || fail "--spec-root without a value: want exit 2, got $rc"

echo "PASS: test-check-bootstrap-supersession.sh"
