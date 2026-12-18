#!/bin/sh
# Unit test for scripts/check-anchor-freshness.sh — the standing anchor
# freshness guard (anchor-integrity Task 4; REQ-D1.1, REQ-D1.2, REQ-D1.3,
# REQ-D1.4, REQ-D1.5; D-6). It is the permanent successor to the one-shot
# landing proof (tests/test-anchor-landing-proof.sh): the recompute walk plus
# the changelog-pairing check, the brief-less error, and the lefthook mirror.
#
# Properties verified (numbered to match the body's check sections):
#   1. Green corpus (REQ-D1.1): a fixture whose brief anchors recompute equal
#      exits 0 and reports one `ok` record per bundle.
#   2. Stale anchor (REQ-D1.1): a recorded hash that no longer recomputes is an
#      error naming both hashes.
#   3. Non-sanctioned form and unparseable entry (REQ-D1.1, REQ-D1.5): a
#      command outside the sanctioned grammar, a shell-injected suffix, a
#      substitution, and an out-of-tree `<spec-dir>` are each refused with no
#      execution side effect; a brief whose entry carries no anchor line at all
#      is an error.
#   4. Most-recent-entry selection (REQ-D1.1): with an older fresh entry and a
#      newer stale one, the newer is the one checked (and vice versa) — including
#      when the entries sit on physically adjacent lines, where a parser that
#      reads ahead can swallow one and anchor on the older hash.
#   5. Every sanctioned form accepted (REQ-D1.1, REQ-F1.1): the canonical
#      repo-relative form, the resolution-aware logical form, and the interim
#      whole-file form each recompute; a sanctioned form that resolves to
#      nothing is the fail-closed absent-anchor-class error; and a bundle
#      missing one of the four files names that cause rather than reporting a
#      mismatch against an anchor computed over the survivors.
#   6. Skip semantics (REQ-D1.4): Draft, Retired, and Superseded bundles are
#      notices and keep the run green; a brief-less Ready bundle is an error
#      naming the repair remedy.
#   7. Known-parked notice (REQ-D1.1): a stale bundle carrying the live
#      `anchor re-review pending` marker in `## Awaiting input` reports as a
#      notice and exits 0; the same words outside that section do not exempt.
#   8. Changelog pairing (REQ-D1.2): an edit to anchored content since the
#      baseline is an error without a dated Changelog entry and green with one;
#      an edit confined to excluded content (a header Status flip, a tasks.md
#      annotation, a block move) stays green with no entry; and an edit made on
#      the baseline branch after the fork point is not this branch's unpaired
#      edit (the comparison is against the merge base, not the ref tip).
#   9. Baseline handling (REQ-D1.2, REQ-D1.5): an unresolvable DEFAULT baseline
#      degrades the pairing check to a skip-with-notice; an explicit
#      `--baseline` that cannot be used is fatal; a baseline value outside the
#      ref grammar is rejected before any git invocation.
#  10. Bundle-identifier grammar (REQ-A1.8): a bundle directory whose name is
#      off-grammar fails closed naming the identifier rule, not the brief.
#  11. Diagnostics are sanitized (REQ-D1.5): control bytes in parsed content do
#      not reach the output raw.
#  12. Wiring (REQ-D1.3): `mise.toml` runs the guard in the `check` aggregate,
#      and `lefthook.yml` mirrors it on pre-commit scoped to staged `specs/**`.
#  13. Draft-amendment park (format-version 2 and 3): a drifted anchor is a
#      known-parked notice only while the brief's last amendment-log entry is
#      an open draft carrying `Anchor re-review: pending`, and only for a clean
#      mismatch. No marker, a marker in an earlier or fenced or misplaced
#      entry, a version 1 bundle, and any anchor line after the marker (the
#      sign-off) leave the drift an error, in the pre-commit hook and in the
#      CI invocation alike.
#
# Runs standalone under /bin/bash (the bash 3.2 floor) and /bin/sh.
set -eu

# Pin the C locale: range patterns are collation-dependent under UTF-8.
LC_ALL=C
export LC_ALL

# A CDPATH-resolved cd echoes the destination into command substitutions,
# corrupting derived paths (house pattern, see sibling tests).
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
repo=$(cd "$here/.." && pwd)
GUARD="$repo/scripts/check-anchor-freshness.sh"
ANCHOR="$repo/scripts/spec-anchor.sh"

fail() {
  printf '%s\n' "FAIL: $1" >&2
  exit 1
}

[ -x "$GUARD" ] || fail "scripts/check-anchor-freshness.sh missing or not executable"
[ -x "$ANCHOR" ] || fail "scripts/spec-anchor.sh missing or not executable"

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

# run_guard <specs-root> [args...] — run the guard, capturing combined output
# in $OUT and the exit code in $RC. The guard is invoked with the fixture's
# specs root so every case is a self-contained corpus.
OUT=
RC=0
run_guard() {
  rg_root=$1
  shift
  RC=0
  OUT=$("$GUARD" "$@" "$rg_root" 2>&1) || RC=$?
}

assert_rc() {
  [ "$RC" = "$2" ] || fail "$1: expected exit $2, got $RC. Output:
$OUT"
}

assert_has() {
  case $OUT in
    *"$2"*) ;;
    *) fail "$1: expected output to contain '$2'. Output:
$OUT" ;;
  esac
}

assert_lacks() {
  case $OUT in
    *"$2"*) fail "$1: expected output NOT to contain '$2'. Output:
$OUT" ;;
    *) ;;
  esac
}

# --- fixture builders ---------------------------------------------------

# make_bundle <specs-root> <name> <status> <body-marker>
make_bundle() {
  mb_dir="$1/$2"
  mkdir -p "$mb_dir"
  printf '%s\n' "# $2 — Requirements" '' "**Status:** $3" '' '## Goal' '' "$4" \
    '' '## Changelog' '' '- 2026-01-01 — Initial draft.' >"$mb_dir/requirements.md"
  printf '%s\n' "# $2 — Design" '' "**Status:** $3" '' '### D-1: A decision' '' 'A design body.' >"$mb_dir/design.md"
  printf '%s\n' "# $2 — Test Spec" '' "**Status:** $3" '' '## REQ-X' '' 'A test-spec body.' >"$mb_dir/test-spec.md"
  cat >"$mb_dir/tasks.md" <<EOF
# $2 — Tasks

**Status:** $3

## Tasks

### Task 1 — A task

- **Deliverables:** A thing.
- **Done when:** The thing exists.
- **Dependencies:** none
- **Citations:** REQ-X1.1
- **Estimated effort:** half day

## Awaiting input

(none yet)
EOF
}

