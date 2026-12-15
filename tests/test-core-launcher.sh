#!/bin/bash
# Tests for libexec/planwright: it fetches the core executable on first use,
# verifies it against the committed pin, the release's attestation and its
# version, and holds every later call to the pin
# (core-rewrite REQ-B1.7, REQ-B1.9, REQ-B1.1).
#
# Every case serves a local fixture release, with a shell script standing in
# for the executable, so no toolchain is needed; the CI install jobs
# (scripts/core-install-smoke.sh) cover the real executable.
#
# Runs standalone under /bin/bash (the bash 3.2 floor):
#   ./tests/test-core-launcher.sh
set -u
LC_ALL=C
export LC_ALL
unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/hermetic-env.sh
. "$here/lib/hermetic-env.sh"
# shellcheck source=tests/lib/no-timeout-path.sh
. "$here/lib/no-timeout-path.sh"
REPO_ROOT=$(cd "$here/.." && pwd)
L="$REPO_ROOT/libexec/planwright"
unset CLAUDE_PLUGIN_DATA PLANWRIGHT_CORE_HOME PLANWRIGHT_CORE_FIXTURE_RELEASE
# The fixture release is honoured only beside this second, test-only opt-in.
export PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$L" ] || fail "libexec/planwright missing or not executable"

# The PATH a hasher stub delegates to, captured before any stub dir joins it.
real_path=$PATH
tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-core-launcher.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
# The launcher names paths under its physical root, and TMPDIR may sit behind
# a symlink (macOS /var -> /private/var).
tmp=$(cd -P -- "$tmp" && pwd -P) || fail "cannot resolve $tmp"

case $(uname -s) in
  Linux) os=linux ;;
  Darwin) os=darwin ;;
  *) fail "unsupported test host $(uname -s)" ;;
esac
case $(uname -m) in
  x86_64 | amd64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) fail "unsupported test arch $(uname -m)" ;;
esac
plat="$os-$arch"
# A modification time past any install this suite makes, years ahead of now.
future=$(($(date +%Y) + 5))01010000

sha() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

# new_tree <dir> <version>: a plugin tree holding the launcher, the lock
# library it sources, and a manifest at <version>.
new_tree() {
  mkdir -p "$1/libexec" "$1/scripts" "$1/.claude-plugin" "$1/core"
  cp "$L" "$1/libexec/planwright"
  cp "$REPO_ROOT/scripts/lock-lib.sh" "$1/scripts/"
  cat >"$1/.claude-plugin/plugin.json" <<EOF
{
  "name": "planwright",
  "version": "$2",
  "author": { "name": "x", "version": "0.0.1" },
  "repository": "https://github.com/example/planwright"
}
EOF
  printf 'version none\n' >"$1/core/release.sha256"
}

# new_release <dir> <version> [<reported version>]: a fixture release whose
# asset reports <reported version>, with its pin, a bundle, and an
# attestation verifier that logs each call and passes unless a file named
# attest-fail sits beside it; one named attest-slow makes it take a second.
new_release() {
  r=$1 v=$2 rv=${3:-$2}
  mkdir -p "$r"
  cat >"$r/planwright-$v-$plat" <<EOF
#!/bin/sh
[ -z "\${PW_TEST_CALLS-}" ] || printf '%s\n' "\$*" >>"\$PW_TEST_CALLS"
if [ -n "\${PW_TEST_VERSION_HANG-}" ] && [ "\${1-}" = --version ]; then
  [ -z "\${PW_TEST_PIDFILE-}" ] || printf '%s\n' "\$\$" >"\$PW_TEST_PIDFILE"
  exec sleep 30
fi
case \${1-} in
  --version | version)
    printf '%s\n' "planwright $rv" ;;
  fixtures) printf '%s\n' "fixtures ran" ;;
  env) printf '%s\n' "LC_ALL=\${LC_ALL-<unset>} CDPATH=\${CDPATH-<unset>}" ;;
  root) printf '%s\n' "\${PLANWRIGHT_ROOT-<unset>}" ;;
  status)
    printf 'status:'
    printf ' [%s]' "\$@"
    printf '\n'
    exit 3
    ;;
  *) printf '%s\n' "ran: \$*" ;;
esac
EOF
  printf '{}\n' >"$r/planwright-$v.sigstore.json"
  cat >"$r/attest-verify" <<'EOF'
#!/bin/sh
d=$(cd "$(dirname "$0")" && pwd)
printf '%s\n' "$1" >>"$d/attest.log"
[ ! -e "$d/attest-slow" ] || sleep 1
[ ! -e "$d/attest-slow2" ] || sleep 2
[ ! -e "$d/attest-hang" ] || exec sleep 30
[ ! -e "$d/attest-fail" ]
EOF
  chmod +x "$r/attest-verify"
  new_release_pin "$r" "$v"
}

# new_release_pin <dir> <version>: rewrite a fixture release's pin from its
# asset as it stands.
new_release_pin() {
  {
    printf '# fixture pin\n'
    printf 'version %s\n' "$2"
    printf '%s  planwright-%s-%s\n' "$(sha "$1/planwright-$2-$plat")" "$2" "$plat"
  } >"$1/release.sha256"
}

# run_l <tree> <home> <release> <args...>: run the launcher, capturing
# stdout, stderr and the exit status.
run_l() {
  t=$1 h=$2 rel=$3
  shift 3
  rc=0
  PLANWRIGHT_CORE_HOME=$h PLANWRIGHT_CORE_FIXTURE_RELEASE=$rel \
    "$t/libexec/planwright" "$@" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

no_leftovers() {
  [ ! -e "$1/$2/$plat/planwright" ] || fail "$3: an unverified executable was left installed"
  [ ! -e "$1/$2/$plat/planwright.sha256" ] || fail "$3: a stored hash was left installed"
  for d in "$1"/.fetch.*; do
    [ -e "$d" ] && fail "$3: a fetch directory was left behind: $d"
  done
  :
}

# --- a fresh install fetches, verifies and runs --version and a verb.
t="$tmp/t1"
new_tree "$t" 1.2.3
new_release "$tmp/r1" 1.2.3
run_l "$t" "$tmp/h1" "$tmp/r1" --version
[ "$rc" = 0 ] || fail "fresh install: exit $rc, stderr: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = "planwright 1.2.3" ] || fail "fresh install: --version printed $(cat "$tmp/out")"
[ -x "$tmp/h1/1.2.3/$plat/planwright" ] || fail "fresh install: no executable at the version-keyed path"
run_l "$t" "$tmp/h1" "$tmp/r1" fixtures --root x
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "fixtures ran" ] || fail "fresh install: the verb did not run ($rc)"
[ "$(wc -l <"$tmp/r1/attest.log" | tr -d ' ')" = 1 ] || fail "an installed executable was fetched and verified again"
no_leftovers "$tmp/h1" none "fresh install"

# --- a tampered asset is refused, leaving nothing behind.
t="$tmp/t2"
new_tree "$t" 1.2.3
new_release "$tmp/r2" 1.2.3
printf '# tampered\n' >>"$tmp/r2/planwright-1.2.3-$plat"
run_l "$t" "$tmp/h2" "$tmp/r2" --version
[ "$rc" = 69 ] || fail "tampered asset: exit $rc, want the reserved 69"
grep -q 'checksum' "$tmp/err" || fail "tampered asset: stderr names no checksum: $(cat "$tmp/err")"
[ ! -s "$tmp/out" ] || fail "tampered asset: something ran: $(cat "$tmp/out")"
[ ! -e "$tmp/r2/attest.log" ] || fail "tampered asset: verification went on past the checksum"
no_leftovers "$tmp/h2" 1.2.3 "tampered asset"

# --- a wrong checksum is refused, and a checksum served beside the asset is
# never consulted, even when it matches.
t="$tmp/t3"
new_tree "$t" 1.2.3
new_release "$tmp/r3" 1.2.3
sed "s/^[0-9a-f]\{64\}/$(printf '%064d' 0)/" "$tmp/r3/release.sha256" >"$tmp/r3/pin.new"
mv "$tmp/r3/pin.new" "$tmp/r3/release.sha256"
printf '%s  planwright-1.2.3-%s\n' "$(sha "$tmp/r3/planwright-1.2.3-$plat")" "$plat" >"$tmp/r3/SHA256SUMS"
run_l "$t" "$tmp/h3" "$tmp/r3" --version
[ "$rc" = 69 ] || fail "wrong checksum: exit $rc, want 69"
grep -q 'checksum' "$tmp/err" || fail "wrong checksum: stderr names no checksum"
no_leftovers "$tmp/h3" 1.2.3 "wrong checksum"

