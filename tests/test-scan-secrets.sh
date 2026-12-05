#!/bin/bash
# Tests for scripts/scan-secrets.sh: the secret scan `mise run scan:secrets`
# runs, and the commit range CI narrows it to.
#
# Contract under test:
#   - with no range it walks every ref, so a finding on any branch fails it;
#   - with PLANWRIGHT_SECRET_SCAN_RANGE it walks that range's commits only: a
#     finding on a ref outside the range does not fail it, whether or not that
#     ref allowlists the finding in its own .gitleaksignore;
#   - a finding inside the range fails it, in a commit a later one reverted
#     too, unless the checked-out tree's .gitleaksignore names it;
#   - the ranged walk gives git every option the unranged walk does, with the
#     range in place of --all;
#   - a range that could carry an option, does not resolve or names no commit
#     is refused (2) and scans nothing; a finding's text never reaches the
#     output.
#
# The cases that need gitleaks are skipped, by name, where it is not installed.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
SCAN="$here/../scripts/scan-secrets.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-scan-secrets.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  [ ! -f "$tmp/out" ] || sed 's/^/  | /' "$tmp/out" >&2
  exit 1
}
ok() { echo "ok: $1"; }

[ -r "$SCAN" ] || fail "scripts/scan-secrets.sh is missing"

GIT_CONFIG_GLOBAL=/dev/null
GIT_CONFIG_NOSYSTEM=1
GIT_AUTHOR_NAME=fixture
GIT_AUTHOR_EMAIL=fixture@example.invalid
GIT_COMMITTER_NAME=fixture
GIT_COMMITTER_EMAIL=fixture@example.invalid
export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL
export GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL

repo=$tmp/repo
g() { git -C "$repo" "$@"; }

# The fixture is a private-key block spelled in halves, so no commit of this
# file carries one whole.
key_word='ATE KEY-----'
key_body=$(printf '%072d' 0)
write_key() { # write_key <file>: the block starts on line 1
  {
    printf '%s%s\n' '-----BEGIN RSA PRIV' "$key_word"
    printf '%s\n' "$key_body"
    printf '%s%s\n' '-----END RSA PRIV' "$key_word"
  } >"$repo/$1"
}
commit() { # commit <subject>
  g add -A
  g commit -q -m "$1"
}

git init -q "$repo"
g checkout -q -b main
echo base >"$repo/README"
commit base

# other: a fixture another branch carries, allowlisted in that branch's own
# ignore file and nowhere else.
g checkout -q -b other main
write_key other-fixture.txt
commit "other: add a fixture"
printf '%s:other-fixture.txt:private-key:1\n' "$(g rev-parse HEAD)" >"$repo/.gitleaksignore"
commit "other: allowlist the fixture"

# bare: a second unrelated branch whose fixture nothing allowlists.
g checkout -q -b bare main
write_key bare-fixture.txt
commit "bare: add a fixture"

# clean: a branch whose own commits carry nothing.
g checkout -q -b clean main
echo change >"$repo/change.txt"
commit "clean: a change"

# leaky: a finding in the branch's own range that a later commit removed.
g checkout -q -b leaky main
write_key leaked.txt
commit "leaky: add a key"
g rm -q leaked.txt
commit "leaky: remove it again"

# owned: a finding in the branch's own range that its own ignore file names.
g checkout -q -b owned main
write_key owned-fixture.txt
commit "owned: add a fixture"
printf '%s:owned-fixture.txt:private-key:1\n' "$(g rev-parse HEAD)" >"$repo/.gitleaksignore"
commit "owned: allowlist the fixture"

# shadow: a finding beside a tracked file named like the range that scans it.
g checkout -q -b shadow main
write_key shadowed.txt
echo x >"$repo/HEAD"
commit "shadow: add a key and a file named HEAD"

# A git that records each call's words before running it: the scan's own walk
# is read back from there.
REAL_GIT=$(command -v git)
GIT_WORDS=$tmp/git-words
export REAL_GIT GIT_WORDS
mkdir "$tmp/bin"
cat >"$tmp/bin/git" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$GIT_WORDS"
exec "$REAL_GIT" "$@"
STUB
chmod +x "$tmp/bin/git"

