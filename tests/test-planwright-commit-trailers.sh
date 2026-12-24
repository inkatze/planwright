#!/bin/bash
# Tests for scripts/planwright-commit-trailers.sh — the shared commit helper
# that stamps `Planwright-Task: <spec>/<id>` footer trailers onto a commit
# message (Task 2, REQ-C1.4, D-2).
#
# Trailer contract (D-2, REQ-C1.4):
#   - the helper reads a commit message on stdin and writes it back with one
#     `Planwright-Task: <spec>/<id>` footer trailer per task ref given as an
#     argument (a bundled commit passes several refs → one trailer each);
#   - trailers land in the footer via git's native interpret-trailers, never
#     the subject line (D-2: "discreet by design — footer only");
#   - Task 1's derivation parses them back via git's trailer mechanism, so a
#     round-tripped commit yields the ids via `%(trailers:key=Planwright-Task)`;
#   - the message body is preserved and no Claude/co-author attribution is
#     introduced (the no-attribution rule is unaffected);
#   - each ref is grammar-validated before use: spec `^[a-z0-9][a-z0-9-]*$`
#     (≤64), id `^[0-9]+(\.[0-9]+)?$`; a malformed ref or no ref is refused
#     (exit 2) and nothing is emitted (never interpolated);
#   - re-piping an already-stamped message is idempotent (no duplicate).
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$here/../scripts/planwright-commit-trailers.sh"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$SCRIPT" ] || fail "scripts/planwright-commit-trailers.sh missing or not executable"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# The user's own trailer settings and hooks would change the commits compared.
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null

# trailers_of reads a message on stdin and prints its Planwright-Task values,
# one per line, using git's own trailer parser (the mechanism Task 1 uses).
trailers_of() {
  git interpret-trailers --only-trailers --only-input 2>/dev/null \
    | sed -n 's/^Planwright-Task: //p'
}

# 1. Single ref: the trailer is appended in the footer and parses back.
out=$(printf 'feat(x): subject\n\nbody line\n' \
  | /bin/bash "$SCRIPT" orchestration-concurrency/2)
echo "$out" | grep -q '^body line$' || fail "single: body not preserved"
got=$(printf '%s\n' "$out" | trailers_of)
[ "$got" = "orchestration-concurrency/2" ] \
  || fail "single: expected one trailer orchestration-concurrency/2, got [$got]"
# Footer only — the subject line must not carry the trailer (D-2).
echo "$out" | head -1 | grep -q 'Planwright-Task' \
  && fail "single: trailer leaked into the subject line"
echo "ok: single ref appends one footer trailer that parses back"

# 2. Bundle: one trailer per task, both parse back, order preserved.
out=$(printf 'feat: bundled subject\n' \
  | /bin/bash "$SCRIPT" demo/5 demo/6)
got=$(printf '%s\n' "$out" | trailers_of | tr '\n' ',')
[ "$got" = "demo/5,demo/6," ] \
  || fail "bundle: expected demo/5 then demo/6, got [$got]"
echo "ok: a bundled commit carries one trailer per task"

# 3. Idempotent: re-piping with the same ref does not duplicate it.
out2=$(printf '%s\n' "$out" | /bin/bash "$SCRIPT" demo/5 demo/6)
got=$(printf '%s\n' "$out2" | trailers_of | tr '\n' ',')
[ "$got" = "demo/5,demo/6," ] \
  || fail "idempotent: re-stamp duplicated trailers, got [$got]"
echo "ok: re-stamping an already-trailered message is idempotent"

# 4. Dotted task ids are valid (the `^[0-9]+(\.[0-9]+)?$` grammar).
got=$(printf 'feat: s\n' | /bin/bash "$SCRIPT" demo/3.5 | trailers_of)
[ "$got" = "demo/3.5" ] || fail "dotted id: expected demo/3.5, got [$got]"
echo "ok: dotted task ids round-trip"

# 5. The no-attribution rule is unaffected: only Planwright-Task is added.
out=$(printf 'feat: s\n\nbody\n' | /bin/bash "$SCRIPT" demo/2)
echo "$out" | grep -qiE 'co-authored-by|generated with|claude' \
  && fail "no-attribution: helper introduced an attribution line"
echo "ok: helper adds no Claude/co-author attribution"

