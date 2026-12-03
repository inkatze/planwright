#!/bin/bash
# Tests for bin/planwright — the stable command name that fetches the core
# executable on first use, verifies it against the committed pin and the
# release's attestation, and checks its version on every call
# (core-rewrite REQ-B1.7, REQ-B1.9, REQ-B1.1).
#
# Every case serves a local fixture release through the fetch override, with
# a shell script standing in for the executable, so no toolchain is needed;
# the real executable is covered by the CI install jobs
# (scripts/core-install-smoke.sh).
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
REPO_ROOT=$(cd "$here/.." && pwd)
L="$REPO_ROOT/bin/planwright"
unset CLAUDE_PLUGIN_DATA PLANWRIGHT_CORE_HOME PLANWRIGHT_CORE_FIXTURE_RELEASE

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

[ -x "$L" ] || fail "bin/planwright missing or not executable"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-core-launcher.XXXXXX") || fail "mktemp -d failed"
[ -n "$tmp" ] && [ -d "$tmp" ] || fail "mktemp -d produced no directory"
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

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
  mkdir -p "$1/bin" "$1/scripts" "$1/.claude-plugin" "$1/core"
  cp "$L" "$1/bin/planwright"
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
case \${1-} in
  --version | version) printf '%s\n' "planwright $rv" ;;
  fixtures) printf '%s\n' "fixtures ran" ;;
  *) printf '%s\n' "ran: \$*" ;;
esac
EOF
  printf '{}\n' >"$r/planwright-$v.sigstore.json"
  cat >"$r/attest-verify" <<'EOF'
#!/bin/sh
d=$(cd "$(dirname "$0")" && pwd)
printf '%s\n' "$1" >>"$d/attest.log"
[ ! -e "$d/attest-slow" ] || sleep 1
[ ! -e "$d/attest-fail" ]
EOF
  chmod +x "$r/attest-verify"
  {
    printf '# fixture pin\n'
    printf 'version %s\n' "$v"
    printf '%s  planwright-%s-%s\n' "$(sha "$r/planwright-$v-$plat")" "$v" "$plat"
  } >"$r/release.sha256"
}

# run_l <tree> <home> <release> <args...>: run the launcher, capturing
# stdout, stderr and the exit status.
run_l() {
  t=$1 h=$2 rel=$3
  shift 3
  rc=0
  PLANWRIGHT_CORE_HOME=$h PLANWRIGHT_CORE_FIXTURE_RELEASE=$rel \
    "$t/bin/planwright" "$@" >"$tmp/out" 2>"$tmp/err" || rc=$?
}

no_leftovers() {
  [ ! -e "$1/$2/$plat/planwright" ] || fail "$3: an unverified executable was left installed"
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
PLANWRIGHT_CORE_HOME="$tmp/h6b" "$t/bin/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 69 ] || fail "committed pin without a release: exit $rc, want 69"
[ ! -e "$tmp/h6b/1.2.3" ] || fail "committed pin without a release: something was installed"

# --- an executable reporting another version fails closed and is not run.
t="$tmp/t7"
new_tree "$t" 1.2.3
new_release "$tmp/r7" 1.2.3 9.0.0
run_l "$t" "$tmp/h7" "$tmp/r7" fixtures
[ "$rc" = 69 ] || fail "version skew at fetch: exit $rc, want 69"
grep -q '9.0.0' "$tmp/err" || fail "version skew at fetch: stderr names no version"
no_leftovers "$tmp/h7" 1.2.3 "version skew at fetch"
# ...and an installed executable whose version no longer matches the manifest
# (a plugin update under a cached executable at the same key) also fails.
new_release "$tmp/r7b" 1.2.3
run_l "$t" "$tmp/h7b" "$tmp/r7b" --version
[ "$rc" = 0 ] || fail "version skew setup: exit $rc"
cat >"$tmp/h7b/1.2.3/$plat/planwright" <<'EOF'
#!/bin/sh
case ${1-} in --version) printf '%s\n' "planwright 1.2.2" ;; *) printf '%s\n' "SKEWED RAN" ;; esac
EOF
run_l "$t" "$tmp/h7b" "$tmp/r7b" fixtures
[ "$rc" = 69 ] || fail "installed version skew: exit $rc, want 69"
grep -q 'SKEWED RAN' "$tmp/out" && fail "installed version skew: the mismatched executable ran"
grep -q '1.2.2' "$tmp/err" || fail "installed version skew: stderr names no version"

# --- a successful install removes superseded versions.
t="$tmp/t8"
new_tree "$t" 1.2.3
new_release "$tmp/r8" 1.2.3
mkdir -p "$tmp/h8/1.2.2/$plat" "$tmp/h8/0.9.0/$plat"
: >"$tmp/h8/1.2.2/$plat/planwright"
run_l "$t" "$tmp/h8" "$tmp/r8" --version
[ "$rc" = 0 ] || fail "superseded: exit $rc"
[ ! -e "$tmp/h8/1.2.2" ] && [ ! -e "$tmp/h8/0.9.0" ] || fail "superseded versions were kept"