# --- a failed attestation is refused.
t="$tmp/t4"
new_tree "$t" 1.2.3
new_release "$tmp/r4" 1.2.3
: >"$tmp/r4/attest-fail"
run_l "$t" "$tmp/h4" "$tmp/r4" --version
[ "$rc" = 69 ] || fail "failed attestation: exit $rc, want 69"
grep -q 'attestation' "$tmp/err" || fail "failed attestation: stderr names no attestation"
no_leftovers "$tmp/h4" 1.2.3 "failed attestation"

# --- a missing asset is refused.
t="$tmp/t5"
new_tree "$t" 1.2.3
new_release "$tmp/r5" 1.2.3
rm "$tmp/r5/planwright-1.2.3-$plat"
run_l "$t" "$tmp/h5" "$tmp/r5" --version
[ "$rc" = 69 ] || fail "missing asset: exit $rc, want 69"
no_leftovers "$tmp/h5" 1.2.3 "missing asset"

# --- a manifest version the pin does not cover is refused before any fetch.
t="$tmp/t6"
new_tree "$t" 2.0.0
new_release "$tmp/r6" 1.2.3
run_l "$t" "$tmp/h6" "$tmp/r6" --version
[ "$rc" = 69 ] || fail "unpinned version: exit $rc, want 69"
grep -q '2.0.0' "$tmp/err" || fail "unpinned version: stderr does not name the version"
no_leftovers "$tmp/h6" 2.0.0 "unpinned version"

# --- the committed pin is read when no fixture release is given, and its
# `version none` (no release pinned yet) fails closed.
t="$tmp/t6b"
new_tree "$t" 1.2.3
rc=0
PLANWRIGHT_CORE_HOME="$tmp/h6b" "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "committed pin without a release: exit $rc, want 69"
grep -q "the pin names 'none'" "$tmp/err" || fail "committed pin without a release: $(cat "$tmp/err")"
[ ! -e "$tmp/h6b/1.2.3" ] || fail "committed pin without a release: something was installed"

# --- an executable reporting another version fails closed and is not run.
t="$tmp/t7"
new_tree "$t" 1.2.3
new_release "$tmp/r7" 1.2.3 9.0.0
run_l "$t" "$tmp/h7" "$tmp/r7" fixtures
[ "$rc" = 69 ] || fail "version skew at fetch: exit $rc, want 69"
grep -q '9.0.0' "$tmp/err" || fail "version skew at fetch: stderr names no version"
grep -q 'remove' "$tmp/err" && fail "version skew at fetch: the hint names a removal, but nothing was installed: $(cat "$tmp/err")"
no_leftovers "$tmp/h7" 1.2.3 "version skew at fetch"
# ...and an installed executable replaced by another version's, its record
# rewritten to name it, is refused against the pin, never by a version check.
new_release "$tmp/r7b" 1.2.3
run_l "$t" "$tmp/h7b" "$tmp/r7b" --version
[ "$rc" = 0 ] || fail "replaced install setup: exit $rc"
cat >"$tmp/h7b/1.2.3/$plat/planwright" <<'EOF'
#!/bin/sh
case ${1-} in --version) printf '%s\n' "planwright 1.2.2" ;; *) printf '%s\n' "SKEWED RAN" ;; esac
EOF
# Its record names it, so only the record's comparison with the pin refuses it.
sha "$tmp/h7b/1.2.3/$plat/planwright" >"$tmp/h7b/1.2.3/$plat/planwright.sha256"
run_l "$t" "$tmp/h7b" "$tmp/r7b" fixtures
[ "$rc" = 69 ] || fail "replaced install: exit $rc, want 69"
grep -q 'SKEWED RAN' "$tmp/out" && fail "replaced install: the replacement ran"
grep -q 'is not the asset' "$tmp/err" || fail "replaced install: not refused against the pin: $(cat "$tmp/err")"
grep -q "remove $tmp/h7b/1.2.3" "$tmp/err" || fail "replaced install: no removal hint: $(cat "$tmp/err")"

# --- an installed executable is held to the pin on every call: one fetched
# from another release of the same version is refused, unrun...
t="$tmp/t7c"
new_tree "$t" 1.2.3
new_release "$tmp/r7c" 1.2.3
new_release "$tmp/r7c-other" 1.2.3
printf '# another build\n' >>"$tmp/r7c-other/planwright-1.2.3-$plat"
new_release_pin "$tmp/r7c-other" 1.2.3
run_l "$t" "$tmp/h7c" "$tmp/r7c-other" --version
[ "$rc" = 0 ] || fail "other release setup: exit $rc: $(cat "$tmp/err")"
run_l "$t" "$tmp/h7c" "$tmp/r7c" fixtures
[ "$rc" = 69 ] || fail "other release: exit $rc, want 69"
[ ! -s "$tmp/out" ] || fail "other release: the executable ran: $(cat "$tmp/out")"
grep -q 'is not the asset' "$tmp/err" || fail "other release: $(cat "$tmp/err")"
# ...and so is a fixture install left in a home a real run later uses.
t="$tmp/t7d"
new_tree "$t" 1.2.3
new_release "$tmp/r7d" 1.2.3
new_release "$tmp/r7d-real" 1.2.3
printf '# the published build\n' >>"$tmp/r7d-real/planwright-1.2.3-$plat"
new_release_pin "$tmp/r7d-real" 1.2.3
cp "$tmp/r7d-real/release.sha256" "$t/core/release.sha256"
run_l "$t" "$tmp/h7d" "$tmp/r7d" --version
[ "$rc" = 0 ] || fail "fixture leftover setup: exit $rc: $(cat "$tmp/err")"
rc=0
PLANWRIGHT_CORE_HOME="$tmp/h7d" "$t/libexec/planwright" fixtures >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "fixture leftover: exit $rc, want 69"
[ ! -s "$tmp/out" ] || fail "fixture leftover: the fixture executable ran: $(cat "$tmp/out")"
grep -q 'is not the asset' "$tmp/err" || fail "fixture leftover: $(cat "$tmp/err")"

# --- a successful install removes superseded versions.
t="$tmp/t8"
new_tree "$t" 1.2.3
new_release "$tmp/r8" 1.2.3
mkdir -p "$tmp/h8/1.2.2/$plat" "$tmp/h8/0.9.0/$plat" "$tmp/h8/1.10.0/$plat" "$tmp/h8/2.0.0/$plat"
: >"$tmp/h8/1.2.2/$plat/planwright"
run_l "$t" "$tmp/h8" "$tmp/r8" --version
[ "$rc" = 0 ] || fail "superseded: exit $rc"
[ ! -e "$tmp/h8/1.2.2" ] && [ ! -e "$tmp/h8/0.9.0" ] || fail "superseded versions were kept"
# ...but a newer one, another plugin install's, stays, compared numerically
# (1.10.0 is newer than 1.2.3).
[ -d "$tmp/h8/1.10.0" ] && [ -d "$tmp/h8/2.0.0" ] || fail "a newer version was pruned"
# ...and a prerelease of the release installed goes too, while a prerelease
# installed beside another of the same release, or a newer one, stays.
t="$tmp/t8p"
new_tree "$t" 1.2.3
new_release "$tmp/r8p" 1.2.3
mkdir -p "$tmp/h8p/1.2.3-rc.1/$plat" "$tmp/h8p/1.2.4-rc.1/$plat"
run_l "$t" "$tmp/h8p" "$tmp/r8p" --version
[ "$rc" = 0 ] || fail "superseded prerelease: exit $rc"
[ ! -e "$tmp/h8p/1.2.3-rc.1" ] || fail "a prerelease of the installed release was kept"
[ -d "$tmp/h8p/1.2.4-rc.1" ] || fail "a newer prerelease was pruned"
t="$tmp/t8q"
new_tree "$t" 1.2.3-rc.2
new_release "$tmp/r8q" 1.2.3-rc.2
mkdir -p "$tmp/h8q/1.2.3-rc.1/$plat"
run_l "$t" "$tmp/h8q" "$tmp/r8q" --version
[ "$rc" = 0 ] || fail "prerelease beside a prerelease: exit $rc: $(cat "$tmp/err")"
[ -d "$tmp/h8q/1.2.3-rc.1" ] || fail "a prerelease was pruned by another prerelease of its release"

# --- two concurrent first uses serialize: one fetch, both run. The slow
# verifier holds the first fetch inside the lock while the second arrives.
t="$tmp/t9"
new_tree "$t" 1.2.3
new_release "$tmp/r9" 1.2.3
: >"$tmp/r9/attest-slow"
for i in 1 2; do
  (
    PLANWRIGHT_CORE_HOME="$tmp/h9" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r9" \
      "$t/libexec/planwright" --version >"$tmp/c$i.out" 2>"$tmp/c$i.err"
    echo $? >"$tmp/c$i.rc"
  ) &