# write_entry <specs-root> <name> <hash> [command] — a single-entry brief.
write_entry() {
  we_cmd=${4:-"scripts/spec-anchor.sh specs/$2"}
  cat >"$1/$2/kickoff-brief.md" <<EOF
# $2 — Kickoff Brief

## Amendment log

Class: expression-only
Anchor: \`$3\` — computed as
\`$we_cmd\`
EOF
}

# append_entry <specs-root> <name> <hash> [command] — a later entry, so the
# brief carries more than one and the most-recent selection is exercised.
append_entry() {
  ae_cmd=${4:-"scripts/spec-anchor.sh specs/$2"}
  cat >>"$1/$2/kickoff-brief.md" <<EOF

### A later amendment

Class: expression-only
Anchor: \`$3\` — computed as
\`$ae_cmd\`
EOF
}

# append_inline_entry <specs-root> <name> <hash> — a later entry in the
# single-line parenthesized layout, appended with no blank line, so two
# `Anchor:` lines land physically adjacent. That adjacency is what a parser
# reading the following line can silently swallow.
append_inline_entry() {
  # SC2016: the backticks are Markdown, not command substitution, and the
  # single quotes keep them literal in the printf format.
  # shellcheck disable=SC2016
  printf 'Anchor: `%s` (`scripts/spec-anchor.sh specs/%s`)\n' "$3" "$2" \
    >>"$1/$2/kickoff-brief.md"
}

# park <specs-root> <name> — write the live park marker into Awaiting input.
park() {
  awk '
    /^## Awaiting input/ { print; print ""; print "- **anchor re-review pending** — routed to its re-review ritual."; skip = 1; next }
    skip && /^\(none yet\)$/ { skip = 0; next }
    { print }
  ' "$1/$2/tasks.md" >"$1/$2/tasks.md.new"
  mv "$1/$2/tasks.md.new" "$1/$2/tasks.md"
}

stale=0000000000000000000000000000000000000000

########################################################################
# 1. Green corpus
########################################################################
f1="$tmp/f1/specs"
mkdir -p "$f1"
make_bundle "$f1" green Ready 'A requirement body.'
write_entry "$f1" green "$("$ANCHOR" "$f1/green")"

run_guard "$f1"
assert_rc "green corpus exits 0" 0
# Assert the record itself, not the bare word "ok": that substring also appears
# in the summary line, so a looser check would pass on a corpus that reported
# nothing at all.
assert_has "green corpus reports an ok record for the bundle" \
  "ok     green — anchor $("$ANCHOR" "$f1/green")"
assert_has "the summary counts exactly one ok and no errors" "1 ok, 0 notice(s), 0 error(s)"

########################################################################
# 2. Stale anchor
########################################################################
f2="$tmp/f2/specs"
mkdir -p "$f2"
make_bundle "$f2" drifted Ready 'A requirement body.'
write_entry "$f2" drifted "$stale"

run_guard "$f2"
assert_rc "a stale anchor fails the guard" 1
assert_has "the stale record names the recorded hash" "$stale"
assert_has "the stale record names the recomputed hash" "$("$ANCHOR" "$f2/drifted")"

########################################################################
# 3. Non-sanctioned forms, injection shapes, and an unparseable entry
########################################################################
f3="$tmp/f3/specs"
mkdir -p "$f3"
for name in nonsanctioned injected substituted outoftree; do
  make_bundle "$f3" "$name" Ready 'A requirement body.'
done
canary="$tmp/f3-canary"
write_entry "$f3" nonsanctioned "$("$ANCHOR" "$f3/nonsanctioned")" "sha1sum specs/nonsanctioned/*"
write_entry "$f3" injected "$("$ANCHOR" "$f3/injected")" "scripts/spec-anchor.sh specs/injected; touch $canary"
# SC2016: the single quotes are the point — the substitution must reach the
# guard as literal recorded bytes, never expanded by this test's own shell.
# shellcheck disable=SC2016
write_entry "$f3" substituted "$("$ANCHOR" "$f3/substituted")" 'scripts/spec-anchor.sh specs/$(id -un)'
write_entry "$f3" outoftree "$("$ANCHOR" "$f3/outoftree")" "scripts/spec-anchor.sh ../../etc"

run_guard "$f3"
assert_rc "non-sanctioned forms fail the guard" 1
for name in nonsanctioned injected substituted outoftree; do
  assert_has "$name is refused as non-sanctioned" "$name"
done
[ ! -e "$canary" ] || fail "the injected suffix executed: $canary exists"

# An entry with no anchor line at all is unparseable, not a silent pass.
f3b="$tmp/f3b/specs"
mkdir -p "$f3b"
make_bundle "$f3b" noentry Ready 'A requirement body.'
printf '%s\n' '# noentry — Kickoff Brief' '' 'Signed off: 2026-01-01' >"$f3b/noentry/kickoff-brief.md"
run_guard "$f3b"
assert_rc "a brief with no anchor entry fails the guard" 1
assert_has "the no-entry record says so" "no parseable anchor entry"

########################################################################
# 4. Most-recent-entry selection
########################################################################
f4="$tmp/f4/specs"
mkdir -p "$f4"
make_bundle "$f4" newerstale Ready 'A requirement body.'
write_entry "$f4" newerstale "$("$ANCHOR" "$f4/newerstale")"
append_entry "$f4" newerstale "$stale"
run_guard "$f4"
assert_rc "an older-fresh/newer-stale pair fails on the newer entry" 1
assert_has "the failure names the newer (stale) hash" "$stale"

f4b="$tmp/f4b/specs"
mkdir -p "$f4b"
make_bundle "$f4b" newerfresh Ready 'A requirement body.'
write_entry "$f4b" newerfresh "$stale"
append_entry "$f4b" newerfresh "$("$ANCHOR" "$f4b/newerfresh")"
run_guard "$f4b"
assert_rc "an older-stale/newer-fresh pair passes on the newer entry" 0

# Adjacency: two single-line entries on consecutive lines, the newer one stale.
# Nothing separates them, so a parser that reads ahead to find the command can
# consume the second entry as the first one's continuation and check the older
# hash — reporting green over a stale anchor, the one failure this guard exists
# to prevent.
f4c="$tmp/f4c/specs"
mkdir -p "$f4c"
make_bundle "$f4c" adjacent Ready 'A requirement body.'
write_entry "$f4c" adjacent "$("$ANCHOR" "$f4c/adjacent")"
append_inline_entry "$f4c" adjacent "$("$ANCHOR" "$f4c/adjacent")"
append_inline_entry "$f4c" adjacent "$stale"
run_guard "$f4c"
assert_rc "an entry adjacent to the previous one is still the one checked" 1
assert_has "the adjacent-entry failure names the newer (stale) hash" "$stale"

# The mirror image, and the reason an off-by-one here is not self-announcing:
# with the fresh entry last, skipping it lands on the older stale one and the
# guard goes red on a bundle that is in fact current.
f4d="$tmp/f4d/specs"
mkdir -p "$f4d"
make_bundle "$f4d" adjacentfresh Ready 'A requirement body.'
write_entry "$f4d" adjacentfresh "$stale"
append_inline_entry "$f4d" adjacentfresh "$stale"
append_inline_entry "$f4d" adjacentfresh "$("$ANCHOR" "$f4d/adjacentfresh")"
run_guard "$f4d"
assert_rc "an adjacent newer-fresh entry is honoured, not skipped" 0

# A most-recent entry that exists but does NOT parse (its command line was
# never written) must fail closed. Falling back to the last entry that happens
# to parse would report green off a superseded record — the same
# anchoring-on-an-older-hash failure the pending-line walk exists to prevent,
# reached by a different door.
f4e="$tmp/f4e/specs"
mkdir -p "$f4e"
make_bundle "$f4e" halfwritten Ready 'A requirement body.'
write_entry "$f4e" halfwritten "$("$ANCHOR" "$f4e/halfwritten")"
cat >>"$f4e/halfwritten/kickoff-brief.md" <<EOF

### A later amendment whose command line never got written

Class: expression-only
Anchor: \`$stale\` — computed as
EOF
run_guard "$f4e"
assert_rc "a malformed most-recent entry fails closed" 1
assert_has "the record names the most-recent entry as the unparseable one" \
  "most recent anchor entry does not parse"
assert_lacks "it does not report green off the older entry" "ok     halfwritten"

########################################################################
# 5. Every sanctioned form; and a form that resolves to nothing
########################################################################
f5="$tmp/f5/specs"
mkdir -p "$f5"

make_bundle "$f5" canonical Ready 'A requirement body.'
write_entry "$f5" canonical "$("$ANCHOR" "$f5/canonical")" "scripts/spec-anchor.sh specs/canonical"

make_bundle "$f5" logical Ready 'A requirement body.'
write_entry "$f5" logical "$("$ANCHOR" "$f5/logical")" "spec-anchor.sh specs/logical"

make_bundle "$f5" interim Ready 'A requirement body.'
interim_hash=$(cd "$f5/interim" && git hash-object requirements.md design.md tasks.md test-spec.md | git hash-object --stdin)
write_entry "$f5" interim "$interim_hash" \
  "git hash-object requirements.md design.md tasks.md test-spec.md | git hash-object --stdin"

# The fixture tree has no scripts/ of its own, so the two script-based forms
# resolve through the root chain — pointed here at this repo.
PLANWRIGHT_ROOT="$repo" run_guard "$f5"
assert_rc "every sanctioned form recomputes" 0
assert_has "the canonical form is accepted" "canonical"
assert_has "the logical form is accepted" "logical"
assert_has "the interim whole-file form is accepted" "interim"

# A sanctioned form that resolves to nothing is the fail-closed
# absent-anchor-class error, never a silent match. The fixture is a tree that
# carries the guard, its grammar lib, and the root helper but no spec-anchor.sh,
# so the checked tree and every arm of the core root chain miss.
f5b="$tmp/f5b"
mkdir -p "$f5b/scripts" "$f5b/specs"
cp "$GUARD" "$repo/scripts/resolve-root.sh" "$f5b/scripts/"
cp "$repo/scripts/spec-parse.sh" "$f5b/scripts/"
make_bundle "$f5b/specs" unresolvable Ready 'A requirement body.'
write_entry "$f5b/specs" unresolvable "$("$ANCHOR" "$f5b/specs/unresolvable")" \
  "spec-anchor.sh specs/unresolvable"
RC=0
OUT=$(PLANWRIGHT_ROOT="$tmp/nowhere" CLAUDE_PLUGIN_ROOT="$tmp/nowhere" CLAUDE_DIR="$tmp/nowhere" \
  /bin/sh "$f5b/scripts/check-anchor-freshness.sh" "$f5b/specs" 2>&1) || RC=$?
assert_rc "an unresolvable sanctioned form fails closed" 1
assert_has "the unresolvable record names the absent-anchor class" "absent-anchor"

# A copy that lost the root helper says so and still searches its own tree.
f5c="$tmp/f5c"
mkdir -p "$f5c/scripts" "$f5c/specs"
cp "$GUARD" "$repo/scripts/spec-parse.sh" "$f5c/scripts/"
make_bundle "$f5c/specs" unresolvable Ready 'A requirement body.'
write_entry "$f5c/specs" unresolvable "$("$ANCHOR" "$f5c/specs/unresolvable")" \
  "spec-anchor.sh specs/unresolvable"
RC=0
OUT=$(PLANWRIGHT_ROOT="$tmp/nowhere" CLAUDE_PLUGIN_ROOT="$tmp/nowhere" CLAUDE_DIR="$tmp/nowhere" \
  /bin/sh "$f5c/scripts/check-anchor-freshness.sh" "$f5c/specs" 2>&1) || RC=$?
assert_rc "without the root helper the form still fails closed" 1
assert_has "without the root helper the run names the broken install" "root helper"

# A bundle missing one of the four files cannot be recomputed by ANY sanctioned
# form, so the record must name that — not blame the anchor. The script forms
# already fail closed; the interim whole-file form is a pipeline whose status
# comes from its last stage, so without a guard it hashes the surviving files
# and reports a confident mismatch over a bundle that is simply incomplete.
f5c="$tmp/f5c/specs"
mkdir -p "$f5c"
make_bundle "$f5c" incomplete Ready 'A requirement body.'
incomplete_hash=$(cd "$f5c/incomplete" && git hash-object requirements.md design.md tasks.md test-spec.md | git hash-object --stdin)
write_entry "$f5c" incomplete "$incomplete_hash" \
  "git hash-object requirements.md design.md tasks.md test-spec.md | git hash-object --stdin"
rm -f "$f5c/incomplete/design.md"
run_guard "$f5c"
assert_rc "an incomplete bundle fails the guard" 1
assert_has "the record names the missing file" "design.md"
assert_lacks "it does not misreport an incomplete bundle as an anchor mismatch" "anchor mismatch"

# The same misdiagnosis has a second door. A file that EXISTS but cannot be
# read passes the completeness screen, and the interim form's first stage then
# fails while the second hashes the survivors and succeeds — so the pipeline
# returns 0 with a confident wrong hash. An unreadable file is a tool failure,
# not a stale anchor, and the record has to say so.
f5d="$tmp/f5d/specs"
mkdir -p "$f5d"
make_bundle "$f5d" unreadable Ready 'A requirement body.'
unreadable_hash=$(cd "$f5d/unreadable" && git hash-object requirements.md design.md tasks.md test-spec.md | git hash-object --stdin)
write_entry "$f5d" unreadable "$unreadable_hash" \
  "git hash-object requirements.md design.md tasks.md test-spec.md | git hash-object --stdin"
chmod 000 "$f5d/unreadable/design.md"
# As root, or on a mount that ignores the mode, the file stays readable and the
# case would assert nothing. Probe rather than assume, so a vacuous pass is
# reported as the skip it is.
if ! hermetic_access_denied r "$f5d/unreadable/design.md"; then
  echo "skip: unreadable bundle file: the running user still reads design.md under mode 000" >&2
else
  run_guard "$f5d"
  assert_rc "an unreadable bundle file fails the guard" 1
  # Match the guard's own wording, not the bare filename: git's "could not
  # open 'design.md'" reaches the captured output too, so a filename-only
  # assertion would pass without the guard saying anything.
  assert_has "the record names the unreadable file" "design.md cannot be read"
  assert_lacks "it does not misreport an unreadable file as an anchor mismatch" "anchor mismatch"
fi
chmod 644 "$f5d/unreadable/design.md"

########################################################################
# 6. Skip semantics and the brief-less error
########################################################################
f6="$tmp/f6/specs"
mkdir -p "$f6"
make_bundle "$f6" drafted Draft 'A requirement body.'
write_entry "$f6" drafted "$stale"
make_bundle "$f6" retired Retired 'A requirement body.'
write_entry "$f6" retired "$stale"
make_bundle "$f6" superseded Superseded 'A requirement body.'
write_entry "$f6" superseded "$stale"
run_guard "$f6"
assert_rc "Draft and terminal bundles are skipped, not failed" 0
assert_has "the Draft skip is a notice" "Draft"
assert_has "the Retired skip is a notice" "Retired"
assert_has "the Superseded skip is a notice" "Superseded"

f6b="$tmp/f6b/specs"
mkdir -p "$f6b"
make_bundle "$f6b" briefless Ready 'A requirement body.'
run_guard "$f6b"
assert_rc "a brief-less Ready bundle is an error" 1
assert_has "the brief-less error names the repair remedy" "/spec-kickoff"

########################################################################
# 7. Known-parked notice
########################################################################
f7="$tmp/f7/specs"
mkdir -p "$f7"
make_bundle "$f7" parked Ready 'A requirement body.'
write_entry "$f7" parked "$stale"
park "$f7" parked
run_guard "$f7"
assert_rc "a parked stale bundle keeps the guard green" 0
assert_has "the parked bundle reports as known-parked" "known-parked"

# The same words outside `## Awaiting input` are prose, not a park.
f7b="$tmp/f7b/specs"
mkdir -p "$f7b"
make_bundle "$f7b" mislabelled Ready 'Prose mentioning anchor re-review pending.'
write_entry "$f7b" mislabelled "$stale"
printf '\n## Deferred\n\n- anchor re-review pending (a note, in the wrong section)\n' \
  >>"$f7b/mislabelled/tasks.md"
run_guard "$f7b"
assert_rc "a park marker outside Awaiting input does not exempt" 1

########################################################################
# 8. Changelog pairing against a baseline ref
########################################################################
# A real git repo: the pairing check reads the bundle at the baseline ref.
mkrepo() {
  mr_root=$1
  mkdir -p "$mr_root"
  git -C "$mr_root" init -q
  git -C "$mr_root" config user.email t@example.com
  git -C "$mr_root" config user.name Test
  git -C "$mr_root" config commit.gpgsign false
}

commit_all() {
  git -C "$1" add -A
  git -C "$1" -c core.hooksPath=/dev/null commit -q -m "$2"
}

r8="$tmp/r8"
mkrepo "$r8"
mkdir -p "$r8/specs"
make_bundle "$r8/specs" paired Ready 'A requirement body.'
write_entry "$r8/specs" paired "$("$ANCHOR" "$r8/specs/paired")"
commit_all "$r8" "seed"
base=$(git -C "$r8" rev-parse HEAD)

# 8a. An anchored-content edit with no new Changelog entry is an error.
printf '\nAn out-of-flow meaning edit.\n' >>"$r8/specs/paired/design.md"
write_entry "$r8/specs" paired "$("$ANCHOR" "$r8/specs/paired")"
run_guard "$r8/specs" --baseline "$base"
assert_rc "an anchored edit with no Changelog entry fails" 1
assert_has "the pairing error says what is missing" "Changelog"

# 8b. The same edit with a dated Changelog entry is green.
printf '%s\n' '- 2026-02-02 — The out-of-flow edit, recorded.' >>"$r8/specs/paired/requirements.md"
write_entry "$r8/specs" paired "$("$ANCHOR" "$r8/specs/paired")"
run_guard "$r8/specs" --baseline "$base"
assert_rc "an anchored edit paired with a Changelog entry passes" 0

# 8b-ii. The Changelog may live in any of the bundle's four files, not only
#        requirements.md: design.md and test-spec.md carry one in this repo's
#        own corpus, so an edit paired there must count too.
r8e="$tmp/r8e"
mkrepo "$r8e"
mkdir -p "$r8e/specs"
make_bundle "$r8e/specs" designlog Ready 'A requirement body.'
printf '%s\n' '' '## Changelog' '' '- 2026-01-01 — Initial draft.' >>"$r8e/specs/designlog/design.md"
write_entry "$r8e/specs" designlog "$("$ANCHOR" "$r8e/specs/designlog")"
commit_all "$r8e" "seed"
basee=$(git -C "$r8e" rev-parse HEAD)

printf '\nAn out-of-flow meaning edit.\n' >>"$r8e/specs/designlog/test-spec.md"
write_entry "$r8e/specs" designlog "$("$ANCHOR" "$r8e/specs/designlog")"
run_guard "$r8e/specs" --baseline "$basee"
assert_rc "the unpaired edit is caught when no file gained an entry" 1

printf '%s\n' '- 2026-02-02 — The out-of-flow edit, recorded in design.md.' \
  >>"$r8e/specs/designlog/design.md"
write_entry "$r8e/specs" designlog "$("$ANCHOR" "$r8e/specs/designlog")"
run_guard "$r8e/specs" --baseline "$basee"
assert_rc "a Changelog entry in design.md pairs the edit just as one in requirements.md would" 0

# 8c. False-positive direction: edits confined to EXCLUDED content need no
#     entry — a header Status flip, a tasks.md annotation, and a block move.
r8c="$tmp/r8c"
mkrepo "$r8c"
mkdir -p "$r8c/specs"
make_bundle "$r8c/specs" excluded Ready 'A requirement body.'
write_entry "$r8c/specs" excluded "$("$ANCHOR" "$r8c/specs/excluded")"
commit_all "$r8c" "seed"
basec=$(git -C "$r8c" rev-parse HEAD)

for f in requirements design tasks test-spec; do
  sed 's/^\*\*Status:\*\* Ready$/**Status:** Active/' "$r8c/specs/excluded/$f.md" >"$r8c/specs/excluded/$f.md.new"
  mv "$r8c/specs/excluded/$f.md.new" "$r8c/specs/excluded/$f.md"
done
# A state annotation and a block move: both outside the canonical extraction.
awk '
  /^## Tasks$/ { print "## Forward plan"; next }
  /^### Task 1 / { print; print ""; print "- **Status:** implementing"; next }
  { print }
' "$r8c/specs/excluded/tasks.md" >"$r8c/specs/excluded/tasks.md.new"
mv "$r8c/specs/excluded/tasks.md.new" "$r8c/specs/excluded/tasks.md"

run_guard "$r8c/specs" --baseline "$basec"
assert_rc "edits confined to excluded content stay green with no Changelog entry" 0
assert_lacks "no pairing finding is reported for excluded-only edits" "Changelog entry"

# 8d. The baseline moves ahead. An edit made on the BASELINE branch, to a
#     bundle this branch never touched, is not this branch's unpaired edit:
#     the comparison is against the merge base, not the ref tip.
r8d="$tmp/r8d"
mkrepo "$r8d"
mkdir -p "$r8d/specs"
make_bundle "$r8d/specs" untouched Ready 'A requirement body.'
write_entry "$r8d/specs" untouched "$("$ANCHOR" "$r8d/specs/untouched")"
commit_all "$r8d" "seed"
git -C "$r8d" branch -q feature
printf '\nA meaning edit made on the baseline branch.\n' >>"$r8d/specs/untouched/design.md"
write_entry "$r8d/specs" untouched "$("$ANCHOR" "$r8d/specs/untouched")"
commit_all "$r8d" "baseline moves ahead"
mainref=$(git -C "$r8d" rev-parse HEAD)
git -C "$r8d" -c core.hooksPath=/dev/null checkout -q feature
run_guard "$r8d/specs" --baseline "$mainref"
assert_rc "a baseline branch that moved ahead is not an unpaired local edit" 0
assert_lacks "no pairing finding for a bundle this branch never touched" "Changelog entry"

########################################################################
# 9. Baseline handling
########################################################################
# 9a. An unresolvable DEFAULT baseline degrades the pairing check to a notice.
run_guard "$r8/specs"
assert_rc "an unresolvable default baseline degrades, not fails" 0
assert_has "the degradation is announced" "pairing check skipped"

# 9b. An explicit --baseline that cannot be used is fatal.
run_guard "$r8/specs" --baseline refs/heads/no-such-ref
assert_rc "an explicit baseline that does not resolve is fatal" 2
assert_has "the fatal baseline names the failure" "baseline"

# 9c. A baseline value outside the ref grammar is rejected before git runs.
run_guard "$r8/specs" --baseline '--upload-pack=touch /tmp/x'
assert_rc "an out-of-grammar baseline value is rejected" 2

########################################################################
# 10. Bundle-identifier grammar
########################################################################
# A bundle directory whose name is not a valid spec identifier cannot be
# checked at all: fail closed naming that cause, rather than blaming the
# brief's entry for the directory's fault.
f7c="$tmp/f7c/specs"
mkdir -p "$f7c"
make_bundle "$f7c" 'Bad_Name' Ready 'A requirement body.'
write_entry "$f7c" 'Bad_Name' "$("$ANCHOR" "$f7c/Bad_Name")" "scripts/spec-anchor.sh specs/Bad_Name"
run_guard "$f7c"
assert_rc "an off-grammar bundle directory fails closed" 1
assert_has "the off-grammar error names the identifier rule, not the brief" "not a valid spec identifier"
assert_has "the quoted rule is the real one, not a two-character pattern" '^[a-z0-9][a-z0-9-]*$'
assert_lacks "it does not misreport as a non-sanctioned form" "non-sanctioned command form"

# `flight` is reserved (tower-front-door D-11): a bundle directory so named
# fails closed the same way, naming the reservation.
f7d="$tmp/f7d/specs"
mkdir -p "$f7d"
make_bundle "$f7d" 'flight' Ready 'A requirement body.'
# A stale anchor, so a bundle that was checked anyway would add a mismatch.
write_entry "$f7d" 'flight' 0000000000000000000000000000000000000000 "scripts/spec-anchor.sh specs/flight"
run_guard "$f7d"
assert_rc "a bundle named by the reserved identifier fails closed" 1
assert_has "the error names the reservation" "reserved"
assert_lacks "the reserved bundle is skipped, not checked" "anchor mismatch"

########################################################################
# 11. Diagnostics are sanitized
########################################################################
f10="$tmp/f10/specs"
mkdir -p "$f10"
make_bundle "$f10" bytes Ready 'A requirement body.'
# A recorded command carrying an ESC byte: refused as non-sanctioned, and the
# diagnostic must not put the raw escape on the terminal.
esc=$(printf '\033')
write_entry "$f10" bytes "$("$ANCHOR" "$f10/bytes")" "scripts/spec-anchor.sh specs/${esc}[31mbytes"
run_guard "$f10"
assert_rc "a control-byte command is refused" 1
case $OUT in
  *"$esc"*) fail "the diagnostic echoed a raw ESC byte from the recorded command" ;;
  *) ;;