# --- two concurrent first uses serialize: one fetch, both run. The slow
# verifier holds the first fetch inside the lock while the second arrives.
t="$tmp/t9"
new_tree "$t" 1.2.3
new_release "$tmp/r9" 1.2.3
: >"$tmp/r9/attest-slow"
for i in 1 2; do
  (
    PLANWRIGHT_CORE_HOME="$tmp/h9" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r9" \
      "$t/bin/planwright" --version >"$tmp/c$i.out" 2>"$tmp/c$i.err"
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
nohash="$tmp/nohash-bin"
mkdir -p "$nohash"
for d in /usr/bin /bin; do
  for f in "$d"/*; do
    n=${f##*/}
    case $n in sha256sum | shasum | shasum5* | openssl) continue ;; esac
    [ -e "$nohash/$n" ] || ln -s "$f" "$nohash/$n"
  done
done
t="$tmp/t10"
new_tree "$t" 1.2.3
new_release "$tmp/r10" 1.2.3
rc=0
PATH=$nohash PLANWRIGHT_CORE_HOME="$tmp/h10" PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r10" \
  "$t/bin/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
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
    dir=''
    while [ $# -gt 0 ]; do
      case $1 in --dir) dir=$2; shift ;; esac
      shift
    done
    cp "$FAKE_GH_SRC"/planwright-* "$dir/"
    ;;
  "attestation verify")
    [ "${FAKE_GH_FAIL-}" != attest ] || { echo "verification failed" >&2; exit 1; }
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
    PLANWRIGHT_CORE_HOME="$tmp/gh-$1" "$t/bin/planwright" fixtures >"$tmp/out" 2>"$tmp/err" || rc=$?
}
gh_case ok
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "fixtures ran" ] || fail "gh fetch: exit $rc: $(cat "$tmp/err")"
grep -qx "release download v1.2.3 --repo example/planwright --dir $tmp/gh-ok/.fetch.[A-Za-z0-9]* --pattern planwright-1.2.3-$plat --pattern planwright-1.2.3.sigstore.json" "$tmp/g-ok.log" \
  || fail "gh fetch: unexpected download call: $(cat "$tmp/g-ok.log")"
grep -qx "attestation verify $tmp/gh-ok/.fetch.[A-Za-z0-9]*/planwright-1.2.3-$plat --bundle $tmp/gh-ok/.fetch.[A-Za-z0-9]*/planwright-1.2.3.sigstore.json --repo example/planwright --signer-workflow example/planwright/.github/workflows/release-assets.yml" "$tmp/g-ok.log" \
  || fail "gh fetch: unexpected attestation call: $(cat "$tmp/g-ok.log")"
gh_case download download
[ "$rc" = 69 ] || fail "gh download failure: exit $rc, want 69"
grep -q 'HTTP 404' "$tmp/err" || fail "gh download failure: stderr does not carry gh's reason: $(cat "$tmp/err")"
no_leftovers "$tmp/gh-download" 1.2.3 "gh download failure"
gh_case attest attest
[ "$rc" = 69 ] || fail "gh attestation failure: exit $rc, want 69"
grep -q 'attestation' "$tmp/err" || fail "gh attestation failure: stderr names no attestation"
[ ! -s "$tmp/out" ] || fail "gh attestation failure: something ran: $(cat "$tmp/out")"
no_leftovers "$tmp/gh-attest" 1.2.3 "gh attestation failure"
# ...and with no gh on PATH at all, it refuses naming gh.
nogh="$tmp/nogh-bin"
mkdir -p "$nogh"
for d in /usr/bin /bin; do
  for f in "$d"/*; do
    n=${f##*/}
    [ "$n" = gh ] && continue
    [ -e "$nogh/$n" ] || ln -s "$f" "$nogh/$n"
  done
done
t="$tmp/g-nogh"
new_tree "$t" 1.2.3
new_release "$tmp/gr-nogh" 1.2.3
cp "$tmp/gr-nogh/release.sha256" "$t/core/release.sha256"
rc=0
PATH=$nogh PLANWRIGHT_CORE_HOME="$tmp/gh-nogh" "$t/bin/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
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
  "$t/bin/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ -x "$tmp/pd/core/1.2.3/$plat/planwright" ] \
  || fail "CLAUDE_PLUGIN_DATA home: exit $rc, $(cat "$tmp/err")"
t="$tmp/claude/plugins/cache/mkt/planwright/1.2.3"
new_tree "$t" 1.2.3
rc=0
PLANWRIGHT_CORE_FIXTURE_RELEASE="$tmp/r11" "$t/bin/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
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
  "$tmp/wclaude/planwright/bin/planwright" --version >"$tmp/out" 2>"$tmp/err" || rc=$?
[ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "planwright $v" ] \
  && [ -x "$tmp/wclaude/planwright/planwright/core/$v/$plat/planwright" ] \
  || fail "writer install: the launcher did not fetch and run ($rc): $(cat "$tmp/err")"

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

echo "PASS: test-core-launcher.sh"
