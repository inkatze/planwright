#!/bin/bash
# Tests for scripts/sign-off-checklist.sh (the pending-sign-off checklist
# regenerated from `Planwright-Sign-Off` trailers over base..head) and for the
# `--sign-off` / `--reject` stamping modes of scripts/planwright-commit-trailers.sh.
#
# Verifies human-gates REQ-B1.2, REQ-B1.3, REQ-B1.6 (the shared-commit
# mechanics), and REQ-B1.10.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
LIST="$here/../scripts/sign-off-checklist.sh"
STAMP="$here/../scripts/planwright-commit-trailers.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$LIST" ] || fail "scripts/sign-off-checklist.sh missing or not executable"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@example.com
export GIT_AUTHOR_DATE='1700000000 +0000' GIT_COMMITTER_DATE='1700000000 +0000'
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null HOME="$tmp"

# new_repo <dir> — a repo with one root commit on `main`.
new_repo() {
  git init -q -b main "$1"
  git -C "$1" config commit.gpgsign false
  git -C "$1" commit -q --allow-empty -m 'chore: root'
}

# commit <dir> <message> — a commit adding its own file (so `git revert` has
# something to undo and a base merge never conflicts), with the literal message.
nfile=0
commit() {
  nfile=$((nfile + 1))
  : >"$1/f$nfile"
  git -C "$1" add "f$nfile"
  printf '%s\n' "$2" | git -C "$1" commit -q -F -
}

# ids <dir> [<base>] — the checklist's ids, comma-joined, in emitted order. A
# non-zero exit prints LIST-FAILED, so a failure never reads as an empty list.
ids() {
  _out=$(cd "$1" && /bin/bash "$LIST" list "${2:-main}" 2>/dev/null) || {
    echo LIST-FAILED
    return 0
  }
  printf '%s\n' "$_out" | cut -f1 | tr '\n' ',' | sed 's/,$//'
}

# pairs <dir> [<base>] — sorted "id sha" lines, the id-to-commit mapping.
pairs() {
  (cd "$1" && /bin/bash "$LIST" list "${2:-main}") | cut -f1,2 | sort
}

# 1. A trailered commit and its revert regenerate to zero items; the legacy
#    subject grep over the same shape counts two (the failing baseline the
#    trailer path replaces). A revert commit is never an item.
r="$tmp/revert"
new_repo "$r"
git -C "$r" checkout -q -b task
commit "$r" "fix: guard the parser

Planwright-Sign-Off: PS-1"
git -C "$r" revert --no-edit HEAD >/dev/null
[ "$(ids "$r")" = "" ] || fail "revert: expected no items, got [$(ids "$r")]"
r2="$tmp/revert-legacy"
new_repo "$r2"
git -C "$r2" checkout -q -b task
commit "$r2" "fix: guard the parser [pending-sign-off]"
git -C "$r2" revert --no-edit HEAD >/dev/null
grepped=$(git -C "$r2" log --format=%s main..task | grep -c 'pending-sign-off' || true)
[ "$grepped" = 2 ] || fail "baseline: the subject grep should count 2, counted $grepped"
[ "$(ids "$r2")" = "" ] || fail "revert-legacy: expected no items, got [$(ids "$r2")]"
echo "ok: a reverted item drops and its revert is never an item (subject grep counts 2)"

# 2. A rejected trailer drops exactly the item it names.
j="$tmp/reject"
new_repo "$j"
git -C "$j" checkout -q -b task
commit "$j" "fix: one

Planwright-Sign-Off: PS-1"
commit "$j" "fix: two

Planwright-Sign-Off: PS-2"
[ "$(ids "$j")" = "PS-1,PS-2" ] || fail "reject: setup expected PS-1,PS-2, got [$(ids "$j")]"
commit "$j" "fix: undo one by hand

Planwright-Sign-Off-Rejected: PS-1"
[ "$(ids "$j")" = "PS-2" ] || fail "reject: expected PS-2 only, got [$(ids "$j")]"
echo "ok: a rejected trailer drops exactly the named item"

# 3. A shared commit carries one trailer per finding: two items, one SHA; a
#    rejected trailer for one leaves the other.
s="$tmp/shared"
new_repo "$s"
git -C "$s" checkout -q -b task
commit "$s" "fix: two interleaved findings

Planwright-Sign-Off: PS-1
Planwright-Sign-Off: PS-2"
out=$(cd "$s" && /bin/bash "$LIST" list main)
[ "$(printf '%s\n' "$out" | cut -f1 | tr '\n' ',')" = "PS-1,PS-2," ] \
  || fail "shared: expected PS-1 and PS-2, got [$out]"
