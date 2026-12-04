#!/bin/bash
# Tests for scripts/signed-commit-file.sh (the release pin is committed through
# the API so GitHub signs it) and scripts/check-commits-signed.sh (a release PR
# carrying a commit GitHub does not verify fails before the merge box).
#
# Contract under test:
#   - signed-commit-file sends one createCommitOnBranch request naming the
#     branch, the head it expects, the message and the file's bytes, and prints
#     the new oid;
#   - a refusal while the branch head differs from --expect exits 3, a refusal
#     with the head unchanged exits 1, a bad argument exits 2;
#   - check-commits-signed passes when every listed commit is verified, fails
#     (1) naming an unverified one, and fails closed (2) on an unreadable,
#     empty or truncated comparison.
#
# gh is a stub on PATH that answers from files in the case's directory.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
SIGN="$here/../scripts/signed-commit-file.sh"
CHECK="$here/../scripts/check-commits-signed.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-signed-commits.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

mkdir "$tmp/bin"
cat >"$tmp/bin/gh" <<'STUB'
#!/bin/sh
# gh api graphql --input <file>: record the request, answer from $CASE/graphql.
# gh api repos/<r>/git/ref/...: print $CASE/head. gh api repos/<r>/compare/...:
# print $CASE/compare.
[ "$1" = api ] || exit 64
case $2 in
  graphql)
    cp "$4" "$CASE/request"
    cat "$CASE/graphql"
    exit "$(cat "$CASE/graphql.rc")"
    ;;
  repos/*/git/ref/*) cat "$CASE/head" ;;
  repos/*/compare/*)
    if [ -f "$CASE/compare.fail" ]; then exit 1; fi
    cat "$CASE/compare"
    ;;
  *) exit 64 ;;
esac
STUB
chmod +x "$tmp/bin/gh"
PATH="$tmp/bin:$PATH"
export PATH

NEW=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
OLD=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

# newcase <name> — a fresh CASE directory with a file to commit.
newcase() {
  CASE=$tmp/$1
  export CASE
  mkdir "$CASE"
  printf 'version 0.89.0\nline two\n' >"$CASE/release.sha256"
  printf '0\n' >"$CASE/graphql.rc"
}

# run <script> <args...> — run it, keeping stdout, stderr and the exit status.
run() {
  rc=0
  "$@" >"$CASE/out" 2>"$CASE/errout" || rc=$?
}

sign_args() {
  SIGN_ARGS="--repo o/r --branch release-please--branches--main --expect $OLD --file $CASE/release.sha256 --message pin"
}

echo "== signed-commit-file"

newcase commit-ok
printf '{"data":{"createCommitOnBranch":{"commit":{"oid":"%s"}}}}\n' "$NEW" >"$CASE/graphql"
sign_args
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$SIGN" $SIGN_ARGS
[ "$rc" = 0 ] || fail "a committed file exited $rc: $(cat "$CASE/errout")"
[ "$(cat "$CASE/out")" = "$NEW" ] || fail "the new oid was not printed: $(cat "$CASE/out")"
want_contents=$(base64 <"$CASE/release.sha256" | tr -d '\n')
for want in \
  ".variables.input.branch.repositoryNameWithOwner == \"o/r\"" \
  ".variables.input.branch.branchName == \"release-please--branches--main\"" \
  ".variables.input.expectedHeadOid == \"$OLD\"" \
  ".variables.input.message.headline == \"pin\"" \
  ".variables.input.fileChanges.additions[0].contents == \"$want_contents\"" \
  '(.query | contains("createCommitOnBranch"))'; do
  jq -e "$want" "$CASE/request" >/dev/null || fail "the request does not satisfy: $want"
done
echo "PASS: one createCommitOnBranch request carries the branch, head, message and file"

newcase moved
printf '{"errors":[{"message":"Expected branch to point to %s"}]}\n' "$OLD" >"$CASE/graphql"
printf '1\n' >"$CASE/graphql.rc"
printf '%s\n' "$NEW" >"$CASE/head"
sign_args
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$SIGN" $SIGN_ARGS
[ "$rc" = 3 ] || fail "a moved branch exited $rc, not 3"
echo "PASS: a refusal with the branch head moved exits 3"

newcase refused
printf '{"errors":[{"message":"Resource not accessible"}]}\n' >"$CASE/graphql"
printf '1\n' >"$CASE/graphql.rc"
printf '%s\n' "$OLD" >"$CASE/head"
sign_args
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$SIGN" $SIGN_ARGS
[ "$rc" = 1 ] || fail "a refusal with the head unchanged exited $rc, not 1"
grep -q 'Resource not accessible' "$CASE/errout" || fail "the refusal's reason was not shown"
echo "PASS: a refusal with the branch head unchanged exits 1 and says why"

newcase ref-unreadable
printf '{"errors":[{"message":"Resource not accessible"}]}\n' >"$CASE/graphql"
printf '1\n' >"$CASE/graphql.rc"
sign_args
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$SIGN" $SIGN_ARGS
[ "$rc" = 1 ] || fail "a refusal with an unreadable branch head exited $rc, not 1"
echo "PASS: a refusal whose branch head cannot be read exits 1, never 3"

newcase relative-file
printf '{"data":{"createCommitOnBranch":{"commit":{"oid":"%s"}}}}\n' "$NEW" >"$CASE/graphql"
rc=0
(cd "$CASE" && /bin/sh "$SIGN" --repo o/r --branch b --expect "$OLD" --file release.sha256 --message m) \
  >"$CASE/out" 2>"$CASE/errout" || rc=$?
[ "$rc" = 0 ] || fail "a relative --file exited $rc: $(cat "$CASE/errout")"
[ "$(jq -r '.variables.input.fileChanges.additions[0].path' "$CASE/request")" = release.sha256 ] \
  || fail "a relative --file is not sent under the same relative path"
echo "PASS: a relative --file is committed under the same path"

newcase no-oid
printf '{"data":{"createCommitOnBranch":null}}\n' >"$CASE/graphql"
printf '%s\n' "$OLD" >"$CASE/head"
sign_args
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$SIGN" $SIGN_ARGS
[ "$rc" = 1 ] || fail "a response with no oid exited $rc, not 1"
echo "PASS: a success status with no commit in the response fails"

newcase usage
run /bin/sh "$SIGN" --repo o/r
[ "$rc" = 2 ] || fail "missing arguments exited $rc, not 2"
run /bin/sh "$SIGN" --repo o/r --branch b --expect "not-an-oid" --file "$CASE/release.sha256" --message m
[ "$rc" = 2 ] || fail "a malformed --expect exited $rc, not 2"
run /bin/sh "$SIGN" --repo o/r --branch b --expect "$OLD" --file "$CASE/absent" --message m
[ "$rc" = 2 ] || fail "a missing file exited $rc, not 2"
echo "PASS: bad arguments exit 2"

echo "== check-commits-signed"

# compare <total> <verified...> — a comparison listing one commit per word,
# each verified (true) or not (false), all claiming <total> commits.
compare() {
  total=$1
  shift
  jq -n --argjson total "$total" '$ARGS.positional | to_entries
    | {total_commits: $total, commits: map({sha: ("c" + (.key | tostring)),
        commit: {message: "subject \(.key)\nbody",
                 verification: {verified: (.value == "true"), reason: (if .value == "true" then "valid" else "unsigned" end)}}})}' \
    --args "$@" >"$CASE/compare"
}

check_args="--repo o/r --base main --head cafe"

newcase signed-ok
compare 2 true true
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$CHECK" $check_args
[ "$rc" = 0 ] || fail "verified commits exited $rc: $(cat "$CASE/errout")"
echo "PASS: every commit verified passes"

newcase one-unsigned
compare 3 true false true
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$CHECK" $check_args
[ "$rc" = 1 ] || fail "an unsigned commit exited $rc, not 1"
grep -q 'c1 unsigned: subject 1' "$CASE/errout" || fail "the unsigned commit was not named: $(cat "$CASE/errout")"
if grep -qE '^c[02] ' "$CASE/errout"; then fail "a verified commit was named as unsigned"; fi
echo "PASS: an unsigned commit fails and is named alone"

newcase no-verification
jq -n '{total_commits: 1, commits: [{sha: "c0", commit: {message: "subject"}}]}' >"$CASE/compare"
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$CHECK" $check_args
[ "$rc" = 1 ] || fail "a commit with no verification object exited $rc, not 1"
echo "PASS: a commit carrying no verification object is not treated as signed"

newcase compare-refused
: >"$CASE/compare.fail"
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$CHECK" $check_args
[ "$rc" = 2 ] || fail "a refused comparison exited $rc, not 2"
echo "PASS: a comparison gh cannot read fails closed"

newcase truncated
compare 5 true true
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$CHECK" $check_args
[ "$rc" = 2 ] || fail "a truncated listing exited $rc, not 2"
echo "PASS: a listing shorter than the range fails closed"

newcase empty
compare 0
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$CHECK" $check_args
[ "$rc" = 2 ] || fail "an empty range exited $rc, not 2"
echo "PASS: an empty range fails closed"

newcase unreadable
printf 'not json\n' >"$CASE/compare"
# shellcheck disable=SC2086 # the argument words
run /bin/sh "$CHECK" $check_args
[ "$rc" = 2 ] || fail "an unreadable comparison exited $rc, not 2"
echo "PASS: an unreadable comparison fails closed"

newcase usage-check
run /bin/sh "$CHECK" --repo o/r
[ "$rc" = 2 ] || fail "missing arguments exited $rc, not 2"
compare 1 true
run /bin/sh "$CHECK" --repo o/r --base main --head "main?per_page=1"
[ "$rc" = 2 ] || fail "a --head that is not a commit oid exited $rc, not 2"
echo "PASS: bad arguments exit 2"

echo "PASS: test-signed-commits.sh"