# scan <branch> [<range>]: run the scan in a checkout of <branch>; rc and
# $tmp/out hold the result.
scan() {
  g checkout -q "$1"
  rc=0
  : >"$GIT_WORDS"
  if [ $# -ge 2 ]; then
    (cd "$repo" && PATH="$tmp/bin:$PATH" PLANWRIGHT_SECRET_SCAN_RANGE=$2 /bin/sh "$SCAN") >"$tmp/out" 2>&1 || rc=$?
  else
    (cd "$repo" && PATH="$tmp/bin:$PATH" /bin/sh "$SCAN") >"$tmp/out" 2>&1 || rc=$?
  fi
}
expect() { # expect <status> <label>
  [ "$rc" -eq "$1" ] || fail "$2: exited $rc, expected $1"
  ok "$2"
}

# --- refusals: these scan nothing, so they need no gitleaks ------------------

for bad in '--all' 'main..HEAD --all' "main..HEAD$(printf '\t')x" 'main..HEAD;x' 'no-such-ref..HEAD' 'main..main'; do
  scan clean "$bad"
  [ "$rc" -eq 2 ] || fail "range '$bad': exited $rc, expected the refusal (2)"
  grep -q 'commits scanned' "$tmp/out" && fail "range '$bad': a refused range was scanned"
  grep -q '^scan-secrets: .*range' "$tmp/out" || fail "range '$bad': the refusal does not name the range"
done
ok "a range carrying an option, a separator, an unknown ref or no commit is refused"

mkdir "$tmp/nobin"
g checkout -q clean
rc=0
(cd "$repo" && PATH="$tmp/nobin" /bin/sh "$SCAN") >"$tmp/out" 2>&1 || rc=$?
expect 2 "a missing gitleaks fails the scan instead of passing it"

# --- wiring -------------------------------------------------------------------

grep -Fq 'run = "/bin/sh scripts/scan-secrets.sh"' "$here/../mise.toml" \
  || fail "mise.toml's scan:secrets task does not run scripts/scan-secrets.sh"
ok "the scan:secrets task runs this script"
ci=$here/../.github/workflows/ci.yml
grep -Fq "PLANWRIGHT_SECRET_SCAN_RANGE: \${{ github.event_name == 'pull_request' && format('origin/{0}..HEAD', github.base_ref) || 'HEAD' }}" "$ci" \
  || fail "ci.yml does not scope the scan to the PR's range, or to the checkout's history on a push"
ok "CI scopes the scan to the PR's own range, and to the checkout's history on a push"

# --- scans --------------------------------------------------------------------

if ! command -v gitleaks >/dev/null 2>&1; then
  echo "skip: gitleaks is not installed, so the scan cases did not run"
  exit 0
fi

walk() { # walk <word>: the last scan's git log options, sorted, without <word> and the closing --
  sed -n 's/^-C [^ ]* log //p' "$GIT_WORDS" | tr ' ' '\n' | grep -Fxv -e "$1" -e '--' -e '' | sort
}

scan clean
expect 1 "with no range, a finding on another branch fails the scan"
grep -q "$key_body" "$tmp/out" && fail "the finding's text reached the output"
ok "a finding is reported redacted"
walk --all >"$tmp/walk-all"

scan clean main..HEAD
expect 0 "a finding on a ref outside the range does not fail a clean range"
walk main..HEAD >"$tmp/walk-range"

grep -Fxq -e '-p' "$tmp/walk-all" || fail "the unranged scan's git log call was not recorded"
cmp -s "$tmp/walk-all" "$tmp/walk-range" \
  || fail "the ranged walk's git options differ from the unranged walk's: $(tr '\n' ' ' <"$tmp/walk-all") vs $(tr '\n' ' ' <"$tmp/walk-range")"
ok "the ranged walk gives git every option the unranged walk does"

scan leaky main..HEAD
expect 1 "a finding inside the range fails it, though a later commit removed the file"
grep -q "$key_body" "$tmp/out" && fail "the ranged finding's text reached the output"

scan owned main..HEAD
expect 0 "a finding inside the range passes when the checked-out ignore file names it"

scan main HEAD
expect 0 "the checkout's own history passes while other branches carry findings"

scan shadow HEAD
expect 1 "a finding in the checkout's history fails it, beside a tracked file named like the range"

echo "PASS: test-scan-secrets"