[ "$(printf '%s\n' "$out" | cut -f2 | sort -u | wc -l | tr -d ' ')" = 1 ] \
  || fail "shared: the two items should name one commit [$out]"
commit "$s" "fix: partial undo of PS-1

Planwright-Sign-Off-Rejected: PS-1"
[ "$(ids "$s")" = "PS-2" ] || fail "shared: expected PS-2 after rejecting PS-1, got [$(ids "$s")]"
echo "ok: a shared commit renders one item per trailer and rejects per item"

# 4. Legacy: a suffixed commit with no trailer renders once as
#    PS-legacy-<first seven hex of %H>; a suffixed commit that also carries a
#    trailer is not legacy.
l="$tmp/legacy"
new_repo "$l"
git -C "$l" checkout -q -b task
commit "$l" "fix: legacy finding [pending-sign-off]"
lsha=$(git -C "$l" rev-parse HEAD)
lid="PS-legacy-$(printf '%s' "$lsha" | cut -c1-7)"
commit "$l" "fix: trailered and suffixed [pending-sign-off]

Planwright-Sign-Off: PS-1"
commit "$l" "fix: marker mid-subject [pending-sign-off] is not a suffix"
[ "$(ids "$l")" = "$lid,PS-1" ] || fail "legacy: expected $lid,PS-1, got [$(ids "$l")]"
line=$(cd "$l" && /bin/bash "$LIST" list main | grep "^$lid	")
[ "$(printf '%s' "$line" | cut -f2)" = "$lsha" ] || fail "legacy: item does not name its full SHA [$line]"
[ "$(printf '%s' "$line" | cut -f3)" = "fix: legacy finding [pending-sign-off]" ] \
  || fail "legacy: item does not carry its subject [$line]"
echo "ok: a legacy suffixed commit renders once as PS-legacy-<sha7>"

# 5. The next PS-<n> ignores legacy items and never reuses a reverted id.
[ "$(cd "$l" && /bin/bash "$LIST" next main)" = "PS-2" ] \
  || fail "next: expected PS-2 beside a legacy item"
[ "$(cd "$r" && /bin/bash "$LIST" next main)" = "PS-2" ] \
  || fail "next: a reverted PS-1 must stay a gap, expected PS-2"
[ "$(cd "$r2" && /bin/bash "$LIST" next main)" = "PS-1" ] \
  || fail "next: legacy-only range should allocate PS-1"
echo "ok: allocation is unaffected by legacy items and never reuses an id"

# 6. A rejected trailer drops a legacy item when matched exactly; a revert of a
#    legacy commit drops it too (covered in 1); a near-miss value drops nothing.
commit "$l" "fix: reject near miss

Planwright-Sign-Off-Rejected: ${lid}0"
[ "$(ids "$l")" = "$lid,PS-1" ] || fail "legacy reject: a near-miss value dropped an item [$(ids "$l")]"
commit "$l" "fix: reject the legacy item

Planwright-Sign-Off-Rejected: $lid"
[ "$(ids "$l")" = "PS-1" ] || fail "legacy reject: expected PS-1 only, got [$(ids "$l")]"
echo "ok: a rejected trailer drops a legacy item only on an exact match"

# 7. A base merge that reorders the range leaves every id unchanged, and a
#    trailer arriving from the base never enters the checklist.
m="$tmp/merge"
new_repo "$m"
git -C "$m" checkout -q -b task
commit "$m" "fix: first

Planwright-Sign-Off: PS-1"
commit "$m" "fix: old style [pending-sign-off]"
commit "$m" "fix: second

Planwright-Sign-Off: PS-2"
old_base=$(git -C "$m" rev-parse main)
before=$(pairs "$m")
[ "$(printf '%s\n' "$before" | grep -c .)" = 3 ] || fail "base merge: setup expected 3 items [$before]"
git -C "$m" checkout -q main
commit "$m" "feat: landed elsewhere

Planwright-Sign-Off: PS-9"
commit "$m" "fix: landed legacy [pending-sign-off]"
git -C "$m" checkout -q task
git -C "$m" merge -q --no-edit main
after=$(pairs "$m")
[ "$before" = "$after" ] || fail "base merge: id-to-commit pairs changed from [$before] to [$after]"
case "$after" in *PS-9*) fail "base merge: a base trailer entered the checklist" ;; esac
# Against the pre-merge base the range now interleaves the base's commits
# with the branch's own; every original pairing must survive that reorder.
reordered=$(pairs "$m" "$old_base")
printf '%s\n' "$before" | while IFS= read -r line; do
  printf '%s\n' "$reordered" | grep -qxF "$line" || fail "base merge: [$line] lost when the range reordered"