done
wait
for i in 1 2; do
  [ "$(cat "$tmp/c$i.rc")" = 0 ] || fail "concurrent use $i: exit $(cat "$tmp/c$i.rc"): $(cat "$tmp/c$i.err")"
  [ "$(cat "$tmp/c$i.out")" = "planwright 1.2.3" ] || fail "concurrent use $i printed $(cat "$tmp/c$i.out")"
done
[ "$(wc -l <"$tmp/r9/attest.log" | tr -d ' ')" = 1 ] || fail "concurrent first uses fetched more than once"

# --- no hasher on PATH fails closed rather than skipping verification.
nohash=$(path_without "$tmp/nohash-bin" sha256sum shasum 'shasum5*' openssl) || fail "cannot build a PATH without hashers"
t="$tmp/t10"
new_tree "$t" 1.2.3
new_release "$tmp/r10" 1.2.3
rc=0
PATH=$nohash PLANWRIGHT_CORE_HOME="$tmp/h10" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r10" \
  "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "no hasher: exit $rc, want 69: $(cat "$tmp/err")"
grep -q 'sha256' "$tmp/err" || fail "no hasher: stderr names no hasher"
no_leftovers "$tmp/h10" 1.2.3 "no hasher"

# --- with no fixture release, the launcher fetches with `gh release
# download` and verifies with `gh attestation verify`, against the tree's own
# committed pin. A fake gh logs its arguments, serves FAKE_GH_SRC, and fails
# the step FAKE_GH_FAIL names.
fakegh="$tmp/fakegh"
mkdir -p "$fakegh"
cat >"$fakegh/gh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_GH_LOG"
case "$1 $2" in
  "release download")
    [ "${FAKE_GH_FAIL-}" != download ] || { echo "HTTP 404: Not Found" >&2; exit 1; }
    if [ "${FAKE_GH_FAIL-}" = hang ]; then
      [ -z "${PW_TEST_PIDFILE-}" ] || printf '%s\n' "$$" >"$PW_TEST_PIDFILE"
      exec sleep 30
    fi
    [ "${FAKE_GH_FAIL-}" != stubborn ] || {
      trap '' TERM
      exec sleep 30
    }
    [ "${FAKE_GH_FAIL-}" != escape ] || { printf '\033]0;owned\007HTTP 500\033[2J\302\2332J\n' >&2; exit 1; }
    dir=''
    while [ $# -gt 0 ]; do
      case $1 in --dir) dir=$2; shift ;; esac
      shift
    done
    cp "$FAKE_GH_SRC"/planwright-* "$dir/"
    [ "${FAKE_GH_FAIL-}" != nobundle ] || rm -f "$dir"/*.sigstore.json
    ;;
  "attestation verify")
    [ "${FAKE_GH_FAIL-}" != attest ] || { echo "verification failed" >&2; exit 1; }
    [ "${FAKE_GH_FAIL-}" != slowattest ] || sleep 2
    ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$fakegh/gh"
# gh_case <name> [<FAKE_GH_FAIL>]: a tree pinning the release the fake serves.
gh_case() {
  t="$tmp/g-$1"
  new_tree "$t" 1.2.3
  new_release "$tmp/gr-$1" 1.2.3
  cp "$tmp/gr-$1/release.sha256" "$t/core/release.sha256"
  : >"$tmp/g-$1.log"
  rc=0
  PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g-$1.log" FAKE_GH_SRC="$tmp/gr-$1" FAKE_GH_FAIL="${2-}" \
    PLANWRIGHT_CORE_HOME="$tmp/gh-$1" "$t/libexec/planwright" fixtures >"$tmp/out" 2>"$tmp/err" || rc=$?
}
gh_case ok
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "fixtures ran" ] || fail "gh fetch: exit $rc: $(cat "$tmp/err")"
grep -qx "release download v1.2.3 --repo example/planwright --dir $tmp/gh-ok/.fetch.[A-Za-z0-9]* --pattern planwright-1.2.3-$plat --pattern planwright-1.2.3.sigstore.json" "$tmp/g-ok.log" \
  || fail "gh fetch: unexpected download call: $(cat "$tmp/g-ok.log")"
grep -qx "attestation verify $tmp/gh-ok/.fetch.[A-Za-z0-9]*/planwright-1.2.3-$plat --bundle $tmp/gh-ok/.fetch.[A-Za-z0-9]*/planwright-1.2.3.sigstore.json --repo example/planwright --cert-identity https://github.com/example/planwright/.github/workflows/release-assets.yml@refs/tags/v1.2.3 --source-ref refs/tags/v1.2.3 --deny-self-hosted-runners" "$tmp/g-ok.log" \
  || fail "gh fetch: unexpected attestation call: $(cat "$tmp/g-ok.log")"
gh_case download download
[ "$rc" = 69 ] || fail "gh download failure: exit $rc, want 69"
grep -q 'HTTP 404' "$tmp/err" || fail "gh download failure: stderr does not carry gh's reason: $(cat "$tmp/err")"
no_leftovers "$tmp/gh-download" 1.2.3 "gh download failure"
# A failing gh's output reaches the terminal stripped of control bytes.
gh_case escape escape
[ "$rc" = 69 ] || fail "gh escape output: exit $rc, want 69"
grep -q 'HTTP 500' "$tmp/err" || fail "gh escape output: gh's reason is gone: $(cat "$tmp/err")"
if LC_ALL=C grep -q "$(printf '\033')" "$tmp/err"; then fail "gh escape output: a control byte reached stderr"; fi
if LC_ALL=C grep -q "$(printf '\302\233')" "$tmp/err"; then fail "gh escape output: a UTF-8 C1 control (CSI) reached stderr"; fi
gh_case attest attest
[ "$rc" = 69 ] || fail "gh attestation failure: exit $rc, want 69"
grep -q 'attestation' "$tmp/err" || fail "gh attestation failure: stderr names no attestation"
[ ! -s "$tmp/out" ] || fail "gh attestation failure: something ran: $(cat "$tmp/out")"
no_leftovers "$tmp/gh-attest" 1.2.3 "gh attestation failure"
# ...and with no gh on PATH at all, it refuses naming gh.
nogh=$(path_without "$tmp/nogh-bin" gh) || fail "cannot build a PATH without gh"
t="$tmp/g-nogh"
new_tree "$t" 1.2.3
new_release "$tmp/gr-nogh" 1.2.3
cp "$tmp/gr-nogh/release.sha256" "$t/core/release.sha256"
rc=0
PATH=$nogh PLANWRIGHT_CORE_HOME="$tmp/gh-nogh" "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "no gh: exit $rc, want 69"
grep -q 'gh is needed' "$tmp/err" || fail "no gh: stderr does not name gh: $(cat "$tmp/err")"
no_leftovers "$tmp/gh-nogh" 1.2.3 "no gh"

# --- the data home: CLAUDE_PLUGIN_DATA when set, else derived from a
# marketplace install's cache path, so the Bash tool (which carries no
# CLAUDE_PLUGIN_DATA) and a hook resolve the same home.
t="$tmp/t11"
new_tree "$t" 1.2.3
new_release "$tmp/r11" 1.2.3
rc=0
CLAUDE_PLUGIN_DATA="$tmp/pd" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r11" \
  "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ -x "$tmp/pd/core/1.2.3/$plat/planwright" ] \
  || fail "CLAUDE_PLUGIN_DATA home: exit $rc, $(cat "$tmp/err")"
t="$tmp/claude/plugins/cache/mkt/planwright/1.2.3"
new_tree "$t" 1.2.3
rc=0
PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r11" "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ -x "$tmp/claude/plugins/data/planwright-mkt/core/1.2.3/$plat/planwright" ] \
  || fail "derived marketplace home: exit $rc, $(cat "$tmp/err")"

# --- a writer-mode install carries the launcher and the pin, its manifest at
# the namespace root, and its home under the writer's namespace.
cd "$REPO_ROOT" || fail "cannot enter the repository"
CLAUDE_DIR="$tmp/wclaude" /bin/sh scripts/install.sh >"$tmp/out" 2>"$tmp/err" \
  || fail "writer install failed: $(cat "$tmp/err")"
v=$(sed -n 's/^  "version":[[:space:]]*"\([^"]*\)".*/\1/p' "$REPO_ROOT/.claude-plugin/plugin.json")
cmp -s "$tmp/wclaude/planwright/core/release.sha256" "$REPO_ROOT/core/release.sha256" \
  || fail "writer install: the pin was not installed"