esac

# The other parsed value that reaches a diagnostic is the header Status: the
# grammar lib returns declaration values RAW, and an in-scope status (anything
# outside the Draft/Retired/Superseded literals) is echoed back in the
# brief-less error. It must go through the sanitizer too.
f10b="$tmp/f10b/specs"
mkdir -p "$f10b"
make_bundle "$f10b" statusbytes Ready 'A requirement body.'
sed "s/^\*\*Status:\*\* Ready$/**Status:** Ready${esc}[31mX/" "$f10b/statusbytes/requirements.md" \
  >"$f10b/statusbytes/requirements.md.new"
mv "$f10b/statusbytes/requirements.md.new" "$f10b/statusbytes/requirements.md"
rm -f "$f10b/statusbytes/kickoff-brief.md"
run_guard "$f10b"
assert_rc "a brief-less bundle with a control-byte status is an error" 1
case $OUT in
  *"$esc"*) fail "the diagnostic echoed a raw ESC byte from the parsed Status" ;;
  *) ;;
esac

# A specs root of nothing but slashes strips to the empty string, which is not
# a directory — so the root, which IS one, would be reported as missing. The
# guard has to get past the screen and fail on the real ground (no bundle
# under it), naming a cause the caller can act on.
for slashy in / ////; do
  run_guard "$slashy"
  assert_lacks "a specs root of '$slashy' is not called a non-directory" "not a directory"
  assert_has "a specs root of '$slashy' reports the real cause" "no spec bundle found under"
