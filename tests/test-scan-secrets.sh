#!/bin/bash
# Tests for scripts/scan-secrets.sh: the secret scan `mise run scan:secrets`
# runs, and the commit range CI narrows it to.
#
# Contract under test:
#   - with no range, or an empty one, it walks every ref, so a finding on any
#     branch fails it;
#   - with PLANWRIGHT_SECRET_SCAN_RANGE it walks that range's commits only: a
#     finding on a ref outside the range does not fail it, whether or not that
#     ref allowlists the finding in its own .gitleaksignore;
#   - a finding inside the range fails it, in a commit a later one reverted and
#     behind a merge commit too, unless the checked-out tree's .gitleaksignore
#     names it;
#   - the ranged walk gives git every option the unranged walk does, with the
#     range's commit ids in place of --all, and the script walks the range the
#     same way first;
#   - a range that starts like an option, names no revision or no commit, or
#     that git resolves or walks with a complaint is refused (2) before
#     gitleaks runs; a missing gitleaks is refused too; a finding's text never
#     reaches the output.
#
# The cases that need gitleaks are skipped, by name, where it is not installed.
#
# Runs standalone under /bin/bash (the bash 3.2 floor).
set -eu
LC_ALL=C
export LC_ALL
unset CDPATH
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
unset GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML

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

# The base moves on and is fetched under two names, one of them spelled with
# characters a branch name may carry; merged is leaky as CI checks a pull
# request out, a merge commit over the moved base.
g checkout -q main
echo more >"$repo/more.txt"
commit "main moves on"
g update-ref refs/remotes/origin/main main
g update-ref 'refs/remotes/origin/rel#1,2' main
g checkout -q -b merged main
g merge -q --no-ff -m "merged: leaky over the moved base" leaky

# A git that records each call's words before running it, so a scan's walks
# are read back from there, and that can complain on a walk as git does over a
# repository it only warns about.
REAL_GIT=$(command -v git)
GIT_WORDS=$tmp/git-words
export REAL_GIT GIT_WORDS
mkdir "$tmp/bin" "$tmp/nobin" "$tmp/gitonly"
cat >"$tmp/bin/git" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$GIT_WORDS"
case ${GIT_STUB_WARNS:-0}:$1 in
  1:log) printf '%s\n' 'warning: a fixture complaint' >&2 ;;
esac
exec "$REAL_GIT" "$@"
STUB
chmod +x "$tmp/bin/git"
ln -s "$REAL_GIT" "$tmp/gitonly/git"

# scan <branch> [<range>]: run the scan in a checkout of <branch>, the range
# unset when not given; rc and $tmp/out hold the result. scan_path and
# scan_warns vary the run.
scan_path=$tmp/bin:$PATH
scan_warns=0
scan() {
  g checkout -q "$1"
  rc=0
  : >"$GIT_WORDS"
  (cd "$repo" && PATH=$scan_path GIT_STUB_WARNS=$scan_warns \
    /usr/bin/env ${2+"PLANWRIGHT_SECRET_SCAN_RANGE=$2"} /bin/sh "$SCAN") >"$tmp/out" 2>&1 || rc=$?
}
expect() { # expect <status> <label>
  [ "$rc" -eq "$1" ] || fail "$2: exited $rc, expected $1"
  ok "$2"
}
refused() { # refused <branch> <range> <phrase> <label>: exit 2 naming <phrase>, gitleaks never started
  scan "$1" "$2"
  [ "$rc" -eq 2 ] || fail "$4: exited $rc, expected the refusal (2)"
  grep -q "^scan-secrets: .*$3" "$tmp/out" || fail "$4: the refusal does not say '$3'"
  grep -q '^-C ' "$GIT_WORDS" && fail "$4: gitleaks walked a refused range"
  ok "$4"
}

# --- refusals: these scan nothing, so they need no gitleaks ------------------

refused clean '--all' 'starts with a dash' "a range that starts like an option is refused"
refused clean 'origin/main..HEAD --all' 'names no revision' "a range carrying a second word is refused"
refused clean "origin/main..HEAD$(printf '\t')x" 'names no revision' "a range carrying a tab is refused"
refused clean 'no-such-ref..HEAD' 'names no revision' "a range naming an unknown ref is refused"
refused clean 'change.txt' 'names no revision' "a range naming a file is refused"
refused clean 'clean..clean' 'names no commit' "a range holding no commit is refused"

# A tag named like the base makes the short name ambiguous: git resolves it to
# the tag, here one that would leave the key's commit out of the range.
g tag origin/main leaky~1
refused leaky 'origin/main..HEAD' 'does not resolve' "a range git resolves with a complaint is refused"
g tag -d origin/main >"$tmp/discard"

scan_warns=1
refused leaky 'origin/main..HEAD' 'cannot walk' "a range git walks with a complaint is refused"
scan_warns=0