new_release "$tmp/rw" "$v"
rc=0
CLAUDE_DIR="$tmp/wclaude" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/rw" \
  "$tmp/wclaude/planwright/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "planwright $v" ] \
  && [ -x "$tmp/wclaude/planwright/planwright/core/$v/$plat/planwright" ] \
  || fail "writer install: the launcher did not fetch and run ($rc): $(cat "$tmp/err")"
[ ! -e "$tmp/wclaude/planwright/bin" ] || fail "writer install: a fresh install created bin/"

# --- an install from before the launcher left bin/ keeps working by that
# path: a re-install replaces its stale bin/planwright with the current one.
mkdir -p "$tmp/wclaude/planwright/bin" || fail "cannot stage the old bin/"
printf '#!/bin/sh\necho stale launcher\n' >"$tmp/wclaude/planwright/bin/planwright"
chmod +x "$tmp/wclaude/planwright/bin/planwright"
CLAUDE_DIR="$tmp/wclaude" /bin/sh scripts/install.sh >"$tmp/out" 2>"$tmp/err" \
  || fail "writer re-install failed: $(cat "$tmp/err")"
cmp -s "$tmp/wclaude/planwright/bin/planwright" "$L" \
  || fail "writer re-install: the old bin/planwright was not refreshed"
rc=0
CLAUDE_DIR="$tmp/wclaude" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/rw" \
  "$tmp/wclaude/planwright/bin/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "planwright $v" ] \
  || fail "writer re-install: the old bin/planwright path did not run ($rc): $(cat "$tmp/err")"

# --- macOS: a quarantined asset still runs once verified.
if [ "$os" = darwin ] && command -v xattr >/dev/null 2>&1; then
  t="$tmp/t12"
  new_tree "$t" 1.2.3
  new_release "$tmp/r12" 1.2.3
  xattr -w com.apple.quarantine '0081;00000000;planwright-test;' "$tmp/r12/planwright-1.2.3-$plat"
  run_l "$t" "$tmp/h12" "$tmp/r12" --version
  [ "$rc" = 0 ] || fail "quarantined asset: exit $rc: $(cat "$tmp/err")"
  if xattr "$tmp/h12/1.2.3/$plat/planwright" | grep -q com.apple.quarantine; then
    fail "quarantined asset: the installed executable kept its quarantine attribute"
  fi
fi

# --- the fixture release without its test-only opt-in is refused before
# anything is fetched or verified, and with it a notice says so.
t="$tmp/t13"
new_tree "$t" 1.2.3
new_release "$tmp/r13" 1.2.3
rc=0
(
  unset PLANWRIGHT_CORE_FIXTURE_OPT_IN
  PLANWRIGHT_CORE_HOME="$tmp/h13" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r13" \
    "$t/libexec/planwright" --version
) >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "fixture without opt-in: exit $rc, want 69"
grep -q 'PLANWRIGHT_CORE_FIXTURE_OPT_IN' "$tmp/err" || fail "fixture without opt-in: stderr names no opt-in: $(cat "$tmp/err")"
[ ! -e "$tmp/r13/attest.log" ] || fail "fixture without opt-in: the fixture was used"
no_leftovers "$tmp/h13" 1.2.3 "fixture without opt-in"
rc=0
PLANWRIGHT_CORE_HOME="$tmp/h13" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r13" PLANWRIGHT_CORE_FIXTURE_OPT_IN=yes \
  "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "fixture with a wrong opt-in value: exit $rc, want 69"
run_l "$t" "$tmp/h13" "$tmp/r13" --version
[ "$rc" = 0 ] || fail "fixture with opt-in: exit $rc: $(cat "$tmp/err")"
grep -q "test-only fixture release $tmp/r13" "$tmp/err" || fail "fixture with opt-in: no notice on stderr: $(cat "$tmp/err")"

# --- an installed executable altered after its install is refused, unrun.
t="$tmp/t14"
new_tree "$t" 1.2.3
new_release "$tmp/r14" 1.2.3
run_l "$t" "$tmp/h14" "$tmp/r14" --version
[ "$rc" = 0 ] || fail "altered install setup: exit $rc"
printf 'echo ALTERED RAN\n' >>"$tmp/h14/1.2.3/$plat/planwright"
run_l "$t" "$tmp/h14" "$tmp/r14" fixtures
[ "$rc" = 69 ] || fail "altered install: exit $rc, want 69"
grep -q 'ALTERED RAN' "$tmp/out" && fail "altered install: the altered executable ran"
grep -q 'checksum' "$tmp/err" || fail "altered install: stderr names no checksum: $(cat "$tmp/err")"
# ...and one with no record is fetched again.
t="$tmp/t14b"
new_tree "$t" 1.2.3
new_release "$tmp/r14b" 1.2.3
run_l "$t" "$tmp/h14b" "$tmp/r14b" --version
rm "$tmp/h14b/1.2.3/$plat/planwright.sha256"
run_l "$t" "$tmp/h14b" "$tmp/r14b" fixtures
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "fixtures ran" ] || fail "no stored hash: exit $rc: $(cat "$tmp/err")"
[ "$(wc -l <"$tmp/r14b/attest.log" | tr -d ' ')" = 2 ] || fail "no stored hash: the executable was not fetched again"

# --- an executable removed between its checks and the exec (a concurrent
# prune) is refused rather than exec'd as a missing file: the hasher stub
# hashes it, then removes it.
t="$tmp/t15"
new_tree "$t" 1.2.3
new_release "$tmp/r15" 1.2.3
run_l "$t" "$tmp/h15" "$tmp/r15" --version
touch -t "$future" "$tmp/h15/1.2.3/$plat/planwright"
mkdir -p "$tmp/vanishhash"
# shellcheck disable=SC2016 # the stub's own text
printf '#!/bin/sh\nPATH=$PW_TEST_REALPATH\nif command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi || exit 1\nrm -f "$PW_TEST_EXE"\n' \
  >"$tmp/vanishhash/sha256sum"
chmod +x "$tmp/vanishhash/sha256sum"
rc=0
PATH="$tmp/vanishhash:$PATH" PW_TEST_REALPATH=$real_path PW_TEST_EXE="$tmp/h15/1.2.3/$plat/planwright" \
  PLANWRIGHT_CORE_HOME="$tmp/h15" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r15" \
  "$t/libexec/planwright" fixtures >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "vanished executable: exit $rc, want 69: $(cat "$tmp/err")"
grep -q 'was removed while starting' "$tmp/err" || fail "vanished executable: stderr does not say it was removed: $(cat "$tmp/err")"

# --- a later call runs the executable once and, while it is unchanged since
# its install (no newer modification time, the same size), does not hash it
# again; a newer modification time brings the hash back.
t="$tmp/t15b"
new_tree "$t" 1.2.3
new_release "$tmp/r15b" 1.2.3
mkdir -p "$tmp/counthash"
# shellcheck disable=SC2016 # the stub's own text
printf '#!/bin/sh\nprintf x >>"$PW_TEST_HASHES"\nPATH=$PW_TEST_REALPATH\nif command -v sha256sum >/dev/null 2>&1; then exec sha256sum; fi\nexec shasum -a 256\n' \
  >"$tmp/counthash/sha256sum"
chmod +x "$tmp/counthash/sha256sum"
# count_run <args...>: run the launcher on h15b through the counting hasher.
count_run() {
  : >"$tmp/t15b.hashes"
  : >"$tmp/t15b.calls"
  rc=0
  PATH="$tmp/counthash:$PATH" PW_TEST_REALPATH=$real_path PW_TEST_HASHES="$tmp/t15b.hashes" \
    PW_TEST_CALLS="$tmp/t15b.calls" PLANWRIGHT_CORE_HOME="$tmp/h15b" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r15b" \
    "$t/libexec/planwright" "$@" >"$tmp/out" 2>"$tmp/err" || rc=$?
}
count_run --version
[ "$rc" = 0 ] || fail "unchanged executable setup: exit $rc: $(cat "$tmp/err")"
count_run fixtures
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "fixtures ran" ] || fail "unchanged executable: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/t15b.hashes" ] || fail "an unchanged executable was hashed again"
[ "$(cat "$tmp/t15b.calls")" = fixtures ] || fail "a call ran the executable other than once: $(cat "$tmp/t15b.calls")"
touch -t "$future" "$tmp/h15b/1.2.3/$plat/planwright"
count_run fixtures
[ "$rc" = 0 ] || fail "touched executable: exit $rc: $(cat "$tmp/err")"
[ -s "$tmp/t15b.hashes" ] || fail "an executable modified after its install was not hashed again"
# A changed size brings the hash back even with the modification time put back.
count_run fixtures
printf '#\n' >>"$tmp/h15b/1.2.3/$plat/planwright"
touch -r "$tmp/h15b/1.2.3/$plat/planwright.sha256" "$tmp/h15b/1.2.3/$plat/planwright"
count_run fixtures
[ "$rc" = 69 ] || fail "resized executable: exit $rc, want 69: $(cat "$tmp/err")"
[ -s "$tmp/t15b.hashes" ] || fail "an executable whose size changed was not hashed again"