# 6. Malformed refs and missing args are refused (exit 2), nothing emitted.
assert_refused() {
  label=$1
  shift
  rc=0
  out=$(printf 'feat: s\n' | /bin/bash "$SCRIPT" "$@" 2>/dev/null) || rc=$?
  [ "$rc" = 2 ] || fail "$label: expected exit 2, got $rc"
  [ -z "$out" ] || fail "$label: emitted output on refusal [$out]"
}
assert_refused "no args" # (no ref)
assert_refused "no slash" demo2
assert_refused "empty spec" /2
assert_refused "empty id" demo/
assert_refused "non-numeric id" demo/x
assert_refused "uppercase spec" Demo/2
assert_refused "path-escape spec" ../etc/2
assert_refused "command injection" 'demo/2; rm -rf x'
# `flight` is the reserved flight branch segment (tower-front-door D-11), not
# a spec: a task trailer can never anchor to it.
assert_refused "reserved flight segment" flight/1
# The refusal's grammar hint names the reservation, so it never contradicts
# itself by describing a spec the refused ref matches.
hint=$(printf 'feat: s\n' | /bin/bash "$SCRIPT" flight/1 2>&1 >/dev/null) || true
case $hint in
  *"not flight"*) ;;
  *) fail "reserved flight segment: the grammar hint omits the reservation: $hint" ;;
esac
# Newline-bearing refs: a valid first line must NOT slip a second line
# through. The per-component grep is `^…$`-anchored (line-by-line), so without
# the up-front newline guard these would pass and inject an extra trailer.
# Built with a literal-newline var (not $(...), which strips trailing newlines)
# so the byte actually reaches the script.
NL='
'
assert_refused "newline in id" "demo/2${NL}Injected-Trailer: evil"
assert_refused "newline in spec" "demo${NL}evil/2"
assert_refused "trailing newline in ref" "demo/2${NL}"
echo "ok: malformed refs and missing args are refused without emitting"

# 6b. Spec-length boundary: 64 chars accepted, 65 refused (REQ-A1.8, ≤64).
spec64=$(printf 'a%063d' 0 | tr '0' 'a') # 64 'a's
[ "${#spec64}" = 64 ] || fail "boundary: test setup produced ${#spec64}-char spec, expected 64"
got=$(printf 'feat: s\n' | /bin/bash "$SCRIPT" "$spec64/1" | trailers_of)
[ "$got" = "$spec64/1" ] || fail "boundary: 64-char spec was rejected, got [$got]"
assert_refused "spec >64 chars" "${spec64}a/1"
echo "ok: spec length boundary holds (64 accepted, 65 refused)"

# 6c. The injected line must never reach git's trailer reader. Belt-and-braces
# over the assert_refused exit-code check: confirm no second Planwright-Task
# value and no foreign trailer are recoverable from a newline-injection attempt.
inj=$(printf 'feat: s\n\nbody\n' \
  | /bin/bash "$SCRIPT" "demo/2${NL}Injected-Trailer: evil" 2>/dev/null) || true
[ -z "$inj" ] || fail "injection: helper emitted output for a newline ref [$inj]"
echo "ok: newline injection yields no output (no trailer reaches git)"

# 6d. The refusal message must never echo the raw ref back to stderr. A
# malformed ref can carry terminal escapes or a newline-injected forged log
# line; echoing it verbatim is terminal/log injection. The sibling validators
# (spec-validate.sh, spec-walkthrough.sh) refuse the same spec-id grammar
# without echoing the candidate, and this helper's own header claims the same
# "hostile input is refused, never interpolated" discipline (REQ-F1.1). Assert
# the hostile payload never reaches stderr, while the grammar hint still does.
esc=$(printf '\033')
payload='FORGED-LOG-LINE'
stderr=$(printf 'feat: s\n' \
  | /bin/bash "$SCRIPT" "bad${esc}[31m/1${NL}${payload}" 2>&1 >/dev/null) || true
case "$stderr" in
  *"$payload"*) fail "hostile-echo: refusal echoed the injected payload back to stderr [$stderr]" ;;
esac
case "$stderr" in
  *"$esc"*) fail "hostile-echo: refusal leaked a raw ESC byte to stderr" ;;
esac
# The message stays useful: the expected grammar hint is still printed.
case "$stderr" in
  *'expected <spec>/<id>'*) ;;
  *) fail "hostile-echo: refusal lost its grammar hint [$stderr]" ;;