done
echo "ok: a base merge that reorders the range leaves every id unchanged"

# 8. A revert of a revert reinstates the item.
v="$tmp/reapply"
new_repo "$v"
git -C "$v" checkout -q -b task
commit "$v" "fix: reapplied

Planwright-Sign-Off: PS-1"
git -C "$v" revert --no-edit HEAD >/dev/null
git -C "$v" revert --no-edit HEAD >/dev/null
[ "$(ids "$v")" = "PS-1" ] || fail "reapply: expected PS-1 back, got [$(ids "$v")]"
echo "ok: reverting a revert reinstates the item"

# 9. An unresolvable range fails by name, emits no checklist, and allocation
#    refuses too.
for mode in list next; do
  rc=0
  out=$(cd "$j" && /bin/bash "$LIST" "$mode" origin/main 2>"$tmp/err") || rc=$?
  [ "$rc" = 3 ] || fail "unresolvable $mode: expected exit 3, got $rc"
  [ -z "$out" ] || fail "unresolvable $mode: emitted output [$out]"
  grep -q 'unresolvable range' "$tmp/err" || fail "unresolvable $mode: error not named [$(cat "$tmp/err")]"
done
rc=0
out=$(cd "$j" && /bin/bash "$LIST" list main no-such-head 2>"$tmp/err") || rc=$?
[ "$rc" = 3 ] && [ -z "$out" ] || fail "unresolvable head: expected exit 3 and no output, got $rc"
grep -q 'unresolvable range: the head' "$tmp/err" || fail "unresolvable head: error not named"
orphan="$tmp/orphan"
git init -q -b other "$orphan"
git -C "$orphan" config commit.gpgsign false
git -C "$orphan" commit -q --allow-empty -m 'chore: unrelated'
git -C "$j" fetch -q "$orphan" other:unrelated
rc=0
(cd "$j" && /bin/bash "$LIST" list unrelated >/dev/null 2>"$tmp/err") || rc=$?
[ "$rc" = 3 ] || fail "unrelated base: expected exit 3, got $rc"
grep -q 'no common ancestor' "$tmp/err" || fail "unrelated base: error not named"
rc=0
(cd "$tmp" && /bin/bash "$LIST" list main >/dev/null 2>"$tmp/err") || rc=$?
if [ "$rc" != 3 ] || ! grep -q 'not inside a git repository' "$tmp/err"; then
  fail "no repository: expected exit 3 naming it, got $rc"
fi
echo "ok: an unresolvable range fails by name with no checklist, and allocation refuses"

# 10. Two legacy commits sharing a seven-hex prefix fail by name. The pair is
#     precomputed: both are siblings of a fixed root, so their hashes are
#     deterministic under the fixed identity and dates above.
c="$tmp/collide"
git init -q -b main "$c"
empty=$(git -C "$c" hash-object -t tree /dev/null)
root=$(git -C "$c" commit-tree "$empty" -m 'chore: root')
a=$(git -C "$c" commit-tree "$empty" -p "$root" -m 'fix: legacy 23012 [pending-sign-off]')
b=$(git -C "$c" commit-tree "$empty" -p "$root" -m 'fix: legacy 28842 [pending-sign-off]')
[ "$(printf '%s' "$a" | cut -c1-7)" = "$(printf '%s' "$b" | cut -c1-7)" ] \
  || fail "collision: fixture no longer collides ($a vs $b)"