# --- the executable gets the caller's LC_ALL and CDPATH back, set or unset.
t="$tmp/t16"
new_tree "$t" 1.2.3
new_release "$tmp/r16" 1.2.3
run_l "$t" "$tmp/h16" "$tmp/r16" --version
rc=0
(
  unset LC_ALL CDPATH
  PLANWRIGHT_CORE_HOME="$tmp/h16" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r16" "$t/libexec/planwright" env
) >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "LC_ALL=<unset> CDPATH=<unset>" ] \
  || fail "caller env unset: exit $rc, got $(cat "$tmp/out")"
rc=0
LC_ALL=en_US.UTF-8 CDPATH=/nowhere PLANWRIGHT_CORE_HOME="$tmp/h16" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r16" \
  "$t/libexec/planwright" env >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "LC_ALL=en_US.UTF-8 CDPATH=/nowhere" ] \
  || fail "caller env set: exit $rc, got $(cat "$tmp/out")"

# --- error paths keep the reserved code and name their cause: a missing
# lock library...
t="$tmp/t17"
new_tree "$t" 1.2.3
new_release "$tmp/r17" 1.2.3
rm "$t/scripts/lock-lib.sh"
run_l "$t" "$tmp/h17" "$tmp/r17" --version
[ "$rc" = 69 ] || fail "missing lock library: exit $rc, want 69"
grep -q 'lock-lib.sh' "$tmp/err" || fail "missing lock library: stderr names no library: $(cat "$tmp/err")"
# ...a live holder (1) and a lock error (2), told apart...
for code in 1 2; do
  t="$tmp/t18-$code"
  new_tree "$t" 1.2.3
  new_release "$tmp/r18-$code" 1.2.3
  printf 'pw_lock_acquire() { return %s; }\npw_lock_release() { :; }\npw_lock_release_all() { :; }\n' "$code" \
    >"$t/scripts/lock-lib.sh"
  PLANWRIGHT_CORE_FIXTURE_BOUND=1 run_l "$t" "$tmp/h18-$code" "$tmp/r18-$code" --version
  [ "$rc" = 69 ] || fail "lock code $code: exit $rc, want 69"
  cp "$tmp/err" "$tmp/err18-$code"
done
grep -q 'another fetch holds' "$tmp/err18-1" || fail "lock busy: $(cat "$tmp/err18-1")"
grep -q 'another fetch holds' "$tmp/err18-2" && fail "lock error read as a live holder: $(cat "$tmp/err18-2")"
grep -q 'cannot take' "$tmp/err18-2" || fail "lock error: $(cat "$tmp/err18-2")"
# ...and a pin naming the asset twice, even with the same sum.
t="$tmp/t19"
new_tree "$t" 1.2.3
new_release "$tmp/r19" 1.2.3
grep "planwright-1.2.3-$plat" "$tmp/r19/release.sha256" >"$tmp/r19/dup"
cat "$tmp/r19/dup" >>"$tmp/r19/release.sha256"
run_l "$t" "$tmp/h19" "$tmp/r19" --version
[ "$rc" = 69 ] || fail "duplicate pin line: exit $rc, want 69"
grep -q 'more than one' "$tmp/err" || fail "duplicate pin line: $(cat "$tmp/err")"
no_leftovers "$tmp/h19" 1.2.3 "duplicate pin line"

# --- a hasher that fails, or prints no SHA-256, is refused as such rather
# than read as a checksum mismatch.
for mode in fail junk; do
  fh="$tmp/fakehash-$mode"
  mkdir -p "$fh"
  if [ "$mode" = fail ]; then
    printf '#!/bin/sh\necho "sha256sum: read error" >&2\nexit 1\n' >"$fh/sha256sum"
  else
    # shellcheck disable=SC2016 # the stub's own $1
    printf '#!/bin/sh\necho "abc  $1"\n' >"$fh/sha256sum"
  fi
  chmod +x "$fh/sha256sum"
  t="$tmp/t20-$mode"
  new_tree "$t" 1.2.3
  new_release "$tmp/r20-$mode" 1.2.3
  rc=0
  PATH="$fh:$PATH" PLANWRIGHT_CORE_HOME="$tmp/h20-$mode" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r20-$mode" \
    "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 69 ] || fail "hasher $mode: exit $rc, want 69"
  grep -q 'does not match' "$tmp/err" && fail "hasher $mode: read as a mismatch: $(cat "$tmp/err")"
  if [ "$mode" = fail ]; then
    grep -q 'sha256sum failed on' "$tmp/err" || fail "hasher fail: stderr does not say it failed: $(cat "$tmp/err")"
  else
    grep -q 'sha256sum printed no SHA-256' "$tmp/err" || fail "hasher junk: stderr does not say so: $(cat "$tmp/err")"
  fi
  no_leftovers "$tmp/h20-$mode" 1.2.3 "hasher $mode"
done

# --- with only openssl to hash, a fetch still verifies and runs.
if command -v openssl >/dev/null 2>&1; then
  onlyssl=$(path_without "$tmp/onlyssl-bin" sha256sum shasum 'shasum5*') || fail "cannot build an openssl-only PATH"
  t="$tmp/t21"
  new_tree "$t" 1.2.3
  new_release "$tmp/r21" 1.2.3
  rc=0
  PATH=$onlyssl PLANWRIGHT_CORE_HOME="$tmp/h21" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r21" \
    "$t/libexec/planwright" fixtures >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "fixtures ran" ] || fail "openssl only: exit $rc: $(cat "$tmp/err")"
fi

# --- the data home is private to its owner.
[ -n "$(find "$tmp/h1" -maxdepth 0 -type d -perm 700)" ] || fail "the data home is not private: $(ls -ld "$tmp/h1")"

# --- the data home sources rank PLANWRIGHT_CORE_HOME, then
# CLAUDE_PLUGIN_DATA, then the marketplace path.
t="$tmp/claude2/plugins/cache/mkt/planwright/1.2.3"
new_tree "$t" 1.2.3
new_release "$tmp/r22" 1.2.3
rc=0
PLANWRIGHT_CORE_HOME="$tmp/h22" CLAUDE_PLUGIN_DATA="$tmp/pd22" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r22" \
  "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ -x "$tmp/h22/1.2.3/$plat/planwright" ] && [ ! -e "$tmp/pd22" ] \
  || fail "PLANWRIGHT_CORE_HOME does not win: exit $rc"
rc=0
CLAUDE_PLUGIN_DATA="$tmp/pd22" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r22" \
  "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ -x "$tmp/pd22/core/1.2.3/$plat/planwright" ] && [ ! -e "$tmp/claude2/plugins/data" ] \
  || fail "CLAUDE_PLUGIN_DATA does not win over the marketplace path: exit $rc"
# ...and a marketplace name outside [A-Za-z0-9_-] is made safe in the id.
t="$tmp/claude3/plugins/cache/mk.t/planwright/1.2.3"
new_tree "$t" 1.2.3
rc=0
PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r22" "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ -x "$tmp/claude3/plugins/data/planwright-mk-t/core/1.2.3/$plat/planwright" ] \
  || fail "marketplace id not sanitised: exit $rc: $(ls "$tmp/claude3/plugins/data" 2>&1)"

# --- a nested version key ahead of the top-level one is never read as it.
t="$tmp/t23"
new_tree "$t" 1.2.3
cat >"$t/.claude-plugin/plugin.json" <<'EOF'
{
  "author": { "name": "x", "version": "0.0.1" },
  "name": "planwright",
  "version": "1.2.3"
}
EOF
new_release "$tmp/r23" 1.2.3
run_l "$t" "$tmp/h23" "$tmp/r23" --version
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "planwright 1.2.3" ] || fail "nested version key: exit $rc: $(cat "$tmp/err")"