done

########################################################################
# 12. Wiring: the CI aggregate and the lefthook pre-commit mirror
########################################################################
grep -q 'check:anchor-freshness' "$repo/mise.toml" \
  || fail "mise.toml has no check:anchor-freshness task"
grep -q '"check:anchor-freshness"' "$repo/mise.toml" \
  || fail "mise.toml's check aggregate does not depend on check:anchor-freshness"
grep -q '^lefthook = ' "$repo/mise.toml" \
  || fail "mise.toml pins no lefthook version for the pre-commit mirror"

[ -f "$repo/lefthook.yml" ] || fail "lefthook.yml missing (the pre-commit mirror)"
grep -q 'check-anchor-freshness.sh' "$repo/lefthook.yml" \
  || fail "lefthook.yml does not invoke the guard"
grep -q 'specs/\*\*' "$repo/lefthook.yml" \
  || fail "lefthook.yml does not scope the mirror to staged specs/** content"
grep -q 'no_auto_install: true' "$repo/lefthook.yml" \
  || fail "lefthook.yml must not let lefthook rewrite the tracked githooks/ dir"

[ -x "$repo/githooks/pre-commit" ] \
  || fail "githooks/pre-commit missing or not executable (the mirror's install path)"
grep -q 'lefthook' "$repo/githooks/pre-commit" \
  || fail "githooks/pre-commit does not dispatch to lefthook"