scan_path=$tmp/nobin
scan clean
[ "$rc" -eq 2 ] || fail "a missing gitleaks, no range: exited $rc, expected 2"
grep -q '^scan-secrets: gitleaks is not installed' "$tmp/out" || fail "a missing gitleaks, no range: not named"
scan_path=$tmp/gitonly
scan clean origin/main..HEAD
[ "$rc" -eq 2 ] || fail "a missing gitleaks, ranged: exited $rc, expected 2"
grep -q '^scan-secrets: gitleaks is not installed' "$tmp/out" || fail "a missing gitleaks, ranged: not named"
scan_path=$tmp/bin:$PATH
ok "a missing gitleaks fails the scan instead of passing it"

# --- wiring -------------------------------------------------------------------

mise_toml=$here/../mise.toml
grep -Fq 'run = "/bin/sh scripts/scan-secrets.sh"' "$mise_toml" \
  || fail "mise.toml's scan:secrets task does not run scripts/scan-secrets.sh"
awk '/^\[tasks\."check:non-test"\]/ { on = 1; next } /^\[/ { on = 0 } on && /"scan:secrets"/ { found = 1 } END { exit !found }' "$mise_toml" \
  || fail "check:non-test, which CI's lint job runs, does not depend on scan:secrets"
ok "the scan:secrets task runs this script, and check:non-test runs the task"
ci=$here/../.github/workflows/ci.yml
grep -F -A 3 "PLANWRIGHT_SECRET_SCAN_RANGE: \${{ github.event_name == 'pull_request' && format('origin/{0}..HEAD', github.base_ref) || 'HEAD' }}" "$ci" \
  | grep -Fq 'run: mise run check:non-test' \
  || fail "ci.yml's check:non-test step does not scope the scan to the PR's range, or to the checkout's history on a push"
ok "CI scopes the scan to the PR's own range, and to the checkout's history on a push"

# --- scans --------------------------------------------------------------------

if ! command -v gitleaks >/dev/null 2>&1; then
  echo "skip: gitleaks is not installed, so the scan cases did not run"
  exit 0
fi

walk() { # walk: the options of gitleaks' git log in the last scan, sorted, without the revisions and the closing --
  sed -n 's/^-C [^ ]* log //p' "$GIT_WORDS" | tr ' ' '\n' | sed '/^$/d' \
    | grep -Ev -e '^(--all|--|\^?[0-9a-f]{40,64})$' | sort
}
scanned() { # scanned <label>: the last scan walked commits, so its pass is not a walk that never ran
  grep -Eq '[1-9][0-9]* commits scanned' "$tmp/out" || fail "$1: no commit was scanned"
}

scan clean ''
expect 1 "with an empty range, a finding on another branch fails the scan"
grep -q "$key_body" "$tmp/out" && fail "the finding's text reached the output"
ok "a finding is reported redacted"
walk >"$tmp/walk-all"

scan clean origin/main..HEAD
expect 0 "a finding on a ref outside the range does not fail a clean range"
scanned "the clean range"
walk >"$tmp/walk-range"
[ -s "$tmp/walk-all" ] || fail "the unranged scan's git log call was not recorded"
cmp -s "$tmp/walk-all" "$tmp/walk-range" \
  || fail "the ranged walk's git options differ from the unranged walk's: $(tr '\n' ' ' <"$tmp/walk-all") vs $(tr '\n' ' ' <"$tmp/walk-range")"
ok "the ranged walk gives git every option the unranged walk does"
sed -n 's/^-C [^ ]* log //p' "$GIT_WORDS" >"$tmp/walk-gitleaks"
sed -n 's/^log //p' "$GIT_WORDS" >"$tmp/walk-own"
[ -s "$tmp/walk-own" ] || fail "the script did not walk the range itself before gitleaks"
cmp -s "$tmp/walk-own" "$tmp/walk-gitleaks" \
  || fail "the script's own walk differs from gitleaks': $(cat "$tmp/walk-own") vs $(cat "$tmp/walk-gitleaks")"
ok "the script walks the range first, exactly as gitleaks then does"

scan merged origin/main..HEAD
expect 1 "a finding inside the range fails it, behind a merge commit and though a later commit removed the file"
grep -q "$key_body" "$tmp/out" && fail "the ranged finding's text reached the output"

scan owned 'origin/rel#1,2..HEAD'
expect 0 "a finding inside the range passes when the checked-out ignore file names it"
scanned "the allowlisted range"

scan main HEAD
expect 0 "the checkout's own history passes while other branches carry findings"
scanned "the checkout's history"

scan shadow HEAD
expect 1 "a finding in the checkout's history fails it, beside a tracked file named like the range"

echo "PASS: test-scan-secrets"