# --- a manifest version or name unusable in a path is refused before any fetch.
for bad in 'version:1.2' 'version:../1.2.3' 'version:1.2.3-' 'name:a/b' 'name:-x'; do
  t="$tmp/t24"
  rm -rf "$t"
  new_tree "$t" 1.2.3
  key=${bad%%:*} val=${bad#*:}
  sed "s|^  \"$key\": \"[^\"]*\"|  \"$key\": \"$val\"|" "$t/.claude-plugin/plugin.json" >"$t/m.json"
  mv "$t/m.json" "$t/.claude-plugin/plugin.json"
  new_release "$tmp/r24" 1.2.3
  run_l "$t" "$tmp/h24" "$tmp/r24" --version
  [ "$rc" = 69 ] || fail "manifest $bad: exit $rc, want 69"
  grep -q "manifest $key" "$tmp/err" || fail "manifest $bad: stderr names no $key: $(cat "$tmp/err")"
  [ ! -e "$tmp/r24/attest.log" ] || fail "manifest $bad: a fetch ran"
done

# --- the manifest repository is cleaned for gh, and refused when it names no
# GitHub repository, before anything is downloaded.
for case_repo in 'git:https://github.com/example/planwright.git' 'other:https://gitlab.com/example/planwright' 'none:'; do
  name=${case_repo%%:*} url=${case_repo#*:}
  t="$tmp/g-repo-$name"
  new_tree "$t" 1.2.3
  if [ -n "$url" ]; then
    sed "s|^  \"repository\": \"[^\"]*\"|  \"repository\": \"$url\"|" "$t/.claude-plugin/plugin.json" >"$t/m.json"
  else
    grep -v '"repository"' "$t/.claude-plugin/plugin.json" | sed 's|"version": "0.0.1" },|"version": "0.0.1" }|' >"$t/m.json"
  fi
  mv "$t/m.json" "$t/.claude-plugin/plugin.json"
  new_release "$tmp/gr-repo-$name" 1.2.3
  cp "$tmp/gr-repo-$name/release.sha256" "$t/core/release.sha256"
  : >"$tmp/g-repo-$name.log"
  rc=0
  PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/g-repo-$name.log" FAKE_GH_SRC="$tmp/gr-repo-$name" \
    PLANWRIGHT_CORE_HOME="$tmp/gh-repo-$name" "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
  if [ "$name" = git ]; then
    [ "$rc" = 0 ] || fail "repository with .git: exit $rc: $(cat "$tmp/err")"
    grep -q -- '--repo example/planwright --dir' "$tmp/g-repo-$name.log" || fail "repository with .git: $(cat "$tmp/g-repo-$name.log")"
  else
    [ "$rc" = 69 ] || fail "repository $name: exit $rc, want 69"
    grep -q 'GitHub repository' "$tmp/err" || fail "repository $name: $(cat "$tmp/err")"
    [ ! -s "$tmp/g-repo-$name.log" ] || fail "repository $name: gh was called: $(cat "$tmp/g-repo-$name.log")"
  fi
done

# --- an executable whose --version itself fails is refused.
t="$tmp/t25"
new_tree "$t" 1.2.3
new_release "$tmp/r25" 1.2.3
printf '#!/bin/sh\necho "planwright 1.2.3"\nexit 1\n' >"$tmp/r25/planwright-1.2.3-$plat"
{
  printf 'version 1.2.3\n'
  printf '%s  planwright-1.2.3-%s\n' "$(sha "$tmp/r25/planwright-1.2.3-$plat")" "$plat"
} >"$tmp/r25/release.sha256"
run_l "$t" "$tmp/h25" "$tmp/r25" --version
[ "$rc" = 69 ] || fail "failing --version: exit $rc, want 69"
grep -q 'failed to report its version' "$tmp/err" || fail "failing --version: $(cat "$tmp/err")"
no_leftovers "$tmp/h25" 1.2.3 "failing --version"

# --- the executable is told its own tree's root, whatever the caller set.
t="$tmp/t42"
new_tree "$t" 1.2.3
new_release "$tmp/r42" 1.2.3
PLANWRIGHT_ROOT=/elsewhere run_l "$t" "$tmp/h42" "$tmp/r42" root
[ "$rc" = 0 ] || fail "root: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = "$(cd "$t" && pwd -P)" ] || fail "root: the executable was told '$(cat "$tmp/out")'"

# --- the executable's exit status and arguments come back unchanged, its
# failure never read as the launcher's own.
t="$tmp/t43"
new_tree "$t" 1.2.3
new_release "$tmp/r43" 1.2.3
run_l "$t" "$tmp/h43" "$tmp/r43" status 'a b' c
[ "$rc" = 3 ] || fail "exit status: exit $rc, want the executable's 3: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = "status: [status] [a b] [c]" ] || fail "exit status: the executable was given '$(cat "$tmp/out")'"

# --- an empty LC_ALL comes back empty, not unset.
rc=0
LC_ALL='' PLANWRIGHT_CORE_HOME="$tmp/h16" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r16" \
  "$tmp/t16/libexec/planwright" env >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "LC_ALL= CDPATH=<unset>" ] || fail "empty LC_ALL: got $(cat "$tmp/out")"

# --- a relative call resolves its own tree whatever the caller's CDPATH.
mkdir -p "$tmp/decoy/libexec"
rc=0
(
  cd "$tmp/t16" || exit 99
  CDPATH="$tmp/decoy" PLANWRIGHT_CORE_HOME="$tmp/h16" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r16" \
    libexec/planwright --version
) >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "planwright 1.2.3" ] || fail "relative call under CDPATH: exit $rc: $(cat "$tmp/err")"

# --- a killed fetch's directory is cleared by the next fetch, and only
# version directories older than this one are pruned, even by name.
t="$tmp/t26"
new_tree "$t" 1.2.3
new_release "$tmp/r26" 1.2.3
mkdir -p "$tmp/h26/.fetch.abcdef" "$tmp/h26/0" "$tmp/h26/1.0" "$tmp/h26/notes"
run_l "$t" "$tmp/h26" "$tmp/r26" --version
[ "$rc" = 0 ] || fail "leftover fetch: exit $rc: $(cat "$tmp/err")"
[ ! -e "$tmp/h26/.fetch.abcdef" ] || fail "a killed fetch's directory was left"
[ -d "$tmp/h26/0" ] && [ -d "$tmp/h26/1.0" ] && [ -d "$tmp/h26/notes" ] || fail "a directory that names no version was pruned"
# ...and a refused fetch prunes nothing.
t="$tmp/t27"
new_tree "$t" 1.2.3
new_release "$tmp/r27" 1.2.3
printf '# tampered\n' >>"$tmp/r27/planwright-1.2.3-$plat"
mkdir -p "$tmp/h27/1.2.2/$plat"
run_l "$t" "$tmp/h27" "$tmp/r27" --version
[ "$rc" = 69 ] && [ -d "$tmp/h27/1.2.2" ] || fail "a refused fetch pruned an older version (exit $rc)"

# --- a download gh reports as done but missing the bundle is refused.
gh_case nobundle nobundle
[ "$rc" = 69 ] || fail "download without the bundle: exit $rc, want 69"
grep -q 'holds no' "$tmp/err" || fail "download without the bundle: $(cat "$tmp/err")"
no_leftovers "$tmp/gh-nobundle" 1.2.3 "download without the bundle"

# --- with no data home source and HOME unset, it refuses with the reserved
# code and names what to set, rather than the shell's unset-variable error.
t="$tmp/t28"
new_tree "$t" 1.2.3
new_release "$tmp/r28" 1.2.3
rc=0
(
  unset HOME CLAUDE_DIR
  PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r28" "$t/libexec/planwright" --version
) >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "HOME unset: exit $rc, want 69: $(cat "$tmp/err")"
grep -q 'PLANWRIGHT_CORE_HOME' "$tmp/err" || fail "HOME unset: stderr names no remedy: $(cat "$tmp/err")"

# --- an executable a concurrent prune removes while its checksum is checked
# is reported as removed, not as a hasher failure.
t="$tmp/t29"
new_tree "$t" 1.2.3
new_release "$tmp/r29" 1.2.3
run_l "$t" "$tmp/h29" "$tmp/r29" --version
[ "$rc" = 0 ] || fail "prune race setup: exit $rc: $(cat "$tmp/err")"
touch -t "$future" "$tmp/h29/1.2.3/$plat/planwright"
mkdir -p "$tmp/prunehash"
# shellcheck disable=SC2016 # the stub's own text
printf '#!/bin/sh\nrm -f "$PW_TEST_EXE"\nexit 1\n' >"$tmp/prunehash/sha256sum"
chmod +x "$tmp/prunehash/sha256sum"
rc=0
PATH="$tmp/prunehash:$PATH" PW_TEST_EXE="$tmp/h29/1.2.3/$plat/planwright" \
  PLANWRIGHT_CORE_HOME="$tmp/h29" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r29" \
  "$t/libexec/planwright" fixtures >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "prune race: exit $rc, want 69"
grep -q 'was removed while starting' "$tmp/err" || fail "prune race: $(cat "$tmp/err")"

# --- an install whose executable cannot be moved into place leaves no
# stored hash behind.
t="$tmp/t30"
new_tree "$t" 1.2.3
new_release "$tmp/r30" 1.2.3
mkdir -p "$tmp/failmv"
# shellcheck disable=SC2016 # the stub's own text
printf '#!/bin/sh\ncase $2 in */planwright) exit 1 ;; esac\nexec /bin/mv "$@"\n' >"$tmp/failmv/mv"
chmod +x "$tmp/failmv/mv"
rc=0
PATH="$tmp/failmv:$PATH" PLANWRIGHT_CORE_HOME="$tmp/h30" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r30" \
  "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "failed move: exit $rc, want 69"
no_leftovers "$tmp/h30" 1.2.3 "failed move"
# ...and so does one whose record cannot be moved, after the executable was:
# the executable goes in first, so a record never stands beside an
# executable it was not written for.
t="$tmp/t30r"
new_tree "$t" 1.2.3
new_release "$tmp/r30r" 1.2.3
mkdir -p "$tmp/failmvr"
cat >"$tmp/failmvr/mv" <<'EOF'
#!/bin/sh
printf '%s\n' "$2" >>"$MV_LOG"
case $2 in */planwright.sha256) exit 1 ;; esac
exec /bin/mv "$@"
EOF
chmod +x "$tmp/failmvr/mv"
rc=0
MV_LOG="$tmp/t30r.mv" PATH="$tmp/failmvr:$PATH" PLANWRIGHT_CORE_HOME="$tmp/h30r" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r30r" \
  "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "failed record move: exit $rc, want 69"