# The mirror is best-effort: with no lefthook on PATH the hook is a clean
# no-op, so a contributor without the toolchain can still commit.
mkdir -p "$tmp/emptypath"
RC=0
OUT=$(cd "$repo" && PATH="$tmp/emptypath" /bin/sh githooks/pre-commit 2>&1) || RC=$?
assert_rc "the pre-commit mirror no-ops when lefthook is absent" 0

# And when lefthook IS available, the config parses and the scoped job is real.
if command -v lefthook >/dev/null 2>&1; then
  RC=0
  OUT=$(cd "$repo" && lefthook validate 2>&1) || RC=$?
  assert_rc "lefthook.yml validates" 0
else
  echo "note: lefthook not on PATH; config asserted statically only"
fi

########################################################################
# 13. Draft-amendment park (format-version 2 and 3)
########################################################################
# declare_v <specs-root> <name> <version> — add a Format-version declaration
# under requirements.md's Status line.
declare_v() {
  awk -v v="$3" '{ print } /^\*\*Status:\*\*/ && !d { print "**Format-version:** " v; d = 1 }' \
    "$1/$2/requirements.md" >"$1/$2/requirements.md.new"
  mv "$1/$2/requirements.md.new" "$1/$2/requirements.md"
}

# draft_entry <specs-root> <name> [marker-line] — append an unsigned amendment
# draft as the brief's last entry; an empty third argument omits the marker.
draft_entry() {
  de_marker=${3-Anchor re-review: pending}
  printf '%s\n' '' '### Amendment 2 (DRAFT, not signed)' '' \
    '**This entry is a draft.** No walk has opened and nothing is signed.' \
    '' "$de_marker" >>"$1/$2/kickoff-brief.md"
}