head=$(git -C "$c" commit-tree "$empty" -p "$a" -p "$b" -m 'Merge the pair')
git -C "$c" update-ref refs/heads/main "$root"
rc=0
out=$(cd "$c" && /bin/bash "$LIST" list main "$head" 2>"$tmp/err") || rc=$?
[ "$rc" = 4 ] || fail "collision: expected exit 4, got $rc"
[ -z "$out" ] || fail "collision: emitted a checklist [$out]"
grep -q 'legacy id collision' "$tmp/err" || fail "collision: error not named [$(cat "$tmp/err")]"
# The collision is between commits, not live items: rejecting one of the pair
# does not make the shared id unambiguous.
rej=$(git -C "$c" commit-tree "$empty" -p "$head" -m 'fix: reject one

Planwright-Sign-Off-Rejected: PS-legacy-403d101')
rc=0
(cd "$c" && /bin/bash "$LIST" list main "$rej" >/dev/null 2>&1) || rc=$?
[ "$rc" = 4 ] || fail "collision: a rejected member should still collide, got $rc"
echo "ok: a legacy prefix collision fails by name with no checklist"

# 11. Usage errors exit 2.
rc=0
(cd "$j" && /bin/bash "$LIST" >/dev/null 2>&1) || rc=$?
[ "$rc" = 2 ] || fail "usage: no args expected exit 2, got $rc"
rc=0
(cd "$j" && /bin/bash "$LIST" list --upload-pack=x >/dev/null 2>&1) || rc=$?
[ "$rc" = 2 ] || fail "usage: an option-shaped base expected exit 2, got $rc"
echo "ok: usage errors exit 2"

# 11b. A revert-shaped commit is never an item, even one whose subject ends in
#      the suffix or that carries a trailer (the latter warns).
e="$tmp/edges"
new_repo "$e"
git -C "$e" checkout -q -b task
commit "$e" "fix: quoted revert [pending-sign-off]

This reverts commit 1111111111111111111111111111111111111111."
commit "$e" "fix: trailered revert

This reverts commit 2222222222222222222222222222222222222222.

Planwright-Sign-Off: PS-3"
[ "$(ids "$e")" = "" ] || fail "revert-shaped: expected no items, got [$(ids "$e")]"
(cd "$e" && /bin/bash "$LIST" list main 2>&1 >/dev/null) | grep -q 'is a revert' \
  || fail "revert-shaped: a dropped trailered revert did not warn"
(cd "$e" && /bin/bash "$LIST" list main 2>&1 >/dev/null) | grep -q 'suffix is not an item' \
  || fail "revert-shaped: a dropped suffixed revert did not warn"
echo "ok: a revert-shaped commit is never an item"

# 11c. Boundaries: the suffix needs its space; malformed and overlong values
#      are ignored with a warning and never raise the allocation; a rejected
#      id does raise it; control characters in a subject print as spaces.
commit "$e" "fix: glued[pending-sign-off]"
commit "$e" "fix: bad values

Planwright-Sign-Off: PS-0
Planwright-Sign-Off: PS-legacy-abc1234
Planwright-Sign-Off: PS-1234567890"
[ "$(ids "$e")" = "" ] || fail "boundaries: expected no items, got [$(ids "$e")]"
(cd "$e" && /bin/bash "$LIST" list main 2>&1 >/dev/null) | grep -q 'malformed sign-off value' \
  || fail "boundaries: a malformed value did not warn"
[ "$(cd "$e" && /bin/bash "$LIST" next main 2>/dev/null)" = PS-4 ] \
  || fail "boundaries: malformed values moved the allocation"
commit "$e" "fix: reject a far id

Planwright-Sign-Off-Rejected: PS-7"
[ "$(cd "$e" && /bin/bash "$LIST" next main 2>/dev/null)" = PS-8 ] \
  || fail "boundaries: a rejected id did not raise the allocation"
commit "$e" "$(printf 'fix: tab\there esc\033[2J csi\302\233x [pending-sign-off]')"
got=$(cd "$e" && /bin/bash "$LIST" list main 2>/dev/null | cut -f3)
[ "$got" = "fix: tab here esc [2J csi x [pending-sign-off]" ] \
  || fail "boundaries: control characters not replaced [$got]"
# Git reads trailers from the last paragraph only, so a squash of two
# trailered commits leaves the first one's lines as prose: not an item, and
# never silently.
commit "$e" "fix: squashed

Planwright-Sign-Off: PS-20

fix: the second half"
[ "$(cd "$e" && /bin/bash "$LIST" list main 2>/dev/null | cut -f3)" = "$got" ] \
  || fail "boundaries: a sign-off line outside the trailer block became an item"
(cd "$e" && /bin/bash "$LIST" list main 2>&1 >/dev/null) | grep -q 'outside its trailer block' \
  || fail "boundaries: a sign-off line outside the trailer block did not warn"
echo "ok: suffix, value, allocation, and subject boundaries hold"

# 11d. Reverting a rejection reinstates the item.
git -C "$j" revert --no-edit HEAD >/dev/null
[ "$(ids "$j")" = "PS-1,PS-2" ] || fail "rejection revert: expected PS-1,PS-2, got [$(ids "$j")]"
echo "ok: reverting a rejection reinstates the item"

# 11e. A partial revert keeping git's revert line but carrying a rejected
#      trailer drops only the id it names.
p="$tmp/partial"
new_repo "$p"
git -C "$p" checkout -q -b task
: >"$p/a"
: >"$p/b"
git -C "$p" add a b
printf 'fix: shared\n\nPlanwright-Sign-Off: PS-1\nPlanwright-Sign-Off: PS-2\n' | git -C "$p" commit -q -F -
x=$(git -C "$p" rev-parse HEAD)
git -C "$p" revert --no-commit HEAD
git -C "$p" checkout -q HEAD -- b
printf 'fix: reject PS-1\n\nThis reverts commit %s.\n\nPlanwright-Sign-Off-Rejected: PS-1\n' "$x" \
  | git -C "$p" commit -q -F -
[ "$(ids "$p")" = "PS-2" ] || fail "partial revert: expected PS-2, got [$(ids "$p")]"
git -C "$p" revert --no-edit HEAD >/dev/null
[ "$(ids "$p")" = "PS-1,PS-2" ] || fail "partial revert: reverting it should restore PS-1, got [$(ids "$p")]"
# A revert whose rejected trailer is malformed, or names another commit's id,
# is still a full revert of its target.
for other in PS-01 PS-9; do
  q="$tmp/partial-$other"
  new_repo "$q"
  git -C "$q" checkout -q -b task
  commit "$q" "fix: kept

Planwright-Sign-Off: PS-9"
  commit "$q" "fix: reverted

Planwright-Sign-Off: PS-1"
  y=$(git -C "$q" rev-parse HEAD)
  git -C "$q" revert --no-commit HEAD
  printf 'fix: full revert\n\nThis reverts commit %s.\n\nPlanwright-Sign-Off-Rejected: %s\n' "$y" "$other" \
    | git -C "$q" commit -q -F -
  want=PS-9
  [ "$other" = PS-9 ] && want=""
  [ "$(ids "$q")" = "$want" ] || fail "partial revert: rejected $other should leave [$want], got [$(ids "$q")]"
done
(cd "$tmp/partial-PS-01" && /bin/bash "$LIST" list main 2>&1 >/dev/null) | grep -q 'malformed rejected value' \
  || fail "partial revert: a malformed rejected value did not warn"
# One revert commit naming two targets (a squash of two reverts) is partial
# only for the target its rejected id belongs to; the other drops whole.
q="$tmp/partial-squash"
new_repo "$q"
git -C "$q" checkout -q -b task
commit "$q" "fix: whole

Planwright-Sign-Off: PS-1"
w=$(git -C "$q" rev-parse HEAD)
commit "$q" "fix: shared

Planwright-Sign-Off: PS-2
Planwright-Sign-Off: PS-3"
x=$(git -C "$q" rev-parse HEAD)
commit "$q" "revert: whole, and PS-2 of shared

This reverts commit $w.
This reverts commit $x.

Planwright-Sign-Off-Rejected: PS-2"
[ "$(ids "$q")" = "PS-3" ] || fail "partial revert: a squashed full + partial revert should leave [PS-3], got [$(ids "$q")]"
# Only an id the target really renders makes a revert partial: not the legacy
# id of a trailered commit, and not a malformed value it happens to carry.
for other in legacy PS-01; do
  q="$tmp/partial-own-$other"
  new_repo "$q"
  git -C "$q" checkout -q -b task
  commit "$q" "fix: kept

Planwright-Sign-Off: PS-9"
  commit "$q" "fix: reverted

Planwright-Sign-Off: PS-1
Planwright-Sign-Off: PS-01"
  y=$(git -C "$q" rev-parse HEAD)
  r=$other
  [ "$other" = legacy ] && r="PS-legacy-$(printf '%s' "$y" | cut -c1-7)"
  commit "$q" "fix: full revert

This reverts commit $y.

Planwright-Sign-Off-Rejected: $r"
  [ "$(ids "$q")" = "PS-9" ] || fail "partial revert: rejected $other on a trailered target should leave [PS-9], got [$(ids "$q")]"
done
echo "ok: a partial revert with a rejected trailer drops only the named id"

# 11f. Revert pairing survives committer dates out of topological order: a
#      reapply dated before the revert it undoes, merged with a later side
#      commit, still reinstates the item.
k="$tmp/skew"
new_repo "$k"
git -C "$k" checkout -q -b task
GIT_COMMITTER_DATE='1700000100 +0000' commit "$k" "fix: skewed

Planwright-Sign-Off: PS-1"
GIT_COMMITTER_DATE='1700000300 +0000' git -C "$k" revert --no-edit HEAD >/dev/null
r1=$(git -C "$k" rev-parse HEAD)
GIT_COMMITTER_DATE='1700000200 +0000' git -C "$k" revert --no-edit HEAD >/dev/null
git -C "$k" checkout -q -b side "$r1"
GIT_COMMITTER_DATE='1700000500 +0000' commit "$k" "chore: side"
git -C "$k" checkout -q task
GIT_COMMITTER_DATE='1700000600 +0000' git -C "$k" merge -q --no-edit side
[ "$(ids "$k")" = "PS-1" ] || fail "skew: expected PS-1 reinstated, got [$(ids "$k")]"
echo "ok: revert pairing follows ancestry, not committer dates"

# 11g. A --reference revert (abbreviated hash) pairs; so does a SHA-256 repo.
f="$tmp/reference"
new_repo "$f"
git -C "$f" checkout -q -b task
commit "$f" "fix: referenced [pending-sign-off]"
git -C "$f" -c revert.reference=true revert --no-edit HEAD >/dev/null
if git -C "$f" log -1 --format=%b | grep -qE '^This reverts commit [0-9a-f]{7,39} \('; then
  [ "$(ids "$f")" = "" ] || fail "reference revert: expected no items, got [$(ids "$f")]"
else
  echo "skip: this git ignores revert.reference, so no abbreviated revert body to pair"
fi
# An abbreviation two commits share pairs with neither. The pair is
# precomputed like the legacy collision below: siblings of the fixed root
# whose hashes share their first eight hex characters.
v2="$tmp/ambiguous"
git init -q -b main "$v2"
empty=$(git -C "$v2" hash-object -t tree /dev/null)
root=$(git -C "$v2" commit-tree "$empty" -m 'chore: root')
a=$(git -C "$v2" commit-tree "$empty" -p "$root" -m 'fix: shared prefix 160' -m 'Planwright-Sign-Off: PS-1')
b=$(git -C "$v2" commit-tree "$empty" -p "$root" -m 'fix: shared prefix 12974' -m 'Planwright-Sign-Off: PS-1')
[ "$(printf '%s' "$a" | cut -c1-7)" = "$(printf '%s' "$b" | cut -c1-7)" ] \
  || fail "ambiguous: fixture no longer collides ($a vs $b)"
mg=$(git -C "$v2" commit-tree "$empty" -p "$a" -p "$b" -m 'Merge the pair')
rv=$(git -C "$v2" commit-tree "$empty" -p "$mg" -m 'Revert one' -m "This reverts commit $(printf '%s' "$a" | cut -c1-7) (fix: shared prefix).")
git -C "$v2" update-ref refs/heads/main "$root"
got=$(cd "$v2" && /bin/bash "$LIST" list main "$rv" 2>/dev/null | cut -f1 | tr '\n' ',')
[ "$got" = "PS-1,PS-1," ] || fail "ambiguous: an ambiguous abbreviation dropped an item [$got]"
if git init -q --object-format=sha256 -b main "$tmp/sha256" 2>/dev/null; then
  git -C "$tmp/sha256" config commit.gpgsign false
  git -C "$tmp/sha256" commit -q --allow-empty -m 'chore: root'
  git -C "$tmp/sha256" checkout -q -b task
  commit "$tmp/sha256" "fix: long hash

Planwright-Sign-Off: PS-1"
  long=$(git -C "$tmp/sha256" rev-parse HEAD)
  [ "${#long}" = 64 ] || fail "sha256: fixture hash is ${#long} characters"
  commit "$tmp/sha256" "fix: long legacy [pending-sign-off]"
  git -C "$tmp/sha256" revert --no-edit HEAD >/dev/null
  git -C "$tmp/sha256" revert --no-edit "$long" >/dev/null
  [ "$(ids "$tmp/sha256")" = "" ] || fail "sha256: expected no items, got [$(ids "$tmp/sha256")]"
fi
echo "ok: abbreviated and SHA-256 revert hashes pair"

# 11h. A separator character inside a commit message cannot hide or forge an
#      item: the record fails to parse and the range fails by name.
g="$tmp/forge"
new_repo "$g"
git -C "$g" checkout -q -b task
commit "$g" "fix: real

Planwright-Sign-Off: PS-1"
commit "$g" "$(printf 'fix: innocuous\037\037PS-1')"
rc=0
out=$(cd "$g" && /bin/bash "$LIST" list main 2>"$tmp/err") || rc=$?
[ "$rc" = 3 ] && [ -z "$out" ] || fail "forge: expected exit 3 and no output, got $rc [$out]"
grep -q 'does not parse' "$tmp/err" || fail "forge: error not named"
# A whole forged record in a body keeps every field count right; only the
# record count against rev-list gives it away.
g2="$tmp/forge-record"
new_repo "$g2"
git -C "$g2" checkout -q -b task
printf 'fix: carrier\n\nbody\036%s\037forged\037PS-5\037\037\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  | git -C "$g2" commit -q --allow-empty -F -
rc=0
out=$(cd "$g2" && /bin/bash "$LIST" list main 2>/dev/null) || rc=$?
[ "$rc" = 3 ] && [ -z "$out" ] || fail "forge: a forged body record expected exit 3 and no output, got $rc [$out]"
echo "ok: a separator in a commit message fails the range instead of forging"

# 11i. One id stamped on two commits lists twice and warns.
u="$tmp/dup"
new_repo "$u"
git -C "$u" checkout -q -b task
commit "$u" "fix: one

Planwright-Sign-Off: PS-1"
commit "$u" "fix: raced

Planwright-Sign-Off: PS-1"
[ "$(ids "$u")" = "PS-1,PS-1" ] || fail "duplicate: expected PS-1 twice, got [$(ids "$u")]"
(cd "$u" && /bin/bash "$LIST" list main 2>&1 >/dev/null) | grep -q 'stamped on two commits' \
  || fail "duplicate: no warning"
echo "ok: a duplicated id is listed per commit with a warning"

# --- Stamping through planwright-commit-trailers.sh ---

# 12. --sign-off allocates the next free id once; the subject is unchanged.
out=$(cd "$l" && printf 'fix: next finding\n' | /bin/bash "$STAMP" --base main --sign-off demo/2)
[ "$(printf '%s\n' "$out" | head -1)" = "fix: next finding" ] || fail "stamp: subject altered [$out]"
got=$(printf '%s\n' "$out" | git interpret-trailers --parse | tr '\n' ',')
[ "$got" = "Planwright-Task: demo/2,Planwright-Sign-Off: PS-2," ] \
  || fail "stamp: expected the task and PS-2 trailers, got [$got]"
out=$(cd "$l" && printf 'fix: shared\n' | /bin/bash "$STAMP" --base main --sign-off --sign-off)
got=$(printf '%s\n' "$out" | git interpret-trailers --parse | tr '\n' ',')
[ "$got" = "Planwright-Sign-Off: PS-2,Planwright-Sign-Off: PS-3," ] \
  || fail "stamp: a shared commit expected PS-2 and PS-3, got [$got]"
echo "ok: --sign-off stamps the next free ids without touching the subject"

# 13. A stamped commit round-trips into the checklist.
(cd "$l" && printf 'fix: round trip\n' | /bin/bash "$STAMP" --base main --sign-off | git commit -q --allow-empty -F -)
[ "$(ids "$l")" = "PS-1,PS-2" ] || fail "round trip: expected PS-1,PS-2, got [$(ids "$l")]"
echo "ok: a stamped commit round-trips into the checklist"

# 13b. The taught form: the ids the helper prints alone, written out with
#      --trailer, make the commit the stamped message would have made.
w="$tmp/written-out"
new_repo "$w"
git -C "$w" checkout -q -b task
body() { git -C "$w" cat-file commit HEAD | sed '1,/^$/d'; }
printf 'fix: shared\n\nwhy\n' >"$tmp/shared-msg"
lines=$(cd "$w" && /bin/bash "$STAMP" demo/2 --base main --sign-off --sign-off </dev/null | sed '/^$/d')
[ "$lines" = "Planwright-Task: demo/2
Planwright-Sign-Off: PS-1
Planwright-Sign-Off: PS-2" ] || fail "written out: the helper alone printed [$lines]"
(cd "$w" && /bin/bash "$STAMP" demo/2 --base main --sign-off --sign-off <"$tmp/shared-msg" | git commit -q --allow-empty -F -)
body >"$tmp/through-helper"
git -C "$w" reset -q --hard HEAD~1
git -C "$w" commit -q --allow-empty -F "$tmp/shared-msg" --trailer "Planwright-Task: demo/2" \
  --trailer "Planwright-Sign-Off: PS-1" --trailer "Planwright-Sign-Off: PS-2"
body >"$tmp/by-trailer"
cmp "$tmp/through-helper" "$tmp/by-trailer" || fail "written out: the commit's bytes differ"
[ "$(ids "$w")" = "PS-1,PS-2" ] || fail "written out: expected PS-1,PS-2, got [$(ids "$w")]"
lines=$(cd "$w" && /bin/bash "$STAMP" --base main --sign-off </dev/null | sed '/^$/d')
[ "$lines" = "Planwright-Sign-Off: PS-3" ] || fail "written out: the next id is [$lines], expected PS-3"
echo "ok: sign-off ids written out with --trailer hold the same bytes and are counted"

# 14. --reject stamps both id forms; a malformed one is refused unechoed.
got=$(printf 'fix: undo\n' | /bin/bash "$STAMP" --reject PS-3 --reject PS-legacy-abc1234 \
  | git interpret-trailers --parse | tr '\n' ',')
[ "$got" = "Planwright-Sign-Off-Rejected: PS-3,Planwright-Sign-Off-Rejected: PS-legacy-abc1234," ] \
  || fail "reject stamp: got [$got]"
for bad in PS-0 PS-01 PS-x PS-legacy-abc123 PS-legacy-ABC1234 'PS-1
Evil: x'; do
  rc=0
  out=$(printf 'fix: s\n' | /bin/bash "$STAMP" --reject "$bad" 2>"$tmp/err") || rc=$?
  [ "$rc" = 2 ] && [ -z "$out" ] || fail "reject stamp: [$bad] expected exit 2 and no output, got $rc"
  grep -q 'Evil' "$tmp/err" && fail "reject stamp: refusal echoed the candidate"
done
echo "ok: --reject stamps PS-<n> and PS-legacy-<sha7> and refuses anything else"

# 15. Allocation refuses: no --base, an unresolvable base, or a message that
#     already carries an id (the id is written once).
rc=0
out=$(printf 'fix: s\n' | /bin/bash "$STAMP" --sign-off 2>/dev/null) || rc=$?
[ "$rc" = 2 ] && [ -z "$out" ] || fail "stamp: --sign-off without --base expected exit 2, got $rc"
rc=0
out=$(cd "$l" && printf 'fix: s\n' | /bin/bash "$STAMP" --base origin/main --sign-off 2>"$tmp/err") || rc=$?
[ "$rc" = 3 ] && [ -z "$out" ] || fail "stamp: unresolvable base expected exit 3 and no output, got $rc"
grep -q 'unresolvable range' "$tmp/err" || fail "stamp: unresolvable base not named"
rc=0
out=$(cd "$l" && printf 'fix: s\n\nPlanwright-Sign-Off: PS-7\n' \
  | /bin/bash "$STAMP" --base main --sign-off 2>/dev/null) || rc=$?
[ "$rc" = 2 ] && [ -z "$out" ] || fail "stamp: re-stamping an id expected exit 2, got $rc"
for args in "--base main demo/2" "demo/2 --reject" "demo/2 --base"; do
  rc=0
  # shellcheck disable=SC2086 # the case's words are the argument list
  out=$(cd "$l" && printf 'fix: s\n' | /bin/bash "$STAMP" $args 2>/dev/null) || rc=$?
  [ "$rc" = 2 ] && [ -z "$out" ] || fail "stamp: [$args] expected exit 2 and no output, got $rc"
done
o="$tmp/overflow"
new_repo "$o"
git -C "$o" checkout -q -b task
commit "$o" "fix: near the cap

Planwright-Sign-Off: PS-999999998"
rc=0
out=$(cd "$o" && printf 'fix: s\n' | /bin/bash "$STAMP" --base main --sign-off --sign-off --sign-off 2>/dev/null) || rc=$?
[ "$rc" = 2 ] && [ -z "$out" ] || fail "stamp: an allocation past nine digits expected exit 2, got $rc"
out=$(cd "$o" && printf 'fix: s\n' | /bin/bash "$STAMP" --base main --sign-off 2>/dev/null) \
  || fail "stamp: the last nine-digit id was refused"
printf '%s\n' "$out" | grep -qx 'Planwright-Sign-Off: PS-999999999' \
  || fail "stamp: expected PS-999999999 at the cap [$out]"
echo "ok: allocation refuses without a resolvable base or over an existing id"

echo "all sign-off-checklist tests passed"