no_leftovers "$tmp/h30r" 1.2.3 "failed record move"
[ "$(sed -n 1p "$tmp/t30r.mv")" = "$tmp/h30r/1.2.3/$plat/planwright" ] \
  || fail "the record was moved before the executable: $(cat "$tmp/t30r.mv")"

# --- a fetch lock that cannot be released fails the call.
t="$tmp/t31"
new_tree "$t" 1.2.3
new_release "$tmp/r31" 1.2.3
printf 'pw_lock_acquire() { return 0; }\npw_lock_release() { return 1; }\npw_lock_release_all() { :; }\n' \
  >"$t/scripts/lock-lib.sh"
run_l "$t" "$tmp/h31" "$tmp/r31" --version
[ "$rc" = 69 ] || fail "unreleasable lock: exit $rc, want 69"
grep -q 'cannot release' "$tmp/err" || fail "unreleasable lock: $(cat "$tmp/err")"

# --- a busy fetch lock is waited for until a wall-clock deadline, not a
# count of tries that a host sleeping whole seconds stretches to hours.
t="$tmp/t31w"
new_tree "$t" 1.2.3
new_release "$tmp/r31w" 1.2.3
# shellcheck disable=SC2016 # the stub's own text
printf 'pw_lock_acquire() { printf x >>"$PW_TEST_TRIES"; return 1; }\npw_lock_release() { :; }\npw_lock_release_all() { :; }\n' \
  >"$t/scripts/lock-lib.sh"
: >"$tmp/t31w.tries"
start=$(date +%s)
PW_TEST_TRIES="$tmp/t31w.tries" PLANWRIGHT_CORE_FIXTURE_BOUND=2 run_l "$t" "$tmp/h31w" "$tmp/r31w" --version
took=$(($(date +%s) - start))
[ "$rc" = 69 ] || fail "busy lock: exit $rc, want 69"
grep -q 'another fetch holds' "$tmp/err" || fail "busy lock: $(cat "$tmp/err")"
[ "$(wc -c <"$tmp/t31w.tries")" -gt 1 ] || fail "busy lock: the lock was tried only once before the deadline"
[ "$took" -ge 2 ] && [ "$took" -lt 10 ] || fail "busy lock: gave up after ${took}s, want the 2s deadline"

# --- a stalled download, attestation check or version run is stopped at its
# bound, refused with the reserved code, and leaves nothing behind.
bound_case() {
  [ "$rc" = 69 ] || fail "$1: exit $rc, want 69"
  [ "$took" -lt 15 ] || fail "$1: took ${took}s, so the bound did not stop it"
  grep -q "$2" "$tmp/err" || fail "$1: stderr names no $2: $(cat "$tmp/err")"
  grep -q 'timed out after 1s' "$tmp/err" || fail "$1: the refusal does not say it timed out: $(cat "$tmp/err")"
  [ ! -s "$tmp/out" ] || fail "$1: something ran: $(cat "$tmp/out")"
}
t="$tmp/t40"
new_tree "$t" 1.2.3
new_release "$tmp/r40" 1.2.3
: >"$tmp/r40/attest-hang"
start=$(date +%s)
PLANWRIGHT_CORE_FIXTURE_BOUND=1 run_l "$t" "$tmp/h40" "$tmp/r40" fixtures
took=$(($(date +%s) - start))
bound_case "stalled attestation" attestation
no_leftovers "$tmp/h40" 1.2.3 "stalled attestation"
t="$tmp/t41"
new_tree "$t" 1.2.3
new_release "$tmp/r41" 1.2.3
start=$(date +%s)
PW_TEST_VERSION_HANG=1 PLANWRIGHT_CORE_FIXTURE_BOUND=1 run_l "$t" "$tmp/h41" "$tmp/r41" fixtures
took=$(($(date +%s) - start))
bound_case "stalled version run" 'failed to report its version'
no_leftovers "$tmp/h41" 1.2.3 "stalled version run"
start=$(date +%s)
PLANWRIGHT_CORE_FIXTURE_BOUND=1 gh_case hang hang
took=$(($(date +%s) - start))
bound_case "stalled download" download
no_leftovers "$tmp/gh-hang" 1.2.3 "stalled download"
# A download ignoring TERM is killed after the grace.
start=$(date +%s)
PLANWRIGHT_CORE_FIXTURE_BOUND=1 gh_case stubborn stubborn
took=$(($(date +%s) - start))
bound_case "download ignoring TERM" download
no_leftovers "$tmp/gh-stubborn" 1.2.3 "download ignoring TERM"

# --- the bound override applies only beside the test-only opt-in, and only
# as whole seconds: a 2s attestation check outlasts a 1-second override the
# launcher must ignore.
t="$tmp/t-bnum"
new_tree "$t" 1.2.3
new_release "$tmp/r-bnum" 1.2.3
: >"$tmp/r-bnum/attest-slow2"
PLANWRIGHT_CORE_FIXTURE_BOUND=1s run_l "$t" "$tmp/h-bnum" "$tmp/r-bnum" fixtures
[ "$rc" = 0 ] || fail "bound override 1s: not whole seconds, yet it was applied: $(cat "$tmp/err")"
rc=0
(
  unset PLANWRIGHT_CORE_FIXTURE_OPT_IN
  PLANWRIGHT_CORE_FIXTURE_BOUND=1 gh_case slowattest slowattest
  printf '%s\n' "$rc" >"$tmp/bopt.rc"
)
[ "$(cat "$tmp/bopt.rc")" = 0 ] || fail "bound override without the opt-in was applied: $(cat "$tmp/err")"