# sign_draft <specs-root> <name> <hash> — the sign-off record written into the
# draft entry itself, the marker line left in place.
sign_draft() {
  printf '%s\n' '' 'Class: meaning' 'Lens-pass: the lens review above' \
    "Anchor: \`$3\` — computed as" "\`scripts/spec-anchor.sh specs/$2\`" \
    >>"$1/$2/kickoff-brief.md"
}

# drafted_v2 <specs-root> <name> — a signed v2 bundle whose anchored content
# then moved, the shape an amendment draft leaves before its walk.
drafted_v2() {
  mkdir -p "$1"
  make_bundle "$1" "$2" Ready 'A requirement body.'
  declare_v "$1" "$2" 2
  write_entry "$1" "$2" "$("$ANCHOR" "$1/$2")"
  printf '\nThe drafted amendment text.\n' >>"$1/$2/design.md"
}

# The park is honoured only on the bundle's own amendment branch. A fixture
# outside git names that branch the way a pull_request run in Actions does;
# the runner's own values must not leak into the off-branch cases.
unset GITHUB_ACTIONS GITHUB_HEAD_REF
on_branch() { # <branch>
  GITHUB_ACTIONS=true
  GITHUB_HEAD_REF=$1
  export GITHUB_ACTIONS GITHUB_HEAD_REF
}
on_amendment() { on_branch "planwright/$1/amendment-2"; }
off_branch() { unset GITHUB_ACTIONS GITHUB_HEAD_REF; }

# 13a. An open draft on its amendment branch parks the mismatch, names its
#      entry, and hands the validator the entry rather than the hashes.
f13="$tmp/f13/specs"
drafted_v2 "$f13" amending
draft_entry "$f13" amending
on_amendment amending
run_guard "$f13"
assert_rc "an open draft amendment parks a v2 anchor mismatch" 0
assert_has "the parked bundle is a known-parked notice" "known-parked (anchor re-review pending"
assert_has "the notice names the open draft entry" "Amendment 2 (DRAFT, not signed)"
assert_has "the notice still names the mismatch" "anchor mismatch: recorded"
run_guard "$f13" --mismatches
assert_rc "--mismatches runs clean on a draft-parked bundle" 0
[ "$OUT" = "draft-parked	Amendment 2 (DRAFT, not signed)" ] \
  || fail "--mismatches did not name the draft-parked entry: $OUT"

# 13a-ii. Off the bundle's amendment branch the same draft parks nothing:
#         no branch, a task branch, another spec's amendment branch, a
#         non-numeric amendment suffix, and a head ref outside Actions.
off_branch
run_guard "$f13"
assert_rc "with no amendment branch the draft does not park" 1
assert_lacks "no park off the amendment branch" "known-parked"
assert_has "the refusal names the draft and the branch it parks on" \
  "open draft amendment \"Amendment 2 (DRAFT, not signed)\" parks it only on planwright/amending/amendment-<n>"
run_guard "$f13" --mismatches
assert_has "--mismatches reports the drift off the amendment branch" "$("$ANCHOR" "$f13/amending")"
for ref in planwright/amending/task-1 planwright/other/amendment-2 \
  planwright/amending/amendment-2x planwright/amending/amendment- \
  planwright/amending/spec planwright/amending-x/amendment-2 \
  planwright/amendingx/amendment-2 planwright/amend/amendment-2 \
  planwright/amending/amendment-2/y planwright/amending/amendment-2/3 \
  xplanwright/amending/amendment-2 team/amending/amendment-2; do
  on_branch "$ref"
  run_guard "$f13"
  assert_rc "the draft does not park on $ref" 1
  assert_lacks "no park on $ref" "known-parked"
  assert_has "the refusal on $ref is the anchor mismatch" "anchor mismatch"
done
on_amendment amending
unset GITHUB_ACTIONS
run_guard "$f13"
assert_rc "a head ref outside an Actions run is not read" 1
on_amendment amending
GITHUB_ACTIONS=1
run_guard "$f13"
assert_rc "only GITHUB_ACTIONS=true reads the head ref" 1