esac
echo "ok: refusal never echoes the raw ref (no terminal/log injection)"

# 7. Round-trip through a real commit: git's %(trailers) reader recovers the
#    ids, and the subject line is clean (the Task 1 derivation's view).
repo="$tmp/repo"
mkdir -p "$repo"
(
  cd "$repo"
  git init -q
  git config user.email t@example.com
  git config user.name Tester
  git config commit.gpgsign false
  : >file
  git add file
  printf 'feat: real subject\n\nexplanatory body\n' \
    | /bin/bash "$SCRIPT" demo/7 demo/8 | git commit -q -F -
)
subj=$(cd "$repo" && git log -1 --format='%s')
[ "$subj" = "feat: real subject" ] \
  || fail "round-trip: subject altered to [$subj]"
got=$(cd "$repo" && git log -1 --format='%(trailers:key=Planwright-Task,valueonly)' | tr '\n' ',' | sed 's/,*$//')
[ "$got" = "demo/7,demo/8" ] \
  || fail "round-trip: git trailer reader got [$got], expected demo/7,demo/8"
echo "ok: a real commit round-trips through git's trailer reader"

# 8. The taught form: the helper run alone prints the trailer lines, and a
#    commit that writes them out with --trailer holds the same bytes as one
#    whose message went through the helper.
printed() { /bin/bash "$SCRIPT" "$@" </dev/null | sed '/^$/d'; }
[ "$(printed demo/7 specs/demo/8.1)" = "Planwright-Task: demo/7
Planwright-Task: demo/8.1" ] || fail "alone: expected just the two trailer lines, got [$(printed demo/7 specs/demo/8.1)]"
echo "ok: run alone the helper prints one trailer line per ref"

stored() { (cd "$repo" && git cat-file commit HEAD) | sed '1,/^$/d'; }
same_commit() { # same_commit <label> <message> <ref>...
  local label=$1 message=$2 line
  shift 2
  printf '%s' "$message" >"$tmp/message"
  (cd "$repo" && /bin/bash "$SCRIPT" "$@" <"$tmp/message" | git commit -q --allow-empty -F -)
  stored >"$tmp/through-helper"
  printed "$@" >"$tmp/lines"
  set --
  while IFS= read -r line; do
    set -- "$@" --trailer "$line"
  done <"$tmp/lines"
  (cd "$repo" && git commit -q --allow-empty -F "$tmp/message" "$@")
  stored >"$tmp/written-out"
  cmp "$tmp/through-helper" "$tmp/written-out" || fail "same bytes: $label"
}
same_commit "a subject alone" 'feat: subject' demo/7
same_commit "a body" 'feat: subject

a body line
' demo/7
same_commit "a bundle" 'feat: subject

a body line
' demo/7 demo/8.1
same_commit "an existing footer" 'feat: subject

a body line

Reviewed-by: Someone <s@example.com>
' demo/7 demo/8
same_commit "a message already carrying the trailer" 'feat: subject

Planwright-Task: demo/7
' demo/7
echo "ok: a commit writing the printed trailers out holds the same bytes"

# 9. No text that teaches the commit has it read the message from a pipe.
root=$here/..
piped='git .*commit.*( -[A-Za-z]*F ?|--file[= ])(-([^A-Za-z-]|$)|/dev/stdin)'
for form in '  | git commit -F -' 'git commit -F - --trailer "a: b"' 'git commit -q -F -' \
  'git -C repo commit --file=-' 'git commit -F /dev/stdin'; do
  printf '%s\n' "$form" | grep -qE "$piped" || fail "taught form: the scan misses: $form"
done
for form in 'git commit -F <file> --trailer "a: b"' 'git add x || git commit -m y'; do
  if printf '%s\n' "$form" | grep -qE "$piped"; then fail "taught form: the scan flags: $form"; fi
done
rc=0
taught=$(grep -rnE "$piped" "$root/skills" "$root/doctrine" "$root/docs" "$root/config" "$SCRIPT") || rc=$?
[ "$rc" = 1 ] || fail "taught form: a commit is still taught as a pipe, or the scan failed (rc $rc): $taught"
echo "ok: the commit is taught as two plain commands"

echo "all planwright-commit-trailers tests passed"