# --- an interrupted launcher leaves nothing it started behind: neither the
# stalled command (which records its pid) nor a watchdog that could signal
# that pid later. Both bounded steps a first use can stall in are covered.
command -v pgrep >"$tmp/pgrep.path" || fail "interrupted launcher: this suite needs pgrep"
interrupted_case() {
  name=$1
  pidfile="$tmp/$name.pid"
  : >"$tmp/$name.log"
  case $name in
    download)
      t="$tmp/g-int-$name"
      new_tree "$t" 1.2.3
      new_release "$tmp/gr-int-$name" 1.2.3
      cp "$tmp/gr-int-$name/release.sha256" "$t/core/release.sha256"
      PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/$name.log" FAKE_GH_SRC="$tmp/gr-int-$name" FAKE_GH_FAIL=hang \
        PW_TEST_PIDFILE="$pidfile" PLANWRIGHT_CORE_FIXTURE_BOUND=8 \
        PLANWRIGHT_CORE_HOME="$tmp/h-int-$name" "$t/libexec/planwright" fixtures >"$tmp/out" 2>"$tmp/err" &
      ;;
    version)
      t="$tmp/t-int-$name"
      new_tree "$t" 1.2.3
      new_release "$tmp/r-int-$name" 1.2.3
      PW_TEST_VERSION_HANG=1 PW_TEST_PIDFILE="$pidfile" PLANWRIGHT_CORE_FIXTURE_BOUND=8 \
        PLANWRIGHT_CORE_HOME="$tmp/h-int-$name" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r-int-$name" \
        "$t/libexec/planwright" fixtures >"$tmp/out" 2>"$tmp/err" &
      ;;
  esac
  lpid=$!
  i=0
  until [ -s "$pidfile" ] || [ "$i" -ge 100 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  [ -s "$pidfile" ] || fail "interrupted $name: the stalled step never started: $(cat "$tmp/err")"
  kill -0 "$lpid" 2>"$tmp/kill.err" || fail "interrupted $name: the launcher exited before the interrupt: $(cat "$tmp/err")"
  start=$(date +%s)
  kill -TERM "$lpid"
  lrc=0
  wait "$lpid" || lrc=$?
  took=$(($(date +%s) - start))
  [ "$lrc" = 143 ] || fail "interrupted $name: exit $lrc, want 143: $(cat "$tmp/err")"
  [ "$took" -lt 5 ] || fail "interrupted $name: took ${took}s to stop, so the interrupt waited out the step's bound"
  i=0
  while kill -0 "$(cat "$pidfile")" 2>"$tmp/kill.err" && [ "$i" -lt 30 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  if kill -0 "$(cat "$pidfile")" 2>"$tmp/kill.err"; then
    fail "interrupted $name: the stalled step outlived the launcher"
  fi
  # The watchdog ends on its own signal, so give it the same grace.
  i=0
  while pgrep -f "$t/libexec/planwright" >"$tmp/left" && [ "$i" -lt 30 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  if pgrep -f "$t/libexec/planwright" >"$tmp/left"; then
    fail "interrupted $name: a process of the launcher outlived it: $(cat "$tmp/left")"
  fi
}
interrupted_case download
interrupted_case version

# --- a launcher killed outright (KILL, so no cleanup runs) leaves a watchdog
# that signals nothing once its bound passes: the pid it holds is no longer
# the launcher's to stop, and may be reused.
t="$tmp/g-killed"
new_tree "$t" 1.2.3
new_release "$tmp/gr-killed" 1.2.3
cp "$tmp/gr-killed/release.sha256" "$t/core/release.sha256"
pidfile="$tmp/killed.pid"
: >"$tmp/killed.log"
# The 3s bound leaves room to kill the launcher before it, on a slow host
# too; the watchdog's exit (after the bound, plus the grace had it fired)
# is waited for before the stalled pid is judged.
PATH="$fakegh:$PATH" FAKE_GH_LOG="$tmp/killed.log" FAKE_GH_SRC="$tmp/gr-killed" FAKE_GH_FAIL=hang \
  PW_TEST_PIDFILE="$pidfile" PLANWRIGHT_CORE_FIXTURE_BOUND=3 \
  PLANWRIGHT_CORE_HOME="$tmp/h-killed" "$t/libexec/planwright" fixtures >"$tmp/out" 2>"$tmp/err" &
lpid=$!
i=0
until [ -s "$pidfile" ] || [ "$i" -ge 100 ]; do
  sleep 0.1
  i=$((i + 1))
done
[ -s "$pidfile" ] || fail "killed launcher: the stalled download never started: $(cat "$tmp/err")"
kill -KILL "$lpid"
wait "$lpid" 2>"$tmp/kill.err"
i=0
while pgrep -f "$t/libexec/planwright" >"$tmp/left" && [ "$i" -lt 100 ]; do
  sleep 0.1
  i=$((i + 1))
done
if pgrep -f "$t/libexec/planwright" >"$tmp/left"; then
  fail "killed launcher: its watchdog outlived the bound: $(cat "$tmp/left")"
fi
kill -0 "$(cat "$pidfile")" 2>"$tmp/kill.err" \
  || fail "killed launcher: its watchdog signalled the pid it held after the launcher was gone"
kill -KILL "$(cat "$pidfile")"

# --- a launcher started with TERM ignored (as some supervisors start their
# children) still stops its watchdogs at once, never waiting out a bound.
t="$tmp/t-noterm"
new_tree "$t" 1.2.3
new_release "$tmp/r-noterm" 1.2.3
start=$(date +%s)
rc=0
PLANWRIGHT_CORE_FIXTURE_BOUND=20 PLANWRIGHT_CORE_HOME="$tmp/h-noterm" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r-noterm" \
  /bin/sh -c 'trap "" TERM; exec "$1" fixtures' _ "$t/libexec/planwright" >"$tmp/out" 2>"$tmp/err" || rc=$?
took=$(($(date +%s) - start))
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "fixtures ran" ] || fail "TERM ignored: exit $rc: $(cat "$tmp/err")"
[ "$took" -lt 10 ] || fail "TERM ignored: took ${took}s, so a watchdog ran out its 20s bound"
if grep -q 'timed out' "$tmp/err"; then fail "TERM ignored: a step that finished was reported timed out"; fi

# --- a data home whose path a hasher would escape (a backslash) still
# verifies, since the executable is hashed from stdin.
t="$tmp/t32"
new_tree "$t" 1.2.3
new_release "$tmp/r32" 1.2.3
run_l "$t" "$tmp/h\\32" "$tmp/r32" fixtures
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "fixtures ran" ] || fail "backslash home: exit $rc: $(cat "$tmp/err")"

# --- a Claude directory whose own path holds plugins/cache/ derives the home
# from the install's cache path, the last one.
t="$tmp/plugins/cache/x/claude/plugins/cache/mkt/planwright/1.2.3"
new_tree "$t" 1.2.3
new_release "$tmp/r33" 1.2.3
rc=0
PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r33" "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ -x "$tmp/plugins/cache/x/claude/plugins/data/planwright-mkt/core/1.2.3/$plat/planwright" ] \
  || fail "nested cache path: exit $rc, home not under the install's own Claude directory"

# --- with PLANWRIGHT_CORE_NO_FETCH set, an install pruned after the installed
# check (here, while the pin is read) is refused rather than fetched again, and
# no copy at all is a refusal naming the command that fetches it.
t="$tmp/t34"
new_tree "$t" 1.2.3
new_release "$tmp/r34" 1.2.3
mkdir -p "$tmp/prunestub"
printf "#!/bin/sh\nPATH=\$PW_TEST_REALPATH\n[ \"\${1-}\" != -v ] || rm -rf \"\$PW_TEST_PRUNE\"\nexec awk \"\$@\"\n" \
  >"$tmp/prunestub/awk"
chmod +x "$tmp/prunestub/awk"
no_fetch_prune() {
  run_l "$t" "$tmp/h34" "$tmp/r34" --version
  [ "$rc" = 0 ] || fail "no-fetch prune: setup install failed: $(cat "$tmp/err")"
  calls=$(wc -l <"$tmp/r34/attest.log")
  rc=0
  PATH="$tmp/prunestub:$PATH" PW_TEST_REALPATH=$real_path PW_TEST_PRUNE=$1 PLANWRIGHT_CORE_NO_FETCH=1 \
    PLANWRIGHT_CORE_HOME="$tmp/h34" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r34" \
    "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
  [ "$rc" = 69 ] || fail "no-fetch prune of $1: exit $rc, stdout: $(cat "$tmp/out")"
  [ "$(wc -l <"$tmp/r34/attest.log")" = "$calls" ] || fail "no-fetch prune of $1: the launcher fetched"
}
no_fetch_prune "$tmp/h34/1.2.3"
grep -q "was removed while starting" "$tmp/err" || fail "no-fetch prune: no prune notice: $(cat "$tmp/err")"
no_fetch_prune "$tmp/h34/1.2.3/$plat/planwright.sha256"
grep -q "cannot read $tmp/h34/1.2.3/$plat/planwright.sha256" "$tmp/err" \
  || fail "no-fetch record prune: no unreadable-record refusal: $(cat "$tmp/err")"
rm -rf "$tmp/h34"
calls=$(wc -l <"$tmp/r34/attest.log")
rc=0
PLANWRIGHT_CORE_NO_FETCH=1 PLANWRIGHT_CORE_HOME="$tmp/h34" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r34" \
  "$t/libexec/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "no-fetch, no copy: exit $rc, stdout: $(cat "$tmp/out")"
[ "$(wc -l <"$tmp/r34/attest.log")" = "$calls" ] || fail "no-fetch, no copy: the launcher fetched"
grep -q "PLANWRIGHT_CORE_NO_FETCH is set; run $t/libexec/planwright --version without it to fetch it" "$tmp/err" \
  || fail "no-fetch, no copy: no fetch hint: $(cat "$tmp/err")"

echo "PASS: test-core-launcher.sh"