# 13b. Format-version 3 takes version 2's park.
f13v3="$tmp/f13v3/specs"
drafted_v2 "$f13v3" amending
declare_v "$f13v3" amending 3
awk '!/^\*\*Format-version:\*\* 2$/' "$f13v3/amending/requirements.md" >"$f13v3/r.new"
mv "$f13v3/r.new" "$f13v3/amending/requirements.md"
draft_entry "$f13v3" amending
on_amendment amending
run_guard "$f13v3"
assert_rc "a format-version 3 bundle takes the draft park" 0
run_guard "$f13v3" --mismatches
[ "$OUT" = "draft-parked	Amendment 2 (DRAFT, not signed)" ] \
  || fail "v3 --mismatches did not name the draft-parked entry: $OUT"
off_branch
run_guard "$f13v3"
assert_rc "a format-version 3 draft off its amendment branch does not park" 1

# 13c. The same drift with no draft entry, or a draft entry with no marker,
#      is refused, and --mismatches reports it to the validator.
f13n="$tmp/f13n/specs"
drafted_v2 "$f13n" signedonly
on_amendment signedonly
run_guard "$f13n"
assert_rc "a signed v2 bundle with drift and no draft is refused" 1
assert_lacks "no park is claimed without a draft" "known-parked"
run_guard "$f13n" --mismatches
assert_has "--mismatches reports the unparked drift" "$("$ANCHOR" "$f13n/signedonly")"
f13m="$tmp/f13m/specs"
drafted_v2 "$f13m" unmarked
draft_entry "$f13m" unmarked ''
on_amendment unmarked
run_guard "$f13m"
assert_rc "a draft entry without the marker line does not park" 1

# 13d. Sign-off clears the park: the record written into the draft entry,
#      with the recomputed anchor, is green; drift after it is refused even
#      though the marker line is still there.
f13s="$tmp/f13s/specs"
drafted_v2 "$f13s" signing
draft_entry "$f13s" signing
sign_draft "$f13s" signing "$("$ANCHOR" "$f13s/signing")"
on_amendment signing
run_guard "$f13s"
assert_rc "the signed amendment recomputes green" 0
assert_lacks "a signed amendment is not parked" "known-parked"
printf '\nAn edit after the sign-off.\n' >>"$f13s/signing/design.md"
run_guard "$f13s"
assert_rc "drift after the amendment's sign-off is refused" 1
assert_lacks "the leftover marker parks nothing once signed" "known-parked"

# 13e. A draft that a later signed entry follows parks nothing.
f13l="$tmp/f13l/specs"
drafted_v2 "$f13l" superseded-draft
draft_entry "$f13l" superseded-draft
append_entry "$f13l" superseded-draft "$stale"
on_amendment superseded-draft
run_guard "$f13l"
assert_rc "an earlier draft does not park a later signed entry's drift" 1

# 13f. The marker counts only at column 0, outside a fence, in the last
#      entry under `## Amendment log`.
f13f="$tmp/f13f/specs"
drafted_v2 "$f13f" fenced
printf '%s\n' '' '### Amendment 2 (DRAFT, not signed)' '' '```markdown' \
  'Anchor re-review: pending' '```' >>"$f13f/fenced/kickoff-brief.md"
on_amendment fenced
run_guard "$f13f"
assert_rc "a fenced marker does not park" 1
f13o="$tmp/f13o/specs"
drafted_v2 "$f13o" offlog
printf '%s\n' '' '## Risk register' '' '### A risk' '' 'Anchor re-review: pending' \
  >>"$f13o/offlog/kickoff-brief.md"
on_amendment offlog
run_guard "$f13o"
assert_rc "a marker outside the amendment log does not park" 1
f13i="$tmp/f13i/specs"
drafted_v2 "$f13i" indented
draft_entry "$f13i" indented '  Anchor re-review: pending'
on_amendment indented
run_guard "$f13i"
assert_rc "an indented marker does not park" 1

# 13g. A version 1 bundle keeps its own park; the brief marker is not one.
f13v1="$tmp/f13v1/specs"
mkdir -p "$f13v1"
make_bundle "$f13v1" legacy Ready 'A requirement body.'
write_entry "$f13v1" legacy "$("$ANCHOR" "$f13v1/legacy")"
printf '\nThe drafted amendment text.\n' >>"$f13v1/legacy/design.md"
draft_entry "$f13v1" legacy
on_amendment legacy
run_guard "$f13v1"
assert_rc "a version 1 bundle is not parked by the brief marker" 1

# 13h. The park covers a clean mismatch only: an open draft does not excuse a
#      most recent entry outside the sanctioned grammar.
f13g="$tmp/f13g/specs"
drafted_v2 "$f13g" badform
write_entry "$f13g" badform "$stale" "scripts/spec-anchor.sh specs/other"
draft_entry "$f13g" badform
on_amendment badform
run_guard "$f13g"
assert_rc "an open draft does not park a non-sanctioned command form" 1
assert_lacks "no park on a non-mismatch failure" "known-parked"
f13u="$tmp/f13u/specs"
drafted_v2 "$f13u" halfentry
printf '%s\n' '' '### A half-written entry' '' "Anchor: \`$stale\` — computed as" \
  >>"$f13u/halfentry/kickoff-brief.md"
draft_entry "$f13u" halfentry
on_amendment halfentry
run_guard "$f13u"
assert_rc "an open draft does not park an unparseable most recent entry" 1
assert_has "the unparseable entry is the reported cause" "most recent anchor entry does not parse"
assert_lacks "no park on an unparseable entry" "known-parked"

# 13i. A heading carrying control bytes reaches the notice sanitized.
f13e="$tmp/f13e/specs"
drafted_v2 "$f13e" escaped
printf '%s\n' '' "### Amendment 2 ${esc}[31mDRAFT" '' 'Anchor re-review: pending' \
  >>"$f13e/escaped/kickoff-brief.md"
on_amendment escaped
run_guard "$f13e"
assert_rc "an escaped heading still parks" 0
case $OUT in
  *"$esc"*) fail "the draft-park notice echoed a raw ESC byte from the entry heading" ;;
  *) ;;
esac
run_guard "$f13e" --mismatches
case $OUT in
  *"$esc"*) fail "--mismatches echoed a raw ESC byte from the entry heading" ;;
  *) ;;
esac
off_branch
run_guard "$f13e"
assert_rc "an escaped heading off its amendment branch is still refused" 1
case $OUT in
  *"$esc"*) fail "the off-branch refusal echoed a raw ESC byte from the entry heading" ;;
  *) ;;
esac
# A heading with nothing printable is named as an untitled entry.
f13t="$tmp/f13t/specs"
drafted_v2 "$f13t" untitled
printf '%s\n' '' '### ' '' 'Anchor re-review: pending' >>"$f13t/untitled/kickoff-brief.md"
on_amendment untitled
run_guard "$f13t"
assert_rc "an untitled draft entry still parks" 0
assert_has "the notice names an untitled draft entry as such" \
  'open draft amendment "(untitled entry)"'
off_branch

# 13j. In a repository, the same guard both the pre-commit mirror and CI run
#      (the no-argument form, against origin/main): an open draft commits
#      under the park on its amendment branch, the same bundle without the
#      draft is refused at commit, the draft is refused on a task branch and
#      on a detached checkout outside Actions, and the CI form refuses a signed
#      bundle whose anchor drifted.
r13="$tmp/r13"
mkrepo "$r13"
mkdir -p "$r13/specs"
make_bundle "$r13/specs" amended Ready 'A requirement body.'
declare_v "$r13/specs" amended 2
write_entry "$r13/specs" amended "$("$ANCHOR" "$r13/specs/amended")"
commit_all "$r13" "seed"
git -C "$r13" update-ref refs/remotes/origin/main HEAD
git -C "$r13" -c core.hooksPath=/dev/null checkout -q -b planwright/amended/amendment-2
mkdir -p "$tmp/hooks13"
printf '%s\n' '#!/bin/sh' "exec /bin/sh '$GUARD'" >"$tmp/hooks13/pre-commit"
chmod +x "$tmp/hooks13/pre-commit"
commit_hooked() {
  git -C "$r13" add -A
  RC=0
  OUT=$(cd "$r13" && git -c core.hooksPath="$tmp/hooks13" commit -q -m "$1" 2>&1) || RC=$?
}

printf '\nThe drafted amendment text.\n' >>"$r13/specs/amended/design.md"
printf '%s\n' '- 2026-12-14 — Amendment 2 drafted, unsigned.' >>"$r13/specs/amended/requirements.md"
commit_hooked "draft without its entry"
assert_rc "the pre-commit mirror refuses a drifted bundle with no draft entry" 1
assert_has "the mirror's refusal is the anchor mismatch" "anchor mismatch"
draft_entry "$r13/specs" amended
commit_hooked "draft amendment 2"
assert_rc "an open draft amendment commits under the park" 0
# With the draft itself on the base, a further edit carries no new entry.
git -C "$r13" update-ref refs/remotes/origin/main HEAD
printf '\nA further unrecorded edit.\n' >>"$r13/specs/amended/design.md"
commit_hooked "unpaired edit under the park"
assert_rc "the park does not excuse an anchored edit with no Changelog entry" 1
assert_has "the refusal is the pairing check" "no new dated Changelog entry"
git -C "$r13" reset -q --hard HEAD
git -C "$r13" update-ref refs/remotes/origin/main HEAD~1

RC=0
OUT=$(cd "$r13" && /bin/sh "$GUARD" 2>&1) || RC=$?
assert_rc "the CI form honours the open draft on its amendment branch" 0
# A tag sharing the branch's name makes git's short form `heads/...`; the
# branch is still the amendment branch.
git -C "$r13" tag planwright/amended/amendment-2
RC=0
OUT=$(cd "$r13" && /bin/sh "$GUARD" 2>&1) || RC=$?
assert_rc "a tag named like the amendment branch does not hide it" 0
git -C "$r13" tag -d planwright/amended/amendment-2 >"$tmp/tagdel.out"

# The same tree on a task branch, or detached with no Actions head ref,
# parks nothing; detached under Actions, the PR's head branch decides.
git -C "$r13" -c core.hooksPath=/dev/null checkout -q -b planwright/amended/task-3
RC=0
OUT=$(cd "$r13" && /bin/sh "$GUARD" 2>&1) || RC=$?
assert_rc "the draft does not park on a task branch" 1
assert_has "the task-branch refusal is the anchor mismatch" "anchor mismatch"
# A hook exports GIT_DIR for the repository committing; the branch read must
# still be the checked tree's, not that repository's amendment branch.
q13="$tmp/q13"
mkrepo "$q13"
git -C "$q13" checkout -q -b planwright/amended/amendment-2
RC=0
OUT=$(cd "$r13" && GIT_DIR="$q13/.git" /bin/sh "$GUARD" "$r13/specs" 2>&1) || RC=$?
assert_rc "an inherited GIT_DIR on an amendment branch does not park a task branch" 1
# A bundle outside git has no branch, whatever repository the guard runs from.
f13x="$tmp/f13x/specs"
drafted_v2 "$f13x" amended
draft_entry "$f13x" amended
RC=0
OUT=$(cd "$q13" && /bin/sh "$GUARD" "$f13x" 2>&1) || RC=$?
assert_rc "a bundle outside git does not read the working directory's branch" 1
on_branch planwright/amended/amendment-2
RC=0
OUT=$(cd "$r13" && /bin/sh "$GUARD" 2>&1) || RC=$?
assert_rc "an Actions head ref does not override a checked-out task branch" 1
off_branch
git -C "$r13" -c core.hooksPath=/dev/null checkout -q --detach
RC=0
OUT=$(cd "$r13" && /bin/sh "$GUARD" 2>&1) || RC=$?
assert_rc "the draft does not park on a detached checkout outside Actions" 1
on_branch planwright/amended/amendment-2
RC=0
OUT=$(cd "$r13" && /bin/sh "$GUARD" 2>&1) || RC=$?
assert_rc "a detached Actions checkout of the amendment PR parks the draft" 0
on_branch planwright/amended/task-3
RC=0
OUT=$(cd "$r13" && /bin/sh "$GUARD" 2>&1) || RC=$?
assert_rc "a detached Actions checkout of a task PR does not park it" 1
off_branch
git -C "$r13" -c core.hooksPath=/dev/null checkout -q planwright/amended/amendment-2
# Checked out on the amendment branch, an Actions push run (no head ref) and a
# runner naming another branch both read the checked-out branch.
on_branch ''
RC=0
OUT=$(cd "$r13" && /bin/sh "$GUARD" 2>&1) || RC=$?
assert_rc "an Actions run with no head ref reads the checked-out branch" 0
on_branch planwright/amended/task-3
RC=0
OUT=$(cd "$r13" && /bin/sh "$GUARD" 2>&1) || RC=$?
assert_rc "the checked-out amendment branch outranks a runner head ref" 0
off_branch

sign_draft "$r13/specs" amended "$("$ANCHOR" "$r13/specs/amended")"
commit_hooked "sign amendment 2"
assert_rc "the signed amendment commits" 0
printf '\nAn edit after the sign-off.\n' >>"$r13/specs/amended/design.md"
printf '%s\n' '- 2026-12-15 — An edit after the sign-off.' >>"$r13/specs/amended/requirements.md"
RC=0
OUT=$(cd "$r13" && /bin/sh "$GUARD" 2>&1) || RC=$?
assert_rc "the CI form refuses a signed bundle whose anchor drifted" 1
assert_has "the CI refusal is the anchor mismatch" "anchor mismatch"
commit_hooked "drift after sign-off"
assert_rc "the pre-commit mirror refuses the same drift" 1

echo "all check-anchor-freshness tests passed"
